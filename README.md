# Knox Rewind

World history and rollback for Project Zomboid B42 dedicated servers.

Mark two corners, pick a time, and the rectangle goes back to how it looked. A
single repainted tile or a district that burned down, the same operation either
way. No restart, no world wipe, no database.

Project Zomboid gives an operator two ways to undo damage and both are bad:
restore a backup and everyone loses hours, or do nothing and the grief stands.
The community answer is copying chunk files back by hand, which reverts 256x256
tiles at a time and needs the server stopped. Knox Rewind is the missing middle.

---

## Using it

Right-click, **Knox Rewind**, then:

- **Select an area**, then click two opposite corners. The rectangle is drawn in
  the world as the mouse moves, the same interaction as the game's fire brush.
- **Is this area saved?** answers whether the history is complete *before* you
  break anything: `all 16 blocks recorded, safe to go ahead`.
- **Restore this area** opens the timeline. Pick a moment, press **Preview**,
  and read what would happen:

  ```
  restore 412  ·  remove 87  ·  reface 36  ·  skipped 14
  ```

  **Restore** stays disabled until a preview has been seen. The one mistake this
  tool invites is picking the wrong time, and the preview is what stands between
  that mistake and a rewritten street.
- **Inspect this tile** lists what changed on a single square and when.

The timeline is grouped by day and collapsible, because seven days of an active
area is hundreds of rows in which the same clock time appears every day. Days are
capped individually, so a busy today cannot push last Tuesday out of the list.

A rectangle always covers every floor. Restoring one storey of a house would
leave a roof resting on a wall that is no longer there.

### Named saves

**Save as...** pins an area under a name: *before the fire*, *market finished*.
Two things separate it from an ordinary moment in the timeline.

It records the area **immediately** rather than waiting for the sweep, so there
is no window in which you believe a moment is saved and it is not. And retention
never deletes it, however many days pass: the store keeps a per-day index and
pruning skips any day a name still points at.

A named save stores a **pointer, not a copy**. The frames it refers to are the
ordinary ones. Copying the world instead would be simpler and would duplicate
megabytes of something the store already holds.

Named saves appear in the timeline with a star and their name, so an admin picks
them by what they are rather than by remembering a clock time.

### Areas larger than the loaded world

The server only keeps a few hundred metres around each player loaded, and a
square that is not loaded cannot be written to. A burnt district is usually
bigger than that. The job does not fail and does not silently do half the work:
it restores what is loaded, keeps the rest queued, and says how many blocks are
waiting. Walk into them and it continues.

---

## Settings

All sandbox options, under **Knox Rewind**.

| Option | Default | What it does |
|---|---|---|
| Record world history | on | the master switch |
| Keep history for | 7 days | how far back a restore can reach |
| Squares scanned per tick | 100 | the main performance dial |
| Background sweep | on | catches changes that raise no event |
| Restore operations per tick | 50 | how fast a restore applies |
| Snapshot before restoring | on | makes a wrong restore undoable |
| Record items | **off** | store container contents and ground items |
| Restore items | **off** | put them back; see the warning below |
| Restore containers | **off** | see below |
| Tile inspector | on | right-click history, including who |
| Named saves | n/a | not a setting: always available, never pruned |

### Items, and the duplication you are agreeing to

Knox Rewind can record and restore what is inside containers and what is lying on
the ground, including a rucksack on the floor and what is inside *it*. Both
options are off by default, and this is why.

**A rollback tool that restores items is a duplication tool.** A player empties a
crate, you restore, and the crate is full again while the player still has
everything they took. The mod cannot tell a griefer from the owner who cleared it
out ten minutes earlier, so it cannot be clever about this. It can only be
honest.

Two things reduce the blast radius but do not remove it. A restore *sets*
contents rather than adding to them, so restoring the same moment twice cannot
stack two copies. And every restore that creates items logs the count and the
admin who asked for it.

| Option | Default | Effect |
|---|---|---|
| Record items | off | without this, nothing about items is stored and there is nothing to restore |
| Restore items | off | puts contents and ground items back, with the risk above |
| Restore containers | off | when off, a container standing in the area is never removed |

Recording items costs noticeably more time and disk than structure alone. And
nothing can be restored that was not recorded, so **Record items** has to be on
before the damage happens, not after.

---

## How it works

Knox Rewind records only what changes, and only where players have been.

That second half is what makes whole-map coverage affordable. A square can only
change if it was loaded, and it can only be loaded if a player was near it, so
*everywhere a player has been* is exactly *everywhere that can have changed*. A
field nobody visited needs no history, because the original map already is its
history.

### Two tracks, and why both are needed

**Events.** `OnObjectAdded`, `OnObjectAboutToBeRemoved` and
`OnDestroyIsoThumpable` mark a block as dirty. Cheap, exact, immediate.

