local addonName = ...
local BBB = _G.BBB or {}
_G.BBB = BBB

BBB.RecommendSlot = 0
BBB.RecommendSkill = nil
BBB.RecommendUnit = nil
BBB.PendingRebuild = false
BBB.BindingBuilt = false

local BASE_SLOT = 26
local MATRIX_UNITS = 25
local MATRIX_SKILLS = 4
local TOTAL_SLOTS = 192
local UPDATE_INTERVAL = 0.07

local SPELL_IDS = {
  SHIELD = 17, -- 真言术：盾
  PENANCE = 47540, -- 苦修（友方）
  FLASH = 2061, -- 快速治疗
  MENDING = 33076, -- 愈合祷言
  WEAKENED_SOUL = 6788,
  GCD = 61304,
}

local SPELLS = {
  SHIELD = GetSpellInfo(SPELL_IDS.SHIELD),
  PENANCE = GetSpellInfo(SPELL_IDS.PENANCE),
  FLASH = GetSpellInfo(SPELL_IDS.FLASH),
  MENDING = GetSpellInfo(SPELL_IDS.MENDING),
}

local SKILL_ORDER = {
  { key = "SHIELD", index = 1 },
  { key = "PENANCE", index = 2 },
  { key = "FLASH", index = 3 },
  { key = "MENDING", index = 4 },
}

local DEFAULT_DB = {
  enabled = true,
  burst = true,
  healThreshold = 90,
  preferHoverTarget = false,
}

local function InitDB()
  BBB_DB = BBB_DB or {}
  for k, v in pairs(DEFAULT_DB) do
    if BBB_DB[k] == nil then
      BBB_DB[k] = v
    end
  end
end

local function Clamp(value, minValue, maxValue)
  if value < minValue then
    return minValue
  end
  if value > maxValue then
    return maxValue
  end
  return value
end

local function BuildKeyPool()
  local baseKeys = {
    "1", "2", "3", "4", "5", "6", "7", "8", "9", "0", "-", "=",
    "F1", "F2", "F3", "F4", "F5", "F6", "F7", "F8", "F9", "F10", "F11", "F12",
  }
  local modifiers = {
    "",
    "SHIFT-",
    "CTRL-",
    "ALT-",
    "CTRL-SHIFT-",
    "ALT-SHIFT-",
    "CTRL-ALT-",
    "CTRL-ALT-SHIFT-",
  }

  local keys = {}
  for _, mod in ipairs(modifiers) do
    for _, key in ipairs(baseKeys) do
      table.insert(keys, mod .. key)
    end
  end
  return keys
end

local function SlotToButtonName(slot)
  return "BBB_SlotButton" .. slot
end

local function IsGCDActive()
  local startTime, duration = GetSpellCooldown(SPELL_IDS.GCD)
  if not startTime or startTime == 0 then
    return false
  end
  if duration and duration > 0 then
    return (startTime + duration - GetTime()) > 0
  end
  return false
end

local function IsSpellReady(spellName, spellId)
  if not spellName then
    return false
  end
  if spellId and not IsPlayerSpell(spellId) then
    return false
  end
  local usable = IsUsableSpell(spellName)
  if not usable then
    return false
  end
  if IsGCDActive() then
    return false
  end
  local startTime, duration = GetSpellCooldown(spellName)
  if startTime and duration and startTime > 0 and duration > 0 then
    return (startTime + duration - GetTime()) <= 0
  end
  return true
end

local function IsDisciplinePriest()
  local _, class = UnitClass("player")
  if class ~= "PRIEST" then
    return false
  end
  local tree = GetPrimaryTalentTree()
  return tree == 1
end

local function UnitHealthPercent(unit)
  local hp = UnitHealth(unit)
  local maxHp = UnitHealthMax(unit)
  if not maxHp or maxHp == 0 then
    return 0
  end
  return (hp / maxHp) * 100
end

local function UnitInRange(spellName, unit)
  if unit == "player" then
    return true
  end
  if not spellName then
    return false
  end
  return IsSpellInRange(spellName, unit) == 1
end

local function HasWeakenedSoul(unit)
  local name = GetSpellInfo(SPELL_IDS.WEAKENED_SOUL)
  if not name then
    return false
  end
  return UnitDebuff(unit, name) ~= nil
end

local function ResolveUnitToRaidIndex(unit)
  if not unit or not UnitExists(unit) then
    return nil
  end
  for i = 1, MATRIX_UNITS do
    local raidUnit = "raid" .. i
    if UnitExists(raidUnit) and UnitIsUnit(unit, raidUnit) then
      return i
    end
  end
  return nil
end

