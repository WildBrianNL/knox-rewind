--[[
Test for the sweep's backoff, against a fake Project Zomboid.

The backoff is the one piece of this mod that is allowed to *not* look at
something. Everything else fails loudly when it is wrong; this fails by quietly
never scanning a block again, or by never backing off and costing what it was
written to save. Neither is visible from reading it, so the sweep is driven here
against a world that never changes and the scans are counted.
]]

local ROOT = os.getenv("HOME") .. "/Projects/rewind/mod/KnoxRewind/42/media/lua"
package.path = ROOT .. "/shared/?.lua;" .. ROOT .. "/server/?.lua;" .. package.path

local TMP = os.getenv("TMPDIR") or "/tmp"
local SANDBOX = TMP .. "/kr-test-capture"
os.execute("rm -rf " .. SANDBOX .. " && mkdir -p " .. SANDBOX)

-- ---- the fake engine ------------------------------------------------------
local fakeClock = 2000000

function isClient() return false end
function getTimestamp() return fakeClock end
function getGameTime() return { getWorldAgeHours = function() return fakeClock / 3600 end } end

-- Real handlers, kept so the test can drive OnTick itself.
local handlers = {}
Events = setmetatable({}, { __index = function(t, k)
    -- Events.X.Add(fn) is a dot call in the mod, so the handler is the first
    -- argument and not a self.
    local e = { Add = function(fn) handlers[k] = fn end }
    rawset(t, k, e)
    return e
end })

SandboxVars = { KnoxRewind = {
    Enabled = true, SweepEnabled = true, RecordItems = false,
    ScanSquaresPerTick = 4000, SweepQuietMax = 8, RetentionDays = 7,
} }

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

-- A flat world of identical squares. Nothing ever changes, which is exactly the
-- case the backoff exists for.
local square = { getX = function() return 0 end, getY = function() return 0 end,
                 getZ = function() return 0 end }
function getCell()
    return { getGridSquare = function(_, _, _, z) return z == 0 and square or nil end }
end

-- Movable, so a test that needs blocks the sweep has never seen can walk the
-- player somewhere else rather than reach into the module's private tables.
local px, py = 1000, 1000
local player = {
    getX = function() return px end,
    getY = function() return py end,
    getZ = function() return 0 end,
    getUsername = function() return "admin" end,
}
local function freshArea() px, py = px + 500, py + 500 end
local players = { { size = function() return 1 end, get = function() return player end } }
function getOnlinePlayers() return players[1] end

-- ---- counting scans -------------------------------------------------------
local KR = require("KnoxRewind_Shared")
require("KnoxRewind_Items")
require("KnoxRewind_Store")

local scans = 0
KR.describeSquare = function() scans = scans + 1 return "walls_01_5^^100^^" end

local Cap = require("KnoxRewind_Capture")

local fails = 0
local function ok(cond, label, extra)
    if cond then print("  PASS  " .. label)
    else fails = fails + 1; print("  FAIL  " .. label .. "  " .. tostring(extra)) end
end

local onTick = handlers.OnTick
ok(onTick ~= nil, "OnTick is geregistreerd")

-- De ring is 9x9 blokken en de cursor pakt er 2 per pass, dus een volle ronde
-- is 41 passes. De backoff kan pas iets doen als een blok voor de tweede keer
-- langskomt, dus alles hieronder telt in hele ronden en niet in passes.
local PASSES_PER_LAP = math.ceil((9 * 9) / 2)
local TICKS_PER_LAP = PASSES_PER_LAP * 30      -- sweepEvery is 30

local function laps(n)
    for _ = 1, n * TICKS_PER_LAP do onTick() end
end

-- Eerste ronde: elk blok is nieuw, dus elk blok wordt bekeken.
laps(1)
local first = scans
ok(first > 0, "de eerste ronde scant iets", first)

-- Ronde 2 kijkt nog overal: de eerste frame van een blok is een wijziging, dus
-- pas na ronde 2 weet de sweep dat er niets gebeurt. Daarna hoort de ladder te
-- lopen: kijken op ronde 4, 8, 16, en de rest overslaan.
laps(1)

scans = 0
laps(8)
local later = scans
ok(later < first * 3, "acht stille ronden kosten minder dan drie eerste ronden",
   later .. " vs 8 x " .. first)
ok(later > 0, "maar de sweep valt niet helemaal stil", later)

-- Een event moet de wachttijd onmiddellijk resetten, anders wordt een muur die
-- net omvalt pas over een paar minuten opgemerkt.
scans = 0
Cap.touch(square)
for _ = 1, 5 do onTick() end
ok(scans > 0, "een event laat het blok meteen opnieuw scannen", scans)

-- Met de rem op 1 is er geen backoff meer, wat de ontsnappingsklep is voor een
-- server die de cycli liever uitgeeft. Beide metingen op verse blokken, anders
-- meet de tweede alleen de overslagteller die de eerste had achtergelaten.
SandboxVars.KnoxRewind.SweepQuietMax = 1
freshArea()
laps(2)
scans = 0
laps(4)
local noBackoff = scans

SandboxVars.KnoxRewind.SweepQuietMax = 8
freshArea()
laps(2)
scans = 0
laps(4)
ok(scans < noBackoff, "SweepQuietMax=1 scant meer dan SweepQuietMax=8",
   scans .. " vs " .. noBackoff)

print(fails == 0 and "\nRESULT: alles ok" or ("\nRESULT: " .. fails .. " gefaald"))
os.exit(fails == 0 and 0 or 1)
