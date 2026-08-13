#!/usr/bin/env python3
"""Check Knox Rewind before it is packaged.

The failure this guards against is a mod that loads without complaint and
behaves differently: a sandbox option nobody can find because its translation is
missing, a client file that quietly runs on the server, a permission check that
was removed. None of those show up as an error in a log.
"""
import re
import subprocess
import sys
from pathlib import Path

FAILED = []


def check(ok, label, detail=""):
    print("  %-5s %s%s" % ("PASS" if ok else "FAIL", label, "" if ok else "  <- " + detail))
    if not ok:
        FAILED.append(label)


def main(root):
    root = Path(root)
    media = root / "42/media"
    lua = list(media.rglob("*.lua"))

    # ---- syntax ----------------------------------------------------------
    if subprocess.run(["which", "luac"], capture_output=True).returncode == 0:
        bad = [p.name for p in lua
               if subprocess.run(["luac", "-p", str(p)], capture_output=True).returncode]
        check(not bad, "alle Lua parseert", ", ".join(bad))
    else:
        print("  SKIP  luac ontbreekt")

    # ---- server code must not run on clients -----------------------------
    # Every client in multiplayer runs the whole mod. A server file without this
    # guard would have each player keeping their own private history and writing
    # it to their own disk.
    for p in (media / "lua/server").glob("*.lua"):
        t = p.read_text(encoding="utf-8")
        check("if isClient() then return end" in t,
              "%s weigert clientkant te draaien" % p.name,
              "zonder deze regel schrijft elke speler zijn eigen geschiedenis")

    # ---- sandbox options and translations line up ------------------------
    opts = (media / "sandbox-options.txt").read_text(encoding="utf-8")
    keys = set(re.findall(r"^option KnoxRewind\.(\w+)", opts, re.M))
    check(len(keys) >= 8, "sandbox-opties gevonden (%d)" % len(keys))

    en = (media / "lua/shared/Translate/EN/Sandbox_EN.txt").read_text(encoding="utf-8")
    named = set(re.findall(r"Sandbox_KnoxRewind_(\w+)\s*=", en))
    missing = {k for k in keys if k not in named}
    check(not missing, "elke optie heeft een EN-naam", ", ".join(sorted(missing)))

    notip = {k for k in keys if (k + "_tooltip") not in named}
    check(not notip, "elke optie heeft een tooltip", ", ".join(sorted(notip)))

    pages = set(re.findall(r"page = (\w+)", opts))
    check(pages == {"KnoxRewind"}, "alles op een sandboxpagina", str(pages))

    # ---- the options the code reads must exist ---------------------------
    read = set()
    for p in lua:
        read |= set(re.findall(r'opt\("(\w+)"', p.read_text(encoding="utf-8")))
    ghosts = sorted(read - keys)
    check(not ghosts, "elke gelezen optie bestaat (%d)" % len(read),
          "code leest opties die niet gedefinieerd zijn: " + ", ".join(ghosts))

    # ---- every option must actually be read ------------------------------
    # The reverse check to the one above, and the one that matters more. An
    # option nobody reads is a switch in the menu that does nothing: it looks
    # like a feature, an operator turns it on, and nothing happens. VLCS shipped
    # exactly that (JanitorEnabled, read nowhere) and this mod shipped two of
    # them before anyone noticed.
    all_src = "\n".join(f.read_text(encoding="utf-8") for f in lua)
    dead = sorted(k for k in keys
                  if ('opt("%s"' % k) not in all_src
                  and ("KnoxRewind.%s" % k) not in all_src
                  and ("sv.%s" % k) not in all_src)
    check(not dead, "elke optie wordt ergens gelezen",
          "deze doen niets: " + ", ".join(dead))

    # ---- the permission check is still there -----------------------------
    cmds = (media / "lua/server/KnoxRewind_Commands.lua").read_text(encoding="utf-8")
    check("if not isAdmin(player) then" in cmds,
          "serverkant controleert nog steeds op admin",
          "zonder dit kan elke speler de wereld terugdraaien")

    # ---- containers stay off by default ----------------------------------
    check(re.search(r"RestoreContainers = \{ type = boolean, default = false", opts) is not None,
          "RestoreContainers staat standaard uit",
          "aan zetten maakt herstel een manier om spullen kwijt te raken")

    # ---- mod.info --------------------------------------------------------
    info = (root / "mod.info").read_text(encoding="utf-8")
    check("id=KnoxRewind" in info, "mod.info heeft id=KnoxRewind")
    check("pzversion=42" in info, "mod.info is B42")

    # ---- no non-ASCII anywhere in the Lua --------------------------------
    # Project Zomboid's UI font has no glyph for anything above ASCII, so a
    # middle dot renders in game as a literal question mark. It looks like a
    # broken string and there is no error to find. Bitten twice: once here and
    # once in workshop.txt, where it silently wiped the whole listing.
    for f in lua:
        bad = sorted({c for c in f.read_text(encoding="utf-8") if ord(c) > 126})
        check(not bad, "%s is puur ASCII" % f.name,
              "PZ tekent deze als '?': %r" % bad)

    # ---- mod.info in the build folder ------------------------------------
    # The uploader rejects the mod outright without this, and B42 will not find
    # it either: discovery goes through common/ or 42.x/, never a flat root.
    check((root / "42/mod.info").exists(),
          "42/mod.info aanwezig",
          "zonder dit weigert de Workshop-uploader de mod")

    # ---- artwork ---------------------------------------------------------
    import struct
    for name in ("poster.png",):
        f = root / name
        check(f.exists(), "%s aanwezig" % name)
        if f.exists():
            w, h = struct.unpack(">II", f.read_bytes()[16:24])
            check((w, h) == (256, 256), "%s is 256x256" % name, "%dx%d" % (w, h))

    print()
    if FAILED:
        sys.exit("RESULT: %d controle(s) gefaald" % len(FAILED))
    print("RESULT: alles ok")


if __name__ == "__main__":
    main(sys.argv[1])
