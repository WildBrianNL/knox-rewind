# Knox Rewind

A world history and rollback mod for Project Zomboid B42 dedicated servers.

Mark two corners, pick a time, and the rectangle goes back to how it looked.
A single repainted tile or a district that burned down, the same operation
either way. No restart, no world wipe, no database.

Named to sit beside Knox Supply, Knox Relay and Knox Fleet. The internal
mod id is `KnoxRewind`.
> **Historical.** This is the design as it stood before implementation, kept
> because the reasoning is still the reasoning. Several details changed once it
> met the engine: corner marking became area selection, named saves were added,
> and two assumptions in here turned out to be wrong in ways worth knowing.
> For how the mod actually works, read [HACKING.md](HACKING.md); for how to use
> it, read [README.md](README.md).



---

## The problem

Project Zomboid gives a server operator two ways to undo damage, and both are
bad. Restore a backup and everyone loses hours. Do nothing and the grief stands.
There is no equivalent of Minecraft's CoreProtect, and the community answer is
"copy chunk files back by hand", which reverts 256x256 tiles at a time and needs
the server stopped.

Knox Rewind is the missing middle: arbitrary rectangles, arbitrary times, live.

---

## What makes it feasible

Four facts, all verified against a 42.20 install rather than assumed.

**The mutation hooks fire server-side.** `Events.OnObjectAdded`,
`Events.OnObjectAboutToBeRemoved` and `Events.OnDestroyIsoThumpable` are used by
vanilla's own `server/Map/SGlobalObjectSystem.lua`. The last one carries the
player who did it, which is where attribution comes from.

**Objects can be read and rebuilt.** `getObjects()`, `getSprite():getName()`,
`getModData()`, `getHealth()`, `getContainer()` to read; `IsoThumpable.new`,
`IsoObject.new`, `AddSpecialObject`, `transmitAddObjectToSquare` and
`RemoveTileObject` to write. The building system does this every day, so live
restore needs no restart.

**Lua cannot reach a database or the network.** No driver, no HTTP client, no
sockets, no `io.open`, no `os.execute`. Storage is `getFileWriter` and
`getFileReader`, and that is the whole toolbox. This is a hard constraint, not a
preference, and it is why Rewind writes plain files.

**Loaded squares are detectable.** There is no chunk event in the entire API,
but `getCell():getGridSquare(x, y, z)` returns nil when a square is not loaded.
Vanilla relies on this in 486 places.

### The insight that makes whole-map coverage affordable

A square can only change if it was loaded, and it can only be loaded if a player
was near it. So *everywhere a player has been* is exactly *everywhere that can
have changed*. A field nobody visited needs no history, because the original map
already is its history.

Knox Rewind therefore never scans the map. It watches what is loaded, which is a few
hundred metres around each online player, and stores only what differs.

---

## Storage

### Unit

The **block**: 10x10 tiles, one z-level, matching Project Zomboid's own chunk
grid. Small enough that a repaint costs almost nothing, large enough that the
file count stays sane.

### Layout

```
Zomboid/Lua/KnoxRewind/
  2026-08-07/
    b_1073_1062_0.log      append-only frames for one block, one day, one level
    b_1073_1063_0.log
  2026-08-06/
    ...
```

One file per block per day. Restoring reads exactly one file per block and stops
at the target time. Retention is deleting a dated directory, which is why the
day is a directory rather than a field.

This shape was chosen because **Lua cannot seek in a file**. A single big log
would have to be read from the start every time; per-block files keep a read
proportional to the area being restored rather than to the server's whole
history.

### Frame

A frame is one line: a timestamp, then the squares that differ from the previous
frame of that block. Unchanged squares are absent, so a wall going up costs one
square, not a hundred.

Per square: the ordered object list, each with sprite name, class, health, and
the modData that matters. Per frame a hash, so the sweep can tell "changed" from
"looks changed".

