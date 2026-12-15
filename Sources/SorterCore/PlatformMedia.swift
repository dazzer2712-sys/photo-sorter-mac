import Foundation
#if canImport(ImageIO)
import ImageIO
import CoreGraphics
#endif

/// Things that only exist on a Mac (Apple's image reader and Spotlight).
/// On other systems these return nil and the sorter simply uses the other methods.
public enum PlatformMedia {
    /// "Date taken" read with Apple's ImageIO (handles HEIC, PNG and anything else the Mac understands).
    public static func imageDate(atPath path: String) -> CaptureDate? {
        #if canImport(ImageIO)
        let url = URL(fileURLWithPath: path) as CFURL
        guard let src = CGImageSourceCreateWithURL(url, [kCGImageSourceShouldCache: false] as CFDictionary),
              let props = CGImageSourceCopyPropertiesAtIndex(src, 0, nil) as? [CFString: Any] else { return nil }
        let exif = props[kCGImagePropertyExifDictionary] as? [CFString: Any]
        let tiff = props[kCGImagePropertyTIFFDictionary] as? [CFString: Any]
        let candidates: [String?] = [
            exif?[kCGImagePropertyExifDateTimeOriginal] as? String,
            exif?[kCGImagePropertyExifDateTimeDigitized] as? String,
            tiff?[kCGImagePropertyTIFFDateTime] as? String,
        ]
        for c in candidates {
            if let c = c, var d = ExifReader.parseExifString(c) {
                if let ss = exif?[kCGImagePropertyExifSubsecTimeOriginal] as? String, let f = Double("0." + ss.trimmingCharacters(in: .whitespaces)) {
                    d.fraction = f
                }
                return d
            }
        }
        return nil
        #else
        return nil
        #endif
    }

    /// A small grey-scale copy of the picture (longest side `maxSide`), for judging sharpness.
    public static func greyThumbnail(atPath path: String, maxSide: Int = 512) -> (pixels: [UInt8], width: Int, height: Int)? {
        #if canImport(ImageIO)
        let url = URL(fileURLWithPath: path) as CFURL
        guard let src = CGImageSourceCreateWithURL(url, [kCGImageSourceShouldCache: false] as CFDictionary) else { return nil }
        let opts: [CFString: Any] = [
            kCGImageSourceCreateThumbnailFromImageAlways: true,
            kCGImageSourceCreateThumbnailWithTransform: true,
            kCGImageSourceThumbnailMaxPixelSize: maxSide,
            kCGImageSourceShouldCache: false,
        ]
        guard let img = CGImageSourceCreateThumbnailAtIndex(src, 0, opts as CFDictionary) else { return nil }
        let w = img.width, h = img.height
        guard w >= 16, h >= 16 else { return nil }
        var pixels = [UInt8](repeating: 0, count: w * h)
        let ok = pixels.withUnsafeMutableBytes { raw -> Bool in
            guard let ctx = CGContext(data: raw.baseAddress, width: w, height: h, bitsPerComponent: 8,
                                      bytesPerRow: w, space: CGColorSpaceCreateDeviceGray(),
                                      bitmapInfo: CGImageAlphaInfo.none.rawValue) else { return false }
            ctx.draw(img, in: CGRect(x: 0, y: 0, width: w, height: h))
            return true
        }
        return ok ? (pixels, w, h) : nil
        #else
        return nil
        #endif
    }

    /// Spotlight's "content created" date (used only for old video formats we can't read ourselves).
    public static func spotlightDate(atPath path: String) -> CaptureDate? {
        #if os(macOS)
        let p = Process()
        p.executableURL = URL(fileURLWithPath: "/usr/bin/mdls")
        p.arguments = ["-raw", "-name", "kMDItemContentCreationDate", path]
        let pipe = Pipe()
        p.standardOutput = pipe
        p.standardError = Pipe()
        do { try p.run() } catch { return nil }
        let data = pipe.fileHandleForReading.readDataToEndOfFile()
        p.waitUntilExit()
        guard let s = String(data: data, encoding: .utf8) else { return nil }
        // "2019-07-04 10:00:00 +0000"
        let parts = s.prefix(10).split(separator: "-")
        guard parts.count == 3, let y = Int(parts[0]), let m = Int(parts[1]), let d = Int(parts[2]) else { return nil }
        return CaptureDate(year: y, month: m, day: d)
        #else
        return nil
        #endif
    }

    /// Does the disk this folder is on look like NTFS? (to explain "read-only" in plain words)
    public static func volumeFormat(atPath path: String) -> String? {
        #if os(macOS)
        let url = URL(fileURLWithPath: path)
        return (try? url.resourceValues(forKeys: [.volumeLocalizedFormatDescriptionKey]))?.volumeLocalizedFormatDescription
        #else
        return nil
        #endif
    }
}

/// How sharp a picture looks: the variance of its Laplacian (edges). Higher = sharper.
public enum Sharpness {
    public static func laplacianVariance(grey: [UInt8], width w: Int, height h: Int) -> Double? {
        guard w >= 3, h >= 3, grey.count >= w * h else { return nil }
        var sum = 0.0, sumSq = 0.0
        var n = 0.0
        for y in 1..<(h - 1) {
            let r = y * w
            for x in 1..<(w - 1) {
                let c = Int(grey[r + x])
                let v = Int(grey[r + x - 1]) + Int(grey[r + x + 1]) + Int(grey[r - w + x]) + Int(grey[r + w + x]) - 4 * c
                let d = Double(v)
                sum += d; sumSq += d * d; n += 1
            }
        }
        guard n > 0 else { return nil }
        let mean = sum / n
        return sumSq / n - mean * mean
    }
}
