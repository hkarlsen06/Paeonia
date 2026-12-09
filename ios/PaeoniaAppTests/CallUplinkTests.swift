import Foundation
import Testing
@testable import PaeoniaApp

struct CallUplinkTests {
    /// Samples every 2 seconds, as the call takes them, with the cameras' lanes sending while `sendsVideo`.
    private struct Feed {
        var uplink = CallUplink()
        var seconds = 0.0
        var sent = CallByRole(repeating: 0)
        var resent = CallByRole(repeating: 0)
        var sendsVideo = true
        var partnerUploadIsWeak = false
        /// What each video that may send sends in a sample: 40 kbps.
        var bytesPerSample = 10_000
        /// What of it each video resends.
        var resentPerSample = 0
        /// The packets each video that may send sends in a sample, and the share of them the partner reports lost.
        var packetsPerSample = 50
        var lossShare = 0.0
        var packets = CallByRole(repeating: 0)
        var lost = 0
        /// The voice's packets in a sample, none of which the partner loses.
        var audioPacketsPerSample = 0
        var audioPackets = 0
        /// This phone's round trip to the call's relay.
        var relayRoundTrip: Double?

        var plan: CallSendPlan {
            uplink.plan(main: .camera(.first))
        }

        /// Adds one sample with `estimate` (nil when WebRTC leaves it out), in which each video the plan lets send
        /// sent some bytes, held back by the bandwidth.
        mutating func add(estimate: Double?, roundTrip: Double? = nil) {
            seconds += 2
            var sample = CallStatsSample(seconds: seconds)
            sample.availableOutgoingBitsPerSecond = estimate
            sample.roundTripSeconds = roundTrip
            for role in CallVideoRole.allCases where sendsVideo && plan.sends[role] {
                sent[role] += bytesPerSample
                resent[role] += resentPerSample
                packets[role] += packetsPerSample
                lost += Int(Double(packetsPerSample) * lossShare)
                sample.video[role].qualityLimitation = "bandwidth"
            }
            for role in CallVideoRole.allCases {
                sample.video[role].sent.bytesSent = sent[role]
                sample.video[role].sent.packetsSent = packets[role]
                sample.video[role].bytesResent = resent[role]
            }
            audioPackets += audioPacketsPerSample
            sample.audio.packetsSent = audioPackets
            sample.packetsLostAtPartner = lost
            _ = uplink.add(
                sample, sendsVideo: sendsVideo, main: .camera(.first), partnerUploadIsWeak: partnerUploadIsWeak,
                relayRoundTrip: relayRoundTrip)
        }

        mutating func add(estimate: Double?, roundTrip: Double? = nil, times: Int) {
            for _ in 0..<times { add(estimate: estimate, roundTrip: roundTrip) }
        }

        /// Pauses the video on a link whose estimate went missing, or leans the voice alone on one whose estimate fell
        /// behind a queue.
        mutating func weaken() {
            add(estimate: 2_000_000)
            if sendsVideo {
                add(estimate: nil, times: CallUplink.pauseAfterSamples)
            } else {
                add(estimate: 54_000, roundTrip: 1.8, times: CallUplink.pauseAfterSamples)
            }
        }
    }

    /// Samples in `CallUplink.partnerWaitSeconds`, which video paused for the partner's network waits before a trial
    /// while the partner's upload is weak.
    private static let partnerWait = Int(CallUplink.partnerWaitSeconds / 2)

    private static let paused = CallSendPlan(sends: CallByRole(repeating: false), isAudioLean: true)
    private static let mainOnly = CallSendPlan(
        sends: CallByRole(cameras: CallByLane(first: true, second: false), screen: false), isAudioLean: true,
        videoLimit: .uplinkTrial)

    @Test func aWeakUploadStopsEveryVideoAndLeansTheVoice() {
        var feed = Feed()
        feed.add(estimate: 2_000_000)
        feed.add(estimate: nil)
        #expect(feed.plan == .full)
        feed.add(estimate: nil)
        #expect(feed.plan == Self.paused)
        #expect(feed.uplink.pausesVideo)
    }

