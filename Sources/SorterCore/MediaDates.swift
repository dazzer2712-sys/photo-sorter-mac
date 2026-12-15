import Foundation

/// A date and time as written inside a photo (no time zone, just the numbers).
public struct CaptureDate: Equatable, Sendable {
    public var year: Int, month: Int, day: Int
    public var hour: Int, minute: Int, second: Int
    public var fraction: Double   // 0..<1, from the sub-second field when the camera wrote one

    public init(year: Int, month: Int, day: Int, hour: Int = 0, minute: Int = 0, second: Int = 0, fraction: Double = 0) {
        self.year = year; self.month = month; self.day = day
        self.hour = hour; self.minute = minute; self.second = second; self.fraction = fraction
    }

    public var ym: String { String(format: "%04d-%02d", year, month) }

    /// Seconds since 1970 if the numbers were UTC. Only used to measure gaps between two photos.
    public var naiveSeconds: Double {
        Double(DateMath.daysFromCivil(year, month, day)) * 86400
            + Double(hour * 3600 + minute * 60 + second) + fraction
    }

    public var stamp: String {
        String(format: "%04d-%02d-%02d %02d.%02d.%02d", year, month, day, hour, minute, second)
    }

    /// Is this a believable date for a photo?
    public func isPlausible(thisYear: Int) -> Bool {
        year >= 1990 && year <= thisYear + 1 && month >= 1 && month <= 12 && day >= 1 && day <= 31
    }
}

enum DateMath {
    static func daysFromCivil(_ y0: Int, _ m: Int, _ d: Int) -> Int {
        let y = m <= 2 ? y0 - 1 : y0
        let era = (y >= 0 ? y : y - 399) / 400
        let yoe = y - era * 400
        let mp = (m + 9) % 12
        let doy = (153 * mp + 2) / 5 + d - 1
        let doe = yoe * 365 + yoe / 4 - yoe / 100 + doy
        return era * 146097 + doe - 719468
    }

    static func civilFromDays(_ z0: Int) -> (Int, Int, Int) {
        let z = z0 + 719468
        let era = (z >= 0 ? z : z - 146096) / 146097
        let doe = z - era * 146097
        let yoe = (doe - doe / 1460 + doe / 36524 - doe / 146096) / 365
        let y = yoe + era * 400
        let doy = doe - (365 * yoe + yoe / 4 - yoe / 100)
        let mp = (5 * doy + 2) / 153
        let d = doy - (153 * mp + 2) / 5 + 1
        let m = mp < 10 ? mp + 3 : mp - 9
        return (m <= 2 ? y + 1 : y, m, d)
    }

    static func thisYear() -> Int {
        Calendar(identifier: .gregorian).component(.year, from: Date())
    }

    /// Year and month of a moment in the Mac's own time zone.
    static func localCapture(_ date: Date) -> CaptureDate {
        var cal = Calendar(identifier: .gregorian)
        cal.timeZone = TimeZone.current
        let c = cal.dateComponents([.year, .month, .day, .hour, .minute, .second], from: date)
        return CaptureDate(year: c.year ?? 1970, month: c.month ?? 1, day: c.day ?? 1,
                           hour: c.hour ?? 0, minute: c.minute ?? 0, second: c.second ?? 0)
    }
}

// MARK: - Photo date (EXIF), read directly from the file

/// Reads the "date taken" from JPEG files and TIFF-style raw files (CR2, NEF, ARW, DNG...).
/// Written in plain Swift so it behaves the same everywhere.
public enum ExifReader {
    public static func captureDate(atPath path: String) throws -> CaptureDate? {
        guard let fh = FileHandle(forReadingAtPath: path) else { throw SorterError.cannotRead(path) }
        defer { try? fh.close() }
        let head = (try? fh.read(upToCount: 4 * 1024 * 1024)) ?? Data()
        return captureDate(from: [UInt8](head))
    }

