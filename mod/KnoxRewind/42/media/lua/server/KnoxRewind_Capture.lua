--[[
Knox Rewind, capture.

Two tracks feed one queue.

  Track 1, events. OnObjectAdded, OnObjectAboutToBeRemoved and
  OnDestroyIsoThumpable mark the block they happened in as dirty. Cheap, exact,
  and immediate.

  Track 2, the sweep. A slow round-robin over the blocks loaded around online
  players, enqueuing each in turn. This exists because track 1 provably misses
  things: burning a wall *down* removes an object and raises an event, but
  burning it *black* only sets an overlay sprite and raises nothing. Repainting
  is the same shape. Both are visible in the square description, so the scan
  finds them even though no event announced them.

Both tracks only enqueue. One scanner drains the queue, hashes each block, and
writes a frame only when something actually differs, so the two tracks cannot
duplicate work and the sweep costs nothing beyond the scan it shares.

Everything is paced by a per-tick square budget. Nothing here iterates an
unbounded set in one tick, which is the whole reason this can run on a live
server.
]]

if isClient() then return end

require "KnoxRewind_Shared"
require "KnoxRewind_Items"
require "KnoxRewind_Store"
local KR = KnoxRewind

KR.Capture = KR.Capture or {}
local Cap = KR.Capture

local queue, queued = {}, {}     -- pending block keys, and a set to dedupe
local scanning = nil             -- block being scanned right now

-- One cursor per player rather than one for the server. Sharing it meant each
-- player advanced it in turn, so five players online gave each of them a fifth
-- of the ring coverage a lone player got: the busier the server, the slower the
-- sweep came round to anybody. Keyed by username, which is what the round-robin
-- is actually per.
local sweepCursors = {}

-- How many scans in a row have found a block unchanged, and how many of its
-- turns it still owes before it is looked at again.
--
-- The overwhelming majority of what the sweep looks at is a street nobody has
-- touched since yesterday, rescanned on every circuit forever. Each scan that
-- changes nothing doubles how many turns the block sits out, up to a ceiling, so
-- a quiet block settles into a cheap heartbeat while a burning one is still
-- looked at every time the cursor reaches it.
--
-- Counted in turns rather than in sweep passes on purpose. The cursor takes
-- about forty passes to come round the ring once, so a wait measured in passes
-- would have to exceed forty before it delayed anything at all, and every
-- sensible ceiling is below that. In turns the ceiling means what it says: 32 is
-- one scan per 32 circuits.
--
-- Events reset the wait to nothing, so this only delays finding changes that
-- raise no event at all, and only on blocks that have already been still for a
-- while. The ceiling is the worst case for those, and it is the sandbox option.
--
-- ponytail: these two tables grow with every block a player has ever walked
-- past and are never pruned. A few hundred thousand small entries is megabytes,
-- not gigabytes. Prune by last-seen if that ever stops being true.
local cold, skips = {}, {}

-- Assigned below, called from the scanner above it.
local everyNth

local function opt(name, default)
    local sv = SandboxVars and SandboxVars.KnoxRewind
    if not sv then return default end
    local v = sv[name]
    if v == nil then return default end
    return v
end

