#!/usr/bin/env python3
"""End-to-end test of the sorting rules on a fake library, using the sorter-cli program.
usage: e2e_test.py <path to sorter-cli> <work folder>
Checks: nothing is ever deleted (every file keeps its inode and contents), edited vs duplicates,
EXIF vs file dates, videos, skipped folders, unreadable files, name clashes, undo, review folders.
"""
import os, sys, hashlib, subprocess, shutil, stat, collections

CLI, WORK = sys.argv[1], sys.argv[2]
HERE = os.path.dirname(os.path.abspath(__file__))
os.environ["TZ"] = "Europe/London"
passed = failed = 0

def check(cond, msg):
    global passed, failed
    if cond: passed += 1; print("  ok   -", msg)
    else: failed += 1; print("  FAIL -", msg)

def unlock(root):
    for d, dirs, files in os.walk(root):
        pass
    subprocess.run(["chmod", "-R", "u+rwX", root], check=False)

def fresh(name):
    p = os.path.join(WORK, name)
    if os.path.exists(p): unlock(p); shutil.rmtree(p)
    os.makedirs(p)
    lib = os.path.join(p, "lib")
    subprocess.run([sys.executable, os.path.join(HERE, "make_fake_library.py"), lib], check=True, stdout=subprocess.DEVNULL)
    return p, lib

def sha(path):
    try:
        h = hashlib.sha256()
        with open(path, "rb") as f:
            for c in iter(lambda: f.read(1 << 20), b""): h.update(c)
        return h.hexdigest()
    except OSError:
        return "UNREADABLE"

def snapshot(root, skip_reports=True):
    """relative path -> (sha, inode)"""
    out = {}
    for d, dirs, files in os.walk(root):
        for n in files:
            full = os.path.join(d, n)
            rel = os.path.relpath(full, root)
            if skip_reports and rel.startswith("Sorted/_Reports"): continue
            if os.path.islink(full): out[rel] = ("LINK", 0); continue
            out[rel] = (sha(full), os.lstat(full).st_ino)
    return out

def run(*args, env=None):
    e = dict(os.environ); e.update(env or {})
    r = subprocess.run([CLI] + list(args), capture_output=True, text=True, env=e)
    return r.stdout + r.stderr

def field(out, name):
    for line in out.splitlines():
        for tok in line.split():
            if tok.startswith(name + "="): return tok.split("=", 1)[1]
    return None

def exists(lib, rel): return os.path.lexists(os.path.join(lib, rel))

# ------------------------------------------------------------------ scenario 1: preview, sort, undo
print("== Scenario 1: preview changes nothing; sort; undo puts everything back")
p, lib = fresh("s1")
before = snapshot(lib)
out = run("preview", lib)
print("   ", out.strip().splitlines()[-3:])
after_preview = snapshot(lib)
check(before == after_preview, "preview moved nothing (all %d files untouched)" % len(before))
check(int(field(out, "duplicates")) == 4, "preview finds 4 exact duplicates (3 photo copies + 1 video copy) -> got %s" % field(out, "duplicates"))
check(int(field(out, "unreadable")) >= 1, "preview reports unreadable files (%s)" % field(out, "unreadable"))

out = run("sort", lib)
print("   ", [l for l in out.splitlines() if l.startswith(("PREVIEW", "SORTED", "YEARS"))])
check("SORTED moved=" in out, "sort ran")
post = snapshot(lib)
# nothing deleted: every original file still exists (same content AND same inode, i.e. it was renamed, never copied+deleted)
orig_by_inode = {v[1]: (k, v[0]) for k, v in before.items() if v[0] not in ("LINK",)}
post_by_inode = {v[1]: (k, v[0]) for k, v in post.items() if v[0] not in ("LINK",)}
missing = [orig_by_inode[i] for i in orig_by_inode if i not in post_by_inode and before[orig_by_inode[i][0]][0] != "UNREADABLE"]
check(not missing, "no file was deleted or replaced: every file kept its inode (missing: %s)" % missing[:3])
check(sorted(h for _, h in orig_by_inode.values()) == sorted(h for _, h in post_by_inode.values()), "same multiset of file contents before and after")
check(len([1 for k, v in before.items() if v[0] != "LINK"]) == len([1 for k, v in post.items() if v[0] != "LINK"]), "same number of files before and after (%d)" % len(post))