    public static func captureDate(from bytes: [UInt8]) -> CaptureDate? {
        guard bytes.count > 12 else { return nil }
        if bytes[0] == 0xFF && bytes[1] == 0xD8 {
            // JPEG: walk the segments until we find the Exif one.
            var i = 2
            while i + 4 <= bytes.count {
                guard bytes[i] == 0xFF else { return nil }
                var marker = bytes[i + 1]
                while marker == 0xFF && i + 2 < bytes.count { i += 1; marker = bytes[i + 1] }
                if marker == 0xD8 || marker == 0x01 || (marker >= 0xD0 && marker <= 0xD7) { i += 2; continue }
                if marker == 0xDA || marker == 0xD9 { return nil }
                let len = Int(bytes[i + 2]) << 8 | Int(bytes[i + 3])
                if len < 2 { return nil }
                if marker == 0xE1, i + 4 + 6 <= bytes.count,
                   bytes[i + 4] == 0x45, bytes[i + 5] == 0x78, bytes[i + 6] == 0x69, bytes[i + 7] == 0x66 { // "Exif"
                    let start = i + 10
                    let end = min(bytes.count, i + 2 + len)
                    if start < end, let d = parseTiff(Array(bytes[start..<end])) { return d }
                }
                i += 2 + len
            }
            return nil
        }
        return parseTiff(bytes)
    }

    private struct Reader {
        let b: [UInt8]; let little: Bool
        func u16(_ o: Int) -> Int? {
            guard o >= 0, o + 2 <= b.count else { return nil }
            return little ? Int(b[o]) | Int(b[o+1]) << 8 : Int(b[o]) << 8 | Int(b[o+1])
        }
        func u32(_ o: Int) -> Int? {
            guard o >= 0, o + 4 <= b.count else { return nil }
            return little
                ? Int(b[o]) | Int(b[o+1]) << 8 | Int(b[o+2]) << 16 | Int(b[o+3]) << 24
                : Int(b[o]) << 24 | Int(b[o+1]) << 16 | Int(b[o+2]) << 8 | Int(b[o+3])
        }
        /// All entries of one directory: tag -> (type, count, position of the value bytes)
        func ifd(_ off: Int) -> [Int: (type: Int, count: Int, valueAt: Int)] {
            var out: [Int: (type: Int, count: Int, valueAt: Int)] = [:]
            guard let n = u16(off), n < 2000 else { return out }
            for k in 0..<n {
                let e = off + 2 + k * 12
                guard let tag = u16(e), let type = u16(e + 2), let count = u32(e + 4) else { break }
                let size = [0, 1, 1, 2, 4, 8, 1, 1, 2, 4, 8, 4, 8][min(type, 12)] * count
                let valueAt = size <= 4 ? e + 8 : (u32(e + 8) ?? -1)
                out[tag] = (type, count, valueAt)
            }
            return out
        }
        func ascii(_ v: (type: Int, count: Int, valueAt: Int)) -> String? {
            guard v.type == 2, v.count > 0, v.valueAt >= 0, v.valueAt + v.count <= b.count else { return nil }
            let slice = b[v.valueAt..<(v.valueAt + v.count)].prefix { $0 != 0 }
            return String(bytes: slice, encoding: .ascii)
        }
    }

    static func parseTiff(_ b: [UInt8]) -> CaptureDate? {
        guard b.count >= 12 else { return nil }
        let little: Bool
        if b[0] == 0x49 && b[1] == 0x49 { little = true } else if b[0] == 0x4D && b[1] == 0x4D { little = false } else { return nil }
        let r = Reader(b: b, little: little)
        guard let magic = r.u16(2), magic == 42 || magic == 0x4F52 || magic == 0x5352, let ifd0 = r.u32(4) else { return nil }
        let main = r.ifd(ifd0)
        var exif: [Int: (type: Int, count: Int, valueAt: Int)] = [:]
        if let p = main[0x8769], let off = r.u32(p.valueAt) { exif = r.ifd(off) }

        func sub(_ s: String?) -> Double {
            guard let s = s?.trimmingCharacters(in: .whitespaces), !s.isEmpty, s.allSatisfy({ $0.isNumber }) else { return 0 }
            return Double("0." + s) ?? 0
        }
        for tag in [0x9003, 0x9004] {
            if let v = exif[tag], let s = r.ascii(v), var d = parseExifString(s) {
                if tag == 0x9003, let ss = exif[0x9291] { d.fraction = sub(r.ascii(ss)) }
                return d
            }
        }
        if let v = main[0x0132], let s = r.ascii(v), let d = parseExifString(s) { return d }
        return nil
    }

