local ADDON_NAME = ...

local DEFAULTS = {
    enabled = true,
    sound = true,
    chat = true,
    popup = true,
    distance = 200,
}

local PREFIX = "|cffffd100Flight Master Alert:|r "
local TICK_SECONDS = 0.5
local RETRY_SECONDS = 5      -- between attempts to read the flight masters when there were none
local LEAVE_FACTOR = 1.25    -- leave at a longer range than entering, so the edge doesn't flicker
local REPEAT_SECONDS = 300   -- no new sound/chat for a flight master you were near this recently
local LEARN_YARDS = 100      -- how far away the flight master you just talked to can be
local TEST_SECONDS = 10
local DIRECTIONS = { "north", "northeast", "east", "southeast", "south", "southwest", "west", "northwest" }

-- Nodes the game still lists that players can't learn: unused ones, quest and
-- transport paths, and the druid-only and PvP tower flights.
local NOT_LEARNABLE = {
    "^zz", "^quest path", "^transport", "^generic", "^nighthaven", "^programmer isle", "^fishing village",
    "^southshore ferry", "^northshire abbey$", "^naxxramas$", "^eastern plaguelands$",
    "^plaguewood tower", "^northpass tower", "^eastwall tower", "^crown guard tower",
}

-- What the flight map calls the flight paths you know. UNREACHABLE ones are known,
-- but have no route from here. DISTANT ones aren't: they're only passed through.
local LEARNED = { CURRENT = true, REACHABLE = true, UNREACHABLE = true }

local db, charDB
local nodes, nodesContinent  -- flight masters for your faction on the current continent
local nextRead = 0
local current                -- the flight master being alerted about
local tracked                -- the flight master the popup was clicked for
local lastNear = {}          -- nodeID -> when you were last near it
local dismissed = {}         -- nodeID -> true, until the next login or reload
local explained = {}         -- continent -> true once told why there are no alerts on it yet
local testUntil
local popup

local function Print(msg)
    DEFAULT_CHAT_FRAME:AddMessage(PREFIX .. msg)
end

---------------------------------------------------------------------------
-- Flight masters
---------------------------------------------------------------------------

local function IsLearnable(name)
    name = strlower(name)
    for _, pattern in ipairs(NOT_LEARNABLE) do
        if name:find(pattern) then return false end
    end
    return true
end

local function IsMyFaction(nodeFaction)
    local mine = UnitFactionGroup("player")
    if nodeFaction == Enum.FlightPathFaction.Horde then return mine == "Horde" end
    if nodeFaction == Enum.FlightPathFaction.Alliance then return mine == "Alliance" end
    return true
end

local function AddNodes(found, mapID, continent, onMapOnly)
    for _, info in ipairs(C_TaxiMap.GetTaxiNodesForMap(mapID) or {}) do
        local x, y = info.position:GetXY()
        local onMap = x >= 0 and x <= 1 and y >= 0 and y <= 1
        if (onMap or not onMapOnly) and info.name ~= "" and IsMyFaction(info.faction) and IsLearnable(info.name) then
            local nodeContinent, pos = C_Map.GetWorldPosFromMapPos(mapID, info.position)
            if pos and nodeContinent == continent then
                local wx, wy = pos:GetXY()
                found[info.nodeID] = { id = info.nodeID, name = info.name, x = wx, y = wy }
            end
        end
    end
end

-- The continent map lists every flight master. The zone map is read last
-- because its positions are the more exact ones.
local function ReadNodes(continent)
    local zoneMap = C_Map.GetBestMapForUnit("player")
    if not zoneMap then return nil end
    local found = {}
    local info = C_Map.GetMapInfo(zoneMap)
    while info and info.mapType ~= Enum.UIMapType.Continent and (info.parentMapID or 0) > 0 do
        info = C_Map.GetMapInfo(info.parentMapID)
    end
    if info and info.mapType == Enum.UIMapType.Continent then AddNodes(found, info.mapID, continent, false) end
    AddNodes(found, zoneMap, continent, true)
    return next(found) and found or nil
