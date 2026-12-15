import XCTest
import Foundation
@testable import SorterCore
#if canImport(ImageIO)
import ImageIO
import CoreGraphics
import UniformTypeIdentifiers
#endif

// MARK: helpers

func le16(_ v: Int) -> [UInt8] { [UInt8(v & 0xff), UInt8((v >> 8) & 0xff)] }
func le32(_ v: Int) -> [UInt8] { [UInt8(v & 0xff), UInt8((v >> 8) & 0xff), UInt8((v >> 16) & 0xff), UInt8((v >> 24) & 0xff)] }

/// A tiny TIFF block holding DateTimeOriginal (and optionally sub-seconds).
func makeTiff(date: String, sub: String? = nil) -> [UInt8] {
    var t: [UInt8] = [0x49, 0x49, 0x2A, 0x00] + le32(8)
    t += le16(1) + le16(0x8769) + le16(4) + le32(1) + le32(26) + le32(0)          // IFD0 -> Exif IFD at 26
    let entries = sub == nil ? 1 : 2
    let strAt = 26 + 2 + 12 * entries + 4
    t += le16(entries) + le16(0x9003) + le16(2) + le32(20) + le32(strAt)
    if let s = sub {
        let padded: [UInt8] = Array((s + "\0\0\0\0").utf8.prefix(4))
        t += le16(0x9291); t += le16(2); t += le32(s.utf8.count + 1); t += padded
    }
    t += le32(0)
    t += Array(date.utf8) + [0]
    return t
}

func makeJpeg(date: String, sub: String? = nil) -> Data {
    let tiff = makeTiff(date: date, sub: sub)
    let payload: [UInt8] = Array("Exif\0\0".utf8) + tiff
    var out: [UInt8] = [0xFF, 0xD8, 0xFF, 0xE0, 0x00, 0x04, 0x4A, 0x46]     // SOI + a tiny APP0 first
    out += [0xFF, 0xE1] + [UInt8((payload.count + 2) >> 8), UInt8((payload.count + 2) & 0xff)] + payload
    out += [0xFF, 0xD9]
    return Data(out)
}

func makeMovie(createdUnix: Double, moovFirst: Bool, version: Int = 0) -> Data {
    func be32(_ v: Int) -> [UInt8] { [UInt8((v >> 24) & 0xff), UInt8((v >> 16) & 0xff), UInt8((v >> 8) & 0xff), UInt8(v & 0xff)] }
    let secs = Int(createdUnix) + 2_082_844_800
    var mvhd: [UInt8] = [UInt8(version), 0, 0, 0]
    if version == 1 {
        for k in (0..<8).reversed() { mvhd.append(UInt8((secs >> (k * 8)) & 0xff)) }
        mvhd += [UInt8](repeating: 0, count: 8)
    } else {
        mvhd += be32(secs) + be32(0)
    }
    mvhd += [UInt8](repeating: 0, count: 80)
    let mvhdBox = be32(8 + mvhd.count) + Array("mvhd".utf8) + mvhd
    let moov = be32(8 + mvhdBox.count) + Array("moov".utf8) + mvhdBox
    let ftyp = be32(16) + Array("ftypqt  ".utf8) + [0, 0, 0, 0]
    let mdat = be32(8 + 1000) + Array("mdat".utf8) + [UInt8](repeating: 7, count: 1000)
    return Data(moovFirst ? ftyp + moov + mdat : ftyp + mdat + moov)
}

final class Sandbox {
    let root: String
    init() {
        root = NSTemporaryDirectory() + "sortertest-" + UUID().uuidString
        try! FileManager.default.createDirectory(atPath: root, withIntermediateDirectories: true)
    }
    deinit { try? FileManager.default.removeItem(atPath: root) }
    @discardableResult
    func write(_ rel: String, _ data: Data, mtime: Date? = nil) -> String {
        let p = root + "/" + rel
        try! FileManager.default.createDirectory(atPath: (p as NSString).deletingLastPathComponent, withIntermediateDirectories: true)
        _ = FileManager.default.createFile(atPath: p, contents: data)
        if let m = mtime { try! FileManager.default.setAttributes([.modificationDate: m], ofItemAtPath: p) }
        return p
    }
    func exists(_ rel: String) -> Bool { FileManager.default.fileExists(atPath: root + "/" + rel) }
    func allFiles() -> [String] {
        let e = FileManager.default.enumerator(atPath: root)!
        var out: [String] = []
        while let f = e.nextObject() as? String {
            if f.hasPrefix("Sorted/_Reports") { continue }
            var isDir: ObjCBool = false
            if FileManager.default.fileExists(atPath: root + "/" + f, isDirectory: &isDir), !isDir.boolValue { out.append(f) }
        }
        return out.sorted()
    }
}

