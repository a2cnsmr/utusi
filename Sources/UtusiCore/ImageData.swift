import Foundation
import ImageIO
import UniformTypeIdentifiers

enum ImageData {
    static func size(of data: Data) -> (width: Int, height: Int)? {
        guard let source = CGImageSourceCreateWithData(data as CFData, nil),
              let p = CGImageSourceCopyPropertiesAtIndex(source, 0, nil) as? [CFString: Any],
              let w = p[kCGImagePropertyPixelWidth] as? Int, let h = p[kCGImagePropertyPixelHeight] as? Int,
              w > 0, h > 0 else { return nil }
        return (w, h)
    }

    /// PNG はそのまま、それ以外（TIFF）は PNG に変換する。DPI と色空間は引き継ぐ
    static func png(from data: Data) -> Data? {
        guard let source = CGImageSourceCreateWithData(data as CFData, nil),
              CGImageSourceGetCount(source) > 0 else { return nil }
        if CGImageSourceGetType(source) as String? == UTType.png.identifier { return data }
        return encode { CGImageDestinationAddImageFromSource($0, source, 0, nil) }
    }

    static func thumbnail(from data: Data, maxPixel: Int = 256) -> Data? {
        let options: [CFString: Any] = [
            kCGImageSourceCreateThumbnailFromImageAlways: true,
            kCGImageSourceCreateThumbnailWithTransform: true,
            kCGImageSourceThumbnailMaxPixelSize: maxPixel,
        ]
        guard let source = CGImageSourceCreateWithData(data as CFData, nil),
              let image = CGImageSourceCreateThumbnailAtIndex(source, 0, options as CFDictionary) else { return nil }
        return encode { CGImageDestinationAddImage($0, image, nil) }
    }

    private static func encode(_ add: (CGImageDestination) -> Void) -> Data? {
        let out = NSMutableData()
        guard let d = CGImageDestinationCreateWithData(out, UTType.png.identifier as CFString, 1, nil) else { return nil }
        add(d)
        return CGImageDestinationFinalize(d) ? out as Data : nil
    }
}
