-- Modified for ForeverAuras, 2026-09-30.
-- Modifications Copyright (C) 2026 ForeverAuras. Licensed under the GNU GPL v2 (see LICENSE).
if not WeakAuras.IsLibsOK() then return end
local L = WeakAuras.L
local _, Private = ...
-- Frames and hooks from this file are timed by the profiler (see Private.TimedAPI).
local CreateFrame, hooksecurefunc, TimedHookScript = Private.TimedAPI("SecretAuraTrigger")
local Display = Private.BlizzardAuraDisplay
local Trigger = {}
local displays = {}
local loaded = {}
local spellListDisplays = {}
local listChanges = 0

local optionalUnits = {target = true, focus = true, pet = true, targettarget = true, focustarget = true, pettarget = true, member = true}
local optionalDisplays = {}
local unitChangeLists

-- Cache by the set of units the event can change. Edits and load changes
-- replace the cache; a dispatch already in progress keeps its own snapshot.
local function ForgetOptionalDisplay(data)
  if data and optionalDisplays[data] then
    optionalDisplays[data] = nil
    unitChangeLists = nil
  end
end

local function WatchOptionalDisplay(data)
  for _, entry in ipairs(data.triggers) do
    local trigger = type(entry) == "table" and entry.trigger
    if trigger and trigger.type == "secretAura" and optionalUnits[trigger.unit] then
      optionalDisplays[data] = true
      unitChangeLists = nil
      return
    end
  end
end

local function DisplaysForUnitChange(affected)
  unitChangeLists = unitChangeLists or {}
  local list = unitChangeLists[affected]
  if not list then
    list = {}
    for data in pairs(optionalDisplays) do
      for _, entry in ipairs(data.triggers) do
        local trigger = type(entry) == "table" and entry.trigger
        if trigger and trigger.type == "secretAura" and affected[trigger.unit] then
          list[#list + 1] = data
          break
        end
      end
    end
    unitChangeLists[affected] = list
  end
  return list
end
-- true keeps an inactive list source in the index. A string identifies the
-- selected list so changing keys during another display's apply is observable.
local function SpellListIndexValue(data)
  local selected = Display.GetSavedTrigger(data)
  return selected and selected.secretSpellList or true
end

-- Whether a display's settings can be drawn natively (Display.Enabled and
-- Validate agree), kept per data table: Validate copies the settings to check
-- them, and the unit-change handler asks this for every display on every
-- target change. Cleared when the display's settings are saved (Trigger.Add).
local drawable = setmetatable({}, {__mode = "k"})
local function Drawable(data)
  local result = drawable[data]
  if result == nil then
    result = Display.Enabled(data) and Display.Validate(data) == nil
    drawable[data] = result
  end
  return result
end

-- An Aura (Modern) trigger only draws when it is the display's Dynamic
-- Information trigger (Display.GetSavedTrigger). Whenever the display is
-- saved with such a trigger that is not selected, Dynamic Information is
-- pointed at the first one, and a progress source naming another trigger goes
-- back to Automatic, so adding the trigger is enough.
local function SelectModernTrigger(data)
  if not data or type(data.triggers) ~= "table" then return end
  -- "First active trigger" would pick one at run time, which can be another
  -- trigger whenever this one is not active; an explicit choice is needed.
  local mode = tonumber(data.triggers.activeTriggerMode) or -1
  local chosen = mode > 0 and data.triggers[mode]
  chosen = type(chosen) == "table" and chosen.trigger
  local source = data.progressSource and data.progressSource[1]
  if chosen and chosen.type == "secretAura" then
    -- ForeverAuras: the chosen trigger stands; a progress source naming
    -- another trigger goes back to Automatic (it used to switch the choice
    -- to the first Aura (Modern) trigger instead, undoing the selection).
    if source and source > 0 and source ~= mode then data.progressSource = {-1, ""} end
    return
  end
  local first
  for index, entry in ipairs(data.triggers) do
    if type(entry) == "table" and entry.trigger and entry.trigger.type == "secretAura" then first = index; break end
  end
  if not first then return end
  data.triggers.activeTriggerMode = first
  if source and source > 0 and source ~= first then data.progressSource = {-1, ""} end
end