end

local function GetNodes(continent)
    if nodesContinent ~= continent then
        nodes, nodesContinent, nextRead = nil, continent, 0
    end
    if not nodes and GetTime() >= nextRead then
        nextRead = GetTime() + RETRY_SECONDS
        nodes = ReadNodes(continent)
    end
    return nodes or {}
end

-- World coordinates: x grows to the north, y to the west.
local function PlayerPosition()
    if IsInInstance() then return nil end
    local x, y, _, continent = UnitPosition("player")
    if x and y and continent then return x, y, continent end
end

local function Distance(node, x, y)
    local dx, dy = node.x - x, node.y - y
    return math.sqrt(dx * dx + dy * dy)
end

local function Direction(node, x, y)
    local degrees = math.deg(math.atan2(y - node.y, node.x - x))
    return DIRECTIONS[math.floor(degrees / 45 + 0.5) % 8 + 1]
end


-- The game's own isUndiscovered flag isn't used: on Forever it can report every
-- flight path as discovered, or mix in those of your other characters. The
-- flight map shown by a flight master lists what this character knows.
local function ReadFlightMap()
    local _, _, continent = PlayerPosition()
    local learned = {}
    for i = 1, NumTaxiNodes() do
        local name, kind = TaxiNodeName(i), TaxiNodeGetType(i)
        if name and name ~= "" then
            if LEARNED[kind] then
                learned[name] = true
            elseif kind == "DISTANT" and not learned[name] then
                learned[name] = false
            end
        end
    end
    if not next(learned) then return end
    for name, isLearned in pairs(learned) do
        charDB.learned[name] = isLearned or nil
    end
    if continent then charDB.read[continent] = true end
end

-- "New flight path discovered!" doesn't say which one, so it's the closest.
local function LearnClosest()
    local x, y, continent = PlayerPosition()
    if not x then return end
    local closest, closestYards
    for _, node in pairs(GetNodes(continent)) do
        local yards = Distance(node, x, y)
        if yards <= LEARN_YARDS and (not closest or yards < closestYards) then
            closest, closestYards = node, yards
        end
    end
    if closest then charDB.learned[closest.name] = true end
end

---------------------------------------------------------------------------
-- Popup
---------------------------------------------------------------------------

local Update

local function ApplyPosition()
    popup:ClearAllPoints()
    local p = db.position
    if p then
        popup:SetPoint(p[1], UIParent, p[2], p[3], p[4])
    else
        popup:SetPoint("CENTER", UIParent, "CENTER", 0, 180)
    end
end

local function ShowPopup(node, where)

    popup.icon:SetTexture(UnitFactionGroup("player") == "Alliance" and "Interface\\Icons\\Ability_Mount_Gryphon_01"
        or "Interface\\Icons\\Ability_Mount_Wyvern_01")
    popup.header:SetText("New flight path nearby!")
    popup.name:SetText(node.name)
    popup.where:SetText(where)
    popup.hint:SetText(node.isTest and "Test alert" or "Click the icon to track, right-click to ignore")
    popup:Show()
end

local function Track(node)
    C_SuperTrack.SetSuperTrackedMapPin(Enum.SuperTrackingMapPinType.TaxiNode, node.id)
    tracked = node
end

-- Stop tracking once learned, unless the player is tracking something else by now.
local function StopTrackingLearned()
    if not (tracked and charDB.learned[tracked.name]) then return end
    local pinType, pinID = C_SuperTrack.GetSuperTrackedMapPin()
    if pinType == Enum.SuperTrackingMapPinType.TaxiNode and pinID == tracked.id then
        C_SuperTrack.ClearSuperTrackedMapPin()
    end
    tracked = nil
end

