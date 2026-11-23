SlashCatOptions = {}

local Options = SlashCatOptions
Options.controls = {}
Options.powerButtons = {}

local function AddLabel(parent, text, x, y, width, font, color)
    local label = parent:CreateFontString(nil, "OVERLAY", font or "GameFontNormal")
    label:SetPoint("TOPLEFT", parent, "TOPLEFT", x, y)
    label:SetWidth(width or 240)
    label:SetJustifyH("LEFT")
    if color then
        label:SetTextColor(color[1], color[2], color[3])
    end
    label:SetText(text)
    return label
end

local function AddSection(parent, title, x, y, width)
    local section = CreateFrame("Frame", nil, parent)
    section:SetPoint("TOPLEFT", parent, "TOPLEFT", x, y)
    section:SetWidth(width)
    section:SetHeight(28)
    section:SetBackdrop({
        bgFile = "Interface\\Buttons\\WHITE8X8",
        edgeFile = "Interface\\Buttons\\WHITE8X8",
        edgeSize = 1,
    })
    section:SetBackdropColor(0.03, 0.10, 0.14, 0.9)
    section:SetBackdropBorderColor(0.20, 0.60, 0.72, 0.8)
    local label = AddLabel(section, title, 8, -7, width - 16, "GameFontNormal", { 0.72, 0.90, 1 })
    label:SetJustifyH("CENTER")
    return section
end

local function SetTooltip(frame, title, text)
    frame:SetScript("OnEnter", function()
        GameTooltip:SetOwner(this, "ANCHOR_RIGHT")
        GameTooltip:SetText(title, 1, 0.82, 0)
        if text then
            GameTooltip:AddLine(text, 1, 1, 1, 1)
        end
        GameTooltip:Show()
    end)
    frame:SetScript("OnLeave", function()
        GameTooltip:Hide()
    end)
end

local function AddCheck(parent, key, text, x, y, tooltip)
    local index = table.getn(Options.controls) + 1
    local check = CreateFrame("CheckButton", "SlashCatOptionCheck" .. index, parent, "UICheckButtonTemplate")
    check:SetPoint("TOPLEFT", parent, "TOPLEFT", x, y)
    check:SetWidth(24)
    check:SetHeight(24)
    check.key = key
    check.label = getglobal(check:GetName() .. "Text")
    check.label:SetText(text)
    check:SetHitRectInsets(0, -check.label:GetWidth(), 0, 0)
    check:SetScript("OnClick", function()
        QCV[this.key] = (this:GetChecked() == 1)
    end)
    if tooltip then
        SetTooltip(check, text, tooltip)
    end
    table.insert(Options.controls, check)
    return check
end

local function AddButton(parent, text, x, y, width, click)
    local button = CreateFrame("Button", nil, parent, "UIPanelButtonTemplate")
    button:SetPoint("TOPLEFT", parent, "TOPLEFT", x, y)
    button:SetWidth(width or 90)
    button:SetHeight(22)
    button:SetText(text)
    button:SetScript("OnClick", click)
    return button
end

local function RefreshPowerButtons()
    if not QCV then
        return
    end
    for _, button in ipairs(Options.powerButtons) do
        button:SetChecked(QCV.PowerShiftMode == button.mode and 1 or nil)
    end
    if Options.powerStatus and SlashCatRT then
        Options.powerStatus:SetText(SlashCatRT.PowerShiftStatusText())
    end
    if Options.owButton then
        local mode = QCV.OWMode or "auto"
        Options.owButton:SetText("Open Wounds: " .. string.upper(string.sub(mode, 1, 1)) .. string.sub(mode, 2))
    end
    if Options.ttdButton then
        local value = QCV.BleedMinTTD
        Options.ttdButton:SetText(value == "auto" and "Bleed TTD: Auto" or "Bleed TTD: " .. value .. "s")
    end
end

function Options:Refresh()
    if not QCV then
        return
    end
    for _, control in ipairs(self.controls) do
        control:SetChecked(QCV[control.key] and 1 or nil)
    end
    if self.finisherValue then
        self.finisherValue:SetText(tostring(QCV.FinisherCP))
        self.bleedHPValue:SetText(QCV.BleedMinHP .. "%")
        self.ripCPValue:SetText(tostring(QCV.RipMinCP))
    end
    RefreshPowerButtons()
