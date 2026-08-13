--[[
Knox Rewind, the admin's side.

Right-click to mark two corners, then pick a time. The window shows what a
restore would change before it changes anything, and the same window becomes the
progress display once it is running.

Nothing here is a permission. Every request is checked again on the server,
because a menu that is merely hidden is not a lock.
]]

require "KnoxRewind_Shared"
local KR = KnoxRewind

KR.UI = KR.UI or { a = nil, b = nil, times = nil, plan = nil, window = nil, picker = nil }
local UI = KR.UI

local MODULE = "KnoxRewind"

local function say(text)
    local p = getPlayer()
    if p then p:Say(text) end
end

local function canUse(player)
    if isDebugEnabled() then return true end
    local role = player:getAccessLevel()
    if not role then return false end
    role = string.lower(role)
    return role == "admin" or role == "overseer" or role == "gm"
end

local function rectText()
    if not (UI.a and UI.b) then return "no area marked" end
    local w = math.abs(UI.a.x - UI.b.x) + 1
    local h = math.abs(UI.a.y - UI.b.y) + 1
    return w .. " x " .. h .. " tiles"
end

local function ago(epoch)
    local mins = math.floor((getTimestamp() - epoch) / 60)
    if mins < 60 then return mins .. " min ago" end
    local hours = math.floor(mins / 60)
    if hours < 24 then return hours .. "h " .. (mins % 60) .. "m ago" end
    return math.floor(hours / 24) .. "d " .. (hours % 24) .. "h ago"
end

-- ---------------------------------------------------------------------------
-- The window
-- ---------------------------------------------------------------------------

-- Declared ahead of the picker, which calls it when the second corner lands.
local openWindow

local Window = ISPanel:derive("KnoxRewindWindow")

local C = {
    bg     = { 0.055, 0.055, 0.065 },
    panel  = { 0.095, 0.095, 0.110 },
    row    = { 0.125, 0.125, 0.142 },
    line   = { 0.20,  0.20,  0.23  },
    amber  = { 0.91,  0.65,  0.23  },
    ink    = { 0.94,  0.93,  0.90  },
    dim    = { 0.62,  0.61,  0.59  },
    muted  = { 0.45,  0.45,  0.44  },
    good   = { 0.45,  0.78,  0.45  },
    bad    = { 0.85,  0.38,  0.34  },
    warn   = { 0.92,  0.72,  0.30  },
}

local TITLE_H, PAD, ROW_H = 32, 16, 24

local function fmtDur(sec)
    if sec < 60 then return sec .. "s" end
    return math.floor(sec / 60) .. "m " .. (sec % 60) .. "s"
end

function Window:new(x, y)
    local o = ISPanel.new(self, x, y, 760, 580)
    o.moveWithMouse = true
    o.backgroundColor = { r = C.bg[1], g = C.bg[2], b = C.bg[3], a = 0.97 }
    o.borderColor = { r = C.line[1], g = C.line[2], b = C.line[3], a = 1 }
    return o
end

function Window:createChildren()
    ISPanel.createChildren(self)

    -- Two columns: the timeline on the left, everything about the selected
    -- moment on the right. A single column meant the plan pushed the list off
    -- the bottom exactly when both mattered most.
    local listW = 300
    local listY = TITLE_H + 58
    local listH = self.height - listY - 60

    self.list = ISScrollingListBox:new(PAD, listY, listW, listH)
    self.list:initialise()
    self.list:instantiate()
    self.list.itemheight = ROW_H
    self.list.drawBorder = false
    self.list.backgroundColor = { r = C.panel[1], g = C.panel[2], b = C.panel[3], a = 1 }
    self.list.doDrawItem = Window.drawRow
    self.list:setOnMouseDownFunction(self, Window.onRowClick)
    self:addChild(self.list)

    local bw, bh = 116, 30
    local by = self.height - bh - PAD
    self.saveBtn    = ISButton:new(PAD, by, bw, bh, "Save as...", self, Window.onSave)
    self.previewBtn = ISButton:new(PAD + bw + 8, by, bw, bh, "Preview", self, Window.onPreview)
    self.runBtn     = ISButton:new(PAD + (bw + 8) * 2, by, bw, bh, "Restore", self, Window.onRun)
    self.cancelBtn  = ISButton:new(self.width - 84 - PAD, by, 84, bh, "Close", self, Window.onCancel)
    for _, b in ipairs({ self.saveBtn, self.previewBtn, self.runBtn, self.cancelBtn }) do
        b:initialise(); b:instantiate()
        b.borderColor = { r = C.line[1], g = C.line[2], b = C.line[3], a = 1 }
        self:addChild(b)
    end
    self.saveBtn.backgroundColor    = { r = 0.13, g = 0.20, b = 0.15, a = 1 }
    self.previewBtn.backgroundColor = { r = 0.15, g = 0.15, b = 0.18, a = 1 }
    self.runBtn.backgroundColor     = { r = 0.30, g = 0.20, b = 0.06, a = 1 }
    self.cancelBtn.backgroundColor  = { r = 0.12, g = 0.12, b = 0.14, a = 1 }
    self.runBtn:setEnable(false)