    @Test func videoThatGetsOutKeepsTheUploadOpenWhileTheEstimateIsMissing() {
        var feed = Feed(bytesPerSample: 50_000)
        feed.add(estimate: 2_000_000)
        feed.add(estimate: nil, times: 5)
        #expect(feed.plan == .full)
    }

    @Test func videoSentIntoAWeakUploadDoesNotCountAsGettingOut() {
        var feed = Feed(bytesPerSample: 100_000, resentPerSample: 60_000)
        feed.add(estimate: 2_000_000)
        feed.add(estimate: nil, times: CallUplink.pauseAfterSamples)
        #expect(feed.plan == Self.paused)
        feed = Feed(bytesPerSample: 100_000)
        feed.add(estimate: 2_000_000)
        feed.add(estimate: nil, roundTrip: 1.9, times: CallUplink.pauseAfterSamples)
        #expect(feed.plan == Self.paused)
    }

    @Test func pausedVideoWaitsForItsTrialWhateverTheEstimateReads() {
        var feed = Feed()
        feed.weaken()
        // WebRTC's estimate reads stale or its start value once the sections stop sending.
        feed.add(estimate: 300_000, times: 4)
        #expect(feed.plan == Self.paused)
        feed.add(estimate: 300_000)
        #expect(feed.plan == Self.mainOnly)
    }

    @Test func pausedVideoTriesOnceTheQueueOnItsUploadDrained() {
        var feed = Feed()
        feed.weaken()
        feed.add(estimate: 40_000, roundTrip: 0.0005)
        feed.add(estimate: 40_000, roundTrip: 1.8)
        feed.add(estimate: 40_000, roundTrip: 0.0005)
        #expect(feed.plan == Self.paused)
        feed.add(estimate: 40_000, roundTrip: 0.0005)
        #expect(feed.plan == Self.mainOnly)
    }

    @Test func aTrialThatFailedAsTheQueueDrainedTriesAgainWithoutTheBackoff() {
        var feed = Feed()
        feed.weaken()
        feed.add(estimate: 40_000, roundTrip: 1.8, times: 5)
        #expect(feed.plan == Self.mainOnly)
        feed.add(estimate: nil, roundTrip: 0.0005, times: CallUplink.trialSamples)
        #expect(feed.plan == Self.paused)
        feed.add(estimate: 40_000, roundTrip: 0.0005, times: 2)
        #expect(feed.plan == Self.mainOnly)
    }

    @Test func aTrialTheDrainStartedThatFailedWaitsForTheBackoff() {
        var feed = Feed()
        feed.weaken()
        feed.add(estimate: 40_000, roundTrip: 1.8)
        feed.add(estimate: 40_000, roundTrip: 0.0005, times: 2)
        #expect(feed.plan == Self.mainOnly)
        feed.add(estimate: nil, roundTrip: 1.8, times: CallUplink.trialSamples)
        #expect(feed.plan == Self.paused)
        feed.add(estimate: 40_000, roundTrip: 0.0005, times: 9)
        #expect(feed.plan == Self.paused, "the trial's own queue drained")
        feed.add(estimate: 40_000, roundTrip: 0.0005)
        #expect(feed.plan == Self.mainOnly)
    }

    @Test func aDrainStartsOneTrial() {
        var feed = Feed()
        feed.weaken()
        feed.add(estimate: 40_000, roundTrip: 1.8)
        feed.add(estimate: 40_000, roundTrip: 0.0005, times: 2)
        #expect(feed.plan == Self.mainOnly)
        feed.add(estimate: nil, roundTrip: 0.0005, times: CallUplink.trialSamples)
        feed.add(estimate: 40_000, roundTrip: 0.0005, times: 10)
        #expect(feed.plan == Self.mainOnly, "the backoff started this trial")
        feed.add(estimate: nil, roundTrip: 0.0005, times: CallUplink.trialSamples)
        feed.add(estimate: 40_000, roundTrip: 0.0005, times: 2)
        #expect(feed.plan == Self.paused, "the queue drained long before")
    }