local function enqueue(bx, by, z, front)
    local key = KR.blockKey(bx, by, z)
    if queued[key] then return end
    queued[key] = true
    if front then
        table.insert(queue, 1, key)
    else
        queue[#queue + 1] = key
    end
end

--- Mark the block containing a square as needing a frame. Events use this, and
--- they go to the front: a wall someone just knocked down is more urgent than
--- the sweep's next routine block.
function Cap.touch(square)
    if not square then return end
    local bx, by = KR.blockOf(square:getX(), square:getY())
    local key = KR.blockKey(bx, by, square:getZ())
    -- Something happened here, so whatever the sweep had concluded about this
    -- block being quiet is now wrong.
    cold[key] = 0
    skips[key] = 0
    enqueue(bx, by, square:getZ(), true)
end

-- ---------------------------------------------------------------------------
-- Scanning
-- ---------------------------------------------------------------------------


--- Is the world loaded around this block?
---
--- Tested by asking for the ground-level square at the block's origin: a loaded
--- chunk always has squares at z=0, and an unloaded one has none at any level.
---
--- This replaced getCell():getChunk(bx, by), which looked right and returned nil
--- every single time. That call belongs to IsoChunkMap and takes an index local
--- to the loaded window, not absolute chunk coordinates, so nothing was ever
--- recorded. Verified against the API rather than assumed this time.
local function blockLoaded(bx, by)
    return getCell():getGridSquare(bx * KR.BLOCK, by * KR.BLOCK, 0) ~= nil
end

local function startBlock(key)
    local bx, by, z = string.match(key, "^(%-?%d+)_(%-?%d+)_(%-?%d+)$")
    if not bx then return nil end
    return {
        key = key,
        x0 = tonumber(bx) * KR.BLOCK,
        y0 = tonumber(by) * KR.BLOCK,
        z = tonumber(z),
        -- Frozen for the whole block. Reading the option per square would let a
        -- setting changed mid-scan produce a block that is half described.
        withItems = opt("RecordItems", false),
        i = 0,                       -- how many of the block's squares are done
        squares = {},
        text = {},
        seen = 0,
    }
end

--- Scan up to `budget` squares, continuing across ticks. Returns the number of
--- squares actually looked at, so the caller can spend its budget elsewhere.
local function scanSome(budget)
    local done = 0
    while done < budget do
        if not scanning then
            local key = table.remove(queue, 1)
            if not key then return done end
            queued[key] = nil
            scanning = startBlock(key)
            if not scanning then return done end
        end

        local s = scanning
        local total = KR.BLOCK * KR.BLOCK
        while s.i < total and done < budget do
            local dx = s.i % KR.BLOCK
            local dy = math.floor(s.i / KR.BLOCK)
            local sq = getCell():getGridSquare(s.x0 + dx, s.y0 + dy, s.z)
            if sq then
                s.seen = s.seen + 1
                local desc = KR.describeSquare(sq, s.withItems)
                if desc ~= "" then
                    local sk = (s.x0 + dx) .. "," .. (s.y0 + dy)
                    s.squares[sk] = desc
                    s.text[#s.text + 1] = sk .. "=" .. desc
                end
            end
            s.i = s.i + 1
            done = done + 1
        end

        if s.i >= total then
            -- Ask the engine whether the chunk is still loaded, rather than
            -- inferring it from squares that came back nil.
            --
            -- Counting nils was wrong above ground level: at z=1 a roof block is
            -- part roof and part open sky, and the sky squares are legitimately
            -- absent. Discarding on any nil meant no roof was ever recorded, so
            -- a restore left burnt roofs standing over clean walls.
            if s.seen > 0 and blockLoaded(math.floor(s.x0 / KR.BLOCK),
                                          math.floor(s.y0 / KR.BLOCK)) then
                table.sort(s.text)
                local wrote = KR.Store.writeFrame(s.key, s.squares,
                                                  KR.hash(table.concat(s.text, ";")))
                -- A block that produced a frame is alive and goes back to being
                -- looked at every turn. One that did not is a little quieter
                -- than it was.
                --
                -- Both decided here rather than when the sweep queues the block,
                -- because here is where the answer is known. Setting the wait at
                -- queueing time meant every block was scheduled from the outcome
                -- of the scan before last, and the whole ladder ran a lap late.
                cold[s.key] = wrote and 0 or ((cold[s.key] or 0) + 1)
                skips[s.key] = everyNth(s.key, opt("SweepQuietMax", 32)) - 1
            end
            scanning = nil
        end
    end
    return done
end

-- ---------------------------------------------------------------------------
-- The sweep
-- ---------------------------------------------------------------------------
--
-- Walk the blocks around each online player, a few per pass, forever. The radius
-- is deliberately smaller than the server's load radius: a block right at the
-- edge is the one most likely to unload halfway through a scan, and a partial
-- scan is thrown away.

local SWEEP_RADIUS = 4        -- in blocks, so 40 tiles either way

-- Levels swept, relative to the player. Sweeping only the player's own level
-- misses every roof: a player walks on z=0 and the roof above them is z=1, so a
-- burnt roof was never recorded and a restore left it charred while the walls
-- underneath came back clean. Found the hard way.
--
-- Upward only, and no further than two. A basement is z=-1, but a player
-- standing in one is on that level already and sweeps it; going down from
-- outdoors would scan solid rock forever.
local SWEEP_LEVELS = { 0, 1, 2 }

--- One turn in every how many, given how long the block has been quiet.
--- Doubling, capped by the sandbox option: 1 there means every turn, which is
--- exactly the behaviour this replaced.
everyNth = function(key, ceiling)
    if type(ceiling) ~= "number" or ceiling < 1 then ceiling = 1 end
    local n = cold[key] or 0
    if n <= 0 then return 1 end
    local wait = 1
    for _ = 1, n do
        wait = wait * 2
        if wait >= ceiling then return ceiling end
    end
    return wait
end

--- Put a block in the queue unless it still owes turns from the last time it
--- came back unchanged.
local function sweepEnqueue(bx, by, z)
    local key = KR.blockKey(bx, by, z)
    local left = skips[key]
    if left and left > 0 then
        skips[key] = left - 1
        return
    end
    enqueue(bx, by, z, false)
end

local function sweepPass()
    local players = getOnlinePlayers()
    if not players or players:size() == 0 then return end
    local span = SWEEP_RADIUS * 2 + 1
    local perPlayer = 2

    for i = 0, players:size() - 1 do
        local p = players:get(i)
        if p then
            local who = (p.getUsername and p:getUsername()) or tostring(i)
            local pbx, pby = KR.blockOf(p:getX(), p:getY())
            local pz = math.floor(p:getZ())
            local cursor = sweepCursors[who] or 0
            for _ = 1, perPlayer do
                local idx = cursor % (span * span)
                local dx = idx % span - SWEEP_RADIUS
                local dy = math.floor(idx / span) - SWEEP_RADIUS
                for _, dz in ipairs(SWEEP_LEVELS) do
                    -- Levels above open ground hold nothing, so the scan there
                    -- costs a lookup per square and writes no frame. Those are
                    -- the first blocks the backoff quietens down.
                    sweepEnqueue(pbx + dx, pby + dy, pz + dz)
                end
                cursor = cursor + 1
            end
            sweepCursors[who] = cursor
        end
    end
end

-- ---------------------------------------------------------------------------
-- Wiring
-- ---------------------------------------------------------------------------

local sweepEvery, sweepTick = 30, 0

local function onTick()
    if opt("Enabled", true) == false then return end
    scanSome(opt("ScanSquaresPerTick", 100))

    sweepTick = sweepTick + 1
    if sweepTick >= sweepEvery then
        sweepTick = 0
        if opt("SweepEnabled", true) then sweepPass() end
    end
end

local function onObjectAdded(obj)
    if obj and obj.getSquare then Cap.touch(obj:getSquare()) end
end

local function onObjectRemoved(obj)
    if obj and obj.getSquare then Cap.touch(obj:getSquare()) end
end

local function onThumpableDestroyed(obj, _player)
    if obj and obj.getSquare then Cap.touch(obj:getSquare()) end
end

Events.OnTick.Add(onTick)
Events.OnObjectAdded.Add(onObjectAdded)
Events.OnObjectAboutToBeRemoved.Add(onObjectRemoved)
Events.OnDestroyIsoThumpable.Add(onThumpableDestroyed)

--- Queue a block immediately, jumping the sweep. Used by a named save, where
--- waiting for the sweep to come round would make the name point at a moment
--- that was never recorded.
function Cap.forceBlock(bx, by, z)
    if not blockLoaded(bx, by) then return false end
    local key = KR.blockKey(bx, by, z)
    KR.Store.invalidate(key)                      -- force a full frame, not a diff
    cold[key] = 0                                 -- and ignore any quiet period
    skips[key] = 0
    enqueue(bx, by, z, true)
    return true
end

--- For the admin command and the tests: how much work is outstanding.
function Cap.status()
    return #queue, scanning and scanning.key or nil
end

print("[KnoxRewind] capture ready, v" .. KR.VERSION)

return Cap
