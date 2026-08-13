# Changelog

Versions are what shipped to the Workshop. Anything marked *fixed* was found in
testing on a live server, not in review, which is why the notes say what broke
rather than only what changed.

## 0.6.0

- **Fixed: restored walls came back the wrong colour.** Paint lives in
  `customColor` and `tintr/g/b` on the object, and neither was recorded, so a
  restore put the wall back and stripped it at the same time. The frame format
  has a fifth field for colour now, and a matched object that has been painted
  since gets its recorded colour put back rather than only its overlay.
- **Fixed: restored objects landed at the end of the square.**
  `transmitAddObjectToSquare` passes its index straight to `AddTileObject`, and
  the restore always passed the current object count. Render order changed, so
  an untouched wall next to a restored one looked like a different shade. The
  index from the frame is used now.
- **Fixed: some restored objects could not be removed until a server restart.**
  `IsoObject.getNew` returns a plain `IsoObject` whatever the sprite is, so a
  door came back as a picture of a door. Sprites whose type has a dedicated
  class go through `CellLoader.DoTileObjectCreation` instead, which is the same
  code the map loader uses.
- Preview counts paint separately from scorch, because they mean different
  things.
- **The sweep backs off from areas where nothing happens.** Every scan that
  finds no change doubles how many turns that block sits out, up to a ceiling
  set by the new **Quiet area slowdown** option. An event resets it to nothing,
  so this only ever delays noticing a change that raises no event, and only in
  an area that has already been still for a while. Set the option to 1 for the
  old behaviour of scanning everything every time.
- **The first sweep after a restart no longer rewrites the whole visited map.**
  The record of what a block last looked like only lived in memory, so after a
  restart every block looked new. It is read back off disk once per block now,
  and the first scan writes only what changed while the server was down.
- **The sweep no longer slows down as players join.** One cursor was shared by
  everybody, so each player got a fraction of the coverage a lone player got.
  Each player has their own now.

Frames written by older versions still parse: the format is read by position,
so three, four and five field objects all load. The first sweep after updating
rewrites every block once, because every square description now carries the
extra field.

## 0.5.1

- **Fixed: the preview emptied itself the moment it finished.** Real numbers
  appeared while it ran and then every count read zero with no target time. The
  finished plan was handed to the panel as its counts rather than as the whole
  plan, so the panel had nothing else to read.
- **Fixed: day headers did not open.** `ISScrollingListBox` passes the row's own
  data to the click handler, and the handler unwrapped it one level too far and
  found nil. Selecting a header no longer arms Preview either, since a day is
  not a moment.
- **Text wraps instead of running off the panel.** Sprite names and warnings are
  as long as they are; the window is a fixed width.
- Window widened to 760 so the timeline and the detail column both have room.

## 0.5.0

- **Modded tiles are now safe to restore.** Objects were always stored by sprite
  name, so tile mods worked from the start. What did not work was removing one
  afterwards: the name no longer resolved and a restore built an invisible
  object a player could neither see nor remove. Unknown sprites are now skipped
  and named in the preview.
- **The timeline is grouped by day and collapsible.** With retention at seven
  days an active area produced hundreds of rows in which the same clock time
  appeared every day. Days are capped individually so a busy today cannot push
  last Tuesday out of the list.
- **The preview shows far more.** The window is two columns now: timeline on the
  left, everything about the chosen moment on the right. It reports the target
  time, objects put back, removed and repainted, area size, blocks scanned,
  tiles differing, item changes, containers left alone, blocks with no history,
  and anything skipped with the reason.
- **Progress while restoring is real detail** rather than a bar: blocks done,
  operations applied, operations left, and time remaining.
- **Save as... sits with the other actions** and the timeline refreshes as soon
  as a named save lands.

## 0.4.1

- **Fixed: two sandbox options did nothing.** `InspectMode` and `DiskWarnGB`
  appeared in the menu and were read nowhere. `InspectMode` now works.
  `DiskWarnGB` was removed instead of implemented, because Lua cannot read a
  file's size and an option claiming to watch disk use was a promise the engine
  cannot keep.
- The build now fails if any sandbox option is defined but never read.

## 0.4.0

- **Area selection replaces corner marking.** Click one corner, click the other,
  and the rectangle is outlined in the world as the mouse moves, the same
  interaction as the game's own fire brush. The old way worked but showed
  nothing, so the only way to see what you had selected was to run a preview.
- **Named saves.** `Save as...` pins an area under a name, records it
  immediately rather than waiting for the sweep, and is never removed by
  retention.
- **A readiness check.** *Is this area saved?* answers before you break
  something rather than after.

## 0.3.0

- **Fixed: nothing was being recorded at all.** The check for whether an area
  was loaded used `getCell():getChunk(bx, by)`, which belongs to `IsoChunkMap`
  and takes an index local to the loaded window rather than absolute chunk
  coordinates. It returned nil for every call and recording stopped silently.

## 0.2.0

- **Fixed: roofs were never recorded.** The sweep read the player's own z-level,
  and a player walks on z=0 while the roof above them is z=1. Every stored block
  was ground level, so a restore left charred roofs standing over clean walls.
- **Fixed: blocks above ground were discarded.** A block was thrown away if any
  square in it came back nil, which is correct for an unloaded block and wrong
  above ground, where part of a block is legitimately open sky.

## 0.1.0

First release. Records world changes, restores any rectangle to any recorded
moment, live, with a preview, an automatic snapshot before every restore, a tile
inspector, and optional item restoring that is off by default.
