import Foundation

public enum MoveKind: String, Sendable {
    case original, edited, duplicate, blurry, burstBest, burstOther
}

public enum DateSource: String, Sendable {
    case exif, imageIO, video, spotlight, fileDate
}

public struct SortOptions: Sendable {
    /// The folder (or whole drive) to look through.
    public var sourceRoot: String
    /// The folder the "Sorted" folder is created in. Usually the same as sourceRoot.
    public var destRoot: String
    /// Optional extras: set aside likely-blurry photos and pick the best shot of each burst.
    public var reviewHelpers: Bool
    /// Pictures sharper than this are left alone. (Laplacian variance on a 512-pixel copy.)
    public var blurThreshold: Double
    /// Photos closer together than this many seconds count as one burst.
    public var burstGap: Double

    public init(sourceRoot: String, destRoot: String? = nil, reviewHelpers: Bool = false,
                blurThreshold: Double = 30, burstGap: Double = 1.0) {
        self.sourceRoot = sourceRoot
        self.destRoot = destRoot ?? sourceRoot
        self.reviewHelpers = reviewHelpers
        self.blurThreshold = blurThreshold
        self.burstGap = burstGap
    }
}

public struct PlannedMove: Sendable {
    public var srcRel: String          // relative to the photos folder
    public var dstRel: String          // relative to the destination folder (starts with "Sorted/")
    public var kind: MoveKind
    public var size: Int64
    public var mtime: Double
    public var ym: String?
    public var keeps: String?          // for duplicates: the copy that stays put
    public var dateSource: DateSource?
    public var note: String?           // e.g. sharpness score
}

public struct YearCount: Sendable { public var originals = 0; public var edited = 0 }

public struct UnreadableItem: Sendable { public var path: String; public var reason: String }

public struct PlanSummary: Sendable {
    public var newFiles = 0
    public var alreadySorted = 0
    public var originals = 0
    public var edited = 0
    public var duplicates = 0
    public var duplicateBytes: Int64 = 0
    public var totalBytes: Int64 = 0
    public var blurry = 0
    public var burstGroups = 0
    public var burstFiles = 0
    public var byYear: [String: YearCount] = [:]
    public var dateSources: [DateSource: Int] = [:]
    public var unreadable: [UnreadableItem] = []
    public var years: [String] { byYear.keys.sorted() }
}

public struct Plan: Sendable {
    public var options: SortOptions
    public var stamp: String
    public var moves: [PlannedMove]
    public var summary: PlanSummary
    public var reportTextPath: String
    public var reportCSVPath: String
    public var sortedFolder: String { options.destRoot.hasSuffix("/") ? options.destRoot + "Sorted" : options.destRoot + "/Sorted" }
}

public struct Hooks: Sendable {
    public var imageIODate: @Sendable (String) -> CaptureDate? = { PlatformMedia.imageDate(atPath: $0) }
    public var spotlightDate: @Sendable (String) -> CaptureDate? = { PlatformMedia.spotlightDate(atPath: $0) }
    public var sharpness: @Sendable (String) -> Double? = { path in
        guard let t = PlatformMedia.greyThumbnail(atPath: path) else { return nil }
        return Sharpness.laplacianVariance(grey: t.pixels, width: t.width, height: t.height)
    }
    public init() {}
}

enum Fmt {
    static func commas(_ n: Int) -> String {
        let f = NumberFormatter()
        f.numberStyle = .decimal
        f.locale = Locale(identifier: "en_GB")
        return f.string(from: NSNumber(value: n)) ?? String(n)
    }
    static func human(_ b: Int64) -> String {
        let d = Double(b)
        if d >= 1_073_741_824 { return String(format: "%.1f GB", d / 1_073_741_824) }
        if d >= 1_048_576 { return String(format: "%.1f MB", d / 1_048_576) }
        if d >= 1024 { return String(format: "%.1f KB", d / 1024) }
        return "\(b) bytes"
    }
    static func stamp(_ date: Date) -> String {
        let f = DateFormatter()
        f.locale = Locale(identifier: "en_US_POSIX")
        f.dateFormat = "yyyy-MM-dd_HH-mm-ss"
        return f.string(from: date)
    }
    static func nice(_ date: Date) -> String {
        let f = DateFormatter()
        f.locale = Locale(identifier: "en_GB")
        f.dateFormat = "EEEE d MMMM yyyy, HH:mm"
        return f.string(from: date)
    }
}

func inPool<T>(_ body: () throws -> T) rethrows -> T {
    #if canImport(ObjectiveC)
    return try autoreleasepool(invoking: body)
    #else
    return try body()
    #endif
}
