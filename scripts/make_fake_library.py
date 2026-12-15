#!/usr/bin/env python3
"""Builds a fake photo library for testing the sorter (real JPEGs with EXIF dates, real videos via ffmpeg).
usage: make_fake_library.py <empty folder>
"""
import os, sys, struct, subprocess, shutil, time
from datetime import datetime
from PIL import Image, ImageDraw, ImageFilter

root = sys.argv[1]
os.makedirs(root, exist_ok=True)

def settime(path, when):
    t = time.mktime(datetime.strptime(when, "%Y-%m-%d %H:%M").timetuple())
    os.utime(path, (t, t))

def mk_dir(p):
    os.makedirs(os.path.dirname(p), exist_ok=True)

def jpeg(rel, exif_date=None, seed=1, mtime="2024-06-01 12:00", sharp=True, size=(320, 240), sub=None, ext_format="JPEG"):
    path = os.path.join(root, rel)
    mk_dir(path)
    img = Image.new("RGB", size, (seed * 37 % 255, seed * 91 % 255, seed * 53 % 255))
    d = ImageDraw.Draw(img)
    for k in range(40):
        d.rectangle([(k * 7 + seed) % size[0], (k * 13 + seed * 3) % size[1], (k * 7 + seed) % size[0] + 12, (k * 13 + seed * 3) % size[1] + 9],
                    fill=((k * 50 + seed) % 255, (k * 20) % 255, (k * 90 + seed * 7) % 255))
    if not sharp:
        img = img.filter(ImageFilter.GaussianBlur(8))
    exif = Image.Exif()
    if exif_date:
        exif[0x0132] = exif_date          # DateTime (IFD0)
        ifd = exif.get_ifd(0x8769)
        ifd[0x9003] = exif_date           # DateTimeOriginal
        ifd[0x9004] = exif_date
        if sub: ifd[0x9291] = sub
    kw = {"exif": exif} if exif_date else {}
    if ext_format == "JPEG": kw["quality"] = 90
    img.save(path, ext_format, **kw)
    settime(path, mtime)
    return path

def raw(rel, exif_date, seed, mtime="2024-06-01 12:00"):
    path = os.path.join(root, rel)
    mk_dir(path)
    img = Image.new("RGB", (64, 64), (seed * 10 % 255, 100, 150))
    exif = Image.Exif()
    exif[0x0132] = exif_date
    ifd = exif.get_ifd(0x8769)
    ifd[0x9003] = exif_date
    img.save(path, "TIFF", exif=exif)
    settime(path, mtime)

def blob(rel, content, mtime):
    path = os.path.join(root, rel)
    mk_dir(path)
    with open(path, "wb") as f: f.write(content if isinstance(content, bytes) else content.encode())
    settime(path, mtime)
    return path

def video(rel, created, mtime, codec_args=None, seed=1):
    path = os.path.join(root, rel)
    mk_dir(path)
    args = ["ffmpeg", "-y", "-loglevel", "error", "-f", "lavfi", "-i", "testsrc=size=64x48:rate=5:duration=%d" % (1 + seed % 2),
            "-metadata", "creation_time=" + created] + (codec_args or []) + [path]
    subprocess.run(args, check=True)
    settime(path, mtime)