func date(_ s: String) -> Date {
    let f = DateFormatter(); f.locale = Locale(identifier: "en_US_POSIX"); f.dateFormat = "yyyy-MM-dd HH:mm"
    return f.date(from: s)!
}

// MARK: tests

final class HashTests: XCTestCase {
    func testKnownVectors() {
        var a = SHA256Stream(); a.update(Data("abc".utf8))
        XCTAssertEqual(a.finish(), "ba7816bf8f01cfea414140de5dae2223b00361a396177a9cb410ff61f20015ad")
        var e = SHA256Stream()
        XCTAssertEqual(e.finish(), "e3b0c44298fc1c149afbf4c8996fb92427ae41e4649b934ca495991b7852b855")
        var m = SHA256Stream()
        m.update(Data("abcdbcdecdefdefgefghfghighijhijkijkljklmklmnlmnomnopnopq".utf8))
        XCTAssertEqual(m.finish(), "248d6a61d20638b8e5c026930c3e6039a33ce45964ff2167f6ecedd419db06c1")
        // split across several updates, across the 64-byte block edge
        var s = SHA256Stream()
        let big = Data((0..<1000).map { UInt8($0 % 251) })
        s.update(big.prefix(63)); s.update(big.dropFirst(63).prefix(2)); s.update(big.dropFirst(65))
        var w = SHA256Stream(); w.update(big)
        XCTAssertEqual(s.finish(), w.finish())
    }
}

