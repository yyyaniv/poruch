import Foundation
import CoreGraphics
import ImageIO
import UniformTypeIdentifiers
import WebRTC

/// Converts one decoded WebRTC frame to a bounded, in-memory JPEG on explicit freeze.
enum FrozenFrame {
    static func jpeg(_ frame: RTCVideoFrame) -> Data? {
        let yuv = frame.buffer.toI420()
        let sourceWidth = Int(yuv.width), sourceHeight = Int(yuv.height)
        guard (1...4096).contains(sourceWidth), (1...4096).contains(sourceHeight) else { return nil }
        let ratio = min(1, 600.0 / Double(max(sourceWidth, sourceHeight)))
        let baseWidth = max(1, Int(Double(sourceWidth) * ratio))
        let baseHeight = max(1, Int(Double(sourceHeight) * ratio))
        let rotated = frame.rotation == ._90 || frame.rotation == ._270
        let width = rotated ? baseHeight : baseWidth
        let height = rotated ? baseWidth : baseHeight
        var rgba = [UInt8](repeating: 255, count: width * height * 4)
        for y in 0..<height {
            for x in 0..<width {
                let ux: Int, uy: Int
                switch frame.rotation {
                case ._90: ux = y; uy = baseHeight - 1 - x
                case ._180: ux = baseWidth - 1 - x; uy = baseHeight - 1 - y
                case ._270: ux = baseWidth - 1 - y; uy = x
                default: ux = x; uy = y
                }
                let sx = min(sourceWidth - 1, ux * sourceWidth / baseWidth)
                let sy = min(sourceHeight - 1, uy * sourceHeight / baseHeight)
                let yy = Double(yuv.dataY[sy * Int(yuv.strideY) + sx])
                let u = Double(yuv.dataU[(sy / 2) * Int(yuv.strideU) + sx / 2]) - 128
                let v = Double(yuv.dataV[(sy / 2) * Int(yuv.strideV) + sx / 2]) - 128
                let offset = (y * width + x) * 4
                rgba[offset] = UInt8(clamping: Int(yy + 1.402 * v))
                rgba[offset + 1] = UInt8(clamping: Int(yy - 0.344136 * u - 0.714136 * v))
                rgba[offset + 2] = UInt8(clamping: Int(yy + 1.772 * u))
            }
        }
        let data = Data(rgba)
        guard let provider = CGDataProvider(data: data as CFData),
              let image = CGImage(width: width, height: height, bitsPerComponent: 8, bitsPerPixel: 32,
                                  bytesPerRow: width * 4, space: CGColorSpaceCreateDeviceRGB(),
                                  bitmapInfo: CGBitmapInfo(rawValue: CGImageAlphaInfo.last.rawValue),
                                  provider: provider, decode: nil, shouldInterpolate: true, intent: .defaultIntent) else { return nil }
        for quality in [0.55, 0.35, 0.2] {
            let output = NSMutableData()
            guard let destination = CGImageDestinationCreateWithData(output, UTType.jpeg.identifier as CFString, 1, nil) else { return nil }
            CGImageDestinationAddImage(destination, image, [kCGImageDestinationLossyCompressionQuality: quality] as CFDictionary)
            guard CGImageDestinationFinalize(destination) else { return nil }
            if output.length <= 90_000 { return output as Data }
        }
        return nil
    }
}
