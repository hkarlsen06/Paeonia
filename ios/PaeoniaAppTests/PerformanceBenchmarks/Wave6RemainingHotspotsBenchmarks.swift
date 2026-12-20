import CoreGraphics
import CryptoKit
import Foundation
import RealityKit
import SwiftUI
import Synchronization
import Testing
import UIKit
@testable import PaeoniaApp

@Suite(.serialized)
struct Wave6RemainingHotspotsBenchmarks {
    /// B6.1: `GameHubPalette(images:)` color quantization across 8 rich 128x128 images.
    @Test @MainActor func b6_1_gameHubPaletteExtraction() throws {
        let images = try (0..<8).map { try makeColorfulImage(seed: $0, side: 128) }
        PerfBench.measureSync("B6.1_GameHubPalette_8Images", warmup: 2, iterations: 11) {
            for image in images {
                let palette = GameHubPalette(images: [image])
                #expect(palette.colors.count == GameHubPalette.count)
            }
        }
    }

    /// B6.2a & B6.2b: `LudoBoardArt` cold groove/bump synthesis + 5 color-pick repaints.
    @Test @MainActor func b6_2_ludoBoardArtPaintAndRepaint() throws {
        PerfBench.measureSync("B6.2a_LudoBoardArt_ColdGroovesAndBumps", warmup: 1, iterations: 3) {
            let grooves = LudoBoardArt.grooveHeights(viewer: .one)
            let pooled = grooves.flatMap(LudoBoardArt.pooled)
            let bumps = grooves.flatMap(LudoBoardArt.bumps(from:))
            #expect(grooves != nil && pooled != nil && bumps != nil)
        }

        let pairs: [LudoColorPair] = [
            .standard,
            LudoColorPair(mine: .lavender, partner: .pink),
            LudoColorPair(mine: .gold, partner: .sky),
            LudoColorPair(mine: .sky, partner: .pink),
            LudoColorPair(mine: .pink, partner: .gold),
        ]
        let palettes = pairs.map {
            LudoSceneBuilder.palette(viewer: .one, colors: LudoSceneBuilder.CornerColors(viewer: .one, colors: $0))
        }

        PerfBench.measureSync("B6.2b_LudoBoardArt_Repaint_5Colors", warmup: 1, iterations: 3) {
            for candidate in palettes {
                let pictures = LudoBoardArt.paint(viewer: .one, palette: candidate, makesBumps: false)
                #expect(pictures != nil)
            }
        }
    }

    /// B6.3: Cold Ludo 3D scene build (`LudoBackdrop.environment` + `LudoSceneBuilder.build`)
    /// measuring both wall time and exact main-thread CPU time on first open.
    @Test @MainActor func b6_3_ludoColdSceneBuildMainCPU() async {
        let styles = BoardPieceStyles(
            one: BoardPieceStyle(color: .boardGameMine, mark: nil, initial: "A", owner: .one),
            two: BoardPieceStyle(color: .boardGamePartner, mark: nil, initial: "R", owner: .two)
        )
        await PerfBench.measureMainActorAsync(
            "B6.3_LudoColdSceneBuild_MainCPU",
            warmup: 0,
            iterations: 1
        ) {
            async let env = LudoBackdrop.environment()
            let parts = await LudoSceneBuilder.build(viewer: .one, styles: styles, colors: .standard)
            let loadedEnv = await env
            #expect(parts.pawns.count == LudoBoard.pawnsPerPlayer * 2)
            #expect(loadedEnv != nil)
        }
    }

