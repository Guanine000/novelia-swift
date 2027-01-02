import CoreGraphics
import CoreImage
import Testing
import UIKit
import YueduCoreText
import YueduCoreTextTypography

/// An app draws its own pictures through the package's public UIKit/AppKit bridge.
struct PlatformGraphicsConsumerTests {
    @Test func imageIsDrawnAtTheAskedSizeAndScale() throws {
        let image = PlatformGraphics.image(size: CGSize(width: 10, height: 6), scale: 3, opaque: true) {
            PlatformColor.red.setFill()
            UIRectFill(CGRect(x: 0, y: 0, width: 10, height: 6))
        }
        #expect(image.size == CGSize(width: 10, height: 6))
        let cgImage = try #require(image.cgImage)
        #expect(cgImage.width == 30)
        #expect(cgImage.height == 18)
        let rescaled = PlatformGraphics.image(image, scale: 1)
        #expect(rescaled.size == CGSize(width: 30, height: 18))
    }

    @Test func rescalingKeepsTheOrientation() throws {
        let upright = PlatformGraphics.image(size: CGSize(width: 4, height: 2), scale: 1) {}
        let cgImage = try #require(upright.cgImage)
        let rotated = UIImage(cgImage: cgImage, scale: 1, orientation: .right)
        let rescaled = PlatformGraphics.image(rotated, scale: 2)
        #expect(rescaled.imageOrientation == .right)
        #expect(rescaled.size == CGSize(width: 1, height: 2))
    }

    @Test func rescalingACoreImageImage() {
        let ciImage = CIImage(color: .red).cropped(to: CGRect(x: 0, y: 0, width: 100, height: 60))
        let rescaled = PlatformGraphics.image(UIImage(ciImage: ciImage, scale: 1, orientation: .up), scale: 2)
        #expect(rescaled.size == CGSize(width: 50, height: 30))
    }

    @Test func currentContextIsTheGivenContext() throws {
        let context = try #require(CGContext(data: nil, width: 4, height: 4, bitsPerComponent: 8, bytesPerRow: 16,
            space: CGColorSpaceCreateDeviceRGB(), bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue))
        var current: CGContext?
        PlatformGraphics.withCurrentContext(context) { current = UIGraphicsGetCurrentContext() }
        #expect(current === context)
        #expect(UIGraphicsGetCurrentContext() == nil)
    }
}