local function Dismiss()
    if testUntil then
        testUntil = nil
    elseif current then
        dismissed[current.id] = true
    end
    Update()
end

local function Ignore(node)
    charDB.ignored[node.id] = true
    Print(("ignoring %s on this character. Type /fma unignore to undo."):format(node.name))
    Update()
end

local function CreatePopup()
    local f = CreateFrame("Frame", "FlightMasterAlertPopup", UIParent, "BackdropTemplate")
    f:SetSize(330, 78)
    f:SetFrameStrata("HIGH")
    f:SetClampedToScreen(true)
    f:SetMovable(true)
    f:EnableMouse(true)
    f:RegisterForDrag("LeftButton")
    f:SetScript("OnDragStart", function(self) self:StartMoving() end)
    f:SetScript("OnDragStop", function(self)
        self:StopMovingOrSizing()
        local point, _, relPoint, x, y = self:GetPoint()
        db.position = { point, relPoint, x, y }
    end)
    f:SetBackdrop({
        bgFile = "Interface\\Tooltips\\UI-Tooltip-Background",
        edgeFile = "Interface\\Tooltips\\UI-Tooltip-Border",
        tile = true, tileSize = 16, edgeSize = 16,
        insets = { left = 4, right = 4, top = 4, bottom = 4 },
    })
    f:SetBackdropColor(0, 0, 0, 0.9)
    f:SetBackdropBorderColor(1, 0.82, 0)
    f:Hide()

    local btn = CreateFrame("Button", nil, f)
    btn:SetSize(46, 46)
    btn:SetPoint("LEFT", 16, 0)
    btn:RegisterForClicks("LeftButtonUp", "RightButtonUp")
    btn:SetHighlightTexture("Interface\\Buttons\\ButtonHilight-Square", "ADD")
    btn:SetScript("OnClick", function(_, button)
        if testUntil or not current then return end
        if button == "RightButton" then Ignore(current) else Track(current) end
    end)
    btn:SetScript("OnEnter", function(self)
        GameTooltip:SetOwner(self, "ANCHOR_RIGHT")
        GameTooltip:SetText("Flight Master Alert")
        GameTooltip:AddLine("Click: track this flight master", 1, 1, 1)
        GameTooltip:AddLine("Right-click: never alert for it on this character", 1, 1, 1)
        GameTooltip:AddLine("X: hide it until you next log in or reload", 1, 1, 1)
        GameTooltip:Show()
    end)
    btn:SetScript("OnLeave", GameTooltip_Hide)

    f.icon = btn:CreateTexture(nil, "ARTWORK")
    f.icon:SetAllPoints()

    local glow = btn:CreateTexture(nil, "OVERLAY")
    glow:SetTexture("Interface\\Buttons\\UI-ActionButton-Border")
    glow:SetBlendMode("ADD")
    glow:SetVertexColor(1, 0.82, 0)
    glow:SetPoint("CENTER")
    glow:SetSize(84, 84)
    local pulse = glow:CreateAnimationGroup()
    pulse:SetLooping("BOUNCE")
    local fade = pulse:CreateAnimation("Alpha")
    fade:SetFromAlpha(1)
    fade:SetToAlpha(0.2)
    fade:SetDuration(0.7)
    f:SetScript("OnShow", function() pulse:Play() end)
    f:SetScript("OnHide", function() pulse:Stop() end)

    f.header = f:CreateFontString(nil, "OVERLAY", "GameFontNormal")
    f.header:SetPoint("TOPLEFT", btn, "TOPRIGHT", 12, 4)

    local function Line(template, anchor)
        local fs = f:CreateFontString(nil, "OVERLAY", template)
        fs:SetPoint("TOPLEFT", anchor, "BOTTOMLEFT", 0, -3)
        fs:SetPoint("RIGHT", f, "RIGHT", -12, 0)
        fs:SetJustifyH("LEFT")
        fs:SetWordWrap(false)
        return fs
    end
    f.name = Line("GameFontHighlight", f.header)
    f.where = Line("GameFontNormalSmall", f.name)
    f.hint = Line("GameFontDisableSmall", f.where)

    local close = CreateFrame("Button", nil, f, "UIPanelCloseButton")
    close:SetPoint("TOPRIGHT", -2, -2)
    close:SetScript("OnClick", Dismiss)

    popup = f
    ApplyPosition()