    @Test func videoThatPausesSoonAfterItsTrialWaitsLongerForTheNext() {
        var feed = Feed()
        feed.weaken()
        feed.add(estimate: 40_000, times: 5)
        feed.add(estimate: 400_000, times: CallUplink.trialSamples)
        #expect(feed.plan == .full)
        feed.add(estimate: nil, times: CallUplink.pauseAfterSamples)
        #expect(feed.plan == Self.paused)
        feed.add(estimate: 40_000, times: 9)
        #expect(feed.plan == Self.paused, "the video lasted 4 s")
        feed.add(estimate: 40_000)
        #expect(feed.plan == Self.mainOnly)
    }

    /// The partner's weak upload holds its reports, so a missing estimate says nothing then, but the loss they count
    /// does: a phone with weak coverage can't take the video in either.
    @Test func whileThePartnersUploadIsWeakTheLossItReportsPausesTheVideo() {
        var feed = Feed(partnerUploadIsWeak: true)
        feed.add(estimate: 2_000_000)
        feed.add(estimate: nil, times: 10)
        #expect(feed.plan == .full)
        feed.lossShare = 0.2
        feed.add(estimate: nil)
        feed.lossShare = 0
        feed.add(estimate: nil)
        #expect(feed.plan == .full, "one lossy sample")
        feed.lossShare = 0.2
        feed.add(estimate: nil, times: CallUplink.pauseAfterSamples)
        #expect(feed.plan == Self.paused)
        #expect(feed.uplink.pausesVideo && !feed.uplink.isUploadWeak && feed.uplink.isForPartner)
    }

    /// A still shared screen sends nothing, and the voice meanwhile none of the trial's loss.
    @Test func aTrialsLossCountsFromItsMainVideosFirstSample() {
        var feed = Feed(partnerUploadIsWeak: true, lossShare: 0.2, audioPacketsPerSample: 50)
        feed.add(estimate: 2_000_000)
        feed.add(estimate: nil, times: CallUplink.pauseAfterSamples + Self.partnerWait)
        #expect(feed.plan == Self.mainOnly)
        (feed.bytesPerSample, feed.packetsPerSample) = (0, 0)
        feed.add(estimate: nil, times: 20)
        (feed.bytesPerSample, feed.packetsPerSample) = (10_000, 50)
        feed.add(estimate: nil, times: CallUplink.trialSamples)
        #expect(feed.plan == Self.paused)
    }

    @Test func aPauseForThePartnersLossBecomesThisPhonesOwnOnceThePartnerRecovers() {
        var feed = Feed(partnerUploadIsWeak: true, lossShare: 0.2)
        feed.add(estimate: 2_000_000)
        feed.add(estimate: nil, times: CallUplink.pauseAfterSamples + Self.partnerWait + CallUplink.trialSamples)
        #expect(feed.plan == Self.paused)
        #expect(feed.uplink.isForPartner, "a trial failed on the partner's loss")
        feed.partnerUploadIsWeak = false
        feed.lossShare = 0
        feed.add(estimate: nil, times: 10 + CallUplink.trialSamples)
        #expect(feed.plan == Self.paused)
        #expect(!feed.uplink.isForPartner && feed.uplink.isUploadWeak)
    }

    /// A weak download on the partner's phone queues this phone's video and its feedback alike, but not its round trip
    /// to the relay.
    @Test func aPauseWithAQueueOnTheCallButNotTheRelayIsThePartnersWhileItsUploadIsWeak() {
        var feed = Feed(relayRoundTrip: 0.05)
        feed.add(estimate: 2_000_000, roundTrip: 0.05)
        feed.add(estimate: nil, roundTrip: 1, times: CallUplink.pauseAfterSamples)
        #expect(feed.plan == Self.paused)
        #expect(feed.uplink.isForPartner && !feed.uplink.isUploadWeak)
        (feed.partnerUploadIsWeak, feed.lossShare) = (true, 0.2)
        feed.add(estimate: 40_000, times: 5 + CallUplink.trialSamples)
        #expect(feed.plan == Self.paused, "the trial failed")
        #expect(feed.uplink.isForPartner && !feed.uplink.isUploadWeak)
    }

    /// WebRTC's estimate can keep up with an upload that falls slowly, so no queue stands anywhere.
    @Test func aPauseWithoutAQueueGoesByWhatThePartnerSays() {
        var feed = Feed(relayRoundTrip: 0.05)
        feed.weaken()
        #expect(feed.plan == Self.paused)
        #expect(!feed.uplink.isForPartner && feed.uplink.isUploadWeak)
    }

