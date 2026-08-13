--[[
Knox Rewind, items.

Serialising and rebuilding inventory items: the contents of containers and the
things lying loose on the ground.

This is kept apart from the object code because it carries a risk the rest of the
mod does not. Restoring a wall puts a wall back. Restoring items *creates* items,
and if a player emptied a crate before asking for a restore, those beans now
exist twice. There is no clever way around that: the tool cannot know whether the
crate was emptied by the griefer or by its owner ten minutes earlier.

So the mod's job is to be honest rather than clever. Contents are off by default,
the option says plainly what it costs, and every restore that creates items logs
how many and for whom, so an operator can see it happening.

Format, flat and depth-prefixed:

    0!Base.Hammer!85!!  ,  1!Base.Nails!!0.4!

Depth 0 sits directly in the container; depth 1 sits inside the last depth-0
item; and so on. A bag inside a crate is a tree, and a flat list with depths is
the cheapest encoding of a tree that survives a string split.
]]

KnoxRewind = KnoxRewind or {}
local KR = KnoxRewind

KR.Items = KR.Items or {}
local Items = KR.Items

local SEP_ITEM = ","
local SEP_FIELD = "!"
local MAX_DEPTH = 3          -- a bag in a crate in a car boot is already unusual

--- Four properties, chosen because they are the ones a player would notice.
--- Condition is the axe that is nearly blunt, uses is the half-empty petrol can,
--- age is the food that is about to turn.
local function describeItem(item, depth, out)
    if not item then return end
    local full = item.getFullType and item:getFullType()
    if not full or full == "" then return end

    local cond, used, age = "", "", ""
    if item.getCondition then
        local ok, v = pcall(function() return item:getCondition() end)
        if ok and v then cond = tostring(v) end
    end
    if item.getUsedDelta then
        local ok, v = pcall(function() return item:getUsedDelta() end)
        -- 1.0 is "untouched" for a drainable, so recording it would bloat every
        -- line with a value that means nothing.
        if ok and v and v < 1.0 then used = string.format("%.3f", v) end
    end
    if item.getAge then
        local ok, v = pcall(function() return item:getAge() end)
        if ok and v and v > 0 then age = string.format("%.2f", v) end
    end

    out[#out + 1] = table.concat({ depth, full, cond, used, age }, SEP_FIELD)

    if depth < MAX_DEPTH and item.getItemContainer then
        local ok, inner = pcall(function() return item:getItemContainer() end)
        if ok and inner and inner.getItems then
            local list = inner:getItems()
            if list then
                for i = 0, list:size() - 1 do
                    describeItem(list:get(i), depth + 1, out)
                end
            end
        end
    end
end

--- Everything in a container, as one string. Empty when there is nothing.
function Items.describeContainer(container)
    if not container or not container.getItems then return "" end
    local list = container:getItems()
    if not list or list:size() == 0 then return "" end
    local out = {}
    for i = 0, list:size() - 1 do
        describeItem(list:get(i), 0, out)
    end
    return table.concat(out, SEP_ITEM)
end

--- Everything lying loose on a square.
function Items.describeGround(square)
    if not square or not square.getWorldObjects then return "" end
    local objs = square:getWorldObjects()
    if not objs or objs:size() == 0 then return "" end
    local out = {}
    for i = 0, objs:size() - 1 do
        local w = objs:get(i)
        local item = w and w.getItem and w:getItem()
        if item then describeItem(item, 0, out) end
    end
    return table.concat(out, SEP_ITEM)
end

--- Parse back into a flat list of {depth, type, condition, used, age}.
function Items.parse(text)
    local out = {}
    if not text or text == "" then return out end
    for chunk in string.gmatch(text, "([^" .. SEP_ITEM .. "]+)") do
        local d, full, cond, used, age = string.match(
            chunk, "^(%d)!([^!]*)!([^!]*)!([^!]*)!([^!]*)$")
        if full and full ~= "" then
            out[#out + 1] = {
                depth = tonumber(d) or 0,
                type = full,
                condition = tonumber(cond),
                used = tonumber(used),
                age = tonumber(age),
            }
        end
    end
    return out
end

--- Put an item's recorded state back on a freshly created item.
function Items.applyState(item, rec)
    if not item or not rec then return end
    if rec.condition and item.setCondition then
        pcall(function() item:setCondition(rec.condition) end)
    end
    if rec.used and item.setUsedDelta then
        pcall(function() item:setUsedDelta(rec.used) end)
    end
    if rec.age and item.setAge then
        pcall(function() item:setAge(rec.age) end)
    end
end

--- Refill a container from a parsed list. The container is emptied first: this
--- sets contents rather than adding to them, so restoring the same moment twice
--- cannot stack two copies of everything.
--- Returns how many items were created.
function Items.fillContainer(container, records)
    if not container then return 0 end
    if container.clear then pcall(function() container:clear() end) end

    local made = 0
    local stack = {}          -- stack[depth] = the container to add into
    stack[0] = container

    for _, rec in ipairs(records) do
        local target = stack[rec.depth]
        if target and target.AddItem then
            local ok, item = pcall(function() return target:AddItem(rec.type) end)
            if ok and item then
                Items.applyState(item, rec)
                made = made + 1
                if item.getItemContainer then
                    local ok2, inner = pcall(function() return item:getItemContainer() end)
                    if ok2 and inner then stack[rec.depth + 1] = inner end
                end
            end
        end
    end
    return made
end

--- Put loose items back on a square. Existing ground items are removed first,
--- for the same reason containers are emptied first.
function Items.fillGround(square, records)
    if not square then return 0 end

    local objs = square.getWorldObjects and square:getWorldObjects()
    if objs then
        for i = objs:size() - 1, 0, -1 do
            local w = objs:get(i)
            if w then pcall(function() square:transmitRemoveItemFromSquare(w) end) end
        end
    end

    local made = 0
    local stack = {}          -- stack[depth] = container to add the next level into

    for _, rec in ipairs(records) do
        local item = nil
        if rec.depth == 0 then
            -- Loose on the floor.
            local ok, w = pcall(function()
                return square:AddWorldInventoryItem(rec.type, 0, 0, 0)
            end)
            if ok and w then item = (w.getItem and w:getItem()) or w end
        else
            -- Inside the bag that was dropped a moment ago. Without this branch
            -- a rucksack on the floor would come back empty, which looks like a
            -- successful restore and is not one.
            local target = stack[rec.depth]
            if target and target.AddItem then
                local ok, it = pcall(function() return target:AddItem(rec.type) end)
                if ok then item = it end
            end
        end

        if item then
            Items.applyState(item, rec)
            made = made + 1
            if item.getItemContainer then
                local ok2, inner = pcall(function() return item:getItemContainer() end)
                if ok2 and inner then stack[rec.depth + 1] = inner end
            end
        end
    end
    return made
end

return Items
