import Foundation
import SorterCore

// A small command-line wrapper used only for testing the sorting rules.
//   sorter-cli preview <photos-folder> [--dest <folder>] [--review]
//   sorter-cli sort    <photos-folder> [--dest <folder>] [--review]     (preview, then sort)
//   sorter-cli undo    <folder the Sorted folder is in> [--source <photos-folder>]

func fail(_ s: String) -> Never { FileHandle.standardError.write(Data((s + "\n").utf8)); exit(2) }
var args = Array(CommandLine.arguments.dropFirst())
guard let cmd = args.first else { fail("usage: sorter-cli preview|sort|undo <folder> [--dest D] [--review] [--source S]") }
args.removeFirst()
var folder: String?
var dest: String?
var source: String?
var review = false
var i = 0
while i < args.count {
    switch args[i] {
    case "--dest": i += 1; dest = args[i]
    case "--source": i += 1; source = args[i]
    case "--review": review = true
    default: folder = args[i]
    }
    i += 1
}
guard let root = folder else { fail("need a folder") }

var hooks = Hooks()
if ProcessInfo.processInfo.environment["SORTER_FAKE_SHARPNESS"] != nil {
    // test only: the file name says how sharp it is, e.g. IMG_1_s250.jpg
    hooks.sharpness = { path in
        let name = (path as NSString).lastPathComponent
        guard let r = name.range(of: "_s[0-9]+", options: .regularExpression) else { return nil }
        return Double(name[name.index(r.lowerBound, offsetBy: 2)..<r.upperBound])
    }
}

let control = RunControl()
var lastPhase = ""
let progress: (ProgressUpdate) -> Void = { u in
    if u.phase != lastPhase { lastPhase = u.phase; print("... " + u.phase) }
}

do {
    switch cmd {
    case "preview", "sort":
        let opts = SortOptions(sourceRoot: root, destRoot: dest, reviewHelpers: review)
        let plan = try Planner.makePlan(opts, control: control, hooks: hooks, progress: progress)
        let s = plan.summary
        print("PREVIEW originals=\(s.originals) edited=\(s.edited) duplicates=\(s.duplicates) unreadable=\(s.unreadable.count) blurry=\(s.blurry) burstGroups=\(s.burstGroups) burstFiles=\(s.burstFiles)")
        print("YEARS " + s.years.map { "\($0):\(s.byYear[$0]!.originals)/\(s.byYear[$0]!.edited)" }.joined(separator: " "))
        print("REPORT " + plan.reportTextPath)
        if cmd == "sort" {
            let o = try Executor.execute(plan: plan, control: control, progress: progress)
            print("SORTED moved=\(o.moved) failed=\(o.failed) gone=\(o.gone) cancelled=\(o.cancelled)")
            print("REPORT " + o.reportPath)
        }
    case "undo":
        if let info = Undo.latest(destRoot: root) { print("LAST SORT \(info.name) files=\(info.count)") }
        let o = try Undo.undoLast(destRoot: root, sourceRootOverride: source, control: control, progress: progress)
        print("UNDO restored=\(o.restored) renamed=\(o.renamed) missing=\(o.missing) failed=\(o.failed)")
    default: fail("unknown command")
    }
} catch {
    print("ERROR: " + (error.localizedDescription))
    exit(1)
}