function Trigger.Add(data)
  -- ForeverAuras (1.4.7-dev.7): Astra's Group Auras calls in this file are guarded for the module
  -- being absent, as in BlizzardAuraDisplay.lua (the source-level lifecycle suites run this code
  -- without CDMGroupAuras.lua; in the addon it is always loaded).
  if Private.CDMGroupAuras then
    for _, entry in ipairs(data.triggers or {}) do Private.CDMGroupAuras.Prepare(entry.trigger) end
  end
  SelectModernTrigger(data)
  Display.MigrateNativeConditions(data)
  Display.MigrateFallback(data)
  drawable[data] = nil
  local previousData = displays[data.id]
  ForgetOptionalDisplay(previousData)
  displays[data.id] = nil
  local hadList = spellListDisplays[data.id]
  spellListDisplays[data.id] = nil
  for _, entry in ipairs(data.triggers) do
    local trigger = type(entry) == "table" and entry.trigger
    if type(trigger) == "table" and trigger.type == "secretAura" then
      displays[data.id] = data
      if not loaded[data.id] then break end
      -- A display's active source can change between edits.
      if Display.UsesSpellList(trigger) then
        spellListDisplays[data.id] = SpellListIndexValue(data)
        break
      end
    end
  end
  local currentList = spellListDisplays[data.id]
  if loaded[data.id] and displays[data.id] then WatchOptionalDisplay(data) end
  if hadList ~= currentList or (currentList and previousData ~= data) then listChanges = listChanges + 1 end
  if loaded[data.id] and Private.CDMGroupAuras then
    if Private.CDMGroupAuras.UsesList(Display.GetSavedTrigger(data)) then Private.CDMGroupAuras.Load(data.id, Display.GetSavedTrigger(data)) -- (dev.14) the trigger says which list
    else Private.CDMGroupAuras.Unload(data.id) end
  end
end

-- Units that may not exist. As with Aura (Legacy), the trigger is inactive
-- while such a unit does not exist, unless Show If Unit Does Not Exist
-- (trigger.unitExists, the Legacy field) is ticked. Whether a unit exists is
-- public; whether it has the aura is not, so this is the only case in which
-- the trigger goes inactive. Mouseover has no event when it clears, so it
-- stays active, as before.
local function UnitMissing(trigger)
  if type(trigger) ~= "table" or not optionalUnits[trigger.unit] or trigger.unitExists then return false end
  return not Display.SingleUnitExists(trigger)
end

-- A display drawn by native containers does not go inactive without its
-- unit: it stays shown, its containers enabled, and is faded out instead
-- (Private.SetRegionUnitGone). Hiding and showing a dozen such displays on
-- every target change made the client enable and lay out every container
-- again, a visible stutter; an enabled container without a unit draws
-- nothing by itself. Displays without native containers (the framework's
-- fallback drawing) go inactive as before.
local function FadesWithoutUnit(data)
  return Drawable(data)
end

-- Whether this Aura (Modern) trigger is active. The editor always shows its
-- samples, so there the unit does not matter.
local function IsActive(data, triggernum)
  if Display.Enabled(data) and not Drawable(data) then return false end
  local entry = data.triggers[triggernum]
  return WeakAuras.IsOptionsOpen() or Drawable(data) or not UnitMissing(entry and entry.trigger)
end

-- Fades a native display out while the unit of the trigger that draws it does
-- not exist (see FadesWithoutUnit); nothing else about it changes.
local function ApplyUnitGone(id, data)
  local region = Private.regions[id] and Private.regions[id].region
  if not region or not Private.SetRegionUnitGone then return end
  local gone = not WeakAuras.IsOptionsOpen() and FadesWithoutUnit(data) and UnitMissing(Display.GetSavedTrigger(data))
  Private.SetRegionUnitGone(region, gone)
end

local function SetState(data, triggernum, state, show)
  state.show = show
  state.changed = true
  state.progressType = "static"
  state.value, state.total = 1, 1
  state.name, state.icon = Trigger.GetNameAndIcon(data, triggernum)
  state.unit = WeakAuras.IsOptionsOpen() and Display.GetPreviewUnit(data) or nil
  if WeakAuras.IsOptionsOpen() then
    state.progressType = "timed"
    -- Standard sample duration, independent of active aura timers.
    state.duration, state.expirationTime = 6, GetTime() + 6
    state.stacks = 3
  end
