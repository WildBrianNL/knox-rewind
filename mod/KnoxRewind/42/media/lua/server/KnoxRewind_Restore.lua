--[[
Knox Rewind, restore.

A job walks a rectangle block by block. For each block it reads the stored state
at the target time, compares it against the world now, and turns the difference
into a short list of operations. Those operations are then applied a few per
tick.

Three things about the shape of this, all of them deliberate.

It is a diff, not a rebuild. Clearing the rectangle and replaying the frame would
be far less code and far worse: thousands of objects churned to change forty,
and every client watching the whole area flicker.

A block that is not loaded is not an error. The server only keeps a few hundred
metres around each player, so a burnt district is usually larger than what can be
touched from where the admin stands. Such blocks stay queued and the job tells
the admin which way to walk. Half-finishing quietly would be the worst of the
three options.

The undo point is free. Planning already reads every square in the block, so the
current state is written as an ordinary frame on the way past. Picking the wrong
time is the likeliest mistake with this tool, and this makes the way back one
action instead of a hunt.
]]

if isClient() then return end

require "KnoxRewind_Shared"
require "KnoxRewind_Items"
require "KnoxRewind_Store"
local KR = KnoxRewind

KR.Restore = KR.Restore or {}
local Restore = KR.Restore

local job = nil        -- one at a time, on purpose: two jobs over one rectangle
                       -- would race each other square by square

local function opt(name, default)
    local sv = SandboxVars and SandboxVars.KnoxRewind
    if not sv then return default end
    local v = sv[name]
    if v == nil then return default end
    return v
end

-- ---------------------------------------------------------------------------
-- Diffing one square
-- ---------------------------------------------------------------------------
--
-- Objects are matched by sprite, greedily, in order. Matching by list position
-- would be simpler and wrong: adding one object to a square shifts everything
-- after it and would make an untouched wall look like a change.

--- Does the engine still know this sprite?
---
--- Sprites are stored by name, which is what makes tile mods work at all: a
--- tile from a mod is just another string. The flip side is that removing a
--- tile mod leaves names in the history that no longer resolve, and building an
--- object from one produces something invisible that a player cannot interact
--- with or remove. Cheaper to skip it and say so.
local spriteCache = {}
local function spriteExists(name)
    local hit = spriteCache[name]
    if hit ~= nil then return hit end
    local ok, spr = pcall(function() return getSprite(name) end)
    local exists = (ok and spr ~= nil) or false
    spriteCache[name] = exists
    return exists
end

