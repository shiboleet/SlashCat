--[[
    SlashCat - one-button Feral Druid cat DPS for Vanilla 1.12

    Built on the same techniques as QuickHeal:
      * spellbook scanning (GetSpellName) to find known spells / highest ranks
      * a hidden scanning tooltip (SetUnitBuff/SetUnitDebuff/SetPlayerBuff/SetSpell)
        to identify buffs, debuffs and energy costs by NAME (works even when the
        server rebalances costs or reshuffles talent trees)
      * name-based talent scanning (GetTalentInfo across all tabs)
      * a slash command that picks and casts the single next-best ability

    Usage: put "/slashcat" in a macro and mash it.
]]

SlashCatData = { name = "SlashCat", version = "1.6.2" }

QCV = nil -- saved variables (SlashCatVariables), set up on VARIABLES_LOADED

local DQCV = {
    UseTigersFury = true,
    UseFaerieFire = true,
    UseRip = true,
    UseRake = true,
    NoBleeds = false,
    UseBite = true,
    UseShred = true,      -- positional Shred / Ravage opener mode
    RequireClearcastingForShred = true,
    AutoTarget = true,
    AutoAttack = true,
    AutoForm = true,
    Verbose = false,
    DebugMode = false,
    FinisherCP = 5,       -- combo points at which to use a finisher
    BleedMinHP = 25,      -- skip Rip/Rake below this target HP% until kill speed is measured
    BleedMinTTD = "auto", -- skip bleeds when the target dies sooner: seconds, 0 = off, "auto" = from Rip's tooltip duration
    TFRefresh = 2,        -- re-cast Tiger's Fury when fewer seconds remain
    RipMinCP = 1,         -- Open Wounds mode: apply a missing Rip at this CP or more
    OWMode = "auto",      -- Open Wounds playstyle: "auto" (from talent), "on", "off"
    AutoImmune = true,    -- learn immunities/absorbs from the combat log
    PowerShiftMode = "normal", -- "off", "normal", or "aggressive"
}

-- Fallback energy costs (base 1.12 values) used only if tooltip parsing fails
local FallbackCost = {
    ["Claw"] = 45,
    ["Rake"] = 40,
    ["Rip"] = 30,
    ["Ferocious Bite"] = 35,
    ["Shred"] = 60,
    ["Ravage"] = 60,
    ["Pounce"] = 50,
    ["Tiger's Fury"] = 30,
    ["Faerie Fire (Feral)"] = 0,
}

-- Talents whose ranks we report and use for fallback cost adjustment
local TalentWatchList = {
    "Ferocity", "Feral Aggression", "Improved Shred", "Blood Frenzy",
    "Primal Fury", "Sharpened Claws", "Open Wounds", "Savage Fury",
    "Ancient Brutality", "Faerie Fire (Feral)", "Leader of the Pack",
    "Heart of the Wild",
}

local Talents = {}     -- talent name -> rank
local SpellIndex = {}  -- spell name -> highest-rank spellbook index
local CostCache = {}   -- spell name -> parsed energy cost
local ManaCostCache = {} -- spell name -> parsed mana cost
local DurationCache = {} -- spell name -> parsed effect duration (seconds)
local DamageCache = {} -- spell name -> parsed direct damage estimates
local DamageDebugDumped = {}
local IsDruid = false
local TryCast

-- Hidden tooltip used to read buff/debuff/spell names and costs
local Scanner = CreateFrame("GameTooltip", "SlashCat_ScanningTooltip", nil, "GameTooltipTemplate")

--[ Output helpers ]--

local function writeLine(s, r, g, b)
    if DEFAULT_CHAT_FRAME then
        DEFAULT_CHAT_FRAME:AddMessage("|cffff7d0aSlashCat:|r " .. s, r or 1, g or 1, b or 1)
    end
end

local function Debug(s)
    if QCV and QCV.DebugMode then
        writeLine("|cff69ccf0[debug]|r " .. s)
    end
end

local function Warn(s)
    if UIErrorsFrame then
        UIErrorsFrame:AddMessage(s, 1, 0.1, 0.1, 1, 2)
    end
    Debug(s)
end

--[ Scanning: spellbook, talents, costs ]--

local function ScanSpellbook()
    SpellIndex = {}
    CostCache = {}
    ManaCostCache = {}
    DurationCache = {}
    DamageCache = {}
    DamageDebugDumped = {}
    local passive = SPELL_PASSIVE or "Passive"
    local i = 1
    while true do
        local name, rank = GetSpellName(i, BOOKTYPE_SPELL)
        if not name then
            break
        end
        -- talent-granted passives can share a castable spell's name; casting those slots no-ops
        if rank ~= passive then
            SpellIndex[name] = i -- higher ranks come later and overwrite
        end
        i = i + 1
    end
end

local TalentsReady = false

local function ScanTalents()
    Talents = {}
    CostCache = {}
    ManaCostCache = {}
    DurationCache = {}
    DamageCache = {}
    DamageDebugDumped = {}
    TalentsReady = false
    for tab = 1, GetNumTalentTabs() do
        for i = 1, GetNumTalents(tab) do
            local name, _, _, _, rank = GetTalentInfo(tab, i)
            if name then
                Talents[name] = rank
                TalentsReady = true
            end
        end
    end
end

local function TalentRank(name)
    -- talent data arrives from the server AFTER login events; rescan until it shows up
    if not TalentsReady then
        ScanTalents()
    end
    return Talents[name] or 0
end

local function Known(name)
    return SpellIndex[name] ~= nil
end

-- Energy cost read from the spell tooltip (reflects server tuning and talents)
local function GetEnergyCost(name)
    if CostCache[name] then
        return CostCache[name]
    end
    local cost = nil
    local idx = SpellIndex[name]
    if idx then
        Scanner:SetOwner(WorldFrame, "ANCHOR_NONE")
        Scanner:ClearLines()
        Scanner:SetSpell(idx, BOOKTYPE_SPELL)
        for line = 1, 4 do
            local fs = getglobal("SlashCat_ScanningTooltipTextLeft" .. line)
            local text = fs and fs:GetText()
            if text then
                local _, _, c = string.find(text, "^(%d+) Energy")
                if c then
                    cost = tonumber(c)
                    break
                end
            end
        end
    end
    if not cost then
        cost = FallbackCost[name] or 0
        -- apply known cost-reduction talents to the fallback values
        if name == "Claw" or name == "Rake" then
            cost = cost - TalentRank("Ferocity")
        elseif name == "Shred" then
            cost = cost - 6 * TalentRank("Improved Shred")
        end
        if cost < 0 then
            cost = 0
        end
    end
    CostCache[name] = cost
    return cost
end

-- SuperWoW exposes hidden druid mana as the second return value while
-- shapeshifted. Reshift remains safe on plain 1.12 because it completes the
-- shift atomically; this data only adds an optional mana-reserve guard.
local function GetDruidMana()
    local _, mana = UnitMana("player")
    local _, maxMana = UnitManaMax("player")
    if type(mana) == "number" and type(maxMana) == "number" and maxMana > 0 then
        return mana, maxMana, true
    end
    return nil, nil, false
end

-- Read a spell's mana cost from the client's tooltip, just like energy costs.
-- A missing cost is deliberately not treated as zero: the caller aborts.
local function GetManaCost(name)
    if ManaCostCache[name] ~= nil then
        return ManaCostCache[name]
    end
    local idx = SpellIndex[name]
    if idx then
        Scanner:SetOwner(WorldFrame, "ANCHOR_NONE")
        Scanner:ClearLines()
        Scanner:SetSpell(idx, BOOKTYPE_SPELL)
        for line = 1, 5 do
            local fs = getglobal("SlashCat_ScanningTooltipTextLeft" .. line)
            local text = fs and fs:GetText()
            if text then
                local _, _, cost = string.find(text, "^(%d+)%s+Mana")
                if cost then
                    ManaCostCache[name] = tonumber(cost)
                    return ManaCostCache[name]
                end
            end
        end
    end
    ManaCostCache[name] = false
    return false
end

local FallbackDuration = { ["Rip"] = 12, ["Rake"] = 9 }

-- Bleed length read from the spell tooltip, so the rank you know sets the
-- timing (Octo tunes durations per rank: Rake rank 2 runs 9s, Rip varies
-- too). Rip-style tooltips may also list one duration per combo point
-- ("2 points: ... over N sec"); those are kept separately and picked via
-- the cp argument, with the largest plain "N sec" as the fallback.
local function GetBleedDuration(name, cp)
    local entry = DurationCache[name]
    if not entry then
        local flat = nil
        local bycp = {}
        local idx = SpellIndex[name]
        if idx then
            Scanner:SetOwner(WorldFrame, "ANCHOR_NONE")
            Scanner:ClearLines()
            Scanner:SetSpell(idx, BOOKTYPE_SPELL)
            for line = 1, 8 do
                local fs = getglobal("SlashCat_ScanningTooltipTextLeft" .. line)
                local text = fs and fs:GetText()
                if text then
                    local pos = 1
                    while true do
                        local s, e, pts, d = string.find(text, "(%d+)%s*points?%s*:.-(%d+) sec", pos)
                        if not s then
                            break
                        end
                        bycp[tonumber(pts)] = tonumber(d)
                        pos = e + 1
                    end
                    pos = 1
                    while true do
                        local s, e, d = string.find(text, "(%d+) sec", pos)
                        if not s then
                            break
                        end
                        d = tonumber(d)
                        if not flat or d > flat then
                            flat = d
                        end
                        pos = e + 1
                    end
                end
            end
        end
        entry = { flat = flat or FallbackDuration[name] or 0, cp = bycp }
        DurationCache[name] = entry
    end
    if cp and entry.cp[cp] then
        return entry.cp[cp]
    end
    return entry.flat
end

--[ Scanning: buffs and debuffs by name ]--

-- Returns found, timeLeft for a buff on the player
local function PlayerBuffSearch(name)
    for i = 0, 31 do
        local buff = GetPlayerBuff(i, "HELPFUL")
        if buff < 0 then
            break
        end
        Scanner:SetOwner(WorldFrame, "ANCHOR_NONE")
        Scanner:ClearLines()
        Scanner:SetPlayerBuff(buff)
        local text = SlashCat_ScanningTooltipTextLeft1:GetText()
        if text == name then
            return true, GetPlayerBuffTimeLeft(buff)
        end
    end
    return false, 0
end

-- exact = true requires the debuff name to match exactly, otherwise substring
local function TargetHasDebuff(name, exact)
    for i = 1, 16 do
        if not UnitDebuff("target", i) then
            break
        end
        Scanner:SetOwner(WorldFrame, "ANCHOR_NONE")
        Scanner:ClearLines()
        Scanner:SetUnitDebuff("target", i)
        local text = SlashCat_ScanningTooltipTextLeft1:GetText()
        if text then
            if exact then
                if text == name then
                    return true
                end
            elseif string.find(text, name, 1, true) then
                return true
            end
        end
    end
    return false
end

--[ Immunity and absorb detection ]--

-- Buff-driven bleed immunity is temporary: pause bleeds, never blacklist
local TempBleedImmunityBuffs = { ["Stoneform"] = true }
-- Full immunity: every cat ability is physical, so hold the rotation entirely
local FullImmunityBuffs = {
    ["Divine Shield"] = true,
    ["Divine Protection"] = true,
    ["Blessing of Protection"] = true,
    ["Ice Block"] = true,
    ["Invulnerability"] = true,
    ["Arcane Bubble"] = true, -- Arcanist Doan's detonation shield
}
local BleedSpells = { ["Rip"] = true, ["Rake"] = true, ["Pounce Bleed"] = true }