    @Test func aPauseWhileTheRelayWaitsIsThisPhonesOwnWhateverThePartnerSays() {
        var feed = Feed(partnerUploadIsWeak: true, lossShare: 0.2, relayRoundTrip: 0.05)
        feed.add(estimate: 2_000_000)
        feed.relayRoundTrip = 1.2
        feed.add(estimate: nil, times: CallUplink.pauseAfterSamples)
        #expect(feed.plan == Self.paused)
        #expect(!feed.uplink.isForPartner && feed.uplink.isUploadWeak)
    }

    @Test func aPauseForThisPhonesOwnNetworkStaysItsOwnThroughTrialsThatFail() {
        var feed = Feed(relayRoundTrip: 0.05)
        feed.add(estimate: 2_000_000, roundTrip: 0.05)
        feed.relayRoundTrip = 1.2
        feed.add(estimate: nil, roundTrip: 1, times: CallUplink.pauseAfterSamples)
        #expect(feed.uplink.isUploadWeak)
        (feed.relayRoundTrip, feed.partnerUploadIsWeak, feed.lossShare) = (0.05, true, 0.2)
        feed.add(estimate: nil, roundTrip: 1, times: 5 + CallUplink.trialSamples)
        #expect(feed.plan == Self.paused, "the trial failed")
        #expect(feed.uplink.isUploadWeak)
    }

    /// A trial sends too little to stand a queue on the relay's round trip.
    @Test func aFailedTrialIsThisPhonesOwnOnceThePartnersUploadIsFine() {
        var feed = Feed(relayRoundTrip: 0.05)
        feed.add(estimate: 2_000_000, roundTrip: 0.05)
        feed.add(estimate: nil, roundTrip: 1, times: CallUplink.pauseAfterSamples)
        #expect(feed.uplink.isForPartner)
        feed.add(estimate: 40_000, roundTrip: 1, times: 5 + CallUplink.trialSamples)
        #expect(feed.plan == Self.paused)
        #expect(!feed.uplink.isForPartner && feed.uplink.isUploadWeak)
    }

    @Test func videoPausedOnThePartnersLossWaitsForItsUploadToBeFine() {
        var feed = Feed(partnerUploadIsWeak: true, lossShare: 0.2, relayRoundTrip: 0.05)
        feed.add(estimate: 2_000_000)
        feed.add(estimate: nil, times: CallUplink.pauseAfterSamples)
        #expect(feed.plan == Self.paused && feed.uplink.isForPartner)
        feed.add(estimate: nil, times: 20)
        #expect(feed.plan == Self.paused)
        feed.partnerUploadIsWeak = false
        feed.add(estimate: nil)
        #expect(feed.plan == Self.mainOnly)
    }

    @Test func videoPausedOnThePartnersLossTriesAnywayAfterAWhile() {
        var feed = Feed(partnerUploadIsWeak: true, lossShare: 0.2, relayRoundTrip: 0.05)
        feed.add(estimate: 2_000_000)
        feed.add(estimate: nil, times: CallUplink.pauseAfterSamples)
        feed.add(estimate: nil, times: Self.partnerWait - 1)
        #expect(feed.plan == Self.paused)
        feed.add(estimate: nil)
        #expect(feed.plan == Self.mainOnly)
    }

    /// A trial sends little enough for a weak download to take, and the full video that follows not.
    @Test func videoPausedForThePartnerSoonAfterATrialPassedWaitsForItsUploadToBeFine() {
        var feed = Feed(partnerUploadIsWeak: true, relayRoundTrip: 0.05)
        feed.add(estimate: 2_000_000, roundTrip: 0.05)
        feed.add(estimate: 40_000, roundTrip: 1, times: CallUplink.pauseAfterSamples)
        #expect(feed.plan == Self.paused && feed.uplink.isForPartner)
        feed.add(estimate: 40_000, roundTrip: 0.05, times: 5 + CallUplink.trialSamples)
        #expect(feed.plan == .full, "the partner lost none of the trial")
        feed.add(estimate: 40_000, roundTrip: 1, times: CallUplink.pauseAfterSamples)
        #expect(feed.plan == Self.paused && feed.uplink.isForPartner)
        feed.add(estimate: 40_000, roundTrip: 0.05, times: Self.partnerWait - 1)
        #expect(feed.plan == Self.paused)
        feed.add(estimate: 40_000, roundTrip: 0.05)
        #expect(feed.plan == Self.mainOnly)
    }

