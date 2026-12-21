import Foundation
import CoreVideo
import ImageIO
import UniformTypeIdentifiers
import Testing
@testable import EvictLib

/// What a photo keeps when re-encoded to HEIC.
struct HEICTests {
    @Test(arguments: [nil, 600])
    func keepsMetadataAndOrientation(maxSide: Int?) throws {
        let out = try Transformer.heic(try photo(auxiliary: false), maxSide: maxSide)
        let source = try #require(CGImageSourceCreateWithURL(out as CFURL, nil))
        #expect(CGImageSourceGetType(source) as String? == UTType.heic.identifier)

        let props = try #require(CGImageSourceCopyPropertiesAtIndex(source, 0, nil) as? [CFString: Any])
        #expect(props[kCGImagePropertyPixelWidth] as? Int == (maxSide ?? 1200))
        #expect(props[kCGImagePropertyOrientation] as? Int == 6)
        let exif = props[kCGImagePropertyExifDictionary] as? [CFString: Any]
        #expect(exif?[kCGImagePropertyExifDateTimeOriginal] as? String == "2020:09:13 14:26:40")
        #expect(exif?[kCGImagePropertyExifOffsetTimeOriginal] as? String == "+02:00")
        #expect(exif?[kCGImagePropertyExifLensModel] as? String == "EvictLibTest")
        let gps = props[kCGImagePropertyGPSDictionary] as? [CFString: Any]
        #expect(gps?[kCGImagePropertyGPSLatitude] as? Double == 48.8566)
        let iptc = props[kCGImagePropertyIPTCDictionary] as? [CFString: Any]
        #expect(iptc?[kCGImagePropertyIPTCKeywords] as? [String] == ["beach"])
        let xmp = CGImageSourceCopyMetadataAtIndex(source, 0, nil)
        #expect(xmp.flatMap { CGImageMetadataCopyStringValueWithPath($0, nil, "photoshop:Headline" as CFString) } as String? == "Kept")
    }

    @Test func keepsHDRAndPortraitDataOrRefuses() throws {
        let src = try photo(auxiliary: true)
        do {
            let out = try Transformer.heic(src, maxSide: 600)
            let source = try #require(CGImageSourceCreateWithURL(out as CFURL, nil))
            for type in [kCGImageAuxiliaryDataTypeHDRGainMap, kCGImageAuxiliaryDataTypePortraitEffectsMatte] {
                #expect(CGImageSourceCopyAuxiliaryDataInfoAtIndex(source, 0, type) != nil, "\(type) lost")
            }
        } catch {
            // The simulator can't encode gain maps: refusing (and keeping the original) is right there, never a silent loss.
            #if targetEnvironment(simulator)
            #expect(error is Transformer.Failure)
            #else
            Issue.record(error)
            #endif
        }
    }

    /// A 1200×900 JPEG shot sideways, with EXIF, GPS, IPTC and XMP, and optionally an HDR gain map and a Portrait matte.
    private func photo(auxiliary: Bool) throws -> URL {
        let (w, h) = (1200, 900)
        let ctx = try #require(CGContext(data: nil, width: w, height: h, bitsPerComponent: 8, bytesPerRow: 0,
                                         space: CGColorSpaceCreateDeviceRGB(), bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue))
        ctx.setFillColor(red: 0.2, green: 0.5, blue: 0.8, alpha: 1)
        ctx.fill(CGRect(x: 0, y: 0, width: w / 2, height: h))
        let image = try #require(ctx.makeImage())

        let meta = CGImageMetadataCreateMutable()
        let set = { (dict: CFString, key: CFString, value: CFTypeRef) in
            _ = CGImageMetadataSetValueMatchingImageProperty(meta, dict, key, value)
        }
        set(kCGImagePropertyExifDictionary, kCGImagePropertyExifDateTimeOriginal, "2020:09:13 14:26:40" as CFString)
        set(kCGImagePropertyExifDictionary, kCGImagePropertyExifOffsetTimeOriginal, "+02:00" as CFString)
        set(kCGImagePropertyExifDictionary, kCGImagePropertyExifLensModel, "EvictLibTest" as CFString)
        set(kCGImagePropertyGPSDictionary, kCGImagePropertyGPSLatitude, 48.8566 as CFNumber)
        set(kCGImagePropertyGPSDictionary, kCGImagePropertyGPSLatitudeRef, "N" as CFString)
        set(kCGImagePropertyIPTCDictionary, kCGImagePropertyIPTCKeywords, ["beach"] as CFArray)
        CGImageMetadataSetValueWithPath(meta, nil, "photoshop:Headline" as CFString, "Kept" as CFString)

        let url = URL.temporaryDirectory.appending(path: UUID().uuidString + ".jpg")
        let dest = try #require(CGImageDestinationCreateWithURL(url as CFURL, UTType.jpeg.identifier as CFString, 1, nil))
        CGImageDestinationAddImageAndMetadata(dest, image, meta, [kCGImagePropertyOrientation: 6] as CFDictionary)
        if auxiliary {
            let gainMap = CGImageMetadataCreateMutable()
            CGImageMetadataRegisterNamespaceForPrefix(gainMap, "http://ns.apple.com/HDRGainMap/1.0/" as CFString, "HDRGainMap" as CFString, nil)
            CGImageMetadataSetValueWithPath(gainMap, nil, "HDRGainMap:HDRGainMapVersion" as CFString, 65536 as CFNumber)
            CGImageDestinationAddAuxiliaryDataInfo(dest, kCGImageAuxiliaryDataTypeHDRGainMap, mask(600, 450, gainMap))
            CGImageDestinationAddAuxiliaryDataInfo(dest, kCGImageAuxiliaryDataTypePortraitEffectsMatte, mask(600, 450, nil))
        }
        #expect(CGImageDestinationFinalize(dest))
        return url
    }

    private func mask(_ w: Int, _ h: Int, _ meta: CGImageMetadata?) -> CFDictionary {
        [kCGImageAuxiliaryDataInfoData: Data(repeating: 0x40, count: w * h),
         kCGImageAuxiliaryDataInfoDataDescription: ["Width": w, "Height": h, "BytesPerRow": w,
                                                    "PixelFormat": kCVPixelFormatType_OneComponent8],
         kCGImageAuxiliaryDataInfoMetadata: meta ?? CGImageMetadataCreateMutable()] as CFDictionary
    }
}