local function EvaluateUnitScore(unit, hpPercent)
  local missing = 100 - hpPercent
  local score = missing
  if hpPercent < 40 then
    score = score + 25
  end
  if hpPercent < 25 then
    score = score + 40
  end
  if UnitGroupRolesAssigned(unit) == "TANK" then
    score = score + 8
  end
  return score
end

local function FindBestUnit(threshold)
  local bestScore = -1
  local bestUnit = nil
  local bestIndex = nil
  local bestHp = nil

  for i = 1, MATRIX_UNITS do
    local unit = "raid" .. i
    if UnitExists(unit) and UnitIsConnected(unit) and not UnitIsDeadOrGhost(unit) then
      if UnitIsFriend("player", unit) then
        local hpPercent = UnitHealthPercent(unit)
        if UnitInRange(SPELLS.FLASH, unit) then
          local score = EvaluateUnitScore(unit, hpPercent)
          if score > bestScore then
            bestScore = score
            bestUnit = unit
            bestIndex = i
            bestHp = hpPercent
          end
        end
      end
    end
  end

  if bestHp and bestHp < threshold then
    return bestUnit, bestIndex, bestHp
  end

  return nil, nil, nil
end

local function PreferUnitFromMouseoverTarget(threshold)
  if not BBB_DB.preferHoverTarget then
    return nil, nil, nil
  end

  local function CheckUnit(unit)
    if not unit or not UnitExists(unit) then
      return nil
    end
    if not UnitIsFriend("player", unit) then
      return nil
    end
    if UnitIsDeadOrGhost(unit) or not UnitIsConnected(unit) then
      return nil
    end
    local hpPercent = UnitHealthPercent(unit)
    if hpPercent >= threshold then
      return nil
    end
    if not UnitInRange(SPELLS.FLASH, unit) then
      return nil
    end
    local raidIndex = ResolveUnitToRaidIndex(unit)
    if raidIndex then
      return unit, raidIndex, hpPercent
    end
    return nil
  end

  local unit, index, hp = CheckUnit("mouseover")
  if unit then
    return unit, index, hp
  end
  return CheckUnit("target")
end

local function SelectSkill(unit, hpPercent)
  local allowBurst = BBB_DB.burst ~= false
  if hpPercent < 25 then
    if allowBurst and IsSpellReady(SPELLS.PENANCE, SPELL_IDS.PENANCE) and UnitInRange(SPELLS.PENANCE, unit) then
      return "PENANCE", 2
    end
    if IsSpellReady(SPELLS.FLASH, SPELL_IDS.FLASH) and UnitInRange(SPELLS.FLASH, unit) then
      return "FLASH", 3
    end
    if IsSpellReady(SPELLS.SHIELD, SPELL_IDS.SHIELD) and UnitInRange(SPELLS.SHIELD, unit) and not HasWeakenedSoul(unit) then
      return "SHIELD", 1
    end
  else
    if IsSpellReady(SPELLS.SHIELD, SPELL_IDS.SHIELD) and UnitInRange(SPELLS.SHIELD, unit) and not HasWeakenedSoul(unit) then
      return "SHIELD", 1
    end
    if IsSpellReady(SPELLS.MENDING, SPELL_IDS.MENDING) and UnitInRange(SPELLS.MENDING, unit) then
      return "MENDING", 4
    end
    if allowBurst and IsSpellReady(SPELLS.PENANCE, SPELL_IDS.PENANCE) and UnitInRange(SPELLS.PENANCE, unit) then
      return "PENANCE", 2
    end
    if IsSpellReady(SPELLS.FLASH, SPELL_IDS.FLASH) and UnitInRange(SPELLS.FLASH, unit) then
      return "FLASH", 3
    end
  end
  return nil, nil
end

local function BuildSlotFor(unitIndex, skillIndex)
  return BASE_SLOT + (skillIndex - 1) * MATRIX_UNITS + unitIndex
end

local function UpdateRecommendation()
  if not BBB_DB.enabled then
    BBB.RecommendSlot = 0
    BBB.RecommendSkill = nil
    BBB.RecommendUnit = nil
    return
  end

  if not IsDisciplinePriest() then
    BBB.RecommendSlot = 0
    BBB.RecommendSkill = nil
    BBB.RecommendUnit = nil
    return
  end

  if UnitCastingInfo("player") or UnitChannelInfo("player") then
    BBB.RecommendSlot = 0
    BBB.RecommendSkill = nil
    BBB.RecommendUnit = nil
    return
  end

  local threshold = Clamp(BBB_DB.healThreshold or DEFAULT_DB.healThreshold, 10, 100)

  if not UnitInRaid("player") then
    BBB.RecommendSlot = 0
    BBB.RecommendSkill = nil
    BBB.RecommendUnit = nil
    return
  end

  local unit, unitIndex, hpPercent = PreferUnitFromMouseoverTarget(threshold)
  if not unit then
    unit, unitIndex, hpPercent = FindBestUnit(threshold)
  end

  if not unit or not unitIndex then
    BBB.RecommendSlot = 0
    BBB.RecommendSkill = nil
    BBB.RecommendUnit = nil
    return
  end

  local skillKey, skillIndex = SelectSkill(unit, hpPercent)
  if not skillKey or not skillIndex then
    BBB.RecommendSlot = 0
    BBB.RecommendSkill = nil
    BBB.RecommendUnit = nil
    return
  end

  local slot = BuildSlotFor(unitIndex, skillIndex)
  BBB.RecommendSlot = slot
  BBB.RecommendSkill = skillKey
  BBB.RecommendUnit = unit