local FFFImmuneMobs = {}                      -- session-only: mobs immune to Faerie Fire
local FFFTry = { name = nil, count = 0 }      -- consecutive FFF casts with no debuff appearing
local FFFHold = { name = nil, time = 0 }      -- confirmed non-stick: retry later, not never
local FFFStrikes = {}                         -- name -> confirmed FFF failures this session
local FFF_HOLD_SECS = 12
local BleedHold = { name = nil, time = 0 }    -- unexplained bleed immune: short pause
local AbsorbGuard = { name = nil, time = 0 }  -- shield absorbing: favour direct damage
local ImmuneHold = { name = nil, time = 0, why = nil } -- rotation-relevant immunity from the log
-- only immunity to abilities the rotation actually presses may halt it:
-- reactive damage being immune (Thorns procs!) says nothing about Claw
local RotationAttacks = {
    ["Claw"] = true, ["Shred"] = true, ["Ferocious Bite"] = true,
    ["Ravage"] = true, ["Pounce"] = true, ["Swipe"] = true,
}
local BLEED_HOLD_SECS = 8
local ABSORB_GUARD_SECS = 10
local IMMUNE_HOLD_SECS = 5
local CAST_SETTLE_SECS = 0.35
local EARLY_BITE_MARGIN = 1.05
local CastSettle = { name = nil, spell = nil, time = 0 }
local POWER_SHIFT_NORMAL_ENERGY = 20
local POWER_SHIFT_AGGRESSIVE_ENERGY = 39
local SettleSpells = {
    ["Claw"] = true, ["Shred"] = true, ["Ferocious Bite"] = true,
    ["Rake"] = true, ["Rip"] = true, ["Ravage"] = true, ["Pounce"] = true,
}

-- Pounce, Ravage and Shred all require being behind the target in 1.12.
-- UnitXP_SP3 exposes an authoritative, real-time behind check. Keep the old
-- error-derived block only as a graceful fallback for clients without UnitXP.
local LastOpener = { spell = nil, target = nil, time = 0 }
local OpenerBlocked = {
    name = nil,
    time = 0,
    snapshot = nil,
    sawUnitXPFalse = false,
}
local PlayerBehindState = { name = nil, since = nil }
local OPENER_BLOCK_SECS = 5
local FACING_RETRY_SECS = 10 -- facing lesson age after which positional attacks are retried
local PLAYER_BEHIND_CONFIRM_SECS = 0.12

local function OpenerFacingBlocked(name)
    return OpenerBlocked.name == name and GetTime() - OpenerBlocked.time < OPENER_BLOCK_SECS
end

local function UnitXPBehind()
    if type(UnitXP) ~= "function" then
        return nil
    end
    local ok, behind = pcall(UnitXP, "behind", "player", "target")
    if ok and (behind == true or behind == false) then
        return behind
    end
    return nil
end

local function FacingSnapshot()
    if type(UnitPosition) ~= "function" then
        return nil
    end
    local playerOK, px, py = pcall(UnitPosition, "player")
    local targetOK, tx, ty = pcall(UnitPosition, "target")
    local facingOK, facing = pcall(UnitFacing, "target")
    if not playerOK or not targetOK
        or type(px) ~= "number" or type(py) ~= "number"
        or type(tx) ~= "number" or type(ty) ~= "number" then
        return nil
    end
    return {
        px = px,
        py = py,
        tx = tx,
        ty = ty,
        facing = (facingOK and type(facing) == "number") and facing or nil,
    }
end

local function SuperWoWBehindTarget()
    if type(UnitPosition) ~= "function" or type(UnitFacing) ~= "function" then
        return nil
    end
    local playerOK, px, py = pcall(UnitPosition, "player")
    local targetOK, tx, ty = pcall(UnitPosition, "target")
    local facingOK, facing = pcall(UnitFacing, "target")
    if not playerOK or not targetOK or not facingOK
        or type(px) ~= "number" or type(py) ~= "number"
        or type(tx) ~= "number" or type(ty) ~= "number"
        or type(facing) ~= "number" then
        return nil
    end
    local dx, dy = px - tx, py - ty
    if dx == 0 and dy == 0 then
        return nil
    end
    return dx * math.cos(facing) + dy * math.sin(facing) < 0
end

local function StablePlayerBehindTarget(name)
    local behind = SuperWoWBehindTarget()
    if behind == nil then
        PlayerBehindState.name = nil
        PlayerBehindState.since = nil
        return nil
    elseif not behind then
        PlayerBehindState.name = nil
        PlayerBehindState.since = nil
        return false
    end
    if PlayerBehindState.name ~= name or not PlayerBehindState.since then
        PlayerBehindState.name = name
        PlayerBehindState.since = GetTime()
        return false
    end
    return GetTime() - PlayerBehindState.since >= PLAYER_BEHIND_CONFIRM_SECS
end

local function FacingChangedSince(snapshot)
    if not snapshot then
        return true
    end
    local now = FacingSnapshot()
    if not now then
        return true
    end
    if math.abs(now.px - snapshot.px) > 0.15
        or math.abs(now.py - snapshot.py) > 0.15
        or math.abs(now.tx - snapshot.tx) > 0.15
        or math.abs(now.ty - snapshot.ty) > 0.15 then
        return true
    end
    if snapshot.facing and now.facing then
        local delta = math.abs(now.facing - snapshot.facing)
        if delta > math.pi then
            delta = math.pi * 2 - delta
        end
        return delta > 0.03
    end
    return false
end

local function ClearFacingBlock()
    OpenerBlocked.name = nil
    OpenerBlocked.snapshot = nil
    OpenerBlocked.sawUnitXPFalse = false
end

local function CanUsePositionalAttack(name)
    local behind
    if FrontBackAPI and FrontBackAPI.GetPosition then
        local known
        behind, known = FrontBackAPI:GetPosition()
        if not known then
            behind = nil
        end
    end
    if behind == nil then
        if UnitIsPlayer("target") then
            behind = StablePlayerBehindTarget(name)
        end
        if behind == nil then
            behind = UnitXPBehind()
        end
    end
    if behind == true then
        if OpenerBlocked.name == name then
            -- A server failure is newer evidence than UnitXP's possibly stale
            -- combat-facing value. Resume only after UnitXP observes false,
            -- or the player/target actually changes position or facing.
            if not OpenerBlocked.sawUnitXPFalse and not FacingChangedSince(OpenerBlocked.snapshot) then
                return false, true
            end
            ClearFacingBlock()
            PlayerBehindState.name = nil
            PlayerBehindState.since = nil
            Debug("UnitXP confirms behind " .. name .. " - positional attacks restored")
        end
        return true, true
    elseif behind == false then
        if OpenerBlocked.name == name then
            OpenerBlocked.sawUnitXPFalse = true
        end
        return false, true
    end
    return not OpenerFacingBlocked(name), false
end

-- the UI error and its combat-log echo both report the same failed cast:
-- learn once, print once
local function LearnFacing(spell, name)
    if not name then
        return
    end
    local fresh = not OpenerFacingBlocked(name)
    if fresh then
        OpenerBlocked.name = name
        OpenerBlocked.time = GetTime()
        OpenerBlocked.snapshot = FacingSnapshot()
        OpenerBlocked.sawUnitXPFalse = false
    end
    if fresh then
        Debug(spell .. " needs us behind " .. name .. " - using front attacks for " .. OPENER_BLOCK_SECS .. "s")
    end
end

-- arm right before any behind-only cast so HandleUIError can tie the error to it
local function ArmPositionalCast(spell, target)
    LastOpener.spell = spell
    LastOpener.target = target
    LastOpener.time = GetTime()
end

-- Some mobs reject a debuff SILENTLY: Rake's direct hit lands (or Faerie Fire
-- casts fine) yet no immune line prints. Verify-after-cast: arm on cast,
-- promote when SPELLCAST_STOP confirms it fired, then check the debuff
-- actually appeared on a later press.
local VerifyDebuffSpells = { ["Rake"] = true, ["Rip"] = true, ["Faerie Fire (Feral)"] = true }
local BleedCandidate = { spell = nil, target = nil, time = 0 }
local PendingBleed = { spell = nil, target = nil, time = 0 }
local SilentBleedStrikes = {} -- name -> confirmed silent failures this session

-- 1.12 has no unit GUIDs: two mobs with the same name are indistinguishable,
-- so any change of target makes the pending verification unsafe
local function CancelBleedVerification(why)
    if PendingBleed.spell or BleedCandidate.spell then
        Debug("bleed verification cancelled: " .. why)
    end
    PendingBleed.spell = nil
    BleedCandidate.spell = nil
    -- a retarget also invalidates the FFF attempt streak
    FFFTry.name = nil
    FFFTry.count = 0
    -- ...and the facing block (a same-named mob must not inherit it)
    ClearFacingBlock()
    PlayerBehindState.name = nil
    PlayerBehindState.since = nil
    LastOpener.spell = nil
end

-- Creature-type rules should stay narrow: custom elementals may accept bleeds,
-- so elemental immunity must be learned per mob from combat feedback.
local BleedImmuneCreatureTypes = { ["Mechanical"] = true }

-- Build match patterns from the client's own combat-log format strings, so
-- exact wording ("fails." vs "failed.") can never break parsing (pfUI technique)
local function SanitizePattern(fmt)
    if not fmt then
        return nil
    end
    local ret = string.gsub(fmt, "([%+%-%*%(%)%?%[%]%^%.])", "%%%1")
    ret = string.gsub(ret, "%d%$", "") -- strip positional indexes (%1$s)
    ret = string.gsub(ret, "%%s", "(.+)")
    ret = string.gsub(ret, "%%d", "(%%d+)")
    return "^" .. ret .. "$"
end

-- Octo logs "Your %s failed. %s is immune." (past tense) - if the client's
-- GlobalStrings disagree, the literal fallbacks in ParseCombatMessage cover it
local P_SPELL_IMMUNE    = SanitizePattern(SPELLIMMUNESELFOTHER)        -- "Your %s fails/failed. %s is immune."
local P_DMGCLASS_IMMUNE = SanitizePattern(IMMUNEDAMAGECLASSSELFOTHER)  -- "%s is immune to your %s damage."
local P_SPELL_ABSORB    = SanitizePattern(SPELLLOGABSORBSELFOTHER)     -- "Your %s is absorbed by %s."
local P_MELEE_IMMUNE    = SanitizePattern(VSIMMUNESELFOTHER)           -- "You attack. %s is immune."
local P_MELEE_ABSORB    = SanitizePattern(VSABSORBSELFOTHER)           -- "You attack. %s absorbs all the damage."
local P_FAIL_CAST       = SanitizePattern(SPELLFAILCASTSELF)           -- "You fail to cast %s: %s."
local P_FAIL_PERFORM    = SanitizePattern(SPELLFAILPERFORMSELF)        -- "You fail to perform %s: %s."
local P_SPELL_RESIST    = SanitizePattern(SPELLRESISTSELFOTHER)        -- "Your %s was resisted by %s."
local P_SPELL_MISS      = SanitizePattern(SPELLMISSSELFOTHER)          -- "Your %s missed %s."

local function TargetBuffFromList(list)
    for i = 1, 32 do
        if not UnitBuff("target", i) then
            break
        end
        Scanner:SetOwner(WorldFrame, "ANCHOR_NONE")
        Scanner:ClearLines()
        Scanner:SetUnitBuff("target", i)
        local text = SlashCat_ScanningTooltipTextLeft1:GetText()
        if text and list[text] then
            return text
        end
    end
    return nil
end

-- Why bleeds should be skipped on this target right now, or nil
local function BleedBlockReason(targetName)
    if not QCV.AutoImmune then
        return nil
    end
    local ctype = UnitCreatureType("target")
    if ctype and BleedImmuneCreatureTypes[ctype] then
        return ctype .. " (bleed-immune creature type)"
    end
    if QCV.BleedImmuneMobs[targetName] then
        return "known bleed-immune mob"
    end
    local buff = TargetBuffFromList(TempBleedImmunityBuffs)
    if buff then
        return buff
    end
    if BleedHold.name == targetName and GetTime() - BleedHold.time < BLEED_HOLD_SECS then
        return "recently immune to bleeds"
    end
    if AbsorbGuard.name == targetName and GetTime() - AbsorbGuard.time < ABSORB_GUARD_SECS then
        return "absorb shield (using direct damage)"
    end
    return nil
