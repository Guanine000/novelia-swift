import CoreGraphics
import Testing
import UIKit
import YueduCoreTextTypography

/// The helpers an app uses to bridge UIKit and AppKit, through the public API only.
@Suite("Platform shims public API")
struct PlatformShimsPublicAPITests {
    @Test("A colour's RGBA channels come back as UIKit reports them")
    func rgbaChannels() throws {
        let rgba = try #require(PlatformColor(red: 0.2, green: 0.4, blue: 0.6, alpha: 0.8).platformRGBA())
        #expect(abs(rgba.red - 0.2) < 0.0001)
        #expect(abs(rgba.green - 0.4) < 0.0001)
        #expect(abs(rgba.blue - 0.6) < 0.0001)
        #expect(abs(rgba.alpha - 0.8) < 0.0001)
    }

    @Test("A descriptor resolves to a font of the asked size")
    func resolvingDescriptor() {
        let descriptor = PlatformFont.systemFont(ofSize: 12).fontDescriptor
        let font = PlatformFont.resolving(descriptor, size: 21)
        #expect(font.pointSize == 21)
        #expect(!descriptor.platformPostscriptName.isEmpty)
    }

    @Test("Bold and italic traits keep UIKit's names")
    func symbolicTraits() {
        let descriptor = PlatformFont.systemFont(ofSize: 12).fontDescriptor
        let bold = descriptor.withSymbolicTraitsIfAvailable(.traitBold)
        #expect(bold?.symbolicTraits.contains(.traitBold) == true)
    }
}