end

local function AddPowerMode(parent, mode, text, x, y, tooltip)
    local button = CreateFrame("CheckButton", "SlashCatPowerMode" .. mode, parent, "UICheckButtonTemplate")
    button:SetPoint("TOPLEFT", parent, "TOPLEFT", x, y)
    button:SetWidth(24)
    button:SetHeight(24)
    button.mode = mode
    getglobal(button:GetName() .. "Text"):SetText(text)
    button:SetScript("OnClick", function()
        SlashCat_Command("powershift " .. this.mode)
        RefreshPowerButtons()
    end)
    if tooltip then
        SetTooltip(button, text, tooltip)
    end
    table.insert(Options.powerButtons, button)
    return button
end

local function AddStepper(parent, valueKey, low, high, x, y, suffix)
    local value = AddLabel(parent, "", x + 32, y - 4, 58, "GameFontHighlight")
    value:SetJustifyH("CENTER")
    AddButton(parent, "-", x, y, 25, function()
        QCV[valueKey] = math.max(low, (tonumber(QCV[valueKey]) or low) - 1)
        Options:Refresh()
    end)
    AddButton(parent, "+", x + 96, y, 25, function()
        QCV[valueKey] = math.min(high, (tonumber(QCV[valueKey]) or high) + 1)
        Options:Refresh()
    end)
    return value
end