final class DateReaderTests: XCTestCase {
    func testExifFromJpeg() {
        let d = ExifReader.captureDate(from: [UInt8](makeJpeg(date: "2019:07:04 10:11:12", sub: "25")))
        XCTAssertEqual(d?.ym, "2019-07")
        XCTAssertEqual(d?.day, 4); XCTAssertEqual(d?.second, 12)
        XCTAssertEqual(d?.fraction ?? 0, 0.25, accuracy: 0.0001)
    }
    func testExifFromTiffRaw() {
        XCTAssertEqual(ExifReader.captureDate(from: makeTiff(date: "2017:06:05 08:00:00"))?.ym, "2017-06")
    }
    func testBadExifIgnored() {
        XCTAssertNil(ExifReader.captureDate(from: [UInt8](makeJpeg(date: "0000:00:00 00:00:00"))))
        XCTAssertNil(ExifReader.captureDate(from: [UInt8]("not a photo at all, just text".utf8)))
        XCTAssertNil(ExifReader.captureDate(from: [0xFF, 0xD8, 0xFF]))
        // truncated in the middle must not crash
        let j = [UInt8](makeJpeg(date: "2019:07:04 10:11:12"))
        for cut in 0..<j.count { _ = ExifReader.captureDate(from: Array(j.prefix(cut))) }
    }
    func testBigEndianExif() {
        func b16(_ v: Int) -> [UInt8] { [UInt8(v >> 8), UInt8(v & 0xff)] }
        func b32(_ v: Int) -> [UInt8] { [0, 0, UInt8(v >> 8), UInt8(v & 0xff)] }
        var t: [UInt8] = [0x4D, 0x4D, 0x00, 0x2A]
        t += b32(8)
        t += b16(1); t += b16(0x8769); t += b16(4); t += b32(1); t += b32(26); t += b32(0)
        t += b16(1); t += b16(0x9003); t += b16(2); t += b32(20); t += b32(26 + 2 + 12 + 4); t += b32(0)
        t += Array("2005:03:02 01:02:03".utf8)
        t.append(0)
        XCTAssertEqual(ExifReader.captureDate(from: t)?.ym, "2005-03")
    }
    func testVideoDates() throws {
        let sb = Sandbox()
        let when = date("2021-12-25 09:30").timeIntervalSince1970
        for (name, first, ver) in [("a.mov", true, 0), ("b.mp4", false, 0), ("c.mp4", false, 1)] {
            let p = sb.write(name, makeMovie(createdUnix: when, moovFirst: first, version: ver))
            let d = try VideoDateReader.creationDate(atPath: p)
            XCTAssertEqual(d?.timeIntervalSince1970 ?? 0, when, accuracy: 1, name)
        }
        let none = sb.write("d.mp4", makeMovie(createdUnix: -2_082_844_800, moovFirst: true))
        XCTAssertNil(try VideoDateReader.creationDate(atPath: none))
        let junk = sb.write("e.mov", Data("junkjunkjunkjunkjunkjunk".utf8))
        XCTAssertNil(try VideoDateReader.creationDate(atPath: junk))
    }
    func testEditedRule() {
        XCTAssertTrue(isEditedPath("Lightroom/x.jpg"))
        XCTAssertTrue(isEditedPath("a/Export/x.jpg"))
        XCTAssertTrue(isEditedPath("a/FINISHED/x.jpg"))
        XCTAssertTrue(isEditedPath("a/x-Edit.jpg"))
        XCTAssertTrue(isEditedPath("a/sunset_edit.png"))
        XCTAssertTrue(isEditedPath("Edited/x.jpg"))
        XCTAssertFalse(isEditedPath("Unedited originals/x.jpg"))
        XCTAssertFalse(isEditedPath("DCIM/IMG_1.jpg"))
    }
    func testCivilDates() {
        XCTAssertEqual(DateMath.daysFromCivil(1970, 1, 1), 0)
        XCTAssertEqual(DateMath.daysFromCivil(2000, 3, 1), 11017)
        let (y, m, d) = DateMath.civilFromDays(11017)
        XCTAssertEqual([y, m, d], [2000, 3, 1])
    }
}

final class SharpnessTests: XCTestCase {
    func testSharpBeatsBlurry() {
        let w = 128, h = 128
        var checker = [UInt8](repeating: 0, count: w * h)
        for y in 0..<h { for x in 0..<w { checker[y * w + x] = ((x / 4 + y / 4) % 2 == 0) ? 20 : 230 } }
        var blurred = checker
        for _ in 0..<6 {   // box blur
            var next = blurred
            for y in 1..<(h - 1) { for x in 1..<(w - 1) {
                var s = 0
                for dy in -1...1 { for dx in -1...1 { s += Int(blurred[(y + dy) * w + x + dx]) } }
                next[y * w + x] = UInt8(s / 9)
            } }
            blurred = next
        }
        let flat = [UInt8](repeating: 128, count: w * h)
        let sharp = Sharpness.laplacianVariance(grey: checker, width: w, height: h)!
        let soft = Sharpness.laplacianVariance(grey: blurred, width: w, height: h)!
        let none = Sharpness.laplacianVariance(grey: flat, width: w, height: h)!
        XCTAssertGreaterThan(sharp, soft * 3)
        XCTAssertGreaterThan(soft, none - 0.001)
        XCTAssertEqual(none, 0, accuracy: 0.0001)
    }
}

final class OutcomeBox: @unchecked Sendable { var value: SortOutcome? }

final class SortingTests: XCTestCase {
    override func setUp() { Reporter.minInterval = 0 }
    override func tearDown() { Reporter.minInterval = 0.15 }

    func plan(_ sb: Sandbox, dest: String? = nil, review: Bool = false, control: RunControl = RunControl(), hooks: Hooks = Hooks()) throws -> Plan {
        try Planner.makePlan(SortOptions(sourceRoot: sb.root, destRoot: dest, reviewHelpers: review), control: control, hooks: hooks, progress: { _ in })
    }