    /// B6.4: Real `MainTabView` main-thread CPU & wall-time fan-out across 20 live `PartnerStatusReading`
    /// ticks while on the Memories tab with 200 seeded memories.
    @Test @MainActor func b6_4_mainTabViewLiveStatusFanOut() async throws {
        let scene = try #require(UIApplication.shared.connectedScenes.first as? UIWindowScene)
        let previousWindow = scene.keyWindow
        let window = UIWindow(windowScene: scene)
        window.frame = CGRect(x: 0, y: 0, width: 390, height: 844)
        defer {
            window.isHidden = true
            window.rootViewController = nil
            previousWindow?.makeKeyAndVisible()
        }

        let memEnv = makeMemoriesTestEnvironment(
            imageProvider: nil,
            photoSaver: PhotoLibrarySaver(),
            draftStore: makeIsolatedMemoryDraftStore()
        )
        let owner = memEnv.userID
        let partner = PerfBench.deterministicUUID(110_002)
        let couple = memEnv.coupleID
        let baseDate = Date(timeIntervalSince1970: 1_750_000_000)
        for idx in 0..<200 {
            let day = String(format: "2026-06-%02d", (idx % 28) + 1)
            let record = MemoryRecord(
                snapshot: MemorySnapshot(
                    ownerUserID: owner,
                    memoryID: PerfBench.deterministicUUID(112_000 + idx),
                    coupleID: couple,
                    title: "Memory \(idx)",
                    memoryDate: day,
                    place: nil,
                    createdByUserID: owner,
                    lastEditedByUserID: owner,
                    revision: 1,
                    moderationStatus: .visible,
                    deletedAt: nil,
                    createdAt: baseDate.addingTimeInterval(Double(idx * 60)),
                    updatedAt: baseDate,
                    syncUpdatedAt: baseDate,
                    ownNote: nil,
                    partnerNote: nil,
                    visibleMemoryMediaIDs: [],
                    visibleMediaAssetIDs: [],
                    media: [],
                    threadID: nil,
                    visitID: nil
                ),
                localUpdatedAt: baseDate
            )
            try await memEnv.memoryStore.saveLocal(record)
        }
        await memEnv.viewModel.configure(currentUserID: owner, coupleID: couple)

        let identity = MainTabIdentity(
            currentUserID: owner,
            currentDisplayName: "Hjalmar",
            partnerUserID: partner,
            partnerName: PartnerName(accountName: "Oda", nickname: nil),
            coupleID: couple
        )
        let statusGateway = BenchMemberStatusGateway()
        let statusModel = PartnerStatusModel(
            gateway: statusGateway,
            sendBattery: { _ in },
            followBatteryClosely: { _ in },
            saveWeatherMark: false,
            accountID: { nil }
        )
        let presenceModel = PartnerPresenceModel(
            gateway: BenchPartnerPresenceGateway(),
            sleep: { _ in try await Task.sleep(for: .seconds(600)) }
        )
        let deps = RootFeatureDependencies(
            memoriesViewModel: memEnv.viewModel,
            partnerStatusModel: statusModel,
            partnerPresenceModel: presenceModel
        )
        let tabHost = UIHostingController(
            rootView: MainTabView(
                tabs: [.us, .questions, .games, .memories, .settings],
                identity: identity,
                locationMapState: .partnerUnknown(.notSharing),
                locationViewModel: LocationMapViewModel(),
                selection: .constant(.memories),
                widgetDrawingPresented: .constant(false),
                dependencies: deps
            )
            .environment(PaeoniaBannerCenter())
        )
        window.rootViewController = tabHost
        window.makeKeyAndVisible()
        window.layoutIfNeeded()
        await Task.yield()
        try await Task.sleep(for: .milliseconds(120))

        await PerfBench.measureMainActorAsync(
            "B6.4_MainTabView_20StatusTicks_200Memories",
            warmup: 1,
            iterations: 5
        ) {
            for step in 0..<20 {
                statusGateway.emit(
                    PartnerStatusReading(
                        sharesBattery: true,
                        battery: LockScreenSnapshot.Battery(
                            level: 95 - step,
                            charging: false,
                            reportedAt: Date(timeIntervalSince1970: 1_750_000_000 + Double(step * 60))
                        ),
                        partnerInApp: false,
                        partnerLastInAppAt: Date(timeIntervalSince1970: 1_749_999_000 - Double(step * 60))
                    )
                )
                await Task.yield()
                try? await Task.sleep(for: .milliseconds(2))
                window.layoutIfNeeded()
            }
        }
    }

    /// B6.5a & B6.5b: `LocalMemoryDraftStore` incremental 1.5MB photo adds + `videoFileNamesInAllDrafts`.
    @Test @MainActor func b6_5_memoryDraftStorePhotoEditsAndVideoScan() throws {
        let suiteName = "perf.bench.memorydraft.\(UUID().uuidString)"
        let defaults = try #require(UserDefaults(suiteName: suiteName))
        defer { defaults.removePersistentDomain(forName: suiteName) }
        let directory = PerfBench.tempDirectory("MemoryDrafts")
        defer { try? FileManager.default.removeItem(at: directory) }

        let owner = PerfBench.deterministicUUID(111_000)
        let store = LocalMemoryDraftStore(defaults: defaults, directoryURL: directory)
        let basePhotos = (0..<4).map { idx in
            MemoryDraftMedia(content: .photo(PerfBench.deterministicBytes(count: 1_500_000, seed: UInt64(idx + 1))))
        }
        let fifthPhoto = MemoryDraftMedia(
            content: .photo(PerfBench.deterministicBytes(count: 1_500_000, seed: 55))
        )
        let sixthPhoto = MemoryDraftMedia(
            content: .photo(PerfBench.deterministicBytes(count: 1_500_000, seed: 66))
        )

        try PerfBench.measureSync("B6.5a_MemoryDraftStore_AddPhotos_Incremental", warmup: 1, iterations: 5) {
            let initial = MemoryDraft(title: "Summer", note: "Day 1", media: basePhotos)
            try store.setDraft(initial, for: owner)
            let withFifth = MemoryDraft(title: "Summer", note: "Day 1", media: basePhotos + [fifthPhoto])
            try store.setDraft(withFifth, for: owner)
            for edit in 0..<3 {
                try store.setDraft(
                    MemoryDraft(title: "Summer \(edit)", note: "Day 1 edit \(edit)", media: basePhotos + [fifthPhoto]),
                    for: owner
                )
            }
            let withSixth = MemoryDraft(
                title: "Summer final", note: "Day 1", media: basePhotos + [fifthPhoto, sixthPhoto]
            )
            try store.setDraft(withSixth, for: owner)
            let restored = try store.draft(for: owner)
            #expect(restored?.media.count == 6)
        }

        PerfBench.measureSync("B6.5b_MemoryDraftStore_VideoNames_20Reads", warmup: 2, iterations: 9) {
            for _ in 0..<20 {
                let names = store.videoFileNamesInAllDrafts()
                #expect(names.isEmpty)
            }
        }
    }