# placement
S = "Sorted/"
check(exists(lib, S + "2019/2019-07/IMG_0001.JPG"), "EXIF date beats file date (original 2019-07)")
for dup in ["Holiday 2019/IMG_0001.jpg", "Backup/Old copy/Deeper/IMG_0001 copy.JPG", "Lightroom/Export/IMG_0001.jpg", "Videos/holiday-copy.mp4"]:
    check(exists(lib, S + "_Duplicates/" + dup), "duplicate kept in _Duplicates with same folder layout: " + dup)
check(not exists(lib, S + "_Edited/2019/2019-07/IMG_0001.jpg"), "exact copy in an Export folder is a duplicate, not an 'edited' file")
check(exists(lib, S + "_Edited/2019/2019-07/IMG_0001-Edit.jpg"), "real Lightroom edit goes to _Edited")
check(exists(lib, S + "_Edited/2020/2020-08/sunset.jpg"), "'finished' folder -> _Edited")
check(exists(lib, S + "2020/2020-08/orig.jpg"), "'Unedited originals' is NOT treated as edited")
check(exists(lib, S + "_Edited/2021/2021-05/beach_edit.jpg"), "name ending _edit -> _Edited")
check(exists(lib, S + "2018/2018-03/no-exif.jpg"), "no EXIF -> file date (2018-03)")
check(exists(lib, S + "2017/2017-11/bad-exif-zero.jpg"), "EXIF 0000:00:00 ignored -> file date")
check(exists(lib, S + "2016/2016-01/pic.PNG"), "PNG with no EXIF -> file date")
for n in ["shot.DNG", "shot.nef", "shot.CR2", "shot.arw", "shot.cr3", "shot.raf"]:
    check(exists(lib, S + "2017/2017-06/" + n), "raw/TIFF file dated: " + n)
check(exists(lib, S + "2021/2021-12/clip.MOV"), "MOV uses its own date (2021-12), not the 2025 file date")
check(exists(lib, S + "2022/2022-01/holiday.Mp4"), "MP4 uses its own date")
check(exists(lib, S + "2018/2018-12/show.m4v"), "M4V uses its own date")
check(exists(lib, S + "2014/2014-04/undated.mp4"), "video with no date -> file date")
check(exists(lib, S + "2005/2005-05/old.AVI") and exists(lib, S + "2015/2015-08/00001.MTS") and exists(lib, S + "2018/2018-11/film.mkv"), "AVI / MTS / MKV use file date")
check(exists(lib, S + "2022/2022-03/a.mp4") and exists(lib, S + "2022/2022-03/b.mp4"), "same size, different content -> not duplicates")
clash = sorted(n.lower() for n in os.listdir(os.path.join(lib, S + "2018/2018-03")) if n.lower().startswith("img_5000"))
check(len(clash) == 4 and len(set(clash)) == 4, "4 files named IMG_5000 (even differing only by case) all survive: %s" % clash)
check(exists(lib, S + "2020/2020-08/empty.jpg"), "zero-byte file is sorted by file date")
check(exists(lib, S + "2023/2023-10/tab\tname.jpg") and exists(lib, S + "2023/2023-10/new\nline.jpg") and exists(lib, S + "2023/2023-10/back\\slash.jpg"), "tab / newline / backslash names handled")
check(exists(lib, S + "2023/2023-09/фото.HEIC") or exists(lib, S + "2023/2023-09/фото.HEIC"), "unicode names handled")
for skipped in [".hidden.jpg", "DCIM/._IMG_0001.JPG", ".Trashes/501/trash.jpg", ".Spotlight-V100/spot.jpg", "My.photoslibrary/originals/p.jpg",
                "Catalog.lrdata/previews/p.jpg", "$RECYCLE.BIN/x.jpg", "Docs/notes.txt", "Misc/link-to-photo.jpg"]:
    check(exists(lib, skipped), "left alone: " + skipped)