    func testDatesFromExifVideoAndFile() throws {
        let sb = Sandbox()
        sb.write("a/photo.jpg", makeJpeg(date: "2019:07:04 10:00:00"), mtime: date("2024-01-01 10:00"))
        sb.write("a/nodate.jpg", Data("plain".utf8), mtime: date("2018-03-15 09:00"))
        sb.write("a/clip.mov", makeMovie(createdUnix: date("2021-12-25 12:00").timeIntervalSince1970, moovFirst: false), mtime: date("2025-01-01 10:00"))
        let p = try plan(sb)
        let byName = Dictionary(uniqueKeysWithValues: p.moves.map { (($0.srcRel as NSString).lastPathComponent, $0) })
        XCTAssertEqual(byName["photo.jpg"]?.dstRel, "Sorted/2019/2019-07/photo.jpg")
        XCTAssertEqual(byName["photo.jpg"]?.dateSource, .exif)
        XCTAssertEqual(byName["nodate.jpg"]?.dstRel, "Sorted/2018/2018-03/nodate.jpg")
        XCTAssertEqual(byName["nodate.jpg"]?.dateSource, .fileDate)
        XCTAssertEqual(byName["clip.mov"]?.dstRel, "Sorted/2021/2021-12/clip.mov")
        XCTAssertEqual(byName["clip.mov"]?.dateSource, .video)
    }

    func testEditedAndDuplicatesStaySeparate() throws {
        let sb = Sandbox()
        let jpg = makeJpeg(date: "2019:07:04 10:00:00")
        sb.write("DCIM/IMG_1.jpg", jpg, mtime: date("2019-07-04 10:00"))
        sb.write("Lightroom/Export/IMG_1.jpg", jpg, mtime: date("2018-01-01 10:00"))   // older, but edited path: must not be the keeper
        sb.write("copy/IMG_1 copy.jpg", jpg, mtime: date("2024-01-01 10:00"))
        sb.write("Lightroom/Edited/IMG_1-Edit.jpg", makeJpeg(date: "2019:07:04 10:00:00") + Data([1, 2, 3]), mtime: date("2024-01-01 10:00"))
        let p = try plan(sb)
        let by = Dictionary(uniqueKeysWithValues: p.moves.map { ($0.srcRel, $0) })
        XCTAssertNil(by["DCIM/IMG_1.jpg"]?.kind == .duplicate ? by["DCIM/IMG_1.jpg"] : nil)
        XCTAssertEqual(by["DCIM/IMG_1.jpg"]?.kind, .original)
        XCTAssertEqual(by["Lightroom/Export/IMG_1.jpg"]?.kind, .duplicate)
        XCTAssertEqual(by["copy/IMG_1 copy.jpg"]?.kind, .duplicate)
        XCTAssertEqual(by["Lightroom/Edited/IMG_1-Edit.jpg"]?.kind, .edited)
        XCTAssertEqual(by["Lightroom/Edited/IMG_1-Edit.jpg"]?.dstRel, "Sorted/_Edited/2019/2019-07/IMG_1-Edit.jpg")
        XCTAssertEqual(p.summary.duplicates, 2)
        XCTAssertEqual(p.summary.edited, 1)
    }

    func testPreviewChangesNothing() throws {
        let sb = Sandbox()
        sb.write("a/x.jpg", makeJpeg(date: "2019:07:04 10:00:00"))
        sb.write("b/x.jpg", makeJpeg(date: "2019:07:04 10:00:00"))
        let before = sb.allFiles()
        _ = try plan(sb)
        XCTAssertEqual(sb.allFiles(), before)
    }

    func testSortThenUndoRestoresEverything() throws {
        let sb = Sandbox()
        for i in 0..<40 {
            sb.write("d\(i % 5)/IMG_\(i).jpg", makeJpeg(date: "20\(10 + i % 10):0\(1 + i % 9):04 10:00:00") + Data([UInt8(i)]))
        }
        sb.write("dup/IMG_0.jpg", try Data(contentsOf: URL(fileURLWithPath: sb.root + "/d0/IMG_0.jpg")))
        let before = sb.allFiles()
        let p = try plan(sb)
        let o = try Executor.execute(plan: p, control: RunControl(), progress: { _ in })
        XCTAssertEqual(o.moved, 41); XCTAssertEqual(o.failed, 0)
        XCTAssertEqual(sb.allFiles().count, before.count, "no file disappeared")
        XCTAssertTrue(sb.exists("Sorted/_Duplicates/dup/IMG_0.jpg"))
        let u = try Undo.undoLast(destRoot: sb.root, control: RunControl(), progress: { _ in })
        XCTAssertEqual(u.restored, 41); XCTAssertEqual(u.failed, 0)
        XCTAssertEqual(sb.allFiles(), before)
    }

