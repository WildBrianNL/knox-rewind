# Reddit post for r/projectzomboid

Short on purpose. Mod announcements that read like marketing get downvoted;
what works is stating the problem, saying what it does, and being upfront about
what it cannot do.

No link: many subreddits filter them, and the mod id is enough to find it in the
Workshop search.

---

## Title

**I made a CoreProtect-style rollback mod for B42 servers, so griefing doesn't mean restoring a backup**

Alternatives:

- Built a mod that rolls back burnt or griefed areas without a world wipe [B42]
- Knox Rewind: undo griefing on your server without losing everyone's progress

---

## Body

If you've run a Minecraft server you know CoreProtect: someone burns a building
down, you select the area, roll it back five minutes, done. Project Zomboid has
nothing like that. Your options are restoring a backup and costing everyone
hours, or living with the damage.

So I built one.

**Knox Rewind** records what changes in the world, and lets an admin select any
rectangle and put it back to how it looked at any recorded moment. Live, no
restart, no world wipe, no database. A single repainted tile or an entire block
of houses that burned down: same operation.

- Click two corners, pick a moment, preview what would change, then apply it
- Covers every floor from basement to roof
- Preview first, so you see exactly what a restore would touch before it touches it
- Automatic snapshot before every restore, so a wrong choice is one click to undo
- "Save as..." to pin a moment under a name that retention never deletes, handy
  before a build event or a PvP night
- Right-click any tile to see what changed, when, and who did it
- Admin only, checked server-side

**Being honest about it:** this is new. It works and I've tested it on my own
server, but it hasn't had months of live use. Back up before you first use it,
and try it on an empty patch of map before you point it at someone's safehouse.
Dedicated servers only, and built against B42.20.

Container contents and ground items can be restored too, but that's off by
default and stays off unless you mean it. Restoring items can duplicate them and
there's no clever way around that: if a player emptied a crate before you
restore, they keep what they took and the crate refills.

Vehicles aren't covered.

Free, no dependencies, no host access needed. Search the Workshop for
**Knox Rewind**, mod id `KnoxRewind`.

Bug reports with the server log attached are genuinely useful.