end

local function HandleImmuneMessage(spell, victim)
    if not QCV.AutoImmune then
        return
    end
    if BleedSpells[spell] then
        -- an active hold means this evidence burst was already counted
        if BleedHold.name == victim and GetTime() - BleedHold.time < BLEED_HOLD_SECS then
            return
        end
        -- persist only inherent immunity: current NPC target, bleed-capable
        -- creature type, and NO buff of any kind - unknown bubbles (Doan's
        -- Arcane Bubble) always show as a buff, so any buff = maybe temporary.
        -- Even then, only the second confirmed strike persists the lesson
        if victim == UnitName("target") and not UnitIsPlayer("target")
            and not BleedImmuneCreatureTypes[UnitCreatureType("target") or ""]
            and not UnitBuff("target", 1) then
            SilentBleedStrikes[victim] = (SilentBleedStrikes[victim] or 0) + 1
            if SilentBleedStrikes[victim] >= 2 then
                if not QCV.BleedImmuneMobs[victim] then
                    QCV.BleedImmuneMobs[victim] = true
                    writeLine(victim .. " looks inherently bleed-immune - skipping Rip/Rake on it ('/slashcat forget " .. victim .. "' to undo)")
                end
            else
                BleedHold.name = victim
                BleedHold.time = GetTime()
                Debug("bleed immune strike 1 on " .. victim .. " - pausing bleeds, persisting only if it repeats")
            end
        else
            BleedHold.name = victim
            BleedHold.time = GetTime()
            Debug("bleed immunity on " .. victim .. " looks temporary - pausing bleeds " .. BLEED_HOLD_SECS .. "s")
        end
    elseif string.find(spell, "Faerie Fire", 1, true) then
        -- substring match: the server may log it with or without "(Feral)"
        FFFTry.name = nil
        FFFTry.count = 0
        if FFFImmuneMobs[victim] then
            return
        end
        -- an active hold means this evidence burst was already counted
        if FFFHold.name == victim and GetTime() - FFFHold.time < FFF_HOLD_SECS then
            return
        end
        -- ANY visible buff can be an unknown bubble: pause without judging
        if victim == UnitName("target") and UnitBuff("target", 1) then
            FFFHold.name = victim
            FFFHold.time = GetTime()
            Debug("Faerie Fire failed on " .. victim .. " while it has a buff (bubble?) - retrying in " .. FFF_HOLD_SECS .. "s")
            return
        end
        -- shields wear off (Scarlet Chaplain!): skip for the session only on
        -- the second confirmed failure, pause-and-retry on the first
        FFFStrikes[victim] = (FFFStrikes[victim] or 0) + 1
        if FFFStrikes[victim] >= 2 then
            FFFImmuneMobs[victim] = true
            writeLine(victim .. " is immune to Faerie Fire - skipping it this session ('/slashcat clearimmune' to retry)")
        else
            FFFHold.name = victim
            FFFHold.time = GetTime()
            Debug("Faerie Fire failed on " .. victim .. " - pausing it " .. FFF_HOLD_SECS .. "s, skipping for the session only if it repeats")
        end
    else
        if RotationAttacks[spell] then
            ImmuneHold.name = victim
            ImmuneHold.time = GetTime()
            ImmuneHold.why = spell
            Debug(victim .. " is immune to " .. spell .. " - holding rotation " .. IMMUNE_HOLD_SECS .. "s")
        else
            Debug(victim .. " is immune to " .. spell .. " - ignoring (not a rotation ability)")
        end
    end
end

local function HandleAbsorbMessage(victim)
    if not QCV.AutoImmune then
        return
    end
    AbsorbGuard.name = victim
    AbsorbGuard.time = GetTime()
    Debug(victim .. " absorbed the hit - favouring direct damage for " .. ABSORB_GUARD_SECS .. "s")
end

-- SPELLCAST_STOP = the cast really went off (range/facing failures never fire it)
local function PromoteBleedCandidate()
    if BleedCandidate.spell and GetTime() - BleedCandidate.time < 0.5 then
        PendingBleed.spell = BleedCandidate.spell
        PendingBleed.target = BleedCandidate.target
        PendingBleed.time = GetTime()
    end
    BleedCandidate.spell = nil
end

-- Called on each rotation press: did the last bleed actually stick?
local function CheckPendingBleed(targetName)
    if not PendingBleed.spell then
        return
    end
    local age = GetTime() - PendingBleed.time
    if age < 1.0 then
        return -- server may still be applying it
    end
    if age > 5 or PendingBleed.target ~= targetName then
        PendingBleed.spell = nil -- stale or target switched: can't verify
        return
    end
    local spell = PendingBleed.spell
    PendingBleed.spell = nil
    local isFFF = string.find(spell, "Faerie Fire", 1, true)
    if isFFF then
        if TargetHasDebuff("Faerie Fire", false) then
            FFFTry.name = nil
            FFFTry.count = 0
            FFFStrikes[targetName] = nil
            if FFFHold.name == targetName then
                FFFHold.name = nil
            end
            return -- applied fine
        end
    elseif TargetHasDebuff(spell, true) then
        -- a bleed that sticks proves the mob takes bleeds: clear old strikes
        SilentBleedStrikes[targetName] = nil
        return -- applied fine
    end
    -- a full 16-slot debuff bar explains the absence; don't learn from that
    local slots = 0
    for i = 1, 16 do
        if UnitDebuff("target", i) then
            slots = slots + 1
        else
            break
        end
    end
    if slots < 16 then
        if isFFF then
            -- FFF skips are session-only, so one confirmed miss is enough
            Debug(spell .. " fired at " .. targetName .. " but the debuff never appeared")
            HandleImmuneMessage(spell, targetName)
            return
        end
        -- one silent failure only pauses; a mob is blacklisted on the second
        -- confirmed failure, so a single mixed-up same-named mob can't poison
        -- the learned list
        SilentBleedStrikes[targetName] = (SilentBleedStrikes[targetName] or 0) + 1
        if SilentBleedStrikes[targetName] >= 2 then
            Debug(spell .. " silently failed twice on " .. targetName .. " - evaluating immunity")
            HandleImmuneMessage(spell, targetName)
        else
            BleedHold.name = targetName
            BleedHold.time = GetTime()
            Debug(spell .. " landed on " .. targetName .. " but no bleed appeared - pausing, will blacklist only if it repeats")
        end
    end
end

local function ParseCombatMessage(msg)
    if not msg then
        return
    end
    -- any miss/avoid/immune/absorb line for the tracked bleed voids verification:
    -- "no debuff" then has an innocent explanation
    if (PendingBleed.spell or BleedCandidate.spell) then
        local tracked, victim
        if PendingBleed.spell then
            tracked, victim = PendingBleed.spell, PendingBleed.target
        else
            tracked, victim = BleedCandidate.spell, BleedCandidate.target
        end
        if string.find(msg, tracked, 1, true) then
            local low = string.lower(msg)
            if string.find(low, "immune", 1, true) then
                -- learn from our own tracking: the immune line itself is the
                -- lesson, even when its wording matches none of the patterns below
                if victim then
                    HandleImmuneMessage(tracked, victim)
                end
                Debug("bleed verification cancelled: " .. msg)
                PendingBleed.spell = nil
                BleedCandidate.spell = nil
                -- fully handled: falling through would learn (and strike) twice
                return
            elseif string.find(low, "miss", 1, true) or string.find(low, "dodge", 1, true)
                or string.find(low, "parr", 1, true) or string.find(low, "evade", 1, true)
                or string.find(low, "resist", 1, true) or string.find(low, "block", 1, true)
                or string.find(low, "deflect", 1, true) or string.find(low, "reflect", 1, true)
                or string.find(low, "absorb", 1, true) then
                Debug("bleed verification cancelled: " .. msg)
                PendingBleed.spell = nil
                BleedCandidate.spell = nil
                -- an explained failure is no silent no-op: it must not feed
                -- the "cast N times with nothing to show" immunity streak
                if string.find(tracked, "Faerie Fire", 1, true) then
                    FFFTry.name = nil
                    FFFTry.count = 0
                end
            end
        end
    end
    local _, spell, victim
    if P_SPELL_IMMUNE then
        _, _, spell, victim = string.find(msg, P_SPELL_IMMUNE)
        if spell then
            HandleImmuneMessage(spell, victim)
            return
        end
    end
    if P_DMGCLASS_IMMUNE then
        local _, _, v, klass = string.find(msg, P_DMGCLASS_IMMUNE)
        if v then
            -- cat abilities are all physical: immunity to other schools
            -- (Thorns is Nature) must not stop the rotation
            if string.lower(klass or "") == "physical" then
                ImmuneHold.name = v
                ImmuneHold.time = GetTime()
                ImmuneHold.why = klass
                Debug(v .. " is immune to " .. (klass or "?") .. " damage - holding rotation")
            else
                Debug(v .. " is immune to " .. (klass or "?") .. " damage - ignoring (cat attacks are physical)")
            end
            return
        end
    end
    -- resist != immune: a level-gap resist proves the mob is NOT immune
    -- (immunity prints its own message), so exonerate instead of striking -
    -- resist streaks on a higher-level elite must never blacklist Faerie Fire
    local rSpell, rVictim
    if P_SPELL_RESIST then
        _, _, rSpell, rVictim = string.find(msg, P_SPELL_RESIST)
    end
    if not rSpell and P_SPELL_MISS then
        _, _, rSpell, rVictim = string.find(msg, P_SPELL_MISS)
    end
    if not rSpell then
        _, _, rSpell, rVictim = string.find(msg, "^Your (.+) was resisted by (.+)%.$")
    end
    if rSpell and rVictim and string.find(rSpell, "Faerie Fire", 1, true) then
        FFFTry.name = nil
        FFFTry.count = 0
        FFFStrikes[rVictim] = nil
        if FFFHold.name == rVictim then
            FFFHold.name = nil
        end
        Debug("Faerie Fire resisted by " .. rVictim .. " - not immune, will recast")
        return
    end
    if P_SPELL_ABSORB then
        local _, _, s, v = string.find(msg, P_SPELL_ABSORB)
        if s then
            HandleAbsorbMessage(v)
            return
        end
    end
    if P_MELEE_IMMUNE then
        local _, _, v = string.find(msg, P_MELEE_IMMUNE)
        if v then
            ImmuneHold.name = v
            ImmuneHold.time = GetTime()
            ImmuneHold.why = nil
            return
        end
    end
    if P_MELEE_ABSORB then
        local _, _, v = string.find(msg, P_MELEE_ABSORB)
        if v then
            HandleAbsorbMessage(v)
            return
        end
    end
    -- rejected non-damage casts (Faerie Fire on an immune mob) arrive as
    -- "You fail to cast X: Immune." on CHAT_MSG_SPELL_FAILED_LOCALPLAYER;
    -- the victim isn't in the line, so charge it to the current target
    local failSpell, failWhy
    if P_FAIL_CAST then
        _, _, failSpell, failWhy = string.find(msg, P_FAIL_CAST)
    end
    if not failSpell and P_FAIL_PERFORM then
        _, _, failSpell, failWhy = string.find(msg, P_FAIL_PERFORM)
    end
    if failSpell and failWhy and string.find(string.lower(failWhy), "immune", 1, true)
        and UnitExists("target") then
        HandleImmuneMessage(failSpell, UnitName("target"))
        return
    end
    -- "You fail to perform Ravage: You must be behind your target." - the
    -- combat-log echo of a positional failure: the mob is facing us
    if failSpell and failWhy
        and (failSpell == "Ravage" or failSpell == "Pounce" or failSpell == "Shred")
        and string.find(string.lower(failWhy), "behind", 1, true)
        and UnitExists("target") then
        LearnFacing(failSpell, UnitName("target"))
        return
    end
    -- literal fallbacks in case this client lacks the format constants
    _, _, spell, victim = string.find(msg, "^Your (.+) fails%. (.+) is immune%.$")
    if not spell then
        _, _, spell, victim = string.find(msg, "^Your (.+) failed%. (.+) is immune%.$")
    end
    if spell then
        HandleImmuneMessage(spell, victim)
        return
    end
    _, _, victim, spell = string.find(msg, "^(.+) is immune to your (.+)%.$")
    if spell then
        HandleImmuneMessage(spell, victim)
        return
    end
    _, _, spell, victim = string.find(msg, "^Your (.+) is absorbed by (.+)%.$")
    if spell then
        HandleAbsorbMessage(victim)
        return
    end
    -- diagnostics: with '/slashcat debug' on, surface immune/absorb lines we missed
    local lower = string.lower(msg)
    if string.find(lower, "immune", 1, true) or string.find(lower, "absorb", 1, true) then
        Debug("unparsed [" .. (event or "?") .. "] " .. msg)
    end
