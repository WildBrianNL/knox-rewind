--[[
Knox Rewind, the server side of the conversation.

Every request is checked here rather than in the interface. A client is a thing
a player controls, so a hidden menu is decoration and not a permission: the only
check that counts is this one.
]]

if isClient() then return end

require "KnoxRewind_Shared"
require "KnoxRewind_Store"
require "KnoxRewind_Restore"
local KR = KnoxRewind

local MODULE = "KnoxRewind"

local function isAdmin(player)
    if not player then return false end
    local role = player:getAccessLevel()
    if not role then return false end
    role = string.lower(role)
    return role == "admin" or role == "overseer" or role == "gm"
end

local function deny(player, why)
    sendServerCommand(player, MODULE, "Denied", { reason = why })
end

--- Which levels a rectangle covers. Every level, always: restoring one storey of
--- a house leaves a roof resting on a wall that is no longer there.
local LEVELS = { 0, 1, 2, 3, 4, 5, 6, 7 }

local handlers = {}

--- The times an area can be taken back to, merged across every block it touches.
function handlers.Times(player, args)
    local seen, out = {}, {}

    -- Coverage is counted only for levels that exist here. Every rectangle spans
    -- eight z-levels and most of them are empty sky, so counting all of them
    -- would report "8 of 64 recorded" for a perfectly covered house and read as
    -- broken.
    local covered, present = 0, 0

    for _, z in ipairs(LEVELS) do
        for _, b in ipairs(KR.blocksInRect(args.x1, args.y1, args.x2, args.y2, z)) do
            local key = KR.blockKey(b.bx, b.by, b.z)
            local anyTime = KR.Store.timesFor(key, 30)
            if #anyTime > 0 then
                covered = covered + 1
                present = present + 1
            elseif z == 0 then
                -- Ground level always counts: if it has no history, it is a gap.
                present = present + 1
            end
            for _, ts in ipairs(anyTime) do
                -- Rounded to the minute. A block-by-block list would offer the
                -- admin forty timestamps a second apart that all mean the same
                -- moment, which is a worse question than it looks.
                local minute = ts - (ts % 60)
                if not seen[minute] then
                    seen[minute] = true
                    out[#out + 1] = minute
                end
            end
        end
    end
    table.sort(out, function(a, b) return a > b end)

    -- Grouped by day rather than sent as one long list. With retention at seven
    -- days an active area can have hundreds of moments, and a flat list of
    -- clock times is unreadable: the same "18:42" appears every day of the
    -- week. Days give the eye somewhere to land.
    --
    -- Per-day caps rather than one overall cap, so a busy today cannot squeeze
    -- last Tuesday out of the list entirely.
    local days, order = {}, {}
    for _, ts in ipairs(out) do
        local key = os.date("%Y-%m-%d", ts)
        local d = days[key]
        if not d then
            d = { day = key, label = os.date("%a %d %b", ts), times = {} }
            days[key] = d
            order[#order + 1] = d
        end
        if #d.times < 40 then d.times[#d.times + 1] = ts end
    end

    sendServerCommand(player, MODULE, "Times",
        { days = order, covered = covered, present = present })
end

--- Warn about a settings combination that reads as working and is not: restoring
--- items only ever puts back what recording stored, and if recording was off
--- when the damage happened there is nothing there. The operator finds out at
--- the worst possible moment otherwise.
local warnedCombo = false
local function checkSettings(player)
    local sv = SandboxVars and SandboxVars.KnoxRewind
    if not sv then return end
    if sv.RestoreContainerContents and not sv.RecordItems and not warnedCombo then
        warnedCombo = true
        sendServerCommand(player, MODULE, "Warn", { text =
            "Restore items is on but Record items is off, so no item history exists" })
    end
end

--- Pin the moment. The area is scanned first so the frames actually exist:
--- naming a moment the sweep has not reached yet would save a name pointing at
--- nothing, which is worse than refusing.
function handlers.Save(player, args)
    local pending = 0
    for _, z in ipairs(LEVELS) do
        for _, b in ipairs(KR.blocksInRect(args.x1, args.y1, args.x2, args.y2, z)) do
            if KR.Capture and KR.Capture.forceBlock then
                if KR.Capture.forceBlock(b.bx, b.by, b.z) then pending = pending + 1 end
            end
        end
    end
    KR.Store.addBookmark(args.name, getTimestamp())
    sendServerCommand(player, MODULE, "Saved",
        { name = args.name, blocks = pending })
    print(string.format("[KnoxRewind] %s saved '%s' over %d blocks",
                        player:getUsername(), tostring(args.name), pending))
end

function handlers.Bookmarks(player)
    sendServerCommand(player, MODULE, "Bookmarks", { list = KR.Store.bookmarks() })
end

local function beginJob(player, args, dryRun)
    checkSettings(player)
    local ok, err = KR.Restore.start(
        args.x1, args.y1, args.x2, args.y2, LEVELS, args.epoch,
        player:getUsername(), dryRun)
    if not ok then
        deny(player, err)
        return
    end
    sendServerCommand(player, MODULE, "Started", { dryRun = dryRun and true or false })
end

function handlers.Preview(player, args) beginJob(player, args, true) end
function handlers.Run(player, args) beginJob(player, args, false) end

function handlers.Cancel(player)
    KR.Restore.cancel()
    sendServerCommand(player, MODULE, "Cancelled", {})
end

function handlers.Status(player)
    local st = KR.Restore.status()
    if not st then
        sendServerCommand(player, MODULE, "Status",
            { idle = true, last = KR.Restore.lastPlan })
    else
        sendServerCommand(player, MODULE, "Status", st)
    end
end

--- What happened on one square, newest first. This is the inspector, and it
--- names names, which is the whole point of having it.
function handlers.Inspect(player, args)
    local sv = SandboxVars and SandboxVars.KnoxRewind
    if sv and sv.InspectMode == false then
        deny(player, "the tile inspector is switched off on this server")
        return
    end
    local bx, by = KR.blockOf(args.x, args.y)
    local key = KR.blockKey(bx, by, args.z)
    local sk = args.x .. "," .. args.y
    local out, last = {}, nil
    for _, ts in ipairs(KR.Store.timesFor(key, 30)) do
        local state = KR.Store.stateAt(key, ts)
        local desc = state and state[sk] or ""
        if desc ~= last then
            out[#out + 1] = { at = ts, desc = desc }
            last = desc
        end
        if #out >= 20 then break end
    end
    sendServerCommand(player, MODULE, "Inspect", { x = args.x, y = args.y, entries = out })
end

local function onClientCommand(module, command, player, args)
    if module ~= MODULE then return end
    local h = handlers[command]
    if not h then return end
    if not isAdmin(player) then
        deny(player, "Knox Rewind is restricted to admins")
        return
    end
    local ok, err = pcall(h, player, args or {})
    if not ok then
        print("[KnoxRewind] command " .. command .. " failed: " .. tostring(err))
        deny(player, "the server hit an error, see the log")
    end
end

Events.OnClientCommand.Add(onClientCommand)

print("[KnoxRewind] server ready, v" .. KR.VERSION)