    func testCancelPartwayIsSafeAndUndoable() throws {
        let sb = Sandbox()
        for i in 0..<120 { sb.write("in/f\(i).jpg", makeJpeg(date: "2020:05:05 10:00:00") + Data([UInt8(i), UInt8(i / 2)])) }
        let before = sb.allFiles()
        let p = try plan(sb)
        let control = RunControl()
        let o = try Executor.execute(plan: p, control: control, progress: { u in
            if u.done >= 30 { control.cancel() }
        })
        XCTAssertTrue(o.cancelled)
        XCTAssertGreaterThan(o.moved, 0); XCTAssertLessThan(o.moved, 120)
        XCTAssertEqual(sb.allFiles().count, before.count, "cancelling deletes nothing")
        let log = Undo.latest(destRoot: sb.root)
        XCTAssertEqual(log?.count, o.moved, "the undo log matches exactly what was moved")
        let u = try Undo.undoLast(destRoot: sb.root, control: RunControl(), progress: { _ in })
        XCTAssertEqual(u.restored, o.moved)
        XCTAssertEqual(sb.allFiles(), before)
    }

    func testPauseHoldsThenResumes() throws {
        let sb = Sandbox()
        for i in 0..<30 { sb.write("in/f\(i).jpg", makeJpeg(date: "2020:05:05 10:00:00") + Data([UInt8(i)])) }
        let p = try plan(sb)
        let control = RunControl()
        control.pause()
        let done = expectation(description: "finished")
        let box = OutcomeBox()
        Thread.detachNewThread {
            box.value = try? Executor.execute(plan: p, control: control, progress: { _ in })
            done.fulfill()
        }
        Thread.sleep(forTimeInterval: 0.6)
        XCTAssertTrue(control.isPaused)
        XCTAssertEqual(sb.allFiles().filter { $0.hasPrefix("in/") }.count, 30, "nothing moves while paused")
        control.resume()
        wait(for: [done], timeout: 20)
        XCTAssertEqual(box.value?.moved, 30)
    }

    func testPauseDuringScanThenCancel() throws {
        let sb = Sandbox()
        for i in 0..<10 { sb.write("in/f\(i).jpg", Data([UInt8(i)])) }
        let control = RunControl()
        control.cancel()
        XCTAssertThrowsError(try plan(sb, control: control)) { e in
            guard case SorterError.cancelled = e else { return XCTFail("wrong error \(e)") }
        }
        XCTAssertFalse(sb.exists("Sorted/2020"))
        XCTAssertEqual(sb.allFiles().count, 10)
    }

    func testFileChangedAfterPreviewIsLeftAlone() throws {
        let sb = Sandbox()
        sb.write("in/a.jpg", makeJpeg(date: "2020:05:05 10:00:00"))
        sb.write("in/b.jpg", makeJpeg(date: "2020:05:05 10:00:00") + Data([9]))
        let p = try plan(sb)
        sb.write("in/a.jpg", Data("someone replaced this file".utf8))
        let o = try Executor.execute(plan: p, control: RunControl(), progress: { _ in })
        XCTAssertEqual(o.moved, 1); XCTAssertEqual(o.gone, 1)
        XCTAssertEqual(try String(contentsOfFile: sb.root + "/in/a.jpg", encoding: .utf8), "someone replaced this file")
    }

