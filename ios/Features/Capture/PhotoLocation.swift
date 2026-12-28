import Foundation
import ImageIO
import UniformTypeIdentifiers

/// 相册选来的照片在落盘前去掉 GPS。画面不重新压缩，别的元数据照旧。
/// 「文件」里选的和从别处分享进来的不经过这里。
enum PhotoLocation {
    enum Outcome: Equatable {
        case clean              // 本来就没有位置，原样用
        case removed(Data)
        case kept               // 有位置但去不掉，原样用
        case unknown            // 读不出来，没法确认
    }

    static func strip(_ data: Data) -> Outcome {
        guard let source = CGImageSourceCreateWithData(data as CFData, nil), let type = CGImageSourceGetType(source),
              CGImageSourceCopyPropertiesAtIndex(source, 0, nil) != nil else { return .unknown }
        guard hasLocation(source) else { return .clean }
        let count = CGImageSourceGetCount(source)
        let out = NSMutableData()
        guard let metadata = CGImageSourceCopyMetadataAtIndex(source, 0, nil),
              let destination = CGImageDestinationCreateWithData(out, type, count, nil) else { return .kept }
        if UTType(type as String)?.conforms(to: .png) == true {
            // 无损复制接口对 PNG 不起作用；PNG 本身无损，连元数据重写一遍像素不变。
            guard count == 1, let image = CGImageSourceCreateImageAtIndex(source, 0, nil),
                  let cleaned = withoutLocation(metadata) else { return .kept }
            CGImageDestinationAddImageAndMetadata(destination, image, cleaned, nil)
            guard CGImageDestinationFinalize(destination) else { return .kept }
        } else {
            let options: [CFString: Any] = [kCGImageDestinationMetadata: metadata, kCGImageMetadataShouldExcludeGPS: true]
            guard CGImageDestinationCopyImageSource(destination, source, options as CFDictionary, nil) else { return .kept }
        }
        // 做完再读一遍，没去干净就不算。
        guard let check = CGImageSourceCreateWithData(out, nil), CGImageSourceGetCount(check) == count,
              !hasLocation(check) else { return .kept }
        return .removed(out as Data)
    }

    static func hasLocation(_ source: CGImageSource) -> Bool {
        (0..<CGImageSourceGetCount(source)).contains { index in
            let properties = CGImageSourceCopyPropertiesAtIndex(source, index, nil) as? [CFString: Any]
            if properties?[kCGImagePropertyGPSDictionary] != nil { return true }
            guard let metadata = CGImageSourceCopyMetadataAtIndex(source, index, nil) else { return false }
            return !locationPaths(metadata).isEmpty
        }
    }

    private static func locationPaths(_ metadata: CGImageMetadata) -> [CFString] {
        var paths: [CFString] = []
        CGImageMetadataEnumerateTagsUsingBlock(metadata, nil, nil) { path, _ in
            if (path as String).contains(":GPS") { paths.append(path) }
            return true
        }
        return paths
    }

    private static func withoutLocation(_ metadata: CGImageMetadata) -> CGImageMetadata? {
        guard let copy = CGImageMetadataCreateMutableCopy(metadata) else { return nil }
        for path in locationPaths(metadata) { CGImageMetadataRemoveTagWithPath(copy, nil, path) }
        return copy
    }

    // MARK: - 没去掉的照片，本机记着，在附件上如实说

    private static let key = "attachment.location"

    static func note(_ id: UUID, in defaults: UserDefaults) -> String? {
        (defaults.dictionary(forKey: key) as? [String: String])?[id.uuidString]
    }

    static func remember(_ outcome: Outcome, for id: UUID, in defaults: UserDefaults) {
        let words: String? = switch outcome {
        case .kept: "仍含位置"
        case .unknown: "可能仍含位置"
        case .clean, .removed: nil
        }
        guard let words else { return }
        var all = defaults.dictionary(forKey: key) as? [String: String] ?? [:]
        all[id.uuidString] = words
        defaults.set(all, forKey: key)
    }
}
