import Foundation
#if canImport(SwiftUI)
import SwiftUI
import AppKit
import SorterCore

enum Busy: Equatable { case idle, previewing, sorting, undoing }

/// Everything the window shows. All changes to what is on screen happen on the main thread.
final class AppModel: ObservableObject {
    @Published var sourcePath: String { didSet { UserDefaults.standard.set(sourcePath, forKey: "sourcePath"); sourceChanged() } }
    @Published var destPath: String { didSet { UserDefaults.standard.set(destPath, forKey: "destPath"); sourceChanged() } }
    @Published var sameAsPhotos: Bool { didSet { UserDefaults.standard.set(sameAsPhotos, forKey: "sameAsPhotos"); sourceChanged() } }
    @Published var reviewHelpers: Bool { didSet { UserDefaults.standard.set(reviewHelpers, forKey: "reviewHelpers"); plan = nil } }

    @Published var busy: Busy = .idle
    @Published var paused = false
    @Published var progress: ProgressUpdate?
    @Published var plan: Plan?
    @Published var message = "Pick your photos folder, then press Preview. Nothing moves until you press Sort."
    @Published var messageIsGood = false
    @Published var errorText: String?
    @Published var lastSort: UndoLogInfo?
    @Published var reportPath: String?
    @Published var askSort = false
    @Published var askUndo = false

    private var control = RunControl()

    init() {
        let d = UserDefaults.standard
        sourcePath = d.string(forKey: "sourcePath") ?? ""
        destPath = d.string(forKey: "destPath") ?? ""
        sameAsPhotos = d.object(forKey: "sameAsPhotos") as? Bool ?? true
        reviewHelpers = d.bool(forKey: "reviewHelpers")
        if !sourcePath.isEmpty && !FileManager.default.fileExists(atPath: sourcePath) { sourcePath = "" }
        refreshUndo()
        if let f = ProcessInfo.processInfo.environment["PHOTOSORTER_AUTOTEST"] { startAutotest(f) }
    }

    // MARK: test mode (only used by the automatic build checks; does nothing for normal users)