**A sweep.** A rate-limited walk over loaded blocks, hashing each and recording
only those that differ.

The second exists because the first provably cannot see everything. Reading the
game's own bytecode settles what fire does, and it does two things:

```
IsoFireManager
  -> IsoGridSquare.BurnWalls()
       -> RemoveTileObject(...)        -> fires OnObjectAboutToBeRemoved
       -> IsoObject.setOverlaySprite() -> fires nothing at all
```

A burning house produces both at once. Events catch the walls that burn away.
Only the sweep catches the walls that stay standing and turn black, because
nothing was added or removed. A player repainting a wall is the same shape. The
hash therefore covers overlay sprites, not just the object list.

### Storage

One file per block per day, where a block is 10x10 tiles matching the engine's
own chunk grid:

```
Zomboid/Lua/KnoxRewind/2026-08-07/b_1073_1062_0.txt
```

That shape is forced by the engine. **Lua cannot seek in a file**, so a single
history file would have to be re-read from the start for every restore; per block
a restore reads only the blocks it touches. A frame lists only the squares that
differ from the previous one, so a wall going up costs one square, not a hundred.

### Restore is a diff

The target state is compared against the world and only the difference is
applied, a few operations per tick. Clearing the rectangle and replaying the
frame would be much less code and much worse: thousands of objects churned to
change forty, and every client watching the area flicker.

### Retention

Three things the engine does not give Lua, all checked rather than assumed:
deleting a file, listing a directory, and reading a file's size. The last is why
there is no disk warning: the mod cannot see its own footprint, so retention in
days is the only control, and the only thing that deletes. So retention cannot remove anything and
cannot discover what exists. What it can do is open a file without appending,
which truncates it to zero bytes, and the store keeps its own per-day index of
which blocks it wrote. Empty files are left behind; they cost an inode.

---

## Two mistakes worth not repeating

Both cost a test round and both were mine.

**`getCell():getChunk(bx, by)` looked right and always returned nil.** That call
belongs to `IsoChunkMap` and takes an index local to the loaded window, not
absolute chunk coordinates. Using it as a "is this loaded" test meant nothing was
ever recorded, silently. The test is now a ground-level square lookup, which is
verified behaviour.

**The sweep only covered the player's own z-level.** A player walks on z=0 and
the roof above them is z=1, so no roof was ever recorded and a restore left
charred roofs standing over clean walls. Proven from the data: every stored block
was z=0. It now sweeps the player's level and two above.

The lesson in both: an API that returns a plausible value on the wrong input
fails silently, and Lua has no types to catch it. Check against the engine, not
against what the name suggests.

## Modded tiles and furniture

Objects are stored by **sprite name**, never by a vanilla id, so anything the
game can draw is something Knox Rewind can put back. A tile from Rocco's Tiles is
just another string as far as the store is concerned; there is no vanilla list
anywhere in the mod.

The edge case worth knowing: remove a tile mod later and those names no longer
resolve. Building an object from an unknown sprite produces something invisible
that a player can neither see nor remove, so unknown sprites are skipped instead,
counted, and named in the preview.

## Limitations

- **Only from installation onward.** The first time a block is seen it gets a
  baseline, and that is the earliest point it can return to.
- **You have to be there.** Squares that are not loaded cannot be written, so a
  restore happens where the admin is standing.
- **Vehicles are not covered.** They live in `vehicles.db` and a separate system.
- **Zombies and corpses are not covered.**
- **Items nested more than three deep are not followed.** A bag in a crate is
  fine; a bag in a bag in a bag in a bag loses the last one.

---

## Building

```bash
sh build/build-kr.sh
```

Runs the tests, runs the checks, packages `dist/KnoxRewind`, and stages
`~/Zomboid/Workshop/KnoxRewind` for the in-game uploader.

- `build/test-shared.lua` covers the pure logic: block arithmetic, serialising,
  hashing.
- `build/test-store.lua` fakes enough of the engine to run the real store, which
  is the part that cannot be verified by reading it. Frames are cumulative, so an
  off-by-one produces a plausible-looking wrong world.
- `build/test-items.lua` covers nesting, which is where items go quietly wrong: a
  flat depth-prefixed list has to rebuild into a tree, and putting the beans on
  the crate floor instead of inside the rucksack looks like success.
- `build/check-kr.py` checks syntax, that every server file refuses to run
  client-side, that every sandbox option has a name and a tooltip, that every
  option the code reads actually exists, that the admin check is still present,
  and that containers are still off by default.

`preview.png` must be exactly 256x256 or Steam refuses the upload at the last
step. It is not the mod's `poster.png`. The build asserts it.

After the first upload, paste the id Steam assigns into `build/workshop.txt`.
Publishing again with an empty `id=` creates a second Workshop item instead of
updating the first.