local function BuildOptions()
    if Options.frame then
        return
    end
    local frame = CreateFrame("Frame", "SlashCatOptionsFrame", UIParent)
    Options.frame = frame
    frame:SetFrameStrata("DIALOG")
    frame:SetWidth(610)
    frame:SetHeight(590)
    frame:SetPoint("CENTER", UIParent, "CENTER", 0, 20)
    frame:SetBackdrop({
        bgFile = "Interface\\Buttons\\WHITE8X8",
        edgeFile = "Interface\\DialogFrame\\UI-DialogBox-Border",
        tile = true,
        tileSize = 32,
        edgeSize = 32,
        insets = { left = 11, right = 12, top = 12, bottom = 11 },
    })
    frame:SetBackdropColor(0.008, 0.015, 0.025, 0.96)
    frame:EnableMouse(true)
    frame:SetMovable(true)
    frame:RegisterForDrag("LeftButton")
    frame:SetScript("OnDragStart", function() this:StartMoving() end)
    frame:SetScript("OnDragStop", function() this:StopMovingOrSizing() end)
    frame:SetScript("OnShow", function() Options:Refresh() end)
    if frame.SetClampedToScreen then
        frame:SetClampedToScreen(true)
    end
    table.insert(UISpecialFrames, "SlashCatOptionsFrame")
    frame:Hide()

    AddLabel(frame, "SLASHCAT", 28, -20, 220, "GameFontNormalLarge", { 1, 0.82, 0.20 })
    AddLabel(frame, "Rotation control for cat-form DPS", 28, -43, 300, "GameFontHighlightSmall")
    AddLabel(frame, "v" .. SlashCatData.version, 520, -22, 55, "GameFontHighlightSmall")
    CreateFrame("Button", "SlashCatOptionsClose", frame, "UIPanelCloseButton"):SetPoint("TOPRIGHT", frame, "TOPRIGHT", -8, -8)

    AddSection(frame, "ROTATION", 20, -72, 278)
    AddCheck(frame, "UseTigersFury", "Use Tiger's Fury", 28, -105,
        "Keeps Tiger's Fury active when energy and combo-point timing permit.")
    AddCheck(frame, "UseFaerieFire", "Use Faerie Fire", 28, -133,
        "Maintains the free Feral armor debuff when known.")
    AddCheck(frame, "UseRip", "Use Rip", 28, -161,
        "Allows Rip as a finisher or Open Wounds opener.")
    AddCheck(frame, "UseRake", "Use Rake", 28, -189,
        "Maintains Rake when the target will live long enough.")
    AddCheck(frame, "UseBite", "Use Ferocious Bite", 28, -217,
        "Uses tooltip-based damage math for execute bites.")
    AddCheck(frame, "UseShred", "Behind-target / Shred mode", 28, -245,
        "Uses Shred and Ravage; falls back to Claw after a behind error.")
    AddCheck(frame, "NoBleeds", "No bleeds", 28, -273,
        "Disables Rip, Rake, and Pounce; useful for bleed-immune encounters.")

    AddSection(frame, "AUTOMATION & OUTPUT", 312, -72, 278)
    AddCheck(frame, "AutoTarget", "Auto target enemies", 320, -105)
    AddCheck(frame, "AutoAttack", "Auto-start melee attack", 320, -133)
    AddCheck(frame, "AutoForm", "Auto-shift to Cat Form", 320, -161)
    AddCheck(frame, "AutoImmune", "Learn immunities and absorbs", 320, -189,
        "Learns temporary and persistent combat failures to avoid wasted presses.")
    AddCheck(frame, "Verbose", "Announce chosen casts", 320, -217)
    AddCheck(frame, "DebugMode", "Debug output", 320, -245,
        "Prints detailed rotation decisions for troubleshooting.")

    AddSection(frame, "POWER SHIFTING", 20, -317, 570)
    AddPowerMode(frame, "off", "Off", 32, -350,
        "Never leave Cat Form automatically.")
    AddPowerMode(frame, "normal", "Normal", 170, -350,
        "Cast Reshift at 20 energy or less, retaining enough mana for two shifts when available.")
    AddPowerMode(frame, "aggressive", "Aggressive", 345, -350,
        "Cast Reshift at 39 energy or less, retaining enough mana for one shift when available.")
    Options.powerStatus = AddLabel(frame, "off", 34, -379, 540, "GameFontHighlightSmall", { 0.95, 0.82, 0.25 })
    local powerNote = AddLabel(frame,
        "Power shifting requires the Reshift ability. It casts Reshift directly and never runs while prowling, clearcasting, or out of combat. Hidden mana data adds a reserve guard when available.",
        34, -397, 540, "GameFontHighlightSmall", { 0.72, 0.72, 0.72 })
    powerNote:SetHeight(28)

    AddSection(frame, "ROTATION TUNING", 20, -438, 570)
    AddLabel(frame, "Finisher CP", 30, -474, 100, "GameFontNormalSmall")
    Options.finisherValue = AddStepper(frame, "FinisherCP", 1, 5, 125, -470)
    AddLabel(frame, "Bleed HP floor", 285, -474, 110, "GameFontNormalSmall")
    Options.bleedHPValue = AddStepper(frame, "BleedMinHP", 0, 100, 400, -470, "%")
    AddLabel(frame, "Open Wounds Rip CP", 30, -507, 130, "GameFontNormalSmall")
    Options.ripCPValue = AddStepper(frame, "RipMinCP", 1, 5, 165, -503)
    Options.owButton = AddButton(frame, "Open Wounds: Auto", 305, -503, 132, function()
        local mode = QCV.OWMode
        QCV.OWMode = (mode == "auto" and "on") or (mode == "on" and "off") or "auto"
        Options:Refresh()
    end)
    Options.ttdButton = AddButton(frame, "Bleed TTD: Auto", 444, -503, 126, function()
        if QCV.BleedMinTTD == "auto" then
            QCV.BleedMinTTD = 0
        elseif QCV.BleedMinTTD < 60 then
            QCV.BleedMinTTD = QCV.BleedMinTTD + 5
        else
            QCV.BleedMinTTD = "auto"
        end
        Options:Refresh()
    end)

    AddButton(frame, "Status", 30, -550, 84, function() SlashCat_Command("status") end)
    AddButton(frame, "Defaults", 122, -550, 84, function()
        SlashCat_Command("reset")
        Options:Refresh()
    end)
    AddButton(frame, "Close", 506, -550, 84, function() frame:Hide() end)
    AddLabel(frame,
        "Tooltip/talent scanning updates spell costs, bleed duration, and bite math for the current setup.",
        216, -555, 280, "GameFontHighlightSmall", { 0.70, 0.77, 0.82 })
end

function SlashCat_ToggleOptions()
    BuildOptions()
    if Options.frame:IsShown() then
        Options.frame:Hide()
    else
        Options.frame:Show()
    end
end