end

---------------------------------------------------------------------------
-- Alerts
---------------------------------------------------------------------------

local function Alert(node, where)
    if not db.popup and RaidNotice_AddMessage and RaidWarningFrame then
        RaidNotice_AddMessage(RaidWarningFrame, "Flight master nearby: " .. node.name, ChatTypeInfo["RAID_WARNING"])
    end
    if db.sound then
        PlaySound(SOUNDKIT and SOUNDKIT.MAP_PING or 3175, "Master")
    end
    if db.chat then
        Print(("%s is %s. %s"):format(node.name, where, node.isTest and "(test)" or "You haven't learned it yet."))
    end
end

local function ExplainSilence(continent)
    if explained[continent] or not db.chat or not next(GetNodes(continent)) then return end
    explained[continent] = true
    Print("talk to any flight master on this continent to start alerts here. That shows me which flight paths you already know.")
end

local function ClosestToLearn()
    if not db.enabled or UnitOnTaxi("player") or UnitIsDeadOrGhost("player") then return nil end
    local x, y, continent = PlayerPosition()
    if not x then return nil end
    -- Until this character has opened a flight map on the continent, there's no
    -- telling which of its flight paths were learned before the addon was installed.
    if not charDB.read[continent] then
        ExplainSilence(continent)
        return nil
    end
    local closest, closestYards
    for id, node in pairs(GetNodes(continent)) do
        if not (charDB.learned[node.name] or charDB.ignored[id] or dismissed[id]) then
            local range = db.distance * (current and current.id == id and LEAVE_FACTOR or 1)
            local yards = Distance(node, x, y)
            if yards <= range and (not closest or yards < closestYards) then
                closest, closestYards = node, yards
            end
        end
    end
    if closest then
        return closest, ("%.0f yards %s"):format(closestYards, Direction(closest, x, y))
    end
end

function Update()
    StopTrackingLearned()
    if testUntil then
        if GetTime() < testUntil then return end
        testUntil = nil
    end
    local node, where = ClosestToLearn()
    current = node
    if node then
        local now = GetTime()
        if not lastNear[node.id] or now - lastNear[node.id] > REPEAT_SECONDS then Alert(node, where) end
        lastNear[node.id] = now
    end
    if node and db.popup then ShowPopup(node, where) else popup:Hide() end
end

---------------------------------------------------------------------------
-- Actions shared by the settings panel and slash commands
---------------------------------------------------------------------------

local function OnOff(v) return v and "|cff00ff00on|r" or "|cffff0000off|r" end

local function ResetPosition()
    db.position = nil
    ApplyPosition()
    Print("popup position reset.")
end

local function ClearIgnored()
    wipe(charDB.ignored)
    wipe(dismissed)
    Print("no flight masters are ignored on this character now.")
    Update()
end

local function TestAlert()
    local node, where = { name = "Test Flight Master", isTest = true }, "120 yards northeast"
    Alert(node, where)
    if db.popup then
        testUntil = GetTime() + TEST_SECONDS
        ShowPopup(node, where)
    end
end