# --- originals with EXIF dates that differ from the file dates (EXIF must win)
jpeg("DCIM/IMG_0001.JPG", "2019:07:04 10:00:00", seed=1, mtime="2019-07-04 10:00")
os.makedirs(os.path.join(root, "Holiday 2019"), exist_ok=True)
shutil.copy(os.path.join(root, "DCIM/IMG_0001.JPG"), os.path.join(root, "Holiday 2019/IMG_0001.jpg"))
settime(os.path.join(root, "Holiday 2019/IMG_0001.jpg"), "2024-01-05 10:00")
os.makedirs(os.path.join(root, "Backup/Old copy/Deeper"), exist_ok=True)
shutil.copy(os.path.join(root, "DCIM/IMG_0001.JPG"), os.path.join(root, "Backup/Old copy/Deeper/IMG_0001 copy.JPG"))
settime(os.path.join(root, "Backup/Old copy/Deeper/IMG_0001 copy.JPG"), "2024-01-06 10:00")
# exact copy sitting in an "Export" folder: duplicate of the original, and the original must be the one that stays
os.makedirs(os.path.join(root, "Lightroom/Export"), exist_ok=True)
shutil.copy(os.path.join(root, "DCIM/IMG_0001.JPG"), os.path.join(root, "Lightroom/Export/IMG_0001.jpg"))
settime(os.path.join(root, "Lightroom/Export/IMG_0001.jpg"), "2018-01-01 10:00")   # older than the original, still must not be kept
# real edited version (different bytes)
jpeg("Lightroom/Edited/IMG_0001-Edit.jpg", "2019:07:04 10:00:00", seed=2, mtime="2024-02-02 10:00")
# edited-only finished picture
jpeg("Photos/finished/sunset.jpg", "2020:08:08 08:08:08", seed=3, mtime="2024-03-03 10:00")
# not edited because of "unedited"
jpeg("Misc/Unedited originals/orig.jpg", "2020:08:09 08:08:08", seed=4)
# name ends _edit
jpeg("Misc/beach_edit.jpg", "2021:05:05 05:05:05", seed=5)
# no EXIF: file date wins
jpeg("Misc/no-exif.jpg", None, seed=6, mtime="2018-03-15 09:00")
jpeg("Misc/bad-exif-zero.jpg", "0000:00:00 00:00:00", seed=7, mtime="2017-11-20 09:00")
# png with no exif
jpeg("Misc/pic.PNG", None, seed=8, mtime="2016-01-31 23:00", ext_format="PNG")
# tiff-based raw files
raw("RAW/shot.DNG", "2017:06:05 08:00:00", 1)
raw("RAW/shot.nef", "2017:06:03 08:00:00", 2)
raw("RAW/shot.CR2", "2017:06:01 08:00:00", 3)
raw("RAW/shot.arw", "2017:06:04 08:00:00", 4)
blob("RAW/shot.cr3", "cr3-bytes", "2017-06-02 08:00")
blob("RAW/shot.raf", "raf-bytes", "2017-06-06 08:00")
# file-date-only formats
blob("Videos/old.AVI", "avi-bytes", "2005-05-05 05:05")
blob("Videos/MTS/00001.MTS", "mts-bytes-1", "2015-08-20 14:00")
blob("Videos/mkv/film.mkv", "mkv-bytes", "2018-11-11 11:11")
blob("Misc/anim.GIF", "gif-bytes", "2016-02-01 00:30")
blob("Misc/Café été 日本/фото.HEIC", "heic-unicode-bytes", "2023-09-09 09:09")
blob("Misc/[weird] (1).jpg", "brackets-bytes", "2023-10-10 10:10")
blob("Misc/tab\tname.jpg", "tabname-bytes", "2023-10-11 10:10")
blob("Misc/new\nline.jpg", "newline-bytes", "2023-10-12 10:10")
blob("Misc/back\\slash.jpg", "backslash-bytes", "2023-10-13 10:10")
blob("Misc/empty.jpg", "", "2020-08-10 08:08")
# videos with their own embedded dates (file date is deliberately different)
video("Videos/clip.MOV", "2021-12-25T09:30:00Z", "2025-01-01 00:00", ["-pix_fmt", "yuv420p"], 1)
video("Videos/holiday.Mp4", "2022-01-02T09:30:00Z", "2025-01-01 00:00", ["-pix_fmt", "yuv420p"], 2)
video("Videos/show.m4v", "2018-12-12T12:12:00Z", "2025-01-01 00:00", ["-pix_fmt", "yuv420p"], 3)
shutil.copy(os.path.join(root, "Videos/holiday.Mp4"), os.path.join(root, "Videos/holiday-copy.mp4"))
settime(os.path.join(root, "Videos/holiday-copy.mp4"), "2025-02-02 00:00")
# a video with no date at all -> falls back to file date
video("Videos/undated.mp4", "1904-01-01T00:00:00Z", "2014-04-04 04:04", ["-pix_fmt", "yuv420p"], 4)
# same size, different content -> NOT duplicates
blob("Same/a.mp4", "AAAAAAAAAAAAAAAAAAAA", "2022-03-03 03:03")
blob("Same/b.mp4", "BBBBBBBBBBBBBBBBBBBB", "2022-03-04 03:03")
# file name clashes in one month
blob("Clash/A/IMG_5000.jpg", "clash-one-content", "2018-03-03 03:03")
blob("Clash/B/IMG_5000.jpg", "clash-two-content", "2018-03-04 03:03")
blob("Clash/C/IMG_5000.jpg", "clash-three-contnt", "2018-03-05 03:03")
blob("Clash/D/img_5000.JPG", "clash-four-content", "2018-03-06 03:03")   # differs only by case
# things that must be skipped
blob(".hidden.jpg", "hidden-bytes", "2019-01-01 01:01")
blob("DCIM/._IMG_0001.JPG", "applesingle", "2019-01-01 01:01")
blob(".Trashes/501/trash.jpg", "trash-bytes", "2019-01-01 01:01")
blob(".Spotlight-V100/spot.jpg", "spot-bytes", "2019-01-01 01:01")
blob("My.photoslibrary/originals/p.jpg", "photoslib-bytes", "2019-01-01 01:01")
blob("Catalog.lrdata/previews/p.jpg", "lrdata-bytes", "2019-01-01 01:01")
blob("$RECYCLE.BIN/x.jpg", "recycle-bytes", "2019-01-01 01:01")
blob("Docs/notes.txt", "not a photo", "2019-01-01 01:01")
os.symlink(os.path.join(root, "DCIM/IMG_0001.JPG"), os.path.join(root, "Misc/link-to-photo.jpg"))
# unreadable things (permissions)
blob("Locked/secret.jpg", "secret-bytes", "2019-05-05 05:05")
os.chmod(os.path.join(root, "Locked/secret.jpg"), 0)
blob("LockedDir/inside.jpg", "inside-bytes", "2019-05-05 05:05")
os.chmod(os.path.join(root, "LockedDir"), 0)

# --- bursts and blurry (sharpness is encoded in the test file names, e.g. _s250)
for n, (sec, s) in enumerate([("00", 120), ("00", 340), ("01", 90), ("02", 200)]):
    jpeg("Burst/IMG_B%d_s%d.jpg" % (n, s), "2022:08:08 10:00:%s" % sec, seed=20 + n, mtime="2022-08-08 10:00")
jpeg("Burst/IMG_single_s250.jpg", "2022:08:08 14:00:00", seed=30, mtime="2022-08-08 14:00")
jpeg("Burst/IMG_blurry_s4.jpg", "2022:08:09 14:00:00", seed=31, mtime="2022-08-09 14:00", sharp=False)
jpeg("Burst/IMG_pair1_s300.jpg", "2022:08:10 09:00:00", seed=32)   # only two in a row: not a burst
jpeg("Burst/IMG_pair2_s20.jpg", "2022:08:10 09:00:01", seed=33)
print("built", root)
