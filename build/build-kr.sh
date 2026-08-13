#!/bin/sh
# Build Knox Rewind and stage it for the in-game Workshop uploader.
#
#   mod/KnoxRewind  --check-kr.py-->  dist/KnoxRewind  -->  ~/Zomboid/Workshop/KnoxRewind
#
# The mod is written by hand rather than generated, so there is nothing to patch;
# this exists to run the checks and the tests before anything is packaged, and to
# lay the files out the way the uploader expects.
set -e
cd "$(dirname "$0")/.."
ROOT=$(pwd)
UP="$HOME/Zomboid/Workshop/KnoxRewind"

echo "tests:"
lua build/test-shared.lua >/dev/null && echo "  shared ok"
lua build/test-store.lua  >/dev/null && echo "  store ok"
lua build/test-items.lua  >/dev/null && echo "  items ok"
lua build/test-capture.lua >/dev/null && echo "  capture ok"

cp art/poster.png  mod/KnoxRewind/poster.png
cp art/preview.png mod/KnoxRewind/preview.png

# B42 discovers a mod through its build subfolder, not the mod root, and the
# in-game Workshop uploader looks there too: with only a root mod.info it refuses
# the upload with "Your mod is missing a mod.info file". Every Knox mod that
# uploaded successfully carries one in both places.
cp mod/KnoxRewind/mod.info mod/KnoxRewind/42/mod.info

echo "checks:"
python3 build/check-kr.py mod/KnoxRewind

rm -rf dist
mkdir -p dist/KnoxRewind/Contents/mods
cp -R mod/KnoxRewind dist/KnoxRewind/Contents/mods/KnoxRewind
cp art/preview.png dist/KnoxRewind/preview.png

# Steam refuses the upload at the very last step if this is not exactly 256x256,
# and it is not the mod's poster.png.
python3 - <<'PY'
import struct, sys
w, h = struct.unpack(">II", open("dist/KnoxRewind/preview.png", "rb").read(24)[16:24])
if (w, h) != (256, 256):
    sys.exit("  ABORT: preview.png is %dx%d" % (w, h))
print("  preview.png 256x256 ok")
PY

# workshop.txt holds the item id once Steam assigns one, and is kept out of dist/
# because dist/ is wiped on every run. Publishing again with an empty id= creates
# a second Workshop item instead of updating the first.
# Project Zomboid's workshop.txt parser gives up on non-ASCII text and then
# publishes the item with no title, no description and no preview image, with no
# error anywhere. Caught the hard way: one warning sign character did it.
python3 - <<'PY'
import sys
t = open("build/workshop.txt", encoding="utf-8").read()

# Two ways to have an upload fail with no useful message, both learned the hard
# way on this mod:
#
#   non-ASCII  -> the game's own parser gives up and publishes the item with no
#                 title, no description and no preview, silently.
#   over 8000  -> Steam refuses the whole update with "result=8", which reads as
#                 "file not found" and is nothing of the sort.
bad = sorted({c for c in t if ord(c) > 126})
if bad:
    sys.exit("  ABORT: workshop.txt bevat niet-ASCII: %r" % bad)

body = "\n".join(l[len("description="):] for l in t.splitlines()
                 if l.startswith("description="))
# Steam's own limit is 8000, but a browser textarea submits every newline as
# CRLF, so pasting into the web editor costs one extra byte per line. The
# in-game uploader sends LF and accepts what the web form then rejects with a
# useless "error saving the title and description".
crlf = len(body) + body.count("\n")
if crlf > 8000:
    sys.exit("  ABORT: omschrijving is %d tekens als CRLF, Steam kapt bij 8000" % crlf)
print("  workshop.txt ok: ASCII, %d tekens (%d als CRLF)" % (len(body), crlf))
PY

mkdir -p "$UP"
# Only the id= line is worth keeping from the staged copy, because that is the
# one thing Steam writes back and losing it publishes a second Workshop item
# instead of updating the first. Keeping the whole file, which is what this did
# until 0.6.0, meant build/workshop.txt never reached the uploader at all and
# every release since 0.1.0 shipped that release's description.
python3 - "$UP/workshop.txt" <<'PY'
import pathlib, re, sys

staged = pathlib.Path(sys.argv[1])
fresh = pathlib.Path("build/workshop.txt").read_text(encoding="utf-8")

def id_of(text):
    m = re.search(r"^id=(\d+)\s*$", text, re.M)
    return m.group(1) if m else None

keep = id_of(staged.read_text(encoding="utf-8")) if staged.exists() else None
if keep and id_of(fresh) != keep:
    fresh = re.sub(r"^id=.*$", "id=" + keep, fresh, count=1, flags=re.M)
    print("  id= overgenomen uit de uploadmap: " + keep)

pathlib.Path("/tmp/kr-workshop.txt").write_text(fresh, encoding="utf-8")
print("  workshop.txt: verse omschrijving, id=%s" % (id_of(fresh) or "leeg"))
PY
rm -rf "$UP"
cp -R dist/KnoxRewind "$UP"
cp /tmp/kr-workshop.txt "$UP/workshop.txt"
find "$UP" -name '._*' -delete 2>/dev/null || true

echo
echo "klaar:"
echo "  $UP"