local function ListUnlearned()
    local x, y, continent = PlayerPosition()
    if not x then
        Print("flight masters can't be listed here.")
        return
    end
    if not charDB.read[continent] then
        Print("talk to any flight master on this continent first, so I can see which ones you know.")
        return
    end
    local list = {}
    for id, node in pairs(GetNodes(continent)) do
        if not charDB.learned[node.name] then
            list[#list + 1] = { node = node, yards = Distance(node, x, y), ignored = charDB.ignored[id] }
        end
    end
    table.sort(list, function(a, b) return a.yards < b.yards end)
    if not nodes then
        Print("the game hasn't loaded the flight masters yet. Try again in a few seconds.")
    elseif #list == 0 then
        Print("you know every flight path on this continent.")
    end
    for _, e in ipairs(list) do
        Print(("%s: %.0f yards %s%s"):format(e.node.name, e.yards, Direction(e.node, x, y), e.ignored and " (ignored)" or ""))
    end
end

---------------------------------------------------------------------------
-- Settings panel (Options > AddOns > Flight Master Alert)
---------------------------------------------------------------------------

local settingsCategory

local function RegisterSettings()
    if not (Settings and Settings.RegisterVerticalLayoutCategory and Settings.RegisterProxySetting
        and Settings.CreateCheckbox and Settings.RegisterAddOnCategory) then
        return
    end

    local category, layout = Settings.RegisterVerticalLayoutCategory("Flight Master Alert")

    local function Header(text)
        if CreateSettingsListSectionHeaderInitializer then
            layout:AddInitializer(CreateSettingsListSectionHeaderInitializer(text))
        end
    end

    local function Setting(key, varType, name)
        return Settings.RegisterProxySetting(category, "FLIGHTMASTERALERT_" .. strupper(key), varType, name,
            DEFAULTS[key],
            function() return db[key] end,
            function(value)
                db[key] = value
                Update()
            end)
    end

    local function Checkbox(key, name, tooltip)
        return Settings.CreateCheckbox(category, Setting(key, Settings.VarType.Boolean, name), tooltip)
    end

    local function Button(name, buttonText, onClick, tooltip)
        if CreateSettingsButtonInitializer then
            layout:AddInitializer(CreateSettingsButtonInitializer(name, buttonText, onClick, tooltip, true))
        end
    end

    Header("Alerts")
    local enabledInit = Checkbox("enabled", "Enable alerts",
        "Alert when you get close to a flight master you haven't learned.")

    -- Grey out a control while alerts are turned off.
    local function NeedsEnabled(init)
        if init and enabledInit and init.SetParentInitializer then
            init:SetParentInitializer(enabledInit, function() return db.enabled end)
        end
    end

    if Settings.CreateSlider and Settings.CreateSliderOptions then
        local options = Settings.CreateSliderOptions(50, 500, 25)
        if MinimalSliderWithSteppersMixin and options.SetLabelFormatter then
            options:SetLabelFormatter(MinimalSliderWithSteppersMixin.Label.Right,
                function(value) return ("%d yd"):format(value) end)
        end
        NeedsEnabled(Settings.CreateSlider(category, Setting("distance", Settings.VarType.Number, "Alert distance"),
            options, "How close you need to be to a flight master."))
    end
    NeedsEnabled(Checkbox("popup", "Show popup",
        "Show a popup with the distance and direction until you learn the flight path or move away. While it's off, a raid warning message is shown instead."))
    NeedsEnabled(Checkbox("sound", "Play sound",
        "Play a map ping sound, even if game sound effects are muted."))
    NeedsEnabled(Checkbox("chat", "Chat message",
        "Print the flight master's location in your chat window."))

    Header("Actions")
    Button("Test alert", "Test", TestAlert, "Trigger a sample alert. Close the settings to see the popup.")
    Button("Popup position", "Reset", ResetPosition,
        "Move the popup back to its default position. Drag the popup's frame to move it.")
    Button("Ignored flight masters", "Clear", ClearIgnored,
        "Alert again for the flight masters you've ignored or dismissed on this character.")

    Settings.RegisterAddOnCategory(category)
    settingsCategory = category
end

local function OpenSettings()
    if not settingsCategory then
        Print("the settings panel isn't available in this client. Type /fma help for commands.")
    elseif InCombatLockdown() then
        Print("the settings can't be opened in combat.")
    else
        Settings.OpenToCategory(settingsCategory:GetID())
    end
end

---------------------------------------------------------------------------
-- Events
---------------------------------------------------------------------------

local function IsNewPathMessage(...)
    for i = 1, select("#", ...) do
        local arg = select(i, ...)
        if not (issecretvalue and issecretvalue(arg)) and arg == ERR_NEWTAXIPATH then return true end
    end
    return false
end

local ticker
local frame = CreateFrame("Frame")
frame:RegisterEvent("ADDON_LOADED")
frame:RegisterEvent("PLAYER_ENTERING_WORLD")
frame:RegisterEvent("ZONE_CHANGED_NEW_AREA")
frame:RegisterEvent("TAXIMAP_OPENED")
frame:RegisterEvent("UI_INFO_MESSAGE")
frame:SetScript("OnEvent", function(_, event, ...)
    if event == "ADDON_LOADED" then
        if (...) ~= ADDON_NAME then return end
        FlightMasterAlertDB = FlightMasterAlertDB or {}
        db = FlightMasterAlertDB
        for k, v in pairs(DEFAULTS) do
            if db[k] == nil then db[k] = v end
        end
        FlightMasterAlertCharDB = FlightMasterAlertCharDB or {}
        charDB = FlightMasterAlertCharDB
        charDB.learned = charDB.learned or {} -- flight path name -> true
        charDB.read = charDB.read or {}       -- continent -> true once its flight map was seen
        charDB.ignored = charDB.ignored or {} -- nodeID -> true
        CreatePopup()
        RegisterSettings()
    elseif event == "PLAYER_ENTERING_WORLD" or event == "ZONE_CHANGED_NEW_AREA" then
        nodesContinent = nil
        ticker = ticker or C_Timer.NewTicker(TICK_SECONDS, function() Update() end)
    elseif event == "TAXIMAP_OPENED" then
        ReadFlightMap()
        Update()
    elseif event == "UI_INFO_MESSAGE" then
        if ERR_NEWTAXIPATH and IsNewPathMessage(...) then
            LearnClosest()
            Update()
        end
    end
end)

---------------------------------------------------------------------------
-- Slash commands
---------------------------------------------------------------------------

local function ShowStatus()
    Print(("enabled %s, distance %d yards, popup %s, sound %s, chat %s"):format(
        OnOff(db.enabled), db.distance, OnOff(db.popup), OnOff(db.sound), OnOff(db.chat)))
    Print("/fma opens settings. Commands: toggle | popup | sound | chat | distance <yards> | list | unignore | reset | test")
end

SLASH_FLIGHTMASTERALERT1 = "/fma"
SLASH_FLIGHTMASTERALERT2 = "/flightmasteralert"
SlashCmdList.FLIGHTMASTERALERT = function(input)
    local cmd, arg = strlower(strtrim(input or "")):match("^(%S*)%s*(.-)$")
    if cmd == "" then
        OpenSettings()
    elseif cmd == "toggle" then
        db.enabled = not db.enabled
        Print("alerts " .. OnOff(db.enabled))
        Update()
    elseif cmd == "popup" or cmd == "sound" or cmd == "chat" then
        db[cmd] = not db[cmd]
        Print(cmd .. " " .. OnOff(db[cmd]))
        Update()
    elseif cmd == "distance" then
        local yards = tonumber(arg)
        if yards and yards >= 50 and yards <= 500 then
            db.distance = math.floor(yards)
            Print(("alert distance is %d yards."):format(db.distance))
            Update()
        else
            Print("type a distance from 50 to 500, for example /fma distance 200.")
        end
    elseif cmd == "list" then
        ListUnlearned()
    elseif cmd == "unignore" then
        ClearIgnored()
    elseif cmd == "reset" then
        ResetPosition()
    elseif cmd == "test" then
        TestAlert()
    else
        ShowStatus()
    end
end
