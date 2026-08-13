--[[
Integration test for the store and the diff, against a fake Project Zomboid.

The store is the part that cannot be checked by reading it: frames are
cumulative, only differences are written, and a restore replays them. An
off-by-one there produces a plausible-looking wrong world, which is the worst
failure this project can have. So the engine is faked well enough to run the
real code.
]]

local ROOT = os.getenv("HOME") .. "/Projects/rewind/mod/KnoxRewind/42/media/lua"
package.path = ROOT .. "/shared/?.lua;" .. ROOT .. "/server/?.lua;" .. package.path

local TMP = os.getenv("TMPDIR") or "/tmp"
local SANDBOX = TMP .. "/kr-test"
os.execute("rm -rf " .. SANDBOX .. " && mkdir -p " .. SANDBOX)

-- ---- the fake engine ------------------------------------------------------
local fakeClock = 1000000

function isClient() return false end
function getTimestamp() return fakeClock end
function getGameTime() return { getWorldAgeHours = function() return fakeClock / 3600 end } end

Events = setmetatable({}, { __index = function(t, k)
    local e = { Add = function() end }
    rawset(t, k, e)
    return e
end })

SandboxVars = { KnoxRewind = { RetentionDays = 7, SnapshotBeforeRestore = false } }

local function pathFor(name)
    local full = SANDBOX .. "/" .. name
    os.execute("mkdir -p '" .. full:match("^(.*)/[^/]*$") .. "' 2>/dev/null")
    return full
end

function getFileWriter(name, _create, append)
    local f = io.open(pathFor(name), append and "a" or "w")
    if not f then return nil end
    return { write = function(_, s) f:write(s) end, close = function() f:close() end }
end

function getFileReader(name)
    local f = io.open(pathFor(name), "r")
    if not f then return nil end
    return { readLine = function() return f:read("*l") end, close = function() f:close() end }
end

-- ---- the tests ------------------------------------------------------------
local KR = require("KnoxRewind_Shared")
local Store = require("KnoxRewind_Store")

local fails = 0
local function ok(cond, label, extra)
    if cond then print("  PASS  " .. label)
    else fails = fails + 1; print("  FAIL  " .. label .. "  " .. tostring(extra)) end
end

local KEY = "100_100_0"

-- t0: a wall and a floor
fakeClock = 1000000
local t0 = fakeClock
Store.writeFrame(KEY, {
    ["1000,1000"] = "walls_01_5^^100",
    ["1000,1001"] = "floors_01_3^^",
}, 111)

-- t1: someone knocks the wall down
fakeClock = 1000600
local t1 = fakeClock
Store.writeFrame(KEY, { ["1000,1001"] = "floors_01_3^^" }, 222)

-- t2: fire scorches the floor. No object added or removed, so no event fires:
-- only the sweep's hash notices this, which is the reason it exists.
fakeClock = 1001200
local t2 = fakeClock
Store.writeFrame(KEY, { ["1000,1001"] = "floors_01_3^overlay_scorch_1^" }, 333)

local s0 = Store.stateAt(KEY, t0)
ok(s0 and s0["1000,1000"] == "walls_01_5^^100", "t0: de muur staat er")

local s1 = Store.stateAt(KEY, t1)
ok(s1 and s1["1000,1000"] == "", "t1: de muur is weg (leeg, niet afwezig)",
   s1 and ("[" .. tostring(s1["1000,1000"]) .. "]"))
ok(s1 and s1["1000,1001"] == "floors_01_3^^", "t1: de vloer is onveranderd meegenomen",
   s1 and s1["1000,1001"])

local s2 = Store.stateAt(KEY, t2)
ok(s2 and s2["1000,1001"] == "floors_01_3^overlay_scorch_1^",
   "t2: de schroeilaag is vastgelegd", s2 and s2["1000,1001"])

-- Halfway between two frames must land on the earlier one, never the later:
-- restoring to 14:05 may not quietly include something that happened at 14:06.
local sMid = Store.stateAt(KEY, t1 + 300)
ok(sMid and sMid["1000,1001"] == "floors_01_3^^",
   "tussen twee frames pakt het vorige, niet het volgende", sMid and sMid["1000,1001"])

local before = Store.stateAt(KEY, t0 - 60)
ok(before == nil, "voor de eerste frame is er geen staat", tostring(before))

local times = Store.timesFor(KEY, 2)
ok(#times == 3, "drie momenten in de tijdlijn", #times)
ok(times[1] == t2, "tijdlijn is nieuwste eerst", times[1] .. " vs " .. t2)

-- An unchanged block must not write anything, or a quiet server fills the disk
-- with copies of itself.
Store.invalidate(KEY)
local wrote = Store.writeFrame(KEY, { ["1000,1001"] = "floors_01_3^overlay_scorch_1^" }, 333)
ok(wrote == true, "na invalidate wordt er weer volledig geschreven")
local again = Store.writeFrame(KEY, { ["1000,1001"] = "floors_01_3^overlay_scorch_1^" }, 333)
ok(again == false, "onveranderd blok schrijft niets", tostring(again))

-- Een serverherstart nabootsen: de module opnieuw laden geeft een lege
-- lastSquares terwijl de bestanden op schijf blijven staan. Zonder priming
-- schreef de eerste sweep na elke herstart een volledig frame voor elk blok,
-- dus op een server die 's nachts herstart elke nacht de hele bezochte map.
fakeClock = 1002000
package.loaded["KnoxRewind_Store"] = nil
local Restarted = require("KnoxRewind_Store")

local unchanged = Restarted.writeFrame(KEY, { ["1000,1001"] = "floors_01_3^overlay_scorch_1^" }, 333)
ok(unchanged == false, "na herstart schrijft een onveranderd blok nog steeds niets",
   tostring(unchanged))

local changed = Restarted.writeFrame(KEY, { ["1000,1001"] = "floors_01_3^^" }, 444)
ok(changed == true, "na herstart wordt een echte wijziging wel geschreven", tostring(changed))

-- En de geschreven regel mag alleen het veranderde veld bevatten, niet het hele
-- blok, anders is de priming wel gelezen maar niet gebruikt.
local sAfter = Restarted.stateAt(KEY, fakeClock)
ok(sAfter and sAfter["1000,1001"] == "floors_01_3^^",
   "de wijziging na herstart is terug te lezen", sAfter and sAfter["1000,1001"])

print(fails == 0 and "\nRESULT: alles ok" or ("\nRESULT: " .. fails .. " gefaald"))
os.exit(fails == 0 and 0 or 1)