check(exists(lib, "Locked/secret.jpg"), "unreadable file left exactly where it was")
check(exists(lib, "LockedDir"), "unreadable folder left alone")
reports = os.listdir(os.path.join(lib, "Sorted/_Reports"))
check(any(r.startswith("undo-log-") for r in reports) and any(r.startswith("Preview-Report") for r in reports) and any(r.startswith("Sort-Report") for r in reports), "reports and undo log written: %s" % sorted(reports))
txt = open(os.path.join(lib, "Sorted/_Reports", [r for r in reports if r.startswith("Sort-Report")][0])).read()
check("Locked/secret.jpg" in txt and "CAN'T BE READ" in txt, "report lists the unreadable file")

out = run("undo", lib)
print("   ", out.strip().splitlines()[-1])
undone = snapshot(lib)
check(undone == before, "UNDO restored every file to its exact original path, content and inode")
check(not os.path.exists(os.path.join(lib, "Sorted", "2019")), "empty Sorted folders tidied up")
check(any("UNDONE" in r for r in os.listdir(os.path.join(lib, "Sorted/_Reports"))), "undo log marked as undone")
out2 = run("undo", lib)
check("ERROR" in out2, "second undo has nothing to undo (clear message)")

# ------------------------------------------------------------------ scenario 2: run twice, anchors
print("== Scenario 2: second run uses already-sorted files to spot new duplicates")
p, lib = fresh("s2")
run("sort", lib)
os.makedirs(os.path.join(lib, "NewDownload"))
shutil.copy(os.path.join(lib, "Sorted/2019/2019-07/IMG_0001.JPG"), os.path.join(lib, "NewDownload/IMG_0001.JPG"))
open(os.path.join(lib, "NewDownload/fresh.jpg"), "wb").write(b"brand new photo bytes")
out = run("sort", lib)
print("   ", [l for l in out.splitlines() if l.startswith(("PREVIEW", "SORTED"))])
check(exists(lib, "Sorted/_Duplicates/NewDownload/IMG_0001.JPG"), "new copy of an already-sorted photo -> _Duplicates (original stays in Sorted)")
check(exists(lib, "Sorted/2019/2019-07/IMG_0001.JPG"), "sorted original untouched")
check(len([f for f in os.listdir(os.path.join(lib, "Sorted/_Reports")) if f.startswith("undo-log") and "UNDONE" not in f]) == 2, "two sorts -> two undo logs")
out = run("undo", lib)
check(exists(lib, "NewDownload/fresh.jpg") and exists(lib, "NewDownload/IMG_0001.JPG"), "undo of the second sort puts the new files back")
check(exists(lib, "Sorted/2019/2019-07/IMG_0001.JPG"), "undo of the second sort leaves the first sort alone")

