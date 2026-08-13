--[[
Knox Rewind, the store.

Frames on disk. One file per block per day:

    KnoxRewind/2026-08-07/b_1073_1062_0.txt

That shape is forced by the engine. Lua can only read a file forward from the
start, so a single history file would have to be re-read from the beginning for
every restore. Per block, a restore reads only the blocks it is restoring. Per
day, retention is deleting a directory rather than rewriting anything.

A frame is one line:

    <realTime>\t<worldHours>\t<hash>\t<x>,<y>=<objects>;<x>,<y>=<objects>;...

Only squares that differ from the previous frame of that block appear, so a wall
going up costs one square rather than a hundred.
]]

if isClient() then return end

require "KnoxRewind_Shared"
local KR = KnoxRewind

KR.Store = KR.Store or {}
local Store = KR.Store

local ROOT = "KnoxRewind"

-- Last written state per block, so we can write only what changed.
local lastSquares = {}

-- Blocks whose lastSquares has already been settled this run, either by reading
-- the previous state back off disk or by a deliberate decision not to.
local primed = {}

local function dayStamp(epoch)
    return os.date("%Y-%m-%d", epoch)
end

local function fileFor(dayDir, key)
    return ROOT .. "/" .. dayDir .. "/b_" .. key .. ".txt"
end

-- Declared here because writeFrame below calls it, and a `local function` later
-- in the chunk would be an undeclared global at that point rather than an
-- upvalue: the call would silently find nil.
local noteInIndex

-- Declared before writeFrame for the same reason as noteInIndex below.
local prime

--- Append a frame. `squares` maps "x,y" to a square description.
--- Returns false when nothing had changed, so callers can skip the write.
function Store.writeFrame(key, squares, hash)
    prime(key)
    local prev = lastSquares[key] or {}
    local changed, n = {}, 0
    for sk, desc in pairs(squares) do
        if prev[sk] ~= desc then
            n = n + 1
            changed[n] = sk .. "=" .. desc
        end
    end
    -- A square that vanished from the block is a change too: it is recorded as
    -- empty rather than omitted, because omission means "unchanged" here.
    for sk, _ in pairs(prev) do
        if squares[sk] == nil then
            n = n + 1
            changed[n] = sk .. "="
        end
    end
    if n == 0 then return false end

    local epoch = getTimestamp()
    local line = table.concat({
        tostring(epoch),
        string.format("%.4f", getGameTime():getWorldAgeHours()),
        tostring(hash),
        table.concat(changed, ";"),
    }, "\t")

    local day = dayStamp(epoch)
    local w = getFileWriter(fileFor(day, key), true, true)
    if not w then return false end
    w:write(line .. "\n")
    w:close()
    noteInIndex(day, key)

    lastSquares[key] = squares
    return true
end

--- Rebuild the state of a block as it was at or before `epoch`.
--- Returns a map of "x,y" to square description, plus the timestamp actually
--- landed on, or nil when this block has no history that far back.
---
--- Frames are cumulative, so this replays every frame from the start of the day
--- up to the target. Days are walked backwards from the target until one is
--- found, because a block that nobody touched yesterday has no file for
--- yesterday, and its last frame may be several days old.
function Store.stateAt(key, epoch, maxDaysBack)
    local state, found = {}, nil
    maxDaysBack = maxDaysBack or 30

    -- Find the newest day at or before the target that has a file.
    local startDay = nil
    for back = 0, maxDaysBack do
        local d = dayStamp(epoch - back * 86400)
        local r = getFileReader(fileFor(d, key), false)
        if r then
            r:close()
            startDay = back
            break
        end
    end
    if not startDay then return nil, nil end

    -- Replay from the oldest day we can see forward to the target, so that
    -- squares written days ago still count.
    for back = maxDaysBack, startDay, -1 do
        local d = dayStamp(epoch - back * 86400)
        local r = getFileReader(fileFor(d, key), false)
        if r then
            local line = r:readLine()
            while line do
                local ts, rest = string.match(line, "^(%d+)\t[^\t]*\t[^\t]*\t(.*)$")
                ts = tonumber(ts)
                if ts and ts <= epoch then
                    found = ts
                    for pair in string.gmatch(rest, "([^;]+)") do
                        local sk, desc = string.match(pair, "^([%-%d]+,[%-%d]+)=(.*)$")
                        if sk then state[sk] = desc end
                    end
                end
                line = r:readLine()
            end
            r:close()
        end
    end

    if not found then return nil, nil end
    return state, found
end

