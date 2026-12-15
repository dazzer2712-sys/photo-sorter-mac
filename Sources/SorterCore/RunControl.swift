import Foundation

/// Errors with plain-English messages the window can show as they are.
public enum SorterError: Error, LocalizedError {
    case cancelled
    case folderMissing(String)
    case notWritable(String)
    case differentDisks
    case nothingFound
    case nothingNew
    case noUndoLog
    case cannotRead(String)

    public var errorDescription: String? {
        switch self {
        case .cancelled:
            return "Stopped. Nothing has been deleted."
        case .folderMissing(let p):
            return "I can't find that folder: \(p). Nothing was changed."
        case .notWritable(let hint):
            return "I can't save anything to this drive, so I've stopped. Nothing was changed.\n\n"
                + "Why: many Toshiba drives are formatted for Windows (NTFS). A Mac can read an NTFS drive but not write to it, so no program on the Mac can tidy it. \(hint)\n\n"
                + "What you can do: (1) copy the photos onto your Mac or another drive the Mac can write to and sort that copy; or (2) install an NTFS driver for Mac (such as Paragon or Tuxera) and try again; or (3) reformat the drive to APFS or exFAT. WARNING: reformatting ERASES everything on it, so only do that after copying all your files somewhere safe."
        case .differentDisks:
            return "The photos folder and the \"put the Sorted folder in\" folder are on different disks. To keep everything safe (and to never delete anything), the sorter only moves files within one disk. Please pick a folder on the same disk, or leave it on \"same as the photos folder\"."
        case .nothingFound:
            return "There's nothing to sort in that folder (I found no photos or videos). Nothing was changed."
        case .nothingNew:
            return "There's nothing new to sort in that folder. Nothing was changed."
        case .noUndoLog:
            return "I can't find a sort to undo here. (I looked for a log in Sorted/_Reports.) Nothing was changed."
        case .cannotRead(let p):
            return "I can't read that folder: \(p). If it is on your Toshiba drive, you may need to give Photo Sorter permission: System Settings > Privacy & Security > Files and Folders (or Full Disk Access)."
        }
    }
}

/// Lets the window pause or cancel a running job. Jobs call `checkpoint()` often.
public final class RunControl: @unchecked Sendable {
    private let cond = NSCondition()
    private var paused = false
    private var cancelled = false
    private var pausedSince: Date?
    private var pausedTotal: TimeInterval = 0

    public init() {}

    public func pause() {
        cond.lock(); defer { cond.unlock() }
        if !paused && !cancelled { paused = true; pausedSince = Date() }
    }
    public func resume() {
        cond.lock(); defer { cond.unlock() }
        if paused {
            if let s = pausedSince { pausedTotal += Date().timeIntervalSince(s) }
            paused = false; pausedSince = nil
            cond.broadcast()
        }
    }
    public func cancel() {
        cond.lock(); defer { cond.unlock() }
        if paused, let s = pausedSince { pausedTotal += Date().timeIntervalSince(s) }
        paused = false; pausedSince = nil
        cancelled = true
        cond.broadcast()
    }
    public var isPaused: Bool { cond.lock(); defer { cond.unlock() }; return paused }
    public var isCancelled: Bool { cond.lock(); defer { cond.unlock() }; return cancelled }

    /// Total seconds spent paused so far (used so the time-remaining guess ignores pauses).
    public func totalPausedTime() -> TimeInterval {
        cond.lock(); defer { cond.unlock() }
        var t = pausedTotal
        if paused, let s = pausedSince { t += Date().timeIntervalSince(s) }
        return t
    }

    /// Blocks while paused. Throws if the job has been cancelled.
    public func checkpoint() throws {
        cond.lock()
        while paused && !cancelled { cond.wait() }
        let c = cancelled
        cond.unlock()
        if c { throw SorterError.cancelled }
    }
}

public struct ProgressUpdate: Sendable {
    public var phase: String
    public var detail: String
    public var done: Double
    public var total: Double          // 0 = not known yet
    public var etaSeconds: Double?    // nil until there is enough to guess
    public var fraction: Double? { total > 0 ? min(1, max(0, done / total)) : nil }
}

final class Reporter {
    /// Minimum gap between progress messages (tests set this to 0).
    static var minInterval: TimeInterval = 0.15
    private let callback: (ProgressUpdate) -> Void
    private let control: RunControl
    private var phase = ""
    private var total = 0.0
    private var started = Date()
    private var pausedAtStart = 0.0
    private var lastEmit = Date.distantPast

    init(control: RunControl, callback: @escaping (ProgressUpdate) -> Void) {
        self.control = control
        self.callback = callback
    }

    func begin(_ phase: String, total: Double = 0, detail: String = "") {
        self.phase = phase
        self.total = total
        started = Date()
        pausedAtStart = control.totalPausedTime()
        lastEmit = .distantPast
        tick(0, detail: detail, force: true)
    }

    func setTotal(_ t: Double) { total = t }

    func tick(_ done: Double, detail: String = "", force: Bool = false) {
        let now = Date()
        if !force && now.timeIntervalSince(lastEmit) < Reporter.minInterval { return }
        lastEmit = now
        var eta: Double? = nil
        if total > 0 && done > 0 {
            let active = now.timeIntervalSince(started) - (control.totalPausedTime() - pausedAtStart)
            if active >= 3 && done < total {
                eta = max(0, active / done * (total - done))
            }
        }
        callback(ProgressUpdate(phase: phase, detail: detail, done: done, total: total, etaSeconds: eta))
    }
}
