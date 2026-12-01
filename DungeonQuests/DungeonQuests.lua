-- Dungeon quest route radar: what to do where you stand, what to pick up now, what opens soon.
local DATA, ORDER, DUNGEONS = DungeonQuestsData, DungeonQuestsOrder, DungeonQuestsDungeons
local WIDTH, RIGHT, DETAIL_WIDTH, MAX_NOW, NEXT_LEVELS = 300, 50, 250, 15, 2
local PICK = "|TInterface\\GossipFrame\\AvailableQuestIcon:12|t "
local TURN = "|TInterface\\GossipFrame\\ActiveQuestIcon:12|t "
local DO = "|cffaaaaaa-|r "
local OUTGROWN = 6 -- levels above a dungeon's top quest, where all of it gives less than full XP
local CONTINENT = { [0] = 1415, [1] = 1414 } -- world map id to the continent's ui map

local ZONE_ALIAS = { ["Sunken Temple"] = "The Temple of Atal'Hakkar" }
-- Optional chains start hidden; showing one from the Hidden list turns it on.
local OPTIONAL = { zf = "Mosh'aru chain (ZF tablets)", tirion = "Tirion Fordring chain" }

local db, char -- account-wide window settings; this character's hidden quests and dungeons
local frame, detail, rows = nil, nil, {}

local function IsDone(id)
    return C_QuestLog.IsQuestFlaggedCompleted(id)
end

local function LogIndex(id)
    if C_QuestLog.GetLogIndexForQuestID then return C_QuestLog.GetLogIndexForQuestID(id) end
    return GetQuestLogIndexByID and GetQuestLogIndexByID(id) or nil
end

local function InLog(id)
    if C_QuestLog.IsOnQuest then return C_QuestLog.IsOnQuest(id) end
    local i = LogIndex(id)
    return i ~= nil and i > 0
end

-- Talk-only quests have no objectives and may never report complete.
local function IsComplete(id)
    local objectives = C_QuestLog.GetQuestObjectives and C_QuestLog.GetQuestObjectives(id)
    if objectives and #objectives == 0 then return true end
    if C_QuestLog.IsComplete then return C_QuestLog.IsComplete(id) end
    local i = LogIndex(id)
    return i and select(6, GetQuestLogTitle(i)) == 1
end

local function AllDone(ids)
    for _, id in ipairs(ids or {}) do
        if not IsDone(id) then return false end
    end
    return true
end

local function AnyDone(ids)
    if not ids then return true end
    for _, id in ipairs(ids) do
        if IsDone(id) then return true end
    end
    return false
end

local function Excluded(q)
    for _, id in ipairs(q.ex or {}) do
        if IsDone(id) or InLog(id) then return true end
    end
    return false
end

-- Pre-quests met and not taken, at any level.
-- For this character's faction and class.
local function Eligible(q)
    if q.f and q.f ~= UnitFactionGroup("player") then return false end
    return not q.cls or bit.band(q.cls, bit.lshift(1, select(3, UnitClass("player")) - 1)) ~= 0
end

local function Outgrown(d)
    local top = d and DUNGEONS[d] and DUNGEONS[d].top
    return top and UnitLevel("player") >= top + OUTGROWN and not char.keep[d]
end

-- Hidden by the player, an optional chain not turned on, or a dungeon outgrown (ready turn-ins
-- still show).
local function Hidden(id, q)
    if char.hidden[id] or (q.d and char.doneWith[q.d]) or (q.opt and not char.optional[q.opt]) then return true end
    return Outgrown(q.d) and not (InLog(id) and IsComplete(id))
end

local function Tag(d)
    return d and (DUNGEONS[d] and DUNGEONS[d].tag or d)
end

