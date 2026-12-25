import Foundation
import CoreGraphics

/// Normalized rectangle (0...1, UIKit top-left origin) that describes the fixed
/// danmaku band on the phone screen.
struct ROIConfig: Codable, Equatable, Sendable {
    var x: Double
    var y: Double
    var width: Double
    var height: Double

    static let minimumWidth = 0.30
    static let minimumHeight = 0.08

    init(x: Double = 0.05, y: Double = 0.54, width: Double = 0.90, height: Double = 0.22) {
        self.x = x
        self.y = y
        self.width = width
        self.height = height
    }

    var cgRect: CGRect {
        CGRect(x: CGFloat(x), y: CGFloat(y), width: CGFloat(width), height: CGFloat(height))
    }

    /// Keeps the rectangle inside the screen and above the minimum usable size.
    func clamped() -> ROIConfig {
        let nx = min(max(x, 0), 1 - Self.minimumWidth)
        let ny = min(max(y, 0), 1 - Self.minimumHeight)
        let nw = min(max(width, Self.minimumWidth), 1 - nx)
        let nh = min(max(height, Self.minimumHeight), 1 - ny)
        return ROIConfig(x: nx, y: ny, width: nw, height: nh)
    }

    static func load(from defaults: UserDefaults = .shared) -> ROIConfig {
        guard let data = defaults.data(forKey: SharedConstants.roiDefaultsKey),
              let decoded = try? JSONDecoder().decode(ROIConfig.self, from: data)
        else {
            return ROIConfig()
        }
        return decoded.clamped()
    }

    func save(to defaults: UserDefaults = .shared) {
        guard let data = try? JSONEncoder().encode(clamped()) else { return }
        defaults.set(data, forKey: SharedConstants.roiDefaultsKey)
    }
}