    @Test func videoPausedForThePartnerLongAfterATrialPassedTriesOnTheBackoff() {
        var feed = Feed(partnerUploadIsWeak: true, relayRoundTrip: 0.05)
        feed.add(estimate: 2_000_000, roundTrip: 0.05)
        feed.add(estimate: 40_000, roundTrip: 1, times: CallUplink.pauseAfterSamples)
        feed.add(estimate: 40_000, roundTrip: 0.05, times: 5 + CallUplink.trialSamples)
        #expect(feed.plan == .full)
        feed.add(estimate: 2_000_000, roundTrip: 0.05, times: Int(CallUplink.steadySeconds / 2))
        feed.add(estimate: 40_000, roundTrip: 1, times: CallUplink.pauseAfterSamples)
        #expect(feed.plan == Self.paused && feed.uplink.isForPartner)
        feed.add(estimate: 40_000, roundTrip: 0.05, times: 5)
        #expect(feed.plan == Self.mainOnly)
    }

    /// A partner whose upload alone is weak says so too, but loses none of this phone's video.
    @Test func videoPausedForThePartnerWithoutItsLossTriesOnTheBackoff() {
        var feed = Feed(relayRoundTrip: 0.05)
        feed.add(estimate: 2_000_000, roundTrip: 0.05)
        feed.add(estimate: nil, roundTrip: 1, times: CallUplink.pauseAfterSamples)
        #expect(feed.uplink.isForPartner)
        feed.partnerUploadIsWeak = true
        feed.add(estimate: nil, roundTrip: 0.05, times: 5)
        #expect(feed.plan == Self.mainOnly)
        feed.add(estimate: nil, roundTrip: 0.05, times: CallUplink.trialSamples)
        #expect(feed.plan == .full, "the partner lost none of the trial")
    }

    @Test func lossCountsOnlyWhileThePartnersUploadIsWeak() {
        var feed = Feed(lossShare: 0.2)
        feed.add(estimate: 2_000_000, times: 10)
        #expect(feed.plan == .full)
        feed.add(estimate: nil, times: CallUplink.pauseAfterSamples)
        #expect(feed.plan == Self.paused)
        #expect(feed.uplink.isUploadWeak && !feed.uplink.isForPartner)
    }

    @Test func whileThePartnersUploadIsWeakALossyTrialFailsWhateverTheEstimate() {
        var feed = Feed(partnerUploadIsWeak: true, lossShare: 0.2)
        feed.add(estimate: 2_000_000)
        feed.add(estimate: nil, times: CallUplink.pauseAfterSamples + Self.partnerWait)
        #expect(feed.plan == Self.mainOnly)
        feed.add(estimate: 400_000, times: CallUplink.trialSamples)
        #expect(feed.plan == Self.paused)
    }

    @Test func whileThePartnersUploadIsWeakATrialPassesOnLittleLoss() {
        var feed = Feed(partnerUploadIsWeak: true, lossShare: 0.2)
        feed.add(estimate: 2_000_000)
        feed.add(estimate: nil, times: CallUplink.pauseAfterSamples + Self.partnerWait)
        #expect(feed.plan == Self.mainOnly)
        feed.add(estimate: nil, times: CallUplink.trialSamples)
        #expect(feed.plan == Self.paused, "the trial's video was lost")
        feed.lossShare = 0
        feed.add(estimate: nil, times: Self.partnerWait)
        #expect(feed.plan == Self.mainOnly)
        feed.add(estimate: nil, times: CallUplink.trialSamples)
        #expect(feed.plan == .full)
    }

    @Test func aTrialWaitsForAStillMainVideoToSend() {
        var feed = Feed()
        feed.weaken()
        feed.add(estimate: 40_000, times: 5)
        feed.bytesPerSample = 0
        feed.add(estimate: 400_000, times: 20)
        #expect(feed.plan == Self.mainOnly)
    }