-- Place a forever-db world position on the map: the zone it falls in and its coordinates there.
local function Resolve(ep)
    local m, wx, wy = ep.w[1], ep.w[2], ep.w[3]
    local cont = CONTINENT[m]
    if not (cont and C_Map.GetMapPosFromWorldPos and C_Map.GetMapInfoAtPosition) then return end
    local world = CreateVector2D(wx, wy)
    local _, onCont = C_Map.GetMapPosFromWorldPos(m, world, cont)
    local info = onCont and C_Map.GetMapInfoAtPosition(cont, onCont.x, onCont.y)
    while info and info.mapType > Enum.UIMapType.Zone and info.parentMapID do
        info = C_Map.GetMapInfo(info.parentMapID)
    end
    if not info or info.mapType < Enum.UIMapType.Zone then return end
    local _, pos = C_Map.GetMapPosFromWorldPos(m, world, info.mapID)
    ep.z, ep.mid = info.name, info.mapID
    if pos then ep.x, ep.y = math.floor(pos.x * 1000 + 0.5) / 10, math.floor(pos.y * 1000 + 0.5) / 10 end
end

local function Open(id, q)
    if not q.s then return false end
    if IsDone(id) or InLog(id) or Excluded(q) then return false end
    return AllDone(q.all) and AnyDone(q.any)
end

local function At(ep, zone)
    return ep and (ep.z == zone or ep.z2 == zone)
end

local function Has(list, value)
    for _, v in ipairs(list or {}) do
        if v == value then return true end
    end
    return false
end

local function CurrentZone()
    local z = GetRealZoneText() or ""
    return ZONE_ALIAS[z] or z
end

local PENALTY = { [6] = 80, [7] = 60, [8] = 40, [9] = 20 }
-- The quest's level in the game's difficulty colors, except that grey starts where the
-- quest stops giving full XP (6 levels below you).
local function XPMark(q, level)
    local diff = q.l - level
    local color = diff >= 5 and "ffff2020" or diff >= 3 and "ffff8040" or diff >= -2 and "ffffff00"
        or diff >= -5 and "ff40c040" or "ff808080"
    return ("|c%s%d|r"):format(color, q.l)
end

-- Rows as { id, left, right }. Here: what to do in `zone`. Now: pickups, turn-ins and outdoor
-- objectives elsewhere; dungeon objectives show only inside.
-- Next: zones with quests opening within NEXT_LEVELS, by level.
local function Sections(zone)
    local level = UnitLevel("player")
    local turnIn, pick, objectives, now, next = {}, {}, {}, {}, {}
    for _, id in ipairs(ORDER) do
        local q = DATA[id]
        local tag = q.d and ("|cffaaaaaa" .. Tag(q.d) .. "|r ") or ""
        if not Eligible(q) or Hidden(id, q) then
            -- shown only in the Hidden list
        elseif InLog(id) then
            if IsComplete(id) and q.e then
                if At(q.e, zone) then
                    table.insert(turnIn, { id = id, left = TURN .. q.n, right = tag .. XPMark(q, level) })
                elseif not q.e.i then -- a turn-in inside a dungeon shows once you are there
                    table.insert(now, { id = id, left = ("%s%s |cffaaaaaa%s|r"):format(TURN, q.n, q.e.z or "?"),
                                        right = tag .. XPMark(q, level) })
                end
            elseif not IsComplete(id) then
                if Has(q.oz, zone) then
                    table.insert(objectives, { id = id, left = DO .. q.n, right = tag .. XPMark(q, level) })
                elseif q.wz then
                    table.insert(now, { id = id, left = ("%s%s |cffaaaaaa%s|r"):format(DO, q.n, table.concat(q.wz, ", ")),
                                        right = tag .. XPMark(q, level) })
                end
            end
        elseif Open(id, q) then
            if level >= q.r then
                if At(q.s, zone) then
                    table.insert(pick, { id = id, left = PICK .. q.n, right = tag .. XPMark(q, level) })
                elseif not q.s.i then -- so is a pickup
                    table.insert(now, { id = id, left = ("%s%s |cffaaaaaa%s|r"):format(PICK, q.n, q.s.z or "?"),
                                        right = tag .. XPMark(q, level) })
                end
            elseif q.r <= level + NEXT_LEVELS and not q.s.i then
                next[q.r] = next[q.r] or {}
                local z = q.s.z or "?"
                if not Has(next[q.r], z) then table.insert(next[q.r], z) end
            end
        end
    end
    local here = {}
    for _, list in ipairs({ turnIn, pick, objectives }) do
        for _, row in ipairs(list) do table.insert(here, row) end
    end
    local nextRows = {}
    for r = level + 1, level + NEXT_LEVELS do
        if next[r] then
            table.insert(nextRows, { left = ("|cffaaaaaa%d:|r %s"):format(r, table.concat(next[r], ", ")) })
        end
    end
    return here, now, nextRows
