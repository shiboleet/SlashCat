SlashCatOptions = {}

local Options = SlashCatOptions
Options.controls = {}
Options.powerButtons = {}
Options.sliders = {}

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
        Options.ttdButton:SetText(value == "auto" and "TTD Auto" or "TTD Manual")
    end
end

local function UpdateSliderText(slider, value)
    local label = slider.label
    if slider.auto and QCV[slider.key] == "auto" then
        label:SetText(slider.title .. ": Auto")
    else
        label:SetText(slider.title .. ": " .. value .. (slider.suffix or ""))
    end
end

function Options:Refresh()
    if not QCV then
        return
    end
    for _, control in ipairs(self.controls) do
        control:SetChecked(QCV[control.key] and 1 or nil)
    end
    self.refreshing = true
    for _, slider in ipairs(self.sliders) do
        local value = QCV[slider.key]
        if value == "auto" then
            slider:SetValue(slider.low)
            slider:Disable()
            UpdateSliderText(slider, slider.low)
        else
            slider:Enable()
            slider:SetValue(tonumber(value) or slider.low)
            UpdateSliderText(slider, tonumber(value) or slider.low)
        end
    end
    self.refreshing = nil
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

local function AddSlider(parent, key, title, low, high, step, x, y, width, suffix, tooltip, auto)
    local index = table.getn(Options.sliders) + 1
    local slider = CreateFrame("Slider", "SlashCatOptionSlider" .. index, parent, "OptionsSliderTemplate")
    slider:SetPoint("TOPLEFT", parent, "TOPLEFT", x, y)
    slider:SetWidth(width or 240)
    slider:SetMinMaxValues(low, high)
    slider:SetValueStep(step)
    local initial = QCV and QCV[key]
    slider:SetValue(initial ~= "auto" and tonumber(initial) or low)
    slider.key = key
    slider.title = title
    slider.low = low
    slider.high = high
    slider.suffix = suffix
    slider.auto = auto
    slider.label = getglobal(slider:GetName() .. "Text")
    getglobal(slider:GetName() .. "Low"):SetText(tostring(low) .. (suffix or ""))
    getglobal(slider:GetName() .. "High"):SetText(tostring(high) .. (suffix or ""))
    slider:SetScript("OnValueChanged", function()
        local value = math.floor(this:GetValue() / step + 0.5) * step
        if this:GetValue() ~= value then
            this:SetValue(value)
            return
        end
        if not Options.refreshing and not (this.auto and QCV[this.key] == "auto") then
            QCV[this.key] = value
        end
        UpdateSliderText(this, value)
    end)
    if tooltip then
        SetTooltip(slider, title, tooltip)
    end
    table.insert(Options.sliders, slider)
    return slider
end

