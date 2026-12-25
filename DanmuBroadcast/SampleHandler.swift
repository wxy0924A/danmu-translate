import Foundation
import ReplayKit
import CoreImage
import CoreMedia
import CoreVideo
import CoreGraphics

/// ReplayKit extension. It only moves pixels: crop the user-defined band, scale
/// it, convert to BGRA and publish into the App Group ring. No OCR or network
/// work happens here, which keeps the extension's memory footprint small.
final class SampleHandler: RPBroadcastSampleHandler {
    private let renderQueue = DispatchQueue(label: "com.example.danmu.broadcast.render", qos: .userInitiated)

    private var ring: SharedFrameRing?
    private let ciContext = CIContext(options: [.cacheIntermediates: false])
    private let colorSpace = CGColorSpaceCreateDeviceRGB()

    private var sequence: UInt64 = 0
    private var lastPublishTime: TimeInterval = 0
    private var lastROIRead: TimeInterval = 0
    private var roi = ROIConfig()
    private let frameInterval = 1.0 / SharedConstants.captureFPS

    override func broadcastStarted(withSetupInfo setupInfo: [String: NSObject]?) {
        guard let ring = SharedFrameRing() else {
            let error = NSError(
                domain: "DanmuBroadcast",
                code: 1001,
                userInfo: [NSLocalizedDescriptionKey: "App Group 未配置。请在主 App 与广播扩展中使用相同的 App Group。"]
            )
            finishBroadcastWithError(error)
            return
        }
        self.ring = ring
        roi = ROIConfig.load()
        lastROIRead = Date().timeIntervalSince1970
    }

    override func broadcastFinished() {
        ring = nil
    }

    override func processSampleBuffer(_ sampleBuffer: CMSampleBuffer, with sampleBufferType: RPSampleBufferType) {
        guard sampleBufferType == .video else { return }
        renderQueue.async { [weak self] in
            self?.processVideo(sampleBuffer)
        }
    }

    private func processVideo(_ sampleBuffer: CMSampleBuffer) {
        let now = Date().timeIntervalSince1970
        guard now - lastPublishTime >= frameInterval - 0.004 else { return }
        guard let ring = ring,
              let pixelBuffer = CMSampleBufferGetImageBuffer(sampleBuffer)
        else {
            return
        }

        if now - lastROIRead >= 0.5 {
            roi = ROIConfig.load()
            lastROIRead = now
        }

        let source = CIImage(cvPixelBuffer: pixelBuffer)
        let extent = source.extent
        guard extent.width > 1, extent.height > 1 else { return }

        let normalized = roi.clamped()
        var crop = CGRect(
            x: extent.minX + normalized.x * extent.width,
            y: extent.minY + (1.0 - normalized.y - normalized.height) * extent.height,
            width: normalized.width * extent.width,
            height: normalized.height * extent.height
        ).integral
        crop = crop.intersection(extent)
        guard crop.width > 1, crop.height > 1 else { return }

        let cropped = source
            .cropped(to: crop)
            .transformed(by: CGAffineTransform(translationX: -crop.minX, y: -crop.minY))

        let scale = SharedConstants.targetFrameWidth / crop.width
        let scaled = cropped.transformed(by: CGAffineTransform(scaleX: scale, y: scale))
        let width = max(2, Int(scaled.extent.width.rounded()))
        let height = max(2, Int(scaled.extent.height.rounded()))

        var output: CVPixelBuffer?
        let attributes: [String: Any] = [
            kCVPixelBufferCGImageCompatibilityKey as String: true,
            kCVPixelBufferCGBitmapContextCompatibilityKey as String: true,
            kCVPixelBufferIOSurfacePropertiesKey as String: [String: Any]()
        ]
        let createStatus = CVPixelBufferCreate(
            kCFAllocatorDefault,
            width,
            height,
            kCVPixelFormatType_32BGRA,
            attributes as CFDictionary,
            &output
        )
        guard createStatus == kCVReturnSuccess, let outBuffer = output else { return }

        let renderBounds = CGRect(x: 0, y: 0, width: width, height: height)
        ciContext.render(scaled, to: outBuffer, bounds: renderBounds, colorSpace: colorSpace)

        sequence &+= 1
        do {
            try ring.publish(pixelBuffer: outBuffer, sequence: sequence, timestamp: now)
            lastPublishTime = now
        } catch {
            NSLog("DanmuBroadcast publish failed: %@", error.localizedDescription)
        }
    }
}