end

-- The fallback can stay shown for unitless framework displays. The trigger's
-- own state follows its unit. Evaluate only the visibility rule being used.
function Trigger.CreateFallbackState(data, triggernum, state)
  SetState(data, triggernum, state, not Display.Enabled(data) or Display.Validate(data) == nil)
end

function Trigger.CreateFakeStates(id, triggernum)
  local states = WeakAuras.GetTriggerStateForTrigger(id, triggernum)
  wipe(states)
  states[""] = {}
  local data = WeakAuras.GetData(id)
  SetState(data, triggernum, states[""], IsActive(data, triggernum))
end

function Trigger.LoadDisplays(toLoad)
  for id in pairs(toLoad) do
    local data = displays[id]
    if data then
      local trace = false
      loaded[id] = true
      WatchOptionalDisplay(data)
      if Private.CDMGroupAuras and Private.CDMGroupAuras.UsesList(Display.GetSavedTrigger(data)) then Private.CDMGroupAuras.Load(id, Display.GetSavedTrigger(data)) end
      drawable[data] = nil
      local region = Private.regions[id] and Private.regions[id].region
      if region then
        region.faLoading = true
        Display.Activate(region, data)
      end
      for index, entry in ipairs(data.triggers) do
        if entry.trigger.type == "secretAura" then
          if entry.trigger.secretSpellList and not spellListDisplays[id] and Display.UsesSpellList(entry.trigger) then
            spellListDisplays[id] = SpellListIndexValue(data)
            listChanges = listChanges + 1
          end
          Trigger.CreateFakeStates(id, index)
        end
      end
      ApplyUnitGone(id, data)
      Private.UpdatedTriggerState(id)
      if region then Display.FinishLoading(region) end

    end
  end
end

-- Unit changes that can make a unit appear or disappear, and the units they
-- affect (UNIT_TARGET and UNIT_PET are keyed by the unit that changed).
local unitChangeEvents = {
  PLAYER_TARGET_CHANGED = {target = true, targettarget = true},
  PLAYER_FOCUS_CHANGED = {focus = true, focustarget = true},
  UNIT_TARGET = {target = {targettarget = true}, focus = {focustarget = true}, pet = {pettarget = true}},
  UNIT_PET = {player = {pet = true, pettarget = true}},
  PLAYER_ENTERING_WORLD = {target = true, focus = true, pet = true, targettarget = true, focustarget = true, pettarget = true, member = true},
  GROUP_ROSTER_UPDATE = {member = true},
  INSTANCE_ENCOUNTER_ENGAGE_UNIT = {member = true},
  ARENA_OPPONENT_UPDATE = {member = true},
}
local unitFrame = CreateFrame("Frame")
for event in pairs(unitChangeEvents) do unitFrame:RegisterEvent(event) end
local function RefreshUnitChange(id, data, affected)
  local changed, touched = false, false
  for index, entry in ipairs(data.triggers) do
    local trigger = entry.trigger
    if trigger.type == "secretAura" and affected[trigger.unit] then
      touched = true
      local state = WeakAuras.GetTriggerStateForTrigger(id, index)[""]
      local show = IsActive(data, index)
      if not state then
        -- Hidden states are removed by the framework. Restore one when its unit returns.
        if show then
          Trigger.CreateFakeStates(id, index)
          changed = true
        end
      elseif state.show ~= show then
        state.show, state.changed = show, true
        changed = true
      end
    end
  end
  if touched then ApplyUnitGone(id, data) end
  return changed
end
unitFrame:SetScript("OnEvent", function(_, event, unit)
  -- The editor keeps its sample states until it closes.
  if WeakAuras.IsOptionsOpen() then return end
  local affected = unitChangeEvents[event]
  if event == "UNIT_TARGET" then affected = unit and affected[unit] end
  if event == "UNIT_PET" then
    affected = unit == "player" and affected.player or (unit and unitChangeEvents.GROUP_ROSTER_UPDATE)
  end
  if not affected then return end
  -- Collect the displays this unit change switches, then apply them with
  -- their dynamic groups suspended: a target change can show or hide a dozen
  -- icons of one group, which otherwise re-sorts and re-positions after each.
  local switched
  for _, candidate in ipairs(DisplaysForUnitChange(affected)) do
    local id = candidate.id
    if loaded[id] and displays[id] == candidate and RefreshUnitChange(id, candidate, affected) then
      switched = switched or {}
      switched[id] = true
    end
  end
  if not switched then return end
  local suspended = Private.SuspendGroupsOf(switched)
  for id in pairs(switched) do
    xpcall(Private.UpdatedTriggerState, geterrorhandler(), id)
  end
  Private.ResumeGroups(suspended)
end)