end

local mapIDs
local function MapID(name)
    if not mapIDs then
        mapIDs = {}
        for id = 1, 3000 do
            local info = C_Map.GetMapInfo(id)
            if info and info.name and (not mapIDs[info.name] or info.mapType == Enum.UIMapType.Zone) then
                mapIDs[info.name] = id
            end
        end
    end
    return mapIDs[name]
end

local function SetWaypoint(ep)
    if not (ep and ep.x) then return end
    local id = ep.mid or MapID(ep.m or ep.z)
    if not id then
        print(("|cff33ff99DungeonQuests|r: no map for %s"):format(ep.m or ep.z))
        return
    end
    if TomTom and TomTom.AddWaypoint then
        TomTom:AddWaypoint(id, ep.x / 100, ep.y / 100, { title = ep.n })
    elseif C_Map.CanSetUserWaypointOnMap and C_Map.CanSetUserWaypointOnMap(id) then
        C_Map.SetUserWaypoint(UiMapPoint.CreateFromCoordinates(id, ep.x / 100, ep.y / 100))
        if C_SuperTrack then C_SuperTrack.SetSuperTrackedUserWaypoint(true) end
    end
end

local function Where(ep)
    if not ep then return "?" end
    local at = ep.x and (" %.1f, %.1f"):format(ep.x, ep.y) or ""
    return ("%s, %s%s"):format(ep.n or "?", ep.z or "?", at)
end

local function Thousands(n)
    local s = tostring(n)
    repeat
        local k
        s, k = s:gsub("^(%d+)(%d%d%d)", "%1,%2")
    until k == 0
    return s
end

-- What the Hidden list offers back: optional chains not on, dungeons done with or outgrown,
-- hidden quests.
local function HiddenEntries()
    local out = {}
    for d, info in pairs(DUNGEONS) do
        if Outgrown(d) then
            table.insert(out, { label = "Outgrown " .. info.tag, show = function() char.keep[d] = true end })
        end
    end
    for key, label in pairs(OPTIONAL) do
        if not char.optional[key] then table.insert(out, { label = label, show = function() char.optional[key] = true end }) end
    end
    for d in pairs(char.doneWith) do
        table.insert(out, { label = "Done with " .. d, show = function() char.doneWith[d] = nil end })
    end
    for _, id in ipairs(ORDER) do
        if char.hidden[id] then
            table.insert(out, { label = DATA[id].n, show = function() char.hidden[id] = nil end })
        end
    end
    return out
end

local Render

