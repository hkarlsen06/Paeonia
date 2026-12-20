import Foundation
import PencilKit
import SwiftData
import Testing
import UIKit
@testable import PaeoniaApp

@Suite("PerfBench Wave 4 & 5: Drawing, Memories, Stories, Mail, Audio & Storage")
struct Wave4And5Benchmarks {
    /// B4.1: `FileWidgetDrawingDraftStore` repeated reads on `@MainActor` (no read cache).
    @Test @MainActor func b4_1_widgetDrawingDraftStoreReadWrite() throws {
        let dir = PerfBench.tempDirectory("WidgetDrawingDrafts")
        defer { try? FileManager.default.removeItem(at: dir) }
        let store = FileWidgetDrawingDraftStore(directoryURL: dir)
        let key = WidgetDrawingDraftKey(
            ownerUserID: PerfBench.deterministicUUID(100_000),
            coupleID: PerfBench.deterministicUUID(100_001)
        )
        let drawingBytes = PerfBench.deterministicBytes(count: 256 * 1024)
        try store.saveDraft(drawingBytes, base: "base-fingerprint", description: "A sunny cabin", for: key)

        PerfBench.measureSync("B4.1_WidgetDrawingDraftStore_4Reads_256KB", warmup: 2, iterations: 11) {
            let d1 = store.draft(for: key)
            let b1 = store.draftBase(for: key)
            let desc = store.description(for: key)
            let d2 = store.draft(for: key)
            #expect(d1?.count == 256 * 1024)
            #expect(b1 == "base-fingerprint")
            #expect(desc == "A sunny cabin")
            #expect(d2?.count == 256 * 1024)
        }
    }

    /// B4.2: `DrawingFloodFill.fillStroke` on a 350pt canvas (`scale=2` -> 700×700 px) with enclosed box.
    @Test @MainActor func b4_2_drawingFloodFill() {
        let ink = PKInk(.pen, color: .black)
        let side: CGFloat = 350
        let corners = [
            CGPoint(x: 60, y: 60),
            CGPoint(x: 290, y: 60),
            CGPoint(x: 290, y: 290),
            CGPoint(x: 60, y: 290),
            CGPoint(x: 60, y: 60),
        ]
        var points: [PKStrokePoint] = []
        for idx in 0..<(corners.count - 1) {
            let a = corners[idx]
            let b = corners[idx + 1]
            for step in 0...20 {
                let t = CGFloat(step) / 20
                let pt = CGPoint(x: a.x + (b.x - a.x) * t, y: a.y + (b.y - a.y) * t)
                points.append(
                    PKStrokePoint(
                        location: pt, timeOffset: Double(points.count) * 0.01,
                        size: CGSize(width: 8, height: 8), opacity: 1, force: 1, azimuth: 0, altitude: .pi / 2
                    )
                )
            }
        }
        let path = PKStrokePath(controlPoints: points, creationDate: Date(timeIntervalSince1970: 1_750_000_000))
        let drawing = PKDrawing(strokes: [PKStroke(ink: ink, path: path)])

        PerfBench.measureSync("B4.2_DrawingFloodFill_700x700", warmup: 1, iterations: 5) {
            let stroke = DrawingFloodFill.fillStroke(in: drawing, side: side, at: CGPoint(x: 175, y: 175), color: .systemPink)
            #expect(stroke != nil)
        }
    }

    /// B4.3: `MemoryTimeline.months(_:)` over 365 days × 3 memories (O(D²) array concat bug).
    @Test func b4_3_memoryTimelineMonths() throws {
        let owner = PerfBench.deterministicUUID(101_000)
        let couple = PerfBench.deterministicUUID(101_001)
        let baseDate = Date(timeIntervalSince1970: 1_750_000_000)
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = try #require(TimeZone(secondsFromGMT: 0))

        var days: [MemoryTimelineDay] = []
        days.reserveCapacity(365)
        for d in 0..<365 {
            let date = baseDate.addingTimeInterval(Double(-d * 86_400))
            let comps = calendar.dateComponents([.year, .month, .day], from: date)
            let localDate = String(
                format: "%04d-%02d-%02d",
                comps.year ?? 2026,
                comps.month ?? 1,
                comps.day ?? 1
            )
            var mems: [MemoryRecord] = []
            for m in 0..<3 {
                let memID = PerfBench.deterministicUUID(102_000 + d * 10 + m)
                let snap = MemorySnapshot(
                    ownerUserID: owner, memoryID: memID, coupleID: couple, title: "Day \(d)-\(m)",
                    memoryDate: localDate, place: nil, createdByUserID: owner, lastEditedByUserID: owner,
                    revision: 1, moderationStatus: .visible, deletedAt: nil,
                    createdAt: date, updatedAt: date, syncUpdatedAt: date,
                    ownNote: nil, partnerNote: nil, visibleMemoryMediaIDs: [],
                    visibleMediaAssetIDs: [], media: [], threadID: nil, visitID: nil
                )
                mems.append(MemoryRecord(snapshot: snap, localUpdatedAt: date))
            }
            days.append(MemoryTimelineDay(localDate: localDate, dayStartUTC: date, memories: mems))
        }

        PerfBench.measureSync("B4.3_MemoryTimeline_Months_365Days_1095Mems", warmup: 2, iterations: 15) {
            let months = MemoryTimeline.months(days)
            #expect(months.count >= 12)
        }
    }