function Trigger.UnloadDisplays(toUnload)
  for id in pairs(toUnload) do
    local trace = false
    loaded[id] = nil
    ForgetOptionalDisplay(displays[id])
    if spellListDisplays[id] then
      spellListDisplays[id] = nil
      listChanges = listChanges + 1
    end
    if Private.CDMGroupAuras then Private.CDMGroupAuras.Unload(id) end
    if displays[id] and Private.regions[id] then Display.Release(Private.regions[id].region) end

  end
end

function Trigger.UnloadAll()
  Trigger.UnloadDisplays(loaded)
end

function Trigger.Delete(id)
  Trigger.UnloadDisplays({[id] = true})
  displays[id] = nil
end

function Trigger.Rename(oldid, newid)
  if Private.CDMGroupAuras then Private.CDMGroupAuras.Rename(oldid, newid) end
  if displays[newid] ~= displays[oldid] then ForgetOptionalDisplay(displays[newid]) end
  displays[newid], loaded[newid] = displays[oldid], loaded[oldid]
  displays[oldid], loaded[oldid] = nil, nil
  if spellListDisplays[newid] or spellListDisplays[oldid] then listChanges = listChanges + 1 end
  spellListDisplays[newid], spellListDisplays[oldid] = spellListDisplays[oldid], nil
end

function Trigger.FinishLoadUnload() end
function Trigger.GetName() return "Aura (Modern)" end
function Trigger.CanHaveTooltip() return false end
function Trigger.SetToolTip() return false end
function Trigger.GetOverlayInfo() return {} end
function Trigger.GetAdditionalProperties(data, triggernum)
  local trigger = data.triggers[triggernum].trigger
  local mode = Display.GroupMatchMode and Display.GroupMatchMode(data, trigger)
  if not mode then
    if Display.SupportsDebuffRecipientText and Display.SupportsDebuffRecipientText(data, trigger) then
      return {
        unit = {display = L["Unit"], formatter = "Unit", formatterArgs = {color = "class"}},
        unitName = {display = L["Unit Name"]},
      }
    end
    return {}
  end
  local properties = {
    matchCount = {display = L["Match Count"]},
    matchCountPerUnit = {display = L["Match Count per Unit"]},
    unitCount = {display = L["Units Affected"]},
    maxUnitCount = {display = L["Total Units"]},
  }
  if mode == "clones" or mode == "perUnit" then
    properties.unit = {display = L["Unit"], formatter = "Unit", formatterArgs = {color = "class"}}
    properties.unitName = {display = L["Unit Name"]}
    properties.role = {display = L["Assigned Role"]}
    properties.roleIcon = {display = L["Assigned Role Icon"]}
    properties.raidMark = {display = L["Raid Mark"]}
    properties.casterName = {display = L["Caster Name"]}
    properties.debuffClass = {display = L["Debuff Class"]}
  end
  return properties
end
Display.GetGroupMatchTextProperties = Trigger.GetAdditionalProperties
function Trigger.GetProgressSources(data, triggernum, values)
  table.insert(values, {trigger = triggernum, property = "value", type = "number", display = L["Aura (Modern)"], total = "total"})
end
function Trigger.GetTriggerConditions() return {} end

function Trigger.GetNameAndIcon(data, triggernum)
  local trigger = data.triggers[triggernum].trigger
  if Private.CDMGroupAuras and Private.CDMGroupAuras.IsTrigger(trigger) then return L["Group Auras"], 135995 end
  -- Preview metadata follows the configured selections, without expanding ranks.
  local id = Display.GetSpellIDs(trigger, false)[1]
  local info = id and C_Spell.GetSpellInfo(id)
  local name, icon = info and info.name or "Secret Auras", info and info.iconID or 134400
  -- A Spell List may name and picture the display itself.
  local list = Display.SpellList(trigger)
  if list then
    if list.name then name = list.name end
    if list.icon then icon = list.icon end
  end
  return name, icon