end

-- the positional-failure error text, from GlobalStrings when available
local NOT_BEHIND_ERROR = SPELL_FAILED_NOT_BEHIND or "You must be behind your target."

-- UI_ERROR_MESSAGE right after an opener press: "must be behind" = facing us
local function HandleUIError(msg)
    if not msg or not LastOpener.spell then
        return
    end
    if GetTime() - LastOpener.time > 1.5 then
        return
    end
    if msg == NOT_BEHIND_ERROR or string.find(string.lower(msg), "must be behind", 1, true) then
        LearnFacing(LastOpener.spell, LastOpener.target)
        LastOpener.spell = nil
    end
end

--[ State helpers ]--

local function InCatForm()
    for i = 1, GetNumShapeshiftForms() do
        local _, name, active = GetShapeshiftFormInfo(i)
        if active and name == "Cat Form" then
            return true
        end
    end
    return false
end

local function EnsureAttacking()
    if not QCV.AutoAttack then
        return
    end
    for slot = 1, 120 do
        if IsAttackAction(slot) then
            if not IsCurrentAction(slot) then
                UseAction(slot)
            end
            return
        end
    end
    -- no Attack button on any action bar; nothing we can do in 1.12
end

local function HaveValidTarget()
    return UnitExists("target") and UnitCanAttack("player", "target")
        and not UnitIsDeadOrGhost("target")
end

local function PowerShiftThreshold(mode)
    local threshold = mode == "aggressive"
        and POWER_SHIFT_AGGRESSIVE_ENERGY
        or POWER_SHIFT_NORMAL_ENERGY
    local slot = GetInventorySlotInfo("HeadSlot")
    local link = GetInventoryItemLink("player", slot)
    local _, _, enchant = string.find(link or "", "item:%d+:(%d+):")
    if enchant == "3004" and not GetInventoryItemBroken("player", slot) then
        return threshold + 20, true
    end
    return threshold, false
end

local function PowerShiftStatusText()
    local mode = QCV and QCV.PowerShiftMode or "off"
    if mode == "off" then
        return "off"
    end
    local threshold, wolfsheart = PowerShiftThreshold(mode)
    local detail = mode .. ": shift at " .. threshold .. " energy or less"
    if wolfsheart then
        detail = detail .. "; Wolfsheart detected (+20)"
    end
    if not Known("Reshift") then
        return detail .. "; Reshift not learned"
    end
    local cost = GetManaCost("Reshift")
    if cost then
        return detail .. "; " .. cost .. " mana per shift"
    end
    return detail .. "; mana cost unknown"
end

local function TryPowerShift(energy)
    local mode = QCV.PowerShiftMode
    if mode == "off" or not InCatForm() or PlayerBuffSearch("Prowl")
        or not UnitAffectingCombat("player") then
        return false
    end
    local threshold = PowerShiftThreshold(mode)
    if energy > threshold or PlayerBuffSearch("Clearcasting") then
        return false
    end
    if not Known("Reshift") then
        Debug("power shifting paused: Reshift is not learned")
        return false
    end
    local cost = GetManaCost("Reshift")
    if cost then
        local mana, _, supported = GetDruidMana()
        if supported then
            local reserve = (mode == "normal") and cost * 2 or cost
            if mana < reserve then
                Debug("power shifting paused: need " .. reserve .. " mana (" .. mana .. " available)")
                return false
            end
        end
    end
    return TryCast("Reshift", mode .. " power shift")
end

-- Attempt to cast; returns true when the rotation should stop for this press.
-- Real cooldowns (> GCD) skip the ability, mid-GCD waits quietly.
TryCast = function(name, reason)
    local idx = SpellIndex[name]
    if not idx then
        return false
    end
    local start, duration = GetSpellCooldown(idx, BOOKTYPE_SPELL)
    if start > 0 and duration > 1.5 then
        Debug(name .. " on cooldown, trying next")
        return false
    end
    if start > 0 then
        Debug("waiting for global cooldown (" .. name .. ")")
        return true
    end
    if QCV.Verbose then
        writeLine("|cff80ff80" .. name .. "|r  (" .. reason .. ")")
    end
    Debug("casting " .. name .. ": " .. reason)
    if QCV.DebugMode then
        local _, bookRank = GetSpellName(idx, BOOKTYPE_SPELL)
        Debug("  book slot " .. idx .. (bookRank and bookRank ~= "" and (" [" .. bookRank .. "]") or ""))
    end
    -- cast by index: 1.12 CastSpellByName reads "(Feral)" as a rank and silently no-ops
    CastSpell(idx, BOOKTYPE_SPELL)
    if SettleSpells[name] then
        CastSettle.name = UnitName("target")
        CastSettle.spell = name
        CastSettle.time = GetTime()
    end
    if QCV.AutoImmune and VerifyDebuffSpells[name] then
        BleedCandidate.spell = name
        BleedCandidate.target = UnitName("target")
        BleedCandidate.time = GetTime()
    end
    return true
end

-- Turtle/Octo "Open Wounds" playstyle: bleeds buff Claw damage, so keep Rake
-- plus a low-CP Rip active and spam Claw, instead of saving 5 CP for Rip
local function OpenWoundsActive()
    if QCV.NoBleeds then
        return false
    end
    if QCV.OWMode == "on" then
        return true
    end
    if QCV.OWMode == "off" then
        return false
    end
    return TalentRank("Open Wounds") > 0
end

local function MidDamage(lo, hi)
    lo = tonumber(lo)
    hi = tonumber(hi)
    if not lo then
        return nil
    end
    if not hi then
        return lo
    end
    return (lo + hi) / 2
end

local function GetSpellDamageInfo(name)
    local entry = DamageCache[name]
    if entry then
        return entry
    end
    entry = { flat = nil, cp = {}, extraEnergy = nil, extraEnergyPct = nil, weaponMult = nil, flatIsBonus = false }
    local idx = SpellIndex[name]
    if idx then
        Scanner:SetOwner(WorldFrame, "ANCHOR_NONE")
        Scanner:ClearLines()
        Scanner:SetSpell(idx, BOOKTYPE_SPELL)
        local tooltipText = ""
        for line = 1, 10 do
            local fs = getglobal("SlashCat_ScanningTooltipTextLeft" .. line)
            local text = fs and fs:GetText()
            if text then
                tooltipText = tooltipText .. " " .. text
                local pos = 1
                while true do
                    local s, e, pts, lo, hi = string.find(text, "(%d+)%s*points?%s*:%s*(%d+)%s*%-%s*(%d+)%s*[Dd]amage", pos)
                    if not s then
                        break
                    end
                    entry.cp[tonumber(pts)] = MidDamage(lo, hi)
                    pos = e + 1
                end
                pos = 1
                while true do
                    local s, e, pts, dmg = string.find(text, "(%d+)%s*points?%s*:%s*(%d+)%s*[Dd]amage", pos)
                    if not s then
                        break
                    end
                    if not entry.cp[tonumber(pts)] then
                        entry.cp[tonumber(pts)] = tonumber(dmg)
                    end
                    pos = e + 1
                end

                local _, _, extra = string.find(text, "[Pp]oint.-[Ee]nergy.-(%d+%.?%d*)%s*additional%s*[Dd]amage")
                if not extra then
                    _, _, extra = string.find(text, "[Ee]nergy.-[Cc]onvert.-(%d+%.?%d*)%s*additional%s*[Dd]amage")
                end
                if extra then
                    entry.extraEnergy = tonumber(extra)
                end
                local _, _, extraPct = string.find(text, "[Pp]oint.-[Ee]nergy.-(%d+%.?%d*)%%.-[Ee]xtra%s*[Dd]amage")
                if extraPct then
                    entry.extraEnergyPct = tonumber(extraPct)
                end

                if name ~= "Ferocious Bite" then
                    local _, _, pct = string.find(text, "(%d+)%%.-[Dd]amage")
                    if pct then
                        entry.weaponMult = tonumber(pct) / 100
                    end
                    local _, _, add = string.find(text, "(%d+)%s*additional%s*[Dd]amage")
                    if add then
                        entry.flat = tonumber(add)
                        entry.flatIsBonus = true
                    else
                        local _, _, lo, hi = string.find(text, "(%d+)%s*%-%s*(%d+)%s*[Dd]amage")
                        local d = MidDamage(lo, hi)
                        if d then
                            entry.flat = d
                        else
                            local _, _, plus = string.find(text, "[Pp]lus%s+(%d+)")
                            if plus then
                                entry.flat = tonumber(plus)
                                entry.flatIsBonus = true
                            else
                                local _, _, one = string.find(text, "(%d+)%s*[Dd]amage")
                                if one then
                                    entry.flat = tonumber(one)
                                end
                            end
                        end
                    end
                end
            end
        end
        if name == "Ferocious Bite" and not entry.extraEnergy then
            local _, _, extra = string.find(tooltipText, "[Pp]oint.-[Ee]nergy.-(%d+%.?%d*)%s*additional%s*[Dd]amage")
            if not extra then
                _, _, extra = string.find(tooltipText, "[Ee]nergy.-[Cc]onvert.-(%d+%.?%d*)%s*additional%s*[Dd]amage")
            end
            if extra then
                entry.extraEnergy = tonumber(extra)
            end
        end
        if name == "Ferocious Bite" and not entry.extraEnergyPct then
            local _, _, extraPct = string.find(tooltipText, "[Pp]oint.-[Ee]nergy.-(%d+%.?%d*)%%.-[Ee]xtra%s*[Dd]amage")
            if extraPct then
                entry.extraEnergyPct = tonumber(extraPct)
            end
        end
        if name == "Ferocious Bite" and not entry.extraEnergy and not entry.extraEnergyPct and not DamageDebugDumped[name] then
            DamageDebugDumped[name] = true
            Debug("Ferocious Bite extra-energy coefficient not parsed; tooltip: " .. tooltipText)
        end
    end
    DamageCache[name] = entry
    return entry
end

local function EstimatedBiteDamage(cp, energy)
    if cp <= 0 or not Known("Ferocious Bite") then
        return nil
    end
    local info = GetSpellDamageInfo("Ferocious Bite")
    local base = info.cp[cp]
    if not base then
        return nil
    end
    local extra = 0
    local spare = energy - GetEnergyCost("Ferocious Bite")
    if spare < 0 then
        spare = 0
    end
    if info.extraEnergy then
        extra = spare * info.extraEnergy
    elseif info.extraEnergyPct then
        extra = base * spare * info.extraEnergyPct / 100
    end
    return base + extra
end

