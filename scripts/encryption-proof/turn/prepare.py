"""Build a local macOS variant of the iOS media test, leaving all iOS sources untouched."""

from pathlib import Path
import json
import re

work = Path(".build/e2ee/turn-proof/Journey")
target = work / "Tests/CallTests"
target.mkdir(parents=True, exist_ok=True)
app = Path("ios/PaeoniaApp")
calls = app / "Services/Calls"
tests = Path("ios/PaeoniaAppTests")


def web_rtc():
    # Match the app's resolved version, as scripts/call-media-probe does.
    resolved = Path("ios/Paeonia.xcodeproj/project.xcworkspace/xcshareddata/swiftpm/Package.resolved")
    package = "webrtc-xcframework"
    version = next(item["state"]["version"] for item in json.loads(resolved.read_text())["pins"]
                   if item["identity"] == package)
    derived = Path.home() / "Library/Developer/Xcode/DerivedData"
    candidates = list(Path(".build/e2ee").glob("*-derived/SourcePackages"))
    candidates.extend(derived.glob("Paeonia-*/SourcePackages"))
    candidates.extend(derived.glob("SharedSourcePackages/*"))
    for directory in candidates:
        framework = directory / "artifacts/webrtc-xcframework/LiveKitWebRTC/LiveKitWebRTC.xcframework/macos-arm64_x86_64"
        if not (framework / "LiveKitWebRTC.framework").is_dir():
            continue
        try:
            deps = json.loads((directory / "workspace-state.json").read_text())["object"]["dependencies"]
        except (KeyError, ValueError, OSError):
            continue
        if any(dep["packageRef"]["identity"] == package and
               dep["state"].get("checkoutState", {}).get("version") == version for dep in deps):
            return framework.resolve()
    raise SystemExit(f"Missing macOS LiveKitWebRTC {version} in local Swift package artifacts")


def write(file, text):
    if not file.exists() or file.read_text() != text:
        file.write_text(text)


def link(file):
    destination = target / file.name
    if not destination.is_symlink():
        destination.symlink_to(file.resolve())


def replace_once(text, original, replacement):
    if text.count(original) != 1:
        raise SystemExit(f"Loopback fixture changed. Update the TURN variant for {original!r}")
    return text.replace(original, replacement)


def fixture(file):
    text = file.read_text().replace("@testable import PaeoniaApp", "")
    if file.stem == "CallLoopbackTests":
        # The offer/answer exchange, certificate check and decoded media expectations stay identical.
        text = replace_once(text, "CallIceServers(iceServers: [], relayOnly: false)", "try LocalTurn.servers()")
        text = replace_once(text, 'fields[7] == "host"', 'fields[7] == "relay"')
        text = replace_once(text, "let stats = await CallStatsSample.read(connection)\n        #expect(stats.mediaPath == .direct)",
                            "let stats = try await LocalTurn.selectedPath(connection)")
    write(target / file.name, text)


write(work / "Package.swift", f'''// swift-tools-version: 6.2
import PackageDescription
let framework = {json.dumps(str(web_rtc()))}
let package = Package(name: "Journey", platforms: [.macOS(.v15)], targets: [
    .testTarget(name: "CallTests", swiftSettings: [
        .defaultIsolation(MainActor.self), .enableUpcomingFeature("NonisolatedNonsendingByDefault"),
        .enableUpcomingFeature("InferIsolatedConformances"), .unsafeFlags(["-F", framework])
    ], linkerSettings: [
        .unsafeFlags(["-F", framework, "-Xlinker", "-rpath", "-Xlinker", framework]),
        .linkedFramework("LiveKitWebRTC")
    ])
])
''')
for name in ["CallLoopbackMedia", "CallLoopbackRoom", "CallLoopbackTests", "Encryption/EncryptionFixture"]:
    fixture(tests / (name + ".swift"))