end

-- Spell Lists (Display.SpellList): set by any aura, applied to the loaded
-- displays that use the key. A changed list re-applies those displays once
-- per frame, out of combat; in combat the change waits for combat to end.
local pendingListKeys, listApplyQueued = {}, false
local pendingListDisplays = {}
local function ReapplyDisplay(id, data)
  local entry = Private.regions[id]
  if entry and entry.region then Display.Apply(entry.region, data) end
  if loaded[id] and displays[id] == data then
    for index, item in ipairs(data.triggers) do
      if item.trigger.type == "secretAura" then Trigger.CreateFakeStates(id, index) end
    end
    Private.UpdatedTriggerState(id)
  end
end
-- Applies again every loaded display whose saved trigger satisfies matches,
-- now or, in combat, when combat ends.
local function ReapplyLoaded(matches, candidates)
  local pending
  for id in pairs(candidates or loaded) do
    local data = loaded[id] and displays[id]
    local trigger = data and Display.GetSavedTrigger(data)
    if trigger and matches(trigger, id) then
      if InCombatLockdown() then
        pendingListDisplays[id] = true
      elseif WeakAuras.GetData(id) == data then
        if candidates then
          pending = pending or {}
          pending[#pending + 1] = id
        else
          -- Name scans only run their spell/rank predicate once per display.
          ReapplyDisplay(id, data)
        end
      end
    end
  end
  if not pending then return end
  -- Applying one display can run custom code that edits, deletes or imports
  -- another. Deliver outside the index traversal and use the current data.
  local before = listChanges
  for _, id in ipairs(pending) do
    local data = loaded[id] and displays[id]
    local trigger = data and Display.GetSavedTrigger(data)
    if trigger and WeakAuras.GetData(id) == data and matches(trigger, id) then
      ReapplyDisplay(id, data)
    end
  end
  if before ~= listChanges then
    C_Timer.After(0, function() ReapplyLoaded(matches, candidates) end)
  end
end
-- ForeverAuras: what a display was built from. A display records this when
-- it is built (BlizzardAuraDisplay.lua, Display.ListSignature); a publish
-- re-applies every loaded display whose record differs, so a display built
-- between a list change and its queued re-apply (or during combat, when the
-- re-apply waits) cannot keep an empty or stale list.
local function ListSignature(key, list)
  return key .. ":" .. table.concat(list.spellIDs, ",") .. ":" .. tostring(list.name) .. ":" .. tostring(list.icon)
    .. ":" .. tostring(list.remaining) .. ":" .. tostring(list.expirationTime) .. ":" .. tostring(list.duration)
end
function Display.ListSignature(data)
  local trigger = Display.GetSavedTrigger(data)
  if not trigger or not Display.UsesSpellList(trigger) then return nil end
  local key = trigger.secretSpellList
  local list = Display.spellLists[key]
  if not list then return key .. ":none" end
  if not list.signature then list.signature = ListSignature(key, list) end
  return list.signature
end
local function BuiltFromCurrentList(id)
  local entry = Private.regions[id]
  local native = entry and entry.region and entry.region.blizzardAuraDisplay
  local data = displays[id]
  return native ~= nil and data ~= nil and native.listSignature == Display.ListSignature(data)
end
local function ApplySpellListDisplays(keys)
  ReapplyLoaded(function(trigger, id)
    return trigger.secretSpellList and keys[trigger.secretSpellList] and not BuiltFromCurrentList(id)
  end, spellListDisplays)
end
local function QueueListApply()
  if listApplyQueued then return end
  listApplyQueued = true
  C_Timer.After(0, function()
    listApplyQueued = false
    local keys = pendingListKeys
    pendingListKeys = {}
    ApplySpellListDisplays(keys)
  end)
end
-- After combat, any list display built from something other than the current
-- list is re-applied, whether or not its key changed while fighting.
local function ReapplyStaleListDisplays()
  ReapplyLoaded(function(trigger, id) return Display.UsesSpellList(trigger) and not BuiltFromCurrentList(id) end, spellListDisplays)
end
local listFrame = CreateFrame("Frame")
listFrame:RegisterEvent("PLAYER_REGEN_ENABLED")
listFrame:SetScript("OnEvent", function()
  C_Timer.After(0, ReapplyStaleListDisplays)
  if not next(pendingListDisplays) then return end
  local ids = pendingListDisplays
  pendingListDisplays = {}
  for id in pairs(ids) do
    local data = displays[id]
    if data and loaded[id] and WeakAuras.GetData(id) == data then
      ReapplyDisplay(id, data)
    end
  end
end)
-- Whether a finished search found an ID that a display does not have yet.
local function FoundMore(trigger, names)
  for _, value in ipairs(Display.UsesRankSpellIDs(trigger) and trigger.auraRankSpellIDs or {}) do
    if type(value) == "string" and names[value] and next(Private.SpellIDsByName(value) or {}) then return true end
  end
  local own = {}
  for _, spell in ipairs(Display.GetSpellIDs(trigger, false)) do own[spell] = true end
  for spell in pairs(own) do
    local name = Private.SpellNameOf(spell)
    for _, same in ipairs(name and names[name] and Private.SameNameSpellIDs(spell) or {}) do
      if not own[same] then return true end
    end
  end
  return false
end
-- Most names have a single ID, and a raid display is expensive to apply again.
-- A member of a group is always applied, as its row may have waited for the
-- names, and so is a tracker, which shows nothing before they are known.
local function DueAfterSearch(trigger, id, names)
  local data = displays[id]
  return not data or Display.FlowGroup(data) or Display.GroupMatchMode and Display.GroupMatchMode(data, trigger)
    or FoundMore(trigger, names)
end
-- Same-name IDs: a finished name scan re-applies the displays that selected
-- a spell of that name (SecretAuraRanks.lua).
if Private.OnSameNameScanned then
  Private.OnSameNameScanned(function(names)
    -- A display that is not loaded keeps its lists and would use them again as
    -- they are. It is built from the new IDs when it loads (Display.Activate).
    -- During a fight the same goes for one that is loaded, as it can be gone
    -- when the fight ends and those that wait are applied.
    for id, data in pairs(displays) do
      local entry = (not loaded[id] or InCombatLockdown()) and Private.regions[id]
      local native = entry and entry.region and entry.region.blizzardAuraDisplay
      local trigger = native and Display.GetSavedTrigger(data)
      if trigger and Display.UsesNames(trigger) and FoundMore(trigger, names) then native.listSignature = false end
    end
    ReapplyLoaded(function(trigger, displayID)
      if not Display.UsesNames(trigger) then return false end
      for _, id in ipairs(Display.GetSpellIDs(trigger, false)) do
        local name = Private.SpellNameOf(id)
        if name and names[name] then return DueAfterSearch(trigger, displayID, names) end
      end
      -- ForeverAuras: a name typed into Name(s) that this scan resolved.
      if Display.UsesRankSpellIDs(trigger) then
        for _, value in ipairs(trigger.auraRankSpellIDs or {}) do
          if type(value) == "string" and names[value] then return DueAfterSearch(trigger, displayID, names) end
        end
      end
      return false
    end)
  end)
end
-- list: {spellIDs = {...}, name = "...", icon = fileID, label = "...",
-- remaining = seconds, expirationTime = GetTime() value, duration = seconds}
-- or a plain array of spell IDs; remaining replaces the trigger's Remaining
-- Time seconds; expirationTime and duration give Show On Always/Missing icons
-- a plain countdown; nil clears the list (its displays match nothing).
function ForeverAuras.SetAuraSpellList(key, list)
  if type(key) ~= "string" or key == "" or (list ~= nil and type(list) ~= "table") then return end
  local stored
  if list then
    stored = {spellIDs = {}}
    for _, value in ipairs(list.spellIDs or list) do
      local id = tonumber(value)
      if id and id > 0 and id == math.floor(id) then stored.spellIDs[#stored.spellIDs + 1] = id end
    end
    if type(list.name) == "string" then stored.name = list.name end
    if type(list.label) == "string" then stored.label = list.label end
    local icon = tonumber(list.icon) or (type(list.icon) == "string" and list.icon) or nil
    if icon then stored.icon = icon end
    local remaining = tonumber(list.remaining)
    if remaining and remaining >= 0 and remaining ~= math.huge then stored.remaining = remaining end
    -- A plain timer (ordinary numbers the aura read itself, such as a weapon
    -- enchant's time left): Show On Always and Missing icons draw a swipe and
    -- countdown from it (SecretAuraSingle.lua, ApplyListTimer).
    local expires, duration = tonumber(list.expirationTime), tonumber(list.duration)
    if expires and duration and duration > 0 and expires ~= math.huge then
      stored.expirationTime, stored.duration = expires, duration
    end
  end
  local old = Display.spellLists[key]
  if old and stored and old.name == stored.name and old.label == stored.label and old.icon == stored.icon
    and old.remaining == stored.remaining and old.expirationTime == stored.expirationTime
    and old.duration == stored.duration and #old.spellIDs == #stored.spellIDs then
    local same = true
    for index, id in ipairs(old.spellIDs) do if stored.spellIDs[index] ~= id then same = false; break end end
    -- ForeverAuras: an unchanged list still re-applies displays not built from it.
    if same then pendingListKeys[key] = true; QueueListApply(); return end
  elseif old == nil and stored == nil then
    return
  end
  Display.spellLists[key] = stored
  pendingListKeys[key] = true
  QueueListApply()
end
function ForeverAuras.SetAuraSpellLists(lists)
  if type(lists) ~= "table" then return end
  for key, list in pairs(lists) do ForeverAuras.SetAuraSpellList(key, list or nil) end
end

-- The hover summary uses unwrapped double-column rows. Bound each ID list here
-- so large selections cannot stretch it off-screen; the editor retains the full list.
local function SpellIDSummary(ids, enabled)
  if not enabled or not ids or #ids == 0 then return L["None"] end
  local shown = {}
  for index = 1, math.min(#ids, 3) do
    shown[#shown + 1] = tostring(ids[index])
  end
  local summary = table.concat(shown, ", ")
  if #ids > #shown then
    summary = summary .. L[" (+%d more)"]:format(#ids - #shown)
  end
  return summary
end

function Trigger.GetTriggerDescription(data, triggernum, lines)
  local trigger = data.triggers[triggernum].trigger
  lines[#lines + 1] = {L["Secret Auras"], trigger.unit == "member" and (Display.SpecificUnit(trigger) or L["Specific Unit"]) or Display.units[trigger.unit] or trigger.unit}
  -- What makes the display appear.
  local showOn = Display.showOnValues[Display.ShowOn(trigger)]
  local gained = Display.GainedSeconds and Display.GainedSeconds(trigger) or 0
  if gained > 0 then showOn = L["Aura(s) Gained, shown %s s"]:format(gained) end
  local op, seconds = Display.RemainingWindow(trigger)
  if op then showOn = showOn .. L[", remaining %s %s s"]:format(op, seconds) end
  lines[#lines + 1] = {L["Show On"], showOn}
  -- Describe both modes without relabelling existing exact selections.
  lines[#lines + 1] = {L["Name(s)"], SpellIDSummary(trigger.auraRankSpellIDs, Display.UsesRankSpellIDs(trigger))}
  lines[#lines + 1] = {L["Exact Spell IDs"], SpellIDSummary(trigger.auraspellids, Display.UsesSpellIDs(trigger))}
end

WeakAuras.RegisterTriggerSystem({"secretAura"}, Trigger)

unitFrame:SetScript("OnEvent", Private.ProfiledEvent("aura (modern) - trigger", unitFrame:GetScript("OnEvent")))

-- ForeverAuras 1.2.4 (Dan's session-long growth): the file's own tables are memory scan roots (/fa memscan), resolved to the CURRENT table only when the scan runs (Astra's dev.1 review: a saved reference would pin a table a reset has replaced)
Private.memoryRootAccessors = Private.memoryRootAccessors or {}
Private.memoryRootAccessors["SecretAuraTrigger: Trigger"] = function() return Trigger end
Private.memoryRootAccessors["SecretAuraTrigger: displays"] = function() return displays end
Private.memoryRootAccessors["SecretAuraTrigger: loaded"] = function() return loaded end
Private.memoryRootAccessors["SecretAuraTrigger: drawable"] = function() return drawable end
Private.memoryRootAccessors["SecretAuraTrigger: pendingListDisplays"] = function() return pendingListDisplays end