end

--- Rows are either a day header or a moment. Headers are clickable and collapse
--- their day, because seven days of an active area is hundreds of rows.
function Window:drawRow(y, item, alt)
    local lb = self
    local d = item.item

    if d and d.kind == "day" then
        lb:drawRect(0, y, lb:getWidth(), ROW_H - 1, 1, 0.16, 0.16, 0.19)
        lb:drawText((d.open and "-  " or "+  ") .. d.label, 10, y + 4,
                    C.ink[1], C.ink[2], C.ink[3], 1, UIFont.Small)
        local n = tostring(d.count)
        local w = getTextManager():MeasureStringX(UIFont.Small, n)
        lb:drawText(n, lb:getWidth() - w - 12, y + 4,
                    C.muted[1], C.muted[2], C.muted[3], 1, UIFont.Small)
        return y + ROW_H
    end

    if not d then
        lb:drawText(item.text, 12, y + 4, C.muted[1], C.muted[2], C.muted[3], 1, UIFont.Small)
        return y + ROW_H
    end

    local sel = lb.selected == item.index
    if sel then
        lb:drawRect(0, y, lb:getWidth(), ROW_H - 1, 0.24, C.amber[1], C.amber[2], C.amber[3])
        lb:drawRect(0, y, 3, ROW_H - 1, 1, C.amber[1], C.amber[2], C.amber[3])
    end
    local col = sel and C.ink or C.dim
    lb:drawText(d.clock, 26, y + 4, col[1], col[2], col[3], 1, UIFont.Small)
    if d.mark then
        lb:drawText("* " .. d.mark, 78, y + 4,
                    C.amber[1], C.amber[2], C.amber[3], 1, UIFont.Small)
    else
        local w = getTextManager():MeasureStringX(UIFont.Small, d.ago)
        lb:drawText(d.ago, lb:getWidth() - w - 12, y + 4,
                    C.muted[1], C.muted[2], C.muted[3], 1, UIFont.Small)
    end
    return y + ROW_H
end

--- ISScrollingListBox calls this with `item.item`, so the row data arrives
--- directly rather than wrapped. Unwrapping it again found nil and headers
--- silently refused to open.
function Window:onRowClick(d)
    if d and d.kind == "day" then
        d.open = not d.open
        if UI.window then
            UI.window:rebuildList()
            -- A header is not a moment. Leaving it selected would arm Preview
            -- with nothing to preview.
            UI.window.list.selected = 0
        end
    end
end

--- Rebuild from UI.days, honouring which days are open.
function Window:rebuildList()
    local keep = self.list.selected
    self.list:clear()
    if not UI.days or #UI.days == 0 then
        self.list:addItem("Nothing recorded here yet", nil)
        return
    end
    for _, day in ipairs(UI.days) do
        if day.open == nil then day.open = (day == UI.days[1]) end   -- today opens
        day.kind, day.count = "day", #day.times
        self.list:addItem(day.label, day)
        if day.open then
            for _, ts in ipairs(day.times) do
                self.list:addItem("", {
                    kind = "time", at = ts,
                    clock = os.date("%H:%M", ts), ago = ago(ts),
                    mark = UI.marks and UI.marks[ts] or nil,
                })
            end
        end
    end
    if keep and keep <= #self.list.items then self.list.selected = keep end
end

function Window:selectedEpoch()
    local i = self.list.selected
    local item = i and self.list.items[i]
    local d = item and item.item
    if d and d.kind == "time" then return d.at, d.mark end
    return nil
end

-- ---------------------------------------------------------------------------
-- The detail column
-- ---------------------------------------------------------------------------