    /// "2019:07:04 10:00:00" -> CaptureDate. Rejects the all-zero "no date" values.
    public static func parseExifString(_ s: String) -> CaptureDate? {
        let digits = s.unicodeScalars.filter { $0.value >= 48 && $0.value <= 57 }.map { Int($0.value - 48) }
        guard digits.count >= 14 else { return nil }
        func num(_ a: Int, _ n: Int) -> Int { digits[a..<(a + n)].reduce(0) { $0 * 10 + $1 } }
        let d = CaptureDate(year: num(0, 4), month: num(4, 2), day: num(6, 2), hour: num(8, 2), minute: num(10, 2), second: num(12, 2))
        guard d.year > 0, d.month >= 1, d.month <= 12, d.day >= 1, d.day <= 31, d.hour < 25, d.minute < 60, d.second < 61 else { return nil }
        return d
    }
}

// MARK: - Video date (MOV / MP4 / M4V / 3GP)

public enum VideoDateReader {
    /// The "movie created" time stored in the file's mvhd box (seconds since 1904, in UTC).
    public static func creationDate(atPath path: String) throws -> Date? {
        guard let fh = FileHandle(forReadingAtPath: path) else { throw SorterError.cannotRead(path) }
        defer { try? fh.close() }
        let fileSize = Int((try? fh.seekToEnd()) ?? 0)
        var offset = 0
        var hops = 0
        while offset + 8 <= fileSize && hops < 200 {
            hops += 1
            try fh.seek(toOffset: UInt64(offset))
            guard let h = try fh.read(upToCount: 16), h.count >= 8 else { return nil }
            let bytes = [UInt8](h)
            var size = Int(bytes[0]) << 24 | Int(bytes[1]) << 16 | Int(bytes[2]) << 8 | Int(bytes[3])
            let type = String(bytes: bytes[4..<8], encoding: .isoLatin1) ?? ""
            var headerLen = 8
            if size == 1 {
                guard bytes.count >= 16 else { return nil }
                size = 0
                for k in 8..<16 { size = size << 8 | Int(bytes[k]) }
                headerLen = 16
            } else if size == 0 {
                size = fileSize - offset
            }
            if size < headerLen { return nil }
            if type == "moov" {
                return try mvhd(fh, from: offset + headerLen, to: min(fileSize, offset + size))
            }
            offset += size
        }
        return nil
    }

    private static func mvhd(_ fh: FileHandle, from start: Int, to end: Int) throws -> Date? {
        var offset = start
        var hops = 0
        while offset + 8 <= end && hops < 200 {
            hops += 1
            try fh.seek(toOffset: UInt64(offset))
            guard let h = try fh.read(upToCount: 32), h.count >= 8 else { return nil }
            let b = [UInt8](h)
            let size = Int(b[0]) << 24 | Int(b[1]) << 16 | Int(b[2]) << 8 | Int(b[3])
            let type = String(bytes: b[4..<8], encoding: .isoLatin1) ?? ""
            if size < 8 { return nil }
            if type == "mvhd" {
                guard b.count >= 16 else { return nil }
                let version = b[8]
                var secs: UInt64 = 0
                if version == 1 {
                    guard b.count >= 20 else { return nil }
                    for k in 12..<20 { secs = secs << 8 | UInt64(b[k]) }
                } else {
                    for k in 12..<16 { secs = secs << 8 | UInt64(b[k]) }
                }
                if secs == 0 { return nil }
                let unix = Double(secs) - 2_082_844_800
                if unix <= 0 { return nil }
                return Date(timeIntervalSince1970: unix)
            }
            offset += size
        }
        return nil
    }
}
