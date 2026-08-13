package.path = os.getenv("HOME") .. "/Projects/rewind/mod/KnoxRewind/42/media/lua/shared/?.lua;" .. package.path
local KR = require("KnoxRewind_Shared")

local fails = 0
local function ok(cond, label, extra)
    if cond then print("  PASS  " .. label)
    else fails = fails + 1; print("  FAIL  " .. label .. "  " .. tostring(extra)) end
end

-- blockOf, inclusief negatieve coordinaten want de map heeft die niet maar
-- floor() op negatieve getallen is de klassieke plek waar dit soort code breekt
local bx, by = KR.blockOf(10730, 10630)
ok(bx == 1073 and by == 1063, "blockOf(10730,10630) = 1073,1063", bx .. "," .. by)
bx, by = KR.blockOf(9, 9)
ok(bx == 0 and by == 0, "blockOf(9,9) = 0,0", bx .. "," .. by)
bx, by = KR.blockOf(-1, -1)
ok(bx == -1 and by == -1, "blockOf(-1,-1) = -1,-1 (floor, niet afkappen)", bx .. "," .. by)

-- een rechthoek binnen een enkel blok mag maar 1 blok opleveren
local b = KR.blocksInRect(11, 11, 18, 18, 0)
ok(#b == 1, "rechthoek binnen een blok -> 1 blok", #b)

-- een rechthoek die precies op een blokgrens ligt raakt er vier
b = KR.blocksInRect(9, 9, 10, 10, 0)
ok(#b == 4, "rechthoek over een blokgrens -> 4 blokken", #b)

-- omgedraaide hoeken moeten hetzelfde antwoord geven, want een admin klikt
-- rechtsonder net zo vaak eerst als linksboven
local a1 = #KR.blocksInRect(100, 100, 140, 140, 0)
local a2 = #KR.blocksInRect(140, 140, 100, 100, 0)
ok(a1 == a2 and a1 == 25, "hoeken omgedraaid geeft hetzelfde", a1 .. " vs " .. a2)

-- serialisatie heen en terug
local text = "walls_burnt_01_5^overlay_scorch_2^85|floors_01_3^^"
local objs = KR.parseSquare(text)
ok(#objs == 2, "parseSquare vindt 2 objecten", #objs)
ok(objs[1].sprite == "walls_burnt_01_5", "sprite bewaard", objs[1].sprite)
ok(objs[1].overlay == "overlay_scorch_2", "overlay bewaard", tostring(objs[1].overlay))
ok(objs[1].health == 85, "health als getal", tostring(objs[1].health))
ok(objs[2].overlay == nil, "lege overlay wordt nil", tostring(objs[2].overlay))

-- lege invoer mag niet ontploffen
ok(#KR.parseSquare("") == 0, "lege square geeft lege lijst")
ok(#KR.parseSquare(nil) == 0, "nil geeft lege lijst")

-- kleur, het vijfde veld. een geverfde muur die terugkomt in de standaardkleur
-- is precies de bug die dit veld bestaat om te voorkomen
local painted = KR.parseSquare("walls_01_5^^100^^c0.900,0.200,0.200,1.000")
ok(painted[1].color ~= nil, "kleurveld wordt gelezen")
ok(painted[1].color.custom ~= nil, "customColor herkend", tostring(painted[1].color))
ok(math.abs(painted[1].color.custom.r - 0.9) < 0.001, "rood klopt",
   painted[1].color and painted[1].color.custom and painted[1].color.custom.r)
ok(painted[1].color.tint == nil, "geen tint opgegeven blijft nil")

local both = KR.parseSquare("walls_01_5^^100^^t0.500,0.500,0.500+c0.100,0.200,0.300,0.400")
ok(both[1].color.tint ~= nil and both[1].color.custom ~= nil, "tint en custom naast elkaar")
ok(math.abs(both[1].color.tint.g - 0.5) < 0.001, "tint groen klopt")
ok(math.abs(both[1].color.custom.a - 0.4) < 0.001, "alpha klopt")

ok(KR.parseColor("") == nil, "leeg kleurveld geeft nil")
ok(KR.parseColor(nil) == nil, "nil kleurveld geeft nil")

-- oude frames zonder kleurveld moeten blijven werken, want de historie op de
-- server is geschreven door een versie die dit veld niet kende
local old3 = KR.parseSquare("walls_01_5^overlay_scorch_2^85")
ok(old3[1].sprite == "walls_01_5" and old3[1].health == 85 and old3[1].color == nil,
   "frame met drie velden blijft leesbaar")
local old4 = KR.parseSquare("crate_01_2^^100^0!Base.Beans!100!!")
ok(old4[1].contents == "0!Base.Beans!100!!" and old4[1].color == nil,
   "frame met vier velden blijft leesbaar", tostring(old4[1].contents))

-- het grondpseudo-object heeft geen kleur en mag daar niet over struikelen
local ground = KR.parseSquare("@ground^^^0!Base.Hammer!85!!")
ok(ground[1].isGround and ground[1].color == nil, "grondobject zonder kleurveld")

-- de hash moet verf zien, anders schrijft de sweep geen frame als iemand
-- een muur overschildert
local hp1 = KR.hash("walls_01_5^^100^^")
local hp2 = KR.hash("walls_01_5^^100^^c0.900,0.200,0.200,1.000")
ok(hp1 ~= hp2, "hash ziet verf als verandering", hp1 .. " vs " .. hp2)

-- de hash moet een scorch-overlay zien, want dat is precies wat brand doet
-- zonder ook maar een event af te vuren
local h1 = KR.hash("walls_01_5^^100")
local h2 = KR.hash("walls_01_5^overlay_scorch_2^100")
ok(h1 ~= h2, "hash ziet een scorch-overlay als verandering", h1 .. " vs " .. h2)
local h3 = KR.hash("walls_01_5^^100")
ok(h1 == h3, "hash is stabiel voor gelijke invoer")

print(fails == 0 and "\nRESULT: alles ok" or ("\nRESULT: " .. fails .. " gefaald"))
os.exit(fails == 0 and 0 or 1)