local function BiteDebugText(cp, energy)
    local info = GetSpellDamageInfo("Ferocious Bite")
    local base = info.cp[cp]
    if not base then
        return ""
    end
    local cost = GetEnergyCost("Ferocious Bite")
    local spare = energy - cost
    if spare < 0 then
        spare = 0
    end
    if info.extraEnergyPct then
        return string.format(" (base %.0f + %d energy * %.1f%%)", base, spare, info.extraEnergyPct)
    end
    return string.format(" (base %.0f + %d energy * %.1f)", base, spare, info.extraEnergy or 0)
end

local function TargetBleeding()
    return TargetHasDebuff("Rake", true) or TargetHasDebuff("Rip", true) or TargetHasDebuff("Pounce", true)
end

local function PlayerMeleeDamage()
    if not UnitDamage then
        return 0
    end
    local lo, hi = UnitDamage("player")
    if not lo or not hi then
        return 0
    end
    return (lo + hi) / 2
end

local function EstimatedBuilderDamage(targetName, energy, freecast, ttd)
    local spell = nil
    local cost = nil
    local canShred, behindKnown = CanUsePositionalAttack(targetName)
    local preferShred = QCV.UseShred and Known("Shred") and canShred
        and (freecast or not QCV.RequireClearcastingForShred)
    if preferShred then
        cost = GetEnergyCost("Shred")
        local facingUs = not behindKnown and OpenerBlocked.name == targetName
            and GetTime() - OpenerBlocked.time < FACING_RETRY_SECS
        if (freecast or energy >= cost) and not (facingUs and ttd and ttd < FACING_RETRY_SECS) then
            spell = "Shred"
        end
        if not spell and energy < cost and not freecast then
            return nil, nil, nil
        end
    end
    if not spell and Known("Claw") and (freecast or energy >= GetEnergyCost("Claw")) then
        spell = "Claw"
        cost = GetEnergyCost("Claw")
    end
    if not spell then
        return nil, nil
    end
    local info = GetSpellDamageInfo(spell)
    if not info.flat then
        return nil, spell
    end
    local dmg = info.flat
    if info.weaponMult then
        dmg = dmg + PlayerMeleeDamage() * info.weaponMult
    elseif info.flatIsBonus then
        dmg = dmg + PlayerMeleeDamage()
    end
    if spell == "Claw" and OpenWoundsActive() and TargetBleeding() then
        dmg = dmg * (1 + 0.1 * TalentRank("Open Wounds"))
    end
    return dmg, spell, cost
end

local function EnergyWaitSeconds(energyNeeded)
    if energyNeeded <= 0 then
        return 0
    end
    return math.ceil(energyNeeded / 20) * 2
end

local function EstimatedSoonBuilderDamage(targetName, energy, ttd)
    local spell = nil
    local cost = nil
    local canShred = CanUsePositionalAttack(targetName)
    if QCV.UseShred and not QCV.RequireClearcastingForShred
        and Known("Shred") and canShred then
        spell = "Shred"
        cost = GetEnergyCost("Shred")
    elseif Known("Claw") then
        spell = "Claw"
        cost = GetEnergyCost("Claw")
    end
    if not spell or not cost then
        return nil, nil, nil
    end
    local wait = EnergyWaitSeconds(cost - energy)
    if ttd and ttd < wait + 0.5 then
        return nil, nil, nil
    end
    local dmg = EstimatedBuilderDamage(targetName, cost, false, ttd)
    return dmg, spell, wait
end

local function EarlyBiteWins(targetName, cp, energy, freecast, ttd)
    if cp >= QCV.FinisherCP then
        return true
    end
    if cp <= 0 or freecast then
        return false
    end
    local biteCost = GetEnergyCost("Ferocious Bite")
    local bite = EstimatedBiteDamage(cp, energy)
    if not bite then
        Debug("saving CP: no tooltip math for early Bite")
        return false
    end
    local builder, builderSpell, builderCost = EstimatedBuilderDamage(targetName, energy, false, ttd)
    if not builder then
        if energy >= biteCost then
            local soonBuilder, soonSpell, soonWait = EstimatedSoonBuilderDamage(targetName, energy, ttd)
            if soonBuilder and bite <= soonBuilder * EARLY_BITE_MARGIN then
                Debug(string.format("saving CP: Bite %.0f%s <= %s %.0f after ~%.0fs", bite, BiteDebugText(cp, energy), soonSpell, soonBuilder, soonWait))
                return false
            end
            Debug(string.format("early Bite math wins: Bite %.0f%s now, no builder ready", bite, BiteDebugText(cp, energy)))
            return true
        end
        Debug("saving CP: no builder or Bite ready")
        return false
    end
    local builderPath = builder
    local futureBite = nil
    local futureWait = nil
    if ttd and builderCost and cp < QCV.FinisherCP then
        local postBuilderEnergy = energy - builderCost
        if postBuilderEnergy < 0 then
            postBuilderEnergy = 0
        end
        futureWait = EnergyWaitSeconds(biteCost - postBuilderEnergy)
        if ttd >= futureWait + 0.5 then
            futureBite = EstimatedBiteDamage(cp + 1, biteCost)
            if futureBite then
                builderPath = builderPath + futureBite
            end
        end
    end
    if futureBite and bite <= builderPath * EARLY_BITE_MARGIN then
        Debug(string.format("saving CP: Bite %.0f%s <= %s %.0f + later Bite %.0f after ~%.0fs", bite, BiteDebugText(cp, energy), builderSpell, builder, futureBite, futureWait))
        return false
    end
    if bite > builder * EARLY_BITE_MARGIN then
        Debug(string.format("early Bite math wins: Bite %.0f%s > %s %.0f", bite, BiteDebugText(cp, energy), builderSpell, builder))
        return true
    end
    Debug(string.format("saving CP: Bite %.0f%s <= %s %.0f", bite, BiteDebugText(cp, energy), builderSpell, builder))
    return false
end

local function TryFaerieFire()
    if not QCV.UseFaerieFire or not Known("Faerie Fire (Feral)") then
        return false
    end
    local name = UnitName("target") or ""
    if FFFImmuneMobs[name] then
        return false
    end
    if FFFHold.name == name and GetTime() - FFFHold.time < FFF_HOLD_SECS then
        Debug("Faerie Fire paused on " .. name .. " - retrying soon")
        return false
    end
    if TargetHasDebuff("Faerie Fire", false) then
        FFFTry.name = nil
        FFFTry.count = 0
        FFFStrikes[name] = nil
        if FFFHold.name == name then
            FFFHold.name = nil
        end
        return false
    end
    local before = GetTime()
    if TryCast("Faerie Fire (Feral)", "armor debuff missing") then
        -- count only presses that really issued a cast (TryCast just armed the
        -- verify candidate), not ones spent waiting on the global cooldown.
        -- Rejected casts (SPELLCAST_FAILED) and explained failures (resist/
        -- miss lines) void the streak, so three in a row means truly silent
        -- no-ops: hand it to the strike system.
        if BleedCandidate.spell == "Faerie Fire (Feral)" and BleedCandidate.time >= before then
            if FFFTry.name ~= name then
                FFFTry.name = name
                FFFTry.count = 0
            end
            FFFTry.count = FFFTry.count + 1
            if FFFTry.count >= 3 then
                Debug("Faerie Fire cast 3 times on " .. name .. " with nothing to show for it")
                HandleImmuneMessage("Faerie Fire (Feral)", name)
            end
        end
        return true
    end
    return false
end

local function TryTigersFury(energy, cp)
    if QCV.UseTigersFury and Known("Tiger's Fury") then
        local up, timeLeft = PlayerBuffSearch("Tiger's Fury")
        local tfCost = GetEnergyCost("Tiger's Fury")
        if (not up or timeLeft < QCV.TFRefresh)
            and energy >= tfCost
            and (cp < QCV.FinisherCP or energy >= tfCost + 35) then
            return TryCast("Tiger's Fury", up and "refreshing buff" or "buff missing")
        end
    end
    return false
end

-- The one builder press. By default Shred is reserved for Clearcasting, but
-- Shred mode can instead spend normal energy on it from behind. A positional
-- failure still falls back to Claw immediately.
local function TryBuilder(targetName, energy, freecast, reason, ttd)
    local canShred, behindKnown = CanUsePositionalAttack(targetName)
    local preferShred = QCV.UseShred and Known("Shred") and canShred
        and (freecast or not QCV.RequireClearcastingForShred)
    if preferShred then
        local shredCost = GetEnergyCost("Shred")
        if not freecast and energy < shredCost then
            return false
        end
        local facingUs = not behindKnown and OpenerBlocked.name == targetName
            and GetTime() - OpenerBlocked.time < FACING_RETRY_SECS
        if facingUs and ttd and ttd < FACING_RETRY_SECS then
            Debug("target dying soon - skipping Shred")
        else
            ArmPositionalCast("Shred", targetName)
            if TryCast("Shred", reason) then
                -- "must be behind" fires during the cast itself: if this press
                -- just learned the mob is facing us, fall through to Claw
                if not OpenerFacingBlocked(targetName) then
                    return true
                end
            end
        end
    end
    if Known("Claw") and (freecast or energy >= GetEnergyCost("Claw")) then
        return TryCast("Claw", reason)
    end
    return false
end

--[ Time-to-die estimation ]--

-- Rip needs the target alive for most of its bleed to beat a Bite - and the
-- bleed's length depends on the rank you know, so the cutoff comes from the
-- tooltip, not a hardcoded 12s. HP% alone can't tell either way: weak trash
-- at 100% still dies in seconds. Track how fast the target's HP percentage
-- is actually falling. Percentages keep this working whether the client
-- reports real health values or 0-100.
local TTD = { name = nil, t0 = 0, hp0 = 0, t1 = 0, hp1 = 0 }

local function TTDReset()
    TTD.name = nil
end

local function TTDSample(name)
    local maxhp = UnitHealthMax("target")
    if not name or maxhp == 0 then
        TTD.name = nil
        return
    end
    local pct = UnitHealth("target") / maxhp * 100
    local now = GetTime()
    if TTD.name ~= name or pct > TTD.hp1 + 1 then
        -- new fight: fresh target, or HP jumped up (heal / same-named respawn)
        TTD.name = name
        TTD.t0 = now
        TTD.hp0 = pct
    elseif pct >= TTD.hp0 then
        -- no damage seen yet (e.g. approaching in Prowl): keep the clock fresh
        TTD.t0 = now
        TTD.hp0 = pct
    end
    TTD.t1 = now
    TTD.hp1 = pct
end

-- seconds until the target dies at the observed damage rate; nil = unknown
local function TargetTimeToDie()
    if not TTD.name then
        return nil
    end
    local elapsed = TTD.t1 - TTD.t0
    local burned = TTD.hp0 - TTD.hp1
    if elapsed < 2 then
        return nil -- not enough data to trust yet
    end
    if burned < 1 then
        -- huge-pool targets (training dummies) take minutes to burn a whole
        -- percent: capping burned up to 1 yields a safe LOWER bound on TTD,
        -- which is all the bleed gates need - never an overestimate, so a
        -- genuinely fast-dying mob (>=1% in 2s) always uses the real rate
        burned = 1
    end
    return TTD.hp1 * elapsed / burned
end

local function TTDDebugText(energy, cp)
    if not TTD.name then
        return ""
    end
    local elapsed = TTD.t1 - TTD.t0
    local burned = TTD.hp0 - TTD.hp1
    local capped = ""
    if elapsed >= 2 and burned < 1 then
        capped = ", cap=1.0"
    end
    return string.format(" [now=%.1f, sample=%.1fs, hp=%.1f->%.1f, burned=%.1f%s, energy=%d, cp=%d]",
        GetTime(), elapsed, TTD.hp0, TTD.hp1, burned, capped, energy or 0, cp or 0)
end