    /// Between Norway and Australia the round trip is over 0.3 s with no queue at all.
    @Test func theDistanceBetweenThePhonesIsNoQueue() {
        var feed = Feed(sendsVideo: false)
        feed.add(estimate: 5_000_000, roundTrip: 0.32)
        feed.add(estimate: 54_000, roundTrip: 0.35, times: 5)
        #expect(feed.plan == .full)
        feed.add(estimate: 54_000, roundTrip: 1.8, times: CallUplink.pauseAfterSamples)
        #expect(feed.plan == Self.paused)
    }

    @Test func aStaleLowRoundTripRightAfterThePauseWaitsForTheBackoff() {
        var feed = Feed()
        feed.weaken()
        feed.add(estimate: 40_000, roundTrip: 0.0005, times: 4)
        #expect(feed.plan == Self.paused)
    }

    @Test func aTrialOpensFromItsThirdSampleOverTheFloor() {
        var feed = Feed()
        feed.weaken()
        feed.add(estimate: 40_000, times: 5)
        #expect(feed.plan == Self.mainOnly)
        feed.add(estimate: 400_000, times: 2)
        #expect(feed.plan == Self.mainOnly)
        feed.add(estimate: 400_000)
        #expect(feed.plan == .full)
        #expect(!feed.uplink.pausesVideo)
    }

    @Test func aTrialOpensOnTheVideoItGotOutWhileTheEstimateIsMissing() {
        var feed = Feed()
        feed.weaken()
        feed.add(estimate: 40_000, times: 5)
        feed.bytesPerSample = 50_000
        feed.add(estimate: nil, times: 2)
        #expect(feed.plan == Self.mainOnly)
        feed.add(estimate: nil)
        #expect(feed.plan == .full)
    }

    @Test func aFailedTrialDoublesTheWaitForTheNext() {
        var feed = Feed()
        feed.weaken()
        feed.add(estimate: 40_000, times: 5)
        feed.add(estimate: nil, times: CallUplink.trialSamples)
        #expect(feed.plan == Self.paused)
        feed.add(estimate: 40_000, times: 9)
        #expect(feed.plan == Self.paused)
        feed.add(estimate: 40_000)
        #expect(feed.plan == Self.mainOnly)
    }

    @Test func voiceAloneLeansWhenTheEstimateLeavesTooLittleForIt() {
        var feed = Feed(sendsVideo: false)
        feed.add(estimate: 5_000_000)
        feed.add(estimate: 54_000, roundTrip: 1.8)
        #expect(feed.plan == .full)
        feed.add(estimate: 54_000, roundTrip: 1.8)
        #expect(feed.plan == Self.paused)
        #expect(!feed.uplink.pausesVideo)
    }

    /// One delay spike cuts WebRTC's estimate under the full voice on any network, and quiet keeps it there.
    @Test func voiceAloneKeepsItsVoiceOnALowEstimateWithoutAQueue() {
        var feed = Feed(sendsVideo: false)
        feed.add(estimate: 54_000, roundTrip: 0.04, times: 5)
        feed.add(estimate: nil, roundTrip: 1.8, times: 5)
        #expect(feed.plan == .full)
    }

    @Test func voiceAloneOnAFreeUploadNeverLeans() {
        var feed = Feed(sendsVideo: false)
        feed.add(estimate: 5_000_000, times: 30)
        #expect(feed.plan == .full)
    }

    @Test func leanVoiceTriesFullAgainOnlyOnceTheEstimateGrew() {
        var feed = Feed(sendsVideo: false)
        feed.weaken()
        feed.add(estimate: 45_000, times: 20)
        #expect(feed.plan == Self.paused)
        feed.add(estimate: 55_000)
        let trial = CallSendPlan(sends: CallByRole(repeating: false), isAudioLean: false)
        #expect(feed.plan == trial)
        feed.add(estimate: 100_000, times: CallUplink.clearSamples - 1)
        #expect(feed.plan == trial)
        feed.add(estimate: 100_000)
        #expect(feed.plan == .full)
    }