# ------------------------------------------------------------------ scenario 3: review helpers
print("== Scenario 3: blurry photos and bursts go to a review folder (moves only)")
p, lib = fresh("s3")
before = snapshot(lib)
out = run("sort", lib, "--review", env={"SORTER_FAKE_SHARPNESS": "1"})
print("   ", [l for l in out.splitlines() if l.startswith(("PREVIEW", "SORTED"))])
post = snapshot(lib)
check(int(field(out, "burstGroups")) == 1 and int(field(out, "burstFiles")) == 4, "one burst of 4 found (2-photo pair not a burst)")
check(exists(lib, "Sorted/_Review/Bursts/2022-08-08 10.00.00/Best/IMG_B1_s340.jpg"), "sharpest burst shot is the 'Best' pick")
others = os.listdir(os.path.join(lib, "Sorted/_Review/Bursts/2022-08-08 10.00.00/Others"))
check(sorted(others) == ["IMG_B0_s120.jpg", "IMG_B2_s90.jpg", "IMG_B3_s200.jpg"], "the rest sit in Others (moved, not deleted)")
check(exists(lib, "Sorted/_Review/Blurry/2022/2022-08/IMG_blurry_s4.jpg") and exists(lib, "Sorted/_Review/Blurry/2022/2022-08/IMG_pair2_s20.jpg"), "likely-blurry photos in _Review/Blurry")
check(exists(lib, "Sorted/2022/2022-08/IMG_single_s250.jpg") and exists(lib, "Sorted/2022/2022-08/IMG_pair1_s300.jpg"), "sharp photos stay in the normal folders")
inodes_before = {v[1] for k, v in before.items() if v[0] != "UNREADABLE" and v[0] != "LINK"}
inodes_after = {v[1] for k, v in post.items() if v[0] != "UNREADABLE" and v[0] != "LINK"}
check(inodes_before <= inodes_after, "review mode deleted nothing either (all inodes still present)")
run("undo", lib)
check(snapshot(lib) == before, "undo restores review-mode sort exactly")

# without --review nothing goes to _Review
p, lib = fresh("s3b")
run("sort", lib, env={"SORTER_FAKE_SHARPNESS": "1"})
check(not exists(lib, "Sorted/_Review"), "review folders are only used when the box is ticked")

# ------------------------------------------------------------------ scenario 4: separate destination
print("== Scenario 4: Sorted folder in a different place on the same disk")
p, lib = fresh("s4")
dest = os.path.join(p, "dest"); os.makedirs(dest)
before = snapshot(lib)
out = run("sort", lib, "--dest", dest)
check(exists(dest, "Sorted/2019/2019-07/IMG_0001.JPG") and not exists(lib, "Sorted"), "Sorted folder created in the chosen destination")
check(exists(dest, "Sorted/_Duplicates/Holiday 2019/IMG_0001.jpg"), "duplicates keep their folder layout under the destination")
out = run("undo", dest, "--source", lib)
check(snapshot(lib) == before, "undo with a separate destination restores everything")

# ------------------------------------------------------------------ scenario 5: refusals
print("== Scenario 5: safe refusals")
p, lib = fresh("s5")
before = snapshot(lib)
if os.path.isdir("/dev/shm"):
    d = "/dev/shm/sorter-dest-test"; os.makedirs(d, exist_ok=True)
    out = run("preview", lib, "--dest", d)
    check("different disks" in out, "destination on another disk is refused with a plain message")
    shutil.rmtree(d)
ro = os.path.join(p, "readonly"); os.makedirs(ro); os.chmod(ro, 0o555)
out = run("preview", lib, "--dest", ro)
check("can't save anything to this drive" in out and snapshot(lib) == before, "read-only (NTFS-like) destination refused, nothing changed")
os.chmod(ro, 0o755)
out = run("preview", os.path.join(p, "does-not-exist"))
check("can't find that folder" in out, "missing folder gives a plain message")
empty = os.path.join(p, "empty"); os.makedirs(empty)
out = run("preview", empty)
check("nothing to sort" in out.lower(), "empty folder gives a plain message")

# ------------------------------------------------------------------ scenario 6: file changed after preview is left alone (covered in unit tests); undo with something in the way
print("== Scenario 6: undo never overwrites")
p, lib = fresh("s6")
run("sort", lib)
open(os.path.join(lib, "DCIM/IMG_0001.JPG"), "wb").write(b"someone put a new file here")
out = run("undo", lib)
print("   ", out.strip().splitlines()[-1])
check(open(os.path.join(lib, "DCIM/IMG_0001.JPG"), "rb").read() == b"someone put a new file here", "file sitting in the original spot is untouched")
check(exists(lib, "DCIM/IMG_0001 (1).JPG"), "returned file got ' (1)' instead of overwriting")

unlock(WORK)
print("\nRESULT: %d passed, %d failed" % (passed, failed))
sys.exit(1 if failed else 0)
