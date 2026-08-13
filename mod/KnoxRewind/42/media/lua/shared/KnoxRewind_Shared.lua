--[[
Knox Rewind, shared vocabulary.

Everything here is pure: block arithmetic, turning a square into a string, and
hashing that string. No world writes, no file access, no events. Both sides load
it so a coordinate means the same thing everywhere.
]]

KnoxRewind = KnoxRewind or {}
local KR = KnoxRewind

KR.VERSION = "0.6.0"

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
--   colour    paint, and whatever else has stained the object
--
-- Objects with no sprite are skipped: they are invisible bookkeeping the engine
-- keeps on the square, and they are neither restorable nor worth diffing.

local SEP_OBJ = "|"
local SEP_FIELD = "^"

-- Ground items are not on any object, so they are recorded as a pseudo-object
-- with this sprite name. It cannot collide with a real sprite because no sprite
-- name starts with @.
KR.GROUND = "@ground"

-- Colour lives in three places on an IsoObject and none of them are the sprite:
--
--   tintr/tintg/tintb   floats, 1,1,1 when untouched
--   customColor         what the paint bucket writes, null when never painted
--
-- Leaving these out meant a restored wall came back stripped: the right sprite,
-- the right overlay, and somebody's paint job gone. Recorded only when it
-- differs from the default, so an unpainted world costs one empty field per
-- object rather than sixteen characters.
--
-- ColorInfo exposes r, g, b and a as public fields. It has getR, getG and getB
-- but no getA, so the fields are read directly rather than half of each.
local function describeColor(obj)
    local out = nil

    local r, g, b = obj.tintr, obj.tintg, obj.tintb
    if r and g and b and (r < 0.999 or g < 0.999 or b < 0.999) then
        out = string.format("t%.3f,%.3f,%.3f", r, g, b)
    end

    if obj.getCustomColor then
        local ok, c = pcall(function() return obj:getCustomColor() end)
        if ok and c and c.r then
            local painted = string.format("c%.3f,%.3f,%.3f,%.3f", c.r, c.g, c.b, c.a or 1)
            out = out and (out .. "+" .. painted) or painted
        end
    end

    return out or ""
end

-- Exported so the restore can ask "what colour is this object now" in exactly
-- the notation the frame uses. Comparing two strings avoids deciding how close
-- two floats have to be before they count as the same paint.
KR.describeColor = function(obj) return obj and describeColor(obj) or "" end

--- Parse a colour field back into its parts. Either half may be absent.
function KR.parseColor(text)
    if not text or text == "" then return nil end
    local out = nil
    for part in string.gmatch(text, "([^%+]+)") do
        local kind = part:sub(1, 1)
        local nums = {}
        for n in string.gmatch(part:sub(2), "([^,]+)") do nums[#nums + 1] = tonumber(n) end
        if kind == "t" and #nums >= 3 then
            out = out or {}
            out.tint = { r = nums[1], g = nums[2], b = nums[3] }
        elseif kind == "c" and #nums >= 3 then
            out = out or {}
            out.custom = { r = nums[1], g = nums[2], b = nums[3], a = nums[4] or 1 }
        end
    end
    return out
end

--- One object as a string, or nil when it is not worth recording.
--- A fourth field carries container contents when `withItems` is set, and a
--- fifth carries colour.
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
        .. SEP_FIELD .. describeColor(obj)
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

--- Split one object into its fields, however many it happens to carry.
---
--- Positional rather than one pattern per shape. Frames written before contents
--- existed have three fields, frames written before colour have four, and this
--- one has five. A history recorded by an older version stays readable instead
--- of silently restoring nothing, and the next field costs a line here.
local function splitFields(chunk)
    local out, n = {}, 0
    for f in string.gmatch(chunk .. SEP_FIELD, "([^%^]*)%" .. SEP_FIELD) do
        n = n + 1
        out[n] = f
    end
    return out
end

--- Split a square description back into its objects.
function KR.parseSquare(text)
    local out = {}
    if not text or text == "" then return out end
    for chunk in string.gmatch(text, "([^" .. SEP_OBJ .. "]+)") do
        local f = splitFields(chunk)
        local sprite = f[1]
        if sprite and sprite ~= "" then
            local contents = f[4] or ""
            out[#out + 1] = {
                sprite = sprite,
                overlay = ((f[2] or "") ~= "" and f[2] or nil),
                health = tonumber(f[3] or ""),
                contents = (contents ~= "" and contents or nil),
                color = KR.parseColor(f[5]),
                colorText = f[5] or "",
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