    @Test func aFullVoiceThatLeansSoonAfterItsTrialWaitsLongerForTheNext() {
        var feed = Feed(sendsVideo: false)
        feed.weaken()
        feed.add(estimate: 55_000, times: 5)
        feed.add(estimate: 100_000, times: CallUplink.clearSamples)
        #expect(feed.plan == .full)
        feed.add(estimate: 54_000, roundTrip: 1.8, times: 2)
        #expect(feed.plan == Self.paused)
        feed.add(estimate: 55_000, times: 9)
        #expect(feed.plan == Self.paused, "the full voice lasted 4 s")
        feed.add(estimate: 55_000)
        #expect(!feed.plan.isAudioLean)
        feed.add(estimate: 100_000, times: CallUplink.clearSamples + 30)
        feed.add(estimate: 54_000, roundTrip: 1.8, times: 2)
        feed.add(estimate: 55_000, times: 5)
        #expect(!feed.plan.isAudioLean, "the full voice lasted over a minute")
    }

    @Test func aFailedVoiceTrialLeansAgain() {
        var feed = Feed(sendsVideo: false)
        feed.weaken()
        feed.add(estimate: 70_000, times: 5)
        #expect(!feed.plan.isAudioLean)
        feed.add(estimate: 54_000, roundTrip: 1.8, times: 2)
        #expect(feed.plan == Self.paused)
        // The next trial waits twice as long.
        feed.add(estimate: 70_000, times: 9)
        #expect(feed.plan == Self.paused)
        feed.add(estimate: 70_000)
        #expect(!feed.plan.isAudioLean)
    }

    @Test func aCameraTurnedOnWhileTheVoiceIsLeanStartsPaused() {
        var feed = Feed(sendsVideo: false)
        feed.weaken()
        feed.sendsVideo = true
        feed.add(estimate: 40_000)
        #expect(feed.plan == Self.paused)
        #expect(feed.uplink.pausesVideo)
    }

    /// The partner's weak upload holds its feedback, so WebRTC leaves this phone's estimate out on a free upload.
    @Test func aMissingEstimateWhileThePartnersUploadIsWeakKeepsTheVideo() {
        var feed = Feed(partnerUploadIsWeak: true)
        feed.add(estimate: 2_000_000)
        feed.add(estimate: nil, roundTrip: 2, times: 4)
        #expect(feed.plan == .full)
        feed.add(estimate: 40_000, roundTrip: 2, times: CallUplink.pauseAfterSamples)
        #expect(feed.plan == Self.paused, "an estimate that says the upload is weak still pauses it")
    }

    /// What the partner's phone lets each of its cameras send, from what this phone says of its upload.
    private static func partnerLimits(hearing uplink: CallUplink) -> CallLensLimits {
        var conditions = CallCameraConditions(
            canRunBoth: true, isSharingScreen: false, isSleepModeOn: false, heat: .normal, shownByPartner: .large,
            shownHere: .large, partnerSendsBoth: false)
        conditions.uploadLimit = CallVideoLimits.forUploads(trial: nil, partnerUploadIsWeak: uplink.isUploadWeak)
        return CallCameraPolicy.plan(CallCameraChoice(isOn: true, mode: .both(main: .back)), conditions).limits
    }

    @Test func thePartnerSendsLessVideoWhileThisUploadIsWeakAndAllOfItOnceItIsNot() {
        let full = Self.partnerLimits(hearing: CallUplink())
        let cap = CallVideoLimits.partnerWeakUpload.maxBitsPerSecond
        func isCapped(_ limits: CallLensLimits) -> Bool {
            [limits.front, limits.back].allSatisfy { $0.maxBitsPerSecond <= cap }
        }
        #expect(!isCapped(full))
        var feed = Feed()
        feed.weaken()
        #expect(isCapped(Self.partnerLimits(hearing: feed.uplink)))
        feed.add(estimate: 40_000, times: 5)
        #expect(feed.plan == Self.mainOnly)
        #expect(isCapped(Self.partnerLimits(hearing: feed.uplink)), "a trial's upload is still weak")
        feed.add(estimate: 400_000, times: CallUplink.trialSamples)
        #expect(feed.plan == .full)
        #expect(Self.partnerLimits(hearing: feed.uplink) == full)
    }
}
