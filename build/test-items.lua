--[[
Items: serialising, parsing, and rebuilding a nested container.

Nesting is the part worth testing. A rucksack inside a crate is a tree, stored as
a flat depth-prefixed list, and rebuilding it means tracking which container each
depth belongs to. Get that wrong and the beans end up on the crate floor instead
of in the bag, which looks like a successful restore and is not one.
]]

local ROOT = os.getenv("HOME") .. "/Projects/rewind/mod/KnoxRewind/42/media/lua"
package.path = ROOT .. "/shared/?.lua;" .. package.path

local Items = require("KnoxRewind_Items")

local fails = 0
local function ok(cond, label, extra)
    if cond then print("  PASS  " .. label)
    else fails = fails + 1; print("  FAIL  " .. label .. "  " .. tostring(extra)) end
end

-- ---- a fake container tree ------------------------------------------------
local function fakeItem(fullType, cond, used, age, isBag)
    local it
    it = {
        _type = fullType, _cond = cond, _used = used, _age = age,
        getFullType = function() return fullType end,
        getCondition = function() return cond end,
        getUsedDelta = function() return used end,
        getAge = function() return age end,
        setCondition = function(_, v) it._cond = v end,
        setUsedDelta = function(_, v) it._used = v end,
        setAge = function(_, v) it._age = v end,
    }
    if isBag then
        local inner = { _items = {} }
        inner.getItems = function()
            return { size = function() return #inner._items end,
                     get = function(_, i) return inner._items[i + 1] end }
        end
        inner.AddItem = function(_, t)
            local made = fakeItem(t, 100, 1.0, 0)
            inner._items[#inner._items + 1] = made
            return made
        end
        inner.clear = function() inner._items = {} end
        it.getItemContainer = function() return inner end
        it._inner = inner
    end
    return it
end

local function fakeContainer(items)
    local c = { _items = items or {} }
    c.getItems = function()
        return { size = function() return #c._items end,
                 get = function(_, i) return c._items[i + 1] end }
    end
    c.AddItem = function(_, t)
        local isBag = t:find("Bag") ~= nil
        local made = fakeItem(t, 100, 1.0, 0, isBag)
        c._items[#c._items + 1] = made
        return made
    end
    c.clear = function() c._items = {} end
    return c
end

-- ---- describe -------------------------------------------------------------
local bag = fakeItem("Base.Bag_Schoolbag", 90, 1.0, 0, true)
bag._inner._items = { fakeItem("Base.Beans", 100, 1.0, 0),
                      fakeItem("Base.Nails", 100, 0.4, 0) }
local crate = fakeContainer({
    fakeItem("Base.Hammer", 85, 1.0, 0),
    bag,
})

local text = Items.describeContainer(crate)
ok(text:find("Base.Hammer") ~= nil, "hamer staat erin")
ok(text:find("0!Base.Bag_Schoolbag") ~= nil, "tas op diepte 0", text)
ok(text:find("1!Base.Beans") ~= nil, "bonen op diepte 1, in de tas", text)

-- 1.0 is "onaangeroerd" voor een drainable en hoort niet opgeslagen te worden
local hammerPart = text:match("(0!Base%.Hammer![^,]*)")
ok(hammerPart:match("!1%.000") == nil, "usedDelta 1.0 wordt niet opgeslagen", hammerPart)
ok(text:find("0%.400") ~= nil, "halfvolle doos spijkers wel", text)

-- ---- parse ----------------------------------------------------------------
local recs = Items.parse(text)
ok(#recs == 4, "vier items terug", #recs)
ok(recs[1].type == "Base.Hammer" and recs[1].condition == 85, "conditie bewaard",
   tostring(recs[1].condition))
ok(recs[3].depth == 1, "diepte bewaard", recs[3].depth)

-- ---- rebuild --------------------------------------------------------------
local fresh = fakeContainer({})
local made = Items.fillContainer(fresh, recs)
ok(made == 4, "vier items aangemaakt", made)
ok(#fresh._items == 2, "op het hoogste niveau staan er twee", #fresh._items)

local rebuiltBag = fresh._items[2]
ok(rebuiltBag._type == "Base.Bag_Schoolbag", "tweede is de tas", rebuiltBag._type)
ok(rebuiltBag._inner and #rebuiltBag._inner._items == 2,
   "de bonen zitten IN de tas, niet ernaast",
   rebuiltBag._inner and #rebuiltBag._inner._items)
ok(fresh._items[1]._cond == 85, "conditie is teruggezet", fresh._items[1]._cond)

-- Twee keer hetzelfde moment terugzetten mag niet stapelen: de container wordt
-- geleegd voor hij gevuld wordt. Anders is elke herhaalde poging een duplicatie.
Items.fillContainer(fresh, recs)
ok(#fresh._items == 2, "opnieuw terugzetten stapelt niet", #fresh._items)

-- ---- randgevallen ---------------------------------------------------------
ok(Items.describeContainer(nil) == "", "nil container geeft lege string")
ok(#Items.parse("") == 0, "lege tekst geeft lege lijst")
ok(#Items.parse("rommel zonder velden") == 0, "onzin wordt genegeerd")

print(fails == 0 and "\nRESULT: alles ok" or ("\nRESULT: " .. fails .. " gefaald"))
os.exit(fails == 0 and 0 or 1)
