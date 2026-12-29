-- Copyright (C) 2026 ForeverAuras. Part of ForeverAuras, licensed under the GNU GPL v2 (see LICENSE).
if not WeakAuras.IsLibsOK() then return end
local L = WeakAuras.L
local _, OptionsPrivate = ...
local Editor = {}
OptionsPrivate.AuraEditor = Editor

local auraTypes = {
  HELPFUL = L["Buff"], HARMFUL = L["Debuff"], BOTH = L["Buff or Debuff"],
  Buff = L["Blizzard: Buff"], Debuff = L["Blizzard: Debuff"], Dispel = L["Blizzard: Dispellable"],
}
local classificationFilters = {Buff = "HELPFUL", Debuff = "HARMFUL", Dispel = "HARMFUL"}

function Editor.Mode(trigger)
  if trigger.auraTracking == "native" or trigger.auraTracking == "readable" then return trigger.auraTracking end
  return trigger.type == "secretAura" and "native" or "readable"
end

function Editor.Resolve(data, triggernum)
  local trigger = data.triggers[triggernum].trigger
  if trigger.type ~= "aura2" and trigger.type ~= "secretAura" then return end
  local mode = Editor.Mode(trigger)
  local native = mode == "native"
  local wanted = native and "secretAura" or "aura2"
  if wanted == trigger.type then return end
  if native then
    trigger.auraReadableSettings = {
      onlyMaw = trigger.onlyMaw, automaticWidth = data.automaticWidth, debuffType = trigger.debuffType,
    }
    if trigger.debuffType == "BOTH" then trigger.debuffType = "HELPFUL" end
    trigger.secretUseSpellIDs = trigger.useExactSpellId or false
    trigger.type = wanted
    OptionsPrivate.Private.BlizzardAuraDisplay.Migrate(data)
  else
    local previous = trigger.auraReadableSettings
    trigger.useExactSpellId = OptionsPrivate.Private.BlizzardAuraDisplay.UsesSpellIDs(trigger)
    if previous then
      trigger.onlyMaw = previous.onlyMaw
      data.automaticWidth = previous.automaticWidth
      if previous.debuffType == "BOTH" then trigger.debuffType = "BOTH" end
    end
    trigger.type = wanted
    trigger.auraReadableSettings = nil
  end
  OptionsPrivate.QueueOptionsRefresh(data.id)
end

function OptionsPrivate.SaveAuraTrigger(data, triggernum, editedFilter)
  Editor.Resolve(data, triggernum)
  local trigger = data.triggers[triggernum].trigger
  if trigger.type == "secretAura" then
    OptionsPrivate.Private.BlizzardAuraDisplay.InitializeGroupMatchOptions(data, trigger)
  end
  if editedFilter then
    OptionsPrivate.Private.AddSharedRowUpdate(data, editedFilter)
  else
    WeakAuras.Add(data)
  end
end

local hoverControl = {
  toggle = "ForeverAurasHoverCheckBox",
  select = "ForeverAurasHoverDropdown",
  input = "ForeverAurasHoverEditBox",
}
local function ReadOnly() end
local function Lock(option, reason)
  option.disabled, option.desc, option.set = true, reason, ReadOnly
  option.dialogControl = hoverControl[option.type]
  return option
end

