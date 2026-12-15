import Foundation

/// What the sorter looks at.
public enum MediaTypes {
    public static let all: Set<String> = [
        "jpg", "jpeg", "heic", "png", "gif", "tif", "tiff", "cr2", "cr3", "nef", "arw", "dng", "raf", "orf",
        "mov", "mp4", "m4v", "avi", "mts", "3gp", "mkv",
    ]
    static let exifFiles: Set<String> = ["jpg", "jpeg", "tif", "tiff", "cr2", "nef", "arw", "dng", "orf"]
    static let images: Set<String> = ["jpg", "jpeg", "heic", "png", "gif", "tif", "tiff", "cr2", "cr3", "nef", "arw", "dng", "raf", "orf"]
    static let isoVideos: Set<String> = ["mov", "mp4", "m4v", "3gp"]
    static let oldVideos: Set<String> = ["avi", "mts", "mkv"]
    static let reviewable: Set<String> = ["jpg", "jpeg", "heic", "png"]
}

struct FileEntry {
    var path: String
    var rel: String
    var size: Int64
    var mtime: Double
    var birth: Double
    var edited: Bool
    var anchor: Bool
    var dupOf: Int = -1
    var unreadable = false
    var ym: String = ""
    var source: DateSource = .fileDate
    var capture: CaptureDate? = nil
    var ext: String { (path as NSString).pathExtension.lowercased() }
}

/// "Edited" means the folder path contains lightroom, edited, export or finished or "-edit",
/// or the name ends in -edit or _edit. ("unedited" does not count.)
public func isEditedPath(_ rel: String) -> Bool {
    var r = rel.lowercased()
    r = r.replacingOccurrences(of: "unedited", with: "")
    for w in ["lightroom", "edited", "export", "finished", "-edit"] where r.contains(w) { return true }
    let base = ((rel as NSString).lastPathComponent as NSString).deletingPathExtension.lowercased()
    return base.hasSuffix("-edit") || base.hasSuffix("_edit")
}

public enum Planner {
    static func clean(_ p: String) -> String {
        var s = URL(fileURLWithPath: p).standardizedFileURL.path
        while s.count > 1 && s.hasSuffix("/") { s.removeLast() }
        return s
    }

    static func rel(_ path: String, under root: String) -> String {
        if root == "/" { return String(path.dropFirst()) }
        return String(path.dropFirst(root.count + 1))
    }

    static func isDirectory(_ p: String) -> Bool {
        var d: ObjCBool = false
        return FileManager.default.fileExists(atPath: p, isDirectory: &d) && d.boolValue
    }

    static func device(_ path: String) -> Int? {
        var p = path
        let fm = FileManager.default
        while true {
            if let a = try? fm.attributesOfItem(atPath: p), let n = a[.systemNumber] as? NSNumber { return n.intValue }
            let parent = (p as NSString).deletingLastPathComponent
            if parent == p || parent.isEmpty { return nil }
            p = parent
        }
    }

    // MARK: scanning

    struct ScanResult { var files: [FileEntry] = []; var unreadable: [UnreadableItem] = [] }

    static let pruneSuffixes = [".photoslibrary", ".aplibrary", ".lrdata", ".imovielibrary", ".fcpbundle"]