--- Every frame time available for a block, newest first. Drives the timeline
--- the admin picks from.
function Store.timesFor(key, daysBack)
    local out = {}
    local now = getTimestamp()
    for back = 0, (daysBack or 7) do
        local d = dayStamp(now - back * 86400)
        local r = getFileReader(fileFor(d, key), false)
        if r then
            local line = r:readLine()
            while line do
                local ts = tonumber(string.match(line, "^(%d+)\t"))
                if ts then out[#out + 1] = ts end
                line = r:readLine()
            end
            r:close()
        end
    end
    table.sort(out, function(a, b) return a > b end)
    return out
end


-- ---------------------------------------------------------------------------
-- Named snapshots
-- ---------------------------------------------------------------------------
--
-- A bookmark is a name pinned to a moment: "before the fire", "market finished".
-- Retention never touches one, so a deliberate save outlives the seven days of
-- ordinary history.
--
-- What is stored is a pointer, not a copy. The frames it points at are the
-- ordinary ones, and those live in day directories that retention empties. So a
-- bookmark also records every block it covers, and pruning skips any day still
-- referenced by one. Copying the world instead would be simpler and would
-- duplicate megabytes for something the store already holds.

local BOOKMARKS = ROOT .. "/bookmarks.txt"

--- Every bookmark, newest first.
function Store.bookmarks()
    local out = {}
    local r = getFileReader(BOOKMARKS, false)
    if not r then return out end
    local line = r:readLine()
    while line do
        local at, day, name = string.match(line, "^(%d+)\t([%d%-]+)\t(.*)$")
        if at then
            out[#out + 1] = { at = tonumber(at), day = day, name = name }
        end
        line = r:readLine()
    end
    r:close()
    table.sort(out, function(a, b) return a.at > b.at end)
    return out
end

--- Pin the current moment under a name.
function Store.addBookmark(name, epoch)
    name = (name or ""):gsub("[\t\r\n]", " "):sub(1, 40)
    if name == "" then name = "unnamed" end
    local w = getFileWriter(BOOKMARKS, true, true)
    if not w then return false end
    w:write(string.format("%d\t%s\t%s\n", epoch, dayStamp(epoch), name))
    w:close()
    return true
end

--- Days a bookmark depends on. Pruning must leave these alone.
local function protectedDays()
    local keep = {}
    for _, b in ipairs(Store.bookmarks()) do keep[b.day] = true end
    return keep
end

-- ---------------------------------------------------------------------------
-- Retention
-- ---------------------------------------------------------------------------
--
-- Two things the engine does not give Lua: deleting a file, and listing a
-- directory. Both were checked rather than assumed. So retention cannot remove
-- anything and cannot discover what exists.
--
-- What it can do is open a file without appending, which truncates it to zero
-- bytes. That reclaims the space; an empty file is left behind, costing an inode
-- and nothing else.
--
-- And to know what to truncate, the store keeps its own index: one line per
-- block that has been written on a given day. Written once per block per day,
-- so it costs nothing after the first frame.

local indexedToday = {}

local function indexFile(day) return ROOT .. "/index_" .. day .. ".txt" end

noteInIndex = function(day, key)
    local seen = indexedToday[day]
    if not seen then
        seen = {}
        indexedToday[day] = seen
    end
    if seen[key] then return end
    seen[key] = true
    local w = getFileWriter(indexFile(day), true, true)
    if w then
        w:write(key .. "\n")
        w:close()
    end
end

--- Empty every frame file from days older than `keepDays`.
function Store.prune(keepDays)
    local now = getTimestamp()
    local emptied = 0
    -- A named save is a promise that the moment stays reachable, so the whole
    -- day it lives in survives regardless of the retention setting.
    local protected = protectedDays()
    -- Walk a window past the retention edge rather than all of history: a server
    -- that ran last month has files we can never enumerate, and chasing them
    -- forever would mean opening thousands of paths that do not exist.
    for back = keepDays + 1, keepDays + 14 do
        local day = dayStamp(now - back * 86400)
        local r = (not protected[day]) and getFileReader(indexFile(day), false) or nil
        if r then
            local key = r:readLine()
            while key do
                key = key:gsub("%s+$", "")
                if key ~= "" then
                    local w = getFileWriter(fileFor(day, key), true, false)
                    if w then
                        w:close()
                        emptied = emptied + 1
                    end
                end
                key = r:readLine()
            end
            r:close()
            local iw = getFileWriter(indexFile(day), true, false)
            if iw then iw:close() end
            indexedToday[day] = nil
        end
    end
    if emptied > 0 then
        print("[KnoxRewind] retention: emptied " .. emptied .. " block files")
    end
    return emptied
end

--- Forget the in-memory "last written" state for a block. Called after a
--- restore, because the world no longer matches what we last wrote and the next
--- frame must describe the block in full.
---
--- Marked primed on the way out, so the next write does not helpfully read the
--- old state back off disk and undo the point of asking.
function Store.invalidate(key)
    lastSquares[key] = nil
    primed[key] = true
end

--- Settle what this block last looked like, once per block per server run.
---
--- lastSquares only ever lived in memory, so after a restart every block looked
--- brand new and the first sweep wrote a full frame for each one. On a server
--- that restarts nightly that is the entire visited map rewritten every night,
--- carrying no information that was not already stored. The previous state is on
--- disk and stateAt replays it, so one read puts the comparison back where it
--- was and the first scan after a restart writes only what actually changed
--- while the server was down.
prime = function(key)
    if primed[key] then return end
    primed[key] = true
    if lastSquares[key] ~= nil then return end
    local state = Store.stateAt(key, getTimestamp())
    if not state then return end

    -- Squares recorded as empty are dropped rather than carried over. A replayed
    -- state spells "nothing here any more" as an empty string, while the scanner
    -- spells it by leaving the square out entirely. Keeping both spellings would
    -- make every primed block report each of its empty squares as newly vanished
    -- and write a line saying so, once per block, for no new information.
    local seeded = {}
    for sk, desc in pairs(state) do
        if desc ~= "" then seeded[sk] = desc end
    end
    lastSquares[key] = seeded
end

-- Once an hour is often enough for something measured in days, and it keeps the
-- work far away from the per-tick budgets that protect the simulation.
Events.EveryHours.Add(function()
    local sv = SandboxVars and SandboxVars.KnoxRewind
    local keep = (sv and sv.RetentionDays) or 7
    Store.prune(keep)
end)

return Store