link(Path(__file__).with_name("Turn.swift"))
for name in ["CallRelay", "CallSignalSeal", "CallSignal", "CallSignal+Together", "CallCameraFraming", "CallSDP",
             "CallCodecs", "CallStatsLog", "CallStatsSample+Line", "CallVoiceLevel", "CallQualityMeasures",
             "CallEncoderTrouble", "CallQualityReport", "CallFrameGate", "CallH265Encoder", "CallVideoRole",
             "CallTurns", "CallCameraLens", "CallUplink"]:
    link(calls / (name + ".swift"))
for name in ["PaeoniaEncryption", "ContentBinding", "ContentCipher", "ContentRetryStore", "EncryptionSession"]:
    link(Path("ios/PaeoniaShared/Encryption") / (name + ".swift"))
link(Path("ios/PaeoniaShared/URLSession+Paeonia.swift"))
link(app / "Services/Sync/NetworkPathSnapshot.swift")
for name in ["LiveFrameSeal", "WidgetLiveConnection"]:
    link(app / "Services/Widget" / (name + ".swift"))

# Extract wire types from files that also import UIKit, sensors and hardware capture code.
support = ["import Foundation", "import CoreGraphics", "import CryptoKit", "@preconcurrency import LiveKitWebRTC"]


def section(file, pattern):
    element = re.search(pattern, file.read_text(), re.M | re.S)
    if element is None:
        raise SystemExit(f"Missing host declaration in {file.name} for {pattern}")
    return element.group()


def model(file, name, until=None):
    definition = section(file, r"^nonisolated (?:struct|enum) " + name + r"\b.*?^}")
    support.append(definition if not until else definition[:definition.index(until)] + "\n}")


for name in ["CallCameraState", "CallTogether", "CallCapture"]:
    model(calls / "CallModels.swift", name)
for name in ["CallSleepMode", "CallSleepWire", "CallSleepTimer", "CallRest"]:
    model(calls / "CallSleep.swift", name)
model(calls / "CallBackend.swift", "CallIceServers")
model(calls / "CallCameraMode.swift", "CallCameraSending", "static let off")
model(app / "Features/Calls/CallSideways.swift", "CallTurn", "var angle:")
model(app / "Features/Calls/CallSideways.swift", "CallShareSideways")
model(app / "Features/Topics/Models/TopicRound.swift", "TopicRound")
model(app / "Features/Games/Models/GameKind.swift", "GameKind", "var name:")
model(app / "Services/Live/LiveQueryService.swift", "LiveBackoff")
support.append(section(Path("ios/PaeoniaShared/Encryption/EncryptionKeys.swift"),
                       r"^nonisolated extension String \{.*?^}"))
configuration = section(calls / "CallMediaSession.swift", r"^    static func peerConfiguration.*?^    }")
support.append("enum CallMediaSession {\n" + configuration + "\n}")
support.append(section(Path("ios/Scripts/call-media-probe.swift"), r"^nonisolated enum CallAudio \{.*\Z"))
support.append('''
// No fallback to a real account if the loopback connection drops.
nonisolated struct PaeoniaConvexClientProvider: Sendable {
    static let shared = Self()
    func client() throws -> Self { throw ContentProtectionError.locked }
    func mutation(_ name: String, args: [String: String]) async throws -> WidgetLiveTicket? {
        throw ContentProtectionError.locked
    }
}
nonisolated struct GameLiveEnvelopeTag: Decodable { let game: String }
nonisolated struct WidgetLiveMessage: Codable, Sendable {
    enum Kind: String, Codable, Sendable { case joined, welcome, left, live, liveEnd, ops, hello }
    var type: Kind
    var id: String?
    var peers: Int?
    var reason: String?
    var preparedUpserts: Data?
    var isWithinLimits: Bool { [Kind.welcome, .joined, .left].contains(type) }
    func decodeUpserts() -> Data? { nil }
}
''')
write(target / "Host.swift", "\n".join(support))