    /// B6.6a & B6.6b: `WidgetProjectionApproval.install` repeated unchanged installs + `refresh` main CPU.
    @Test @MainActor func b6_6_widgetProjectionApprovalInstallAndRefresh() async throws {
        let pair = EncryptionFixture.Pair()
        let session = pair.session(for: pair.alice)
        let container = PerfBench.tempDirectory("WidgetApproval")
        defer {
            try? WidgetProjectionKeychain.previews(in: container).remove()
            try? FileManager.default.removeItem(at: container)
        }
        let suiteName = "perf.bench.widgetapproval.\(UUID().uuidString)"
        let defaults = try #require(UserDefaults(suiteName: suiteName))
        defer { defaults.removePersistentDomain(forName: suiteName) }
        defaults.set(pair.alice.id.uuidString.lowercased(), forKey: WidgetProjectionApproval.ownerKey)

        try WidgetProjectionApproval.install(session, waiting: false, in: container)

        try PerfBench.measureSync("B6.6a_WidgetProjectionApproval_10RepeatedInstalls", warmup: 1, iterations: 7) {
            for _ in 0..<10 {
                try WidgetProjectionApproval.install(session, waiting: false, in: container)
            }
        }

        let status = WidgetProjectionApproval.Status(status: .current, partnerPhoto: nil, activeRevision: nil)
        try await PerfBench.measureMainActorAsync(
            "B6.6b_WidgetProjectionApproval_5Refreshes",
            warmup: 1,
            iterations: 7
        ) {
            for _ in 0..<5 {
                try await WidgetProjectionApproval.refresh(
                    in: container,
                    defaults: defaults,
                    current: { true },
                    readStatus: { _ in status }
                )
            }
        }
    }
}

// MARK: - Helpers

private func makeColorfulImage(seed: Int, side: Int) throws -> CGImage {
    let space = try #require(CGColorSpace(name: CGColorSpace.sRGB))
    let context = try #require(CGContext(
        data: nil,
        width: side,
        height: side,
        bitsPerComponent: 8,
        bytesPerRow: side * 4,
        space: space,
        bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue
    ))
    let bands = 12
    let bandWidth = CGFloat(side) / CGFloat(bands)
    for idx in 0..<bands {
        let hue = CGFloat((idx + seed) % bands) / CGFloat(bands)
        let color = UIColor(hue: hue, saturation: 0.85, brightness: 0.9, alpha: 1).cgColor
        context.setFillColor(color)
        context.fill(CGRect(x: CGFloat(idx) * bandWidth, y: 0, width: bandWidth + 1, height: CGFloat(side)))
    }
    return try #require(context.makeImage())
}


private nonisolated final class BenchMemberStatusGateway: MemberStatusGateway, @unchecked Sendable {
    private let continuation = Mutex<AsyncStream<PartnerStatusReading?>.Continuation?>(nil)

    func emit(_ reading: PartnerStatusReading?) {
        continuation.withLock { _ = $0?.yield(reading) }
    }

    func reportBattery(_ report: OwnBatteryReport) async throws -> Bool { true }
    func refreshPartnerStatus() async throws {}
    func weather(for fixID: UUID) async throws -> LockScreenSnapshot.Weather? { nil }
    func setSharesBattery(_ shares: Bool) async throws -> Bool { shares }
    func setTalkStatus(_ change: TalkStatusChange) async throws -> TalkStatus { .free }
    func readings() -> AsyncStream<PartnerStatusReading?> {
        AsyncStream { cont in
            continuation.withLock { $0 = cont }
        }
    }
}

private nonisolated struct BenchPartnerPresenceGateway: PartnerPresenceGateway {
    func setInApp(_ isInApp: Bool, isDrawing: Bool, memoryPhoto: MemoryPhotoPlace?) async throws {}
    func setShowsPresence(_ shows: Bool) async throws -> Bool { shows }
    func readings(coupleID: UUID) -> AsyncStream<PartnerPresenceReading?> {
        AsyncStream { _ in }
    }
    @MainActor func openRelay(coupleID: UUID) -> (any PresenceRelayLink)? { nil }
}
