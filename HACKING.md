# Working on Knox Rewind

Notes for whoever picks this up next, including me. The README says what the mod
does; this says how it is built and where the traps are.

---

## The shape of it

Seven modules, about 2000 lines.

```
shared/KnoxRewind_Shared.lua    block maths, serialising a square, hashing
shared/KnoxRewind_Items.lua     items in containers and on the ground
server/KnoxRewind_Store.lua     frames on disk, named saves, retention
server/KnoxRewind_Capture.lua   the two recording tracks and the scanner
server/KnoxRewind_Restore.lua   planning and applying a diff
server/KnoxRewind_Commands.lua  permission checks, the client/server protocol
client/KnoxRewind_Client.lua    area picker, window, context menu
```

Shared is pure: no world writes, no files, no events. That is what makes
`build/test-shared.lua` and `build/test-items.lua` possible without a game.

Everything under `server/` starts with `if isClient() then return end`. Without
it every player would keep their own private history and write it to their own
disk. `check-kr.py` fails the build if any server file loses that line.

---

## Build and test

```bash
sh build/build-kr.sh
```

Runs three test files, nineteen checks, packages `dist/`, and stages
`~/Zomboid/Workshop/KnoxRewind`.

The checks exist because every one of them corresponds to something that broke
once. In particular the build refuses to continue if:

- any Lua file contains a byte above ASCII (PZ's font draws those as `?`)
- `workshop.txt` contains non-ASCII (the uploader silently publishes an item
  with no title, description or image)
- the description exceeds 8000 characters (Steam rejects the whole update with
  `result=8`, which reads as "file not found" and is not)
- `42/mod.info` is missing (the uploader refuses the mod outright)
- the admin check has been removed from `Commands.lua`
- containers are no longer off by default
- a sandbox option is defined but read nowhere

That last one is the one that matters most. An option nobody reads is a switch
in the menu that does nothing: it looks like a feature, an operator turns it on,
and nothing happens. VLCS shipped exactly that with `JanitorEnabled`, and this
mod shipped two of them (`InspectMode`, `DiskWarnGB`) before a description
review caught it. `InspectMode` now works; `DiskWarnGB` was removed, because
**Lua cannot read a file's size** and an option claiming to watch disk use was a
promise the engine cannot keep.

---

## Storage format

One file per block per day. A block is 10x10 tiles on one z-level.

```
Zomboid/Lua/KnoxRewind/2026-08-07/b_619_541_0.txt
```

A frame is one line:

```
<epoch>\t<worldHours>\t<hash>\t<x>,<y>=<objects>;<x>,<y>=<objects>;...
```

Objects within a square are `|` separated; fields within an object are `^`
separated:

```
sprite ^ overlay ^ health ^ contents
```

Ground items are a pseudo-object with the sprite name `@ground`, which cannot
collide with a real sprite because no sprite starts with `@`.

Item lists are `,` separated and depth-prefixed, which is how a tree survives a
flat split:

```
0!Base.Bag_Schoolbag!90!!  ,  1!Base.Beans!100!!
```

Depth 0 sits in the container, depth 1 sits inside the last depth-0 item.

**Frames are cumulative.** Only squares that differ from the previous frame are
written, and a square that vanished is written as empty rather than omitted,
because omission means "unchanged". `stateAt` replays frames forward to the
target time. An off-by-one here produces a plausible wrong world, which is why
`build/test-store.lua` exists.

### Why this shape

**Lua cannot seek in a file.** A single history file would be re-read from the
start for every restore. Per block, a restore reads only what it restores.

**Lua cannot delete a file or list a directory.** Both checked, not assumed. So
retention truncates files to zero bytes with `getFileWriter(path, true, false)`,
and the store keeps its own per-day index of which blocks it wrote, because
there is no other way to know what exists.

---

## The two recording tracks

**Events.** `OnObjectAdded`, `OnObjectAboutToBeRemoved`, `OnDestroyIsoThumpable`
mark a block dirty and jump the queue.

**The sweep.** Round-robin over blocks near online players, hashing each and
writing only what differs.

Both are needed and this is not a belief, it is in the bytecode:

```
IsoFireManager
  -> IsoGridSquare.BurnWalls()
       -> RemoveTileObject(...)        -> fires OnObjectAboutToBeRemoved
       -> IsoObject.setOverlaySprite() -> fires nothing at all
```

A burning house does both at once. Events catch the walls that burn away; only
the sweep catches the ones that stay standing and turn black. Repainting is the
same shape. So the hash must cover overlay sprites, not just the object list.

### Sweep timing

`SWEEP_RADIUS = 4` (9x9 blocks = 90x90 tiles), 2 positions per pass, 3 z-levels
each, one pass per second. A full circuit is about **40 seconds** if the player
stands still. The scanner can drain 30 blocks a second, so the sweep is the
limit, not the scan.

---

## Traps

These are all real. Each one shipped, was found in testing, and cost a round.

**`getCell():getChunk(bx, by)` looked right and always returned nil.** That call
belongs to `IsoChunkMap` and takes an index local to the loaded window, not
absolute chunk coordinates. Used as a "is this loaded" test, it silently stopped
all recording. The test is now `getGridSquare(bx * 10, by * 10, 0) ~= nil`,
because a loaded chunk always has ground-level squares.

**The sweep only covered the player's own z-level.** A player walks on z=0 and
the roof above is z=1, so no roof was ever recorded and restores left charred
roofs over clean walls. Proven from the data: every stored block was z=0.

**Counting nil squares to detect an unloaded block is wrong above ground.** At
z=1 a block is part roof and part open sky, and the sky squares are legitimately
nil. Discarding on any nil meant no roof frame was ever written; in the restore
path it queued roof blocks forever and the job never finished.

**`getCell():getVehicles()` returns a `java.util.Set`.** It has `size()` but no
`get(i)`. This is a Knox Fleet bug rather than a Knox Rewind one, but the same
trap applies to any Java collection here: check the return type in the jar.

**A sprite name from a removed mod builds an invisible object.** `IsoObject.getNew`
accepts any string and does not complain. The result sits on the square, cannot
be seen, and cannot be removed by a player. `spriteExists()` in `Restore.lua`
guards this with a cached `getSprite()` lookup.

**`ISTextBox` places its entry at half the panel height, then resizes.** A title
long enough to wrap pushes the field and both buttons out of view. Use 280x180
and a short title, exactly as vanilla does everywhere.

The common thread: **an API that returns a plausible value on the wrong input
fails silently, and Lua has no types to catch it.** Check against the engine.
The jar is worth extracting: `javap -c -p zombie/iso/IsoGridSquare.class`
answered in minutes what would have taken a day of in-game experiments.

---

## Things deliberately not done

**Containers are off by default and this is not timidity.** A restore that
creates items is a duplication vector: a player empties a crate, an admin
restores, and the contents exist twice. The mod cannot distinguish a griefer
from the owner who cleared their own storage. Mitigations in place: a restore
*sets* contents rather than adding, and every restore that creates items is
logged with the admin who asked. Neither removes the risk.

**Vehicles.** Separate database, separate system.

**Zombies, corpses.** Duplication and churn for no gain.

**A hard disk cap.** Retention in days is the only thing that deletes. A size
cap would throw away history at exactly the moment a server is busy enough to
need it. Crossing the threshold warns instead.

---

## Where to add things

**A new sandbox option:** `sandbox-options.txt`, then `Sandbox_EN.txt` with both
a name and a `_tooltip`, then read it through the local `opt()` helper in the
module that needs it. `check-kr.py` verifies every option has both strings and
that every option the code reads actually exists.

**A new client/server message:** add a function to the `handlers` table in
`Commands.lua`. The permission check wraps the whole table, so a new handler is
admin-only automatically. Reply with `sendServerCommand(player, MODULE, "Name",
{...})` and handle it in `onServerCommand` in the client.

**Anything touching the world:** follow `ISDestroyStuffAction.lua` in vanilla.
It is the canonical pattern for replace-and-transmit, and it is what
`applyOp("add")` is copied from.

**Anything that loops:** budget it per tick. Nothing here iterates an unbounded
set in one tick, which is the only reason this runs on a live server at all.

---

## Publishing

`build/workshop.txt` holds `id=3779308626`. Publishing with an empty `id=`
creates a second Workshop item instead of updating the first.

`preview.png` must be exactly 256x256. It is the mod icon, so it stays a plain
logo and name: it has to be readable at 32px in a mod manager. The before/after
banners in `art/media/` are uploaded separately through Steam's own media editor
and are not part of the mod.

Visibility must never be `hidden`. PZ forces every mod in `Mods=` onto clients,
and a hidden item is visible only to its author, so the server cannot download
it: the log shows `onItemNotDownloaded result=15`, which is AccessDenied.