-- effective cutoff for ONE bleed: manual setting, or auto = 75% of that
-- bleed's own tooltip duration
local function BleedCutoff(dur)
    if QCV.BleedMinTTD ~= "auto" then
        return QCV.BleedMinTTD or 0
    end
    if not dur or dur == 0 then
        return 8
    end
    return math.floor(dur * 0.75 + 0.5)
end

local function TTDAllows(ttd, dur)
    local cut = BleedCutoff(dur)
    return cut <= 0 or not ttd or ttd >= cut
end

local function TTDCutoffText()
    if QCV.BleedMinTTD ~= "auto" then
        if (QCV.BleedMinTTD or 0) == 0 then
            return "off"
        end
        return QCV.BleedMinTTD .. "s (manual)"
    end
    local bits = {}
    if Known("Rip") then
        local d = GetBleedDuration("Rip", QCV.FinisherCP)
        table.insert(bits, "Rip " .. d .. "s dot -> " .. BleedCutoff(d) .. "s")
    end
    if Known("Rake") then
        local d = GetBleedDuration("Rake")
        table.insert(bits, "Rake " .. d .. "s dot -> " .. BleedCutoff(d) .. "s")
    end
    if table.getn(bits) == 0 then
        return "auto (~8s)"
    end
    return "auto: " .. table.concat(bits, ", ")
end

-- WoW 1.12's Lua 5.0 caps each function at 32 upvalues. Keep the main
-- rotation from capturing every local helper by routing through one global
-- table, then taking a normal local reference inside SlashCat_DoRotation.
SlashCatRT = {
    ArmPositionalCast = ArmPositionalCast,
    CanUsePositionalAttack = CanUsePositionalAttack,
    CastSettle = CastSettle,
    CAST_SETTLE_SECS = CAST_SETTLE_SECS,
    BleedBlockReason = BleedBlockReason,
    BleedCutoff = BleedCutoff,
    CancelBleedVerification = CancelBleedVerification,
    CheckPendingBleed = CheckPendingBleed,
    Debug = Debug,
    EarlyBiteWins = EarlyBiteWins,
    EnsureAttacking = EnsureAttacking,
    FullImmunityBuffs = FullImmunityBuffs,
    GetBleedDuration = GetBleedDuration,
    GetDruidMana = GetDruidMana,
    GetEnergyCost = GetEnergyCost,
    GetManaCost = GetManaCost,
    HaveValidTarget = HaveValidTarget,
    IMMUNE_HOLD_SECS = IMMUNE_HOLD_SECS,
    ImmuneHold = ImmuneHold,
    InCatForm = InCatForm,
    Known = Known,
    OpenWoundsActive = OpenWoundsActive,
    OpenerFacingBlocked = OpenerFacingBlocked,
    PlayerBuffSearch = PlayerBuffSearch,
    PowerShiftStatusText = PowerShiftStatusText,
    TargetBuffFromList = TargetBuffFromList,
    TargetHasDebuff = TargetHasDebuff,
    TargetTimeToDie = TargetTimeToDie,
    TTDAllows = TTDAllows,
    TTDDebugText = TTDDebugText,
    TTDReset = TTDReset,
    TTDSample = TTDSample,
    TryBuilder = TryBuilder,
    TryCast = TryCast,
    TryFaerieFire = TryFaerieFire,
    TryPowerShift = TryPowerShift,
    TryTigersFury = TryTigersFury,
    UnitXPBehind = UnitXPBehind,
    Warn = Warn,
}

--[ The rotation ]--

function SlashCat_DoRotation()
    local R = SlashCatRT
    if UnitIsDeadOrGhost("player") then
        return
    end

    -- form first: everything below assumes cat
    if not R.InCatForm() then
        if QCV.AutoForm and R.Known("Cat Form") then
            R.Debug("shifting into Cat Form")
            CastSpellByName("Cat Form")
        else
            R.Warn("Not in Cat Form")
        end
        return
    end

    -- target acquisition
    if not R.HaveValidTarget() then
        if QCV.AutoTarget then
            TargetNearestEnemy()
            -- the new mob may share the old one's name: never verify against it
            R.CancelBleedVerification("retargeted")
            R.TTDReset()
        end
        if not R.HaveValidTarget() then
            R.Warn("No attackable target")
            return
        end
    end

    local targetName = UnitName("target")
    R.TTDSample(targetName)

    if R.CastSettle.name == targetName and GetTime() - R.CastSettle.time < R.CAST_SETTLE_SECS then
        R.EnsureAttacking()
        R.Debug("waiting for " .. (R.CastSettle.spell or "cast") .. " state to settle")
        return
    end

    -- settle the previous press's bleed verification first, so a fresh lesson
    -- redirects this very press
    R.CheckPendingBleed(targetName)

    -- full immunity (Divine Shield, BoP, Ice Block...): don't waste energy into it
    if QCV.AutoImmune then
        local holding
        local immuneBuff = R.TargetBuffFromList(R.FullImmunityBuffs)
        if immuneBuff then
            holding = targetName .. " is immune (" .. immuneBuff .. ")"
        elseif R.ImmuneHold.name == targetName and GetTime() - R.ImmuneHold.time < R.IMMUNE_HOLD_SECS then
            holding = targetName .. " is immune to " .. (R.ImmuneHold.why or "physical")
        end
        if holding then
            -- a hold (even a wrong one) must never also turn the swings off
            if not R.PlayerBuffSearch("Prowl") then
                R.EnsureAttacking()
            end
            R.Warn(holding .. " - holding")
            return
        end
    end

    local bleedBlock = R.BleedBlockReason(targetName)

    local energy = UnitMana("player")
    local cp = GetComboPoints()
    local prowling = R.PlayerBuffSearch("Prowl")

    -- stealth opener (before anything that would break Prowl)
    if prowling then
        local canUsePositional = R.CanUsePositionalAttack(targetName)
        do
            local opener
            local reason = "stealth opener"
            if canUsePositional and R.Known("Ravage") and (QCV.UseShred or bleedBlock or QCV.NoBleeds) then
                -- Pounce's damage is all bleed: on bleed-immune targets open
                -- with Ravage's direct hit even outside behind-target mode
                opener = "Ravage"
                if bleedBlock and not QCV.UseShred then
                    reason = "stealth opener (bleed-immune: Ravage over Pounce)"
                end
            elseif canUsePositional and R.Known("Pounce") and not QCV.NoBleeds then
                opener = "Pounce"
            elseif QCV.UseRake and R.Known("Rake") and not bleedBlock and not QCV.NoBleeds then
                opener = "Rake"
            else
                opener = "Claw"
            end
            if R.Known(opener) then
                if energy >= R.GetEnergyCost(opener) then
                    local positional = (opener == "Ravage" or opener == "Pounce")
                    if positional then
                        R.ArmPositionalCast(opener, targetName)
                    end
                    if R.TryCast(opener, reason) then
                        -- A synchronous positional failure makes this press
                        -- fall through to a non-positional attack.
                        if not (positional and R.OpenerFacingBlocked(targetName)) then
                            return
                        end
                    end
                else
                    R.Debug("pooling energy for opener " .. opener .. " (" .. energy .. "/" .. R.GetEnergyCost(opener) .. ")")
                    return
                end
            end
        end
    end

    R.EnsureAttacking()

    local classification = UnitClassification("target")
    local hpRatio = 100
    if UnitHealthMax("target") > 0 then
        hpRatio = UnitHealth("target") / UnitHealthMax("target") * 100
    end
    local ttd = R.TargetTimeToDie()
    -- the HP% floor is only a proxy for "dying soon": once kill speed is
    -- actually measured, TTD decides alone (a training dummy at 20% with
    -- 239k HP left still outlives every bleed)
    local hpOK = (hpRatio >= QCV.BleedMinHP) or (classification == "worldboss") or (ttd ~= nil)
    -- each bleed is judged against its own duration: ranks are tuned per
    -- spell here, and Rip's tooltip can list a duration per combo point
    local ripDur = (not QCV.NoBleeds and QCV.UseRip and R.Known("Rip")) and R.GetBleedDuration("Rip", (cp > 0) and cp or 1) or nil
    local rakeDur = (not QCV.NoBleeds and QCV.UseRake and R.Known("Rake")) and R.GetBleedDuration("Rake") or nil
    local canRip = not QCV.NoBleeds and hpOK and not bleedBlock and R.TTDAllows(ttd, ripDur)
    local canRake = not QCV.NoBleeds and hpOK and not bleedBlock and R.TTDAllows(ttd, rakeDur)
    -- CP-dump gate: not even the quickest bleed in play would run its course
    local minDur = ripDur
    if rakeDur and (not minDur or rakeDur < minDur) then
        minDur = rakeDur
    end
    local bleedWorthIt = not QCV.NoBleeds and hpOK and R.TTDAllows(ttd, minDur)
    if QCV.NoBleeds then
        R.Debug("no-bleeds mode active")
    elseif bleedBlock then
        R.Debug("bleeds skipped: " .. bleedBlock)
    elseif not hpOK and (ripDur or rakeDur) then
        R.Debug(string.format("%s at %.0f%% HP (below %d%%) with no kill-speed data%s - saving bleeds", targetName, hpRatio, QCV.BleedMinHP, R.TTDDebugText(energy, cp)))
    elseif ttd and hpOK and ((ripDur and not canRip) or (rakeDur and not canRake)) then
        R.Debug(string.format("%s dies in ~%.0fs%s -%s%s", targetName, ttd, R.TTDDebugText(energy, cp),
            (ripDur and not canRip) and " Rip not worth it (needs ~" .. R.BleedCutoff(ripDur) .. "s)" or "",
            (rakeDur and not canRake) and " Rake not worth it (needs ~" .. R.BleedCutoff(rakeDur) .. "s)" or ""))
    end

    -- === Open Wounds mode: get Rake + low-CP Rip up, then Claw spam ===
    if R.OpenWoundsActive() then
        local freecast = R.PlayerBuffSearch("Clearcasting")

        if R.TryTigersFury(energy, cp) then
            return
        end
        if R.TryFaerieFire() then
            return
        end

        -- Rake first: Open Wounds Claws hit harder with the bleed up
        if QCV.UseRake and R.Known("Rake") and canRake
            and not R.TargetHasDebuff("Rake", true) then
            if freecast or energy >= R.GetEnergyCost("Rake") then
                if R.TryCast("Rake", "bleed missing (buffs Claw)") then
                    return
                end
            else
                R.Debug("pooling energy for Rake (" .. energy .. "/" .. R.GetEnergyCost("Rake") .. ")")
                R.TryPowerShift(energy)
                return
            end
        end

        -- Low-CP Rip: its presence buffs Claw, so don't wait for 5 CP
        if QCV.UseRip and R.Known("Rip") and canRip
            and cp >= QCV.RipMinCP
            and not R.TargetHasDebuff("Rip", true) then
            if freecast or energy >= R.GetEnergyCost("Rip") then
                if R.TryCast("Rip", cp .. " CP Rip (buffs Claw)") then
                    return
                end
            else
                R.Debug("pooling energy for Rip (" .. energy .. "/" .. R.GetEnergyCost("Rip") .. ")")
                R.TryPowerShift(energy)
                return
            end
        end

        -- Ferocious Bite: full CP by default, but on execute use tooltip math
        -- instead of a fixed mandate. If Bite's current-CP damage plus spare
        -- energy beats the builder path, dump early; if the tooltip math is
        -- unavailable, EarlyBiteWins preserves the old full-CP behavior.
        if QCV.UseBite and R.Known("Ferocious Bite") and cp > 0 then
            local ripSolid = (not QCV.UseRip) or (not R.Known("Rip")) or (not canRip) or R.TargetHasDebuff("Rip", true)
            local rakeSolid = (not QCV.UseRake) or (not R.Known("Rake")) or (not canRake) or R.TargetHasDebuff("Rake", true)
            local execute = not bleedWorthIt
            if (execute and R.EarlyBiteWins(targetName, cp, energy, freecast, ttd))
                or (cp >= QCV.FinisherCP and ripSolid and rakeSolid) then
                if freecast or energy >= R.GetEnergyCost("Ferocious Bite") then
                    if R.TryCast("Ferocious Bite", execute and "math-winning Bite on dying target" or cp .. " CP spare, bleeds active") then
                        return
                    end
                elseif energy < 80 then
                    R.Debug("pooling energy for Ferocious Bite (" .. energy .. "/" .. R.GetEnergyCost("Ferocious Bite") .. ")")
                    R.TryPowerShift(energy)
                    return
                end
            end
        end

        -- Builder spam: use Shred when the selected mode permits it.
        if R.TryBuilder(targetName, energy, freecast, "builder (bleeds active)", ttd) then
            return
        end
        R.TryPowerShift(energy)

        R.Debug("pooling energy (" .. energy .. "), " .. cp .. " CP")
        return
    end

    -- === Classic rotation: build to FinisherCP, Rip/Bite, maintain Rake ===

    -- 1) Faerie Fire (Feral): free armor debuff, if talented and missing
    if R.TryFaerieFire() then
        return
    end

    -- 2) Clearcasting proc: free builder, don't waste it on a finisher
    if cp < QCV.FinisherCP and R.PlayerBuffSearch("Clearcasting") then
        if R.TryBuilder(targetName, energy, true, "Clearcasting proc (free)", ttd) then
            return
        end
    end

    -- 3) Tiger's Fury: keep the damage buff rolling
    if R.TryTigersFury(energy, cp) then
        return
    end

    -- 4) Execute Bite: below max CP only when tooltip math beats the builder
    if cp > 0 and cp < QCV.FinisherCP and QCV.UseBite and R.Known("Ferocious Bite")
        and not bleedWorthIt and R.EarlyBiteWins(targetName, cp, energy, false, ttd) then
        if energy >= R.GetEnergyCost("Ferocious Bite") then
            if R.TryCast("Ferocious Bite", "math-winning Bite on dying target") then
                return
            end
        elseif energy < 80 then
            R.Debug("pooling energy for Ferocious Bite (" .. energy .. "/" .. R.GetEnergyCost("Ferocious Bite") .. ")")
            R.TryPowerShift(energy)
            return
        end
    end

    -- 5) Finishers at max combo points
    if cp >= QCV.FinisherCP then
        if QCV.UseRip and R.Known("Rip") and canRip
            and not R.TargetHasDebuff("Rip", true) then
            if energy >= R.GetEnergyCost("Rip") then
                if R.TryCast("Rip", cp .. " CP, no Rip on target") then
                    return
                end
            else
                R.Debug("pooling energy for Rip (" .. energy .. "/" .. R.GetEnergyCost("Rip") .. ")")
                R.TryPowerShift(energy)
                return
            end
        end
        if QCV.UseBite and R.Known("Ferocious Bite") then
            if energy >= R.GetEnergyCost("Ferocious Bite") then
                if R.TryCast("Ferocious Bite", cp .. " CP finisher") then
                    return
                end
            elseif energy < 80 then
                R.Debug("pooling energy for Ferocious Bite (" .. energy .. "/" .. R.GetEnergyCost("Ferocious Bite") .. ")")
                R.TryPowerShift(energy)
                return
            end
        end
        -- both finishers unavailable: fall through and dump energy if near cap
        if energy < 80 then
            R.Debug("at " .. cp .. " CP with no finisher available, pooling")
            R.TryPowerShift(energy)
            return
        end
    end

    -- 6) Rake: keep the bleed up
    if QCV.UseRake and R.Known("Rake") and canRake
        and not R.TargetHasDebuff("Rake", true)
        and energy >= R.GetEnergyCost("Rake") then
        if R.TryCast("Rake", "bleed missing") then
            return
        end
    end

    -- 7) Builder: Shred from behind when enabled, subject to its Clearcasting gate
    if R.TryBuilder(targetName, energy, false, "combo builder", ttd) then
        return
    end
    R.TryPowerShift(energy)

    R.Debug("pooling energy (" .. energy .. "), " .. cp .. " CP")
