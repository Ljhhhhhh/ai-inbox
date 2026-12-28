import CoreGraphics
import ImageIO
import UniformTypeIdentifiers
import XCTest
@testable import Fubiao

final class PhotoLocationTests: XCTestCase {
    /// 合成一张带位置和别的元数据的图；不用任何真实照片。
    private func picture(_ type: UTType, location: Bool = true) -> Data {
        let context = CGContext(data: nil, width: 64, height: 48, bitsPerComponent: 8, bytesPerRow: 0,
                                space: CGColorSpace(name: CGColorSpace.sRGB)!,
                                bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue)!
        for x in 0..<64 {
            for y in 0..<48 {
                context.setFillColor(red: CGFloat(x) / 64, green: CGFloat(y) / 48, blue: 0.4, alpha: 1)
                context.fill(CGRect(x: x, y: y, width: 1, height: 1))
            }
        }
        var properties: [CFString: Any] = [
            kCGImagePropertyExifDictionary: [kCGImagePropertyExifUserComment: "kept"],
            kCGImagePropertyTIFFDictionary: [kCGImagePropertyTIFFModel: "Synthetic"],
            kCGImagePropertyMakerAppleDictionary: ["33": 1.5],
            kCGImagePropertyOrientation: 6,
            kCGImageDestinationLossyCompressionQuality: 0.8,
        ]
        if location {
            properties[kCGImagePropertyGPSDictionary] = [
                kCGImagePropertyGPSLatitude: 31.2, kCGImagePropertyGPSLatitudeRef: "N",
                kCGImagePropertyGPSLongitude: 121.4, kCGImagePropertyGPSLongitudeRef: "E",
            ]
        }
        let out = NSMutableData()
        let destination = CGImageDestinationCreateWithData(out, type.identifier as CFString, 1, nil)!
        CGImageDestinationAddImage(destination, context.makeImage()!, properties as CFDictionary)
        XCTAssertTrue(CGImageDestinationFinalize(destination))
        return out as Data
    }

    private func source(_ data: Data) -> CGImageSource { CGImageSourceCreateWithData(data as CFData, nil)! }

    private func pixels(_ data: Data) -> Data {
        CGImageSourceCreateImageAtIndex(source(data), 0, nil)!.dataProvider!.data! as Data
    }

    func testRemovesLocationKeepingPixelsAndOtherMetadata() throws {
        for type in [UTType.jpeg, .heic, .png, .tiff] {
            let original = picture(type)
            XCTAssertTrue(PhotoLocation.hasLocation(source(original)), "\(type.identifier) 样本应带位置")
            guard case .removed(let clean) = PhotoLocation.strip(original) else {
                XCTFail("\(type.identifier) 没去掉位置")
                continue
            }
            XCTAssertFalse(PhotoLocation.hasLocation(source(clean)), type.identifier)
            XCTAssertEqual(pixels(clean), pixels(original), "\(type.identifier) 画面变了")
            XCTAssertEqual(CGImageSourceGetType(source(clean)) as String?, type.identifier)
            let kept = try XCTUnwrap(CGImageSourceCopyPropertiesAtIndex(source(clean), 0, nil) as? [CFString: Any])
            let tiff = kept[kCGImagePropertyTIFFDictionary] as? [CFString: Any]
            let exif = kept[kCGImagePropertyExifDictionary] as? [CFString: Any]
            XCTAssertEqual(tiff?[kCGImagePropertyTIFFModel] as? String, "Synthetic", type.identifier)
            XCTAssertEqual(exif?[kCGImagePropertyExifUserComment] as? String, "kept", type.identifier)
            XCTAssertNotNil(kept[kCGImagePropertyMakerAppleDictionary], type.identifier)
            XCTAssertEqual(kept[kCGImagePropertyOrientation] as? Int, 6, type.identifier)
        }
    }

    func testPictureWithoutLocationIsLeftAlone() {
        XCTAssertEqual(PhotoLocation.strip(picture(.jpeg, location: false)), .clean)
    }

    func testUnreadableDataIsReportedNotGuessed() {
        XCTAssertEqual(PhotoLocation.strip(Data("not a picture".utf8)), .unknown)
    }

    func testOnlyUnremovedLocationIsNoted() throws {
        let suite = "PhotoLocationTests-\(UUID().uuidString)"
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        let kept = UUID(), unknown = UUID(), removed = UUID()
        PhotoLocation.remember(.kept, for: kept, in: defaults)
        PhotoLocation.remember(.unknown, for: unknown, in: defaults)
        PhotoLocation.remember(.removed(Data()), for: removed, in: defaults)
        XCTAssertEqual(PhotoLocation.note(kept, in: defaults), "仍含位置")
        XCTAssertEqual(PhotoLocation.note(unknown, in: defaults), "可能仍含位置")
        XCTAssertNil(PhotoLocation.note(removed, in: defaults))
    }
}