    /// B4.4: `StoryTextLines.wrapped(_:frameWidth:)` called 120 times (simulating 1s of 120 Hz drag).
    @Test @MainActor func b4_4_storyTextLinesWrapped120Frames() {
        let items = [
            StoryTextItem(
                id: PerfBench.deterministicUUID(103_001),
                text: "Golden hour by the fjord after a long hike up the ridge",
                color: UIColor.white.cgColor,
                size: 0.055,
                center: CGPoint(x: 0.5, y: 0.35),
                style: .box(StoryTextFill(color: UIColor.black.cgColor, opacity: 0.6))
            ),
            StoryTextItem(
                id: PerfBench.deterministicUUID(103_002),
                text: "Still cannot believe we made the last ferry home!",
                color: UIColor.white.cgColor,
                size: 0.048,
                center: CGPoint(x: 0.5, y: 0.62),
                style: .plain
            ),
            StoryTextItem(
                id: PerfBench.deterministicUUID(103_003),
                text: "Oslo • 2026",
                color: UIColor.white.cgColor,
                size: 0.042,
                center: CGPoint(x: 0.5, y: 0.8),
                style: .defaultBand
            ),
        ]

        PerfBench.measureSync("B4.4_StoryTextLines_120Frames_3Labels", warmup: 1, iterations: 7) {
            for _ in 0..<120 {
                for item in items {
                    let wrapped = StoryTextLines.wrapped(item, frameWidth: 390)
                    #expect(!wrapped.isEmpty)
                }
            }
        }
    }

    /// B4.5: `FileMailCache.saveDraft` repeated calls simulating rapid typing.
    @Test func b4_5_mailCacheDraftWritesAndReads() async throws {
        let dir = PerfBench.tempDirectory("MailCache")
        defer { try? FileManager.default.removeItem(at: dir) }
        let owner = PerfBench.deterministicUUID(104_000)
        let cache = FileMailCache(directoryURL: dir)
        let gen = await cache.draftGeneration
        let key = try #require(LetterTemplate.Key.allCases.first)
        let draft = LetterDraft(
            content: LetterContent(
                templateKey: key,
                body: "Writing a long letter about our week together and all the little moments."
            )
        )

        await PerfBench.measureMainActorAsync("B4.5_FileMailCache_25DraftSaves", warmup: 1, iterations: 5) {
            for i in 0..<25 {
                var next = draft
                next.content.body += " \(i)"
                _ = await cache.saveDraft(next, ownerUserID: owner, ifGeneration: gen)
            }
        }
    }

    /// B5.1: `CallSoundPlayer()` cold-launch init on `@MainActor`.
    @Test @MainActor func b5_1_callSoundPlayerInit() {
        PerfBench.measureSync("B5.1_CallSoundPlayer_Init", warmup: 1, iterations: 7) {
            let player = CallSoundPlayer()
            _ = player
        }
    }

    /// B5.2: `SwiftDataMemoryRecordRepository` `saveRemote` + `load` with 200 records.
    @Test func b5_2_memoryRecordRepository200Records() async throws {
        let localStore = try PaeoniaLocalStore(inMemory: true)
        let repo = SwiftDataMemoryRecordRepository(container: localStore.container, mediaCache: nil)

        let owner = PerfBench.deterministicUUID(105_000)
        let couple = PerfBench.deterministicUUID(105_001)
        let baseDate = Date(timeIntervalSince1970: 1_750_000_000)
        let iso = PaeoniaConvexClient.formatISO8601(baseDate)
        var rowStrings: [String] = []
        rowStrings.reserveCapacity(200)
        for i in 0..<200 {
            let memID = PerfBench.deterministicUUID(106_000 + i)
            let assetID = PerfBench.deterministicUUID(107_000 + i)
            let mmID = PerfBench.deterministicUUID(108_000 + i)
            let noteID = PerfBench.deterministicUUID(109_000 + i)
            let day = String(format: "%02d", (i % 28) + 1)
            rowStrings.append("""
            {"memory_id":"\(memID)","couple_id":"\(couple)","title":"Memory \(i)","memory_date":"2026-06-\(day)",
             "created_by_user_id":"\(owner)","last_edited_by_user_id":"\(owner)","revision":1,
             "moderation_status":"visible","created_at":"\(iso)","updated_at":"\(iso)","sync_updated_at":"\(iso)",
             "own_note_id":"\(noteID)","own_note_body":"Note for memory \(i)","own_note_revision":1,
             "own_note_updated_at":"\(iso)","own_note_moderation_status":"visible",
             "memory_media_ids":["\(mmID)"],"media_asset_ids":["\(assetID)"],
             "memory_media_states":[{"memory_media_id":"\(mmID)","media_asset_id":"\(assetID)",
              "owner_user_id":"\(owner)","media_type":"image","sort_order":0,"moderation_status":"visible",
              "asset_moderation_status":"visible","asset_storage_delete_status":"none","updated_at":"\(iso)"}]}
            """)
        }
        let rowsJSON = "[\(rowStrings.joined(separator: ","))]"
        let rows = try PaeoniaConvexClient.decoder.decode([MemoryRemoteRow].self, from: Data(rowsJSON.utf8))

        try await repo.saveRemote(rows, ownerUserID: owner)

        try await PerfBench.measureMainActorAsync("B5.2a_MemoryRepo_SaveRemote_200Existing", warmup: 1, iterations: 5) {
            try await repo.saveRemote(rows, ownerUserID: owner)
        }

        try await PerfBench.measureMainActorAsync("B5.2b_MemoryRepo_Load_200Records", warmup: 1, iterations: 7) {
            let loaded = try await repo.load(ownerUserID: owner)
            #expect(loaded.count == 200)
        }
    }
}