    static func scan(root: String, label: String, isAnchorScan: Bool, sortedPath: String,
                     control: RunControl, reporter: Reporter) throws -> ScanResult {
        var result = ScanResult()
        let fm = FileManager.default
        let keys: [URLResourceKey] = [.isDirectoryKey, .isRegularFileKey, .isSymbolicLinkKey, .fileSizeKey, .contentModificationDateKey, .creationDateKey]
        let keySet = Set(keys)
        var stack: [String] = [root]
        var seen = 0
        while let dir = stack.popLast() {
            try control.checkpoint()
            let items: [URL]
            do {
                items = try fm.contentsOfDirectory(at: URL(fileURLWithPath: dir, isDirectory: true), includingPropertiesForKeys: keys, options: [])
            } catch {
                result.unreadable.append(UnreadableItem(path: dir == root ? "(the folder itself)" : rel(dir, under: root), reason: "folder could not be opened"))
                continue
            }
            var subdirs: [String] = []
            inPool {
                for item in items.sorted(by: { $0.lastPathComponent < $1.lastPathComponent }) {
                    let name = item.lastPathComponent
                    if name.hasPrefix(".") { continue }
                    let path = dir == "/" ? "/" + name : dir + "/" + name
                    guard let rv = try? item.resourceValues(forKeys: keySet) else {
                        let ext = (name as NSString).pathExtension.lowercased()
                        if MediaTypes.all.contains(ext) {
                            result.unreadable.append(UnreadableItem(path: rel(path, under: root), reason: "details could not be read"))
                        }
                        continue
                    }
                    if rv.isSymbolicLink == true { continue }
                    if rv.isDirectory == true {
                        let lower = name.lowercased()
                        if isAnchorScan {
                            if name == "_Reports" || name == "_Duplicates" { continue }
                        } else {
                            if path == sortedPath { continue }
                            if name == "$RECYCLE.BIN" || name == "System Volume Information" { continue }
                            if pruneSuffixes.contains(where: { lower.hasSuffix($0) }) { continue }
                        }
                        subdirs.append(path)
                        continue
                    }
                    guard rv.isRegularFile == true else { continue }
                    let ext = (name as NSString).pathExtension.lowercased()
                    guard MediaTypes.all.contains(ext) else { continue }
                    let r = rel(path, under: root)
                    result.files.append(FileEntry(
                        path: path, rel: r,
                        size: Int64(rv.fileSize ?? 0),
                        mtime: rv.contentModificationDate?.timeIntervalSince1970 ?? 0,
                        birth: rv.creationDate?.timeIntervalSince1970 ?? 0,
                        edited: isEditedPath(r), anchor: isAnchorScan))
                    seen += 1
                }
            }
            // keep a stable, alphabetical walk
            stack.append(contentsOf: subdirs.sorted(by: >))
            reporter.tick(Double(seen), detail: "Found \(Fmt.commas(seen)) so far")
        }
        return result
    }

    // MARK: duplicates

    static func hashFile(_ path: String, control: RunControl, onBytes: (Int) -> Void) throws -> String? {
        guard let fh = FileHandle(forReadingAtPath: path) else { return nil }
        defer { try? fh.close() }
        var sha = SHA256Stream()
        while true {
            try control.checkpoint()
            var done = false
            var failed = false
            inPool {
                do {
                    if let d = try fh.read(upToCount: 1 << 20), !d.isEmpty {
                        sha.update(d)
                        onBytes(d.count)
                    } else { done = true }
                } catch { failed = true }
            }
            if failed { return nil }
            if done { break }
        }
        return sha.finish()
    }

    /// Which of two identical files should stay put: already-sorted first, then not-edited, then oldest, then shortest path.
    static func better(_ a: FileEntry, _ b: FileEntry) -> Bool {
        if a.anchor != b.anchor { return a.anchor }
        if a.edited != b.edited { return !a.edited }
        if a.mtime != b.mtime { return a.mtime < b.mtime }
        if a.rel.count != b.rel.count { return a.rel.count < b.rel.count }
        return a.rel < b.rel
    }

    // MARK: dates

    static func canRead(_ path: String) -> Bool {
        guard let fh = FileHandle(forReadingAtPath: path) else { return false }
        defer { try? fh.close() }
        do { _ = try fh.read(upToCount: 1); return true } catch { return false }
    }

    final class SpotlightState { var hits = 0; var misses = 0; var off = false }

    static func determineDate(_ f: FileEntry, hooks: Hooks, thisYear: Int, spot: SpotlightState) throws -> (CaptureDate, DateSource) {
        let ext = f.ext
        if MediaTypes.exifFiles.contains(ext) {
            if let d = try ExifReader.captureDate(atPath: f.path), d.isPlausible(thisYear: thisYear) { return (d, .exif) }
        }
        if MediaTypes.images.contains(ext) {
            if let d = hooks.imageIODate(f.path), d.isPlausible(thisYear: thisYear) { return (d, .imageIO) }
        }
        if MediaTypes.isoVideos.contains(ext) {
            if let date = try VideoDateReader.creationDate(atPath: f.path) {
                let d = DateMath.localCapture(date)
                if d.isPlausible(thisYear: thisYear) { return (d, .video) }
            }
        }
        if MediaTypes.oldVideos.contains(ext) && !spot.off {
            if let d = hooks.spotlightDate(f.path), d.isPlausible(thisYear: thisYear) {
                spot.hits += 1
                return (d, .spotlight)
            }
            spot.misses += 1
            if spot.hits == 0 && spot.misses >= 25 { spot.off = true }
        }
        // Fall back to the file's own date: the older of "created" and "modified".
        var ts = f.mtime
        if f.birth > 0 && f.birth < ts { ts = f.birth }
        return (DateMath.localCapture(Date(timeIntervalSince1970: ts)), .fileDate)
    }