    func testNeverOverwritesAtMoveTime() throws {
        let sb = Sandbox()
        sb.write("in/a.jpg", makeJpeg(date: "2020:05:05 10:00:00"))
        let p = try plan(sb)
        sb.write("Sorted/2020/2020-05/a.jpg", Data("already here".utf8))
        let o = try Executor.execute(plan: p, control: RunControl(), progress: { _ in })
        XCTAssertEqual(o.moved, 1)
        XCTAssertEqual(try String(contentsOfFile: sb.root + "/Sorted/2020/2020-05/a.jpg", encoding: .utf8), "already here")
        XCTAssertTrue(sb.exists("Sorted/2020/2020-05/a (1).jpg"))
    }

    func testOldTerminalVersionLogCanBeUndone() throws {
        let sb = Sandbox()
        sb.write("Sorted/2019/2019-07/IMG_1.jpg", Data("one".utf8))
        sb.write("Sorted/_Reports/undo-log-2026-12-14_10-00-00.tsv", Data("#TSORT-UNDO-LOG 1\nDCIM/IMG_1.jpg\tSorted/2019/2019-07/IMG_1.jpg\toriginal\n".utf8))
        let info = Undo.latest(destRoot: sb.root)
        XCTAssertEqual(info?.count, 1)
        let u = try Undo.undoLast(destRoot: sb.root, control: RunControl(), progress: { _ in })
        XCTAssertEqual(u.restored, 1)
        XCTAssertTrue(sb.exists("DCIM/IMG_1.jpg"))
    }

    func testUnreadableFileIsLeftAndReported() throws {
        let sb = Sandbox()
        sb.write("in/ok.jpg", makeJpeg(date: "2020:05:05 10:00:00"))
        let locked = sb.write("in/locked.jpg", makeJpeg(date: "2020:05:05 10:00:00") + Data([1]))
        try FileManager.default.setAttributes([.posixPermissions: 0], ofItemAtPath: locked)
        defer { try? FileManager.default.setAttributes([.posixPermissions: 0o644], ofItemAtPath: locked) }
        if FileManager.default.isReadableFile(atPath: locked) { throw XCTSkip("running as a user that can read anything") }
        let p = try plan(sb)
        XCTAssertEqual(p.summary.unreadable.count, 1)
        XCTAssertEqual(p.moves.count, 1)
    }

    func testReviewBurstAndBlurry() throws {
        let sb = Sandbox()
        for (n, sec) in ["00", "00", "01", "02"].enumerated() {
            sb.write("b/B\(n).jpg", makeJpeg(date: "2022:08:08 10:00:\(sec)") + Data([UInt8(n)]))
        }
        sb.write("b/single.jpg", makeJpeg(date: "2022:08:08 14:00:00"))
        sb.write("b/soft.jpg", makeJpeg(date: "2022:08:09 14:00:00"))
        var hooks = Hooks()
        hooks.sharpness = { path in
            switch (path as NSString).lastPathComponent {
            case "B0.jpg": return 100
            case "B1.jpg": return 80
            case "B2.jpg": return 400
            case "B3.jpg": return 250
            case "soft.jpg": return 3
            default: return 200
            }
        }
        let p = try plan(sb, review: true, hooks: hooks)
        XCTAssertEqual(p.summary.burstGroups, 1)
        XCTAssertEqual(p.summary.blurry, 1)
        let by = Dictionary(uniqueKeysWithValues: p.moves.map { ($0.srcRel, $0) })
        XCTAssertEqual(by["b/B2.jpg"]?.kind, .burstBest)
        XCTAssertEqual(by["b/B0.jpg"]?.kind, .burstOther)
        XCTAssertEqual(by["b/soft.jpg"]?.kind, .blurry)
        XCTAssertEqual(by["b/single.jpg"]?.kind, .original)
        // review off: nothing is set aside
        let q = try plan(sb, review: false, hooks: hooks)
        XCTAssertTrue(q.moves.allSatisfy { $0.kind == .original })
        // can't judge sharpness -> leave everything where it is
        var blind = Hooks(); blind.sharpness = { _ in nil }
        let r = try plan(sb, review: true, hooks: blind)
        XCTAssertTrue(r.moves.allSatisfy { $0.kind == .original })
    }