    private var autotest = false
    private func startAutotest(_ folder: String) {
        autotest = true
        let marks = (folder as NSString).deletingLastPathComponent
        func mark(_ stage: String, _ model: AppModel) {
            let info = "\(model.message)\nplan moves: \(model.plan?.moves.count ?? -1)\nerror: \(model.errorText ?? "none")\n"
            try? info.write(toFile: marks + "/autotest-" + stage + ".txt", atomically: true, encoding: .utf8)
        }
        func whenIdle(_ then: @escaping () -> Void) {
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.5) { [weak self] in
                guard let s = self else { return }
                if s.busy == .idle { then() } else { whenIdle(then) }
            }
        }
        sourcePath = folder
        sameAsPhotos = true
        reviewHelpers = ProcessInfo.processInfo.environment["PHOTOSORTER_AUTOTEST_REVIEW"] != nil
        DispatchQueue.main.asyncAfter(deadline: .now() + 3) { [weak self] in
            guard let s = self else { return }
            s.preview()
            whenIdle {
                mark("1-preview", s)
                DispatchQueue.main.asyncAfter(deadline: .now() + 8) {
                    s.sort()
                    whenIdle {
                        mark("2-sorted", s)
                        DispatchQueue.main.asyncAfter(deadline: .now() + 8) {
                            s.undo()
                            whenIdle {
                                mark("3-undone", s)
                                DispatchQueue.main.asyncAfter(deadline: .now() + 6) { NSApp.terminate(nil) }
                            }
                        }
                    }
                }
            }
        }
    }

    var effectiveDest: String { sameAsPhotos || destPath.isEmpty ? sourcePath : destPath }
    var isBusy: Bool { busy != .idle }
    var canPreview: Bool { !isBusy && !sourcePath.isEmpty && !effectiveDest.isEmpty }
    var canSort: Bool { !isBusy && (plan?.moves.count ?? 0) > 0 }
    var canUndo: Bool { !isBusy && lastSort != nil }
    var sortedFolder: String? { effectiveDest.isEmpty ? nil : effectiveDest + "/Sorted" }

    private func sourceChanged() {
        if busy == .idle {
            plan = nil
            reportPath = nil
            errorText = nil
            refreshUndo()
        }
    }

    func refreshUndo() {
        lastSort = effectiveDest.isEmpty ? nil : Undo.latest(destRoot: effectiveDest)
    }

    // MARK: choosing folders

    func chooseSource() { if let p = pickFolder("Choose the folder (or the whole drive) with your photos and videos") { sourcePath = p } }
    func chooseDest() { if let p = pickFolder("Choose where the Sorted folder should be made (it must be on the same disk)") { destPath = p; sameAsPhotos = false } }

    private func pickFolder(_ message: String) -> String? {
        let panel = NSOpenPanel()
        panel.canChooseDirectories = true
        panel.canChooseFiles = false
        panel.allowsMultipleSelection = false
        panel.message = message
        panel.prompt = "Choose"
        return panel.runModal() == .OK ? panel.url?.path : nil
    }

    func drop(providers: [NSItemProvider], toSource: Bool) -> Bool {
        guard let p = providers.first else { return false }
        p.loadItem(forTypeIdentifier: "public.file-url", options: nil) { item, _ in
            var url: URL?
            if let d = item as? Data { url = URL(dataRepresentation: d, relativeTo: nil) }
            else if let u = item as? URL { url = u }
            guard let u = url else { return }
            var isDir: ObjCBool = false
            let ok = FileManager.default.fileExists(atPath: u.path, isDirectory: &isDir) && isDir.boolValue
            DispatchQueue.main.async {
                if !ok { self.errorText = "That's a file, not a folder. Please drag in a folder (or the whole drive)."; return }
                self.errorText = nil
                if toSource { self.sourcePath = u.path } else { self.destPath = u.path; self.sameAsPhotos = false }
            }
        }
        return true
    }

    // MARK: running jobs

    private func begin(_ kind: Busy, _ text: String) -> RunControl {
        control = RunControl()
        busy = kind
        paused = false
        progress = nil
        errorText = nil
        messageIsGood = false
        message = text
        return control
    }

    private func finish(_ text: String, good: Bool) {
        busy = .idle
        paused = false
        progress = nil
        message = text
        messageIsGood = good
        refreshUndo()
    }

    private func fail(_ error: Error) {
        busy = .idle; paused = false; progress = nil
        refreshUndo()
        if let e = error as? SorterError, case .cancelled = e {
            message = "Stopped. Nothing was moved or deleted."
            messageIsGood = false
            return
        }
        errorText = error.localizedDescription
        message = "That didn't work. Nothing was deleted."
    }

    private func run(_ work: @escaping (RunControl, @escaping (ProgressUpdate) -> Void) throws -> Void,
                     done: @escaping (Error?) -> Void, control c: RunControl) {
        DispatchQueue.global(qos: .userInitiated).async {
            let activity = ProcessInfo.processInfo.beginActivity(options: [.userInitiated, .idleSystemSleepDisabled], reason: "Sorting photos")
            var err: Error?
            do {
                try work(c) { u in DispatchQueue.main.async { self.progress = u } }
            } catch { err = error }
            ProcessInfo.processInfo.endActivity(activity)
            DispatchQueue.main.async { done(err) }
        }
    }

    func preview() {
        guard canPreview else { return }
        plan = nil; reportPath = nil
        let opts = SortOptions(sourceRoot: sourcePath, destRoot: effectiveDest, reviewHelpers: reviewHelpers)
        let c = begin(.previewing, "Looking through your photos. Nothing is being moved.")
        var result: Plan?
        run({ ctl, report in result = try Planner.makePlan(opts, control: ctl, progress: report) },
            done: { err in
                if let e = err { self.fail(e); return }
                self.plan = result
                self.reportPath = result?.reportTextPath
                let n = result?.moves.count ?? 0
                self.finish(n == 0 ? "Nothing needs sorting." : "Preview ready: \(n) files would be moved. Nothing has been moved yet.", good: true)
            }, control: c)
    }

    func sort() {
        guard canSort, let p = plan else { return }
        let c = begin(.sorting, "Sorting. You can pause or stop any time; nothing is ever deleted.")
        var outcome: SortOutcome?
        run({ ctl, report in outcome = try Executor.execute(plan: p, control: ctl, progress: report) },
            done: { err in
                if let e = err { self.fail(e); return }
                guard let o = outcome else { return }
                self.plan = nil
                self.reportPath = o.reportPath
                var text = o.cancelled
                    ? "Stopped part-way. \(Self.n(o.moved)) files were moved; the rest were left alone. Nothing was deleted. 'Undo last sort' puts them back."
                    : "Done! \(Self.n(o.moved)) files sorted. Nothing was deleted."
                if o.failed > 0 { text += " \(Self.n(o.failed)) couldn't be moved and were left where they were." }
                if o.gone > 0 { text += " \(Self.n(o.gone)) had changed since the preview and were left alone." }
                self.finish(text, good: !o.cancelled)
                if !o.reportPath.isEmpty && !self.autotest { NSWorkspace.shared.open(URL(fileURLWithPath: o.reportPath)) }
            }, control: c)
    }

    func undo() {
        guard canUndo else { return }
        let dest = effectiveDest, src = sourcePath
        let c = begin(.undoing, "Putting your files back where they were.")
        var outcome: UndoOutcome?
        run({ ctl, report in outcome = try Undo.undoLast(destRoot: dest, sourceRootOverride: src.isEmpty ? nil : src, control: ctl, progress: report) },
            done: { err in
                if let e = err { self.fail(e); return }
                guard let o = outcome else { return }
                self.plan = nil
                var text = o.cancelled ? "Stopped part-way. \(Self.n(o.restored)) files put back; run Undo again to carry on." : "Done! \(Self.n(o.restored)) files put back. Nothing was deleted."
                if o.renamed > 0 { text += " \(Self.n(o.renamed)) had something with the same name in the way, so they got a \" (1)\"." }
                if o.missing > 0 { text += " \(Self.n(o.missing)) weren't where I left them (moved or renamed since)." }
                if o.failed > 0 { text += " \(Self.n(o.failed)) couldn't be put back; run Undo again to retry." }
                self.finish(text, good: !o.cancelled && o.failed == 0)
            }, control: c)
    }

    func togglePause() {
        if control.isPaused { control.resume(); paused = false } else { control.pause(); paused = true }
    }
    func cancel() { control.cancel(); paused = false }

    func openReport() { if let r = reportPath { NSWorkspace.shared.open(URL(fileURLWithPath: r)) } }
    func showSorted() { if let s = sortedFolder, FileManager.default.fileExists(atPath: s) { NSWorkspace.shared.open(URL(fileURLWithPath: s)) } }
    func openPrivacySettings() {
        if let u = URL(string: "x-apple.systempreferences:com.apple.preference.security?Privacy_AllFiles") { NSWorkspace.shared.open(u) }
    }

    static func n(_ v: Int) -> String {
        let f = NumberFormatter(); f.numberStyle = .decimal
        return f.string(from: NSNumber(value: v)) ?? String(v)
    }

    static func eta(_ s: Double?) -> String {
        guard let s = s else { return "" }
        if s < 45 { return "less than a minute left" }
        let m = Int((s / 60).rounded())
        if m < 60 { return "about \(m) minute\(m == 1 ? "" : "s") left" }
        let h = m / 60, r = m % 60
        return "about \(h) hour\(h == 1 ? "" : "s")" + (r > 0 ? " \(r) min" : "") + " left"
    }
}
#endif