end

--[ Slash command ]--

local Toggles = {
    tf         = { "UseTigersFury", "Tiger's Fury weaving" },
    fff        = { "UseFaerieFire", "Faerie Fire (Feral) upkeep" },
    rip        = { "UseRip", "Rip finisher" },
    rake       = { "UseRake", "Rake bleed" },
    nobleeds   = { "NoBleeds", "no-bleeds mode" },
    bite       = { "UseBite", "Ferocious Bite finisher" },
    shred      = { "UseShred", "positional Shred and Ravage mode" },
    shredcc    = { "RequireClearcastingForShred", "Clearcasting requirement for Shred" },
    autotarget = { "AutoTarget", "auto-target nearest enemy" },
    autoattack = { "AutoAttack", "auto-start melee attack" },
    autoform   = { "AutoForm", "auto-shift into Cat Form" },
    immune     = { "AutoImmune", "auto-detect immunities and absorb shields" },
    verbose    = { "Verbose", "announce each cast" },
    debug      = { "DebugMode", "debug output" },
}

local function OnOff(v)
    return v and "|cff80ff80on|r" or "|cffff8080off|r"
end

local function PrintStatus()
    writeLine(SlashCatData.name .. " " .. SlashCatData.version .. " status:")
    writeLine("  Finisher at |cffffd200" .. QCV.FinisherCP .. "|r combo points ('/slashcat cp N')")
    writeLine("  Skip bleeds below |cffffd200" .. QCV.BleedMinHP .. "%|r target HP until kill speed is measured ('/slashcat bleedhp N')")
    writeLine("  Skip bleeds when target dies within |cffffd200" .. TTDCutoffText() .. "|r ('/slashcat bleedttd N||auto')")
    writeLine("  Open Wounds mode: |cffffd200" .. QCV.OWMode .. "|r -> " .. (OpenWoundsActive() and "|cff80ff80ACTIVE|r" or "|cffff8080inactive|r") .. ", talent rank " .. TalentRank("Open Wounds") .. " ('/slashcat ow')")
    writeLine("  Open Wounds Rip at |cffffd200" .. QCV.RipMinCP .. "+|r CP ('/slashcat ripcp N')")
    writeLine("  Power shifting: |cffffd200" .. PowerShiftStatusText() .. "|r ('/slashcat powershift off||normal||aggressive')")
    local immuneCount = 0
    for _ in pairs(QCV.BleedImmuneMobs) do
        immuneCount = immuneCount + 1
    end
    writeLine("  Learned bleed-immune mobs: |cffffd200" .. immuneCount .. "|r ('/slashcat immunelist', '/slashcat clearimmune')")
    for cmd, t in pairs(Toggles) do
        writeLine("  " .. cmd .. " = " .. OnOff(QCV[t[1]]) .. "  (" .. t[2] .. ")")
    end
    local known = {}
    for _, s in ipairs({ "Claw", "Rake", "Rip", "Ferocious Bite", "Shred", "Ravage", "Pounce",
        "Tiger's Fury", "Faerie Fire (Feral)", "Reshift" }) do
        if Known(s) then
            if s == "Reshift" then
                local cost = GetManaCost(s)
                table.insert(known, s .. " (" .. (cost and (cost .. " mana") or "mana cost unknown") .. ")")
            else
                table.insert(known, s .. " (" .. GetEnergyCost(s) .. " energy)")
            end
        end
    end
    writeLine("  Abilities: " .. table.concat(known, ", "))
    local tal = {}
    for _, t in ipairs(TalentWatchList) do
        if TalentRank(t) > 0 then
            table.insert(tal, t .. " " .. TalentRank(t))
        end
    end
    writeLine("  Talents: " .. (table.getn(tal) > 0 and table.concat(tal, ", ") or "none of interest"))
end

local function PrintHelp()
    writeLine(SlashCatData.name .. " " .. SlashCatData.version .. " - one-button feral cat DPS")
    writeLine("  |cffffd200/slashcat|r - cast the next-best cat ability (put this in a macro and spam it)")
    writeLine("  |cffffd200/slashcat menu|r - open the visual settings menu")
    writeLine("  |cffffd200/slashcat hud [on||off||reset]|r - control FrontBack's positioning HUD")
    writeLine("  |cffffd200/slashcat status|r - show configuration, known abilities and talents")
    writeLine("  |cffffd200/slashcat cp N|r - use finishers at N combo points (1-5)")
    writeLine("  |cffffd200/slashcat nobleeds|r - toggle Rip, Rake and Pounce off; uses Ravage when known")
    writeLine("  |cffffd200/slashcat bleedhp N|r - skip bleeds below N% target HP (until kill speed is measured)")
    writeLine("  |cffffd200/slashcat bleedttd N||auto|r - skip bleeds on targets dying within N seconds (auto = 75% of each bleed's own tooltip duration, 0 = off)")
    writeLine("  |cffffd200/slashcat ow [auto||on||off]|r - Open Wounds playstyle (bleeds buff Claw)")
    writeLine("  |cffffd200/slashcat ripcp N|r - CP needed for the early Rip in Open Wounds mode")
    writeLine("  |cffffd200/slashcat powershift off||normal||aggressive|r - control optional mana-powered shifting")
    writeLine("  |cffffd200/slashcat buffs|r - list your buffs and the target's debuffs by name")
    writeLine("  |cffffd200/slashcat immunelist|r - mobs learned as inherently bleed-immune")
    writeLine("  |cffffd200/slashcat forget <name>|r - remove one mob from the bleed-immune list")
    writeLine("  |cffffd200/slashcat clearimmune|r - forget all learned immunities")
    writeLine("  |cffffd200/slashcat reset|r - restore default settings")
    writeLine("  Toggles: |cffffd200/slashcat tf||fff||rip||rake||nobleeds||bite||shred||shredcc||autotarget||autoattack||autoform||immune||verbose||debug|r")
    if QCV.NoBleeds then
        writeLine("  Priority (no bleeds): opener > Faerie Fire > Tiger's Fury > execute Bite when tooltip math beats the builder > Bite at " .. QCV.FinisherCP .. " CP > builder")
    elseif OpenWoundsActive() then
        writeLine("  Priority (Open Wounds): opener > Tiger's Fury > Faerie Fire > Rake > Rip at " .. QCV.RipMinCP .. "+ CP > Bite at " .. QCV.FinisherCP .. " CP, or earlier on dying targets when tooltip math beats the builder > builder spam")
    else
        writeLine("  Priority (classic): opener > Faerie Fire > Tiger's Fury > execute Bite when tooltip math beats the builder > Rip/Bite at " .. QCV.FinisherCP .. " CP > Rake > builder")
    end
end

local function PrintUnitEffects()
    writeLine("Your buffs:")
    for i = 0, 31 do
        local buff = GetPlayerBuff(i, "HELPFUL")
        if buff < 0 then
            break
        end
        Scanner:SetOwner(WorldFrame, "ANCHOR_NONE")
        Scanner:ClearLines()
        Scanner:SetPlayerBuff(buff)
        local t = SlashCat_ScanningTooltipTextLeft1:GetText() or "?"
        local left = GetPlayerBuffTimeLeft(buff)
        writeLine("  " .. t .. (left and left > 0 and string.format(" (%.0fs)", left) or ""))
    end
    if UnitExists("target") then
        writeLine("Debuffs on " .. (UnitName("target") or "target") .. ":")
        for i = 1, 16 do
            if not UnitDebuff("target", i) then
                break
            end
            Scanner:SetOwner(WorldFrame, "ANCHOR_NONE")
            Scanner:ClearLines()
            Scanner:SetUnitDebuff("target", i)
            writeLine("  " .. (SlashCat_ScanningTooltipTextLeft1:GetText() or "?"))
        end
    end
