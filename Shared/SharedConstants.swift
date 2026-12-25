import Foundation
import CoreGraphics

/// Values shared by the host app and the ReplayKit broadcast extension.
///
/// If you change `appGroupID`, update the App Group capability in BOTH targets
/// and make sure the identifier you enter in Signing & Capabilities is exactly
/// the same value.
enum SharedConstants {
    static let appGroupID = "group.com.wxy2004.danmu"

    static let roiDefaultsKey = "danmu.roi"
    static let frameDirectoryName = "frames"
    static let latestIndexName = "latest.json"
    static let frameSlotCount = 3

    /// Frames older than this are considered stale and never OCR'd.
    static let maxFrameAge: TimeInterval = 1.0

    /// The broadcast extension's target capture rate.
    static let captureFPS: Double = 8.0

    /// Longest side the ROI is scaled to before publishing a frame.
    static let targetFrameWidth: CGFloat = 1080
}

extension UserDefaults {
    /// Shared defaults backed by the App Group. Falls back to standard defaults
    /// so the app can still launch in a misconfigured simulator build.
    static var shared: UserDefaults {
        UserDefaults(suiteName: SharedConstants.appGroupID) ?? .standard
    }
}