function Editor.AddOptions(options, data, triggernum)
  local trigger = data.triggers[triggernum].trigger
  local native = trigger.type == "secretAura"
  local function Save() OptionsPrivate.SaveAuraTrigger(data, triggernum); OptionsPrivate.QueueOptionsRefresh(data.id) end
  if native then
    options.help.fontSize = "small"
  else
    options.auraCapabilities = {
      type = "description", order = 1.3, width = "full", fontSize = "small",
      name = L["Legacy Auras rarely function in combat as most are Blizzard-controlled."],
    }
  end
  local auraType = options.debuffType
  auraType.values = native and {HELPFUL = L["Buff"], HARMFUL = L["Debuff"]} or {HELPFUL = L["Buff"], HARMFUL = L["Debuff"], BOTH = L["Buff or Debuff"]}
  auraType.sorting = native and {"HELPFUL", "HARMFUL"} or {"HELPFUL", "HARMFUL", "BOTH"}
  auraType.get = function() return trigger.debuffType end
  auraType.set = function(_, value)
    if not auraType.values[value] then return end
    trigger.processedAuraType = "any"
    trigger.debuffType = value
    if trigger.sortMethod == "UnitFrameDebuff" then trigger.sortMethod = "Default" end
    Save()
  end
  if native then
    local display = OptionsPrivate.Private.BlizzardAuraDisplay
    -- Seconds as typed, accepting a decimal comma ("1,5") as many locales write it.
    local function Seconds(value)
      return type(value) == "string" and (value:gsub(",", ".")) or value
    end
    -- Total Duration takes several lengths too: there only a comma right before
    -- a digit is a decimal comma ("10, 20" are two).
    local function Lengths(value)
      return type(value) == "string" and (value:gsub(",(%d)", ".%1")) or value
    end
    -- Remaining Time heads the Aura Filters section, as it heads Legacy's
    -- Active Aura Filters; like Legacy, only with Show On: Aura(s) Found.
    -- Show On: Aura(s) Gained shows an aura only while new, through its own
    -- fade. Remaining Time draws an icon outside the faded button, so it is
    -- hidden (and cleared) with Gained. The other two filters stay.
    local function Gained() return display.RawShowOn(trigger) == "showOnActive" and trigger.secretGained == true end
    local function RemainingHidden() return display.RawShowOn(trigger) ~= "showOnActive" or Gained() end
    options.useRem = {type = "toggle", name = L["Remaining Time"], order = 10.01, width = WeakAuras.normalWidth,
      hidden = RemainingHidden,
      get = function() return trigger.secretUseRem or false end,
      set = function(_, value)
        trigger.secretUseRem = value or nil
        -- Start from "less than 5 seconds", the usual "about to run out" check.
        if value and trigger.secretRemOperator == nil then trigger.secretRemOperator = "<" end
        if value and tonumber(trigger.secretRem) == nil then trigger.secretRem = "5" end
        Save()
      end}
    options.remOperator = {type = "select", name = L["Operator"], order = 10.02, width = WeakAuras.halfWidth,
      values = display.remOperators, sorting = {"<", "<=", ">", ">="},
      hidden = function() return RemainingHidden() or not trigger.secretUseRem end,
      get = function() return trigger.secretRemOperator or "<" end,
      set = function(_, value) trigger.secretRemOperator = value; Save() end}
    options.rem = {type = "input", name = L["Remaining Time"], order = 10.03, width = WeakAuras.halfWidth,
      hidden = function() return RemainingHidden() or not trigger.secretUseRem end,
      validate = function(_, value)
        local seconds = tonumber(Seconds(value))
        if not seconds or seconds < 0 or seconds ~= seconds or seconds == math.huge then return L["Enter a number of seconds, 0 or more."] end
        return true
      end,
      get = function() return trigger.secretRem and tostring(trigger.secretRem) or "" end,
      set = function(_, value) trigger.secretRem = Seconds(value); Save() end}
    options.useRemSpace = {type = "description", name = "", order = 10.04, width = WeakAuras.normalWidth,
      hidden = function() return RemainingHidden() or trigger.secretUseRem end}
    local function ValidSeconds(value)
      local seconds = tonumber(Lengths(value))
      if seconds == 0 and (trigger.debuffType == "HARMFUL" or trigger.debuffType == "HELPFUL")
        and (trigger.secretTotalOperator or "=") == "=" then return true end
      -- "=" and "~=" also take several lengths and a span.
      local op = trigger.secretTotalOperator or "="
      if (op == "=" or op == "~=") and display.ParseLengths(value) then return true end
      if not seconds or seconds <= 0 or seconds ~= seconds or seconds == math.huge then return L["Enter a number of seconds above 0."] end
      return true
    end
    -- Total Duration: a standard filter on the aura's full duration, laid out
    -- like Remaining Time. "<=" is Blizzard's own candidate filter and works
    -- everywhere; "=" and ">=" are drawn by a clip (Icons on screen). "=" also
    -- replaces every learned or described duration (glows).
    options.useTotal = {type = "toggle", name = L["Total Duration"], order = 10.05, width = WeakAuras.normalWidth,
      descStyle = "none",
      get = function() return trigger.secretUseTotal or false end,
      set = function(_, value)
        trigger.secretUseTotal = value or nil
        if value and trigger.secretTotalOperator == nil then trigger.secretTotalOperator = "=" end
        Save()
      end}
    options.totalOperator = {type = "select", name = L["Operator"], order = 10.06, width = WeakAuras.halfWidth,
      descStyle = "none",
      values = display.totalOperators, sorting = {"=", "~=", "<=", ">="},
      hidden = function() return not trigger.secretUseTotal end,
      get = function() return trigger.secretTotalOperator or "=" end,
      set = function(_, value) trigger.secretTotalOperator = value; Save() end}
    options.total = {type = "input", name = L["Total Duration"], order = 10.07, width = WeakAuras.halfWidth,
      descStyle = "none",
      hidden = function() return not trigger.secretUseTotal end,
      validate = function(_, value) return ValidSeconds(value) end,
      get = function() return trigger.secretTotal and tostring(trigger.secretTotal) or "" end,
      set = function(_, value) trigger.secretTotal = Lengths(value); Save() end}
    options.useTotalSpace = {type = "description", name = "", order = 10.08, width = WeakAuras.normalWidth,
      hidden = function() return trigger.secretUseTotal end}
    -- Stack Count: laid out like Total Duration. Blizzard has no stack filter,
    -- so it is drawn by a clip around the display (SecretAuraSingle.lua).
    options.useStacks = {type = "toggle", name = L["Stack Count"], order = 10.085, width = WeakAuras.normalWidth,
      get = function() return trigger.secretUseStacks or false end,
      set = function(_, value)
        trigger.secretUseStacks = value or nil
        if value and trigger.secretStacksOperator == nil then trigger.secretStacksOperator = ">=" end
        Save()
      end}
    options.stacksOperator = {type = "select", name = L["Operator"], order = 10.086, width = WeakAuras.halfWidth,
      values = display.stackOperators, sorting = {"=", ">=", ">", "<=", "<"},
      hidden = function() return not trigger.secretUseStacks end,
      get = function() return trigger.secretStacksOperator or ">=" end,
      set = function(_, value) trigger.secretStacksOperator = value; Save() end}
    options.stacks = {type = "input", name = L["Stack Count"], order = 10.087, width = WeakAuras.halfWidth,
      hidden = function() return not trigger.secretUseStacks end,
      validate = function(_, value)
        local count = tonumber(value)
        if not count or count ~= math.floor(count) or count < 0 or count > display.STACK_LIMIT then
          return L["Enter a whole number from 0 to %d."]:format(display.STACK_LIMIT)
        end
        return true
      end,
      get = function() return trigger.secretStacks and tostring(trigger.secretStacks) or "" end,
      set = function(_, value) trigger.secretStacks = tonumber(value); Save() end}
    options.useStacksSpace = {type = "description", name = "", order = 10.088, width = WeakAuras.normalWidth,
      hidden = function() return trigger.secretUseStacks end}
    local showOnValues = {showOnActive = L["Aura(s) Found"], showOnGained = L["Aura(s) Gained"], showOnMissing = L["Aura(s) Missing"], showAlways = L["Always"]}
    local zeroBarOptions, zeroBarProblem
    if data.regionType == "aurabar" then
      if (trigger.unit == "group" or trigger.unit == "party" or trigger.unit == "raid") and not RemainingHidden() then
        local function Problem()
          if display.GetSavedTrigger(data) ~= trigger then return L["Set Dynamic Information to this trigger."] end
          return display.GroupResultProblem(data, trigger) or display.Validate(data)
        end
        local shared = {}
        OptionsPrivate.AddAuraShowOptions(shared, data, triggernum, true)
        local toggle = shared.useGroup_count
        options.useGroup_count, options.useGroup_countSpace = toggle, shared.useGroup_countSpace
        -- A conflicting saved rule must stay removable.
        toggle.hidden = RemainingHidden
        toggle.dialogControl = "ForeverAurasHoverCheckBox"
        toggle.disabled = function() return not trigger.useGroup_count and Problem() ~= nil end
        toggle.desc = Problem
        toggle.set = function(_, value)
          if value then
            if Problem() then return end
            trigger.group_countOperator, trigger.group_count = "==", "0"
          end
          trigger.useGroup_count = value or nil
          Save()
        end
        if display.ZeroBarRule(trigger) then
          zeroBarOptions, zeroBarProblem = shared, Problem()
        end
      end
    elseif display.GroupMatchControls(data, trigger) then
      display.InitializeGroupMatchOptions(data, trigger)
      OptionsPrivate.AddAuraShowOptions(options, data, triggernum, true)
      -- The group editor uses the last child's widgets, including hidden
      -- ones. A hidden icon field must not unlock a read-only bar field.
      options.use_matchesShowOn.dialogControl = hoverControl.toggle
      local showOn = options.matchesShowOn
      showOn.disabled, showOn.dialogControl, showOn.values = true, hoverControl.select, showOnValues
      -- This selector is always hidden on group icons. Only a zero bar
      -- exposes it locked, and the merged getter uses the first child.
      showOn.get = function() return "showOnMissing" end
      local perUnit = options.useMatchPerUnit_count
      perUnit.disabled, perUnit.dialogControl = perUnit.hidden, hoverControl.toggle
      return
    elseif data.regionType == "icon" and (trigger.useGroup_count or trigger.useMatch_count or trigger.useMatchPerUnit_count)
      and (trigger.unit == "group" or trigger.unit == "party" or trigger.unit == "raid") then
      -- Keep the original zero-rule escape. For other rules mirror
      -- UnsupportedGroupCount, leaving inactive and migrated defaults alone.
      local selected = display.GetSavedTrigger(data) == trigger
      local always = trigger.secretShowOn == "showAlways"
      local active = selected and not always and not trigger.secretGained
      local value = tonumber(trigger.group_count)
      local zero = trigger.group_countOperator == "==" and value == 0
      local default = not trigger.showClones and trigger.secretShowOn ~= "showOnMissing"
        and trigger.group_countOperator == ">=" and value == 1
      local units = trigger.useGroup_count and (zero or (active and not default))
      local matches = active and trigger.useMatch_count and trigger.match_countOperator and tonumber(trigger.match_count)
      local perUnit = active and trigger.showClones and trigger.combinePerUnit and trigger.perUnitMode ~= "unaffected"
        and trigger.useMatchPerUnit_count and trigger.matchPerUnit_countOperator and tonumber(trigger.matchPerUnit_count)
      if units or matches or perUnit then
        local shared = {}
        OptionsPrivate.AddAuraShowOptions(shared, data, triggernum, true)
        local reason = not selected and L["Set Dynamic Information to this trigger."]
          or always and L["Always ignores Unit Count. Untick Unit Count to remove the saved rule."]
          or display.GroupResultProblem(data, trigger) or L["Untick Unit Count to remove the saved group rule."]
        local function AllowRemoval(key, count)
          local toggle = shared[key]
          toggle.dialogControl, toggle.desc = hoverControl.toggle, reason
          toggle.set = function(_, checked)
            if not checked then
              trigger[key] = nil
              Save()
            end
          end
          options[key] = toggle
          local operator = count .. "Operator"
          options[operator] = Lock(shared[operator], reason)
          options[count] = Lock(shared[count], reason)
          options[count].get = function() return tostring(trigger[count] or "") end
        end
        if units then AllowRemoval("useGroup_count", "group_count") end
        if matches then AllowRemoval("useMatch_count", "match_count") end
        if perUnit then AllowRemoval("useMatchPerUnit_count", "matchPerUnit_count") end
      end
    end
    options.show_settings_header = {type = "header", name = L["Show and Clone Settings"], order = 69.91}
    -- Same label/selector pair and values as Aura (Legacy). Aura(s) Found keeps
    -- the list behaviour; Missing and Always draw one aura (SecretAuraSingle.lua).
    options.use_matchesShowOn = {type = "toggle", name = L["Show On"], order = 71, width = WeakAuras.normalWidth,
      get = function() return true end, disabled = true}
    -- Aura(s) Gained is a Found list whose auras show only while new
    -- (BlizzardAuraDisplay.lua, Display.GainedSeconds): stored as Found plus
    -- secretGained, so it behaves as Found everywhere but in the drawing.
    options.matchesShowOn = {type = "select", name = L["Show On"], order = 71.1, width = WeakAuras.normalWidth,
      values = showOnValues,
      sorting = {"showOnActive", "showOnGained", "showOnMissing", "showAlways"},
      -- ForeverAuras 1.2.1 (Dan): no tooltip on the selector (it described Gained alone)
      get = function()
        local shown = display.RawShowOn(trigger)
        if shown == "showOnActive" and trigger.secretGained then return "showOnGained" end
        return shown
      end,
      set = function(_, value)
        if not showOnValues[value] then return end
        if value == "showOnGained" then
          trigger.secretShowOn = nil
          trigger.secretGained = true
          trigger.secretUseRem = nil
          if tonumber(trigger.secretGainedSeconds) == nil then trigger.secretGainedSeconds = 1.5 end
        else
          trigger.secretGained = nil
          trigger.secretShowOn = value ~= "showOnActive" and value or nil
        end
        Save()
      end}
    options.gainedSeconds = {type = "input", name = L["Shown for (seconds)"], order = 71.2, width = WeakAuras.normalWidth,
      -- ForeverAuras 1.3.10 (atom's report): the flash is an animation on the client's aura button, which goes with the aura.
      desc = L["Shows for up to this many seconds. Hides sooner if the aura ends."],
      hidden = function() return not (display.RawShowOn(trigger) == "showOnActive" and trigger.secretGained) end,
      validate = function(_, value)
        local seconds = tonumber(Seconds(value))
        if not seconds or seconds <= 0 then return L["Enter a number of seconds."] end
        return true
      end,
      get = function() return tostring(tonumber(trigger.secretGainedSeconds) or 1.5) end,
      set = function(_, value) trigger.secretGainedSeconds = tonumber(Seconds(value)); Save() end}
    -- The Missing icon's look is set with an "Aura Active = False" condition
    -- (SecretAuraConditions.lua); the former box here is migrated to one.
    -- As in Aura (Legacy): the trigger is inactive while its target, focus or
    -- pet does not exist (SecretAuraTrigger.lua), unless this is ticked.
    options.unitExists = {type = "toggle", name = L["Show If Unit Does Not Exist"], order = 71.3, width = WeakAuras.doubleWidth,
      desc = L["Ticked, this display stays as it is while there is no such unit. Unticked, it is hidden while the unit does not exist."],
      hidden = function()
        local unit = trigger.unit
        return not (unit == "target" or unit == "focus" or unit == "pet" or unit == "targettarget" or unit == "focustarget" or unit == "pettarget" or unit == "member")
      end,
      get = function() return trigger.unitExists or false end,
      set = function(_, value) trigger.unitExists = value or nil; Save() end}
    -- ForeverAuras (1.4.39-dev.2): Auto-Clone is no longer locked for every
    -- member of a Modern Aura Group. On an ordinary list it switches that one
    -- member between one aura and the group's limit (data.flowOne, read by
    -- Display.RawMaxAuras). It stays locked, with the reason shown below it,
    -- where a per-member count cannot be kept (Display.FlowOneProblem).
    -- Each member owns a separate list. A limit of one per member
    -- cannot select one preferred match across the roster.
    local function NamedMemberBar()
      return data.regionType == "aurabar" and display.MemberBarLayout
        and display.GetSavedTrigger(data) == trigger and display.MemberBarLayout(data) ~= nil
    end
    local function CloneControlDisabled()
      if display.GetSavedTrigger(data) ~= trigger or not display.Enabled(data) then return true end
      if display.RawShowOn(trigger) == "showAlways" then
        return not display.CanCloneAlways(data, trigger) or display.FlowLimit(data) == 1
      end
      if NamedMemberBar() then return true end
      return (display.FlowGroup(data) ~= nil and display.FlowOneProblem(data) ~= nil)
        or display.PreviewUsesOnePosition(data)
    end
    local function FlowOneProblem()
      return display.FlowGroup(data) ~= nil and display.FlowOneProblem(data) or nil
    end
    options.showClones = {type = "toggle", name = L["Auto-Clone (Show All Matches)"], order = 72, width = "full",
      -- ForeverAuras (1.4.39-dev.5, Dan's request): no Auto-Clone box with
      -- Show On: Aura(s) Missing, as in Aura (Legacy). A missing aura is one
      -- thing to show; there are no matches to clone.
      hidden = function() return display.RawShowOn(trigger) == "showOnMissing" end,
      disabled = CloneControlDisabled,
      get = function()
        if NamedMemberBar() then return display.Enabled(data) end
        if display.RawShowOn(trigger) == "showAlways" then
          return display.GetSavedTrigger(data) == trigger and display.Enabled(data) and not display.IsSingle(trigger, data)
        end
        -- ForeverAuras (1.4.39-dev.2): in a group the tick shows the member's
        -- own choice where it applies, and is on where it does not (a locked
        -- row shows several whatever was saved).
        if display.FlowGroup(data) then
          return display.GetSavedTrigger(data) == trigger and display.Enabled(data)
            and not display.PreviewUsesOnePosition(data)
            and (not data.flowOne or FlowOneProblem() ~= nil)
        end
        return display.GetSavedTrigger(data) == trigger and display.Enabled(data)
          and not display.PreviewUsesOnePosition(data) and display.MaxAuras(data) > 1
      end,
      set = function(_, value)
        if CloneControlDisabled() then return end
        if display.RawShowOn(trigger) == "showAlways" then
          data.alwaysClone = value == true or nil
          local settings = data.blizzardAuraDisplay or {}
          if value and not display.FlowGroup(data) and (data.alwaysMax or settings.maxIcons) == 1 then
            data.alwaysMax = settings.previousMaxIcons and settings.previousMaxIcons > 1 and settings.previousMaxIcons or 10
          end
          Save()
          return
        end
        -- ForeverAuras (1.4.39-dev.2): inside a Modern Aura Group only the
        -- member's own choice changes. Maximum auras is left as saved, so the
        -- display behaves as before once it is taken out of the group.
        if display.FlowGroup(data) then
          data.flowOne = (not value) or nil
          Save()
          return
        end
        local settings = data.blizzardAuraDisplay or {}
        if value == ((settings.maxIcons or 10) > 1) then return end
        OptionsPrivate.SetModernAuraMaximum(data, value and (settings.previousMaxIcons or 10) or 1)
        Save()
      end}
    options.combineMode = {type = "select", name = L["Preferred Match"], order = 72.6, width = WeakAuras.normalWidth,
      hidden = NamedMemberBar,
      values = OptionsPrivate.Private.bufftrigger_2_preferred_match_types, get = function() return trigger.combineMode or "showLowest" end, disabled = true}
    options.showClones.desc = function()
      if not CloneControlDisabled() then return end
      if NamedMemberBar() then return end
      if display.GetSavedTrigger(data) ~= trigger or not display.Enabled(data) then
        return L["Use Auto-Clone on the trigger selected under Display > Progress Source."]
      end
      -- ForeverAuras (1.4.42-dev.6, Claude's dev.2 review): the two reasons a
      -- Modern Aura Group keeps Auto-Clone on have no sentence in
      -- ModernAuraLimitNotice, which answered "Auto-Clone is off. Untick
      -- Remaining Time to use it." for a ticked box. The 1.4.39 sentences are
      -- used here, as a tooltip only.
      if display.RawShowOn(trigger) == "showOnActive" and not display.PreviewUsesOnePosition(data) then
        local problem = FlowOneProblem()
        if problem == "filter" then
          return L["Auto-Clone stays on here: the stack or duration filter checks several auras first. The group's limit applies to what is shown."]
        elseif problem == "sorted" then
          return L["Auto-Clone stays on here: this group can sort matching displays together. The group's limit applies."]
        end
      end
      return OptionsPrivate.ModernAuraLimitNotice(data, false)
    end

    if zeroBarOptions then
      -- Keep the normal bar controls. Only Unit Count can edit this rule.
      -- Icons have independent count and clone settings, even at zero.
      local fixed = L["Group buff bars only support Unit Count == 0."]
      options.group_countOperator = Lock(zeroBarOptions.group_countOperator, fixed)
      options.group_count = Lock(zeroBarOptions.group_count, fixed)
      options.group_count.get = function() return "0" end

      local missing = zeroBarProblem or L["The bar shows when nobody has the buff. Untick Unit Count to change Show On."]
      Lock(options.use_matchesShowOn, missing)
      Lock(options.matchesShowOn, missing)
      -- Show the effective result without changing the saved Found trigger.
      if not zeroBarProblem then options.matchesShowOn.get = function() return "showOnMissing" end end

      local count = zeroBarProblem or L["Unit Count == 0 cannot be combined with other counts on a bar."]
      for _, key in ipairs({"useMatch_count", "useMatchPerUnit_count"}) do
        local toggle = Lock(zeroBarOptions[key], count)
        local spacer = zeroBarOptions[key .. "Space"]
        toggle.hidden, spacer.hidden = nil, nil
        options[key], options[key .. "Space"] = toggle, spacer
      end
      Lock(options.showClones, zeroBarProblem or L["Unit Count == 0 shows one bar for the whole group. Untick Unit Count to use Auto-Clone."])
      options.showClones.get = function() return trigger.showClones == true end
      Lock(options.combineMode, zeroBarProblem or L["There is no preferred match when nobody has the buff."])
      options.combineMode.hidden = nil
    end
  end
end