The first frame for a block is a **baseline**, written the first time the block
is ever seen and before anything has touched it. That is the earliest point any
rectangle can return to.

---

## Capture

Two tracks, deliberately overlapping.

**Track 1, events.** The three hooks mark the block containing the square as
dirty. A dirty block is photographed shortly afterwards. Cost follows activity,
not area, so a quiet night does nothing at all.

**Track 2, the sweep.** A rate-limited walk over loaded squares near online
players, hashing each block and photographing only those whose hash moved. Cost
is fixed by construction: a set number of squares per tick regardless of how many
players are on.

Track 2 exists because track 1 provably cannot see everything.

Reading the game's own bytecode settles what fire does, and it does two things.
`IsoFireManager` calls `IsoGridSquare.BurnWalls()`, which **removes** some
objects and merely puts a scorch **overlay sprite** on others:

```
IsoFireManager
  -> IsoGridSquare.BurnWalls()
       -> RemoveTileObject(IsoObject)        -> RemoveTileObject(IsoObject, bool)
                                                  -> fires OnObjectAboutToBeRemoved
       -> IsoObject.setOverlaySprite(...)    -> fires nothing at all
```

So a burning house produces both kinds of change at once. Track 1 catches the
walls that burn away. Only track 2 catches the walls that stay standing and turn
black, because nothing was added or removed and no event exists for a sprite
changing. The same is true of a player repainting a wall.

Neither track is redundant, and the hash therefore has to cover sprite names and
overlay sprites, not just the object list.

Two smaller facts fell out of the same reading. `RemoveTileObject` checks
`chunk.loaded` before it does anything, which confirms that everything here lives
or dies by what is loaded. And the event carries a "not allowed to remove the
object" path, meaning a Lua handler can veto a removal outright: not a v1
feature, but it is the hook that could one day make a claimed safehouse
indestructible.

---

## Restore

1. Right-click, **Mark corner**. Right-click elsewhere, **Mark corner**. The
   rectangle is outlined in the world.
2. Pick a time from the timeline for that area.
3. Knox Rewind computes the target state and diffs it against the world now, then
   shows the **plan** before anything is touched:

   ```
   Knox Rewind  ·  148 x 96 tiles  ·  back to 14:05, 3 hours ago

     restore   412 objects      walls, floors, furniture
     remove     87 objects      built after that time
     repaint    36 objects      sprite changed only
     skipped    14 containers   contents disabled in settings

     estimated  18 seconds at 50 operations per tick
   ```
4. On confirm it applies over many ticks, with a live progress bar and a cancel
   that leaves the world in a consistent state.

Restoring an unchanged area is a no-op, because the diff is empty.

### Every level in the rectangle

A rectangle covers the basement, the ground floor and every storey above it.
Restoring one level at a time would leave a roof standing on a wall that is no
longer there, and "put this house back" plainly means the house.

### Areas larger than the loaded world

The server only loads a few hundred metres around each player, and a square that
is not loaded cannot be written to. A burnt district is therefore usually larger
than what can be restored from where the admin is standing.

The job does not fail and it does not silently do half the work. It **stays
open**: it restores the blocks that are loaded, keeps the rest queued, and tells
the admin which way to walk.

```
Knox Rewind  ·  district  ·  3 of 11 blocks

  restored     412 objects
  queued         8 blocks
  walk west to continue
```

The job survives the admin logging out and can be cancelled at any point. This
is the one place where the design asks something of the operator rather than
hiding it, because the alternative is a size limit that a burnt district would
immediately exceed.

### Undoing a restore

Immediately before applying, the current state of the rectangle is captured as
an ordinary frame. Picking the wrong time is the most likely mistake with this
tool, so the way back is one action rather than a hunt through the timeline.

It costs a moment and some disk, which is a good trade for the one button an
operator reaches for while their heart rate is up.

### Why a diff rather than a rebuild