end

function SlashCat_Command(msg)
    msg = string.lower(msg or "")
    local _, _, cmd, rest = string.find(msg, "^(%w+)%s*(.*)$")

    if not cmd or cmd == "" then
        SlashCat_DoRotation()
        return
    end

    if cmd == "help" then
        PrintHelp()
    elseif cmd == "status" or cmd == "cfg" then
        PrintStatus()
    elseif cmd == "menu" or cmd == "config" or cmd == "options" then
        if SlashCat_ToggleOptions then
            SlashCat_ToggleOptions()
        else
            writeLine("visual settings unavailable - reload the UI")
        end
    elseif cmd == "hud" then
        if FrontBackAPI and FrontBack_Command then
            FrontBack_Command(rest)
        else
            writeLine("FrontBack is not installed; install it to use the positioning HUD")
        end
    elseif cmd == "buffs" then
        PrintUnitEffects()
    elseif cmd == "reset" then
        for k in pairs(DQCV) do
            QCV[k] = DQCV[k]
        end
        writeLine("settings restored to defaults")
    elseif cmd == "cp" then
        local n = tonumber(rest)
        if n and n >= 1 and n <= 5 then
            QCV.FinisherCP = n
            writeLine("finishers now used at " .. n .. " combo points")
        else
            writeLine("usage: /slashcat cp <1-5>")
        end
    elseif cmd == "bleedhp" then
        local n = tonumber(rest)
        if n and n >= 0 and n <= 100 then
            QCV.BleedMinHP = n
            writeLine("bleeds skipped below " .. n .. "% target HP")
        else
            writeLine("usage: /slashcat bleedhp <0-100>")
        end
    elseif cmd == "bleedttd" or cmd == "ttd" then
        if rest == "auto" then
            QCV.BleedMinTTD = "auto"
            writeLine("bleed time-to-die cutoff: " .. TTDCutoffText())
        else
            local n = tonumber(rest)
            if n and n >= 0 and n <= 60 then
                QCV.BleedMinTTD = n
                if n == 0 then
                    writeLine("time-to-die bleed skip disabled")
                else
                    writeLine("bleeds skipped on targets estimated to die within " .. n .. "s")
                end
            else
                writeLine("usage: /slashcat bleedttd <0-60||auto> (0 = off, auto = from Rip's tooltip)")
            end
        end
    elseif cmd == "ow" then
        if rest == "auto" or rest == "on" or rest == "off" then
            QCV.OWMode = rest
        else
            QCV.OWMode = (QCV.OWMode == "auto" and "on") or (QCV.OWMode == "on" and "off") or "auto"
        end
        writeLine("Open Wounds mode set to '" .. QCV.OWMode .. "' -> " .. (OpenWoundsActive() and "|cff80ff80ACTIVE|r" or "|cffff8080inactive|r") .. " (talent rank " .. TalentRank("Open Wounds") .. ")")
    elseif cmd == "ripcp" then
        local n = tonumber(rest)
        if n and n >= 1 and n <= 5 then
            QCV.RipMinCP = n
            writeLine("Open Wounds mode: Rip applied at " .. n .. "+ combo points")
        else
            writeLine("usage: /slashcat ripcp <1-5>")
        end
    elseif cmd == "powershift" or cmd == "ps" then
        if rest == "off" or rest == "normal" or rest == "aggressive" then
            QCV.PowerShiftMode = rest
            writeLine("power shifting: " .. PowerShiftStatusText())
        else
            writeLine("usage: /slashcat powershift off||normal||aggressive (current: " .. PowerShiftStatusText() .. ")")
        end
    elseif cmd == "immunelist" then
        local names = {}
        for name in pairs(QCV.BleedImmuneMobs) do
            table.insert(names, name)
        end
        table.sort(names)
        writeLine("learned bleed-immune mobs (" .. table.getn(names) .. "): " .. (table.getn(names) > 0 and table.concat(names, ", ") or "none"))
        local fff = {}
        for name in pairs(FFFImmuneMobs) do
            table.insert(fff, name)
        end
        table.sort(fff)
        writeLine("Faerie Fire-immune this session (" .. table.getn(fff) .. "): " .. (table.getn(fff) > 0 and table.concat(fff, ", ") or "none"))
    elseif cmd == "forget" then
        if rest == "" then
            writeLine("usage: /slashcat forget <mob name>  (see /slashcat immunelist)")
        else
            local removed
            for name in pairs(QCV.BleedImmuneMobs) do
                if string.lower(name) == rest then
                    removed = name
                    break
                end
            end
            if not removed then
                for name in pairs(FFFImmuneMobs) do
                    if string.lower(name) == rest then
                        removed = name
                        break
                    end
                end
            end
            if removed then
                QCV.BleedImmuneMobs[removed] = nil
                SilentBleedStrikes[removed] = nil
                FFFImmuneMobs[removed] = nil
                FFFStrikes[removed] = nil
                writeLine("'" .. removed .. "' forgotten (bleed and Faerie Fire lessons cleared)")
            else
                writeLine("no learned mob named '" .. rest .. "' - see /slashcat immunelist")
            end
        end
    elseif cmd == "clearimmune" then
        QCV.BleedImmuneMobs = {}
        FFFImmuneMobs = {}
        SilentBleedStrikes = {}
        FFFStrikes = {}
        FFFHold.name = nil
        FFFTry.name = nil
        FFFTry.count = 0
        writeLine("learned immunities cleared")
    elseif Toggles[cmd] then
        local varName, desc = Toggles[cmd][1], Toggles[cmd][2]
        QCV[varName] = not QCV[varName]
        writeLine(desc .. " is now " .. OnOff(QCV[varName]))
        CostCache = {}
    else
        writeLine("unknown command '" .. cmd .. "' - try /slashcat help")
    end
end

--[ Initialisation ]--

local function Initialise()
    local _, class = UnitClass("player")
    if class ~= "DRUID" then
        writeLine(SlashCatData.name .. " " .. SlashCatData.version .. " only supports Druids. Not loaded.")
        return
    end
    IsDruid = true

    if type(SlashCatVariables) ~= "table" then
        SlashCatVariables = {}
    end
    QCV = SlashCatVariables
    for k in pairs(DQCV) do
        if QCV[k] == nil then
            QCV[k] = DQCV[k]
        end
    end
    for _, key in ipairs({ "UseTigersFury", "UseFaerieFire", "UseRip", "UseRake",
        "NoBleeds", "UseBite", "UseShred", "RequireClearcastingForShred",
        "AutoTarget", "AutoAttack", "AutoForm",
        "Verbose", "DebugMode", "AutoImmune" }) do
        QCV[key] = (QCV[key] == true)
    end
    local function ClampInteger(key, low, high)
        local value = tonumber(QCV[key])
        if not value or value ~= value then
            value = DQCV[key]
        end
        QCV[key] = math.max(low, math.min(high, math.floor(value)))
    end
    ClampInteger("FinisherCP", 1, 5)
    ClampInteger("BleedMinHP", 0, 100)
    ClampInteger("TFRefresh", 0, 10)
    ClampInteger("RipMinCP", 1, 5)
    if QCV.BleedMinTTD ~= "auto" then
        local ttd = tonumber(QCV.BleedMinTTD)
        QCV.BleedMinTTD = ttd and math.max(0, math.min(60, math.floor(ttd))) or "auto"
    end
    if QCV.OWMode ~= "auto" and QCV.OWMode ~= "on" and QCV.OWMode ~= "off" then
        QCV.OWMode = DQCV.OWMode
    end
    if QCV.PowerShiftMode ~= "normal" and QCV.PowerShiftMode ~= "aggressive" then
        QCV.PowerShiftMode = "off"
    end
    -- learned data lives outside DQCV so '/slashcat reset' keeps it
    if type(QCV.BleedImmuneMobs) ~= "table" then
        QCV.BleedImmuneMobs = {}
    end
    -- v1.4.1 briefly shipped a fixed 8s default before the cutoff was rank-aware
    if QCV.BleedMinTTD == 8 and not QCV.TTDMigrated then
        QCV.BleedMinTTD = "auto"
    end
    QCV.TTDMigrated = true

    ScanSpellbook()
    ScanTalents()
    SlashCmdList["SLASHCAT"] = SlashCat_Command
    SLASH_SLASHCAT1 = "/slashcat"

    writeLine(SlashCatData.name .. " " .. SlashCatData.version .. " loaded. Macro '/slashcat' to DPS, '/slashcat help' for options.")
end

local EventFrame = CreateFrame("Frame", "SlashCatEventFrame")
EventFrame:RegisterEvent("VARIABLES_LOADED")
EventFrame:RegisterEvent("PLAYER_ENTERING_WORLD")
EventFrame:RegisterEvent("LEARNED_SPELL_IN_TAB")
EventFrame:RegisterEvent("CHARACTER_POINTS_CHANGED")
EventFrame:SetScript("OnEvent", function()
    if event == "VARIABLES_LOADED" then
        Initialise()
        if IsDruid then
            this:RegisterEvent("CHAT_MSG_SPELL_SELF_DAMAGE")
            this:RegisterEvent("CHAT_MSG_SPELL_PERIODIC_CREATURE_DAMAGE")
            this:RegisterEvent("CHAT_MSG_SPELL_PERIODIC_HOSTILEPLAYER_DAMAGE")
            this:RegisterEvent("CHAT_MSG_COMBAT_SELF_MISSES")
            -- non-damage spell immunes (Faerie Fire) arrive here, not on SELF_DAMAGE
            this:RegisterEvent("CHAT_MSG_SPELL_FAILED_LOCALPLAYER")
            this:RegisterEvent("SPELLCAST_STOP")
            this:RegisterEvent("SPELLCAST_FAILED")
            this:RegisterEvent("SPELLCAST_INTERRUPTED")
            this:RegisterEvent("PLAYER_TARGET_CHANGED")
            -- positional opener failures ("must be behind") arrive here
            this:RegisterEvent("UI_ERROR_MESSAGE")
        end
    elseif not IsDruid then
        return
    elseif event == "PLAYER_ENTERING_WORLD" or event == "LEARNED_SPELL_IN_TAB" then
        ScanSpellbook()
        ScanTalents()
    elseif event == "CHARACTER_POINTS_CHANGED" then
        ScanTalents()
    elseif event == "SPELLCAST_STOP" then
        PromoteBleedCandidate()
        -- a positional cast that really fired proves we're behind (failed ones
        -- never fire this event): retire the stale facing lesson. Guarded to
        -- expired lessons only, so a fresh fail can't be wiped by its own press
        if LastOpener.spell and GetTime() - LastOpener.time < 0.5
            and OpenerBlocked.name == LastOpener.target
            and not OpenerFacingBlocked(LastOpener.target) then
            ClearFacingBlock()
        end
    elseif event == "SPELLCAST_FAILED" or event == "SPELLCAST_INTERRUPTED" then
        if BleedCandidate.spell == "Faerie Fire (Feral)" then
            -- rejected cast (shield, LoS, range): back off instead of retrying
            -- every press, but never count it toward permanent immunity
            FFFTry.name = nil
            FFFTry.count = 0
            if BleedCandidate.target then
                FFFHold.name = BleedCandidate.target
                FFFHold.time = GetTime()
                Debug("Faerie Fire cast rejected on " .. BleedCandidate.target .. " - pausing it " .. FFF_HOLD_SECS .. "s")
            end
        end
        BleedCandidate.spell = nil
    elseif event == "PLAYER_TARGET_CHANGED" then
        CancelBleedVerification("target changed")
        TTDReset()
    elseif event == "UI_ERROR_MESSAGE" then
        HandleUIError(arg1)
    elseif string.find(event, "CHAT_MSG_", 1, true) then
        ParseCombatMessage(arg1)
    end
end)