-- The panel beside the window: everything about one quest, or the Hidden list.
local function FillHidden()
    local entries = HiddenEntries()
    detail.title:SetText("Hidden")
    detail.body:SetText("|cffaaaaaaClick to show again.|r")
    for _, b in ipairs({ detail.waypoint, detail.hide, detail.done }) do b:Hide() end
    local y = -((detail.title:GetStringHeight() or 14) + (detail.body:GetStringHeight() or 12) + 18)
    for i, e in ipairs(entries) do
        local b = detail.items[i]
        if not b then
            b = CreateFrame("Button", nil, detail)
            b:SetSize(DETAIL_WIDTH - 16, 14)
            b.text = b:CreateFontString(nil, "OVERLAY", "GameFontHighlightSmall")
            b.text:SetAllPoints()
            b.text:SetJustifyH("LEFT")
            b:SetHighlightTexture("Interface\\QuestFrame\\UI-QuestTitleHighlight", "ADD")
            b:SetScript("OnClick", function(self)
                self.entry.show()
                Render()
            end)
            detail.items[i] = b
        end
        b:SetPoint("TOPLEFT", 8, y - (i - 1) * 14)
        b.text:SetText(e.label)
        b.entry = e
        b:Show()
    end
    for i = #entries + 1, #detail.items do detail.items[i]:Hide() end
    detail:SetHeight(-y + #entries * 14 + 8)
end

local function FillDetail()
    if detail.id == "hidden" then return FillHidden() end
    for _, b in ipairs(detail.items) do b:Hide() end
    local id, q = detail.id, DATA[detail.id]
    local level = UnitLevel("player")
    local lines = {}
    local function add(label, text) table.insert(lines, ("|cffffd100%s:|r %s"):format(label, text)) end
    if not (InLog(id) or IsDone(id)) then add("Pick up", Where(q.s)) end
    add("Turn in", Where(q.e))
    if q.d then add("Dungeon", q.d) end
    local over = level - q.l
    local xp = q.xp and (", %s XP"):format(Thousands(q.xp)) or ""
    local value = over <= 5 and ("full XP to %d"):format(q.l + 5) or ("%d%% XP now"):format(PENALTY[over] or 10)
    add("Level", ("%d, from %d%s, %s"):format(q.l, q.r, xp, value))
    if q.c then add("Chain", ("step %d of %d%s"):format(q.c[1], q.c[2], q.nx and (", then " .. q.nx) or "")) end
    if q.note then table.insert(lines, q.note) end
    detail.title:SetText(q.n)
    detail.body:SetText(table.concat(lines, "\n"))
    detail.target = InLog(id) and q.e or q.s
    detail.waypoint:SetShown(detail.target ~= nil and detail.target.x ~= nil)
    detail.hide:Show()
    detail.done:SetShown(q.d ~= nil)
    detail.done:SetText("Done with " .. (Tag(q.d) or ""))
    local h = (detail.title:GetStringHeight() or 14) + (detail.body:GetStringHeight() or 60)
    detail:SetHeight(h + 52)
end

local function ShowDetail(id)
    if detail:IsShown() and detail.id == id then
        detail:Hide()
        return
    end
    detail.id = id
    detail:Show()
    FillDetail()
end

local function Row(i)
    local r = rows[i]
    if r then return r end
    r = CreateFrame("Button", nil, frame)
    r:SetWidth(WIDTH - 16)
    r.text = r:CreateFontString(nil, "OVERLAY", "GameFontHighlightSmall")
    r.text:SetPoint("TOPLEFT")
    r.text:SetJustifyH("LEFT")
    r.text:SetWordWrap(true)
    r.right = r:CreateFontString(nil, "OVERLAY", "GameFontHighlightSmall")
    r.right:SetPoint("TOPRIGHT")
    r.right:SetWidth(RIGHT)
    r.right:SetJustifyH("RIGHT")
    r:SetHighlightTexture("Interface\\QuestFrame\\UI-QuestTitleHighlight", "ADD")
    r:SetScript("OnClick", function(self) ShowDetail(self.id) end) -- id is a quest or "hidden"
    rows[i] = r
    return r
end

function Render()
    if not (frame and frame:IsShown()) then return end
    local here, now, nextRows = Sections(CurrentZone())
    local n, y = 0, -6
    local function line(row, header)
        n = n + 1
        local r = Row(n)
        if header and n > 1 then y = y - 4 end
        r.text:SetFontObject(header and "GameFontNormal" or "GameFontHighlightSmall")
        r.text:SetWidth(WIDTH - 16 - (row.right and RIGHT + 4 or 0))
        r.text:SetText(row.left)
        r.right:SetText(row.right or "")
        local h = math.max(12, (r.text:GetStringHeight() or 12) + 2)
        r:SetHeight(h)
        r:SetPoint("TOPLEFT", 8, y)
        y = y - h
        r.id = row.id
        r:EnableMouse(row.id ~= nil)
        r:Show()
    end
    if #here > 0 then
        line({ left = "Here" }, true)
        for _, row in ipairs(here) do line(row) end
    end
    line({ left = "Now" }, true)
    for i, row in ipairs(now) do
        if i > MAX_NOW then
            line({ left = ("|cffaaaaaa+%d more|r"):format(#now - MAX_NOW) })
            break
        end
        line(row)
    end
    if #now == 0 then line({ left = "|cff808080Nothing to pick up.|r" }) end
    if #nextRows > 0 then
        line({ left = "Next" }, true)
        for _, row in ipairs(nextRows) do line(row) end
    end
    local hidden = #HiddenEntries()
    if hidden > 0 then
        y = y - 4
        line({ id = "hidden", left = ("|cff808080Hidden %d|r"):format(hidden) })
    end
    for i = n + 1, #rows do rows[i]:Hide() end
    frame:SetHeight(-y + 6)
    if detail:IsShown() then FillDetail() end
end

local pending
local function Refresh()
    if pending then return end
    pending = true
    C_Timer.After(0.5, function()
        pending = false
        Render()
    end)
end

local function Announce()
    local here = Sections(CurrentZone())
    if #here > 0 and db.autoShow and not frame:IsShown() then
        frame:Show()
        db.shown = true
    end
end

local BACKDROP = {
    bgFile = "Interface\\Tooltips\\UI-Tooltip-Background",
    edgeFile = "Interface\\Tooltips\\UI-Tooltip-Border",
    tile = true, tileSize = 16, edgeSize = 14,
    insets = { left = 3, right = 3, top = 3, bottom = 3 },
}

local function Panel(name, width)
    local f = CreateFrame("Frame", name, UIParent, "BackdropTemplate")
    f:SetSize(width, 60)
    f:SetBackdrop(BACKDROP)
    f:SetBackdropColor(0, 0, 0, 0.75)
    f:SetClampedToScreen(true)
    f.close = CreateFrame("Button", nil, f, "UIPanelCloseButton")
    f.close:SetSize(18, 18)
    f.close:SetPoint("TOPRIGHT", -1, -1)
    return f
end

local function BuildDetail()
    detail = Panel("DungeonQuestsDetail", DETAIL_WIDTH)
    -- Kept as an offset from the main window, so it follows the window and stays where dragged.
    local function Place()
        local o = db.detailOffset or { -DETAIL_WIDTH - 2, 0 }
        detail:ClearAllPoints()
        detail:SetPoint("TOPLEFT", frame, "TOPLEFT", o[1], o[2])
    end
    Place()
    detail:SetMovable(true)
    detail:EnableMouse(true)
    detail:RegisterForDrag("LeftButton")
    detail:SetScript("OnDragStart", detail.StartMoving)
    detail:SetScript("OnDragStop", function(self)
        self:StopMovingOrSizing()
        db.detailOffset = { self:GetLeft() - frame:GetLeft(), self:GetTop() - frame:GetTop() }
        Place()
    end)
    detail.close:SetScript("OnClick", function() detail:Hide() end)
    detail:Hide()
    detail.title = detail:CreateFontString(nil, "OVERLAY", "GameFontNormal")
    detail.title:SetPoint("TOPLEFT", 8, -8)
    detail.title:SetWidth(DETAIL_WIDTH - 32)
    detail.title:SetJustifyH("LEFT")
    detail.body = detail:CreateFontString(nil, "OVERLAY", "GameFontHighlightSmall")
    detail.body:SetPoint("TOPLEFT", detail.title, "BOTTOMLEFT", 0, -6)
    detail.body:SetWidth(DETAIL_WIDTH - 16)
    detail.body:SetJustifyH("LEFT")
    detail.body:SetSpacing(2)
    detail.waypoint = CreateFrame("Button", nil, detail, "UIPanelButtonTemplate")
    detail.waypoint:SetSize(80, 20)
    detail.waypoint:SetPoint("BOTTOMLEFT", 8, 8)
    detail.waypoint:SetText("Waypoint")
    detail.waypoint:SetScript("OnClick", function() SetWaypoint(detail.target) end)
    detail.hide = CreateFrame("Button", nil, detail, "UIPanelButtonTemplate")
    detail.hide:SetSize(50, 20)
    detail.hide:SetPoint("LEFT", detail.waypoint, "RIGHT", 4, 0)
    detail.hide:SetText("Hide")
    detail.hide:SetScript("OnClick", function()
        char.hidden[detail.id] = true
        detail:Hide()
        Render()
    end)
    detail.done = CreateFrame("Button", nil, detail, "UIPanelButtonTemplate")
    detail.done:SetSize(100, 20)
    detail.done:SetPoint("LEFT", detail.hide, "RIGHT", 4, 0)
    detail.done:SetScript("OnClick", function()
        char.doneWith[DATA[detail.id].d] = true
        detail:Hide()
        Render()
    end)
    detail.items = {}
end

local function Build()
    frame = Panel("DungeonQuestsFrame", WIDTH)
    frame:SetMovable(true)
    frame:EnableMouse(true)
    frame:RegisterForDrag("LeftButton")
    frame:SetScript("OnDragStart", frame.StartMoving)
    frame:SetScript("OnDragStop", function(self)
        self:StopMovingOrSizing()
        local point, _, relPoint, x, y = self:GetPoint()
        db.pos = { point, relPoint, x, y }
    end)
    local p = db.pos or { "RIGHT", "RIGHT", -60, 80 }
    frame:SetPoint(p[1], UIParent, p[2], p[3], p[4])
    frame.close:SetScript("OnClick", function()
        frame:Hide()
        db.shown = false
    end)
    frame:SetScript("OnShow", Render)
    frame:SetScript("OnHide", function() detail:Hide() end)
    BuildDetail()
    frame:SetShown(db.shown)
end

SLASH_DUNGEONQUESTS1 = "/dq"
SlashCmdList.DUNGEONQUESTS = function(msg)
    msg = strtrim(msg or ""):lower()
    if msg == "" then
        frame:SetShown(not frame:IsShown())
        db.shown = frame:IsShown()
    elseif msg == "auto" then
        db.autoShow = not db.autoShow
        print("|cff33ff99DungeonQuests|r: open on entering a zone with route quests " .. (db.autoShow and "on" or "off"))
    elseif msg == "reset" then
        db.pos, db.detailOffset = nil, nil
        detail:ClearAllPoints()
        detail:SetPoint("TOPLEFT", frame, "TOPLEFT", -DETAIL_WIDTH - 2, 0)
        frame:ClearAllPoints()
        frame:SetPoint("RIGHT", UIParent, "RIGHT", -60, 80)
    else
        print("|cff33ff99DungeonQuests|r: /dq (toggle), /dq auto, /dq reset")
    end
end

local events = CreateFrame("Frame")
events:RegisterEvent("PLAYER_LOGIN")
events:SetScript("OnEvent", function(_, event)
    if event == "PLAYER_LOGIN" then
        DungeonQuestsDB = DungeonQuestsDB or {}
        db = DungeonQuestsDB
        db.opts = nil -- replaced by the per-character Hidden list
        DungeonQuestsCharDB = DungeonQuestsCharDB or {}
        char = DungeonQuestsCharDB
        char.hidden, char.doneWith, char.optional = char.hidden or {}, char.doneWith or {}, char.optional or {}
        char.keep = char.keep or {}
        for _, q in pairs(DATA) do
            for _, ep in ipairs({ q.s or false, q.e or false }) do
                if ep and ep.w then Resolve(ep) end
            end
        end
        if db.shown == nil then db.shown = true end
        if db.autoShow == nil then db.autoShow = true end
        Build()
        for _, e in ipairs({ "ZONE_CHANGED_NEW_AREA", "QUEST_LOG_UPDATE", "QUEST_ACCEPTED", "QUEST_TURNED_IN",
                             "PLAYER_LEVEL_UP" }) do
            events:RegisterEvent(e)
        end
        C_Timer.After(3, Announce)
    elseif event == "ZONE_CHANGED_NEW_AREA" then
        Refresh()
        C_Timer.After(1, Announce)
    else
        Refresh()
    end
end)