local function BuildOptions()
    if Options.frame then
        return
    end
    local frame = CreateFrame("Frame", "SlashCatOptionsFrame", UIParent)
    Options.frame = frame
    frame:SetFrameStrata("DIALOG")
    frame:SetWidth(610)
    frame:SetHeight(713)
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
    AddCheck(frame, "UseShred", "Use Shred / Ravage from behind", 28, -245,
        "Enables Shred from behind the target and Ravage as an opener. The next option controls whether Shred requires Clearcasting.")
    AddCheck(frame, "RequireClearcastingForShred", "Require Clearcasting for Shred", 28, -273,
        "When checked, Shred mode uses Shred only during Clearcasting and Claw otherwise. Uncheck to prefer Shred whenever you are behind, saving energy instead of Clawing.")
    AddCheck(frame, "NoBleeds", "No bleeds", 28, -301,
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
    AddSection(frame, "POWER SHIFTING", 20, -345, 570)
    AddPowerMode(frame, "off", "Off", 32, -378,
        "Never leave Cat Form automatically.")
    AddPowerMode(frame, "normal", "Normal", 170, -378,
        "Shift at 20 energy or less (40 with Wolfsheart). Waiting for lower energy generally means fewer shifts and more energy gained per shift, conserving mana. When mana data is available, requires enough for two shifts before casting.")
    AddPowerMode(frame, "aggressive", "Aggressive", 345, -378,
        "Shift at 39 energy or less (59 with Wolfsheart). Shifts sooner, potentially gaining less energy per shift and spending mana faster. When mana data is available, requires enough for one shift before casting.")
    Options.powerStatus = AddLabel(frame, "off", 34, -407, 540, "GameFontHighlightSmall", { 0.95, 0.82, 0.25 })
    local powerNote = AddLabel(frame,
        "Power shifting requires the Reshift ability. It casts Reshift directly and never runs while prowling, clearcasting, or out of combat. Hidden mana data adds a reserve guard when available.",
        34, -425, 540, "GameFontHighlightSmall", { 0.72, 0.72, 0.72 })
    powerNote:SetHeight(28)

    AddSection(frame, "ROTATION TUNING", 20, -466, 570)
    AddSlider(frame, "FinisherCP", "Finisher combo points", 1, 5, 1, 32, -528, 240, nil,
        "Use Rip or Ferocious Bite when this many combo points are available. Higher values spend more GCDs building damage; lower values finish more often.")
    AddSlider(frame, "BleedMinHP", "Bleed HP floor", 0, 100, 1, 318, -528, 240, "%",
        "Do not apply Rip or Rake below this target health percentage until SlashCat has measured the target's time to die. 25% is conservative for short PvE fights. Set to 0 to allow bleeds at any health.")
    AddSlider(frame, "RipMinCP", "Open Wounds Rip combo points", 1, 5, 1, 32, -588, 240, nil,
        "In Open Wounds mode, apply Rip as soon as this many combo points are available. A lower value gets the Open Wounds Claw damage bonus active sooner; a higher value gives a longer Rip.")
    AddSlider(frame, "BleedMinTTD", "Minimum target lifetime", 0, 60, 1, 318, -588, 190, "s",
        "Only apply Rip or Rake when SlashCat expects the target to stay alive this long. Example: 10s requires at least 10 seconds remaining. Use 0 to allow bleeds on targets of any expected lifetime. Auto chooses the requirement from each bleed's duration.", true)
    Options.owButton = AddButton(frame, "Open Wounds: Auto", 450, -640, 120, function()
        local mode = QCV.OWMode
        QCV.OWMode = (mode == "auto" and "on") or (mode == "on" and "off") or "auto"
        Options:Refresh()
    end)
    Options.ttdButton = AddButton(frame, "TTD Auto", 318, -640, 110, function()
        if QCV.BleedMinTTD == "auto" then
            QCV.BleedMinTTD = 0
        else
            QCV.BleedMinTTD = "auto"
        end
        Options:Refresh()
    end)
    SetTooltip(Options.ttdButton, "Bleed time-to-die mode",
        "Auto is recommended and uses each bleed's duration. Manual enables the slider: for example, 10s means SlashCat only applies a bleed when it expects at least 10 seconds of fight time remain.")
    SetTooltip(Options.owButton, "Open Wounds mode",
        "Cycles Auto, On, and Off. Auto activates the special Open Wounds rotation when the talent is detected.")

    AddButton(frame, "Status", 30, -674, 84, function() SlashCat_Command("status") end)
    AddButton(frame, "Default", 122, -674, 84, function()
        SlashCat_Command("reset")
        Options:Refresh()
    end)
    AddButton(frame, "Close", 506, -674, 84, function() frame:Hide() end)
    AddLabel(frame,
        "Tooltip/talent scanning updates spell costs, bleed duration, and bite math for the current setup.",
        216, -679, 280, "GameFontHighlightSmall", { 0.70, 0.77, 0.82 })
end

function SlashCat_ToggleOptions()
    BuildOptions()
    if Options.frame:IsShown() then
        Options.frame:Hide()
    else
        Options.frame:Show()
    end
end