    // MARK: the plan

    public static func makePlan(_ options: SortOptions, control: RunControl, hooks: Hooks = Hooks(),
                                progress: @escaping (ProgressUpdate) -> Void) throws -> Plan {
        let fm = FileManager.default
        let reporter = Reporter(control: control, callback: progress)
        let src = clean(options.sourceRoot)
        let dst = clean(options.destRoot)
        guard isDirectory(src) else { throw SorterError.folderMissing(src) }
        guard isDirectory(dst) else { throw SorterError.folderMissing(dst) }
        if let a = device(src), let b = device(dst), a != b { throw SorterError.differentDisks }

        let now = Date()
        let stamp = Fmt.stamp(now)
        let thisYear = DateMath.thisYear()
        let sorted = dst == "/" ? "/Sorted" : dst + "/Sorted"
        let reports = sorted + "/_Reports"

        // Can we write to the drive?
        reporter.begin("Checking the drive can be written to")
        let testFile = sorted + "/.write-test-" + stamp
        do {
            try fm.createDirectory(atPath: reports, withIntermediateDirectories: true)
            try Data("test".utf8).write(to: URL(fileURLWithPath: testFile))
            try fm.removeItem(atPath: testFile)   // our own empty test file, nothing of yours
        } catch {
            var hint = ""
            if let fmt = PlatformMedia.volumeFormat(atPath: dst), fmt.lowercased().contains("ntfs") { hint = "(This drive does look like it is NTFS.)" }
            throw SorterError.notWritable(hint)
        }
        try control.checkpoint()

        // 1. look for photos and videos
        reporter.begin("Looking for photos and videos")
        let scanned = try scan(root: src, label: "photos", isAnchorScan: false, sortedPath: sorted, control: control, reporter: reporter)
        var files = scanned.files
        var unreadable = scanned.unreadable
        let newCount = files.count
        if newCount == 0 && unreadable.isEmpty { throw SorterError.nothingFound }
        var anchorCount = 0
        if isDirectory(sorted) {
            reporter.begin("Looking at files already sorted")
            let a = try scan(root: sorted, label: "sorted", isAnchorScan: true, sortedPath: sorted, control: control, reporter: reporter)
            // These are never moved again; they are only used to spot new duplicates.
            var anchors = a.files
            for i in anchors.indices { anchors[i].rel = rel(anchors[i].path, under: dst) }
            anchorCount = anchors.count
            files.append(contentsOf: anchors)
        }
        if newCount == 0 { throw SorterError.nothingNew }

        // 2. exact duplicates: same size, then same checksum
        var bySize: [Int64: [Int]] = [:]
        for i in files.indices where files[i].size > 0 { bySize[files[i].size, default: []].append(i) }
        let groups = bySize.values.filter { $0.count > 1 }
        let candidates = groups.flatMap { $0 }
        var totalBytes: Double = 0
        for i in candidates { totalBytes += Double(files[i].size) }
        reporter.begin("Checking for exact duplicates", total: totalBytes)
        var doneBytes = 0.0
        var byHash: [String: [Int]] = [:]
        for i in candidates.sorted() {
            try control.checkpoint()
            let size = Double(files[i].size)
            let startDone = doneBytes
            var local = 0.0
            let h = try hashFile(files[i].path, control: control) { n in
                local += Double(n)
                reporter.tick(startDone + local, detail: "Comparing files of the same size")
            }
            doneBytes = startDone + size
            reporter.tick(doneBytes, detail: "Comparing files of the same size")
            if let h = h { byHash["\(files[i].size):\(h)", default: []].append(i) }
            else if !files[i].anchor { files[i].unreadable = true; unreadable.append(UnreadableItem(path: files[i].rel, reason: "could not be read")) }
        }
        var summary = PlanSummary()
        for (_, idxs) in byHash where idxs.count > 1 {
            var keeper = idxs[0]
            for i in idxs.dropFirst() where better(files[i], files[keeper]) { keeper = i }
            for i in idxs where i != keeper && !files[i].anchor {
                files[i].dupOf = keeper
                summary.duplicates += 1
                summary.duplicateBytes += files[i].size
            }
        }

        // 3. work out each file's date
        let toDate = files.indices.filter { !files[$0].anchor && files[$0].dupOf < 0 && !files[$0].unreadable }
        reporter.begin("Working out the date of each file", total: Double(toDate.count))
        let spot = SpotlightState()
        for (n, i) in toDate.enumerated() {
            try control.checkpoint()
            var failed = false
            try inPool {
                if !canRead(files[i].path) { failed = true; return }
                do {
                    let (d, s) = try determineDate(files[i], hooks: hooks, thisYear: thisYear, spot: spot)
                    files[i].ym = d.ym; files[i].source = s
                    if s == .exif || s == .imageIO { files[i].capture = d }
                } catch let e as SorterError {
                    if case .cancelled = e { throw e }
                    failed = true
                } catch { failed = true }
            }
            if failed {
                files[i].unreadable = true
                unreadable.append(UnreadableItem(path: files[i].rel, reason: "could not be read"))
            }
            reporter.tick(Double(n + 1), detail: "")
        }

        // 4. optional: blurry photos and bursts
        enum Role { case none, blurry, burstBest(String), burstOther(String) }
        var roles = [Role](repeating: .none, count: files.count)
        var sharp: [Int: Double] = [:]
        if options.reviewHelpers {
            let cands = files.indices.filter {
                !files[$0].anchor && files[$0].dupOf < 0 && !files[$0].unreadable && !files[$0].edited
                    && MediaTypes.reviewable.contains(files[$0].ext)
            }
            reporter.begin("Looking for blurry photos and bursts", total: Double(cands.count))
            // bursts first
            let timed = cands.filter { files[$0].capture != nil }.sorted {
                let a = files[$0], b = files[$1]
                let da = (a.path as NSString).deletingLastPathComponent, db = (b.path as NSString).deletingLastPathComponent
                if da != db { return da < db }
                let ta = a.capture!.naiveSeconds, tb = b.capture!.naiveSeconds
                if ta != tb { return ta < tb }
                return a.path < b.path
            }
            var bursts: [[Int]] = []
            var cur: [Int] = []
            for i in timed {
                if let last = cur.last,
                   (files[last].path as NSString).deletingLastPathComponent == (files[i].path as NSString).deletingLastPathComponent,
                   files[i].capture!.naiveSeconds - files[last].capture!.naiveSeconds <= options.burstGap {
                    cur.append(i)
                } else {
                    if cur.count >= 3 { bursts.append(cur) }
                    cur = [i]
                }
            }
            if cur.count >= 3 { bursts.append(cur) }
            var inBurst = Set<Int>()
            var usedFolders = Set<String>()
            var done = 0
            for b in bursts {
                var scores: [Int: Double] = [:]
                for i in b {
                    try control.checkpoint()
                    if let s = hooks.sharpness(files[i].path) { scores[i] = s }
                    done += 1; reporter.tick(Double(done))
                }
                if scores.isEmpty { continue }   // can't judge, so leave the photos where they are
                let best = b.max { (scores[$0] ?? -1) < (scores[$1] ?? -1) }!
                var folder = files[b[0]].capture!.stamp
                var n = 1
                while usedFolders.contains(folder.lowercased()) { n += 1; folder = files[b[0]].capture!.stamp + " (\(n))" }
                usedFolders.insert(folder.lowercased())
                for i in b {
                    inBurst.insert(i)
                    sharp[i] = scores[i]
                    roles[i] = i == best ? .burstBest(folder) : .burstOther(folder)
                }
                summary.burstGroups += 1
                summary.burstFiles += b.count
            }
            for i in cands where !inBurst.contains(i) {
                try control.checkpoint()
                if let s = hooks.sharpness(files[i].path) {
                    sharp[i] = s
                    if s < options.blurThreshold { roles[i] = .blurry; summary.blurry += 1 }
                }
                done += 1; reporter.tick(Double(done))
            }
        }

        // 5. plan every move
        reporter.begin("Planning the moves", total: Double(files.count))
        var planned = Set<String>()
        func unique(_ dest: String) -> String {
            let dir = (dest as NSString).deletingLastPathComponent
            let name = (dest as NSString).lastPathComponent
            let ext = (name as NSString).pathExtension
            let stem = ext.isEmpty || (name as NSString).deletingPathExtension.isEmpty ? name : (name as NSString).deletingPathExtension
            let suffix = (ext.isEmpty || (name as NSString).deletingPathExtension.isEmpty) ? "" : "." + ext
            var cand = dest
            var n = 0
            while fm.fileExists(atPath: cand) || (try? fm.attributesOfItem(atPath: cand)) != nil || planned.contains(cand.lowercased()) {
                n += 1
                cand = dir + "/" + stem + " (\(n))" + suffix
            }
            planned.insert(cand.lowercased())
            return cand
        }
        var moves: [PlannedMove] = []
        summary.newFiles = newCount
        summary.alreadySorted = anchorCount
        for i in files.indices {
            let f = files[i]
            if f.anchor || f.unreadable { continue }
            let name = (f.path as NSString).lastPathComponent
            var kind: MoveKind
            var dest: String
            var note: String? = nil
            var keeps: String? = nil
            if f.dupOf >= 0 {
                kind = .duplicate
                dest = unique(sorted + "/_Duplicates/" + f.rel)
                keeps = files[f.dupOf].rel
            } else {
                let y = String(f.ym.prefix(4))
                switch roles[i] {
                case .burstBest(let folder):
                    kind = .burstBest; dest = unique(sorted + "/_Review/Bursts/" + folder + "/Best/" + name)
                case .burstOther(let folder):
                    kind = .burstOther; dest = unique(sorted + "/_Review/Bursts/" + folder + "/Others/" + name)
                case .blurry:
                    kind = .blurry; dest = unique(sorted + "/_Review/Blurry/" + y + "/" + f.ym + "/" + name)
                case .none:
                    if f.edited { kind = .edited; dest = unique(sorted + "/_Edited/" + y + "/" + f.ym + "/" + name) }
                    else { kind = .original; dest = unique(sorted + "/" + y + "/" + f.ym + "/" + name) }
                }
                if let s = sharp[i] { note = String(format: "sharpness %.0f", s) }
                let y2 = y
                switch kind {
                case .original: summary.originals += 1; summary.byYear[y2, default: YearCount()].originals += 1
                case .edited: summary.edited += 1; summary.byYear[y2, default: YearCount()].edited += 1
                case .blurry, .burstBest, .burstOther: summary.byYear[y2, default: YearCount()].originals += 1
                case .duplicate: break
                }
                summary.dateSources[f.source, default: 0] += 1
            }
            summary.totalBytes += f.size
            moves.append(PlannedMove(srcRel: f.rel, dstRel: rel(dest, under: dst), kind: kind, size: f.size, mtime: f.mtime,
                                     ym: f.dupOf >= 0 ? nil : f.ym, keeps: keeps,
                                     dateSource: f.dupOf >= 0 ? nil : f.source, note: note))
        }
        summary.unreadable = unreadable

        var plan = Plan(options: SortOptions(sourceRoot: src, destRoot: dst, reviewHelpers: options.reviewHelpers,
                                             blurThreshold: options.blurThreshold, burstGap: options.burstGap),
                        stamp: stamp, moves: moves, summary: summary,
                        reportTextPath: reports + "/Preview-Report-" + stamp + ".txt",
                        reportCSVPath: reports + "/Preview-Report-" + stamp + ".csv")
        reporter.begin("Saving the preview report")
        try Reports.writePreview(plan: &plan, made: now)
        reporter.tick(1, force: true)
        return plan
    }
}
