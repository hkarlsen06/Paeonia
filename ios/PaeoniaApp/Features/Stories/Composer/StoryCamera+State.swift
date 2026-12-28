import AVFoundation
import os
import UIKit
import VideoToolbox

/// What the story camera tells its viewfinder.
nonisolated extension StoryCamera {
    /// What the viewfinder can show.
    enum Availability: Equatable, Sendable {
        case unknown
        case ready
        /// The person turned camera access off in Settings.
        case denied
        /// No camera, such as in the simulator.
        case unavailable
    }

    /// What happened to a camera that should run.
    enum Interruption: Sendable {
        /// iOS has the camera, such as for a video call.
        case taken
        case givenBack
        /// The camera broke down and stays off until it is started again.
        case broken
    }

    /// What the camera in use lets the person change.
    struct Controls: Equatable, Sendable {
        /// Only the back camera has a flashlight.
        var hasTorch = false
        /// Starts at the main lens. Nil when the camera can't zoom.
        var zoom: CameraZoom?
    }
}

// MARK: - The still that stands in for a photo

nonisolated extension StoryCamera {
    /// One frame as it comes from the camera, with what turns it the way the viewfinder shows it.
    struct Frame {
        let pixels: CVPixelBuffer
        /// What is left to turn the frame, in degrees clockwise.
        let angle: Int
        let isMirrored: Bool

        /// Both angles are in degrees clockwise from how the sensor sits in the phone. iOS may turn frames
        /// before it hands them out: the front camera of an iPhone 18 sits upright, and its frames come
        /// turned 270 degrees, so that they lie on their side like the other cameras' frames.
        static func angle(ofViewfinder viewfinder: CGFloat, ofFrame frame: CGFloat) -> Int {
            ((Int(viewfinder - frame) % 360) + 360) % 360
        }

        var orientation: UIImage.Orientation {
            switch angle {
            case 90: isMirrored ? .leftMirrored : .right
            case 180: isMirrored ? .downMirrored : .down
            case 270: isMirrored ? .rightMirrored : .left
            default: isMirrored ? .upMirrored : .up
            }
        }
    }

    /// What the viewfinder shows right now, at the video's size. It takes a few milliseconds. Nil
    /// before the camera's first frame.
    func still() -> UIImage? {
        guard let frame = latestFrame.withLockUnchecked({ $0 }) else { return nil }
        var picture: CGImage?
        VTCreateCGImageFromCVPixelBuffer(frame.pixels, options: nil, imageOut: &picture)
        return picture.map { UIImage(cgImage: $0, scale: 1, orientation: frame.orientation) }
    }
}
