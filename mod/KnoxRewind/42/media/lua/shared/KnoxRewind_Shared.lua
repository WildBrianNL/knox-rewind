--[[
Knox Rewind, shared vocabulary.

Everything here is pure: block arithmetic, turning a square into a string, and
hashing that string. No world writes, no file access, no events. Both sides load
it so a coordinate means the same thing everywhere.
]]

KnoxRewind = KnoxRewind or {}
local KR = KnoxRewind

KR.VERSION = "0.5.1"

-- One block is one Project Zomboid chunk. Matching the engine's own grid means a
-- block never straddles two chunks, so a block is either fully loaded or not
-- loaded at all and there is no third case to handle.
KR.BLOCK = 10

--- Block containing a world square.
function KR.blockOf(x, y)
    return math.floor(x / KR.BLOCK), math.floor(y / KR.BLOCK)
end

--- Key for a block. Used as a table key and as a filename, so it may not contain
--- anything a filesystem objects to.
function KR.blockKey(bx, by, z)
    return string.format("%d_%d_%d", bx, by, z)
end

--- Every block touching a rectangle, inclusive of both corners.
function KR.blocksInRect(x1, y1, x2, y2, z)
    if x1 > x2 then x1, x2 = x2, x1 end
    if y1 > y2 then y1, y2 = y2, y1 end
    local out = {}
    local bx1, by1 = KR.blockOf(x1, y1)
    local bx2, by2 = KR.blockOf(x2, y2)
    for bx = bx1, bx2 do
        for by = by1, by2 do
            out[#out + 1] = { bx = bx, by = by, z = z }
        end
    end
    return out
end

-- ---------------------------------------------------------------------------
-- Serialising a square
-- ---------------------------------------------------------------------------
--
-- The description has to be complete enough to rebuild the square and cheap
-- enough to compute thousands of times a second. Three things go in per object:
--
--   sprite    what it looks like and, in practice, what it is
--   overlay   the scorch mark fire leaves behind. Burning a wall down removes
--             the object, but burning it *black* only sets an overlay sprite and
--             raises no event at all, so leaving this out would make a gutted
--             house look untouched to us.
--   health    so a wall chopped to 20% comes back at 20% rather than pristine
--
-- Objects with no sprite are skipped: they are invisible bookkeeping the engine
-- keeps on the square, and they are neither restorable nor worth diffing.

local SEP_OBJ = "|"
local SEP_FIELD = "^"

-- Ground items are not on any object, so they are recorded as a pseudo-object
-- with this sprite name. It cannot collide with a real sprite because no sprite
-- name starts with @.
KR.GROUND = "@ground"

--- One object as a string, or nil when it is not worth recording.
--- A fourth field carries container contents when `withItems` is set.
function KR.describeObject(obj, withItems)
    if not obj then return nil end
    local sprite = obj:getSprite()
    if not sprite then return nil end
    local name = sprite:getName()
    if not name or name == "" then return nil end

    local overlay = ""
    local ov = obj.getOverlaySprite and obj:getOverlaySprite()
    if ov and ov.getName then overlay = ov:getName() or "" end

    local health = ""
    if obj.getHealth then
        local ok, h = pcall(function() return obj:getHealth() end)
        if ok and h then health = tostring(h) end
    end

    local contents = ""
    if withItems and KR.Items and obj.getContainer then
        local ok, c = pcall(function() return obj:getContainer() end)
        if ok and c then contents = KR.Items.describeContainer(c) end
    end

    return name .. SEP_FIELD .. overlay .. SEP_FIELD .. health .. SEP_FIELD .. contents
end

--- Every object on a square, in order, as one string. Order matters: it is what
--- lets a diff say "the third object changed" instead of comparing sets.
function KR.describeSquare(square, withItems)
    if not square then return "" end
    local objs = square:getObjects()
    if not objs then return "" end
    local parts, n = {}, 0
    for i = 0, objs:size() - 1 do
        local d = KR.describeObject(objs:get(i), withItems)
        if d then
            n = n + 1
            parts[n] = d
        end
    end
    if withItems and KR.Items then
        local ground = KR.Items.describeGround(square)
        if ground ~= "" then
            n = n + 1
            parts[n] = KR.GROUND .. SEP_FIELD .. SEP_FIELD .. SEP_FIELD .. ground
        end
    end
    return table.concat(parts, SEP_OBJ)
end

--- Split a square description back into its objects.
function KR.parseSquare(text)
    local out = {}
    if not text or text == "" then return out end
    for chunk in string.gmatch(text, "([^" .. SEP_OBJ .. "]+)") do
        -- The fourth field is optional so that frames written before contents
        -- were recorded still parse. An old history stays readable rather than
        -- silently restoring nothing.
        local sprite, overlay, health, contents = string.match(
            chunk, "^([^%^]*)%^([^%^]*)%^([^%^]*)%^(.*)$")
        if not sprite then
            sprite, overlay, health = string.match(chunk, "^([^%^]*)%^([^%^]*)%^([^%^]*)$")
            contents = ""
        end
        if sprite then
            out[#out + 1] = {
                sprite = sprite,
                overlay = (overlay ~= "" and overlay or nil),
                health = tonumber(health),
                contents = (contents ~= "" and contents or nil),
                isGround = (sprite == KR.GROUND),
            }
        end
    end
    return out
end

-- ---------------------------------------------------------------------------
-- Hashing
-- ---------------------------------------------------------------------------
--
-- djb2. Not cryptographic and it does not need to be: the only question ever
-- asked of it is "does this block look different from the last time we saw it",
-- and a collision costs one missed frame rather than a wrong restore. It is
-- chosen for being cheap, because the sweep runs it on every loaded block
-- forever.

function KR.hash(text)
    local h = 5381
    for i = 1, #text do
        h = (h * 33 + string.byte(text, i)) % 4294967296
    end
    return h
end

return KR