--- Draw text, wrapping at the panel edge. Long sprite names and warnings ran off
--- the right of the window before this existed; the panel is a fixed width and
--- the strings are not.
function Window:wrap(x, y, text, colour, maxW)
    local words, line, out = {}, "", {}
    for w in string.gmatch(text, "%S+") do words[#words + 1] = w end
    for _, w in ipairs(words) do
        local try = (line == "") and w or (line .. " " .. w)
        if getTextManager():MeasureStringX(UIFont.Small, try) > maxW and line ~= "" then
            out[#out + 1] = line
            line = w
        else
            line = try
        end
    end
    if line ~= "" then out[#out + 1] = line end
    for i, l in ipairs(out) do
        self:drawText(l, x, y + (i - 1) * 15, colour[1], colour[2], colour[3], 1, UIFont.Small)
    end
    return y + #out * 15
end

function Window:stat(x, y, n, label, colour)
    local v = tostring(n or 0)
    local c = (n and n > 0) and colour or C.muted
    self:drawText(v, x, y, c[1], c[2], c[3], 1, UIFont.Medium)
    local w = getTextManager():MeasureStringX(UIFont.Medium, v)
    self:drawText(label, x + w + 6, y + 4, C.dim[1], C.dim[2], C.dim[3], 1, UIFont.Small)
end

function Window:line(x, y, left, right, colour)
    colour = colour or C.dim
    self:drawText(left, x, y, C.muted[1], C.muted[2], C.muted[3], 1, UIFont.Small)
    local w = getTextManager():MeasureStringX(UIFont.Small, right)
    self:drawText(right, self.width - PAD - w, y, colour[1], colour[2], colour[3], 1, UIFont.Small)
end

function Window:prerender()
    ISPanel.prerender(self)

    self:drawRect(0, 0, self.width, TITLE_H, 1, 0.085, 0.085, 0.10)
    self:drawRect(0, TITLE_H - 2, self.width, 2, 1, C.amber[1], C.amber[2], C.amber[3])
    self:drawText("KNOX REWIND", PAD, 9, C.amber[1], C.amber[2], C.amber[3], 1, UIFont.Small)
    local rt = rectText()
    local rw = getTextManager():MeasureStringX(UIFont.Small, rt)
    self:drawText(rt, self.width - rw - PAD, 9, C.dim[1], C.dim[2], C.dim[3], 1, UIFont.Small)

    -- Coverage, always visible: the question before breaking anything.
    local cy = TITLE_H + 12
    if UI.present and UI.present > 0 then
        local full = UI.covered >= UI.present
        local col = full and C.good or C.warn
        self:drawText(full
            and string.format("All %d blocks recorded", UI.present)
            or string.format("%d of %d blocks recorded, still catching up",
                             UI.covered, UI.present),
            PAD, cy, col[1], col[2], col[3], 1, UIFont.Small)
    else
        self:drawText("Nothing recorded here yet", PAD, cy, C.bad[1], C.bad[2], C.bad[3], 1, UIFont.Small)
    end
    self:drawText("History", PAD, cy + 20, C.muted[1], C.muted[2], C.muted[3], 1, UIFont.Small)

    local dx = PAD + 300 + 20
    local dy = TITLE_H + 34
    self:drawRect(dx - 8, dy - 10, self.width - dx - PAD + 8,
                  self.height - dy - 52, 1, C.panel[1], C.panel[2], C.panel[3])

    local s = UI.status
    if s and not s.idle then
        self:renderRunning(dx, dy, s)
    elseif UI.plan then
        self:renderPlan(dx, dy, UI.plan)
    else
        self:renderIdle(dx, dy)
    end
end

function Window:renderIdle(x, y)
    self:drawText("Pick a moment on the left", x, y, C.ink[1], C.ink[2], C.ink[3], 1, UIFont.Medium)
    local maxW = self.width - x - PAD
    local ny = self:wrap(x, y + 28,
        "Preview works out exactly what would change and shows it here. " ..
        "Nothing is touched until you press Restore.", C.muted, maxW)
    self:wrap(x, ny + 12,
        "Save as... pins this area under a name that the retention setting " ..
        "never deletes, so it is still there next week.", C.muted, maxW)
end

function Window:renderPlan(x, y, p)
    local ts = p.epoch and (os.date("%a %d %b, %H:%M", p.epoch) .. "   " .. ago(p.epoch)) or ""
    self:drawText("Restoring to", x, y, C.muted[1], C.muted[2], C.muted[3], 1, UIFont.Small)
    self:drawText(ts, x, y + 15, C.ink[1], C.ink[2], C.ink[3], 1, UIFont.Medium)

    local c = p.counts or {}
    local sy = y + 48
    self:stat(x, sy, c.add, "objects put back", C.good)
    self:stat(x, sy + 26, c.remove, "removed", C.bad)
    self:stat(x, sy + 52, c.reface, "scorched or refaced", C.amber)

    local iy = sy + 84
    self:drawRect(x, iy - 8, self.width - x - PAD, 1, 1, C.line[1], C.line[2], C.line[3])
    if p.width and p.height then
        self:line(x, iy, "Area", p.width .. " x " .. p.height .. " tiles")
    end
    if p.blocks then
        self:line(x, iy + 17, "Blocks scanned", tostring(p.blocks))
    end
    if c.squares then
        self:line(x, iy + 34, "Tiles differing", tostring(c.squares))
    end
    if (c.items or 0) > 0 then
        self:line(x, iy + 51, "Item changes", tostring(c.items), C.warn)
    end
    if (c.skipped or 0) > 0 then
        self:line(x, iy + 68, "Containers left alone", tostring(c.skipped))
    end
    -- Paint is its own row rather than being folded into the scorch count. They
    -- look the same in a total and mean different things: one is fire damage
    -- coming off, the other is somebody's colour going back on.
    if (c.recolor or 0) > 0 then
        self:line(x, iy + 85, "Paint restored", tostring(c.recolor))
    end

    local wy = iy + 109
    local maxW = self.width - x - PAD
    if (p.noHistory or 0) > 0 then
        wy = self:wrap(x, wy, p.noHistory ..
            " blocks had nothing recorded at that time and are left alone", C.warn, maxW) + 6
    end
    if (c.missing or 0) > 0 then
        wy = self:wrap(x, wy, c.missing ..
            " objects cannot be restored: the game no longer knows their sprite, " ..
            "which usually means a tile mod was removed", C.bad, maxW) + 2
        for i = 1, math.min(3, #(p.missingNames or {})) do
            wy = self:wrap(x + 10, wy, p.missingNames[i], C.muted, maxW - 10)
        end
        wy = wy + 6
    end
    if (c.items or 0) > 0 then
        self:wrap(x, wy, "This restore creates items, which can duplicate them", C.warn, maxW)
    end
end

function Window:renderRunning(x, y, s)
    local label = s.dryRun and "Working out what would change" or "Restoring"
    self:drawText(label, x, y, C.ink[1], C.ink[2], C.ink[3], 1, UIFont.Medium)

    local w = self.width - x - PAD
    local frac = (s.total or 0) > 0 and ((s.done or 0) / s.total) or 0
    self:drawRect(x, y + 26, w, 10, 1, 0.14, 0.14, 0.16)
    self:drawRect(x, y + 26, w * frac, 10, 1, C.amber[1], C.amber[2], C.amber[3])

    self:line(x, y + 46, "Blocks", (s.done or 0) .. " of " .. (s.total or 0))
    self:line(x, y + 63, "Operations applied", tostring(s.applied or 0))
    self:line(x, y + 80, "Left to do", tostring(s.ops or 0))
    self:line(x, y + 97, "Time remaining", fmtDur(s.secondsLeft or 0))

    local c = s.counts or {}
    self:drawRect(x, y + 122, w, 1, 1, C.line[1], C.line[2], C.line[3])
    self:stat(x, y + 132, c.add, "put back", C.good)
    self:stat(x, y + 158, c.remove, "removed", C.bad)
    self:stat(x, y + 184, (c.reface or 0) + (c.recolor or 0), "refaced or repainted", C.amber)

    if (s.waiting or 0) > 0 then
        self:wrap(x, y + 216, s.waiting ..
            " blocks are out of range. Walk towards them and the job continues.",
            C.warn, self.width - x - PAD)
    end
end

-- ---------------------------------------------------------------------------
-- Actions
-- ---------------------------------------------------------------------------

function Window:onSave()
    if not (UI.a and UI.b) then return end
    local m = ISTextBox:new(0, 0, 280, 180, "Name this save", "", self, Window.onSaveConfirm)
    m:initialise()
    m:addToUIManager()
end

function Window:onSaveConfirm(button)
    if button.internal ~= "OK" then return end
    sendClientCommand(MODULE, "Save",
        { x1 = UI.a.x, y1 = UI.a.y, x2 = UI.b.x, y2 = UI.b.y,
          name = button.parent.entry:getText() })
end

function Window:onPreview()
    local e = self:selectedEpoch()
    if not e then say("pick a moment from the list first") return end
    UI.plan = nil
    self.runBtn:setEnable(false)
    sendClientCommand(MODULE, "Preview",
        { x1 = UI.a.x, y1 = UI.a.y, x2 = UI.b.x, y2 = UI.b.y, epoch = e })
end

function Window:onRun()
    local e = self:selectedEpoch()
    if not e then return end
    sendClientCommand(MODULE, "Run",
        { x1 = UI.a.x, y1 = UI.a.y, x2 = UI.b.x, y2 = UI.b.y, epoch = e })
end

function Window:onCancel()
    sendClientCommand(MODULE, "Cancel", {})
    self:setVisible(false)
    self:removeFromUIManager()
    UI.window = nil
end

openWindow = function()
    if UI.window then
        UI.window:removeFromUIManager()
        UI.window = nil
    end
    local w = Window:new(getCore():getScreenWidth() / 2 - 380, 100)
    w:initialise()
    w:instantiate()
    w:addToUIManager()
    UI.window = w
    sendClientCommand(MODULE, "Bookmarks", {})
    sendClientCommand(MODULE, "Times",
        { x1 = UI.a.x, y1 = UI.a.y, x2 = UI.b.x, y2 = UI.b.y })
end

-- ---------------------------------------------------------------------------
-- Picking an area
-- ---------------------------------------------------------------------------
--
-- Click one corner, click the other, and the rectangle is outlined in the world
-- while the mouse moves. Same interaction as the game's own fire brush, which is
-- the tool an admin most likely used just before reaching for this one.
--
-- It replaced a context menu with "mark corner A" and "mark corner B", which
-- worked but made you guess: nothing was drawn, so the only way to see what you
-- had selected was to run a preview.

local Picker = ISPanel:derive("KnoxRewindPicker")

function Picker:new(playerNum)
    -- Zero-sized and invisible. This exists only to receive world clicks and to
    -- draw; there is nothing to show in the panel itself.
    local o = ISPanel.new(self, 0, 0, 0, 0)
    o.playerNum = playerNum
    o.z = getSpecificPlayer(playerNum):getZ()
    o.first = nil
    return o
end

function Picker:render()
    local mx, my = ISCoordConversion.ToWorld(getMouseXScaled(), getMouseYScaled(), self.z)
    mx, my = math.floor(mx), math.floor(my)

    if not self.first then
        addAreaHighlightForPlayer(self.playerNum, mx, my, mx + 1, my + 1, self.z,
                                  0.91, 0.65, 0.23, 0.35)
    else
        local x1, x2 = math.min(mx, self.first.x), math.max(mx, self.first.x)
        local y1, y2 = math.min(my, self.first.y), math.max(my, self.first.y)
        addAreaHighlightForPlayer(self.playerNum, x1, y1, x2 + 1, y2 + 1, self.z,
                                  0.91, 0.65, 0.23, 0.30)
    end
end

function Picker:onMouseDownOutside(_x, _y)
    local mx, my = ISCoordConversion.ToWorld(getMouseXScaled(), getMouseYScaled(), self.z)
    mx, my = math.floor(mx), math.floor(my)

    if not self.first then
        self.first = { x = mx, y = my }
        say("first corner set, now click the opposite one")
    else
        UI.a = { x = self.first.x, y = self.first.y, z = self.z }
        UI.b = { x = mx, y = my, z = self.z }
        self:close()
        openWindow()
    end
end

function Picker:close()
    self:setVisible(false)
    self:removeFromUIManager()
    UI.picker = nil
end

local function startPicking(playerNum)
    if UI.picker then UI.picker:close() end
    local pk = Picker:new(playerNum)
    pk:initialise()
    pk:instantiate()
    pk:addToUIManager()
    UI.picker = pk
    say("click one corner of the area, then the opposite corner")
end

-- ---------------------------------------------------------------------------
-- Context menu
-- ---------------------------------------------------------------------------

local function onFillWorldObjectContextMenu(playerNum, context, worldobjects, test)
    local player = getSpecificPlayer(playerNum)
    if not player or not canUse(player) then return end

    local sq = nil
    for _, o in ipairs(worldobjects) do
        if o.getSquare then sq = o:getSquare() break end
    end
    if not sq then return end

    local root = context:addOption("Knox Rewind", nil, nil)
    local sub = context:getNew(context)
    context:addSubMenu(root, sub)

    if UI.picker then
        -- Once picking has started every left click lands a corner, so there
        -- has to be a way out that is not another corner.
        sub:addOption("Cancel selection", nil, function()
            UI.picker:close()
            say("selection cancelled")
        end)
    else
        sub:addOption("Select an area...", nil, function()
            startPicking(playerNum)
        end)
    end

    -- Only offered once an area exists, so the menu never presents a window
    -- with nothing to act on.
    if UI.a and UI.b then
        sub:addOption("Restore " .. rectText() .. "...", nil, openWindow)
    end

    sub:addOption("Is this area saved?", nil, function()
        if not (UI.a and UI.b) then
            say("select an area first")
            return
        end
        UI.checkOnly = true
        sendClientCommand(MODULE, "Times",
            { x1 = UI.a.x, y1 = UI.a.y, x2 = UI.b.x, y2 = UI.b.y })
    end)

    -- Hidden when the server has it off. The server checks again regardless: a
    -- missing menu entry is not a permission.
    if not (SandboxVars and SandboxVars.KnoxRewind
            and SandboxVars.KnoxRewind.InspectMode == false) then
    sub:addOption("Inspect this tile", nil, function()
        sendClientCommand(MODULE, "Inspect",
            { x = sq:getX(), y = sq:getY(), z = sq:getZ() })
    end)
    end
end

-- ---------------------------------------------------------------------------
-- Replies
-- ---------------------------------------------------------------------------

local function onServerCommand(module, command, args)
    if module ~= MODULE then return end

    if command == "Times" then
        UI.days = args.days or {}
        UI.covered, UI.present = args.covered, args.present
        if UI.checkOnly then
            UI.checkOnly = false
            if (args.present or 0) == 0 then
                say("Knox Rewind: nothing recorded here yet")
            elseif args.covered >= args.present then
                say("Knox Rewind: all " .. args.present .. " blocks recorded, safe to go ahead")
            else
                say("Knox Rewind: only " .. args.covered .. " of " .. args.present ..
                    " blocks recorded, stay put a little longer")
            end
        end
        if UI.window then UI.window:rebuildList() end

    elseif command == "Status" then
        UI.status = args
        if args.idle then
            -- The whole plan, not just its counts. Passing counts alone left the
            -- panel with no target time and every number reading zero, which
            -- looked like a preview that had found nothing.
            if args.last then
                UI.plan = args.last
                if UI.window and args.last.dryRun then UI.window.runBtn:setEnable(true) end
            end
        else
            -- A job is running, so whatever plan is on screen is stale.
            UI.plan = nil
        end

    elseif command == "Started" then
        UI.plan = nil
        if UI.window and not args.dryRun then UI.window.runBtn:setEnable(false) end

    elseif command == "Cancelled" then
        UI.status = nil

    elseif command == "Warn" then
        say("Knox Rewind: " .. tostring(args.text))

    elseif command == "Saved" then
        say("Knox Rewind: saved '" .. tostring(args.name) .. "' over "
            .. tostring(args.blocks) .. " blocks")
        -- Refresh so the new moment shows up in the list straight away.
        if UI.window and UI.a then
            sendClientCommand(MODULE, "Times",
                { x1 = UI.a.x, y1 = UI.a.y, x2 = UI.b.x, y2 = UI.b.y })
            sendClientCommand(MODULE, "Bookmarks", {})
        end

    elseif command == "Bookmarks" then
        UI.marks = {}
        for _, b in ipairs(args.list or {}) do
            -- Keyed to the minute, the same rounding the timeline uses, so a
            -- named moment lines up with the row it belongs to.
            UI.marks[b.at - (b.at % 60)] = b.name
        end
        if UI.window then UI.window:rebuildList() end

    elseif command == "Denied" then
        say("Knox Rewind: " .. tostring(args.reason))

    elseif command == "Inspect" then
        local n = #(args.entries or {})
        if n == 0 then
            say("no history for this tile")
        else
            say("tile " .. args.x .. "," .. args.y .. ": " .. n .. " changes, oldest "
                .. ago(args.entries[n].at))
        end
    end
end

-- The window polls rather than the server pushing: a restore that pushed on
-- every operation would send fifty packets a second to one admin.
local pollTick = 0
local function onTick()
    if not UI.window then return end
    pollTick = pollTick + 1
    if pollTick < 15 then return end
    pollTick = 0
    sendClientCommand(MODULE, "Status", {})
end

Events.OnFillWorldObjectContextMenu.Add(onFillWorldObjectContextMenu)
Events.OnServerCommand.Add(onServerCommand)
Events.OnTick.Add(onTick)

print("[KnoxRewind] client ready, v" .. KR.VERSION)
