-- Copyright (C) 2026 ForeverAuras. Licensed under the GNU GPL v2.
if not WeakAuras.IsLibsOK() then return end
local _, Private = ...
local Display = Private.BlizzardAuraDisplay
local supported = setmetatable({}, {__mode = "k"})
local function TextTokens(names)
  local tokens = {}
  for _, name in ipairs(names) do
    local token = "%" .. name
    tokens[token] = token
    tokens["%{" .. name .. "}"] = token
  end
  return tokens
end
local countTokens = TextTokens({"matchCount", "unitCount", "matchCountPerUnit"})
local rosterTokens = TextTokens({"unit", "unitName", "role", "roleIcon", "raidMark", "maxUnitCount"})
local matchedAuraTokens = TextTokens({"casterName", "debuffClass"})

-- The text picker inserts a trigger number and Shift-click also adds braces.
-- A native text element belongs to the trigger supplying this region's data.
local function GroupTextToken(tokens, text, data)
  if not text then return end
  local token = tokens[text]
  if token then return token end
  if not data or not text:find(".", 1, true) then return end
  local index, name = text:match("^%%(%d+)%.(%a+)$")
  if not index then index, name = text:match("^%%{(%d+)%.(%a+)}$") end
  local entry = index and data.triggers and data.triggers[tonumber(index)]
  if entry and entry.trigger == Display.GetSavedTrigger(data) then
    return tokens["%" .. name]
  end
end

function Display.GroupCountToken(text, data)
  return GroupTextToken(countTokens, text, data)
end

function Display.GroupRosterTextToken(text, data)
  return GroupTextToken(rosterTokens, text, data)
end

function Display.GroupMatchedAuraTextToken(text, data)
  return GroupTextToken(matchedAuraTokens, text, data)
end

local function Group(trigger)
  return trigger and trigger.type == "secretAura"
    and (trigger.unit == "group" or trigger.unit == "raid" or trigger.unit == "party")
end

-- During an import the incoming data is modernized before its parent is installed.
-- Keep the original fields only for the old Missing triggers that need the final
-- placement. Weak keys let cancelled imports be collected without saving a marker.
local importedMissing = setmetatable({}, {__mode = "k"})
local missingFields = {"showClones", "combinePerUnit", "perUnitMode", "useGroup_count", "group_countOperator", "group_count"}
function Display.PrepareGroupImport(data, parent)
  if (data.internalVersion or 0) >= 94 or data.regionType ~= "icon" then return end
  local record
  for index, entry in ipairs(data.triggers or {}) do
    local trigger = entry.trigger
    if Group(trigger) and trigger.secretShowOn == "showOnMissing" and not trigger.secretGained
       and trigger.debuffType ~= "HARMFUL" and not trigger.secretGroupResult and trigger.showClones == nil then
      if not record then
        local placement = data.anchorFrameType
        if parent and parent.regionType == "group" and parent.blizzardFlow then
          local mode = parent.blizzardFlowFrames
          placement = (mode == "UNITFRAME" or mode == "NAMEPLATE") and mode or "SCREEN"
        end
        record = {placement = placement}
        importedMissing[data] = record
      end
      local original = {}
      for _, key in ipairs(missingFields) do original[key] = trigger[key] end
      record[index] = original
    end
  end
end

function Display.FinalizeGroupImport(data, source)
  local record = importedMissing[source]
  if not record or Display.FrameAnchorType(data) == record.placement then return end
  for index, entry in ipairs(data.triggers or {}) do
    local original = record[index]
    if original then
      for _, key in ipairs(missingFields) do entry.trigger[key] = original[key] end
      Display.InitializeGroupMatchOptions(data, entry.trigger, true)
    end
  end
end

function Display.InvalidateGroupMatchOptions(data)
  supported[data] = nil
  if data.controlledChildren then
    for _, id in ipairs(data.controlledChildren) do
      local child = WeakAuras.GetData(id)
      if child then supported[child] = nil end
    end
  end
end

-- A bar has one whole-group result only for the explicit zero rule.
-- An unchecked bar keeps its existing per-member behaviour.
function Display.ZeroBarRule(trigger)
  return trigger.useGroup_count == true and trigger.group_countOperator == "=="
    and Group(trigger) and not trigger.secretGained
    and (not trigger.secretShowOn or trigger.secretShowOn == "showOnActive")
    and (trigger.group_count == "0" or trigger.group_count == 0)
end

function Display.GroupMatchControls(data, trigger)
  if not Group(trigger) or not data then return false end
  if data.regionType ~= "icon" and not (data.regionType == "aurabar" and Display.ZeroBarRule(trigger)) then return false end
  local saved = Display.GetSavedTrigger(data)
  if not saved or saved.type ~= trigger.type or saved.unit ~= trigger.unit or saved.secretShowOn == "showAlways" then return false end
  if saved ~= trigger then
    if data.regionType == "aurabar" and not Display.ZeroBarRule(saved) then return false end
    for _, entry in ipairs(data.triggers or {}) do
      if entry.trigger == trigger then return false end
    end
  end
  local group = Display.FlowGroup(data)
  local cached = supported[data]
  if cached and cached.trigger == saved and cached.parent == group then return cached.accepted end
  local accepted = Display.GroupResultProblem(data, saved) == nil
  supported[data] = {trigger=saved, parent=group, accepted=accepted}
  return accepted
end

function Display.GroupMatchMode(data, trigger)
  if not Display.GroupMatchControls(data, trigger) then return end
  if not trigger.showClones then return "aggregate" end
  return trigger.combinePerUnit and "perUnit" or "clones"
end

-- Maps the old Modern per-unit display and the dev.1 aggregate onto native
-- WeakAuras trigger fields. These fields then participate in ordinary copies,
-- imports and exports. A new group trigger has the original unchecked defaults.
function Display.InitializeGroupMatchOptions(data, trigger, upgrading)
  if not Group(trigger) then return end
  if not (upgrading or trigger.secretGroupResult) then return end
  local devOne = trigger.secretGroupResult == true
  if not devOne and trigger.showClones ~= nil then return end
  local old = trigger.secretShowOn
  if old == "showAlways" or trigger.secretGained then return end
  if not devOne and (data.regionType ~= "icon" or trigger.debuffType == "HARMFUL") then return end
  local limit = data.blizzardAuraDisplay and data.blizzardAuraDisplay.maxIcons
  if devOne then
    trigger.showClones = false
  elseif old == "showOnMissing" then
    -- ForeverAuras (1.4.42-dev.6, Claude's dev.2 review): a member of a Modern
    -- Aura Group is placed where the group says. Its own anchorFrameType stays
    -- "SCREEN" while the group puts it on unit frames, and such a reminder was
    -- being saved as one whole-group icon (Unit Count == 0) instead of one per
    -- unit. Display.FrameAnchorType is the answer GroupResultProblem uses.
    local record = importedMissing[data]
    local placed
    if record then placed = record.placement
    else placed = Display.FrameAnchorType and Display.FrameAnchorType(data) or data.anchorFrameType end
    if placed == "UNITFRAME" or placed == "NAMEPLATE" then
      trigger.showClones, trigger.combinePerUnit, trigger.perUnitMode = true, true, "unaffected"
      return
    end
    trigger.showClones = false
  else
    trigger.showClones = not (data.flowOne == true or limit == 1)
  end
  if not trigger.useGroup_count and not trigger.useMatch_count and not trigger.showClones then
    trigger.useGroup_count = true
    trigger.group_countOperator = old == "showOnMissing" and "==" or ">="
    trigger.group_count = old == "showOnMissing" and "0" or "1"
  end
  trigger.secretGroupResult = nil
end