Clearing the rectangle and replaying the snapshot would be simpler to write and
much worse to use: it would churn thousands of objects to change forty, and every
client would see the whole area flicker. The diff touches only what actually
differs.

---

## Configuration

Sandbox options, so a server owner never edits a file.

| Option | Default | Notes |
|---|---|---|
| Retention | 7 days | 1, 2, 7, 14, or 30 |
| Operations per tick | 50 | the TPS dial; lower on a weak host |
| Sweep squares per tick | 100 | 0 disables the sweep entirely |
| Restore containers | off | see the warning below |
| Restore container contents | off | requires the above |
| Who may restore | admin | admins only; restoring is powerful enough that widening it later is easier than narrowing it |
| Inspect mode | on | right-click a tile for its history, including who did it |
| Snapshot before restore | on | the undo button; turning it off saves a second and removes the safety net |
| Disk warning at | 5 GB | logs and shows a warning; never deletes inside the retention window |

### Disk is bounded by days, not by a cap

Retention is the only thing that deletes: whole day directories, oldest first.
There is deliberately **no hard size limit**, because a cap would silently throw
away the history an operator is relying on at the exact moment a server is busy
enough to need it. Instead, crossing the warning threshold says so in the server
log and in the admin panel, and the operator decides whether to lower the
retention or add disk.

### The duplication warning, stated plainly

**A rollback tool is a duplication tool if containers are careless.** A player
empties a crate, asks for a restore, and now owns the contents twice. On a server
with a real economy this is not a rounding error, it is the economy.

So container contents are **off by default** and the option carries the warning
in its own description. Structure is restored; what was inside is not.

---

## Performance

Every loop in Knox Rewind is budgeted. Nothing iterates an unbounded set in one tick.

At 30 TPS a tick is 33 ms. The three budgets are operations per tick during a
restore, squares per tick during a sweep, and squares per tick while
photographing. All three are sandbox options, and all three are independent, so
a restore cannot starve the sweep or the simulation.

The estimate shown before a restore is simply `operations / opsPerTick / ticksPerSecond`,
which is honest because the work really is paced that way.

**These defaults are provisional.** Phase 0 measures the real cost of reading a
hundred squares and the real object count of a block, and the defaults are set
from that measurement rather than from my arithmetic.

---

## Phases

**Phase 0, measurement.** A throwaway mod that times a scan and counts objects
across a house, a street and a warehouse. One evening. Everything below is sized
from its output. Also answers whether fire raises removal events, which decides
how much work track 1 saves.

**Phase 1, the core.** Capture and restore for one hard-coded rectangle, driven
by an admin command, no interface. Proves the one genuine unknown: whether
already-connected clients see a restored object without reloading the area.

**Phase 2, whole map.** Block store, baselines, dirty tracking, the sweep,
retention.

**Phase 3, the tool.** Corner marking, the timeline, the plan preview, the
progress bar, inspect mode.

**Phase 4, release.** Sandbox options, translations, Workshop upload.

**Phase 5, optional.** A host-side exporter into MariaDB for long retention and
cross-server queries. Never required, because requiring it would exclude every
operator who rents a slot instead of a machine.

---

## Deliberately out of scope for v1

**Vehicles.** They live in `vehicles.db` and a separate system entirely.
Restoring one is a different project.

**Zombies, corpses and loose items on the ground.** Restoring them invites
duplication and pointless churn.

**Anything before installation.** The first baseline is the earliest point.

---

## Settled

Named **Knox Rewind**. Restoring is **admins only**, because widening a
permission later is easier than taking it back. Retention defaults to **7 days**,
with a warning rather than a hard cap. Inspect mode **names the player**, which
makes the store a record of who did what: worth a line in a server's own rules.

A rectangle covers **every z-level**. A restore larger than the loaded world
**stays queued** while the admin walks it. Every restore **captures the state it
is about to overwrite**, so a wrong choice is one action to undo.