end

local function UpdateDisplay(frame)
  if not frame or not frame.text then
    return
  end
  if BBB.RecommendSlot == 0 then
    frame.text:SetText("BBB Recommend: 0")
  else
    frame.text:SetText(string.format("BBB Recommend: %d (%s %s)", BBB.RecommendSlot, BBB.RecommendSkill or "", BBB.RecommendUnit or ""))
  end
end

local function ConfigureMatrixButtons(buttons)
  for _, button in pairs(buttons) do
    button:SetAttribute("type", nil)
    button:SetAttribute("spell", nil)
    button:SetAttribute("unit", nil)
  end

  for _, skill in ipairs(SKILL_ORDER) do
    local spellName = SPELLS[skill.key]
    if spellName then
      for unitIndex = 1, MATRIX_UNITS do
        local slot = BuildSlotFor(unitIndex, skill.index)
        local button = buttons[slot]
        if button then
          button:SetAttribute("type", "spell")
          button:SetAttribute("spell", spellName)
          button:SetAttribute("unit", "raid" .. unitIndex)
        end
      end
    end
  end
end

local function CreateButtons()
  local buttons = BBB.Buttons or {}
  for slot = 1, TOTAL_SLOTS do
    if not buttons[slot] then
      local name = SlotToButtonName(slot)
      local button = CreateFrame("Button", name, UIParent, "SecureActionButtonTemplate")
      button:Hide()
      buttons[slot] = button
    end
  end
  BBB.Buttons = buttons
  return buttons
end

local function BuildBindings()
  if InCombatLockdown() then
    BBB.PendingRebuild = true
    return
  end

  local buttons = CreateButtons()
  ConfigureMatrixButtons(buttons)

  local keys = BuildKeyPool()
  for slot = 1, TOTAL_SLOTS do
    local key = keys[slot]
    if key then
      SetBindingClick(key, SlotToButtonName(slot))
    end
  end

  SaveBindings(GetCurrentBindingSet())
  BBB.BindingBuilt = true
  BBB.PendingRebuild = false
end

local function MarkBindingRebuild()
  BBB.PendingRebuild = true
end

local function TryRebuildBindings()
  if BBB.PendingRebuild and not InCombatLockdown() then
    BuildBindings()
  end
end

local frame = CreateFrame("Frame")
local elapsed = 0
local display = CreateFrame("Frame", nil, UIParent)
display:SetSize(240, 20)
display:SetPoint("CENTER", UIParent, "CENTER", 0, 200)
display.text = display:CreateFontString(nil, "OVERLAY", "GameFontNormal")
display.text:SetAllPoints()

frame:SetScript("OnEvent", function(_, event)
  if event == "PLAYER_LOGIN" then
    InitDB()
    C_Timer.After(1, function()
      BuildBindings()
    end)
  elseif event == "PLAYER_REGEN_ENABLED" then
    TryRebuildBindings()
  elseif event == "PLAYER_TALENT_UPDATE" or event == "ACTIVE_TALENT_GROUP_CHANGED" or event == "PLAYER_LEVEL_UP" then
    MarkBindingRebuild()
    TryRebuildBindings()
  end
end)

frame:RegisterEvent("PLAYER_LOGIN")
frame:RegisterEvent("PLAYER_REGEN_ENABLED")
frame:RegisterEvent("PLAYER_TALENT_UPDATE")
frame:RegisterEvent("ACTIVE_TALENT_GROUP_CHANGED")
frame:RegisterEvent("PLAYER_LEVEL_UP")

frame:SetScript("OnUpdate", function(_, delta)
  elapsed = elapsed + delta
  if elapsed >= UPDATE_INTERVAL then
    elapsed = 0
    UpdateRecommendation()
    UpdateDisplay(display)
  end
end)

BBB.BuildBindings = BuildBindings
BBB.UpdateRecommendation = UpdateRecommendation
