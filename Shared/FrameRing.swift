import Foundation
import CoreVideo
import CoreGraphics

/// Written at the front of every slot file.
struct FrameMetadata: Codable, Sendable {
    let sequence: UInt64
    let timestamp: TimeInterval
    let width: Int
    let height: Int
    let bytesPerRow: Int
}

/// Tiny index file that points at the newest slot.
struct FrameIndex: Codable, Sendable {
    let slot: Int
    let sequence: UInt64
    let timestamp: TimeInterval
}

struct SharedFrame: Sendable {
    let metadata: FrameMetadata
    let pixels: Data

    /// The published format is BGRA (little-endian, premultiplied first).
    func makeCGImage() -> CGImage? {
        let required = metadata.bytesPerRow * metadata.height
        guard metadata.width > 0, metadata.height > 0, pixels.count >= required else { return nil }
        guard let provider = CGDataProvider(data: pixels as CFData) else { return nil }
        let bitmapInfo = CGBitmapInfo(
            rawValue: CGImageAlphaInfo.premultipliedFirst.rawValue | CGBitmapInfo.byteOrder32Little.rawValue
        )
        return CGImage(
            width: metadata.width,
            height: metadata.height,
            bitsPerComponent: 8,
            bitsPerPixel: 32,
            bytesPerRow: metadata.bytesPerRow,
            space: CGColorSpaceCreateDeviceRGB(),
            bitmapInfo: bitmapInfo,
            provider: provider,
            decode: nil,
            shouldInterpolate: true,
            intent: .defaultIntent
        )
    }
}

enum FrameRingError: Error, LocalizedError {
    case noContainer
    case invalidPixelBuffer
    case badHeader
    case writeFailed

    var errorDescription: String? {
        switch self {
        case .noContainer:
            return "App Group 不可用，请在两个 Target 中配置相同的 App Group。"
        case .invalidPixelBuffer:
            return "采集到的画面格式无效。"
        case .badHeader:
            return "画面缓存文件头损坏。"
        case .writeFailed:
            return "画面缓存写入失败。"
        }
    }
}

/// Three-slot lock-free-ish file ring in the App Group container.
///
/// Writer: one producer (broadcast extension) writes a slot atomically, then
/// writes `latest.json` atomically. Reader: the app reads index, then the slot
/// and verifies the sequence number, retrying if the producer rotated the slot.
final class SharedFrameRing {
    let directory: URL
    private let indexURL: URL
    private let slotURLs: [URL]

    init?(appGroupID: String = SharedConstants.appGroupID) {
        guard let container = FileManager.default.containerURL(
            forSecurityApplicationGroupIdentifier: appGroupID
        ) else {
            return nil
        }
        let dir = container.appendingPathComponent(SharedConstants.frameDirectoryName, isDirectory: true)
        do {
            try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        } catch {
            return nil
        }
        directory = dir
        indexURL = dir.appendingPathComponent(SharedConstants.latestIndexName)
        slotURLs = (0..<SharedConstants.frameSlotCount).map {
            dir.appendingPathComponent("slot-\($0).bin")
        }
    }

    /// Removes the index and slots. Broadcast remains free to publish again.
    func reset() {
        try? FileManager.default.removeItem(at: indexURL)
        for url in slotURLs {
            try? FileManager.default.removeItem(at: url)
        }
    }

    /// Publishes one BGRA pixel buffer. Call this from a single writer queue.
    func publish(
        pixelBuffer: CVPixelBuffer,
        sequence: UInt64,
        timestamp: TimeInterval = Date().timeIntervalSince1970
    ) throws {
        CVPixelBufferLockBaseAddress(pixelBuffer, .readOnly)
        defer { CVPixelBufferUnlockBaseAddress(pixelBuffer, .readOnly) }

        guard let base = CVPixelBufferGetBaseAddress(pixelBuffer) else {
            throw FrameRingError.invalidPixelBuffer
        }
        let width = CVPixelBufferGetWidth(pixelBuffer)
        let height = CVPixelBufferGetHeight(pixelBuffer)
        let bytesPerRow = CVPixelBufferGetBytesPerRow(pixelBuffer)
        guard width > 0, height > 0, bytesPerRow >= width * 4 else {
            throw FrameRingError.invalidPixelBuffer
        }

        let metadata = FrameMetadata(
            sequence: sequence,
            timestamp: timestamp,
            width: width,
            height: height,
            bytesPerRow: bytesPerRow
        )
        let headerData = try JSONEncoder().encode(metadata)
        let byteCount = bytesPerRow * height

        var payload = Data(capacity: 4 + headerData.count + byteCount)
        var bigEndianLength = UInt32(headerData.count).bigEndian
        withUnsafeBytes(of: &bigEndianLength) { payload.append(contentsOf: $0) }
        payload.append(headerData)
        payload.append(base.assumingMemoryBound(to: UInt8.self), count: byteCount)

        let slot = Int(sequence % UInt64(SharedConstants.frameSlotCount))
        guard slot < slotURLs.count else { throw FrameRingError.writeFailed }
        try payload.write(to: slotURLs[slot], options: [.atomic])

        let index = FrameIndex(slot: slot, sequence: sequence, timestamp: timestamp)
        let indexData = try JSONEncoder().encode(index)
        try indexData.write(to: indexURL, options: [.atomic])
    }

    /// Returns the newest complete frame if it is younger than `maxAge`.
    /// Retries when the writer rotated the slot while we were reading it.
    func latest(maxAge: TimeInterval = SharedConstants.maxFrameAge) -> SharedFrame? {
        for _ in 0..<3 {
            guard let indexData = try? Data(contentsOf: indexURL),
                  let index = try? JSONDecoder().decode(FrameIndex.self, from: indexData),
                  index.slot >= 0, index.slot < slotURLs.count,
                  Date().timeIntervalSince1970 - index.timestamp <= maxAge
            else {
                return nil
            }
            guard let slotData = try? Data(contentsOf: slotURLs[index.slot]),
                  slotData.count > 4,
                  let headerLength = Self.readUInt32BE(slotData, at: 0)
            else {
                continue
            }
            let headerLengthInt = Int(headerLength)
            let pixelsStart = 4 + headerLengthInt
            guard headerLengthInt > 0, headerLengthInt < 64 * 1024, pixelsStart < slotData.count else {
                continue
            }
            let headerData = slotData.subdata(in: 4..<pixelsStart)
            guard let metadata = try? JSONDecoder().decode(FrameMetadata.self, from: headerData),
                  metadata.sequence == index.sequence,
                  metadata.width > 0, metadata.height > 0,
                  metadata.bytesPerRow >= metadata.width * 4
            else {
                continue
            }
            let needed = metadata.bytesPerRow * metadata.height
            guard slotData.count - pixelsStart >= needed else { continue }
            let pixels = slotData.subdata(in: pixelsStart..<(pixelsStart + needed))
            return SharedFrame(metadata: metadata, pixels: pixels)
        }
        return nil
    }

    private static func readUInt32BE(_ data: Data, at offset: Int) -> UInt32? {
        guard offset >= 0, offset + 4 <= data.count else { return nil }
        var value: UInt32 = 0
        data.withUnsafeBytes { raw in
            let bytes = raw.bindMemory(to: UInt8.self)
            value = (UInt32(bytes[offset]) << 24)
                | (UInt32(bytes[offset + 1]) << 16)
                | (UInt32(bytes[offset + 2]) << 8)
                | UInt32(bytes[offset + 3])
        }
        return value
    }
}