    func testBigLibraryIsReasonablyFast() throws {
        let sb = Sandbox()
        for i in 0..<1500 { sb.write("lib/\(i % 30)/p\(i).jpg", makeJpeg(date: "20\(10 + i % 12):0\(1 + i % 9):04 10:00:00") + Data("\(i)".utf8)) }
        let t0 = Date()
        let p = try plan(sb)
        let o = try Executor.execute(plan: p, control: RunControl(), progress: { _ in })
        XCTAssertEqual(o.moved, 1500)
        XCTAssertLessThan(Date().timeIntervalSince(t0), 30)
    }
}

#if canImport(ImageIO)
// These only run on a Mac: they use Apple's real image tools.
final class MacImageTests: XCTestCase {
    func makeImage(sharp: Bool) -> CGImage {
        let w = 400, h = 300
        var px = [UInt8](repeating: 0, count: w * h * 4)
        for y in 0..<h { for x in 0..<w {
            let on = sharp ? ((x / 3 + y / 3) % 2 == 0) : (x * 255 / w > 128)
            let v: UInt8 = on ? 230 : 25
            let i = (y * w + x) * 4
            px[i] = v; px[i + 1] = v; px[i + 2] = v; px[i + 3] = 255
        } }
        let ctx = CGContext(data: &px, width: w, height: h, bitsPerComponent: 8, bytesPerRow: w * 4, space: CGColorSpaceCreateDeviceRGB(),
                            bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)!
        return ctx.makeImage()!
    }
    func writeJpeg(_ img: CGImage, to path: String, exifDate: String?) {
        let dest = CGImageDestinationCreateWithURL(URL(fileURLWithPath: path) as CFURL, UTType.jpeg.identifier as CFString, 1, nil)!
        var props: [CFString: Any] = [:]
        if let d = exifDate { props[kCGImagePropertyExifDictionary] = [kCGImagePropertyExifDateTimeOriginal: d, kCGImagePropertyExifSubsecTimeOriginal: "40"] }
        CGImageDestinationAddImage(dest, img, props as CFDictionary)
        XCTAssertTrue(CGImageDestinationFinalize(dest))
    }
    func testImageIODateAndOurOwnReaderAgree() throws {
        let sb = Sandbox()
        let p = sb.root + "/a.jpg"
        writeJpeg(makeImage(sharp: true), to: p, exifDate: "2019:07:04 10:11:12")
        let viaApple = PlatformMedia.imageDate(atPath: p)
        let viaOurs = try ExifReader.captureDate(atPath: p)
        XCTAssertEqual(viaApple?.ym, "2019-07")
        XCTAssertEqual(viaOurs?.ym, "2019-07", "our own EXIF reader reads a JPEG written by Apple's ImageIO")
        XCTAssertEqual(viaApple?.second, 12)
    }
    func testSharpnessOnRealImages() throws {
        let sb = Sandbox()
        let a = sb.root + "/sharp.jpg", b = sb.root + "/soft.jpg"
        writeJpeg(makeImage(sharp: true), to: a, exifDate: nil)
        writeJpeg(makeImage(sharp: false), to: b, exifDate: nil)
        let ta = try XCTUnwrap(PlatformMedia.greyThumbnail(atPath: a)), tb = try XCTUnwrap(PlatformMedia.greyThumbnail(atPath: b))
        let sa = try XCTUnwrap(Sharpness.laplacianVariance(grey: ta.pixels, width: ta.width, height: ta.height))
        let sbv = try XCTUnwrap(Sharpness.laplacianVariance(grey: tb.pixels, width: tb.width, height: tb.height))
        XCTAssertGreaterThan(sa, sbv * 5)
    }
    func testWholeSortOnMacUsesAppleDates() throws {
        let sb = Sandbox()
        writeJpeg(makeImage(sharp: true), to: sb.root + "/x.jpg", exifDate: "2015:02:03 04:05:06")
        let p = try Planner.makePlan(SortOptions(sourceRoot: sb.root), control: RunControl(), progress: { _ in })
        XCTAssertEqual(p.moves.first?.dstRel, "Sorted/2015/2015-02/x.jpg")
    }
}
#endif
