import CoreGraphics
import Foundation

/// Where the sleep screen's clock sits for one minute. It goes in the black beside the partner's
/// video when it fits there, so it never covers the video, and anywhere on the screen otherwise.
/// Each minute it moves to another place in that room, and every few minutes to the next room, so
/// a screen that stays on all night never lights the same pixels for long.
nonisolated struct CallSleepClockPlace: Equatable {
    /// How long the clock stays in one band beside the video before it moves to the next.
    static let minutesPerRoom = 5

    var center: CGPoint
    /// The clock covers part of the partner's video, so it needs stronger words and black behind them.
    var isOverVideo: Bool

    /// The black bands that `video`, shown whole, leaves inside `safe`: left and right of an
    /// upright video on a wide screen, above and below a wide video on an upright one.
    static func rooms(beside video: CGRect?, in safe: CGRect) -> [CGRect] {
        guard let video else { return [] }
        return [
            CGRect(x: safe.minX, y: safe.minY, width: video.minX - safe.minX, height: safe.height),
            CGRect(x: video.maxX, y: safe.minY, width: safe.maxX - video.maxX, height: safe.height),
            CGRect(x: safe.minX, y: safe.minY, width: safe.width, height: video.minY - safe.minY),
            CGRect(x: safe.minX, y: video.maxY, width: safe.width, height: safe.maxY - video.maxY),
        ].filter { $0.width > 0 && $0.height > 0 }
    }

    /// `clock` is the clock's size with its margin, `safe` the screen inside its safe area and
    /// `video` the partner's video on the same screen, or nil while it doesn't show.
    init(at date: Date, clock: CGSize, safe: CGRect, video: CGRect?) {
        let minute = max(0, Int(date.timeIntervalSince1970 / 60))
        let beside = Self.rooms(beside: video, in: safe)
            .filter { $0.width >= clock.width && $0.height >= clock.height }
        let room = beside.isEmpty ? safe : beside[(minute / Self.minutesPerRoom) % beside.count]
        // Points of the R2 sequence, which cover a room evenly however many minutes pass.
        let along = (Double(minute) * 0.7548776662).truncatingRemainder(dividingBy: 1)
        let down = (Double(minute) * 0.5698402910).truncatingRemainder(dividingBy: 1)
        center = CGPoint(
            x: room.midX + max(0, room.width - clock.width) * (along - 0.5),
            y: room.midY + max(0, room.height - clock.height) * (down - 0.5))
        let rect = CGRect(
            x: center.x - clock.width / 2, y: center.y - clock.height / 2, width: clock.width, height: clock.height)
        isOverVideo = video?.intersects(rect) ?? false
    }
}