local function diffSquare(sq, targetText, curText, ops, counts, allowContainers, withItems)
    local want = KR.parseSquare(targetText)
    local objs = sq:getObjects()

    -- Ground items are a pseudo-object rather than a real one, so they are
    -- pulled out and handled as a set: "the floor here should hold these".
    local wantGround = nil
    local realWant = {}
    for _, w in ipairs(want) do
        if w.isGround then wantGround = w.contents or ""
        else realWant[#realWant + 1] = w end
    end
    want = realWant

    if withItems then
        local haveGround = nil
        for _, c in ipairs(KR.parseSquare(curText)) do
            if c.isGround then haveGround = c.contents or "" end
        end
        haveGround = haveGround or ""
        if (wantGround or "") ~= haveGround then
            ops[#ops + 1] = { kind = "ground", sq = sq, contents = wantGround or "" }
            counts.items = counts.items + 1
        end
    end

    local have, n = {}, 0
    local wantIndex = 0
    for i = 0, objs:size() - 1 do
        local o = objs:get(i)
        local sprite = o:getSprite()
        if sprite and sprite:getName() then
            n = n + 1
            have[n] = { obj = o, sprite = sprite:getName(), used = false }
        end
    end

    local function isContainer(o)
        return o.getContainer and o:getContainer() ~= nil
    end

    for _, w in ipairs(want) do
        -- Where this object sat in the frame. transmitAddObjectToSquare passes
        -- its index straight to AddTileObject, so an object put back at the end
        -- of the list renders in the wrong order: the reason a restored wall
        -- came back looking like a different shade of the same wall.
        wantIndex = wantIndex + 1

        local match = nil
        for _, h in ipairs(have) do
            if not h.used and h.sprite == w.sprite then
                h.used = true
                match = h
                break
            end
        end
        if match then
            -- Same object, possibly a different face. This is the fire case:
            -- a wall that stayed standing but turned black.
            local ov = match.obj.getOverlaySprite and match.obj:getOverlaySprite()
            local curOverlay = (ov and ov.getName) and ov:getName() or nil
            if curOverlay ~= w.overlay then
                ops[#ops + 1] = { kind = "reface", obj = match.obj, overlay = w.overlay }
                counts.reface = counts.reface + 1
            end
            -- The object survived but its paint did not, or somebody repainted
            -- it since. Compared as text, in the frame's own notation, so two
            -- floats never have to be judged near enough to each other.
            if KR.describeColor(match.obj) ~= (w.colorText or "") then
                ops[#ops + 1] = { kind = "recolor", obj = match.obj, color = w.color }
                counts.recolor = counts.recolor + 1
            end
            -- The crate is still standing; only what is inside it differs.
            if withItems and allowContainers and w.contents ~= nil then
                local okc, c = pcall(function() return match.obj:getContainer() end)
                if okc and c and KR.Items.describeContainer(c) ~= w.contents then
                    ops[#ops + 1] = { kind = "refill", obj = match.obj, contents = w.contents }
                    counts.items = counts.items + 1
                end
            end
        else
            -- Adding is always allowed. A restored container arrives empty,
            -- because contents are not stored at all, so it can never duplicate
            -- anything. Only removal needs the guard below.
            if not spriteExists(w.sprite) then
                -- Most likely a tile mod that has been removed since.
                counts.missing = counts.missing + 1
                counts.missingNames[w.sprite] = true
            else
                ops[#ops + 1] = { kind = "add", sq = sq, sprite = w.sprite,
                                  overlay = w.overlay, health = w.health,
                                  color = w.color, index = wantIndex - 1,
                                  contents = (withItems and allowContainers) and w.contents or nil }
                counts.add = counts.add + 1
            end
        end
    end

    for _, h in ipairs(have) do
        if not h.used then
            -- A container standing here now was not in the target frame, so a
            -- restore would delete it and everything inside. That is somebody's
            -- storage, and the loss is unrecoverable because contents are never
            -- stored. Left alone unless the operator has explicitly said so.
            if isContainer(h.obj) and not allowContainers then
                counts.skipped = counts.skipped + 1
            else
                ops[#ops + 1] = { kind = "remove", obj = h.obj }
                counts.remove = counts.remove + 1
            end
        end
    end
end

-- ---------------------------------------------------------------------------
-- Planning one block
-- ---------------------------------------------------------------------------

--- Returns true when the block was dealt with, false when it is not loaded and
--- should be tried again later.
local function planBlock(b)
    local key = KR.blockKey(b.bx, b.by, b.z)
    local target = KR.Store.stateAt(key, job.epoch)
    if not target then
        job.noHistory = job.noHistory + 1
        return true                    -- nothing stored: nothing to restore
    end

    -- Whether the area is reachable is a question about the chunk, not about
    -- individual squares. Above ground a block is part building and part open
    -- sky, and the sky squares are legitimately nil; treating that as "not
    -- loaded" would queue every roof block forever and the job would never end.
    -- Loaded is a question about the area, not about one square: above ground a
    -- block is part building and part open sky. Ground level answers it, because
    -- a loaded chunk always has squares there.
    if getCell():getGridSquare(b.bx * KR.BLOCK, b.by * KR.BLOCK, 0) == nil then
        return false
    end

    local x0, y0 = b.bx * KR.BLOCK, b.by * KR.BLOCK
    local cur = {}
    for dx = 0, KR.BLOCK - 1 do
        for dy = 0, KR.BLOCK - 1 do
            local x, y = x0 + dx, y0 + dy
            if x >= job.x1 and x <= job.x2 and y >= job.y1 and y <= job.y2 then
                local sq = getCell():getGridSquare(x, y, b.z)
                if sq then
                    cur[x .. "," .. y] = KR.describeSquare(sq, job.withItems)
                end
            end
        end
    end

    -- The undo point, written before a single object is touched. Never during a
    -- dry run: a preview that writes history is not a preview.
    if not job.dryRun and opt("SnapshotBeforeRestore", true) then
        local text = {}
        for sk, desc in pairs(cur) do text[#text + 1] = sk .. "=" .. desc end
        table.sort(text)
        KR.Store.writeFrame(key, cur, KR.hash(table.concat(text, ";")))
    end

    local allowContainers = opt("RestoreContainers", false)
    for sk, curText in pairs(cur) do
        local wantText = target[sk] or ""
        if wantText ~= curText then
            job.counts.squares = job.counts.squares + 1
            local x, y = string.match(sk, "^(%-?%d+),(%-?%d+)$")
            local sq = getCell():getGridSquare(tonumber(x), tonumber(y), b.z)
            if sq then
                diffSquare(sq, wantText, curText, job.ops, job.counts,
                           allowContainers, job.withItems)
            end
        end
    end

    KR.Store.invalidate(key)
    return true
end

-- ---------------------------------------------------------------------------
-- Applying
-- ---------------------------------------------------------------------------

-- Sprite types the engine builds a dedicated class for. A door made with
-- IsoObject.getNew is a picture of a door: it draws, and nothing else about it
-- works, including being removed. The engine's own loader picks the class from
-- the sprite type, and CellLoader.DoTileObjectCreation is that code, public and
-- callable. It appends to the square itself and returns nothing, so the object
-- has to be fished back out afterwards.
--
-- Anything of type `normal` is genuinely a plain IsoObject, so the cheap path
-- stays for the overwhelming majority of walls and floors, and keeps control of
-- the index that the typed path gives up.
local typedTypes = nil
local function isTyped(spr)
    if typedTypes == nil then
        typedTypes = {}
        local T = IsoObjectType
        if T then
            for _, n in ipairs({ "doorW", "doorN", "doorFrW", "doorFrN",
                                 "windowFN", "windowFW",
                                 "curtainN", "curtainS", "curtainW", "curtainE",
                                 "lightswitch", "radio", "jukebox", "tree",
                                 "isMoveAbleObject" }) do
                if T[n] then typedTypes[#typedTypes + 1] = T[n] end
            end
        end
    end
    if #typedTypes == 0 then return false end
    local ok, t = pcall(function() return spr:getType() end)
    if not ok or t == nil then return false end
    for _, v in ipairs(typedTypes) do
        if t == v then return true end
    end
    return false
end

--- Build the object and put it on the square. Returns it, or nil.
local function createObject(sq, spriteName, index)
    local spr = getSprite(spriteName)

    if spr and CellLoader and CellLoader.DoTileObjectCreation and isTyped(spr) then
        local before = sq:getObjects():size()
        local ok = pcall(function()
            CellLoader.DoTileObjectCreation(spr, spr:getType(), sq, getCell(),
                                            sq:getX(), sq:getY(), sq:getZ(), spriteName)
        end)
        if ok and sq:getObjects():size() > before then
            local objs = sq:getObjects()
            local obj = objs:get(objs:size() - 1)
            -- The loader added it locally. Clients still have to be told.
            if obj and obj.transmitCompleteItemToClients then
                pcall(function() obj:transmitCompleteItemToClients() end)
            end
            return obj
        end
    end

    -- The pattern vanilla itself uses in ISDestroyStuffAction: build the object,
    -- then transmit the add so connected clients see it without reloading.
    local obj = IsoObject.getNew(sq, spriteName, spriteName, false)
    if not obj then return nil end
    local size = sq:getObjects():size()
    local at = index or size
    if at > size then at = size end
    if at < 0 then at = 0 end
    sq:transmitAddObjectToSquare(obj, at)
    return obj
end

--- Put recorded colour back on an object. Both halves are optional.
local function applyColor(obj, color)
    if not obj then return end
    if color and color.tint then
        obj.tintr, obj.tintg, obj.tintb = color.tint.r, color.tint.g, color.tint.b
    else
        obj.tintr, obj.tintg, obj.tintb = 1, 1, 1
    end
    if obj.setCustomColor then
        if color and color.custom then
            local c = color.custom
            pcall(function() obj:setCustomColor(c.r, c.g, c.b, c.a or 1) end)
        else
            -- Stripping paint is a restore too: the frame says this wall was
            -- bare, so leaving somebody's later paint job on it is wrong.
            pcall(function() obj:setCustomColor(nil) end)
        end
    end
    if obj.transmitCustomColorToClients then
        pcall(function() obj:transmitCustomColorToClients() end)
    end
end

local function applyOp(op)
    if op.kind == "remove" then
        local sq = op.obj:getSquare()
        if sq then sq:transmitRemoveItemFromSquare(op.obj) end

    elseif op.kind == "add" then
        local obj = createObject(op.sq, op.sprite, op.index)
        if obj then
            if op.overlay then obj:setOverlaySprite(op.overlay) end
            if op.health and obj.setHealth then pcall(function() obj:setHealth(op.health) end) end
            applyColor(obj, op.color)
            if op.contents then
                local okc, c = pcall(function() return obj:getContainer() end)
                if okc and c then
                    KR.Items.fillContainer(c, KR.Items.parse(op.contents))
                    if obj.transmitCompleteItemToClients then
                        pcall(function() obj:transmitCompleteItemToClients() end)
                    end
                end
            end
        end

    elseif op.kind == "reface" then
        if op.overlay then
            op.obj:setOverlaySprite(op.overlay)
        elseif op.obj.setOverlaySprite then
            op.obj:setOverlaySprite(nil)
        end
        if op.obj.transmitUpdatedSpriteToClients then
            op.obj:transmitUpdatedSpriteToClients()
        end

    elseif op.kind == "recolor" then
        applyColor(op.obj, op.color)

    elseif op.kind == "refill" then
        local okc, c = pcall(function() return op.obj:getContainer() end)
        if okc and c then
            KR.Items.fillContainer(c, KR.Items.parse(op.contents))
            if op.obj.transmitCompleteItemToClients then
                pcall(function() op.obj:transmitCompleteItemToClients() end)
            end
        end

    elseif op.kind == "ground" then
        KR.Items.fillGround(op.sq, KR.Items.parse(op.contents))
    end
end

-- ---------------------------------------------------------------------------
-- The job
-- ---------------------------------------------------------------------------

--- Start a restore. Corners in either order; z is a list of levels.
--- `dryRun` plans everything and applies nothing, which is what the confirmation
--- screen is built from. Same code path as the real thing on purpose: a preview
--- computed by a second implementation is a preview that can disagree with what
--- actually happens.
function Restore.start(x1, y1, x2, y2, levels, epoch, username, dryRun)
    if job then return false, "a restore is already running" end
    if x1 > x2 then x1, x2 = x2, x1 end
    if y1 > y2 then y1, y2 = y2, y1 end

    local blocks = {}
    for _, z in ipairs(levels) do
        for _, b in ipairs(KR.blocksInRect(x1, y1, x2, y2, z)) do
            blocks[#blocks + 1] = b
        end
    end

    job = {
        x1 = x1, y1 = y1, x2 = x2, y2 = y2,
        epoch = epoch, user = username,
        blocks = blocks, blockIndex = 1, pending = {},
        ops = {}, opIndex = 1,
        counts = { add = 0, remove = 0, reface = 0, recolor = 0, skipped = 0,
                   items = 0, missing = 0, missingNames = {}, squares = 0 },
        withItems = opt("RestoreContainerContents", false),
        done = 0, noHistory = 0,
        dryRun = dryRun and true or false,
        started = getTimestamp(),
    }
    return true
end

function Restore.cancel()
    job = nil
end

--- Progress for the admin, in the shape the interface shows it.
function Restore.status()
    if not job then return nil end
    local total = #job.blocks
    local waiting = #job.pending + (total - job.blockIndex + 1)
    local names = {}
    for n in pairs(job.counts.missingNames) do names[#names + 1] = n end
    return {
        dryRun = job.dryRun,
        done = total - waiting,
        total = total,
        waiting = waiting,
        ops = #job.ops - job.opIndex + 1,
        applied = job.opIndex - 1,
        counts = job.counts,
        missingNames = names,
        epoch = job.epoch,
        width = job.x2 - job.x1 + 1,
        height = job.y2 - job.y1 + 1,
        noHistory = job.noHistory,
        secondsLeft = math.ceil((#job.ops - job.opIndex + 1) / math.max(1, opt("OpsPerTick", 50)) / 30),
    }
end

local function tick()
    if not job then return end

    -- Plan ahead only as far as needed: a full plan of a district would read
    -- every block up front, and most of them are not loaded yet anyway.
    if #job.ops - job.opIndex < 200 then
        local tries = 0
        while job.blockIndex <= #job.blocks and tries < 4 do
            local b = job.blocks[job.blockIndex]
            if planBlock(b) then
                job.blockIndex = job.blockIndex + 1
            else
                job.pending[#job.pending + 1] = b
                job.blockIndex = job.blockIndex + 1
            end
            tries = tries + 1
        end
        -- Blocks that were not loaded get another turn once the first pass ends,
        -- which is what lets the admin walk into them.
        if job.blockIndex > #job.blocks and #job.pending > 0 then
            job.blocks = job.pending
            job.pending = {}
            job.blockIndex = 1
        end
    end

    local budget = opt("OpsPerTick", 50)
    local spent = 0
    while job.opIndex <= #job.ops and spent < budget do
        if not job.dryRun then
            local ok, err = pcall(applyOp, job.ops[job.opIndex])
            if not ok then print("[KnoxRewind] restore op failed: " .. tostring(err)) end
        end
        job.opIndex = job.opIndex + 1
        spent = spent + 1
    end

    if job.opIndex > #job.ops and job.blockIndex > #job.blocks and #job.pending == 0 then
        print(string.format(
            "[KnoxRewind] %s finished for %s: +%d -%d ~%d, %d recoloured, %d item ops, %d skipped, %d blocks without history",
            job.dryRun and "preview" or "restore",
            tostring(job.user), job.counts.add, job.counts.remove, job.counts.reface,
            job.counts.recolor, job.counts.items, job.counts.skipped, job.noHistory))
        local names = {}
        for n in pairs(job.counts.missingNames) do names[#names + 1] = n end
        KR.Restore.lastPlan = {
            counts = job.counts, dryRun = job.dryRun, missingNames = names,
            epoch = job.epoch, width = job.x2 - job.x1 + 1,
            height = job.y2 - job.y1 + 1, noHistory = job.noHistory,
            blocks = #job.blocks,
        }
        job = nil
    end
end

Events.OnTick.Add(tick)

return Restore
