-- Modified for ForeverAuras, 2026-10-23.
-- Modifications Copyright (C) 2026 ForeverAuras. Licensed under the GNU GPL v2 (see LICENSE).
if not WeakAuras.IsLibsOK() then return end
local L = WeakAuras.L
local _, Private = ...
-- Frames and hooks from this file are timed by the profiler (see Private.TimedAPI).
local CreateFrame, hooksecurefunc, TimedHookScript, C_Timer = Private.TimedAPI("BlizzardAuraDisplay")
local SharedMedia = LibStub("LibSharedMedia-3.0")
local Display = {}
Private.BlizzardAuraDisplay = Display
local pending = setmetatable({}, {__mode = "k"})
-- ForeverAuras (cell chain, dev.49 review): the generation of a display's
-- settings requests (pending[region] writes made for a NEWER intent: a
-- Modify under restrictions, a repair, a handoff), so a build that finishes
-- later (a reserve completed in the background, a held probe) acknowledges
-- only the request it made and leaves a newer one for the paced apply (the
-- saved table may be the same one, so identity alone cannot tell them apart).
-- Marked by MarkRequest at the request sites; read as a stamp.
local requestStamp = setmetatable({}, {__mode = "k"})
-- ForeverAuras (dev.72): frames a chained display's request has waited in
-- the restricted drain for the members after it (ChainOrderWaits); scoped
-- to the request: a new request starts the count afresh.
local chainOrderWaits = setmetatable({}, {__mode = "k"})
local function MarkRequest(region)
  requestStamp[region] = (requestStamp[region] or 0) + 1
  chainOrderWaits[region] = nil
  return requestStamp[region]
end
-- ForeverAuras: the paced drain of `pending` (defined below; ApplyDisplay queues to it).
local draining, drainingNow, DrainPending = false, false, nil
local drainCursor = 0   -- ForeverAuras (dev.74): where the paced drain's walk of the queue resumes (DrainPending)
-- Build dispatch observations for /fa modern. A timer call can return before
-- its callback runs. A scale change can also enter the drain directly.
local buildTrace = { attempted = 0, posted = 0, entered = 0, passes = 0, budgetYields = 0, applies = 0, lastStep = "idle" }
-- ForeverAuras (1.4.8-dev.12, Dan's capture on dev.11: "attempted=60 posted=60
-- entered=59 ... lastStep=timer call returned age=1.4s" with 31 builds
-- pending): the timer call returned and its callback had not run 1.4 seconds
-- later. The queue was then marked running with nothing coming, and every
-- place that starts it looks at that mark first, so nothing started it again
-- (the rows that never came back). Two things follow.
--   Tickets: each scheduled pass carries the number it was posted with, and
--   only the latest number may enter the drain. A pass posted earlier that
--   turns up late does nothing, so a replacement can never double the work.
--   Overdue: a posted pass that has not entered within BUILD_PASS_OVERDUE
--   seconds counts as not coming (a callback is due on the next frame). The
--   places that start the queue then start it as if it were idle, and the
--   display events (below, the "events" frame) do the same when they find
--   work waiting. Nothing polls: this is looked at only when something
--   already asks for the queue, or on an event the addon already handles.
buildTrace.ticket, buildTrace.superseded, buildTrace.restarts = 0, 0, 0
local BUILD_PASS_OVERDUE = 1
local function ScheduleBuildPass()
  buildTrace.attempted = buildTrace.attempted + 1
  buildTrace.at = GetTime()
  buildTrace.lastStep = "requesting timer"
  local ticket = buildTrace.ticket + 1
  buildTrace.ticket = ticket
  buildTrace.dueSince = buildTrace.at
  C_Timer.After(0, function()
    if buildTrace.ticket ~= ticket then
      buildTrace.superseded = buildTrace.superseded + 1
      return
    end
    buildTrace.dueSince = nil
    buildTrace.entered = buildTrace.entered + 1
    DrainPending()
  end)
  buildTrace.posted = buildTrace.posted + 1
  buildTrace.lastStep = "timer call returned"
end
-- Whether the queue may be started: it is not marked running, or it is and
-- its posted pass is overdue (counted as a restart when that is why).
function buildTrace.Idle()
  if not draining then return true end
  local due = buildTrace.dueSince
  if due and GetTime() - due > BUILD_PASS_OVERDUE then
    buildTrace.restarts = buildTrace.restarts + 1
    return true
  end
  return false
end
-- ForeverAuras (combat-reload probe): displays whose first build under
-- restrictions failed; built again, as new, when the restrictions end (the
-- restriction-end handler moves them to pending). Not tried again before.
local retryAfterRestrictions = setmetatable({}, {__mode = "k"})
-- ForeverAuras (dev.70): chained displays built under aura restrictions as
-- their ordinary (one-spot) construction, to be built again as chained when
-- the restrictions end (RestrictionEndHandoff). Separate from the set-aside
-- builds above: these displays are active and healthy meanwhile.
local chainDeferredRetry = setmetatable({}, {__mode = "k"})
-- Whether a build of this display is queued (SecretAuraFlow.lua reads it to tell a live member from an unloaded one).
function Display.IsBuildPending(region) return pending[region] ~= nil end
-- Every Modern display builds this way under restrictions (1.2.0; developed
-- as a probe on the FA Test displays).
local function ProbeEligible(data)
  return type(data) == "table"
end
-- ForeverAuras: the build reports of the 1.2.0 release candidates (timings,
-- button counts and failures, printed to chat behind a saved flag) are
-- retired for the release; the callers stay as the record of what each
-- step learns. The old flag is cleared so it does nothing if still saved.
-- ForeverAuras (dev.64): the reports print again behind a new saved flag,
-- ForeverAurasSaved.rowCellsDebug ("/fa cells debug on|off"; read when a
-- report is made, so no reload): Dan's combat reload of the row cells
-- (dev.63) showed the chained members only after combat, and the stop's
-- reason is in these reports. Printed under pcall: a report may carry a
-- client error text.
-- ForeverAuras (1.3.8, Dan's combat garbage): the reports on the hot paths (every unit refresh,
-- every instance, every target change) formatted their text before this function dropped it, about
-- 4 KB of strings per 40-slot pass with the flag off. Those sites ask BuildReporting() first.
local function BuildReporting()
  return type(ForeverAurasSaved) == "table" and ForeverAurasSaved.rowCellsDebug == true
end
Display.BuildReporting = BuildReporting   -- (the hot sites read it through Display: a review harness runs them as slices)
local function CombatBuildReport(msg)
  if BuildReporting() then
    pcall(print, "|cff88ccff" .. L["FA build:"] .. "|r " .. tostring(msg))
  end
end
Display.BuildReport = CombatBuildReport   -- ForeverAuras (dev.80): the chain's refusals and measurement failures report through it too
do
  -- The saved variables arrive after this file runs: the retired flag is cleared at login.
  local clearFlag = CreateFrame("Frame")
  clearFlag:RegisterEvent("PLAYER_LOGIN")
  clearFlag:SetScript("OnEvent", function(self)
    self:UnregisterAllEvents()
    if type(ForeverAurasSaved) == "table" then ForeverAurasSaved.debugCombatBuild = nil end
  end)
end
-- The frames of a probe build are owned by a ledger, per region, from the
-- moment each is allocated until it is cleaned: every aura container made
-- for the region while the build runs (Display.CreateAuraContainer notes
-- them), the unit glow container, the Missing clip, slot and stage
-- (Display.NoteAllocation), whether or not the constructor that made them
-- got as far as attaching them to the instance. Cleaning is tried at
-- restriction end, on release and before a normal build, independently of
-- whether the display is rebuilt; a frame the client has locked
-- (Display.Locked) is kept for the next try, never taken for cleaned, and
-- a rebuild waits while any is kept. The ledger is weak by region.
local abandonedFrames = setmetatable({}, {__mode = "k"})
-- Called by every allocation of a frame that belongs to an instance; a
-- region being built by the probe (region.faProbeAllocations) keeps the list.
function Display.NoteAllocation(region, frame)
  -- ForeverAuras (dev.35 review): a probe build's list, or the attempt
  -- ledger of an ordinary build's reserve instance (DrainInstanceQueues).
  local list = region and (region.faProbeAllocations or region.faAttemptAllocations)
  if list and frame then list[#list + 1] = frame end
end
local function RetainFrame(region, frame)
  if not frame then return end
  local ledger = abandonedFrames[region] or {}
  abandonedFrames[region] = ledger
  for _, held in ipairs(ledger) do if held == frame then return end end
  ledger[#ledger + 1] = frame
end
local function RetainAllocations(region)
  local list = region.faProbeAllocations
  region.faProbeAllocations = nil
  for _, frame in ipairs(list or {}) do RetainFrame(region, frame) end
end
-- Private duration bindings are not frames and survive container retirement.
-- Keep refused disables on the same cleanup lifetime as abandoned frames.
local abandonedGlowBindings = {}
local function RetireInstanceGlowBindings(region, instance)
  if not Display.DisableGlowBinding then return end
  for _, record in ipairs(instance.buttons or {}) do
    local owner = record.glowBinding
    if owner and owner.binding then
      -- Capture this owner, not the record's possibly replaced future owner.
      local entry = {glowBinding = owner}
      local ok = Display.DisableGlowBinding(entry)
      local held = abandonedGlowBindings[region]
      if not ok then
        held = held or {}
        abandonedGlowBindings[region] = held
        held[owner] = entry
        abandonedFrames[region] = abandonedFrames[region] or {}
      elseif held then
        held[owner] = nil
        if not next(held) then abandonedGlowBindings[region] = nil end
      end
    end
  end
end
-- ForeverAuras (dev.36 review): the frames an instance is known to own, as a
-- set, so an attempt's allocation ledger can tell a frame a kept instance
-- took over from one left unattached (FailReserveAttempt).
local function InstanceFrames(instance, into)
  into = into or {}
  local function add(frame) if frame then into[frame] = true end end
  add(instance.container); add(instance.flowShadow); add(instance.flowMeasure); add(instance.unitGlow and instance.unitGlow.container); add(instance.missingSlot)
  local single = instance.single
  if single then
    add(single.stage)
    local missing = single.missing
    if missing then add(missing.container); add(missing.clip); add(missing.statusFrame); add(missing.presence); add(missing.flowShadow) end
  end
  for _, entry in pairs(instance.flowRemainSlots or {}) do add(entry.holder) end
  return into
end
-- ForeverAuras (dev.37 review): the ONE ledger-finalization rule for a
-- reserve attempt's allocations (queue.ledger, filled by NoteAllocation):
-- at every terminal or discard transition (failure, success, queue replaced
-- by a new apply, stale/inactive disposal in the drain, editor flush,
-- release), each frame allocated during the attempt that no surviving
-- instance owns (InstanceFrames) is retained for cleaning; frames a kept
-- instance owns are untouched. A pause for the frame budget keeps the
-- ledger. Success is not proof of ownership: EnsureMissing allocates a
-- presence sibling, catches its refusal and returns without attaching it.
local function ReconcileLedger(region, queue)
  local native = region and region.blizzardAuraDisplay
  if region then region.faAttemptAllocations = nil end
  local ledger = queue and queue.ledger
  if not ledger then return end
  queue.ledger = nil
  local kept = {}
  for _, instance in ipairs(native and native.instances or {}) do InstanceFrames(instance, kept) end
  for _, frame in ipairs(ledger) do if not kept[frame] then RetainFrame(region, frame) end end
end
-- The frames an instance is known to own (the allocation list covers a
-- build's own; an instance kept from an earlier build has none there).
local function RetainInstanceFrames(region, instance)
  RetireInstanceGlowBindings(region, instance)
  RetainFrame(region, instance.container)
  RetainFrame(region, instance.flowShadow)
  RetainFrame(region, instance.flowMeasure)   -- ForeverAuras (dev.78): the end measurement's container
  RetainFrame(region, instance.unitGlow and instance.unitGlow.container)
  RetainFrame(region, instance.missingSlot)
  local single = instance.single
  if single then
    RetainFrame(region, single.stage)
    local missing = single.missing
    if missing then
      RetainFrame(region, missing.container)
      RetainFrame(region, missing.clip)
      RetainFrame(region, missing.statusFrame)
      RetainFrame(region, missing.presence)
      RetainFrame(region, missing.flowShadow)
    end
  end
end
local function CleanFrame(frame)
  if Display.Locked(frame) then return false end
  return pcall(function()
    if frame.SetEnabled then frame:SetEnabled(false) end
    frame:Hide()
    Display.RetireFrame(frame)
  end)
end
-- Cleans what it can; returns true when nothing is left in the ledger.
-- ForeverAuras (1.4.8-dev.8, Astra's dev.7 recovery review): a stopped build's
-- retirement steps that were refused when it was stopped (AbandonProbeBuild
-- keeps them on region.faRetireOwed) are tried again here first, and count
-- as part of the ledger: while any is still owed this returns false and the
-- ledger stays, so nothing is built in the display's place meanwhile (every
-- caller that builds asks this function or the ledger first). A refusal
-- that raises is a step not done yet, never an error out of the cleanup.
local function CleanAbandoned(region)
  local owed = region.faRetireOwed
  if owed then
    if owed.spine and (not Display.ReleaseChainSpine or pcall(Display.ReleaseChainSpine, owed.spine)) then owed.spine = nil end
    for _, key in ipairs({"alpha", "bindings"}) do
      local left = {}
      for _, instance in ipairs(owed[key] or {}) do
        local done
        if key == "alpha" then done = not Display.CancelPendingListAlpha or pcall(Display.CancelPendingListAlpha, instance)
        else done = pcall(RetireInstanceGlowBindings, region, instance) end
        if not done then left[#left + 1] = instance end
      end
      owed[key] = #left > 0 and left or nil
    end
    if owed.allocations and pcall(RetainAllocations, region) then owed.allocations = nil end
    if next(owed) == nil then region.faRetireOwed, owed = nil, nil end
  end
  local list = abandonedFrames[region]
  local bindings = abandonedGlowBindings[region]
  if not list and not bindings and not owed then return true end
  if bindings then
    for owner, entry in pairs(bindings) do
      local ok, disabled = pcall(Display.DisableGlowBinding, entry)
      if ok and disabled then bindings[owner] = nil end
    end
    if not next(bindings) then abandonedGlowBindings[region], bindings = nil, nil end
  end
  local kept = {}
  for _, frame in ipairs(list or {}) do
    if not CleanFrame(frame) then kept[#kept + 1] = frame end
  end
  abandonedFrames[region] = (#kept > 0 or bindings or owed) and kept or nil
  return #kept == 0 and bindings == nil and owed == nil
end
-- Containers locked in combat: hidden, or given their units, once it ends.
local lockedHide = setmetatable({}, {__mode = "k"})
local lockedUnits = setmetatable({}, {__mode = "k"})
-- ForeverAuras (1.3.6-dev.10, Astra's nameplate combat-end review): the unit
-- tokens a display still owes a refresh for, per region, when a targeted unit
-- event (a plate added or removed, a plate changing side) met a container the
-- client would not let the addon touch. Before, that refusal marked the whole
-- region (lockedUnits) and the restriction-end drain refreshed all its slots
-- (40 for a nameplate display) for one plate's worth of work. lockedUnits
-- keeps its meaning for refusals that concern the whole display (geometry,
-- erasers, status, a full refresh).
local pendingTokens = setmetatable({}, {__mode = "k"})
-- A frame callback can queue the same token again during its own repair.
-- Store a sequence number instead of a flag. No new tables per refresh.
Display.refreshTokenSerial = 0
local pendingSounds = {}
local activeRegions = {}
local plateObservers, plateNameObservers
local statusObservers
-- ForeverAuras: the active Modern displays, for the Missing veil across
-- loading screens (SecretAuraSingle.lua, Display.SettleMissing).
function Display.ActiveRegions() return pairs(activeRegions) end
-- For the hitch report: how many Modern displays are active and how many
-- native aura containers they hold (shown ones counted separately).
function Display.CountContainers()
  local displays, containers, shown = 0, 0, 0
  for region in pairs(activeRegions) do
    displays = displays + 1
    local native = region.blizzardAuraDisplay
    for _, instance in ipairs(native and native.instances or {}) do
      containers = containers + 1
      if instance.visible then shown = shown + 1 end
    end
  end
  if Display.CountGroupResults then
    local active, allocated, enabled = Display.CountGroupResults()
    displays, containers, shown = displays + active, containers + allocated, shown + enabled
  end
  return displays, containers, shown
end
local unitGlowFrameLevel = 8

Display.units = {
  player = L["Player"], target = L["Target"], focus = L["Focus"], pet = L["Pet"], mouseover = L["Mouseover"],
  targettarget = L["Target of Target"], focustarget = L["Target of Focus"], pettarget = L["Pet Target"], group = L["Smart Group"],
  party = L["Party"], raid = L["Raid"], boss = L["Boss"], arena = L["Arena"], nameplate = L["Nameplate"],
  member = L["Specific Unit"],
}

local specificUnitPatterns = {
  {"^party[1-4]$", "party"}, {"^partypet[1-4]$", "party"},
  {"^raid(%d+)$", "raid", 40}, {"^raidpet(%d+)$", "raid", 40},
  {"^boss[1-8]$", "boss"}, {"^arena[1-5]$", "arena"},
}

function Display.SpecificUnit(trigger)
  local text = type(trigger) == "table" and type(trigger.specificUnit) == "string" and trigger.specificUnit:lower():match("^%s*(%S+)%s*$")
  if not text then return end
  for _, pattern in ipairs(specificUnitPatterns) do
    local number = text:match(pattern[1])
    if number then
      local n = tonumber(number)
      if not pattern[3] or (n and n >= 1 and n <= pattern[3]) then return text, pattern[2] end
    end
  end
end

function Display.UnitCategory(trigger)
  if type(trigger) ~= "table" then return end
  if trigger.unit == "member" then return select(2, Display.SpecificUnit(trigger)) end
  return trigger.unit
end

Display.booleanFilters = {
  {"isFromPlayerOrPlayerPet", L["Cast by a Player"], L["Auras cast by any player or player pet, not only yours. For your own auras, use Own Only."]},
  {"canApplyAura", L["Can Apply Aura"], L["Auras Blizzard says your character can apply."]},
  {"isStealable", L["Is Stealable"], L["Buffs that can be stolen with abilities such as Spellsteal."]},
  {"isBossAura", L["Is Boss Aura"], L["Auras Blizzard identifies as boss auras."]},
  {"isRoleAura", L["Role aura"], L["Auras Blizzard marks as relevant to your role."]},
  {"isBossOrRoleAura", L["Boss or role aura"], L["Auras Blizzard identifies as boss auras or marks as relevant to your role."]},
  {"isPriorityAura", L["Priority debuff"], L["Debuffs Blizzard marks as high priority."]},
  {"nameplateShowAll", L["Marked for all nameplates"], L["Auras Blizzard marks for display on all nameplates."]},
  {"nameplateShowPersonal", L["Marked for personal debuff display"], L["Auras Blizzard marks for its personal-debuff display on nameplates."]},
}

-- The saved Aura (Modern) trigger that drives the display. Options write to
-- this table; GetTrigger below may return a working copy.
-- A cut that starts between screen pixels redraws what it holds blurred; the
-- engine rounds it to whole pixels, also where its place cannot be read.
function Display.ClipChildren(frame)
  frame:SetClipsChildren(true)
  if frame.SetRoundLayoutToNearestPixel then frame:SetRoundLayoutToNearestPixel(true) end
end

function Display.GetSavedTrigger(data)
  if not data or type(data.triggers) ~= "table" then return end
  local source = data.progressSource and data.progressSource[1] or -1
  if source == 0 then return end
  if source < 0 then source = data.triggers.activeTriggerMode or -1 end
  if source < 0 then source = (Private.GetActiveTriggerFor and Private.GetActiveTriggerFor(data.id)) or 1 end
  local entry = data.triggers[source]
  local trigger = type(entry) == "table" and entry.trigger
  if trigger and trigger.type == "secretAura" then return trigger end
end

local function WithoutDisplayFilters(trigger)
  trigger = CopyTable(trigger)
  trigger.processedAuraType = nil
  if trigger.sortMethod == "UnitFrameDebuff" then trigger.sortMethod = "Default" end
  for _, field in ipairs(Display.processingOptions) do trigger[field[1]] = nil end
  return trigger
end

function Display.GetTrigger(data, displayFilters)
  local trigger = Display.GetSavedTrigger(data)
  if trigger then
    if displayFilters then
      return WithoutDisplayFilters(trigger)
    end
    -- ForeverAuras (1.4.3-dev.7, combat garbage review): "any" is the classification every
    -- new Aura (Modern) trigger is saved with, and it means no classification
    -- (HasAdditionalFilters reads it the same as none). It was copied away here like a real
    -- one, so nearly every call made a full copy of the trigger (about 1.5 KB), and this is
    -- called per display on every nameplate, target and unit event. "any" now returns the
    -- saved trigger as an unset classification always has; only a real classification or
    -- the unit-frame debuff order still gets the stripped copy.
    if (trigger.processedAuraType and trigger.processedAuraType ~= "any") or trigger.sortMethod == "UnitFrameDebuff" then
      trigger = CopyTable(trigger)
      trigger.processedAuraType = nil
      if trigger.sortMethod == "UnitFrameDebuff" then trigger.sortMethod = "Default" end
    end
    return trigger
  end
end

function Display.HasTrigger(data)
  for _, entry in ipairs(data and data.triggers or {}) do
    if type(entry) == "table" and entry.trigger and entry.trigger.type == "secretAura" then return true end
  end
  return false
end

function Display.UsesNameplates(data)
  -- ForeverAuras (1.4.3-dev.7): only the unit is read, which the stripped copy never changes.
  local trigger = Display.GetSavedTrigger(data)
  return Display.ModeUsesNameplates(data, trigger and trigger.unit)
end

function Display.ModeUsesNameplates(data, mode)
  return mode == "nameplate" or data.anchorFrameType == "NAMEPLATE"
end

local function HasNativeSoundAction(data)
  local actions = data and data.actions
  return actions and ((actions.start and actions.start.do_sound) or (actions.finish and actions.finish.do_sound)
    or (actions.stack and actions.stack.do_sound))
end

do
  -- UNIT_TARGET names the owner of the changing target, while the other
  -- three events can also change the unit's own binding.
  Display.fixedBindingModes = {
    PLAYER_TARGET_CHANGED = {target = true, targettarget = true},
    PLAYER_FOCUS_CHANGED = {focus = true, focustarget = true},
    UPDATE_MOUSEOVER_UNIT = {mouseover = true},
    target = {targettarget = true}, focus = {focustarget = true}, pet = {pettarget = true},
  }
  local fixedBindingObservers, bindingEventsForMode = {}, {}
  local weakKeys = {__mode = "k"}
  local bindingViews = {}
  fixedBindingObservers.UNIT_FACTION = setmetatable({}, weakKeys)
  for key, modes in pairs(Display.fixedBindingModes) do
    local observers = setmetatable({}, weakKeys)
    fixedBindingObservers[key] = observers
    for mode in pairs(modes) do
      local sets = bindingEventsForMode[mode] or {}
      bindingEventsForMode[mode] = sets
      sets[#sets + 1] = observers
    end
  end
  function Display.FixedBindingObservers(event, unit)
    return fixedBindingObservers[event == "UNIT_TARGET" and unit or event]
  end

  -- Refreshing an icon can synchronously hide a frame. A hook on that frame
  -- may edit or unload a different aura before this event reaches it.
  local function NextBinding(view, previous)
    local region = next(view.members, previous)
    while region and not view.live[region] do
      region = next(view.members, region)
    end
    return region
  end

  function Display.UnitObserverPairs(bindings, fallback)
    if not bindings then return pairs(fallback) end
    local view = bindingViews[bindings]
    if not view then
      local members = setmetatable({}, weakKeys)
      for region in pairs(bindings) do members[region] = true end
      view = {members = members, live = bindings}
      bindingViews[bindings] = view
    end
    return NextBinding, view
  end

  local function SetBinding(observers, region, wanted)
    if observers[region] ~= wanted then
      observers[region] = wanted
      bindingViews[observers] = nil
    end
  end

  -- A saved alternative can become the progress source between events. Keep
  -- potential watchers in these indexes; dispatch checks the current trigger.
  function Display.IndexPlateObserver(region, data)
    local wanted
    local place = data.anchorFrameType == "NAMEPLATE"
    local names
    local sound = HasNativeSoundAction(data)
    for _, entry in pairs(data.triggers or {}) do
      local t = type(entry) == "table" and entry.trigger
      if type(t) == "table" and t.type == "secretAura" then
        local bindings = bindingEventsForMode[t.unit]
        if bindings then
          wanted = wanted or {}
          for _, observers in ipairs(bindings) do wanted[observers] = true end
        end
        -- Faction changes can affect hostility and sound eligibility.
        -- Include every potential source, even a currently inactive one.
        local eligible = Display.UsesUnitEligibility(t)
        if eligible then
          wanted = wanted or {}
          wanted[fixedBindingObservers.UNIT_FACTION] = true
        end
        place = place or t.unit == "nameplate" or (sound and eligible)
        names = names or t.unit == "group" or t.unit == "party" or t.unit == "raid"
          or t.useUnitClass or (t.unit == "member" and t.useUnitNames)
      end
    end
    for _, observers in pairs(fixedBindingObservers) do
      SetBinding(observers, region, wanted and wanted[observers])
    end
    plateObservers[region] = place and true or nil
    plateNameObservers[region] = names and true or nil
  end

  function Display.RemoveUnitObservers(region)
    plateObservers[region], plateNameObservers[region] = nil, nil
    for _, observers in pairs(fixedBindingObservers) do SetBinding(observers, region, nil) end
  end
end

-- Only capture commands call this, at the first player flag of an interval.
-- All tokens include friendlies. Count FA's intended bindings separately.
-- Neither count inspects a native button or claims a refresh ran.
function Private.TracePlateCounts()
  local accessor = Private.memoryRootAccessors and Private.memoryRootAccessors["GenericTrigger: nameplateExists"]
  if not accessor then return end
  local units, bound = 0, 0
  for _, exists in pairs(accessor()) do if exists == true then units = units + 1 end end
  for region in pairs(plateObservers or activeRegions) do
    local native = region.blizzardAuraDisplay
    if native and native.active and native.appliedTrigger and native.appliedTrigger.unit == "nameplate"
        and native.instances then
      for i = 1, #native.instances do
        local instance = native.instances[i]
        if instance.visible == true and not instance.previewMuted and not instance.retainedMuted then
          bound = bound + 1
        end
      end
    end
  end
  return units, bound
end

local function InitPlateObservers()
  if not plateObservers then
    local weakKeys = {__mode = "k"}
    plateObservers = setmetatable({}, weakKeys)
    plateNameObservers = setmetatable({}, weakKeys)
    for region in pairs(activeRegions) do Display.IndexPlateObserver(region, region.blizzardAuraDisplay.data) end
  end
end

-- A later progress-source switch can make any saved Modern trigger active.
-- Group class filters also use status events to finish binding late arrivals.
local function IndexStatusObserver(region, data)
  if data and type(data.triggers) == "table" then
    for _, entry in pairs(data.triggers) do
      local trigger = type(entry) == "table" and entry.trigger
      if type(trigger) == "table" and trigger.type == "secretAura" and (trigger.ignoreDead or trigger.ignoreDisconnected
        or trigger.ignoreInvisible or (trigger.unit == "group" and trigger.useUnitClass)) then
        statusObservers[region] = true
        return
      end
    end
  end
  statusObservers[region] = nil
end

local function IsNameplateFilter(key)
  return key == "nameplateShowAll" or key == "nameplateShowPersonal"
end
Display.dispelTypes = {Magic = L["Magic"], Curse = L["Curse"], Disease = L["Disease"], Poison = L["Poison"], Bleed = L["Bleed"], [""] = L["Enrage"]}
Display.nativeFilters = {
  {L["PLAYER"], L["Own Only"], L["Auras cast by you, your pet or your vehicle."]},
  {L["RAID"], L["Can apply / dispel"], L["Buffs you can apply, or debuffs you can dispel."]},
  {L["CANCELABLE"], L["Cancelable"], L["Auras that the player can cancel."]},
  {L["EXTERNAL_DEFENSIVE"], L["External defensive"], L["Auras Blizzard classifies as external defensives."]},
  {L["CROWD_CONTROL"], L["Crowd control"], L["Auras with a crowd-control effect, such as a stun or fear."]},
  {L["RAID_IN_COMBAT"], L["Shown on raid frames in combat"], L["Auras flagged by Blizzard for raid-frame display in combat."]},
  {L["RAID_PLAYER_DISPELLABLE"], L["Dispellable by someone in your raid"], L["Includes helpful enrages on enemies."]},
  {L["BIG_DEFENSIVE"], L["Big defensive"], L["Auras Blizzard classifies as big defensives."]},
  {L["IMPORTANT"], L["Important aura"], L["Blizzard's important-aura flag, including non-stealable enemy buffs shown on nameplates."]},
  {L["DISPELLABLE"], L["Dispellable"], L["Dispellable regardless of your or your raid's current abilities."]},
}

do
  local buffOnly = {CANCELABLE=true, EXTERNAL_DEFENSIVE=true, BIG_DEFENSIVE=true, IMPORTANT=true, isStealable=true}
  local debuffOnly = {CROWD_CONTROL=true, isPriorityAura=true, isBossAura=true, isRoleAura=true, isBossOrRoleAura=true}
  function Display.FilterApplies(key, trigger)
    return not (buffOnly[key] and trigger.debuffType ~= "HELPFUL") and not (debuffOnly[key] and trigger.debuffType ~= "HARMFUL")
  end
end

local function FilterString(trigger)
  local selected = trigger.nativeFilters
  local nameplateOnly = trigger.includeNameplateOnly and trigger.unit == "nameplate"
  if not selected and not nameplateOnly and type(trigger.debuffType) == "string" then
    return trigger.debuffType
  end
  local filters = {trigger.debuffType}
  for _, field in ipairs(Display.nativeFilters) do
    local value
    if selected then value = selected[field[1]] end
    if value ~= nil and Display.FilterApplies(field[1], trigger) then filters[#filters + 1] = (value and "" or "!") .. field[1] end
  end
  if nameplateOnly then filters[#filters + 1] = "INCLUDE_NAME_PLATE_ONLY" end
  return table.concat(filters, "|")
end
Display.sortMethods = {
  Default = L["Blizzard default"], BigDefensive = L["Big defensives"], UnitFrameDebuff = L["Blizzard debuff order"],
  ImportantOnly = L["Importance only"], Expiration = L["Remaining time (Blizzard priority)"],
  ExpirationOnly = L["Remaining time"], Name = L["Name (Blizzard priority)"], NameOnly = L["Name"],
  AuraInstanceIDOnly = L["Order applied"],
}
Display.processedTypes = {any = L["Any (no classification)"], Buff = L["Buff"], Debuff = L["Debuff"], Dispel = L["Dispellable raid debuff"]}
Display.processingOptions = {
  {"displayOnlyDispellableDebuffs", L["Use dispellable-debuff classification"]},
  {"ignoreBuffs", L["Ignore buff classification"]},
  {"ignoreDebuffs", L["Ignore debuff classification"]},
  {"ignoreDispelDebuffs", L["Ignore dispel classification"]},
}

-- Spell Lists: a trigger can take its spell IDs (and a name, icon and label)
-- from a list another aura sets at run time with
-- ForeverAuras.SetAuraSpellList(key, list) (SecretAuraTrigger.lua), so a few
-- displays can stand in for many: a backend assigns one item per display from
-- its own options. An unset or empty list matches nothing.
Display.spellLists = {}
function Display.UsesSpellList(trigger)
  return type(trigger) == "table" and type(trigger.secretSpellList) == "string" and trigger.secretSpellList ~= ""
end
function Display.SpellList(trigger)
  return Display.UsesSpellList(trigger) and Display.spellLists[trigger.secretSpellList] or nil
end

function Display.UsesSpellIDs(trigger)
  if Display.UsesSpellList(trigger) then return true end
  return trigger.secretUseSpellIDs ~= false and (#(trigger.auraspellids or {}) > 0 or trigger.secretUseSpellIDs == true)
end

-- Keep the original exact-ID flag and storage unchanged for existing auras.
function Display.UsesRankSpellIDs(trigger)
  return trigger.secretUseRankSpellIDs == true
end

function Display.GetSpellIDs(trigger, expandRanks)
  local ids, seen = {}, {}
  local function Add(value)
    local id = tonumber(value)
    if id and id > 0 and id < 2147483647 and id == math.floor(id) and not seen[id] then
      seen[id] = true; ids[#ids + 1] = id
    end
  end
  if Display.UsesRankSpellIDs(trigger) then
    for _, value in ipairs(trigger.auraRankSpellIDs or {}) do
      local id = tonumber(value)
      if id and id > 0 and id < 2147483647 and id == math.floor(id) then
        Add(id)
        if expandRanks then
          for _, rankID in ipairs(Private.GetAuraSpellRanks(id) or {}) do Add(rankID) end
        end
      elseif type(value) == "string" and value ~= "" and Private.SpellIDsByName then
        -- ForeverAuras: an aura name typed into Name(s), as in Aura (Legacy):
        -- every spell ID with that name (its ranks and variants share it).
        for _, nameID in ipairs(Private.SpellIDsByName(value) or {}) do Add(nameID) end
      end
    end
  end
  local list = Display.SpellList(trigger)
  if list then
    for _, value in ipairs(list.spellIDs) do Add(value) end
  end
  -- Same name: every spell ID with the same name as a Spell ID(s) or Spell
  -- List selection (hidden ranks and server variants missing from the rank
  -- data), from the client's own spell data (Private.SameNameSpellIDs,
  -- SecretAuraRanks.lua). Exact Spell ID(s) are exact, as in Aura (Legacy):
  -- they are added after the expansion so no name is taken from them.
  if expandRanks and Display.UsesNames(trigger) and Private.SameNameSpellIDs then
    local selected = {}
    for index, id in ipairs(ids) do selected[index] = id end
    for _, id in ipairs(selected) do
      for _, same in ipairs(Private.SameNameSpellIDs(id) or {}) do Add(same) end
    end
  end
  if Display.UsesSpellIDs(trigger) then
    for _, value in ipairs(trigger.auraspellids or {}) do Add(value) end
  end
  return ids
end

-- Same-name matching applies to Spell ID(s) and Spell Lists, as Aura (Legacy)
-- matches by name; Exact Spell ID(s) match only the IDs entered.
function Display.UsesNames(trigger)
  return type(trigger) == "table" and (Display.UsesRankSpellIDs(trigger) or Display.UsesSpellList(trigger))
end

function Display.UsesExcludedSpellIDs(trigger)
  return trigger.secretUseExcludedSpellIDs ~= false and (#(trigger.excludedAuraSpellIDs or {}) > 0 or trigger.secretUseExcludedSpellIDs == true)
end

function Display.HasAdditionalFilters(trigger, allowSource)
  -- A shared player row passes the source filter string and the caster
  -- predicate to each native group independently. Keep false (negated)
  -- distinct from unset. Other readers still require plain selectors.
  local native = trigger.nativeFilters
  if native then
    local key = next(native)
    if key ~= nil and (not allowSource or key ~= "PLAYER" or type(native.PLAYER) ~= "boolean"
      or next(native, key) ~= nil) then return true end
  end
  if Display.UsesExcludedSpellIDs(trigger) or next(trigger.includeDispelTypes or {})
    or next(trigger.excludeDispelTypes or {}) or Display.TotalFilter(trigger) ~= nil
    or (trigger.processedAuraType and trigger.processedAuraType ~= "any") then return true end
  for _, field in ipairs(Display.booleanFilters) do
    local key = field[1]
    if trigger[key] ~= nil and (not IsNameplateFilter(key) or trigger.unit == "nameplate")
      and not (allowSource and key == "isFromPlayerOrPlayerPet" and type(trigger[key]) == "boolean") then return true end
  end
  return false
end

-- Elements are ordered back to front, independently of the aura's frame strata.
function Display.Elements(settings)
  if not settings.elements then
    settings.elements = {"border"}
    if settings.glow then table.insert(settings.elements, "glow") end
    if settings.duration ~= false then table.insert(settings.elements, "duration") end
    if settings.stacks ~= false then table.insert(settings.elements, "stack") end
    if settings.label and settings.label ~= "" then table.insert(settings.elements, "label") end
  end
  return settings.elements
end

-- The holder of everything FA draws on a button besides the icon and
-- cooldown (borders, texts, glows, condition highlights). A Start animation
-- only reaches the icon and cooldown Blizzard draws, so the holder fades in
-- over the animation instead (BuildAuraAnimation).
-- ForeverAuras: the frame a button's artwork is anchored to: its box
-- (BuildButton), the same rectangle as the button unless a Grid member's own
-- X/Y Offset moves it (SetBoxOffset); the button itself where there is no box
-- (editor samples, SecretAuraPreview.lua).
function Display.Box(native)
  return native.box or native.button
end

-- ForeverAuras: moves a button's artwork by (x, y) inside the button, for a
-- Grid member's own X/Y Offset: the client places the button in its cell and
-- the artwork is drawn offset from it, so other members' cells do not move.
-- Only on buttons built with a box; a locked box (made under aura
-- restrictions) is left as it is. Returns true when the offset is in place
-- (applied now, or already so), false when the client refused it, so the
-- Grid's completion accounting sees a refused offset (dev.5 review).
function Display.SetBoxOffset(native, x, y)
  local box = native.box
  if not box then return true end
  x, y = tonumber(x) or 0, tonumber(y) or 0
  if native.boxX == x and native.boxY == y then return true end
  -- The memo is dropped before the anchors are touched and set only once
  -- both points are in place: a refusal between the two leaves a box with
  -- no anchors, which no earlier offset may be taken to describe (dev.6 review).
  native.boxX, native.boxY = nil, nil
  local ok = pcall(function()
    box:ClearAllPoints()
    box:SetPoint("TOPLEFT", native.button, "TOPLEFT", x, y)
    box:SetPoint("BOTTOMRIGHT", native.button, "BOTTOMRIGHT", x, y)
  end)
  if ok then native.boxX, native.boxY = x, y end
  return ok
end

function Display.ElementHolder(native)
  if not native.elements then
    native.elements = CreateFrame("Frame", nil, native.gateClip or native.button)
    native.elements:SetAllPoints(Display.Box(native))
    native.elements:EnableMouse(false)
  end
  return native.elements
end

local function ElementFrame(native, key)
  native.elementFrames = native.elementFrames or {}
  if not native.elementFrames[key] then
    -- Icons: every element lives in the Total Duration gate clip (SecretAuraSingle.lua).
    -- The icon's own frame hangs on the clip; the rest on the elements holder.
    local frame = CreateFrame("Frame", nil, key == "sharedBase" and (native.gateClip or native.button) or Display.ElementHolder(native))
    frame:SetAllPoints(Display.Box(native))
    frame:EnableMouse(false)
    native.elementFrames[key] = frame
  end
  return native.elementFrames[key]
end

function Display.Migrate(data)
  if Display.InvalidateGroupMatchOptions then Display.InvalidateGroupMatchOptions(data) end
  local legacy = data.blizzardAuraDisplay
  -- The first per-member Auto-Clone preview stored the choice among style
  -- settings. Keeping the old key there splits otherwise identical sorted rows.
  if type(legacy) == "table" and legacy.flowOne ~= nil then
    if data.flowOne == nil and legacy.flowOne == true then data.flowOne = true end
    -- A saved or imported setting table can be shared by two displays.
    local settings = {}
    for key, value in pairs(legacy) do
      if key ~= "flowOne" then settings[key] = value end
    end
    -- A dev-only count by itself is no evidence of an old appearance.
    legacy = next(settings) and settings or nil
    data.blizzardAuraDisplay = legacy
    Display.ForgetAppearanceKey(data)
  end
  if data.blizzardAuraDisplay and data.blizzardAuraDisplay.enabled and data.triggers and #data.triggers == 1
    and data.triggers[1].trigger.type == "aura2" then
    data.triggers[1].trigger.type = "secretAura"
    data.blizzardAuraDisplay.enabled = nil
  end
  for _, entry in ipairs(data.triggers or {}) do
    if type(entry) == "table" and entry.trigger and entry.trigger.type == "secretAura" then
      entry.trigger.unit = entry.trigger.unit or "player"
      entry.trigger.debuffType = entry.trigger.debuffType or "HELPFUL"
      entry.trigger.auraspellids = entry.trigger.auraspellids or {}
      entry.trigger.useExactSpellId = true
      entry.trigger.onlyMaw = nil
      -- Settings from pre-release test builds (SecretAuraSingle.lua).
      Display.MigrateSingle(data, entry.trigger)
      -- Maximum Duration becomes Total Duration.
      Display.MigrateTotal(entry.trigger)
      data.blizzardAuraDisplay = data.blizzardAuraDisplay or {}
      data.blizzardAuraDisplay.enabled = nil
    end
  end
  if Display.HasTrigger(data) then
    Display.MigrateAppearance(data, legacy)
    for _, element in ipairs(data.subRegions or {}) do
      if element.type == "subtext" then
        if element.text_alpha == nil then element.text_alpha = 1 end
        if element.text_anchorXOffset == nil then element.text_anchorXOffset = element.anchorXOffset or 0 end
        if element.text_anchorYOffset == nil then element.text_anchorYOffset = element.anchorYOffset or 0 end
      end
    end
    Display.MigrateSounds(data)
    data.blizzardAuraDisplay.soundSpellIDs = nil
    data.blizzardAuraDisplay.soundIgnoreDisplayFilters = nil
  end
end

-- ForeverAuras: Texture displays draw on the aura button too (a plain
-- texture shown with the aura; SecretAuraAppearance.lua, StyleAppearance).
local eligibleTypes = {icon = true, aurabar = true, text = true, progresstexture = true, texture = true}
Display.eligibleTypes = eligibleTypes
function Display.Eligible(data)
  return data and eligibleTypes[data.regionType] == true and Display.GetSavedTrigger(data) ~= nil
end

function Display.Enabled(data)
  return Display.Eligible(data)
end

local function UnitCount(unit)
  if unit == "group" or unit == "raid" or unit == "nameplate" then return 40 end
  if unit == "party" or unit == "arena" then return 5 end
  if unit == "boss" then return 10 end
  return 1
end

local groupModes = {group = true, party = true, raid = true}

-- "PlayersAndPets" or "PetsOnly" when a group trigger includes pets, else nil.
function Display.IncludesPets(trigger)
  if type(trigger) ~= "table" or not trigger.useIncludePets or not groupModes[trigger.unit] then return end
  return trigger.includePets == "PetsOnly" and "PetsOnly" or "PlayersAndPets"
end

local function PetToken(token)
  if token == "player" then return "pet" end
  local kind, index = token:match("^(%a+)(%d+)$")
  if kind == "party" or kind == "raid" then return kind .. "pet" .. index end
end

local function Capacity(trigger, data)
  -- Missing and Always watch exactly one unit token, except on unit frames and
  -- nameplates. (Remaining Time on Icons is validated to single units, which
  -- give 1 below; on other display types it is a list.)
  if Display.ShowOn and Display.ShowOn(trigger) ~= "showOnActive"
    and not (data and Display.UnitPlacedMissing and (Display.UnitPlacedMissing(data, trigger)
      or Display.ScreenMemberMissing(data, trigger))) then return 1 end
  local count = UnitCount(trigger.unit)
  if Display.IncludesPets(trigger) == "PlayersAndPets" then count = count * 2 end
  return count
end

-- ForeverAuras (memory): how many lists a display for a group prepares. The client
-- makes ten buttons with every list, and none is ever given back. Lists for 40
-- members in a raid of ten were three quarters of all buttons in the session, and
-- of the memory. The group there is now gets its lists, and some more so that
-- somebody can join during a fight. The number grows with the group (GrowReserve,
-- ListsShort), it never shrinks. Pets and nameplates come in any number, and the
-- rows of a permanent list are measured once for all: those keep the full number.
-- (fields, not locals: this file is at the limit of 200)
function Display.PreparedMembers()
  if not IsInRaid() then return 5 end
  local size = GetNumGroupMembers()
  if issecretvalue(size) or type(size) ~= "number" then return 40 end
  return math.min(40, math.ceil(size / 5) * 5 + 5)
end
function Display.ReserveTotal(trigger, data, native)
  local total = Capacity(trigger, data)
  if total <= 5 or not groupModes[trigger.unit] or Display.IncludesPets(trigger) or native and native.permanentBars then return total end
  return math.min(total, Display.PreparedMembers())
end

local function MatchesUnitName(trigger, unit)
  if not trigger.useUnitNames then return true end
  local name = Private.ExecEnv.UnitName(unit)
  if issecretvalue(name) or not name then return false end
  name = strlower(name)
  for _, wanted in ipairs(trigger.unitNames or {}) do
    if name == strlower(wanted) then return true end
  end
  return false
end

-- Filter by Hostility, as on Aura (Legacy) (same useHostility/hostility
-- fields): nameplate tokens cover friends and enemies alike, and a target,
-- focus, mouseover, target-of or specific unit can be either side. True when
-- the unit's side matches; a side the client hides (a secret answer) passes.
-- Units the filter is offered for (SecretAuraTriggerOptions.lua shows it for these).
Display.hostilityUnits = {nameplate = true, target = true, focus = true, mouseover = true,
  targettarget = true, focustarget = true, pettarget = true, member = true}
-- Units a class filter is offered for besides groups: those that can be a player.
Display.classUnits = {nameplate = true, target = true, focus = true, mouseover = true,
  targettarget = true, focustarget = true, pettarget = true, member = true, arena = true}
function Display.UsesHostility(trigger)
  return type(trigger) == "table" and Display.hostilityUnits[trigger.unit] == true and trigger.useHostility == true
end
function Display.HostilityMatches(trigger, unit)
  if not unit or not Display.UsesHostility(trigger) then return true end
  local hostile = UnitCanAttack("player", unit)
  if issecretvalue(hostile) then return true end
  return (hostile == true) == (trigger.hostility ~= "friendly")
end

-- Class filter (useUnitClass/unitClass): offered for groups and for units
-- that can be a player (Display.classUnits). UnitClass stays readable for
-- group members; a hidden answer fails the filter rather than guessing.
-- A group pet is judged by its owner (the roster entry the filter selected).
local function Controlling(unit)
  return WeakAuras.petUnitToUnit and WeakAuras.petUnitToUnit[unit] or unit
end

local function ClassMatches(trigger, unit)
  if not trigger.useUnitClass then return true end
  if not (groupModes[trigger.unit] or Display.classUnits[trigger.unit]) then return true end
  unit = Controlling(unit)
  local ok, _, class = pcall(UnitClass, unit)
  if not ok or issecretvalue(class) or type(class) ~= "string" then return false, true end
  return (trigger.unitClass or {})[class] == true
end

local function ClassFilteredGroupFrame(data, trigger)
  return trigger and trigger.unit == "group" and trigger.useUnitClass
    and not (trigger.useUnitRoles or trigger.useUnitNames or trigger.ignoreSelf or Display.IncludesPets(trigger))
    and Display.FlowFrameMode(data) == "UNITFRAME"
end

-- Ignore Self: the player's own token (its pet follows in a group, as pets
-- are added after the filter). The client's own UnitIsUnit is asked, not the
-- cached compatibility wrapper, so a changed token never inherits an answer;
-- a hidden answer counts as not self.
local function IsSelf(trigger, unit)
  if not trigger.ignoreSelf then return false end
  if not (groupModes[trigger.unit] or Display.hostilityUnits[trigger.unit]) then return false end
  unit = Controlling(unit)
  local ok, isSelf = pcall(UnitIsUnit, "player", unit)
  return ok and not issecretvalue(isSelf) and isSelf == true
end

-- Whether a bound unit may draw (and sound) for this trigger: hostility,
-- class and self, as the options offer them for the trigger's unit. Group
-- tokens were already filtered by UnitTokens; this is what judges single
-- units and nameplates in their slots.
function Display.UnitEligible(trigger, unit)
  if not unit or type(trigger) ~= "table" then return true end
  return Display.HostilityMatches(trigger, unit) and ClassMatches(trigger, unit) and not IsSelf(trigger, unit)
end

-- True when a change of the unit a token stands for can change eligibility
-- (the sounds registered for it follow, SyncSounds).
function Display.UsesUnitEligibility(trigger)
  return type(trigger) == "table" and (Display.UsesHostility(trigger)
    or (trigger.useUnitClass and Display.classUnits[trigger.unit] == true)
    or (trigger.ignoreSelf and Display.hostilityUnits[trigger.unit] == true)) or false
end

local function UnitTokens(trigger, region, screenMembers)
  local unit = trigger.unit
  local result = {}
  if unit == "member" then
    result[1] = Display.SpecificUnit(trigger)
    return result
  end
  if unit == "group" then unit = IsInRaid() and "raid" or "party" end
  if unit == "party" then
    result[1] = "player"
    for i = 1, GetNumSubgroupMembers() do result[#result + 1] = "party" .. i end
  elseif unit == "raid" then
    if IsInRaid() then for i = 1, GetNumGroupMembers() do result[i] = "raid" .. i end end
  elseif unit == "boss" or unit == "arena" or unit == "nameplate" then
    for i = 1, UnitCount(unit) do result[i] = unit .. i end
  else
    result[1] = unit
  end
  -- Group members a filter leaves out get no part of the display at all (no
  -- slot in a row): names, assigned roles, class (useUnitClass/unitClass, as
  -- Aura (Legacy)'s Filter by Class) and Ignore Self (the player's own token;
  -- the player's pet follows, as pets are added after). Class is read with
  -- UnitClass, which stays readable for group members; a hidden answer drops
  -- the member rather than guessing.
  -- Only group tokens are dropped from the list: the roster decides the
  -- list, and it is rebound on roster, role and name events. Single units
  -- and nameplates keep one token per slot (a nameplate's container is its
  -- slot, so a shorter list would move every plate's display); they are
  -- judged per unit instead (Display.UnitEligible, used by the binding).
  local group = groupModes[trigger.unit] == true
  if group and (trigger.useUnitNames or trigger.useUnitRoles or trigger.useUnitClass or trigger.ignoreSelf) then
    local filtered = {}
    for _, token in ipairs(result) do
      local role = trigger.useUnitRoles and UnitGroupRolesAssigned(token)
      local matches, unknown = ClassMatches(trigger, token)
      if region and unknown then Display.WaitForRosterClass(region, trigger, token) end
      if matches and not IsSelf(trigger, token) and MatchesUnitName(trigger, token)
        and (not trigger.useUnitRoles or (not issecretvalue(role) and (trigger.unitRoles or {})[role])) then
        filtered[#filtered + 1] = token
      end
    end
    result = filtered
  end
  local pets = Display.IncludesPets(trigger)
  if pets then
    local withPets = {}
    for _, token in ipairs(result) do
      if pets == "PlayersAndPets" then withPets[#withPets + 1] = token end
      local pet = PetToken(token)
      if screenMembers then
        -- A screen reminder has no unit frame to hide a nonexistent pet.
        -- Only a publicly present pet can occupy a Missing or Always slot.
        local ok, exists = pcall(UnitExists, pet)
        if ok and not issecretvalue(exists) and exists == true then
          withPets[#withPets + 1] = pet
        elseif region and (not ok or issecretvalue(exists) or exists == nil)
          and (InCombatLockdown() or (C_Secrets and C_Secrets.ShouldAurasBeSecret())) then
          lockedUnits[region] = true
        end
      else
        withPets[#withPets + 1] = pet
      end
    end
    result = withPets
  end
  return result
end

Display.UnitTokens = UnitTokens

function Display.GetPreviewUnit(data)
  local trigger = Display.GetTrigger(data)
  if not trigger then return "player" end
  for _, unit in ipairs(UnitTokens(trigger)) do
    if UnitExists(unit) and (data.anchorFrameType ~= "UNITFRAME" or WeakAuras.GetUnitFrame(unit)) then return unit end
  end
  return "player"
end

-- An inactive group setting is reported through the existing per-aura warning.
function Display.UnsupportedGroupCountReason(data, setting)
  local trigger = Display.GetSavedTrigger(data)
  if not (trigger and Display.GroupResultProblem) or
    (trigger.unit ~= "group" and trigger.unit ~= "party" and trigger.unit ~= "raid") then return end
  local reason = Display.GroupResultProblem(data, trigger)
  if reason then return L["%s cannot be applied. %s"]:format(setting, reason) end
end

-- The old Found and Missing presets acquired a count in migration. Those
-- exact values alone do not establish that the author requested group counts.
local function UnsupportedGroupCount(data, trigger)
  if not trigger or (trigger.unit ~= "group" and trigger.unit ~= "party" and trigger.unit ~= "raid")
    or trigger.secretShowOn == "showAlways" or trigger.secretGained then return end

  local setting
  if trigger.useMatch_count and trigger.match_countOperator and tonumber(trigger.match_count) then
    setting = L["Match Count"]
  elseif trigger.showClones and trigger.combinePerUnit and trigger.perUnitMode ~= "unaffected"
    and trigger.useMatchPerUnit_count and trigger.matchPerUnit_countOperator and tonumber(trigger.matchPerUnit_count) then
    setting = L["Match Count per Unit"]
  elseif trigger.useGroup_count then
    local missing = trigger.secretShowOn == "showOnMissing"
    local migratedDefault = not trigger.showClones and trigger.group_countOperator == (missing and "==" or ">=")
      and tonumber(trigger.group_count) == (missing and 0 or 1)
    if not migratedDefault then setting = L["Unit Count"] end
  end
  if setting and Display.GroupMatchControls and not Display.GroupMatchControls(data, trigger) then
    if data.regionType == "aurabar" and Display.HasMemberBarLabel(data) then
      return L["The saved %s filter prevents member names on this bar."]:format(setting)
    end
    return Display.UnsupportedGroupCountReason(data, setting)
  end
end

-- Validation only reads its trigger. As in GetTrigger, "any" means no
-- classification. Copy only when a filter or sort order needs stripping.
local function ValidationTrigger(data)
  local trigger = Display.GetSavedTrigger(data)
  if not trigger then return end
  if (trigger.processedAuraType ~= nil and trigger.processedAuraType ~= "any") or trigger.sortMethod == "UnitFrameDebuff" then
    return WithoutDisplayFilters(trigger)
  end
  for _, field in ipairs(Display.processingOptions) do
    if trigger[field[1]] ~= nil then return WithoutDisplayFilters(trigger) end
  end
  return trigger
end

function Display.Validate(data)
  if not Display.Eligible(data) then
    if Display.HasTrigger(data) and not eligibleTypes[data.regionType] then
      return L["Aura (Modern) works on Icon, Progress Bar, Progress Texture, Texture and Text displays."]
    end
    return L["Set Dynamic Information to this trigger."]
  end
  if data.regionType == "progresstexture" and Private.ProgressTextureNative.IsCircular(data.orientation) and not Enum.StatusBarRenderMode then
    return L["This client does not support native circular Progress Textures."]
  end
  local trigger = ValidationTrigger(data)
  local countProblem = UnsupportedGroupCount(data, trigger)
  if countProblem then return countProblem end
  local appearanceProblem = Display.ValidateAppearance(Display.PrepareConditionAppearance(data))
  if appearanceProblem then return appearanceProblem end
  if Display.UsesSpellIDs(trigger) and #(trigger.auraspellids or {}) == 0 and not Display.UsesSpellList(trigger) then return L["Enter an exact spell ID, or untick Exact Spell IDs to show all matching auras."] end
  if Display.UsesRankSpellIDs(trigger) and #(trigger.auraRankSpellIDs or {}) == 0 then return L["Enter an aura name or spell ID, or untick Name(s)."] end
  if Display.UsesExcludedSpellIDs(trigger) and #(trigger.excludedAuraSpellIDs or {}) == 0 then return L["Enter an ignored spell ID, or untick Ignored Exact Spell IDs."] end
  if not Display.units[trigger.unit] or (trigger.debuffType ~= "HELPFUL" and trigger.debuffType ~= "HARMFUL") then
    return L["Choose a supported unit and Buff or Debuff."]
  end
  if trigger.unit == "member" and not Display.SpecificUnit(trigger) then
    return L["Enter a Specific Unit such as party1, raid5, boss1 or arena2."]
  end
  if trigger.unit == "nameplate" and (not C_NamePlate or not C_NamePlate.GetNamePlateForUnit) then
    return L["This client does not expose nameplate frames."]
  end
  for _, list in ipairs({trigger.auraspellids or {}, trigger.excludedAuraSpellIDs or {}}) do
    for _, value in ipairs(list) do
      local id = tonumber(value)
      if not id or id <= 0 or id == math.huge or id ~= math.floor(id) then
        return L["Each aura spell ID must be a positive whole number."]
      end
    end
  end
  -- ForeverAuras: Name(s) takes an aura name or a spell ID.
  for _, value in ipairs(trigger.auraRankSpellIDs or {}) do
    local id = tonumber(value)
    if id and (id <= 0 or id == math.huge or id ~= math.floor(id)) then return L["Each aura spell ID must be a positive whole number."] end
    if not id and (type(value) ~= "string" or value == "") then return L["Each aura spell ID must be a positive whole number."] end
  end
  for _, field in ipairs(Display.booleanFilters) do
    if trigger[field[1]] ~= nil and type(trigger[field[1]]) ~= "boolean" then return L["Invalid aura filter: %s"]:format(field[2]) end
  end
  for _, field in ipairs(Display.processingOptions) do
    if trigger[field[1]] ~= nil and type(trigger[field[1]]) ~= "boolean" then return L["Invalid classification option: %s"]:format(field[2]) end
  end
  if trigger.maxDuration ~= nil and (type(trigger.maxDuration) ~= "number" or trigger.maxDuration <= 0
    or trigger.maxDuration == math.huge or trigger.maxDuration ~= trigger.maxDuration) then return L["Maximum total duration must be a positive number."] end
  if trigger.sortMethod and not Display.sortMethods[trigger.sortMethod] then return L["Choose a supported sort order."] end
  if trigger.sortMethod == "UnitFrameDebuff" and trigger.processedAuraType ~= "Debuff" and trigger.processedAuraType ~= "Dispel" then
    return L["Unit-frame debuff sorting requires the Debuff or Dispellable raid debuff classification."]
  end
  if trigger.processedAuraType and not Display.processedTypes[trigger.processedAuraType] then return L["Choose a supported Blizzard classification."] end
  if trigger.nativeFilters and next(trigger.nativeFilters) then
    local nativeKeys = {}
    for _, field in ipairs(Display.nativeFilters) do nativeKeys[field[1]] = true end
    for key, value in pairs(trigger.nativeFilters) do
      if not nativeKeys[key] or type(value) ~= "boolean" then return L["Choose supported Blizzard aura filters."] end
    end
  end
  if AuraUtil and AuraUtil.IsValidFilterString and not AuraUtil.IsValidFilterString(FilterString(trigger)) then
    return L["This client does not support the selected Blizzard aura filters."]
  end
  for _, field in ipairs({"includeDispelTypes", "excludeDispelTypes"}) do
    for name, value in pairs(trigger[field] or {}) do
      if not Display.dispelTypes[name] or value ~= true then return L["Choose supported dispel types."] end
    end
  end
  -- Show On and Remaining Time have their own unit and display rules.
  local singleProblem = Display.ValidateSingle(data, trigger)
  if singleProblem then return singleProblem end
  local flowProblem = Display.FlowProblem(data, trigger)
  if flowProblem then return flowProblem end
  local conditionProblem = Display.ValidateConditions(data)
  if conditionProblem then return conditionProblem end
  for when, action in pairs(data.actions or {}) do
    if when ~= "init" then
      for key, value in pairs(action) do
        if key:match("^do_") and key ~= "do_sound" and key ~= "do_message" and value then
          return L["With an Aura (Modern) trigger, On Show/On Hide support Play Sound and Hide Glows only. Custom Init is available."]
        end
      end
      if action.stop_sound or (action.do_sound and action.sound == " KitID") then
        return L["Secret aura sounds support sound files, not Sound Kit IDs or Stop Sound."]
      end
    end
  end
  for _, animation in pairs(data.animation or {}) do
    if animation.type and animation.type ~= "none" then
      return L["With an Aura (Modern) trigger, the display's own Start/Main/Finish animations do not play; use the aura animations on the Animations tab."]
    end
  end
end

local function Restricted()
  return InCombatLockdown() or (C_Secrets and C_Secrets.ShouldAurasBeSecret())
end

function Display.Locked(frame)
  if frame == nil or not frame.GetParent then return false end
  if frame.IsForbidden and frame:IsForbidden() then return true end
  return not pcall(frame.GetParent, frame)
end
-- Locked, or protected in combat (a secure button, or anything it hangs from).
function Display.Busy(frame)
  if Display.Locked(frame) then return true end
  return frame ~= nil and InCombatLockdown() and frame.IsProtected ~= nil and frame:IsProtected()
end
local Locked = Display.Busy

local function Warn(data, message)
  Private.AuraWarnings.UpdateWarning(data.uid, "blizzard_aura_display", message and "warning" or nil, message)
end

local function SoundWarning(data, message)
  Private.AuraWarnings.UpdateWarning(data.uid, "blizzard_aura_sound", message and "warning" or nil, message)
end

function Private.ResolveFojjiRecordedSound(value)
  local db = FojjiCoreDB
  if not FojjiCore or not db then return nil, "FojjiCore is not loaded." end
  if db.disableTTS then return nil, L["Speech is disabled in FojjiCore."] end
  if db.ttsVoiceType ~= "custom" or db.ttsRandomFavorites then
    return nil, L["Select one recorded voice pack in FojjiCore. Recorded sounds cannot use synthesized TTS or random favorites."]
  end
  local pack = FojjiCore.voicePacks and FojjiCore.voicePacks[db.ttsVoicePack]
  local file = pack and pack[value]
  if not file then return nil, L["No recording for '%s' in the selected FojjiCore voice pack."]:format(value) end
  return file
end

local function SoundChannel()
  local channel = FojjiCore and FojjiCoreDB and FojjiCoreDB.ttsSoundChannel
  if channel == "Sound Effects" then channel = "SFX" end
  if channel == "Master" or channel == "SFX" or channel == "Music" or channel == "Ambience" or channel == "Dialog" then return channel end
  return "Master"
end

-- Migrate once; Actions becomes the single source of sound settings.
function Display.MigrateSounds(data)
  local settings = data.blizzardAuraDisplay
  if settings.actionSounds then return end
  data.actions = data.actions or {}
  for _, event in ipairs({"Added", "Removed"}) do
    local when = event == "Added" and "start" or "finish"
    data.actions[when] = data.actions[when] or {}
    local action = data.actions[when]
    local value = settings.soundMode == "file" and (settings["sound" .. event .. "File"] or settings["sound" .. event]) or settings["sound" .. event]
    if not action.do_sound and settings.soundMode and settings.soundMode ~= "none" and value and value ~= "" and value ~= 1 then
      action.do_sound = true
      action.sound_channel = SoundChannel()
      if settings.soundMode == "fojji" then
        action.sound = " Fojji"
        action.sound_fojji = value
      else
        action.sound = " custom"
        action.sound_path = tostring(value)
      end
    end
  end
  settings.soundMode, settings.soundAdded, settings.soundRemoved = nil, nil, nil
  settings.soundAddedFile, settings.soundRemovedFile = nil, nil
  settings.actionSounds = true
end

local function IsPreview()
  return WeakAuras.IsOptionsOpen() and not InCombatLockdown()
end

-- The trigger's units that may sound: hostility, class and self filters apply
-- to sounds as to the display (Display.UnitEligible).
local function EligibleUnits(trigger)
  local units = {}
  for _, unit in ipairs(UnitTokens(trigger)) do
    if Display.UnitEligible(trigger, unit) then units[#units + 1] = unit end
  end
  return units
end

local function SyncSounds(region)
  local native = region.blizzardAuraDisplay
  if Restricted() then
    -- An already settled, silent display has nothing to reconcile on exit.
    -- A newly edited action, a registration, or a stale warning still does.
    if native and native.soundQuiet and not HasNativeSoundAction(native.data)
      and not native.soundSignature and not (native.soundIDs and next(native.soundIDs)) then
      pendingSounds[region] = nil
    else
      pendingSounds[region] = true
    end
    return
  end
  pendingSounds[region] = nil
  if not native then return end
  -- ForeverAuras (1.3.10-dev.1, Astra's nameplate review, same principle as item 1): a display
  -- with no sound action and no registration has no signature to compare; it leaves before
  -- the eligible-unit scan (40 nameplate tokens judged, strings built) that every plate event
  -- asked of every display with a unit filter, sounds or not.
  do
    if not HasNativeSoundAction(native.data)
      and not (native.soundIDs and next(native.soundIDs)) and native.soundSignature == nil then
      -- The warning slot is cleared once, as the full path did on its first signature.
      if not native.soundQuiet then native.soundQuiet = true; SoundWarning(native.data) end
      return
    end
    native.soundQuiet = nil
  end
  -- Unchanged units, spells and sound actions: the registrations stand.
  local signature
  local live = native.active and Display.GetTrigger(native.data) ~= nil and region:IsShown() and not IsPreview()
  if live then
    local trigger = Display.GetTrigger(native.data)
    local actions = native.data.actions or {}
    local parts = {}
    -- ForeverAuras (1.3.9): "stack" is the On Stack Gain slot (Actions tab, Aura (Modern) only).
    for _, key in ipairs({"start", "finish", "stack"}) do
      local action = actions[key] or {}
      parts[#parts + 1] = table.concat({tostring(action.do_sound), tostring(action.sound), tostring(action.sound_path),
        tostring(action.sound_fojji), tostring(action.sound_channel)}, ",")
    end
    parts[#parts + 1] = table.concat(EligibleUnits(trigger), ",")
    parts[#parts + 1] = tostring(Display.RawShowOn(trigger))
    parts[#parts + 1] = table.concat(Display.GetSpellIDs(trigger, true), ",")
    parts[#parts + 1] = table.concat(trigger.excludedAuraSpellIDs or {}, ",")
    signature = table.concat(parts, "|")
    if signature == native.soundSignature then return end
  end
  native.soundSignature = signature
  for _, id in ipairs(native.soundIDs or {}) do C_UnitAuras.RemoveAuraSound(id) end
  native.soundIDs = {}
  local data = native.data
  SoundWarning(data)
  if not live then return end
  local actions = data.actions or {}
  if not ((actions.start or {}).do_sound or (actions.finish or {}).do_sound or (actions.stack or {}).do_sound) then return end
  if not C_UnitAuras or not C_UnitAuras.AddAuraSound or not C_UnitAuras.RemoveAuraSound
    or not Enum.UnitAuraSoundTrigger then
    SoundWarning(data, L["This client does not provide native aura sound registration."])
    return
  end
  local trigger = Display.GetTrigger(data)
  local spellIDs = {}
  for _, value in ipairs(Display.GetSpellIDs(trigger, true)) do
    local id = tonumber(value)
    if id and id > 0 and id < math.huge and id == math.floor(id) then spellIDs[id] = true end
  end
  if Display.UsesExcludedSpellIDs(trigger) then
    for _, value in ipairs(trigger.excludedAuraSpellIDs or {}) do
      local id = tonumber(value)
      if id then spellIDs[id] = nil end
    end
  end
  if not next(spellIDs) then
    SoundWarning(data, L["Enable Name(s) or Exact Spell ID(s) in the Trigger and enter a spell that is not ignored to use aura sounds."])
    return
  end
  local failure
  local units = EligibleUnits(trigger)
  -- On Show / On Hide follow the display: with Show On Missing the display
  -- appears when the aura is removed, so the sounds swap over.
  local showOnMissing = Display.RawShowOn(trigger) == "showOnMissing"
  -- ForeverAuras (1.3.9): On Stack Gain registers Blizzard's ApplicationsIncreased
  -- trigger (every stack gained, no threshold); clients without it get a warning.
  for _, event in ipairs({"Added", "Removed", "ApplicationsIncreased"}) do
    local action
    if event == "ApplicationsIncreased" then
      action = actions.stack or {}
    else
      local onShow = (event == "Added") ~= showOnMissing
      action = actions[onShow and "start" or "finish"] or {}
    end
    if action.do_sound and not Enum.UnitAuraSoundTrigger[event] then
      failure = L["This client has no sound trigger for stacks gained."]
    elseif action.do_sound then
      local file, message
      if action.sound == " Fojji" then
        file, message = Private.ResolveFojjiRecordedSound(action.sound_fojji or "")
      elseif action.sound == " custom" then
        file = tonumber(action.sound_path) or action.sound_path
      elseif action.sound ~= " KitID" then
        file = action.sound
      end
      if not file or file == "" or file == 1 then
        file = nil
        message = message or L["Choose a sound file in Actions."]
      end
      if file then
        for _, unit in ipairs(units) do
          for spellID in pairs(spellIDs) do
            local ok, id = pcall(C_UnitAuras.AddAuraSound, Enum.UnitAuraSoundTrigger[event], {
              unitToken = unit, spellID = spellID,
              soundFileName = type(file) == "string" and file or nil,
              soundFileID = type(file) == "number" and file or nil,
              outputChannel = action.sound_channel or "Master",
            })
            if ok and id then
              native.soundIDs[#native.soundIDs + 1] = id
            else
              failure = L["Blizzard could not register the %s sound for spell %s."]:format(event == "ApplicationsIncreased" and L["stack gain"] or event:lower(), spellID)
            end
          end
        end
      else
        failure = message
      end
    end
  end
  SoundWarning(data, failure)
end

local function UpdatePreviewNotice(region)
  local data = region.blizzardAuraDisplay and region.blizzardAuraDisplay.data
  local trigger = Display.GetTrigger(data)
  local warning
  -- Same rule as the trigger's status line: only a selection Blizzard always
  -- refuses (not never-secret spells) gets the notice.
  if trigger and Display.SpellIDFilterNote(trigger) == "error" then
    warning = L["Preview only: these auras will not display in combat with spell ID filters.\nConfigured sounds in Actions can still play."]
  end
  if warning then
    if not region.secretAuraPreviewNotice then
      local text = region:CreateFontString(nil, "OVERLAY")
      text:SetFont("Fonts\\FRIZQT__.TTF", 12, "OUTLINE")
      text:SetPoint("TOP", region, "BOTTOM", 0, -6)
      text:SetWidth(300)
      text:SetTextColor(1, 0.8, 0.2)
      region.secretAuraPreviewNotice = text
    end
    region.secretAuraPreviewNotice:SetText(warning)
    region.secretAuraPreviewNotice:Show()
  elseif region.secretAuraPreviewNotice then
    region.secretAuraPreviewNotice:Hide()
  end
end

-- ForeverAuras: a Glow element of a suppressed display (alpha 0 while the
-- editor's samples stand for it) stops its own animated glow, which nobody
-- could see; it starts again when the display's look is restored. Each
-- glow moved its lines every frame, and a pack of a hundred glowing
-- displays spent most of the frame on them in the editor (issue #136).
local function StopSuppressedGlows(region)
  for _, frame in ipairs(region.subRegions or {}) do
    if frame.type == "subglow" and frame.glow and frame.glowStop and not frame.secretAuraDetached then frame.glowStop(frame) end
  end
end
-- A second trigger may own an ordinary tooltip frame. It has no
-- one-to-one relationship with native buttons. Park it with the other
-- ordinary elements and give it back when the active source changes.
function Display.ShowLegacyHover(frame, shown)
  if shown then frame:Show() else frame:Hide() end
end
local function RestoreSuppressedExtras(region)
  if region.faParkedHover then
    if region.faParkedHover ~= region.tooltipFrame or pcall(Display.ShowLegacyHover, region.faParkedHover, true) then
      region.faParkedHover = nil
    end
  end
  for _, frame in ipairs(region.subRegions or {}) do
    if frame.type == "subglow" and frame.glow and frame.SetVisible and not frame.secretAuraDetached then frame:SetVisible(true) end
  end
end
local function Suppress(region)
  local native = region.blizzardAuraDisplay
  if IsPreview() and not region.secretAuraSamplesActive and not (native and native.previewHasAuras) then
    local wasSuppressed = region.blizzardSuppressed ~= nil
    for frame, alpha in pairs(region.blizzardSuppressed or {}) do frame:SetAlpha(alpha) end
    region.blizzardSuppressed = nil
    if wasSuppressed then RestoreSuppressedExtras(region) end
    UpdatePreviewNotice(region)
    return
  end
  if region.secretAuraPreviewNotice then region.secretAuraPreviewNotice:Hide() end
  region.blizzardSuppressed = region.blizzardSuppressed or {}
  if region.tooltipFrame and region.tooltipFrame ~= region.faParkedHover
    and pcall(Display.ShowLegacyHover, region.tooltipFrame, false) then
    region.faParkedHover = region.tooltipFrame
  end
  local saved = region.blizzardSuppressed
  for _, key in ipairs({"icon", "cooldown", "button", "bar", "secretBar", "text", "background"}) do
    local frame = region[key]
    if frame and frame.SetAlpha then
      if saved[frame] == nil then saved[frame] = frame:GetAlpha() end
      frame:SetAlpha(0)
    end
  end
  -- Progress Texture stores drawable textures inside its geometry wrappers.
  if region.regionType == "progresstexture" then
    local function SuppressTexture(texture)
      if saved[texture] == nil then saved[texture] = texture:GetAlpha() end
      texture:SetAlpha(0)
    end
    SuppressTexture(region.foreground.texture)
    SuppressTexture(region.background.texture)
    for _, spinner in ipairs({region.foregroundSpinner, region.backgroundSpinner}) do
      for _, texture in ipairs(spinner.textures) do SuppressTexture(texture) end
    end
    for _, texture in ipairs(region.extraTextures) do SuppressTexture(texture.texture) end
    for _, spinner in ipairs(region.extraSpinners) do
      for _, texture in ipairs(spinner.textures) do SuppressTexture(texture) end
    end
    if region.nativeProgress then SuppressTexture(region.nativeProgress.bar) end
  end
  -- A Texture display draws through a TextureBase wrapper around its texture.
  if region.regionType == "texture" and region.texture and region.texture.texture then
    local texture = region.texture.texture
    if saved[texture] == nil then saved[texture] = texture:GetAlpha() end
    texture:SetAlpha(0)
  end
  -- AuraBar stores its background on bar, but parents the texture to the region.
  local background = region.bar and region.bar.bg
  if background then
    if saved[background] == nil then saved[background] = background:GetAlpha() end
    background:SetAlpha(0)
  end
  for _, frame in ipairs(region.subRegions or {}) do
    if frame.SetAlpha and not frame.secretAuraDetached then
      if saved[frame] == nil then saved[frame] = frame:GetAlpha() end
      frame:SetAlpha(0)
    end
  end
  StopSuppressedGlows(region)
end

local function RestoreSuppression(region)
  local wasSuppressed = region.blizzardSuppressed ~= nil
  for frame, alpha in pairs(region.blizzardSuppressed or {}) do frame:SetAlpha(alpha) end
  region.blizzardSuppressed = nil
  if wasSuppressed then RestoreSuppressedExtras(region) end
end
local function RestoreHooks(region, update, preShow)
  if update and region.blizzardOriginalUpdate then
    region.Update = region.blizzardOriginalUpdate.func
    region.blizzardOriginalUpdate = nil
  end
  if preShow and region.blizzardOriginalPreShow then
    region.PreShow = region.blizzardOriginalPreShow.func
    region.blizzardOriginalPreShow = nil
  end
end
function Display.Restore(region)
  -- Pooled samples must never survive release or a trigger switch.
  region.faSelectedGroupPreview = nil
  if Display.HidePreview then Display.HidePreview(region) end
  if Display.RestorePreviewRegion then Display.RestorePreviewRegion(region) end
  if region.secretAuraPreviewNotice then region.secretAuraPreviewNotice:Hide() end
  region.secretAuraConditionValues = nil
  -- A reset waiting for access belongs to the released look.
  region.secretAuraPendingResets = nil
  RestoreSuppression(region)
  RestoreHooks(region, true, true)
end

-- ForeverAuras: switches off one display's client work: every container
-- it owns (the aura list, its list shadow in a Modern Aura Group, its unit
-- glow, and the Missing parts through RefreshSingle). A frame the client has
-- locked (in combat, when it hangs from a protected unit frame or plate) is
-- noted in lockedHide and switched off when restrictions end; before, only
-- the aura list was retried then, so a unit glow or list shadow locked at
-- release time stayed enabled, bound to its unit and processed by the
-- client for the rest of the session.
-- ForeverAuras (dev.92, Dan's A icons; Astra's dev.90 review): EDITOR
-- RETENTION. Opening the editor pauses every display (Private.Pause: the
-- regions collapse, their OnHide quiets the containers) and closing it unloads
-- them all and loads them again (Private.Resume: Release, then the load scan).
-- Each of those disabled the live containers, and the client releases every
-- aura's button of a disabled container and hands the buttons out again from
-- a free list it walks in hash order - the cells of a chained member then
-- show the same auras on other cells. Between Private.Pause and the end of
-- Private.Resume a live container is RETAINED instead: kept enabled and
-- bound, hidden by alpha, remembered here; when the editor is closed and the
-- displays are loaded again, those loaded again take their container as it
-- is (ApplyInstance keeps an unchanged configuration; RefreshUnits shows it
-- again), and the retained containers of the displays NOT loaded again are
-- quieted then, as a release would have. Restrictions take no part (a
-- container under them is left to the ordinary path).
local retainedInstances = {}   -- instance -> region, owned until the container is live again or quieted for good
local editorRetaining = false
-- (dev.95, Astra's dev.93 review 1) the region collapses with the pause, and
-- the client answers a hidden ancestor with a full rebuild of the container
-- (its own OnHide/OnShow) and drops its aura events while hidden: keeping it
-- enabled under a hidden region keeps nothing. A retained container is moved
-- under a shown holder of its own for the retention (alpha 0 hides it), and
-- back under its parent when its display is live again (RefreshUnits).
local retentionHolder
-- Keep the physical stage and each accepted write, even when changing mode
-- makes MissingStage return nil. A reused stage must not stay unbuffered.
local function SetRetainedStages(instance, muted)
  local stages = instance.mutedStages
  if muted then
    local stage = instance.single and instance.single.stage
    if stage then
      stages = stages or {}; instance.mutedStages = stages
      stages[stage] = stages[stage] or {}
    end
  end
  if not stages then return true end
  local active = Display.MissingStage and Display.MissingStage(instance)
  local accepted = true
  for stage, state in pairs(stages) do
    local ready = true
    if not muted and stage ~= active then
      -- The old stage is now unused. Hide it before restoring its buffer so
      -- an empty, still-shown buffer cannot composite a black rectangle.
      local ok, parent = pcall(instance.container.GetParent, instance.container)
      if not ok or (issecretvalue and issecretvalue(parent)) or parent == stage then ready = false
      else ready = pcall(stage.Hide, stage) end
    end
    local first, second = muted and "buffer" or "flatten", muted and "flatten" or "buffer"
    local firstSetter = muted and stage.SetIsFrameBuffer or stage.SetFlattensRenderLayers
    local secondSetter = muted and stage.SetFlattensRenderLayers or stage.SetIsFrameBuffer
    local value = not muted
    if ready and state[first] ~= value then
      ready = pcall(firstSetter, stage, value)
      if ready then state[first] = value end
    end
    if ready and state[second] ~= value then
      ready = pcall(secondSetter, stage, value)
      if ready then state[second] = value end
    end
    if ready and not muted then stages[stage] = nil
    elseif not ready then accepted = false end
  end
  if next(stages) == nil then instance.mutedStages = nil end
  return accepted
end
-- DISABLE-blend textures cannot rely on parent alpha to hide them. Block
-- restyles before hiding/reparenting, including native records made later.
local function MuteErasers(instance)
  instance.eraserMuted, instance.eraserRestorePending = true, true
  local accepted = true
  for _, native in ipairs(instance.buttons or {}) do
    if native.eraser and not pcall(native.eraser.Hide, native.eraser) then accepted = false end
  end
  if accepted then accepted = SetRetainedStages(instance, true) end
  instance.eraserMuteFailed = not accepted or nil
  return accepted
end
local function RestoreErasers(instance, data)
  if not instance.eraserRestorePending then return true end
  if not data or not Display.StyleEraser then return false end
  -- Never re-enable a destructive eraser before its framebuffer exists and
  -- the live container has actually returned to that framebuffer.
  local ok, ready = pcall(function()
    local trigger = Display.GetTrigger(data)
    if Display.ErasedMissing and Display.ErasedMissing(data, trigger, Display.UnitPlacedMissing(data, trigger)) then
      local stage = Display.MissingStage(instance)
      local parent = instance.container:GetParent()
      if issecretvalue and issecretvalue(parent) then return false end
      return stage ~= nil and parent == stage
    end
    return true
  end)
  if not ok or (issecretvalue and issecretvalue(ready)) or not ready then return false end
  if not SetRetainedStages(instance, false) then return false end
  instance.eraserMuted = nil
  local accepted = true
  for _, native in ipairs(instance.buttons or {}) do
    if native.eraser and not pcall(Display.StyleEraser, native, data) then accepted = false end
  end
  instance.eraserRestorePending = not accepted or nil
  if accepted then instance.eraserMuteFailed = nil end
  return accepted
end
local function RetainInstance(instance, region)
  -- A standalone Always icon already has a stage for its live list and
  -- fallback picture. Moving the list away can strand both when the editor
  -- closes across a restriction. Keep that pair in its ordinary lifecycle.
  if Display.MissingStage and Display.MissingStage(instance) then return false end
  local container = instance.container
  if not (container and container.faEnabled == true and instance.applied and not Locked(container)) then return false end
  if not MuteErasers(instance) then
    if region then lockedUnits[region] = true end
    return false
  end
  if not pcall(container.SetAlpha, container, 0) then return false end
  if not retentionHolder then
    retentionHolder = CreateFrame("Frame", nil, UIParent)
    retentionHolder:SetSize(1, 1)
    retentionHolder:SetPoint("TOPLEFT", UIParent, "TOPLEFT")
    retentionHolder:Show()
  end
  local okP = pcall(container.SetParent, container, retentionHolder)
  if not okP then pcall(container.SetAlpha, container, instance.baseAlpha or 1); return false end
  instance.appliedStrata, instance.appliedLevel = nil, nil
  instance.retainedMuted = true
  if instance.tooltipCount or instance.tooltipDirty then Display.MuteAuraTooltips(instance) end
  retainedInstances[instance] = region or true
  return true
end
-- a retained container whose display is live again: back under its parent, as it is (no enable cycle)
local function RestoreRetained(instance, parent)
  local container = instance.container
  -- RetainInstance moved this list to the editor holder. Restore the known parent.
  if not pcall(container.SetParent, container, parent) then return false end
  instance.appliedStrata, instance.appliedLevel = nil, nil
  retainedInstances[instance] = nil
  instance.retainedMuted = nil
  if instance.tooltipCount or instance.tooltipDirty then Display.MuteAuraTooltips(instance) end
  instance.visible = true
  return true
end
-- a retained container whose display did not come back: quieted for good, the ownership kept until the
-- disable AND the hide went through (Astra's dev.93 review 2); a locked one is quieted when restrictions end
local function QuietRetained(instance)
  local container = instance.container
  local region = retainedInstances[instance]
  if Locked(container) then
    if type(region) == "table" then lockedHide[region] = true end
    return false
  end
  local ok = pcall(function() container:SetEnabled(false); container:Hide() end)
  if not ok then
    if type(region) == "table" then lockedHide[region] = true end
    return false
  end
  instance.visible = false
  instance.retainedMuted = nil
  if type(region) == "table" and region.faLateFlowReady then region.faLateFlowReady() end
  retainedInstances[instance] = nil
  return true
end
-- (dev.95, Dan's dev.94 lines) the resume LOADS the displays again after it
-- returns (the paced drain, the next frames), so the retention cannot end
-- when Private.Resume ends: the cleanup waits for each retained display to
-- be loaded again (its binding pass restores the container) or to be left
-- unloaded, and quiets only the latter; a bounded number of looks, then
-- whatever is still retained and not live is quieted.
-- (Astra's dev.94 results) the retained flag alone says only "not yet
-- restored by a binding pass", never "not loaded": the verdict comes from the
-- load lifecycle (Private.loaded, a pending or retried build, the live
-- construction's own instance list), and each editor cycle is a generation of
-- its own, so an older cycle's cleanup never touches a newly retained one.
-- a display the load lifecycle brings back: the load scan loaded it (the core loaded map), or its build is
-- pending or retried
local function Returning(region)
  if type(region) ~= "table" then return false end
  if pending[region] ~= nil or retryAfterRestrictions[region] ~= nil then return true end
  local native = region.blizzardAuraDisplay
  local id = native and native.data and native.data.id
  return id ~= nil and Private.loaded ~= nil and Private.loaded[id] == true
end
local reconcileLooks = 0
local retentionGeneration = 0
local editorErasers = setmetatable({}, {__mode = "k"})
local function ReconcileRetained(generation)
  if editorRetaining or generation ~= retentionGeneration then return end
  reconcileLooks = reconcileLooks + 1
  local again = false
  for instance, region in pairs(retainedInstances) do
    if not instance.retainedMuted then
      retainedInstances[instance] = nil
    else
      local native = type(region) == "table" and region.blizzardAuraDisplay
      -- loaded again (Private.loaded says so as soon as the load scan decided, before the paced build runs)
      local loading = Returning(region)
      -- the live construction: this instance still its own (it restores itself in its next binding pass),
      -- or superseded by a fresh one (quieted now, loaded or not: the fresh construction owns the display)
      local current, built = false, native and native.active and native.instances ~= nil
      if built then
        for _, live in ipairs(native.instances) do if live == instance then current = true; break end end
      end
      local superseded = built and not current
      if superseded then
        QuietRetained(instance)
      elseif loading or (built and current) then
        -- (1.2.0, Astra's audit 3) a display still loading or still owning this instance is never quieted
        -- by the bound: the looks stop, the ownership stays, and its next binding pass restores it
        if reconcileLooks < 30 then again = true end
      else
        QuietRetained(instance)
      end
    end
  end
  if again then C_Timer.After(0.1, function() ReconcileRetained(generation) end) end
end
-- (dev.97, Dan's dev.96 screenshots) the client rebuilds a container's aura
-- assignments once it was hidden, even through an ancestor: a region hidden
-- by the pause hides its container before the OnHide hook can move it, and
-- the move under the shown holder then shows it again - a full rebuild, the
-- auras handed out in another order. The live containers are moved under
-- the holder BEFORE the pause hides anything (the region still shown: no
-- visibility change for the container), and moved back only under a region
-- that is visible again (RestoreRetained's caller, RefreshUnits).
local function RetainLiveInstances()
  if Restricted() or not Private.regions then return end
  for _, entry in pairs(Private.regions) do
    local region = entry and entry.region
    local native = region and region.blizzardAuraDisplay
    if native and native.active and native.instances and region:IsVisible() then
      for _, instance in ipairs(native.instances) do
        if not instance.retainedMuted and instance.visible ~= false and not Locked(instance.container) then
          RetainInstance(instance, region)
        end
      end
    end
  end
end
function Display.EditorRetention(on)
  if CombatBuildReport then CombatBuildReport(("editor retention %s"):format(on and "on" or "off")) end
  retentionGeneration = retentionGeneration + 1   -- an older cycle's pending cleanup stops here
  if on and Display.CancelHeldCentrePass then Display.CancelHeldCentrePass() end
  if on then editorRetaining = true; RetainLiveInstances(); return end
  editorRetaining = false
  if Display.SharedRowResumeEditor then Display.SharedRowResumeEditor() end
  reconcileLooks = 0
  local generation = retentionGeneration
  C_Timer.After(0, function()
    if editorRetaining or generation ~= retentionGeneration then return end
    ReconcileRetained(generation)
    for region in pairs(editorErasers) do
      editorErasers[region] = nil
      local native = region.blizzardAuraDisplay
      if native and native.active and region:IsShown() then
        if Restricted() then lockedUnits[region] = true else Display.RefreshUnits(region) end
      end
    end
  end)
end
-- the restriction-end handler and a later quiet revisit what could not be quieted
function Display.QuietRetainedLater()
  for instance, region in pairs(retainedInstances) do
    if not editorRetaining and instance.retainedMuted then
      -- (1.2.0, Astra's audit 3) the same eligibility as the reconciliation: a loading display, or a live
      -- construction that still owns this instance, keeps its container
      local native = type(region) == "table" and region.blizzardAuraDisplay
      local current = false
      if native and native.active and native.instances then
        for _, live in ipairs(native.instances) do if live == instance then current = true; break end end
      end
      -- A live replacement supersedes this retained instance even while the display is loaded.
      local superseded = native and native.active and native.instances ~= nil and not current
      if superseded or (not current and not Returning(region)) then QuietRetained(instance) end
    end
  end
end
function Display.EditorRetaining() return editorRetaining end

-- As with the main list, the client can refuse an individual operation
-- after the lock check. Keep the existing owner for the restriction-end
-- retry without abandoning the other displays in the editor's resume.
function Display.QuietAuxiliaryList(container, shadow)
  if Locked(container) then return false end
  if Restricted() then
    if shadow and not container.faEnabled and container.faPending == nil then
      local ok, shown = pcall(container.IsShown, container)
      if not ok or (issecretvalue and issecretvalue(shown)) then return false end
      if not shown then return true end
    end
    local disabled = pcall(container.SetEnabled, container, false)
    local hidden = pcall(container.Hide, container)
    return disabled and hidden and container.faPending == nil
  end
  if not shadow or container.faEnabled or container.faPending ~= nil or container:IsShown() then
    container:SetEnabled(false)
    container:Hide()
  end
  return container.faPending == nil
end

local function QuietInstance(region, instance)
  if instance.timeTail then Display.LeaveTimeTail(instance.timeTail,region,instance) end
  local locked = false
  -- ForeverAuras 1.2.1 (dev.115): a quieted record's own glow binding (SecretAuraSingle.lua, the timed
  -- chain's glow) stops with it; a refused disable keeps the owner for the next attempt
  if Display.DisableGlowBinding then
    for _, native in ipairs(instance.buttons or {}) do
      if native.glowBinding then
        if not Display.DisableGlowBinding(native, true) then locked = true end
        if native.glowBinding.resumePending then
          instance.glowResumePending = true
          -- This region can now own a suspended button glow. Keep the hint
          -- through hide, retained reuse and partial or refused resume.
          region.faMayResumeButtonGlow = true
        end
      end
    end
  end
  -- ForeverAuras: a quieted instance is not visible, whatever the client
  -- lets us do to its frames right now: the per-unit rows of a Modern Aura
  -- Group grouped by frame (SecretAuraFlow.lua, RelinkFlowUnits) chain only
  -- visible instances, and a hidden display's containers used to stay in
  -- them until the next unit refresh.
  instance.visible = false
  if Locked(instance.container) then
    locked = true
  elseif (editorRetaining or (instance.retainedMuted and Returning(region))) and not Restricted()
    and (instance.retainedMuted or RetainInstance(instance, region)) then
    -- (dev.92) retained through the editor: enabled and bound, hidden by alpha, under the shown holder
    -- (dev.96, Dan's dev.95 lines) and still retained when the region hides AFTER the retention ended for a
    -- display the loads bring back (WeakAuras.Add collapses the region before its rebuild): its binding
    -- pass restores the container; disabling here was the reset
  else
    -- (dev.94) said with "/fa cells debug on" for a chained member: the quiet that disables, and why it was not retained
    if instance.chained and Display.BuildReporting and Display.BuildReporting() then
      CombatBuildReport(("%s: list quieted (retaining %s, restricted %s, applied %s, enabled %s, retained %s)"):format(tostring(instance.data and instance.data.id),
        tostring(editorRetaining), tostring(Restricted()), tostring(instance.applied), tostring(instance.container.faEnabled), tostring(instance.retainedMuted)))
    end
    if instance.retainedMuted then
      -- (1.2.0, Astra's audit 2) a retained container quieted here goes through the protected cleanup:
      -- the ownership is kept until its disable AND hide went through, a refusal is revisited later
      if not QuietRetained(instance) then locked = true end
    elseif Restricted() then
      -- A native write may be refused even when the frame reports unlocked.
      -- Finish the release for other displays and retry this owner's quiet.
      local container = instance.container
      local disabled = container.faEnabled == false and container.faPending == nil
        or pcall(container.SetEnabled, container, false)
      local read, shown = pcall(container.IsShown, container)
      local hidden = read and not (issecretvalue and issecretvalue(shown)) and shown == false
        or pcall(container.Hide, container)
      if not disabled or container.faPending ~= nil or not hidden then locked = true end
    else
      local container = instance.container
      if container.faEnabled == false and container.faPending == nil then
        -- The trigger and core can both release this list on combat exit.
        -- A completed disable still needs a hide if the frame is shown or unreadable.
        local ok, shown = pcall(container.IsShown, container)
        if not ok or (issecretvalue and issecretvalue(shown)) or shown ~= false then container:Hide() end
      else
        container:SetEnabled(false)
        container:Hide()
      end
      if container.faPending ~= nil then locked = true end
    end
  end
  if instance.single and instance.single.hideUnusedStage and not Display.HideUnusedSingleStage(instance) then locked = true end
  for _, key in ipairs({"flowShadow", "flowMeasure"}) do   -- ForeverAuras (dev.78): the end measurement's container with the shadow's
    local shadow = instance[key]
    if shadow and not Display.QuietAuxiliaryList(shadow, true) then locked = true end
  end
  if instance.unitGlow then instance.unitGlow.playerGUID = nil end
  local glow = instance.unitGlow and instance.unitGlow.container
  if glow and not Display.QuietAuxiliaryList(glow) then locked = true end
  -- RefreshSingle checks the Missing list, clip and active followers as it
  -- uses them. Keep the original lock checks here for inactive followers.
  local missing = instance.single and instance.single.missing
  if missing and missing.active and ((missing.presence and not missing.presenceActive and Locked(missing.presence))
    or (missing.flowShadow and not missing.flowShadowActive and Locked(missing.flowShadow))) then
    locked = true
  end
  if locked then lockedHide[region] = true end
  return not locked
end
-- ForeverAuras (1.4.6-dev.6, Astra's dev.5 review): the switch-off of a hidden display with its
-- owner. The request (lockedHide, served when restrictions end) is noted BEFORE anything is
-- written and given back only when every write went through. Preserve
-- earlier requests for other instances of the same region as well.
local function QuietHidden(region, instance)
  local owed = lockedHide[region]
  lockedHide[region] = true
  local quiet = QuietInstance(region, instance)
  -- A first lock check can fail transiently. Keep the second opportunity
  -- to quiet the list now, and keep the existing restriction-end retry.
  local singleReady
  if instance.single and instance.single.missing and Restricted() then
    local ok, ready = pcall(Display.RefreshSingle, instance, nil, false)
    if not ok then return end -- lockedHide still owns this instance
    singleReady = ready
    if ready == false then pcall(Display.RefreshSingle, instance, nil, false) end
  else
    singleReady = Display.RefreshSingle(instance, nil, false)
    if singleReady == false then Display.RefreshSingle(instance, nil, false) end
  end
  if quiet and singleReady ~= false and not owed then
    lockedHide[region] = nil
  end
  -- Both status repair passes skip released displays. Once the list
  -- and any Missing look are quiet, retire their global requests too.
  -- Rebinding applies current alpha and retries mouse changes using
  -- the instance's own tooltipDirty marker.
  if quiet and singleReady ~= false and not instance.retainedMuted
      and region.blizzardAuraDisplay and not region.blizzardAuraDisplay.active then
    if instance.statusAlphaPending then Display.SetStatusAlphaPending(instance, nil) end
    local missing = instance.single and instance.single.missing
    if missing and missing.statusAlphaPending then Display.SetStatusAlphaPending(missing, nil) end
  end
end

-- The same switch-off as at release time, for a display still hidden when restrictions end;
-- a frame still locked is noted again.
local function DrainHidden(region)
  local native = region.blizzardAuraDisplay
  if native and not (native.active and (region:IsShown() or region.faFrameBinding)) then
       -- (1.4.6-dev.9, capture only)
    for _, instance in ipairs(native.instances) do QuietHidden(region, instance) end
  end
end

function Display.HideUnitGlows(region)
  local native = region.blizzardAuraDisplay
  if not native then return end
  native.unitGlowsHidden = true
  -- ForeverAuras (1.4.6-dev.6): owned through a throwing write, as QuietHidden
  local owed, locked = lockedHide[region], false
  lockedHide[region] = true
  for _, instance in ipairs(native.instances) do
    if instance.unitGlow then instance.unitGlow.playerGUID = nil end
    if instance.unitGlow and not Display.QuietAuxiliaryList(instance.unitGlow.container) then locked = true end
  end
  if not (locked or owed) then lockedHide[region] = nil end
end

function Display.Release(region)
  if region.faTimeTailMember then Display.LeaveTimeTail(region.faTimeTailMember,region) end
  if region.faFrameReader and Display.KeepFrameBinding(region) then return end
  local failedLists = Display.failedPermanentLists
  if failedLists and type(failedLists) == "table" then failedLists[region] = nil end
  if Display.recipientNameDisplays then Display.StopDebuffRecipientNames(region) end
  if region.blizzardAuraDisplay and region.blizzardAuraDisplay.groupResultOwned then
    Display.StopGroupResultRoster(region)
  end
  local popupSlot = region.blizzardAuraDisplay and region.blizzardAuraDisplay.instances
    and region.blizzardAuraDisplay.instances[1]
  if popupSlot and popupSlot.popup then Display.StopPopup(popupSlot.popup, popupSlot) end
  if Display.SharedRowRelease then Display.SharedRowRelease(region) end
  if Display.CancelHeldCentreBuild then Display.CancelHeldCentreBuild(region) end
  Display.ReleaseAuraLearning(region)
  Display.HideUnitGlows(region)
  Display.Restore(region)
  pending[region] = nil
  -- ForeverAuras (combat-reload probe): an unloaded display's retry is
  -- cancelled; frames of a stopped build are cleaned when possible.
  retryAfterRestrictions[region] = nil
  chainDeferredRetry[region] = nil
  chainOrderWaits[region] = nil
  region.faTrackerSettleUntil = nil
  -- ForeverAuras (cell chain, dev.41 review): the cancelled job's latch goes
  -- with it (a later request may queue again); the epoch's count and a stop
  -- stay, so an unload does not hand out new attempts.
  do
    local record = region.blizzardAuraDisplay and region.blizzardAuraDisplay.reapplyRequests
    if record then record.pending, record.wanted = nil, nil end
    -- A commit still held by a batch is dropped with the display (an
    -- activation of the same prepared construction asks again, Activate;
    -- the next apply asks for its own).
    local native = region.blizzardAuraDisplay
    if native then native.chainCommitPending = nil end
    -- ForeverAuras (cell chain, dev.47 review): a probe build the chain pass
    -- has not accepted yet (its finishing held by a batch) is released as a
    -- stopped build is: its instances retired with its allocations (below),
    -- its accounting closed, nothing of it kept for a cheap reactivation (the
    -- display is made new when it is shown again). No retry: it is unloaded.
    if native and native.probeHeld then
      native.probeHeld = nil
      for _, instance in ipairs(native.instances) do
        instance.finishing, instance.finishFailed = nil, nil
        local missing = instance.single and instance.single.missing
        if missing then missing.active = false end
        RetainInstanceFrames(region, instance)
        if Display.CancelPendingListAlpha then Display.CancelPendingListAlpha(instance) end
      end
      native.instances, native.statusSlots, native.statusIndexedCount = {}, nil, nil
      native.probeBuild = nil
    end
    -- One that was made in a fight and only has spare lists left to make keeps the
    -- lists it has, like a finished one. Without them it would be missing in the
    -- next fight, where it cannot be built again (ListsReady).
    if native and native.probeBuild and native.active and not native.applying and not native.permanentBars then
      region.faProbeAllocations, native.probeBuild = nil, nil
    end
  end
  RetainAllocations(region)
  CleanAbandoned(region)
  -- ForeverAuras (dev.68/69): an unloaded display's spine is let go ONLY
  -- when its construction is gone with it (a held or stopped probe build:
  -- no instances left). A healthy display keeps its instances for a cheap
  -- reactivation (Activate), and keeps its prepared spine with them (Astra's
  -- dev.68 review: a released spine under a kept instance was reactivated
  -- as complete with nothing anchored).
  do
    local native = region.blizzardAuraDisplay
    if native and Display.ReleaseChainSpine and #native.instances == 0 then Display.ReleaseChainSpine(native) end
  end
  if Display.CancelEditorApply then Display.CancelEditorApply(region) end
  -- ForeverAuras (1.3.6-dev.12, Astra's dev.10 review): a released display owes
  -- no token work; nothing of it may be served to whatever this region shows next.
  pendingTokens[region] = nil
  local native = region.blizzardAuraDisplay
  if native then
    native.rosterClassRetry = nil
    native.unresolvedRosterClasses = nil
    if native.memberNameRoster then native.memberNameRoster = nil end
    native.active = false
    -- ForeverAuras (dev.36/37 reviews): a reserve attempt released mid-way
    -- leaves its unattached allocations to cleaning (ReconcileLedger). The
    -- guard lets the review harnesses run this function as a slice.
    if ReconcileLedger then ReconcileLedger(region, native.instanceQueue) end
    native.instanceQueue = nil
    for _, instance in ipairs(native.instances) do
      QuietHidden(region, instance)
      -- A released bar misses the restriction-end retry. Invalidate the
      -- refused binding so the next activation tries its own label once,
      -- even if it starts under restrictions on the same roster token.
      if instance.recipientRetry then
        instance.recipientRetry, instance.recipientUnit, instance.recipientFormatFields = nil, nil, nil
      end
    end
    if native.flow and native.flow.centerMember then Display.ReleaseCenterMember(native.flow, true) end
    -- A released display draws nothing, so no Missing or Remaining Time part can be failing.
    Private.AuraWarnings.UpdateWarning(native.data.uid, "blizzard_aura_single", nil)
    -- ForeverAuras (cell chain): nor a row cell (PublishChainWarnings keys).
    for _, key in ipairs({"blizzard_aura_chain_why", "blizzard_aura_chain", "blizzard_aura_chain_more"}) do
      Private.AuraWarnings.UpdateWarning(native.data.uid, key, nil)
    end
    activeRegions[region] = nil
    if plateObservers then Display.RemoveUnitObservers(region) end
    if statusObservers then statusObservers[region] = nil end
    if Display.CancelPlateAdds then Display.CancelPlateAdds(region) end
    SyncSounds(region)
    -- The next display in a Modern Aura Group starts where this one did.
    Display.RechainFlow(Display.FlowGroup(native.data))
    Display.RefreshGridFor(region)
  end
end

local function StyleText(text, native, settings, key, size, anchor, x, y, data)
  local button = native.button
  local font = settings[key .. "Font"]
  local outline = settings[key .. "Outline"]
  -- Native aura bindings and their previews must inherit shadows just like subtext.
  Private.ApplyTextFont(text, nil, font and SharedMedia:Fetch("font", font) or "Fonts\\ARIALN.TTF",
    settings[key .. "Size"] or size, (outline == "None" and "" or outline) or "OUTLINE",
    settings[key .. "ShadowColor"] or {0, 0, 0, 0}, settings[key .. "ShadowX"] or 1, settings[key .. "ShadowY"] or -1)
  text:SetTextColor(unpack(settings[key .. "Color"] or {1, 1, 1, 1}))
  local point = settings[key .. "Anchor"] or anchor
  -- Preserve the original same-point anchors until a self point is chosen.
  local selfPoint = settings[key .. "SelfPoint"]
  if data and data.regionType == "aurabar" then
    text:ClearAllPoints()
    Display.SetBarPoint(text, native, data, selfPoint, point, settings[key .. "X"] or x, settings[key .. "Y"] or y)
    text:SetJustifyH(settings[key .. "Justify"] or "CENTER")
    return
  end
  -- Texts hang from the visual box (Display.Box): the button, or a Grid member's offset box.
  local target = Display.Box(native)
  local area = type(point) == "string" and point:sub(1, 6)
  if area == "INNER_" or area == "OUTER_" then
    target = area == "INNER_" and native.inner or native.outer
    point = point:sub(7)
  end
  selfPoint = selfPoint or ((area == "INNER_" or area == "OUTER_") and "AUTO" or point)
  if selfPoint == "AUTO" then
    selfPoint = area == "INNER_" and point or area == "OUTER_" and Private.inverse_point_types[point] or "CENTER"
  end
  selfPoint, point = Display.SafeElementPoints(selfPoint, point)
  text:ClearAllPoints()
  text:SetPoint(selfPoint, target, point, settings[key .. "X"] or x, settings[key .. "Y"] or y)
  text:SetJustifyH(settings[key .. "Justify"] or "CENTER")
end

local function CreateGlow(native, unitGlow)
  local glow = {}
  for _, kind in ipairs({"proc", "pulse"}) do
    local texture = (unitGlow and native.overlay or ElementFrame(native, "glow")):CreateTexture(nil, "OVERLAY", nil, -1)
    texture:SetBlendMode("ADD")
    texture:SetDesaturated(true)
    texture:Hide()
    local group = texture:CreateAnimationGroup()
    group:SetLooping("REPEAT")
    group:SetToFinalAlpha(true)
    local entry = {texture = texture, group = group, animations = {}}
    glow[kind] = entry
    if kind == "proc" then
      texture:SetAtlas("UI-HUD-ActionBar-Proc-Loop-Flipbook")
      -- Keep the atlas hidden unless the native animation supplies its opacity.
      local opacity = group:CreateAnimation("Alpha")
      opacity:SetTarget(texture)
      opacity:SetOrder(1)
      opacity:SetFromAlpha(1)
      opacity:SetToAlpha(1)
      opacity:SetDuration(0.001)
      local animation = group:CreateAnimation("FlipBook")
      animation:SetTarget(texture)
      animation:SetOrder(1)
      animation:SetFlipBookRows(6)
      animation:SetFlipBookColumns(5)
      animation:SetFlipBookFrames(30)
      animation:SetFlipBookFrameWidth(0)
      animation:SetFlipBookFrameHeight(0)
      entry.animations[1] = animation
    else
      texture:SetTexture("Interface\\SpellActivationOverlay\\IconAlert")
      texture:SetTexCoord(0.00781250, 0.50781250, 0.27734375, 0.52734375)
      for index = 1, 2 do
        local animation = group:CreateAnimation("Alpha")
        animation:SetTarget(texture)
        animation:SetOrder(index)
        animation:SetFromAlpha(index == 1 and 0.25 or 1)
        animation:SetToAlpha(index == 1 and 1 or 0.25)
        entry.animations[index] = animation
      end
    end
  end
  native.glow = glow
  return glow
end

local function StyleGlow(native, data, unitGlow)
  local settings = data.blizzardAuraDisplay
  if unitGlow then
    settings = {
      glow = settings.unitGlow, glowType = settings.unitGlowType, glowColor = settings.unitGlowColor,
      glowDuration = settings.unitGlowDuration, glowX = settings.unitGlowX, glowY = settings.unitGlowY, useGlowColor = settings.unitUseGlowColor,
      padding = settings.unitGlowPadding or 0,
    }
  end
  local glow = native.glow
  if not glow and not settings.glow then return end
  glow = glow or CreateGlow(native, unitGlow)
  if glow.registered then
    native.button:RemoveAuraShownAnimation(glow.registered)
    glow.registered = nil
  end
  for _, kind in ipairs({"proc", "pulse"}) do
    glow[kind].group:Stop()
    glow[kind].texture:Hide()
  end
  if not settings.glow then return end
  local entry = glow[settings.glowType or "proc"] or glow.proc
  local scale = math.max(0.5, settings.glowScale or 1)
  local duration = math.max(0.1, settings.glowDuration or 1)
  entry.texture:ClearAllPoints()
  if unitGlow then
    entry.texture:SetPoint("TOPLEFT", Display.Box(native), "TOPLEFT", (settings.glowX or 0) - settings.padding, (settings.glowY or 0) + settings.padding)
    entry.texture:SetPoint("BOTTOMRIGHT", Display.Box(native), "BOTTOMRIGHT", (settings.glowX or 0) + settings.padding, (settings.glowY or 0) - settings.padding)
  else
    entry.texture:SetPoint("CENTER", native.glowAnchor or Display.Box(native), "CENTER", settings.glowX or 0, settings.glowY or 0)
    entry.texture:SetSize(math.max(4, native.glowWidth or data.width or data.fixedWidth or 200) * 1.4 * scale, math.max(4, native.glowHeight or data.height or data.fontSize or 18) * 1.4 * scale)
  end
  entry.texture:SetVertexColor(unpack(settings.useGlowColor ~= false and settings.glowColor or {1, 0.82, 0, 1}))
  entry.texture:SetAlpha(entry == glow.pulse and 0.25 or 0)
  for _, animation in ipairs(entry.animations) do animation:SetDuration(duration / #entry.animations) end
  entry.texture:Show()
  -- Blizzard owns animation playback as secret aura visibility changes.
  native.button:AddAuraShownAnimation(entry.group)
  glow.registered = entry.group

end

-- Show On: Aura(s) Gained. An aura new to the unit fades in, holds for the
-- trigger's seconds and fades out; its button rests at alpha 0 otherwise, so
-- the display shows only what just happened (a buff an enemy gains, say). The fade is an
-- animation group handed to the button (AddAuraAssignedAnimation), which
-- Blizzard plays when it assigns an aura to the button and never on an
-- update: nothing here reads the aura. A build without that call plays it
-- whenever the aura is shown. Proven first in the Enemy Nameplate Spells aura
-- with its own container; the aura's rest alpha is the one live alpha write
-- besides ConfigureSingle (SecretAuraSingle.lua), which defers to it.
local FLASH_IN, FLASH_OUT = 0.1, 0.3
-- Show On: Aura(s) Gained (SecretAuraTriggerOptions.lua): the trigger stays a
-- Found list (secretShowOn nil) with secretGained set, so everything else
-- treats it as Found; only the drawing here reads it.
function Display.GainedSeconds(trigger)
  if type(trigger) ~= "table" or not trigger.secretGained or Display.ShowOn(trigger) ~= "showOnActive" then return 0 end
  -- Total Duration and Stack Count cut the picture, the fade works on the
  -- button's alpha: both hold at once. Remaining Time draws an icon outside
  -- the button; with it set (an import, say) the trigger is a plain Found list.
  if trigger.secretUseRem then return 0 end
  local seconds = tonumber(trigger.secretGainedSeconds) or 1.5
  return seconds > 0 and seconds or 0
end
function Display.FlashSeconds(data)
  return Display.GainedSeconds(Display.GetSavedTrigger(data))
end
-- From first light to gone.
function Display.FlashLength(data)
  local seconds = Display.FlashSeconds(data)
  return seconds > 0 and FLASH_IN + seconds + FLASH_OUT or 0
end
local function StyleFlash(native, data)
  local button = native.button
  local seconds = Display.FlashSeconds(data)
  local flash = native.flash
  if seconds <= 0 then
    if flash and flash.registered then
      if flash.assigned then button:RemoveAuraAssignedAnimation(flash.group) else button:RemoveAuraShownAnimation(flash.group) end
      flash.registered, flash.assigned = nil, nil
      flash.group:Stop()
      button:SetAlpha(1)
    end
    return
  end
  if not flash then
    local group = button:CreateAnimationGroup()
    group:SetToFinalAlpha(true)
    local into = group:CreateAnimation("Alpha")
    into:SetFromAlpha(0); into:SetToAlpha(1); into:SetDuration(FLASH_IN); into:SetOrder(1)
    local hold = group:CreateAnimation("Alpha")
    hold:SetFromAlpha(1); hold:SetToAlpha(1); hold:SetOrder(2)
    local out = group:CreateAnimation("Alpha")
    out:SetFromAlpha(1); out:SetToAlpha(0); out:SetDuration(FLASH_OUT); out:SetOrder(3)
    flash = {group = group, hold = hold}
    native.flash = flash
    -- ForeverAuras (1.4.8-dev.2, diagnostic cleanup; Astra's review of the Gained capture): the
    -- OnPlay / OnStop / OnFinished prints and counters that stood here are removed. The client's
    -- aura button blocks addon script execution and that passes to its child objects, this group
    -- included, so those scripts never ran (seen in game, 23 November 2026: the flash played and
    -- nothing printed, out of combat). The client still plays the group on every assignment of an
    -- aura to the button, new or already there; the settling hide in RefreshUnits covers the
    -- already-there case. The animation itself and that settling are unchanged.
  end
  flash.hold:SetDuration(seconds)
  if not flash.registered then
    if button.AddAuraAssignedAnimation then
      button:AddAuraAssignedAnimation(flash.group)
      flash.assigned = true
    else
      button:AddAuraShownAnimation(flash.group)
    end
    flash.registered = true
  end
  button:SetAlpha(0)
end
-- Whether this button rests at alpha 0 between flashes (ConfigureSingle).
function Display.FlashRests(native)
  local flash = native and native.flash
  return flash ~= nil and flash.registered == true
end

-- Aura animations (the Animations tab of an Aura (Modern) list): native
-- animation groups the client plays on each aura's button, since nothing
-- else reaches a button. Start plays when the client assigns an aura to a
-- button (AddAuraAssignedAnimation); Main loops while the aura is shown
-- (AddAuraShownAnimation). The display's own trigger is always active, so
-- these are never driven by trigger state. A freshly bound unit's existing
-- auras are all assigned at once and play Start together, as a display's own
-- Start plays when it first shows. There is no hook for an aura ending, so
-- there is no Finish.
Display.auraStartTypes = {none = L["None"], fade = L["Fade In"], zoom = L["Zoom In"], spin = L["Spin In"], bounce = L["Bounce In"]}
Display.auraMainTypes = {none = L["None"], pulse = L["Pulse"], spin = L["Spin"], wobble = L["Wobble"], bounce = L["Bounce"]}
function Display.AuraAnimation(data, kind)
  local settings = data.blizzardAuraDisplay and data.blizzardAuraDisplay[kind == "start" and "auraStart" or "auraMain"]
  if type(settings) ~= "table" then return "none", 0 end
  local types = kind == "start" and Display.auraStartTypes or Display.auraMainTypes
  local animType = types[settings.type] and settings.type or "none"
  local duration = tonumber(settings.duration) or (kind == "start" and 0.3 or 1)
  if animType == "none" or duration <= 0 then return "none", 0 end
  -- Gained plays its own fade; Start is its flash, and Main may not touch alpha.
  if Display.FlashSeconds(data) > 0 and (kind == "start" or animType == "pulse") then return "none", 0 end
  return animType, duration
end
local function BuildAuraAnimation(native, data, kind, animType, duration)
  local button = native.button
  local group = button:CreateAnimationGroup()
  local function Alpha(from, to, order, seconds)
    local a = group:CreateAnimation("Alpha"); a:SetFromAlpha(from); a:SetToAlpha(to); a:SetOrder(order); a:SetDuration(seconds); return a
  end
  local function Move(x, y, order, seconds)
    local a = group:CreateAnimation("Translation"); a:SetOffset(x, y); a:SetOrder(order); a:SetDuration(seconds); return a
  end
  local function Turn(degrees, order, seconds)
    local a = group:CreateAnimation("Rotation"); a:SetDegrees(degrees); a:SetOrigin("CENTER", 0, 0); a:SetOrder(order); a:SetDuration(seconds); return a
  end
  -- One Scale on the button reaches everything: children inherit it, and a
  -- pixel-perfect border (StyleBorder, ignoring the parent scale) follows the
  -- button's corners it is anchored to. A second Scale aimed at the border
  -- would double it up.
  local function Grow(from, to, order, seconds)
    local a = group:CreateAnimation("Scale"); a:SetOrigin("CENTER", 0, 0); a:SetOrder(order); a:SetDuration(seconds)
    if a.SetScaleFrom then a:SetScaleFrom(from, from); a:SetScaleTo(to, to) else a:SetScale(to / from, to / from) end
    return a
  end
  -- The button's own size is secret inside a container; the display's is not.
  local _, height = Display.Dimensions(data)
  local hop = math.max(4, (tonumber(height) or 30) * 0.25)
  if kind == "start" then
    -- The elements (Display.ElementHolder: borders, texts, glows) are held
    -- at alpha 0 by an animation of the group aimed at the holder while a
    -- Start animation moves the icon, and reappear when it ends. Only an
    -- animation reaches them: the client plays the group itself, with no
    -- Lua scripts run and no progress queries allowed. Fade In needs none,
    -- as the button's alpha carries them.
    if animType ~= "fade" then
      local elements = Display.ElementHolder(native)
      local hold = group:CreateAnimation("Alpha"); hold:SetTarget(elements)
      hold:SetFromAlpha(0); hold:SetToAlpha(0); hold:SetOrder(1); hold:SetDuration(duration)
    end
    if animType == "fade" then Alpha(0, 1, 1, duration)
    elseif animType == "zoom" then Grow(0.5, 1, 1, duration); Alpha(0, 1, 1, duration)
    elseif animType == "spin" then Turn(-360, 1, duration); Alpha(0, 1, 1, duration)
    elseif animType == "bounce" then Move(0, hop, 1, duration / 2); Move(0, -hop, 2, duration / 2) end
  else
    group:SetLooping("REPEAT")
    if animType == "pulse" then Alpha(1, 0.4, 1, duration / 2); Alpha(0.4, 1, 2, duration / 2)
    elseif animType == "spin" then Turn(-360, 1, duration)
    elseif animType == "wobble" then Turn(8, 1, duration / 4); Turn(-16, 2, duration / 2); Turn(8, 3, duration / 4)
    elseif animType == "bounce" then Move(0, hop, 1, duration / 2); Move(0, -hop, 2, duration / 2) end
  end
  return group
end
local function StyleAuraAnimations(native, data)
  local button = native.button
  native.auraAnims = native.auraAnims or {}
  for _, kind in ipairs({"start", "main"}) do
    local animType, duration = Display.AuraAnimation(data, kind)
    local current = native.auraAnims[kind]
    if current and (current.type ~= animType or current.duration ~= duration) then
      if kind == "start" then button:RemoveAuraAssignedAnimation(current.group) else button:RemoveAuraShownAnimation(current.group) end
      current.group:Stop()
      native.auraAnims[kind] = nil
      current = nil
    end
    if not current and animType ~= "none" then
      local group = BuildAuraAnimation(native, data, kind, animType, duration)
      if kind == "start" then button:AddAuraAssignedAnimation(group) else button:AddAuraShownAnimation(group) end
      native.auraAnims[kind] = {type = animType, duration = duration, group = group}
    end
  end
end

-- ForeverAuras: the parts of a button's styling are timed for the profiler
-- (/fa pprint), so a slow build of many displays can be read (issue #136).
local function Style(native, data, region)
  Private.StartProfileSystem("aura (modern) - style: appearance")
  Display.StyleAppearance(native, Display.PrepareConditionAppearance(data), ElementFrame, StyleText, StyleGlow)
  Private.StopProfileSystem("aura (modern) - style: appearance")
  Private.StartProfileSystem("aura (modern) - style: conditions")
  Display.ApplyPresentConditions(native, data, region and region.secretAuraGates)
  Display.ApplyConditionAppearance(native, region, data, true)
  Private.StopProfileSystem("aura (modern) - style: conditions")
  Private.StartProfileSystem("aura (modern) - style: eraser")
  if Display.StyleEraser then Display.StyleEraser(native, data) end
  Private.StopProfileSystem("aura (modern) - style: eraser")
  -- Editor samples stay shown; only live buttons flash. Both play the aura animations.
  Private.StartProfileSystem("aura (modern) - style: animations")
  if not native.preview then StyleFlash(native, data) end
  StyleAuraAnimations(native, data)
  if native.tooltipWanted or native.tooltipMotion or (data.blizzardAuraDisplay and data.blizzardAuraDisplay.tooltip == true) then
    Display.StyleAuraTooltip(native, data)
  end
  Private.StopProfileSystem("aura (modern) - style: animations")
end

local function SpellIDMap(values)
  local ids = {}
  for _, value in ipairs(values or {}) do ids[tonumber(value)] = true end
  return next(ids) and ids or nil
end

local function RawCandidateFilters(data)
  local trigger = Display.GetTrigger(data)
  -- Total Duration: "<=" is Blizzard's own limit; "=" also narrows the
  -- candidates before the gate (StyleDurationGate) picks the exact one.
  local totalOp, total = Display.TotalFilter(trigger)
  local filters = {maxDuration = totalOp == "<=" and total + 0.05 or totalOp == "=" and total > 0 and total + 0.5 or nil}
  -- "10.0" takes only a twentieth of a second either side (ParseLengths). An
  -- aura a little longer than that must not take one of the ten buttons. The
  -- limit keeps the gate's millisecond of room and never grows (Astra's review).
  if totalOp == "=" and total > 0 then
    local ranges = Display.ParseLengths(trigger.secretTotal)
    if ranges then filters.maxDuration = math.min(filters.maxDuration, ranges[#ranges][2] + 0.001) end
  end
  -- An aura without a timer never passes ">=" or a Remaining Time window, but
  -- its gate text is not written, so on a used button it would keep the answer
  -- of the aura before. Any maximum makes the client itself leave out auras
  -- without a timer: they take no button, and none from a timed aura.
  if not filters.maxDuration and (totalOp == ">=" or Display.RemainingWindow(trigger) or Display.BothFilters(trigger)) then
    filters.maxDuration = math.huge
  end
  -- Rank and exact selections form one union; ignored exact IDs still win.
  if Display.UsesSpellIDs(trigger) or Display.UsesRankSpellIDs(trigger) then
    filters.includeSpellIDs = SpellIDMap(Display.GetSpellIDs(trigger, true)) or {}
  end
  if Display.UsesExcludedSpellIDs(trigger) then filters.excludeSpellIDs = SpellIDMap(trigger.excludedAuraSpellIDs) end
  for _, field in ipairs(Display.booleanFilters) do
    if Display.FilterApplies(field[1], trigger) and (not IsNameplateFilter(field[1]) or trigger.unit == "nameplate") then filters[field[1]] = trigger[field[1]] end
  end
  for _, field in ipairs({"includeDispelTypes", "excludeDispelTypes"}) do
    if next(trigger[field] or {}) then
      filters[field] = {}
      for name, value in pairs(trigger[field]) do filters[field][name] = value end
    end
  end
  return filters
end
Display.RawCandidateFilters = RawCandidateFilters

local function CandidateFilters(data)
  return Display.MergedCandidateFilters and Display.MergedCandidateFilters(data) or RawCandidateFilters(data)
end

-- The editor always renders public samples; live containers remain disabled.
-- Samples depend only on the settings, which Apply restyles; unit and roster
-- changes keep samples already drawn for the same settings.
local function StyleOptionsSample(sample, data)
  Display.StyleAppearance(sample, Display.PrepareConditionAppearance(data), ElementFrame, StyleText, StyleGlow)
end
local function RefreshPreview(region)
  local native = region.blizzardAuraDisplay
  native.previewHasAuras = IsPreview()
  if native.previewHasAuras then
    if not (region.secretAuraSamplesActive and native.previewStyled == native.data) then
      Display.ShowPreview(region, native.data, StyleOptionsSample)
      native.previewStyled = native.data
    end
    -- In a Modern Aura Group the samples line up like the live auras.
    Display.ArrangeFlowPreview(Display.FlowGroup(native.data))
  else
    -- The editor's boxes go back to their own places.
    Display.RestorePreviewRegion(region)
    -- ForeverAuras: the group's box follows the members still previewed;
    -- arranged again rather than restored, which threw it away whenever one
    -- member left the preview while the editor stayed open.
    -- A protected sample may start its animations again if its parent becomes visible.
    -- Skip this sweep only once every preview button was successfully hidden.
    if not region.faPreviewSamplesHidden then Display.HidePreview(region) end
    local flowGroup = Display.FlowGroup(native.data)
    if flowGroup and WeakAuras.IsOptionsOpen() then Display.ArrangeFlowPreview(flowGroup) else Display.RestoreGroupPreview(flowGroup) end
  end
  Suppress(region)
  if IsPreview() then UpdatePreviewNotice(region) end
end

-- Selecting a group-result display restores its OPTIONS state without applying
-- its settings again. Its live roster renderer stays parked in the editor.
function Display.RestoreGroupOptionsPreview(region, data)
  if not region or not region.toShow or region.secretAuraSamplesActive or not IsPreview() then return end
  local native = region and region.blizzardAuraDisplay
  if native and native.active then
    if native.groupResultOwned and native.data == data then RefreshPreview(region) end
    return
  end
  local trigger = Display.GetSavedTrigger(data)
  -- Parked player rows have no individual live container to draw their samples.
  local parked = Display.SharedRowParked and Display.SharedRowParked(region, data)
  -- A released member bar has no active renderer to restore its samples.
  -- Reuse the editor-only path without building or binding any live lists.
  if not trigger or not (parked or Display.GroupMatchMode(data, trigger)
    or (data.regionType == "aurabar" and Display.MemberBarLayout(data))) or Display.Validate(data) then return end
  -- A released or not-yet-built group icon can still preview its settings.
  -- Keep the live containers parked and remember only the hooks installed here.
  region.faSelectedGroupPreview = region.faSelectedGroupPreview or {
    data = data, update = not region.blizzardOriginalUpdate, preShow = not region.blizzardOriginalPreShow,
    suppression = not region.blizzardSuppressed
  }
  Display.ShowPreview(region, data, StyleOptionsSample)
  Display.InstallGroupResultHooks(region)
  Display.ArrangeFlowPreview(Display.FlowGroup(data))
end
function Display.ClearGroupOptionsPreview(region)
  local selected = region.faSelectedGroupPreview
  if not selected then return end
  region.faSelectedGroupPreview = nil
  Display.HidePreview(region)
  Display.RestorePreviewRegion(region)
  if selected.suppression then RestoreSuppression(region) end
  RestoreHooks(region, selected.update, selected.preShow)
  local group = Display.FlowGroup(selected.data)
  if WeakAuras.IsOptionsOpen() then Display.ArrangeFlowPreview(group) else Display.RestoreGroupPreview(group) end
end

local function ConfigureProcessing(container, trigger)
  container:SetAuraProcessingPolicy(CustomAuraContainerAuraProcessingPolicy.None)
end

local function ConfigureUnitGlow(instance, region, data)
  local native = instance.unitGlow
  if native then native.playerGUID = nil end
  if data.anchorFrameType ~= "UNITFRAME" or not data.blizzardAuraDisplay.unitGlow then
    if native then native.container:SetEnabled(false); native.container:Hide() end
    return
  end
  local trigger = Display.GetTrigger(data)
  if not native then
    native = {container = CreateFrame("AuraContainer", nil, region, "CustomAuraContainerTemplate")}
    -- ForeverAuras: takes its turn when a fight starts or ends (SecretAuraTurns.lua).
    if Private.BlizzardAuraDisplay.TrackTurns then Private.BlizzardAuraDisplay.TrackTurns(native.container) end
    Display.NoteAllocation(region, native.container)
    instance.unitGlow = native
    native.container:SetEnabled(false)
    ConfigureProcessing(native.container, trigger)
    native.container:AddAuraSlot("UnitGlow", FilterString(trigger), {
      candidateFilters = CandidateFilters(data),
      initializeFrame = function(button)
        native.button = button
        button:SetFrameLevel(native.container:GetFrameLevel() + 1)
        button:SetAllPoints(native.container)
        button:EnableMouse(false)
        native.overlay = CreateFrame("Frame", nil, button)
        native.overlay:SetAllPoints(button)
        native.overlay:SetFrameLevel(native.container:GetFrameLevel() + 2)
        StyleGlow(native, data, true)
      end,
    })
  else
    native.container:SetEnabled(false)
    StyleGlow(native, data, true)
  end
  ConfigureProcessing(native.container, trigger)
  native.container:SetAuraSlotSortMethod("UnitGlow", Display.SortOrder(data, trigger))
  native.container:SetAuraSlotFilterString("UnitGlow", FilterString(trigger))
  native.container:SetAuraSlotCandidateFilters("UnitGlow", CandidateFilters(data))
end

local function CompactUnits(data)
  -- In a Modern Aura Group on the screen, units are always chained.
  if Display.FlowGroup(data) and not Display.FlowFrameMode(data) then return Capacity(Display.GetTrigger(data), data) > 1 end
  return data.anchorFrameType ~= "UNITFRAME" and not Display.UsesNameplates(data)
    and Capacity(Display.GetTrigger(data), data) > 1
end

function Display.IconsPerRow(data)
  if Display.FlowGroup(data) or Display.DrawsOne(data) or Display.UsesGate(data) or CompactUnits(data) then return end
  -- One icon has nothing to wrap, and a display limited to one aura is drawn
  -- with an aura slot (WantsSlot), which has no group layout to set: the row
  -- layout below would raise "aura group 'Auras' was not found".
  if Display.MaxAuras(data) == 1 then return end
  local count = tonumber(data.blizzardAuraDisplay and data.blizzardAuraDisplay.perRow)
  if count and count >= 1 then return math.floor(count) end
end

-- direction: RIGHT, LEFT, UP, DOWN, CENTER_HORIZONTAL or CENTER_VERTICAL.
-- rows: where new rows go (UP or DOWN for rows, LEFT or RIGHT for columns).
-- Returns the corner the flow starts from, the point that places the
-- container, and the horizontal and vertical directions.
function Display.WrapLayout(direction, rows)
  local vertical = direction == "UP" or direction == "DOWN" or direction == "CENTER_VERTICAL"
  local horizontal, verticalDirection
  if vertical then
    horizontal = rows == "LEFT" and "LEFT" or "RIGHT"
    verticalDirection = direction == "UP" and "UP" or "DOWN"
  else
    horizontal = direction == "LEFT" and "LEFT" or "RIGHT"
    verticalDirection = rows == "UP" and "UP" or "DOWN"
  end
  local corner = (verticalDirection == "UP" and "BOTTOM" or "TOP") .. (horizontal == "LEFT" and "RIGHT" or "LEFT")
  local point = corner
  if direction == "CENTER_HORIZONTAL" then point = verticalDirection == "UP" and "BOTTOM" or "TOP"
  elseif direction == "CENTER_VERTICAL" then point = horizontal == "LEFT" and "RIGHT" or "LEFT" end
  return corner, point, horizontal, verticalDirection, vertical
end

function Display.ApplyFlowWrap(container, corner, horizontal, verticalDirection, vertical, perRow, width, height, spacing)
  container:SetFlowLayoutAxis(vertical and AnchorUtil.FlowLayoutAxis.Vertical or AnchorUtil.FlowLayoutAxis.Horizontal)
  container:SetFlowLayoutAnchorPoint(corner)
  container:SetFlowLayoutGrowthDirection(horizontal == "LEFT" and AnchorUtil.FlowDirection.Left or AnchorUtil.FlowDirection.Right,
    verticalDirection == "UP" and AnchorUtil.FlowDirection.Up or AnchorUtil.FlowDirection.Down)
  local size = vertical and height or width
  if container.SetFlowLayoutMaximumLineSize then
    container:SetFlowLayoutMaximumLineSize(perRow and perRow * size + (perRow - 1) * spacing + 0.5 or nil)
  end
end

local function ApplyWrap(container, direction, rows, perRow, width, height, spacing)
  local corner, _, horizontal, verticalDirection, vertical = Display.WrapLayout(direction, rows)
  Display.ApplyFlowWrap(container, corner, horizontal, verticalDirection, vertical, perRow, width, height, spacing)
end
Display.ApplyWrap = ApplyWrap

local function AnchorWrappedList(container, region, data)
  local settings = data.blizzardAuraDisplay
  local _, point = Display.WrapLayout(Display.Growth(data), settings.rowGrowth)
  container:ClearAllPoints()
  container:SetPoint(point, region, point)
end

function Display.FrameSlotPoint(data, group)
  if data.regionType ~= "icon" or data.anchorFrameType ~= "UNITFRAME" then return end
  group = group or (data.parent and WeakAuras.GetData(data.parent))
  if group and group.regionType == "dynamicgroup" and group.useAnchorPerUnit
    and group.anchorPerUnit == "UNITFRAME" and group.grow ~= "CUSTOM" then
    return group.selfPoint or "CENTER"
  end
end

-- On a unit frame or a nameplate the list of each unit stands on that frame, by
-- the point chosen in the display (RefreshUnits), while the region stays on the
-- screen. A display with one aura at most is a slot. Its button hung from the
-- region, so it was drawn in the middle of the screen. In a Dynamic Group the
-- group places the region, and with the unit Nameplate and any other anchor the
-- display's own position counts. Both stay as they were.
function Display.SlotPoint(data)
  local point = Display.FrameSlotPoint(data)
  if point or Display.FlowGroup(data) then return point end
  local parent = data.parent and WeakAuras.GetData(data.parent)
  if parent and parent.regionType == "dynamicgroup" then return end
  if data.anchorFrameType == "UNITFRAME" then return data.selfPoint or "CENTER" end
  if data.anchorFrameType == "NAMEPLATE" then return data.selfPoint or "BOTTOM" end
end

-- ForeverAuras: where a single-aura display's one slot button goes: the
-- region's corner for the growth direction, or its centre. Used by Layout,
-- and by Create for a slot button made under aura restrictions, which the
-- client locks the moment it is made (seen in game: after a reload in
-- combat the button, placed only here, had no position at all, so the
-- countdown and the other texts on it never showed).
local function PlaceSlotButton(button, region, data, width, height, cell, container)
  local direction = Display.Growth(data)
  local anchor = direction == "LEFT" and "TOPRIGHT" or direction == "UP" and "BOTTOMLEFT" or "TOPLEFT"
  local centered = direction == "CENTER_HORIZONTAL" or direction == "CENTER_VERTICAL"
  button:SetSize(width, height)
  button:ClearAllPoints()
  -- A slot has no automatic layout. On a unit frame or a nameplate, also in a
  -- frame-grouped Dynamic Group, it belongs to this unit's container, never to
  -- the region or the group's host.
  local point = Display.SlotPoint(data)
  if cell then button:SetPoint(anchor, cell.points.root, anchor)
  elseif point then button:SetPoint(point, container, point)
  elseif centered then button:SetPoint("CENTER", region, "CENTER")
  else button:SetPoint(anchor, Display.ContentAnchor(region), anchor) end
end

-- Keep the remaining height of a fixed-height Dynamic Group's list.
-- The window belongs to the bar only. Its edge follows the parent while
-- ordinary alert clones above this bar come and go.
function Display.MemberBarWindowTarget(data, parent)
  local limit = parent and parent.useLimit and tonumber(parent.limit)
  if not limit or limit < 1 then return end
  local frame = WeakAuras.GetRegion(parent.id)
  if not frame then return end
  local width, height = Display.Dimensions(data)
  if Display.MemberBarCanClip(data, parent, height) then return frame, limit, width, height end
end

function Display.ConfigureMemberBarWindow(region, data)
  region.faFitPermanentWindow = nil
  local native = region.blizzardAuraDisplay
  if not (native.recipientTextFields and native.recipientTextFields.bar) then
    native.memberBarWindow, native.memberBarDirection, native.memberBarSpacing = nil, nil, nil
    if native.memberBarFrame then native.memberBarFrame, native.memberBarLimit = nil, nil end
    return
  end
  local direction, spacing, parent = Display.MemberBarLayout(data)
  local frame, limit, width, height = Display.MemberBarWindowTarget(data, parent)
  native.memberBarDirection, native.memberBarSpacing = direction, spacing
  native.memberBarFrame, native.memberBarLimit = frame, limit
  if not frame then native.memberBarWindow = nil; return end
  local window = native.barWindow
  if not window then
    window = CreateFrame("Frame", nil, region, "DisableUntrustedLayoutScriptsTemplate")
    Display.ClipChildren(window)
    window:EnableMouse(false)
    native.barWindow = window
  end
  local down = direction == "DOWN"
  local edge = down and "TOP" or "BOTTOM"
  window:ClearAllPoints()
  window:SetSize(width + 2 * height, limit * (height + spacing) - spacing)
  -- The bar is centered on the group. Alert rows above it can change
  -- count without the addon polling positions or aura state.
  window:SetPoint(edge, frame, edge, 0, 0)
  native.memberBarWindow = window
end

function Display.MuteMemberBar(region, instance)
  if instance.permanentBar then Display.LinkPermanentBar(instance.permanentBar, false) end
  instance.recipientRetry = true
  lockedUnits[region] = true
  if not pcall(instance.container.SetEnabled, instance.container, false) then
    pcall(instance.container.Hide, instance.container)
  end
  instance.visible = false
end

-- A leading list can centre itself on the point after the other members'
-- measurements. With a step S and a backward half H, reserve S - 2H
-- before each match as one prefix on the same reader. At even pixel
-- steps no prefix is needed. No aura count or native size is read.
function Display.LeadingInset(instance, region, data)
  if not data or data.regionType ~= "icon" or instance.slotMain or instance.independent or instance.chained then return end
  local group = Display.FlowGroup(data)
  if not group or group.blizzardFlowGrowth ~= "CENTER_HORIZONTAL" or group.blizzardFlowUseLimit
    or group.blizzardFlowFrames or not group.controlledChildren or group.controlledChildren[1] ~= data.id
    or Display.FlowGroupOwned(group) or Display.FlowGrid(group) then return end
  local trigger = Display.GetTrigger(data)
  -- Target debuffs share the leading list's native anchor. Both groups
  -- below follow the same bound unit and use the same candidate filters.
  if not trigger or not (trigger.unit == "player" and trigger.debuffType == "HELPFUL"
      or trigger.unit == "target" and trigger.debuffType == "HARMFUL")
    or Display.ShowOn(trigger) ~= "showOnActive" or Display.UsesGate(data) or Display.RemainingRange(trigger)
    or Display.IsSingle(trigger, data) or Display.IconsPerRow(data) or Display.FlowSortMode(group) ~= "none"
    or not (Display.UsesRankSpellIDs(trigger) or Display.UsesSpellIDs(trigger)) then return end
  if Display.FlowIndependent(data) or not Display.CarrierPixelScale(region) then return end
  local width = Display.Dimensions(data)
  local step = width + Display.FlowSpacing(group, region, width)
  local half = Display.FlowHalf(region, step)
  if half <= 0 then return end
  local inset = step - 2 * half
  return inset > 0.0001 and inset or 0
end

function Display.SetLeadingPrefix(instance, data, inset)
  local container = instance.container
  local layout = {layoutIndex = -1, elementWidth = 1 + inset, elementHeight = 1, elementSpacing = -1}
  if not instance.hasPrefix then
    container:AddAuraGroup("FACenterPrefix", FilterString(Display.GetTrigger(data)), {
      layout = layout, candidateFilters = CandidateFilters(data), maxFrameCount = Display.MaxAuras(data),
      initializeFrame = function(button)
        button:SetSize(1, 1)
        button:SetAlpha(0)
        button:EnableMouse(false)
      end,
    })
    instance.hasPrefix = true
  else
    if not instance.keptConfig or not instance.prefixActive then
      container:SetAuraGroupFilterString("FACenterPrefix", FilterString(Display.GetTrigger(data)))
      container:SetAuraGroupCandidateFilters("FACenterPrefix", CandidateFilters(data))
      container:SetAuraGroupMaxFrameCount("FACenterPrefix", Display.MaxAuras(data))
    end
    if instance.centerLead ~= inset then container:SetAuraGroupLayout("FACenterPrefix", layout) end
    if not instance.prefixActive then container:SetAuraGroupEnabled("FACenterPrefix", true) end
  end
  instance.prefixActive = true
end

-- AddAuraGroup may fail before or after registration. Only a confirmed
-- absence or a successful disable makes this container safe to reuse.
function Display.ClearLeadingPrefix(instance)
  local container = instance.container
  if instance.hasPrefix or container:HasAuraGroup("FACenterPrefix") ~= false then
    container:SetAuraGroupEnabled("FACenterPrefix", false)
    instance.hasPrefix = true
  end
  instance.prefixActive = nil
end

function Display.PrepareLeadingList(instance, region, data)
  local inset = Display.LeadingInset(instance, region, data)
  local failed
  if inset and (instance.prefixFailed or region.blizzardAuraDisplay.noLeadingPrefix or Restricted()) then inset = nil end
  if inset and inset > 0 and not (instance.keptConfig and instance.prefixActive and instance.centerLead == inset) then
    if not pcall(Display.SetLeadingPrefix, instance, data, inset) then
      -- Client setup can refuse the initial frame batch. Never stack another
      -- request on a partially registered group or reuse its old filter.
      instance.prefixFailed, inset, failed = true, nil, true
    end
  end
  if (failed or instance.prefixActive and (not inset or inset == 0))
      and not pcall(Display.ClearLeadingPrefix, instance) then
    instance.prefixUnsafe = true
    return
  end
  instance.centerLead = inset
  region.blizzardAuraDisplay.leadingStale = nil
end

function Display.PlaceLeadingList(instance, region)
  local c = instance.container
  c.faPlace = nil -- Layout has just cleared the points.
  if Display.PlaceLeadingPoint(c, region) then return true end
  -- Only negotiated from Layout before playback. Use the original anchor
  -- and backwards measure together if this frame won't accept a centre.
  if instance.prefixActive and not pcall(Display.ClearLeadingPrefix, instance) then
    instance.prefixUnsafe = true
    return
  end
  instance.centerLead, instance.prefixFailed = nil, true
  c:ClearAllPoints()
  c.faPlace = nil
  return Display.AnchorToContent(c, "TOPLEFT", region, "TOPLEFT")
end

local function Layout(native, region, data)
  native.fallbackClipMargin = nil
  local width, height = Display.Dimensions(data)
  local settings = data.blizzardAuraDisplay
  -- The single-aura drawing pins the one slot to the region's top-left corner.
  local direction = Display.Growth(data)
  local vertical = direction == "UP" or direction == "DOWN" or direction == "CENTER_VERTICAL"
  local anchor = direction == "LEFT" and "TOPRIGHT" or direction == "UP" and "BOTTOMLEFT" or "TOPLEFT"
  local container = native.container
  local trigger = Display.GetTrigger(data)
  if native.centerLead or data.regionType == "icon" and not native.slotMain and trigger
      and (trigger.unit == "player" or trigger.unit == "target" and trigger.debuffType == "HARMFUL") then
    Display.PrepareLeadingList(native, region, data)
    if native.prefixUnsafe then return end
  end
  local flowAlways = trigger and Display.ShowOn(trigger) == "showAlways" and Display.ClonesFlowAlways(data)
  if not flowAlways and container.faAlwaysFlowPadding then Display.SetAlwaysFlowPadding(container) end
  local perRow = Display.IconsPerRow(data)
  if perRow then
    local spacing = settings.spacing or 6
    AnchorWrappedList(container, region, data)
    ApplyWrap(container, direction, settings.rowGrowth, perRow, width, height, spacing)
    container:SetAuraGroupLayout("Auras", {elementWidth = width, elementHeight = height, elementSpacing = spacing, lineSpacing = spacing})
    container:SetAuraGroupMaxFrameCount("Auras", Display.MaxAuras(data))
    return
  end
  if container.SetFlowLayoutMaximumLineSize then container:SetFlowLayoutMaximumLineSize(nil) end
  container:ClearAllPoints()
  local centered = direction == "CENTER_HORIZONTAL" or direction == "CENTER_VERTICAL"
  -- In a Modern Aura Group the content starts where the previous display ends.
  local anchored
  if centered then container:SetPoint("CENTER", region, "CENTER")
  elseif native.centerLead then
    anchored = Display.PlaceLeadingList(native, region)
    if native.prefixUnsafe then return end
  else anchored = Display.AnchorToContent(container, anchor, region, anchor) end
  if region.blizzardAuraDisplay.screenMemberMode then
    container.faPoint, container.faPlace, container.faStalePoints = anchor, nil, nil
  end
  -- An aura slot's button is placed here, where the group's one button would
  -- be laid out; a slot has no group layout or count to set.
  if native.slotMain then
    native.frameSlotPoint = Display.SlotPoint(data)
    -- On the screen the button hangs from the region: a container
    -- the client has locked keeps its old place, and a button anchored to it
    -- stayed where the display used to be after the display moved.
    for _, entry in ipairs(native.buttons) do
      local button = entry.button
      -- The placement Create gave the button, still current: nothing to write.
      local placed = button.faSlotPlaced
      button.faSlotPlaced = nil
      if placed and placed.region == region and placed.data == data and placed.width == width and placed.height == height
        and placed.growth == Display.Growth(data) then
        -- kept as placed
      elseif not pcall(PlaceSlotButton, button, region, data, width, height, native.permanentBar, container) then
        -- Access denied (a button made under restrictions keeps the place
        -- Create gave it): the display is applied again when the
        -- restrictions end (SecretAuraSingle.lua, TakePendingRelayout).
        if Display.NotePendingRelayout then Display.NotePendingRelayout(region) end
      end
    end
    return
  end
  container:SetFlowLayoutAxis(vertical and AnchorUtil.FlowLayoutAxis.Vertical or AnchorUtil.FlowLayoutAxis.Horizontal)
  container:SetFlowLayoutAnchorPoint(anchor)
  container:SetFlowLayoutGrowthDirection(direction == "LEFT" and AnchorUtil.FlowDirection.Left or AnchorUtil.FlowDirection.Right,
    direction == "UP" and AnchorUtil.FlowDirection.Up or AnchorUtil.FlowDirection.Down)
  local _, flowSpacing = Display.FlowGrowth(data)
  local spacing = region.blizzardAuraDisplay.memberBarSpacing or flowSpacing or settings.spacing or 6
  -- A Modern Aura Group measures a list by its container, so it uses the compact
  -- layout whose width is exactly the icons shown.
  -- Always lists take at least the first cell even when their native list is empty.
  local measured = flowAlways or trigger and Display.ShowOn(trigger) == "showOnActive" and not Display.UsesGate(data)
    and not (Display.RemainingRange and Display.RemainingRange(trigger))
  local compact = not centered and (CompactUnits(data) or flowSpacing ~= nil and measured)
  -- The Total Duration and Stack Count gates stack every candidate on the same
  -- spot: only the one that passes is drawn, so the others must not take space.
  -- Each named bar needs its own slot. Native maxDuration candidates
  -- reserve space even when the exact-duration clip later hides them.
  if Display.UsesGate(data) and not region.blizzardAuraDisplay.memberBarDirection then
    spacing = -(vertical and height or width)
  elseif anchored and direction == "RIGHT" and not compact then
    native.fallbackClipMargin = Display.TargetFallbackClipMargin(data, trigger, region, width, height)
  end
  -- A name list with "=" names each member once. All candidates of one member
  -- share that member's place, so a shorter aura beside the right one leaves no
  -- empty row, and several shorter ones leave one instead of one each.
  local onePlace = region.blizzardAuraDisplay.memberBarDirection and compact and Display.TotalFilter(trigger) == "="
  if flowAlways then Display.SetAlwaysFlowPadding(container, direction, (vertical and height or width) + spacing) end
  -- The cross-axis extent controls the fallback clip. The buttons retain
  -- their actual height, their spacing and their position along the row.
  if native.fallbackClipMargin then height = height + 1 + 2 * native.fallbackClipMargin end
  -- Empty native containers are one pixel wide/high. Reserve that pixel after
  -- occupied content too, then subtract it in the anchor chain, without reading sizes.
  local shared = region.faFrameReader
  container:SetAuraGroupLayout("Auras", {
    layoutIndex = shared and not shared.dead and shared.lead.region == region and shared.lead.layout.layoutIndex or nil,
    elementWidth = width + (compact and not vertical and spacing + 1 or 0),
    elementHeight = height + (compact and vertical and spacing + 1 or 0),
    elementSpacing = onePlace and -((vertical and height or width) + spacing + 1) or compact and -1 or spacing,
  })
  container:SetAuraGroupMaxFrameCount("Auras", Display.MaxAuras(data))
end

local function BuildButton(container, button, withBox, carrierFlow, inFlow, memberMark, compactIcon)
  local native = {container = container}
  native.button = button
  button:EnableMouse(false)
  -- ForeverAuras: Grid buttons (withBox) get a box every piece of artwork
  -- hangs from: the button's rectangle, unless the member's own X/Y Offset
  -- moves it (Display.SetBoxOffset), so the artwork of a button the client
  -- places in a grid cell can sit beside its cell. Other buttons have no box
  -- and their artwork hangs from the button itself (Display.Box falls back to
  -- it): no extra frame per button outside a Grid. Made here, inside the
  -- client's initializeFrame, never later under restrictions.
  -- The shared tracker already uses an icon-sized box for every button.
  -- Keep the original icon ancestry by making that box the base under the
  -- clip. Layout.Mark anchors the box to the clip after initialization.
  local trackerBox = memberMark and withBox and not carrierFlow
  if trackerBox then
    native.gateClip = CreateFrame("Frame", nil, button, "DisableUntrustedLayoutScriptsTemplate")
  end
  if withBox then
    -- ForeverAuras (dev.77): the box opts out of untrusted layout scripts
    -- like the clip and the chain's frames (a Centered row hangs it, through
    -- the chain, from the shadows' end: a secret-sized container)
    native.box = CreateFrame("Frame", nil, native.gateClip or button, "DisableUntrustedLayoutScriptsTemplate")
    if carrierFlow and carrierFlow.growth and carrierFlow.startSize then
      -- A restricted carrier placement can replace this same corner in place.
      -- Keep the artwork at the button's configured size and position until it succeeds.
      local corner = carrierFlow.growth.start
      native.box:SetSize(carrierFlow.startSize[1], carrierFlow.startSize[2])
      native.box:SetPoint(corner, button, corner, 0, 0)
    else
      native.box:SetAllPoints(button)
    end
    native.box:EnableMouse(false)
  end
  local box = native.box or button
  -- Whether the button's box is rounded to whole pixels is decided per
  -- display in StyleAppearance: only inside a Modern Aura Group, whose row is
  -- laid out on the pixel grid. Elsewhere a rounded box (34x32 units at 1.2
  -- pixels a unit is 41x38 pixels, not 40.8x38.4) ends a row short of the
  -- plain icons beside it, which WeakAuras never rounds.
  -- Gate clip (Total Duration, Remaining Time, Stack Count): created before
  -- any element on every display type (StyleDurationGate). It does not
  -- clip while no gate is used.
  if not trackerBox then
    native.gateClip = CreateFrame("Frame", nil, button, "DisableUntrustedLayoutScriptsTemplate")
  end
  Display.ClipChildren(native.gateClip)
  native.gateClip:SetAllPoints(trackerBox and button or box)
  if trackerBox then
    native.elementFrames = {sharedBase = box}
  end
  if memberMark then
    native.memberMarkHolder = CreateFrame("Frame", nil, button, "DisableUntrustedLayoutScriptsTemplate")
    native.memberMarkHolder:EnableMouse(false)
    native.gateText = native.memberMarkHolder:CreateFontString(nil, "BACKGROUND")
  else
    native.gateText = button:CreateFontString(nil, "BACKGROUND")
  end
  -- SharedCloneLayout accepts only box-relative text and a square border.
  -- An edit needing other anchors uses the ordinary buttons instead.
  -- Group clones and simple shared rows need only the artwork anchors
  -- used by their text. StyleAppearance builds them during initialization.
  -- Keep both on general buttons that support arbitrary later edits.
  if compactIcon then
    native.compactIcon = true
  elseif not memberMark then
    for _, area in ipairs({"inner", "outer"}) do
      native[area] = CreateFrame("Frame", nil, button)
      native[area]:SetPoint("CENTER", box, "CENTER")
      native[area]:EnableMouse(false)
    end
  end
  -- Eraser for the Missing look (SecretAuraSingle.lua, Display.StyleEraser):
  -- drawn with blending disabled inside a frame buffer, it overwrites what is
  -- beneath the button with nothing while the button is shown. On the button
  -- itself, outside the gate clip, so it can reach past the icon.
  -- Modern rows use a separate presence container. Changing row membership replaces this container.
  if not inFlow then
    native.eraser = button:CreateTexture(nil, "BACKGROUND", nil, -8)
    native.eraser:SetColorTexture(0, 0, 0, 0)
    native.eraser:SetBlendMode("DISABLE")
    native.eraser:Hide()
  end
  local base = ElementFrame(native, "sharedBase")
  native.icon = base:CreateTexture(nil, "ARTWORK")
  -- Placed like the icons of other displays (not rounded to whole pixels), so rows line up.
  native.icon:SetSnapToPixelGrid(false)
  native.icon:SetTexelSnappingBias(0)
  if not memberMark then button:SetIcon(native.icon) end
  native.cooldown = CreateFrame("Cooldown", nil, base, "CooldownFrameTemplate")
  native.cooldown:SetAllPoints(native.icon)
  native.cooldown:SetDrawBling(false)
  native.cooldown:SetHideCountdownNumbers(true)
  -- SharedCloneLayout requires custom %p and disables default digits.
  -- Keep Blizzard's hidden numbers on the cooldown in this layout only.
  local numbers = not memberMark and native.cooldown:GetCountdownFontString()
  if numbers then
    -- Keep the digits independent of the swipe's frame level. The font string
    -- changes parent before Blizzard adopts the cooldown; it stays on this
    -- holder for the button's lifetime.
    local holder = CreateFrame("Frame", nil, native.gateClip)
    native.countdownTextHolder = holder
    holder:SetAllPoints(box)
    holder:EnableMouse(false)
    holder:Hide()
    numbers:SetParent(holder)
    numbers:SetDrawLayer("OVERLAY", 0)
  end
  if memberMark then
    -- Shared tracker buttons are styled in this same initializer. StyleAppearance
    -- registers the icon and swipe. Without an animation the text and border
    -- frames can be direct children of the same unclipped parent as the icon.
    native.elements = native.gateClip
  else
    button:SetDurationCooldown(native.cooldown)
    -- Prepare the artwork holder inside native construction, including during combat reloads.
    Display.ElementHolder(native)
  end
  return native
end
Display.BuildNativeButton = BuildButton

-- A display that draws one aura (single Always, Missing, Remaining Time
-- on an icon, or a list limited to one) gets an aura slot instead of an aura
-- group: a group is built as a batch of buttons the client sizes and lays
-- out, a slot is one button placed by this file (Layout), so the container
-- is cheaper to build and to re-read. Lists, gated displays (which stack
-- candidates) and rows that use native list geometry keep the group.
local function WantsSlot(data, inFlow, container)
  if inFlow then
    -- A right-growing player Missing icon switches its main list off.
    -- Its separate presence helper still places the next member, even
    -- when sharing is unavailable. Avoid building ten unused icons.
    local trigger = Display.GetTrigger(data)
    if data.regionType ~= "icon" or not trigger or trigger.unit ~= "player"
      or trigger.debuffType ~= "HELPFUL" or Display.ShowOn(trigger) ~= "showOnMissing"
      or not Display.UsesSpellList(trigger) then return false end
    local group = Display.FlowGroup(data)
    if not group or Display.FlowGrowthKey(group) ~= "RIGHT" or Display.FlowGroupOwned(group)
      or Display.FlowFrameMode(data) or Display.FlowGrid(group) or Display.MergesAcross(group) then return false end
  end
  return container.AddAuraSlot ~= nil and Display.MaxAuras(data) == 1
    and (not (data.regionType == "aurabar" and Display.MemberBarLayout and Display.MemberBarLayout(data))
      or Display.DurationGate(data, Display.GetSavedTrigger(data)) == 0)
    and not Display.ScreenMemberMissing(data, Display.GetTrigger(data))
end
Display.WantsSlot = WantsSlot

function Display.SlotModeChanged(first, data, wantsFlow)
  -- Keep a row's existing group on edits. A slot is only a saving on a
  -- fresh build. When an edit needs list geometry again, replace it once.
  if wantsFlow and not first.slotMain then return false end
  local wantsSlot = WantsSlot(data, wantsFlow, first.container)
  if first.slotFallback then
    if wantsSlot then return false end
    -- A real change to list mode ends the fallback. Returning to
    -- single mode should try the cheaper slot again.
    first.slotFallback = nil
  end
  return first.slotMain ~= wantsSlot
end

-- ForeverAuras (dev.34 review, reserve fix): the container is allocated
-- first and the rest of the construction runs guarded, so a container whose
-- setup fails part way is owned (retained for cleaning, disabled, hidden)
-- before the error reaches the caller: nothing allocated is left untracked.
local CreateBody
local function Create(region, data, index)
  local display = {buttons = {}, data = data}
  if region.blizzardAuraDisplay.permanentBars then
    display.permanentBar = {points=region.blizzardAuraDisplay.permanentPoints[index]}
  end
  -- Consume the seed before creating any widgets. A failed constructor
  -- cannot leak its member to a later reserve or retry.
  if region.blizzardAuraDisplay.initialRecipient then
    display.initialRecipient = region.blizzardAuraDisplay.initialRecipient
    region.blizzardAuraDisplay.initialRecipient = nil
  end
  local screenMode = region.blizzardAuraDisplay.screenMemberMode
  local window = region.blizzardAuraDisplay.memberBarWindow
  local container, inFlow = Display.CreateAuraContainer(window or region, data, screenMode and true, "main")
  if window then Display.NoteAllocation(region, container) end
  if screenMode and not Display.FlowGroup(data) then inFlow = false end
  display.container = container
  local ok, err = pcall(CreateBody, display, container, inFlow, region, data)
  display.initialRecipient = nil
  if not ok then
    pcall(container.SetEnabled, container, false)
    pcall(container.Hide, container)
    RetainFrame(region, container)
    error(err, 0)
  end
  return display
end
-- Only independent, unwrapped groups use this origin. The first cell starts
-- at the public default padding on the leading side of each physical axis.
local function FirstGroupPosition(data)
  local padding = CustomAuraContainerLayoutDefaults
  if data.regionType ~= "icon" or not padding then return end
  local group = Display.FlowGroup(data)
  if not Display.FlowGroupOwned(group) then return end
  local point = Display.GROWTH[Display.FlowGrowthKey(group)].start
  local x, y = padding.paddingLeft, padding.paddingTop
  if point == "TOPRIGHT" then x = padding.paddingRight end
  if point == "BOTTOMLEFT" then y = padding.paddingBottom end
  if type(x) ~= "number" or type(y) ~= "number" then return end
  return point, point == "TOPRIGHT" and -x or x, point == "BOTTOMLEFT" and y or -y
end

function CreateBody(display, container, inFlow, region, data)
  -- ForeverAuras (dev.31 diagnostics): the build history notes the container.
  if Display.NoteCarrierEvent then Display.NoteCarrierEvent(region, "container", inFlow and "flow" or "plain") end
  -- Made for a Modern Aura Group (SecretAuraFlow.lua); Apply replaces it on a change.
  display.flowContainer = inFlow
  container:SetEnabled(false)
  local trigger = Display.GetTrigger(data)
  ConfigureProcessing(container, trigger)
  container:SetPoint("TOPLEFT", region, "TOPLEFT")
  -- ForeverAuras (combat-reload probe): a display first built while
  -- restrictions are on (a reload in combat) styles each button here, in
  -- the client's initializeFrame call, which runs before the client
  -- restricts the button (Blizzard_AuraContainerFrameProviders.lua);
  -- styled later, in ApplyInstance, the button was already forbidden (seen
  -- in game, 1.1.0-dev.6). Failures are counted, not ignored, so an
  -- incomplete build is not taken for a finished one (ApplyInstance).
  -- Whether this is a probe build is decided once, when the build starts
  -- (Apply, native.probeBuild), for its whole lifetime, reserve included.
  -- ForeverAuras (dev.34, reserve fix): also for ANY container made while
  -- restrictions are on, whatever the display's build was classed as when
  -- it began: a background reserve created after a fight started (the
  -- paced drain goes on in combat) had its buttons styled by ApplyInstance
  -- after the callback, when the client had already locked them (seen in
  -- game: ten "SetSize on bad self" after a combat reload; reproduced by
  -- the reviewer on the actual source). Early styling per created instance
  -- is separate from the whole-build probe ownership (native.probeBuild).
  display.styleEarly = ((region.blizzardAuraDisplay and region.blizzardAuraDisplay.probeBuild) or Restricted()) or nil
  display.earlyOK, display.earlyFailed = 0, 0
  -- ForeverAuras (diagnostic, with the build report on): what the client's
  -- callback finds, for the buttons it adds after the first batch: whether
  -- the button and its container can be touched at all, before anything is
  -- built on it (the probe that found the locked containers, rc.28; its
  -- chat print is retired with the build reports).
  display.creating = true
  if type(Display.summaryCounts) == "table" then Display.summaryCounts.containersSetUp = (Display.summaryCounts.containersSetUp or 0) + 1 end   -- (1.2.5 summary: main containers reaching setup)
  -- ForeverAuras (independent carriers, SecretAuraFlow.lua): a list in such
  -- a row gets a box per button, placed at the row through the carrier
  -- translation, here inside the client's callback. A refused placement is
  -- counted like a refused style: the build is not taken for complete, and
  -- the display says so in the editor.
  -- The mode is fixed for the container's lifetime (the box exists or not
  -- per button); a display whose mode changes gets new containers
  -- (ApplyDisplay). The placement uses the display's current data, as a
  -- later button's styling does; the editor warning comes from the row
  -- layout (SetFlowEnd), which places every box again after this.
  local independent = inFlow and Display.FlowIndependent ~= nil and Display.FlowIndependent(data) or false
  display.independent = independent
  -- ForeverAuras (cell chain, SecretAuraChain.lua): a filtered list in an
  -- opted-in row gets a box per button too (its chain places it), and its
  -- records are counted so an eleventh is handled (NoteChainOverflow).
  local chained = inFlow and Display.FlowChain ~= nil and Display.FlowChain(data) ~= nil
  display.chained = chained
  local withBox = independent or chained
  -- ForeverAuras: the client's callbacks on this container, for the
  -- /fa carriers print: those made with the container and the later ones (a
  -- raised count or a later batch), each as attempts, buttons built and
  -- styled, and failures (with the last failed operation), and how many of
  -- the later ones ran under aura restrictions. Later attempts are also
  -- summed on the region, so a container made again (a rebuild, a mode
  -- change) does not forget them; a reload does (dev.19 review).
  -- Counts: "initial" callbacks are constructed here and styled later by
  -- ApplyInstance, so they count as constructed (built, box placed), not
  -- styled; a "later" callback is built only when constructed, styled and
  -- placed. A callback fails once however many of its operations did
  -- (operation failures are counted apart), and a later one is also counted
  -- under restrictions as a success or a failure, so a mixed run can be read
  -- (dev.20 review). The history on the region sums later callbacks across
  -- replaced containers; it is history, not the current state.
  display.callbacks = {
    initial = {attempts = 0, constructed = 0, failed = 0, operations = 0},
    later = {attempts = 0, built = 0, failed = 0, operations = 0, restricted = 0, restrictedBuilt = 0, restrictedFailed = 0},
  }
  local function History(field)
    local owner = region.blizzardAuraDisplay
    if not owner then return end
    owner.carrierHistory = owner.carrierHistory or {attempts = 0, restricted = 0, failed = 0, built = 0, restrictedBuilt = 0, restrictedFailed = 0}
    owner.carrierHistory[field] = owner.carrierHistory[field] + 1
  end
  local function PlaceBox(native)
    if not independent then return true end  -- a chained list's box is placed by its chain link (StyleDurationGate)
    local ok, result, why = pcall(Display.PlaceCarrierBox, native, region, display.data)
    if ok and result == true then return true end
    -- The current refusal, not the first one ever (dev.19 review).
    display.carrierBoxError = ok and tostring(why) or tostring(result)
    -- Said in the editor now, from the current state. The record is not in
    -- the instance's list yet (appended once, at the end), so it is passed
    -- along (dev.20 review: the first late refusal showed no warning).
    if Display.PublishCarrierWarnings then pcall(Display.PublishCarrierWarnings, region, display.data, native) end
    return false
  end
  local firstPoint, firstX, firstY
  local function initializeFrame(button)
    local native
    local carrierFlow = independent and region.blizzardAuraDisplay and region.blizzardAuraDisplay.flow
    local phase = display.creating and "initial" or "later"
    local counter = display.callbacks[phase]
    local restricted = phase == "later" and Restricted()
    counter.attempts = counter.attempts + 1
    if restricted then counter.restricted = counter.restricted + 1 end
    if phase == "later" then History("attempts"); if restricted then History("restricted") end end
    local callbackFailed = false
    local function Count(_, field, failure)
      -- An operation failed; the callback fails once.
      counter.operations = counter.operations + 1
      display.lastCallbackFailure = phase .. ": " .. tostring(failure)
      if callbackFailed then return end
      callbackFailed = true
      counter.failed = counter.failed + 1
      if phase == "later" then
        History("failed")
        if restricted then counter.restrictedFailed = counter.restrictedFailed + 1; History("restrictedFailed") end
      end
    end
    if display.styleEarly then
      -- A button that could not be built is counted; the failure stops the
      -- build (Apply). Other builds raise as before.
      local okBuild, built = pcall(BuildButton, container, button, withBox, carrierFlow, inFlow)
      if not okBuild then
        display.earlyFailed = display.earlyFailed + 1
        display.styleError = display.styleError or tostring(built)
        Count(phase, "failed", "build: " .. tostring(built))
        return
      end
      native = built
    elseif Restricted() then
      -- ForeverAuras: a button the client adds under aura restrictions to a
      -- display built before them (a container made for its reserve, or a
      -- raised frame count) can already be locked when this runs (seen in
      -- game with 48 displays loaded: "EnableMouse on bad self" from
      -- BuildButton, ten times over). It is left as the client made it and
      -- the display is applied again when the restrictions end, which
      -- builds and styles it (SecretAuraSingle.lua, TakePendingRelayout).
      local okBuild, built = pcall(BuildButton, container, button, withBox, carrierFlow, inFlow)
      if not okBuild then
        -- The client never offers this frame again, so the re-apply must
        -- make new containers (ApplyDisplay, rebuildFresh): applied in
        -- place it would keep the bare button, an empty slot in the list
        -- (seen in game: holes in a buff list that lasted past the fight).
        local owner = region.blizzardAuraDisplay
        if owner then owner.rebuildFresh = true end
        if Display.NotePendingRelayout then Display.NotePendingRelayout(region) end
        Count(phase, "failed", "build: " .. tostring(built))
        return
      end
      native = built
    else
      -- A freshly assigned button can be shown before native flow gives it a
      -- point. Give it a valid origin; flow still places every assigned aura.
      if phase == "later" and independent and not chained and display.slotMain == false then
        firstPoint, firstX, firstY = FirstGroupPosition(display.data)
      end
      if firstPoint then
        pcall(button.SetPoint, button, firstPoint, container, firstPoint, firstX, firstY)
      end
      local okBuild, built = pcall(BuildButton, container, button, withBox, carrierFlow, inFlow)
      if not okBuild then Count(phase, "failed", "build: " .. tostring(built)); error(built, 0) end
      native = built
    end
    -- ForeverAuras (cell chain): the record knows its display, region and
    -- index, so its styling can chain it to the previous record.
    native.region, native.instance, native.record = region, display, #display.buttons + 1
    -- ForeverAuras (independent carriers): the box goes on the row before the
    -- button is styled, while nothing of the button's is restricted yet.
    local boxPlaced = PlaceBox(native)
    if not boxPlaced then Count(phase, "failed", "box: " .. tostring(display.carrierBoxError)) end
    -- The buttons made with the container are styled by ApplyInstance right
    -- after, once; only a button the client adds later (a raised frame count)
    -- is styled here. Styling twice was a fifth of every display's build.
    local styled = true
    if display.styleEarly then
      local ok, err = pcall(Style, native, display.data, region)
      native.styledEarly = ok or nil
      styled = ok
      if ok and boxPlaced then display.earlyOK = display.earlyOK + 1
      else
        display.earlyFailed = display.earlyFailed + 1
        display.styleError = display.styleError or (ok and display.carrierBoxError or tostring(err))
      end
      if not ok then Count(phase, "failed", "style: " .. tostring(err)) end
    elseif display.applied then
      if Restricted() then
        -- As above: a refused styling is made good when the restrictions end.
        local ok, err = pcall(Style, native, display.data, region)
        styled = ok
        if not ok then Count(phase, "failed", "style: " .. tostring(err)) end
        if (not ok or not boxPlaced) and Display.NotePendingRelayout then Display.NotePendingRelayout(region) end
      else
        local ok, err = pcall(Style, native, display.data, region)
        if not ok then Count(phase, "failed", "style: " .. tostring(err)); error(err, 0) end
        if not boxPlaced and Display.NotePendingRelayout then Display.NotePendingRelayout(region) end
      end
    elseif not boxPlaced and Display.NotePendingRelayout then
      Display.NotePendingRelayout(region)
    end
    if not callbackFailed and boxPlaced and styled then
      if phase == "initial" then counter.constructed = counter.constructed + 1
      else
        counter.built = counter.built + 1
        History("built")
        if restricted then counter.restrictedBuilt = counter.restrictedBuilt + 1; History("restrictedBuilt") end
      end
    end
    display.buttons[#display.buttons + 1] = native
  end
  if WantsSlot(data, inFlow, container) then
    local width, height = Display.Dimensions(data)
    local started
    local ok = pcall(container.AddAuraSlot, container, "Auras", FilterString(trigger), {
      candidateFilters = CandidateFilters(data),
      sortMethod = Display.SortOrder(data, trigger),
      initializeFrame = function(button)
        started = true
        -- ForeverAuras: placed here, before the client locks the button
        -- (see PlaceSlotButton). The placement is remembered on the button,
        -- so the Layout of this same build does not write it again (which
        -- a locked button refuses, and which then queued a needless
        -- rebuild after the fight, rc.15 review). In a build under
        -- restrictions a failed placement is counted with the build's
        -- failures (rc.17 review); Layout then places the button later.
        local placed, err = true, nil
        if display.styleEarly then placed, err = pcall(PlaceSlotButton, button, region, data, width, height, display.permanentBar, container)
        else PlaceSlotButton(button, region, data, width, height, display.permanentBar, container) end
        if placed then
          button.faSlotPlaced = {region = region, data = data, width = width, height = height, growth = Display.Growth(data)}
        else
          display.earlyFailed = display.earlyFailed + 1
          display.styleError = display.styleError or tostring(err)
        end
        initializeFrame(button)
      end,
    })
    if ok and display.buttons[1] then
      display.slotMain = true
      display.creating = nil
      return display
    end
    -- A slot can be registered even if its initializer made no artwork.
    -- Park it before falling back to a group. A refused disable leaves
    -- the whole container with the normal failed-construction cleanup.
    if inFlow then
      local registered = ok or container:GetAuraSlotFrame("Auras")
      if issecretvalue(registered) then error("Slot registration unavailable") end
      if registered then container:SetAuraSlotEnabled("Auras", false) end
    end
    -- A refusal before initialization leaves no slot to repair. Reuse
    -- the one-result group on edits. Restricted or partial builds keep
    -- their normal retry, as do explicit fresh builds.
    if not ok and not started and not display.styleEarly then display.slotFallback = true end
    wipe(display.buttons)
  end
  if display.permanentBar then
    -- A refused cold probe retires the entire allocation ledger. Do not
    -- recreate a raid of disabled containers on each restricted activation.
    local owner = region.blizzardAuraDisplay
    if owner.probeBuild then
      local epoch = owner.settingsEpoch or 0
      local failure = owner.slotFailure
      if not failure or failure.epoch ~= epoch then
        failure = {epoch = epoch, count = 0}
        owner.slotFailure = failure
      end
      failure.count = failure.count + 1
      if failure.count >= 2 then
        failure.after = GetTime() + math.min(30, 5 * 2 ^ math.min(3, failure.count - 2))
      end
    end
    error("No native slot for a permanent member bar")
  end
  display.slotMain = false
  if independent and not chained and not display.styleEarly then
    firstPoint, firstX, firstY = FirstGroupPosition(data)
  end
  container:AddAuraGroup("Auras", FilterString(trigger), {
    maxFrameCount = Display.MaxAuras(data),
    candidateFilters = CandidateFilters(data),
    initializeFrame = initializeFrame,
  })
  display.creating = nil
  return display
end
-- Frames cannot be destroyed. Ones no longer used are hidden under a hidden
-- holder, outside every display's frame tree.
local retiredHolder
function Display.RetireFrame(frame)
  if not frame then return end
  if type(Display.summaryCounts) == "table" then Display.summaryCounts.retirementAttempts = (Display.summaryCounts.retirementAttempts or 0) + 1 end   -- (1.2.5 summary: attempts, a refused one counts too)
  retiredHolder = retiredHolder or CreateFrame("Frame")
  retiredHolder:Hide()
  if frame.SetEnabled then frame:SetEnabled(false) end
  frame:Hide()
  frame:ClearAllPoints()
  frame:SetParent(retiredHolder)
end

-- True when a frame's current strata or level differs from the wanted one.
-- Containers made for a Modern Aura Group report secret values; those are
-- always set, as they cannot be compared.
local function Changed(current, wanted)
  return issecretvalue(current) or current ~= wanted
end

-- Like Changed, for a native container whose strata or level this file sets.
-- A secret current value is compared with the value last set here (stored on
-- the instance under key), so a Modern Aura Group container is not re-layered,
-- walking all of its buttons, on every refresh. The stored values are cleared
-- whenever the container changes parent, which resets its layering.
local function LayerChanged(instance, key, current, wanted)
  if issecretvalue(current) then return instance[key] ~= wanted end
  return current ~= wanted
end

local unitFrameGlowSizes = setmetatable({}, {__mode = "k"})

-- A discovery pass or a placement-only retry must confirm the binding
-- before reusing an active glow. Explicit content repairs stay immediate.
function Display.GlowPlacementActive(container, expectedParent)
  if expectedParent then
    local live = container:IsVisible()
    local parent = container:GetParent()
    if issecretvalue(live) or not live or issecretvalue(parent) or parent ~= expectedParent then return false end
  end
  local shown, enabled = container:IsShown(), container:IsEnabled()
  return not issecretvalue(shown) and not issecretvalue(enabled) and shown and enabled
end

function Display.GlowPlacementGUID(unit, cache)
  if not unit or not UnitGUID then return false end
  if cache and cache[unit] ~= nil then return cache[unit] end
  local ok, value = pcall(UnitGUID, unit)
  local guid = ok and not issecretvalue(value) and type(value) == "string" and value ~= "" and value or false
  if cache then cache[unit] = guid end
  return guid
end

-- These are our public, explicitly written anchor offsets. Never sample
-- the size, position or assignment of a button controlled by an aura.
do
local function SameGlowPoint(container, index, anchor, frame, x, y)
  local p, parent, rel, dx, dy = container:GetPoint(index)
  return not (issecretvalue(p) or issecretvalue(parent) or issecretvalue(rel) or issecretvalue(dx) or issecretvalue(dy))
    and p == anchor and parent == frame and rel == anchor and dx == x and dy == y
end

function Display.SameGlowBounds(container, frame, x, y)
  local count = container:GetNumPoints()
  return not issecretvalue(count) and count == 2
    and SameGlowPoint(container, 1, "TOPLEFT", frame, -x, y)
    and SameGlowPoint(container, 2, "BOTTOMRIGHT", frame, x, -y)
end
end

local function AnchorUnitGlow(container, frame, stable)
  local size = unitFrameGlowSizes[frame]
  if not size then
    size = {x = 0, y = 0}
    unitFrameGlowSizes[frame] = size
    TimedHookScript(frame, "OnSizeChanged", function() Display.UnitFramesChanged() end)
  end
  local width, height = frame:GetSize()
  if not issecretvalue(width) and not issecretvalue(height) then
    -- Proc artwork has a transparent inset. Use fixed layout margins, not a
    -- looping Scale animation. Keep the last public margins if layout is secret.
    size.x, size.y = width * 0.2, height * 0.2
  end
  if stable then
    local ok, matches = pcall(Display.SameGlowBounds, container, frame, size.x, size.y)
    if ok and matches then

      return
    end
  end
  container:ClearAllPoints()
  container:SetPoint("TOPLEFT", frame, "TOPLEFT", -size.x, size.y)
  container:SetPoint("BOTTOMRIGHT", frame, "BOTTOMRIGHT", size.x, -size.y)
end

function Display.UpdateDetachedFrameLevels(region)
  local native = region.blizzardAuraDisplay
  if not native or not native.active then return end

  -- ForeverAuras (1.3.10-dev.1, Astra's nameplate review, item 1): the scan of every
  -- container's level only serves detached elements; a display with none (every
  -- nameplate debuff display) leaves without touching its containers. Read from the
  -- region's actual elements, not assumed from the display kind.
  local detached = false
  for _, element in ipairs(region.subRegions or {}) do
    if element.secretAuraDetached then detached = true; break end
  end
  if not detached then return end
  local level = region:GetFrameLevel()
  for _, instance in ipairs(native.instances) do
    -- A Modern Aura Group's containers may report a secret level; they sit
    -- just above the region, which the reserve below covers.
    if not Locked(instance.container) then
      local containerLevel = instance.container:GetFrameLevel()
      if not issecretvalue(containerLevel) then level = math.max(level, containerLevel) end
    end
  end
  -- Reserve the native button, three levels per element, and glow/cooldown children.
  -- Only container frames are inspected; native aura buttons may be inaccessible.
  level = level + #(native.data.subRegions or {}) * 3 + 8
  for index, element in ipairs(region.subRegions or {}) do
    if element.secretAuraDetached and not Locked(element) then element:SetFrameLevel(level + index) end
  end
end

-- Ignore Dead / Ignore Disconnected: that unit's part of the display is hidden.
local function UnitIgnored(trigger, unit)
  if not unit or not trigger then return false end
  local confirmed = true
  if trigger.ignoreDisconnected then
    local ok, connected = pcall(UnitIsConnected, unit)
    if not ok or issecretvalue(connected) then confirmed = false
    elseif connected == false then return true, confirmed
    elseif connected ~= true then confirmed = false end
  end
  if trigger.ignoreDead then
    local ok, dead = pcall(UnitIsDeadOrGhost, unit)
    if not ok or issecretvalue(dead) then confirmed = false
    elseif dead == true then return true, confirmed
    elseif dead ~= false then confirmed = false end
  end
  -- Ignore out of checking range (ignoreInvisible, as Aura (Legacy)): a group
  -- member too far away for the client to see has no readable auras either.
  -- Offered for groups only, and applied only there.
  if trigger.ignoreInvisible and groupModes[trigger.unit] then
    local ok, visible = pcall(UnitIsVisible, unit)
    if not ok or issecretvalue(visible) then confirmed = false
    elseif visible == false then return true, confirmed
    elseif visible ~= true then confirmed = false end
  end
  return false, confirmed
end

-- A recorded refusal can outlive an unload. Weak keys keep that debt until
-- the owner succeeds or is collected, without retaining its instance or clip.
local pendingStatusAlpha = setmetatable({}, {__mode = "k"})
function Display.HasPendingStatusAlpha()
  return next(pendingStatusAlpha) ~= nil
end
function Display.SetStatusAlphaPending(owner, pending)
  if owner.statusAlphaPending ~= pending then
    owner.statusAlphaPending = pending
    pendingStatusAlpha[owner] = pending
  end
end

-- Shared with SecretAuraGrid.lua (a grid member's group is switched off).
Display.UnitIgnored = UnitIgnored

local function ApplyUnitStatus(instance, trigger, hidden, confirmed)
  if not confirmed then hidden = UnitIgnored(trigger, instance.visible and instance.boundUnit) end
  -- Settling after a unit change (see the binding below).
  if instance.settleUntil and GetTime() < instance.settleUntil then hidden = true end
  instance.statusHidden = hidden or nil
  -- (dev.90) a container muted for the editor stays at alpha 0 (RefreshUnits)
  -- ForeverAuras 1.2.10 (Dan's reminders gone after a wipe until a reload): a container the client
  -- has locked (a death in combat) takes no alpha; before, the status was still recorded as applied,
  -- so a later event found nothing to do and the part stayed faded for the session. The write is
  -- owed instead (statusAlphaPending) and made when restrictions end (statusEvents below).
  -- ForeverAuras 1.2.10-dev.3 (Dan: reminders stuck in combat until combat drop since dev.2): alpha is
  -- not a protected write, so a container that is merely protected in combat (Display.Busy) still takes
  -- it, as it always did; only a forbidden or unparentable container (Display.Locked) owes the write.
  if not (Display.Locked and Display.Locked(instance.container)) and pcall(instance.container.SetAlpha, instance.container, (hidden or instance.previewMuted) and 0 or instance.baseAlpha or 1) then
    local linked = not instance.permanentBar or Display.LinkPermanentBar(instance.permanentBar,
      instance.visible and not hidden and not instance.previewMuted and not instance.retainedMuted and not instance.recipientRetry)
    if not linked then pcall(instance.container.SetAlpha, instance.container, 0) end
    Display.SetStatusAlphaPending(instance, not linked or nil)
    if instance.tooltipCount or instance.tooltipDirty then Display.MuteAuraTooltips(instance) end
  else
    Display.SetStatusAlphaPending(instance, true)
  end
end

local function UpdateBoundAuraContainer(container)
  container:UpdateAllAuras()
end

-- A protected layout can still accept the native content delegate. This is
-- only a request: no aura state or secret geometry is read, and no frame
-- configuration changes. Existing unit-refresh recovery owns any refusal.
-- Return accepted/refused request counts; ineligible containers return 0, 0.
function Display.RequestBoundAuraRefresh(container, boundUnit, unit, shown, force)
  if not (container and force and shown and unit and boundUnit == unit and container.faEnabled == true) then return 0, 0 end
     -- (dev.10) before the call: a refused request is still a request
  local ok = pcall(UpdateBoundAuraContainer, container)
  if ok then   return 1, 0 end
  return 0, 1
end

-- A unit-frame row has independent positions for each unit. Keep its existing
-- containers on surviving tokens when the eligible roster grows or shrinks.
-- During a partial build, keep the same eligible units the roster order selected.
local function KeepFrameSlots(units, instances)
  local count = math.min(#units, #instances)
  local ordered = true
  for index = 1, count do
    if instances[index].boundUnit ~= units[index] then ordered = false; break end
  end
  if ordered then return units end

  local needed, slots = {}, {}
  for index = 1, count do needed[units[index]] = true end
  for index, instance in ipairs(instances) do
    local token = instance.boundUnit
    if token and needed[token] then
      slots[index], needed[token] = token, nil
    end
  end
  local free = 1
  for index = 1, count do
    local token = units[index]
    if needed[token] then
      while slots[free] do free = free + 1 end
      slots[free] = token
    end
  end
  return slots
end

-- The member each list of a display belongs to, as RefreshUnits binds them, for
-- a display that is not bound right now.
function Display.UnitSlots(region)
  local native = region.blizzardAuraDisplay
  local trigger = Display.GetTrigger(native.data)
  if not trigger then return {} end
  local units = UnitTokens(trigger, nil, native.screenMemberMode)
  if groupModes[trigger.unit] and Display.FlowFrameMode(native.data) == "UNITFRAME" then
    units = KeepFrameSlots(units, native.instances)
  end
  return units
end

local function SetRaidListParent(container, parent)
  container:SetParent(parent)
  local actual = container:GetParent()
  return not issecretvalue(actual) and actual == parent
end

function Display.FrameGroupVisible(region)
  local visible = region:IsVisible()
  return not issecretvalue(visible) and visible
end

-- unitChanged: the token may now name another unit. Every active part of
-- the display must request content for that unit while retaining its layout.
local function RefreshUnits(region, removedUnit, changedUnit, unitChanged, plateIndices, unitFramesByToken, rosterRead, memberIndex, repairs, worldRefresh, placementRetry)
  local native = region.blizzardAuraDisplay
  if not native or not native.active then return end
  region.faBindOwed = nil
  -- A placement can reuse live content. Only an explicit refresh owns earlier requests.
  local through = unitChanged and Display.refreshTokenSerial or 0
  -- Never lose a content retry if a later update fails before visiting
  -- the first protected member (or if an earlier placement is still owed).
  if (lockedUnits[region] == "placement" or type(lockedUnits[region]) == "table")
    and (unitChanged or changedUnit or removedUnit or not unitFramesByToken) then

    lockedUnits[region] = true
  end
  if native.groupResultOwned then return end -- The aggregate has its own roster subscriptions.
  if native.memberNameRoster then native.memberNameRoster = nil end
  if native.instanceQueue and not IsPreview() and Display.FlushInstanceQueue then Display.FlushInstanceQueue(region) end
  local data = native.data
  local trigger = Display.GetTrigger(data)
  -- No Aura (Modern) trigger drives the display right now: nothing to bind.
  if not trigger then return end
  -- The host can be locally shown before its first grow. A missing
  -- slot must also gate detached containers and glows on later refreshes.
  local frameGroup = region.faFrameGroup
  local frameSlot = frameGroup and frameGroup.frameSlot
  local inLayout = not frameGroup or IsPreview() or (frameSlot and Display.FrameGroupVisible(region)) or false
  local fields = native.recipientTextFields
  local firstNames
  if fields and region:IsShown() then
    Display.recipientNameDisplays = Display.recipientNameDisplays or {}
    firstNames = not Display.recipientNameDisplays[region]
    Display.recipientNameDisplays[region] = true
  end
  local settings = data.blizzardAuraDisplay
  -- ForeverAuras: the parts of a refresh are timed for the profiler
  -- (/fa pprint), to read a slow build of many displays (issue #136).
  Private.StartProfileSystem("aura (modern) - units: tokens")
  -- Nameplate slots have a fixed index even when plates disappear or filters
  -- exclude a unit. A targeted event already gives us its canonical unit token.
  local plateIndex
  if trigger.unit == "nameplate" and type(changedUnit) == "string" and not issecretvalue(changedUnit) then
    local index = tonumber(changedUnit:match("^nameplate([1-9]%d?)$"))
    if index and index <= UnitCount("nameplate") then plateIndex = index end
  end
  local units
  if trigger.unit ~= "nameplate" then plateIndices = nil end
  if not memberIndex and not plateIndex and not plateIndices then
    if not changedUnit and not removedUnit then native.unresolvedRosterClasses = nil end
    if native.rosterClassRetry then wipe(native.rosterClassRetry.units) end
    units = UnitTokens(trigger, region, native.screenMemberMode)
  end
  if units and groupModes[trigger.unit] then Display.GrowReserve(region, trigger, #units) end
  -- Somebody who has joined since, or a new nameplate, can need a list that is
  -- still to be made, or set up again, with the spare ones. It is no spare one
  -- any more: it comes next and this pass runs again (DrainInstanceQueues).
  local reserve = native.instanceQueue
  if reserve and reserve.background then
    local group = units and groupModes[trigger.unit]
    local highest = group and #units or plateIndices and plateIndices[#plateIndices] or plateIndex
    highest = highest and math.min(highest, reserve.total) or 0
    if highest >= reserve.nextIndex then
      reserve.needed = math.max(highest, not group and reserve.needed or 0)
      reserve.plates = not group or nil
    elseif group then
      reserve.needed = nil
    end
  end
  Private.StopProfileSystem("aura (modern) - units: tokens")
  local growth = Display.Growth(data)
  local vertical = growth == "UP" or growth == "DOWN" or growth == "CENTER_VERTICAL"
  -- A Modern Aura Group grouped by frame places these on unit frames or
  -- nameplates itself (RelinkFlowUnits, below).
  local frameMode = Display.FlowFrameMode(data)
  if frameMode == "UNITFRAME" and groupModes[trigger.unit] and not IsPreview() then
    if units then units = KeepFrameSlots(units, native.instances) end
    -- Members keep their slot, so one can stand behind the last of them.
    if units and reserve and reserve.background then
      for index in pairs(units) do
        if index >= reserve.nextIndex and index > (reserve.needed or 0) then reserve.needed = index end
      end
    end
  else
    rosterRead = nil
  end
  if reserve and reserve.needed then Display.WakeReserve() end
  -- ForeverAuras (1.3.6-dev.1, Astra's nameplate combat-end review): what a
  -- unit refresh is asked to do and what it visits, counted into the hitch
  -- capture only (/fa phitch); nothing here runs when no capture is active.
  local counting = false
  -- ForeverAuras (1.3.6-dev.12, Astra's dev.10 review): changedUnit is one
  -- token (a string) or a SET of tokens (a table, from the restriction-end
  -- drain), refreshed in this one pass; the instances it names are selected
  -- BEFORE anything is asked of their containers, so an unrelated instance is
  -- neither visited nor lock-checked. A full pass (no token) covers every
  -- token; what it cannot do now it marks for the whole region again
  -- (lockedUnits), so tokens owed from earlier targeted events are no longer
  -- separately owed once that pass has run (below the loop).
  -- (Astra's dev.12 review) a token is acknowledged only when its instance's
  -- refresh has run to the end: a refresh that stops early (an error in a
  -- write) leaves it, and every token not yet reached, owed to the next drain.
  local tokenSet = type(changedUnit) == "table" and changedUnit or nil
  local owed = pendingTokens[region]
  local fullPass = not changedUnit and not removedUnit
  -- Plain Smart Group icons can also defer a pure placement. Only a
  -- continuously visible icon with a known glow owner can use that path.
  local directGlow = (placementRetry or unitFramesByToken) and frameMode ~= "UNITFRAME"
    and trigger.unit == "group" and data.regionType == "icon" and data.anchorFrameType == "UNITFRAME"
    and settings and settings.unitGlow == true and not fields and not Display.FlowGroup(data)
    and Display.FlashLength(data) == 0
  if placementRetry and not directGlow and frameMode ~= "UNITFRAME" then
    -- A direct display may have changed while waiting for a safe placement.
    placementRetry, unitChanged = false, true
  end
  local placementOnly = unitFramesByToken and fullPass and not unitChanged and not owed
    and (frameMode == "UNITFRAME" or directGlow) and groupModes[trigger.unit] and not pending[region] and not lockedHide[region]
    and not native.applying and not native.instanceQueue and InCombatLockdown() and not IsPreview()
  local selected = 0
  if counting then
    local what = "all tokens"
    if tokenSet then local n = 0; for _ in pairs(tokenSet) do n = n + 1 end; what = ("%d owed tokens, one pass"):format(n)
    elseif changedUnit then what = "one token" elseif removedUnit then what = "one removed" end

       -- (1.3.6-dev.17, diagnostic) the display
  end
  -- A single public plate token has a fixed slot. Other modes can still
  -- have outstanding name or layout work on earlier slots.
  local first = memberIndex or (plateIndex and not fields and not native.screenMemberMode and plateIndex) or 1
  -- These depend on the settings alone: asked once, not for every member.
  local layoutRead, wraps, compact
  for position = first, memberIndex or #(plateIndices or native.instances) do
    local index = plateIndices and plateIndices[position] or position
    local instance = native.instances[index]
    if not instance then break end -- ascending public slots; later ones have not been built either
    local container = instance.container
    local unit
    if units then unit = units[index]
    elseif plateIndices then unit = "nameplate" .. index
    elseif memberIndex or index == plateIndex then unit = changedUnit end
    -- A list that is still to be set up again (DrainInstanceQueues) has the old
    -- settings. Nobody gets it before it has its turn, which comes next if
    -- somebody is waiting for it.
    if unit and reserve and reserve.background and index >= reserve.nextIndex
      and (trigger.unit == "nameplate" or groupModes[trigger.unit] and (frameMode == "UNITFRAME"
        or data.regionType == "icon" and data.anchorFrameType == "UNITFRAME" and not Display.FlowGroup(data)))
      and instance.appliedConfig ~= native.instances[1].appliedConfig then
      if trigger.unit == "nameplate" and index > (reserve.needed or 0) and C_NamePlate.GetNamePlateForUnit(unit) then
        reserve.needed, reserve.plates = index, true
        Display.WakeReserve()
      end
      unit = nil
    end
    -- Record protection separately from denied access. Probe accessibility
    -- once and only on the complete placement pass in combat.
    local inaccessible = placementOnly and not instance.recipientRetry and Display.Locked(container)
    if instance.frameAbandoned then
      -- A failed group retirement is awaiting a fresh ordinary pool.
    elseif changedUnit and not (tokenSet and unit ~= nil and tokenSet[unit] or unit == changedUnit) then
      -- not selected: nothing is asked of this instance
    elseif instance.timeTail and Display.KeepTimeTail(instance, region, unit, unitChanged, IsPreview() or editorRetaining, worldRefresh) then
      selected = selected + 1
    elseif instance.recipientRetry and Restricted() then
      -- A member label was refused. Do not re-enable this same host in
      -- the unit refresh that follows the name event.
      lockedUnits[region] = true
    elseif inaccessible or (placementOnly and container and container.IsProtected and container:IsProtected())
      or (not placementOnly and Locked(container)) then
      selected = selected + 1
      -- ForeverAuras (1.3.6-dev.10/12): a targeted event owes work for the
      -- token it could not serve; a full refresh (no token) still marks the
      -- whole region as before.
      if changedUnit then
        if unit ~= nil then
          local queued = pendingTokens[region] or {}
          pendingTokens[region] = queued
          Display.refreshTokenSerial = Display.refreshTokenSerial + 1
          queued[unit] = Display.refreshTokenSerial
        end
      elseif placementOnly and not inaccessible and instance.visible and instance.boundUnit == unit
        and (not directGlow or (unit and instance.unitGlow and instance.unitGlow.wanted
          and instance.unitGlow.playerGUID and instance.unitGlow.boundUnit == unit
          and not instance.single and not instance.popup and not instance.retryRaidParent))
        and container.faEnabled == true and container.faPending == nil
        and not instance.retainedMuted and not instance.previewMuted then
        -- Discovery and resize ask for placement only. Retry that same pass after
        -- lockdown. A roster change or a failed content update still wins.
        if counting and not lockedUnits[region] then native.faUnitRetryNote = "main frame placement" end
        lockedUnits[region] = lockedUnits[region] or "placement"
      else
        if counting and lockedUnits[region] ~= true then
          native.faUnitRetryNote = inaccessible and "main frame inaccessible"
            or unitChanged and "binding while locked" or not instance.visible and "hidden frame locked"
            or not placementOnly and "full pass while locked" or "main binding unsettled"
        end
        lockedUnits[region] = true
      end

      -- Re-read every active part for this token, not only its live picture:
      -- Always/Missing clips and row measurements must observe the same unit.
      -- Protected geometry remains deferred through lockedUnits above.
      local accepted, refused = 0, 0
      if unitChanged and instance.visible == true
        and not instance.retainedMuted and not instance.previewMuted and not IsPreview() then
        accepted, refused = Display.RequestBoundAuraRefresh(container, instance.boundUnit, unit, true, true)
        local a, r = Display.RefreshSingleContent(instance, unit, true, true)
        accepted, refused = accepted + a, refused + r
        a, r = Display.RefreshFlowContent(instance, unit, true, true)
        accepted, refused = accepted + a, refused + r
        local glow = instance.unitGlow
        if glow and glow.wanted and settings.unitGlow == true and not native.unitGlowsHidden then
          a, r = Display.RequestBoundAuraRefresh(glow.container, glow.boundUnit, unit, true, true)
          accepted, refused = accepted + a, refused + r
        end
      end
      if unitChanged and Display.BuildReporting and Display.BuildReporting() then CombatBuildReport(("%s: container %d is locked: content refresh requests accepted %d, refused %d (the full refresh waits for restrictions to end)"):format(tostring(data.id), index, accepted, refused)) end
      if counting and (accepted > 0 or refused > 0) then


      end
    else
      selected = selected + 1
      -- In a Modern Aura Group the group's mode decides (screen, unit frames or
      -- nameplates); the display's own anchor is not used for its auras.
      local unitFrames, nameplates
      if Display.FlowGroup(data) then
        unitFrames, nameplates = frameMode == "UNITFRAME", frameMode == "NAMEPLATE"
      else
        unitFrames = data.anchorFrameType == "UNITFRAME"
        nameplates = not unitFrames and Display.UsesNameplates(data)
      end
      local anchorFrame
      if unit then
        if unitFrames then
          if repairs and unitFramesByToken and unitFramesByToken.checkParents then
            local ok, old = pcall(Display.RepairFrameParent, instance, unit)
            if ok and old then
              unitFramesByToken.checkParents[unit] = old
              anchorFrame = old
            end
          end
          local known = unitFramesByToken and unitFramesByToken.knownParents
          if known and not unitFramesByToken[unit] and known[unit] and instance.visible
            and instance.anchored and instance.boundUnit == unit and instance.anchoredTo == known[unit]
            and not instance.retainedMuted and not instance.previewMuted and not instance.retryRaidParent
            and not known[unit]:IsForbidden() and not Restricted() then
            local ok, token = pcall(SecureButton_GetUnit, known[unit])
            if ok and not issecretvalue(token) and token == unit then
              -- As for a normal lookup, cache a winner only once it is used.
              unitFramesByToken[unit] = known[unit]
            end
          end
          anchorFrame = anchorFrame or Display.ResolveUnitFrame(unit, unitFramesByToken)
        elseif nameplates and unit ~= removedUnit then
          -- ForeverAuras: the plate's visible bar, as the flow groups use (SecretAuraFlow.lua, NameplateAnchor).
          anchorFrame = Display.NameplateAnchor and Display.NameplateAnchor(unit) or C_NamePlate.GetNamePlateForUnit(unit)
        end
      end
      if anchorFrame and anchorFrame:IsForbidden() then anchorFrame = nil end
      -- Live aura visibility must not affect the editor samples.
      Private.StartProfileSystem("aura (modern) - units: bind")
      local wouldShow = inLayout and unit ~= nil and (region:IsShown() or region.faFrameBinding) and (not (unitFrames or nameplates) or anchorFrame ~= nil)
        and not native.gridMember and Display.UnitEligible(trigger, unit)
      local shown = not IsPreview() and wouldShow
      if shown and native.screenMemberMode and not Display.EnsureMemberMissing(region, data, trigger, instance) then
        wouldShow, shown = false, false
      end
      -- ForeverAuras (dev.90, Dan's A icons; Astra's order-stability note): in
      -- the editor a LIVE container that would be shown is not disabled (that
      -- made the client release every aura's button and hand them out again in
      -- another order when the editor closed); it is kept enabled and bound,
      -- hidden by alpha alone while the editor's samples draw in its place,
      -- and shown again as it is when the editor closes. Its unit events keep
      -- it current meanwhile. Only a container that is already live on this
      -- unit and parent qualifies; anything else takes the ordinary path.
      -- An erased Missing look (SecretAuraSingle.lua) draws the aura slot and
      -- the Missing look in one frame buffer: the slot's parent is that stage.
      local parent = unitFrames and data.anchorFrameParent ~= false and anchorFrame
        or (Display.MissingStage and Display.MissingStage(instance)) or native.memberBarWindow or region
      local muted = IsPreview() and wouldShow and container.faEnabled == true and instance.boundUnit == unit
        and container:GetParent() == parent and not Locked(container)
      if muted then shown = true end
      -- (dev.92) a container retained through the editor (QuietInstance) is live: shown again as it is when
      -- its display is loaded again, or kept muted while the editor is open
      -- (dev.93, Dan's dev.92 lines) the binding pass during the pause (the region hidden, the editor not yet
      -- open) retains a live container the same way instead of disabling it
      if editorRetaining and not shown and not instance.retainedMuted and container.faEnabled == true and not Restricted()
        and instance.boundUnit == unit and container:GetParent() == parent and not Locked(container) then
        RetainInstance(instance, region)
      end
      if instance.retainedMuted and container.faEnabled ~= true then
        -- (dev.96) retained but disabled meanwhile (an ordinary quiet): the retention is over for it, the
        -- ordinary path below parents it back and enables it
        instance.retainedMuted = nil
        retainedInstances[instance] = nil
      end
      if instance.retainedMuted and container.faEnabled == true then
        -- (dev.97) and only under a parent that is visible: moved under a hidden one, the container would
        -- hide and the client rebuild it when shown (the region's OnShow runs this pass again)
        muted = true
        -- A nameplate can leave while its list lives under the editor holder.
        -- Let the normal hidden path disable that list when the region returns.
        if not IsPreview() and (wouldShow or (nameplates and trigger.unit == "nameplate" and region:IsShown())) then
          local ok, visible = pcall(parent.IsVisible, parent)
          if ok and not (issecretvalue and issecretvalue(visible)) and visible then
            muted = not RestoreRetained(instance, parent)
          end
          if muted then lockedUnits[region] = true end
        end
        if muted then shown = true end
      end
      -- Nothing about the container's content changes when it keeps its unit,
      -- parent, enabled state and visibility, and no nameplate was reassigned
      -- (removedUnit/changedUnit): Blizzard keeps a live container current from
      -- UNIT_AURA itself, so the enable and full refresh below are skipped then.
      -- The same holds for its anchors: they are set again only when the frame
      -- they hang from changed (unit frames and nameplates come and go).
      -- unitChanged alone does not force this refresh: enabling and refreshing
      -- every aura slot on each target change was a visible stutter; a kept
      -- token's slot is re-read in place instead (below).
      local popup = instance.popup
      if popup and (not shown or muted or unit ~= "player" or popup.live ~= true
          or not popup.host.faEnabled or instance.retainedMuted or instance.previewMuted) then
        Display.StopPopup(popup, not shown and instance or nil)
        popup = nil
      end
      local oldParent = container:GetParent()
      local unchanged = instance.boundUnit == unit and (oldParent == parent or instance.retainedMuted)
        and (popup or container.faEnabled == true) and (instance.visible == true or instance.retainedMuted or instance.previewMuted)
        and not removedUnit and (not changedUnit or memberIndex ~= nil)
      local reanchor = not unchanged or instance.anchoredTo ~= (anchorFrame or region) or not instance.anchored
        or instance.frameSlot ~= frameSlot
      -- The discovery pass still visits and places every frame. Only
      -- neighbours with unchanged bindings can skip a forced content reread.
      local unitChanged = unitChanged or (repairs and (repairs[index] or reanchor or not unchanged)) and true
      if placementRetry and (directGlow or (instance.unitGlow and settings.unitGlow and trigger.unit == "group"))
        and not unitChanged then
        local glow = instance.unitGlow
        if reanchor or not shown or muted or not glow or not glow.wanted or Display.FlashLength(data) > 0
          or glow.boundUnit ~= unit or not glow.playerGUID or instance.retryRaidParent
          or container.faPending ~= nil or instance.single or instance.popup or IsPreview()
          or Display.GlowPlacementGUID(unit) ~= glow.playerGUID then
          unitChanged = true
        else
          local ok, active = pcall(Display.GlowPlacementActive, container, parent)
          if not ok or not active then unitChanged = true end
        end
      end
      local guid
      if rosterRead and shown and not muted and not instance.retainedMuted and not instance.previewMuted and not lockedUnits[region]
        and (rosterRead.record or (not reanchor and rosterRead.completed[instance])) then
        guid = rosterRead.units[unit]
        if guid == nil then
          local ok, value = pcall(UnitGUID, unit)
          guid = ok and not issecretvalue(value) and type(value) == "string" and value ~= "" and value or false
          rosterRead.units[unit] = guid
        end
        -- Both events still check every unit's eligibility and current frame.
        -- Only skip the duplicate buff reread for a verified, unchanged player.
        if not rosterRead.record and guid and rosterRead.completed[instance] == guid then unitChanged = false end
      end
      -- ForeverAuras (dev.89, Astra's dev.88 review P2): "anchored" is committed only once the intended
      -- placement went through (below); a refused one leaves it pending and the restriction-end refresh
      -- (lockedUnits) tries again
      local placedOK = true
      local movedLive = false
      if instance.boundUnit ~= unit or (oldParent ~= parent and not instance.retainedMuted) then
        -- Raid frames can exchange positions while their lists still track the same tokens.
        -- Keep a working list enabled on a frame-only move. Its contents are reread below,
        -- because a token may now name a different player even if the GUID is unreadable.
        if rosterRead and shown and instance.visible == true and instance.boundUnit == unit
          and parent == anchorFrame and oldParent == instance.anchoredTo and instance.anchored
          and container.faEnabled == true and not muted and not instance.previewMuted
          and not lockedUnits[region] and not InCombatLockdown() then
          local ok, moved = pcall(SetRaidListParent, container, parent)
          movedLive = ok and moved
          if movedLive then

          else
            instance.retryRaidParent = true
          end
        end
        if not movedLive then
          container:SetEnabled(false)
          if unit then container:SetUnit(unit);  end
          -- A plate can leave or arrive without changing its slot's token.
          -- A different or opaque binding still invalidates the index.
          if native.statusIndexedCount and (trigger.unit ~= "nameplate" or issecretvalue(unit)
            or issecretvalue(instance.boundUnit) or instance.boundUnit ~= unit) then
            native.statusIndexedCount = nil
          end
          instance.boundUnit = unit
          -- A previous mode may still own a slot during a restricted rebind.
          -- Once a nameplate or unreadable token was bound, keep checking this display.
          if not native.statusMayHaveNameplates and (issecretvalue(unit)
            or (type(unit) == "string" and unit:find("^nameplate%d+$"))) then
            native.statusMayHaveNameplates = true
          end
          oldParent = container:GetParent()
          if oldParent ~= parent then
            if instance.retryRaidParent then
              local ok, moved = pcall(SetRaidListParent, container, parent)
              if not (ok and moved) then
                -- Keep every part quiet on its old frame until placement can be made.
                lockedUnits[region] = true
                shown, anchorFrame, parent, placedOK = false, nil, oldParent or region, false
              end
            else
              container:SetParent(parent)
            end
          end
        end
        if oldParent ~= parent then

          instance.appliedStrata, instance.appliedLevel = nil, nil
        end
      end
      if instance.retryRaidParent and placedOK then instance.retryRaidParent = nil end
      instance.anchoredTo = anchorFrame or region
      if instance.single and instance.single.hideUnusedStage and not Display.HideUnusedSingleStage(instance) then
        lockedUnits[region] = true
      end
      local inheritsRegionAlpha = parent == region or parent == native.memberBarWindow or (instance.single and parent == instance.single.stage)
      instance.baseAlpha = inheritsRegionAlpha and 1 or data.alpha or 1
      -- Strata and level are set only when they change: each change walks
      -- every button of the container.
      local strata = (data.frameStrata == nil or data.frameStrata == 1) and parent:GetFrameStrata() or region:GetFrameStrata()
      if LayerChanged(instance, "appliedStrata", container:GetFrameStrata(), strata) then
        container:SetFrameStrata(strata)

        instance.appliedStrata = strata
      end
      -- Kept for the Missing look: containers in a Modern Aura Group report secret levels.
      instance.drawStrata, instance.drawLevel = strata, nil
      Private.StopProfileSystem("aura (modern) - units: bind")
      Private.StartProfileSystem("aura (modern) - units: anchor")
      if unitFrames then
        -- Keep native aura content above the unit glow and its two child layers.
        local level = anchorFrame and settings.unitGlow and anchorFrame:GetFrameLevel() + unitGlowFrameLevel + 3 or parent:GetFrameLevel() + 1
        if LayerChanged(instance, "appliedLevel", container:GetFrameLevel(), level) then
          container:SetFrameLevel(level)
          instance.appliedLevel = level
        end
        instance.drawLevel = level
        if not frameMode and reanchor then
          container:ClearAllPoints()
          if frameSlot then
            container:SetPoint(frameSlot.point, anchorFrame or region, frameSlot.relative, frameSlot.x, frameSlot.y)
          else
            container:SetPoint(data.selfPoint or "CENTER", anchorFrame or region, data.anchorPoint or "CENTER", data.xOffset or 0, data.yOffset or 0)
          end
        end
      elseif native.screenMemberMode then
        -- Placed together after this pass has updated public roster eligibility.
      elseif frameMode then
        -- Placed by RelinkFlowUnits.
      elseif not reanchor then
        -- Same anchor frame as before: the points stand.
      elseif instance.centerLead then
        placedOK = Display.PlaceLeadingPoint(container, region)
      elseif instance.fallbackClipMargin and native.flow and growth == "RIGHT"
        and instance.single and instance.single.missing and instance.single.missing.mainClip == container
        and native.flow.start and Display.ContentAnchor(region) == native.flow.start
        and container.faPlace and container.faPlace[1] == "TOPLEFT" and container.faPlace[2] == native.flow.start
        and container.faPlace[3] == "TOPLEFT" and container.faPlace[4] == 0 and container.faPlace[5] == 0 then
        -- Layout already placed this fixed Always cell on the row start.
        -- Clearing and retrying a successful point can split the two sides
        -- of its missing clip if the second write is refused.
      elseif nameplates then
        container:ClearAllPoints()
        if data.anchorFrameType == "NAMEPLATE" then
          -- Anchored to nameplates: the display's Position and Size settings.
          container:SetPoint(data.selfPoint or "BOTTOM", anchorFrame or region, data.anchorPoint or "TOP", data.xOffset or 0, data.yOffset or 0)
        else
          -- Nameplate unit on a screen anchor: above the plate (older auras
          -- may still carry their own offsets).
          container:SetPoint("BOTTOM", anchorFrame or region, "TOP", settings.nameplateX or 0, settings.nameplateY or 8)
        end
      else
        local direction = growth
        local anchor = direction == "LEFT" and "TOPRIGHT" or direction == "UP" and "BOTTOMLEFT" or "TOPLEFT"
        -- ForeverAuras (dev.87, Dan's D after a combat reload): under restrictions the container is not cleared
        -- before it is anchored again (the anchor below may be refused, and a container with no anchors has no
        -- place: D's main list "left nil" after its combat build); a point set again replaces its anchor
        if not Restricted() then container:ClearAllPoints() end
        if not layoutRead then
          layoutRead, wraps, compact = true, Display.IconsPerRow(data), CompactUnits(data)
        end
        if wraps then
          AnchorWrappedList(container, region, data)
        elseif direction == "CENTER_HORIZONTAL" or direction == "CENTER_VERTICAL" then
          container:SetPoint("CENTER", region, "CENTER")
        elseif instance.permanentBar then
          -- Slot artwork uses the member's stable root, independent of container size.
          container:SetPoint(anchor, region, anchor)
        elseif compact and index > 1 then
          local previous = native.instances[index - 1].container
          local edge = direction == "LEFT" and "TOPLEFT" or direction == "UP" and "TOPLEFT"
            or direction == "DOWN" and "BOTTOMLEFT" or "TOPRIGHT"
          container:SetPoint(anchor, previous, edge,
            vertical and 0 or (direction == "LEFT" and 1 or -1),
            vertical and (direction == "UP" and -1 or 1) or 0)
        else
          -- In a Modern Aura Group the content starts where the previous display ends.
          placedOK = Display.AnchorToContent(container, anchor, region, anchor) and true or false
        end
      end
      if reanchor then
        if instance.frameSlot ~= frameSlot then instance.frameSlot = frameSlot end
        instance.anchored = placedOK
        if not placedOK then lockedUnits[region] = true end
      end
      Private.StopProfileSystem("aura (modern) - units: anchor")
      Private.StartProfileSystem("aura (modern) - units: status")
      if instance.missingSlot and reanchor and not native.screenMemberMode and Display.Locked(instance.missingSlot) then
        -- Keep the previous anchor until the normal placement retry.
        instance.anchored, lockedUnits[region] = false, true
      elseif instance.missingSlot and reanchor and not native.screenMemberMode then
        local slotPoint
        if frameMode then slotPoint = Display.FlowUnitStart(Display.FlowGroup(data))
        elseif unitFrames then slotPoint = frameSlot and frameSlot.point or data.selfPoint or "CENTER"
        elseif nameplates then slotPoint = data.anchorFrameType == "NAMEPLATE" and (data.selfPoint or "BOTTOM") or "BOTTOM" end
        instance.missingSlot:ClearAllPoints()
        if not (slotPoint and pcall(instance.missingSlot.SetPoint, instance.missingSlot, slotPoint, container, slotPoint)) then
          slotPoint = "TOPLEFT"
          instance.missingSlot:SetPoint(slotPoint, region, slotPoint)
        end
        instance.missingSlot.faPoint, instance.missingSlot.faPlace = slotPoint, nil
      end
      -- Flash (StyleFlash): whenever the client re-reads a unit's auras (a new
      -- unit, an enable, a nameplate that came back or a new unit behind a
      -- kept token), its existing auras are all assigned at once and would
      -- flash together, though none is new. The container stays hidden until
      -- those flashes have run. A Start animation (StyleAuraAnimations) does
      -- play then, as a display's own Start plays when it first shows.
      local flashLength = Display.FlashLength(data)
      if shown and flashLength > 0 and (container.faEnabled ~= true or not unchanged or unitChanged) then
        instance.settleUntil = GetTime() + flashLength + 0.2
        container.faAtOnce = GetTime()
        C_Timer.After(flashLength + 0.3, function()
          if instance.settleUntil and GetTime() >= instance.settleUntil then
            instance.settleUntil = nil
            ApplyUnitStatus(instance, Display.GetSavedTrigger(data))
          end
        end)
      elseif not shown then
        instance.settleUntil = nil
      end
      instance.visible = shown
      ApplyUnitStatus(instance, trigger)
      -- Resume may activate a still-hidden region immediately after a
      -- restricted release failed. Its quiet is already owned by lockedHide.
      -- A live show takes the normal path; a still-hidden instance is retried
      -- with its current binding when restrictions lift.
      local deferQuiet = not shown and lockedHide[region] and Restricted()
      if popup then
        if unitChanged then
          local now = GetTime()
          if popup.lastRefresh ~= now then
            local accepted, refused = Display.RequestBoundAuraRefresh(popup.host, "player", unit, true, true)
            if refused > 0 then lockedUnits[region] = true end
            if accepted > 0 then popup.lastRefresh = now end
          end
        end
      elseif deferQuiet then lockedUnits[region] = true
      elseif container:IsShown() ~= shown then container:SetShown(shown) end
      -- Enabled only when the state changes: a hidden display's container is
      -- already disabled when its unit events are handled, and a shown one
      -- that kept unit, parent and anchors needs no full refresh.
      -- The lists of a row on raid frames that has nothing to show are bound, but
      -- stay switched off until one of its icons loads (SecretAuraSharedRow.lua).
      local parked = shown and instance.frameParked
      if parked then
        if container.faEnabled ~= false and not deferQuiet then container:SetEnabled(false) end
      elseif not popup and not deferQuiet and (container.faEnabled ~= shown or (shown and not unchanged and not movedLive)) then
        -- (dev.91) said with "/fa cells debug on" for a chained member: the write that resets the list's buttons
        if instance.chained and Display.BuildReporting and Display.BuildReporting() then
          CombatBuildReport(("%s: list %s (enabled %s -> %s, unchanged %s: unit %s/%s, parent %s, visible %s, removed %s, changed %s, preview %s, muted %s)"):format(tostring(data.id),
            shown and "enabled and re-read" or "disabled", tostring(container.faEnabled), tostring(shown), tostring(unchanged), tostring(instance.boundUnit), tostring(unit),
            tostring(container:GetParent() == parent), tostring(instance.visible), tostring(removedUnit), tostring(changedUnit), tostring(IsPreview()), tostring(muted)))
        end
        -- ForeverAuras (1.4.79, after Astra's review): asked a second time if it failed, which also
        -- settles a call that was interrupted halfway (SecretAuraFlow.lua). The error of one unit
        -- otherwise leaves all units after it without icons. A second one is raised as before.
        if not pcall(container.SetEnabled, container, shown) then container:SetEnabled(shown) end
        -- (1.3.6-dev.1) the enable cycle, apart from the re-read in place below

        if shown then
           container:UpdateAllAuras();
             -- (1.3.6-dev.17, diagnostic)
        end
        if unitChanged and Display.BuildReporting and Display.BuildReporting() then CombatBuildReport(("%s: container %s (unit %s)"):format(tostring(data.id), shown and "enabled and re-read" or "disabled", tostring(unit))) end
      elseif not popup and shown and (unitChanged or movedLive) and not (repairs and repairs[index]
        and unchanged and not reanchor and not movedLive
        and Display.DisabledReminderMain(instance, unit, repairs[index])) then

        if Display.BuildReporting and Display.BuildReporting() then CombatBuildReport(("%s: list re-read in place (unit changed; unit %s, bound %s)"):format(tostring(data.id), tostring(unit), tostring(instance.boundUnit))) end
        -- A new unit behind a kept token: the client only re-reads a container
        -- on UNIT_AURA for its unit or when it is shown or enabled again, so
        -- it would keep showing the previous unit's auras. Re-read in place,
        -- without the enable cycle (which clears and lays out again).
         container:UpdateAllAuras();
      end
      if unitChanged and unchanged and not shown and Display.BuildReporting and Display.BuildReporting() then CombatBuildReport(("%s: unit changed but the container is not shown (unit %s, eligible %s)"):format(tostring(data.id), tostring(unit), tostring(wouldShow))) end
      Private.StopProfileSystem("aura (modern) - units: status")
      -- (dev.90) the muted container hidden by alpha; shown again as it was when the editor closes
      if muted then
        local stage = instance.single and instance.single.stage
        if not instance.previewMuted or instance.eraserMuteFailed
          or (stage and not (instance.mutedStages and instance.mutedStages[stage])) then
          -- (dev.92, Astra) committed only when the write went through; refused, the container is disabled
          -- as before (the ordinary editor path), so no live artwork stays visible under the samples
          if MuteErasers(instance) and pcall(container.SetAlpha, container, 0) then
            instance.previewMuted = true
            if instance.tooltipCount or instance.tooltipDirty then Display.MuteAuraTooltips(instance) end
          else container:SetEnabled(false); instance.visible = false; lockedUnits[region] = true end
        end
      elseif instance.previewMuted then
        instance.previewMuted = nil
        pcall(container.SetAlpha, container, instance.baseAlpha or 1)
        ApplyUnitStatus(instance, Display.GetSavedTrigger(data))
      end
      if instance.eraserRestorePending and shown and not muted and not IsPreview()
        and not instance.retainedMuted and not instance.previewMuted then
        if editorRetaining then
          editorErasers[region] = true
        elseif not RestoreErasers(instance, data) then
          lockedUnits[region] = true
        end
      end
      -- The Missing container follows the same unit and visibility as the aura
      -- slot, and is refreshed with it when the unit behind the token can have
      -- changed: left alone, it kept the previous target's state (the Missing
      -- look stayed closed after de-targeting, and flickered on re-targeting).
      Private.StartProfileSystem("aura (modern) - units: single")
      local singleReady, singleRetry = Display.RefreshSingle(instance, unit, shown and not muted, unitChanged or not unchanged, worldRefresh)
      Private.StopProfileSystem("aura (modern) - units: single")
      -- So does a centred Modern Aura Group's half-size shadow.
      Private.StartProfileSystem("aura (modern) - units: shadow")
      local flowReady = Display.RefreshFlowShadow(instance, unit, shown and not muted, unitChanged or not unchanged)
      Private.StopProfileSystem("aura (modern) - units: shadow")
      if singleReady == false or flowReady == false then
        -- Same contract as a protected main frame above. A layout retry
        -- cannot clear a previous content request or override a later one.
        if (singleRetry == "placement" or singleRetry == "member") and placementOnly and flowReady ~= false
          and shown and unchanged and not reanchor and not movedLive and not unitChanged
          and container.faPending == nil and not instance.retainedMuted
          and not instance.previewMuted and not instance.recipientRetry then
          local debt = lockedUnits[region]
          if singleRetry == "member" and (not debt or debt == "placement" or type(debt) == "table") then
            -- Remember only affected members until unlock. A roster or
            -- content update still promotes this to full work above.
            local set = type(debt) == "table" and debt or {}
            local m = instance.single.missing
            set[index] = set[index] or {instance=instance,unit=unit,missing=m,reader=m.sharedReminder}
            lockedUnits[region] = set
            if counting then native.faUnitRetryNote = "shared reminder access" end
          else
            if counting and not debt then native.faUnitRetryNote = "shared reminder placement" end
            lockedUnits[region] = debt or "placement"
          end
        else
          if counting and lockedUnits[region] ~= true then
            native.faUnitRetryNote = flowReady == false and "flow shadow" or unitChanged and "changed unit"
              or not shown and "hidden reminder" or not unchanged and "binding changed"
              or singleRetry == "placement" and "placement with other work" or "reminder pending"
          end
          lockedUnits[region] = true
        end
      end
      Private.StartProfileSystem("aura (modern) - units: glow")
      if frameGroup and instance.unitGlow and Locked(instance.unitGlow.container) then
        -- The glow can belong to a protected raid frame even when the
        -- icon belongs to an ordinary, writable group control point.
        lockedUnits[region] = true
      elseif instance.unitGlow then
        local glowContainer = instance.unitGlow.container
        local frame = unitFrames and unit and settings.unitGlow and anchorFrame
        if frame and frame:IsForbidden() then frame = nil end
        -- The glow follows the same unit filters as the icon (Display.UnitEligible)
        -- and its Ignore Dead / Ignore Disconnected status (UnitIgnored).
        local glowWanted = inLayout and not IsPreview() and frame ~= nil and frame ~= false and region:IsShown() and not native.unitGlowsHidden
          and settings.unitGlow == true and Display.UnitEligible(trigger, unit)
        local glowShown = glowWanted and not UnitIgnored(trigger, unit)
        local glowParent = frame or region
        local finder = unitFramesByToken and unitFramesByToken.glowPlacementGUIDs
        local previous = instance.unitGlow.playerGUID
        local player = not placementRetry and glowShown and trigger.unit == "group"
          and (guid == nil and Display.GlowPlacementGUID(unit, finder) or guid) or false
        local current = (finder and player and previous == player or placementRetry and previous)
          and fullPass and unchanged and not unitChanged and not movedLive and not reanchor
          and not owed and not pending[region] and not lockedUnits[region] and not lockedHide[region]
          and not native.applying and not native.instanceQueue and not instance.previewMuted and not instance.retainedMuted
          and instance.unitGlow.boundUnit == unit and instance.unitGlow.wanted
          and glowContainer:GetParent() == glowParent and (placementRetry or Display.GlowPlacementActive(glowContainer))
        instance.unitGlow.playerGUID = nil
        if instance.unitGlow.boundUnit ~= unit or glowContainer:GetParent() ~= glowParent then
          glowContainer:SetEnabled(false)
          if unit then glowContainer:SetUnit(unit) end
          instance.unitGlow.boundUnit = unit
          if glowContainer:GetParent() ~= glowParent then glowContainer:SetParent(glowParent) end
        end
        if frame then
          AnchorUnitGlow(glowContainer, frame, current and not placementRetry)
        else
          glowContainer:ClearAllPoints()
          glowContainer:SetAllPoints(glowParent)
        end
        if Changed(glowContainer:GetFrameStrata(), glowParent:GetFrameStrata()) then glowContainer:SetFrameStrata(glowParent:GetFrameStrata()) end
        local glowLevel = glowParent:GetFrameLevel() + unitGlowFrameLevel
        if Changed(glowContainer:GetFrameLevel(), glowLevel) then glowContainer:SetFrameLevel(glowLevel) end
        -- Remembered without the status part, so a death or disconnect can
        -- toggle the glow from the status events without a full refresh.
        instance.unitGlow.wanted = glowWanted == true
        if placementRetry then
          -- Only deferred geometry qualifies. Verify identity after the
          -- anchor writes, without reusing a value from another display.
          player = glowShown and trigger.unit == "group" and Display.GlowPlacementGUID(unit) or false
          if trigger.unit == "group" and settings.unitGlow and not unitChanged and shown
            and previous and (not player or player ~= previous) then
            -- Placement callbacks can change the occupant after the icon
            -- check above. Refresh that icon as well as its glow.
            if Display.RequestBoundAuraRefresh(container, instance.boundUnit, unit, shown, true) == 0 then
              lockedUnits[region] = true
            end
          end
          if current and player == previous then
            local ok, active = pcall(Display.GlowPlacementActive, glowContainer, glowParent)
            current = ok and active
          else
            current = false
          end
        end
        if not current or not placementRetry and not Display.GlowPlacementActive(glowContainer) then
          glowContainer:SetShown(glowShown)
          -- As for the icons above. This list keeps no account of its own calls, so
          -- it goes off first.
          if not pcall(glowContainer.SetEnabled, glowContainer, glowShown) then
            pcall(glowContainer.SetEnabled, glowContainer, false)
            glowContainer:SetEnabled(glowShown)
          end
        end
        if glowShown and not current then
          glowContainer:UpdateAllAuras()

        end
        instance.unitGlow.playerGUID = player
      end
      Private.StopProfileSystem("aura (modern) - units: glow")
      if rosterRead and rosterRead.record and guid and container.faEnabled == true and container.faPending == nil
        and not lockedUnits[region] and singleReady ~= false and flowReady ~= false then
        rosterRead.completed[instance] = guid
      end
      -- ForeverAuras (1.3.6-dev.12): this token's work ran to the end (a write
      -- it refused above became whole-region debt, lockedUnits), so an entry
      -- owed for it from an earlier refused pass is retired now, not before.
      if owed and unit ~= nil and owed[unit] and owed[unit] <= through and pendingTokens[region] == owed then
        owed[unit] = nil
        if next(owed) == nil then pendingTokens[region] = nil; owed = nil end
      end
    end
    if native.screenMemberMode then
      local present = (instance.visible and instance.boundUnit and not instance.statusHidden
        and not instance.retainedMuted and not instance.previewMuted) and true or nil
      if present ~= instance.screenPresent then
        instance.screenPresent, native.screenLayoutOwed = present, true
      end
    end
    if fields and (firstNames or instance.recipientUnit ~= instance.boundUnit or instance.recipientRetry)
      and not (instance.recipientRetry and Restricted()) then
      -- Label the token actually bound, including when a requested rebind
      -- was refused in combat. Native visibility still controls every label.
      local relink = instance.permanentBar and instance.recipientRetry
      Display.RefreshDebuffRecipient(instance, fields, firstNames or instance.recipientRetry)
      if relink and not instance.recipientRetry then ApplyUnitStatus(instance, trigger) end
    end
    if index == plateIndex then break end
  end
  -- A full pass covers earlier tokens, including members that went away.
  -- Do not acknowledge a newer refusal from a nested placement or binding.
  if fullPass and owed and through > 0 and pendingTokens[region] == owed then
    if Display.refreshTokenSerial ~= through then
      for token, serial in pairs(owed) do
        if serial <= through then owed[token] = nil end
      end
    end
    if Display.refreshTokenSerial == through or not next(owed) then pendingTokens[region] = nil end
  end

  -- A healthy activation reuses prepared records, so their private glow
  -- bindings must resume without restyling or resetting native assignments.
  -- Retained/editor-hidden instances wait until their live appearance returns.
  if region.faMayResumeButtonGlow and Display.ResumeGlowBinding and not IsPreview() and region:IsShown() then
    for _, instance in ipairs(native.instances) do
      if instance.glowResumePending and instance.visible and instance.container.faEnabled == true
        and not instance.retainedMuted and not instance.previewMuted then
        local waiting = false
        for _, record in ipairs(instance.buttons or {}) do
          if record.glowBinding and not Display.ResumeGlowBinding(record) then waiting = true end
        end
        instance.glowResumePending = waiting or nil
        if waiting then lockedUnits[region] = true end
      end
    end
  end
  -- Every display in the group relinks all of them, so the order in which
  -- they rebind their units does not matter.
  Private.StartProfileSystem("aura (modern) - units: relink")
  -- (1.3.8) a targeted pass relinks the rows of the units it served only (SecretAuraFlow.lua)
  if native.screenLayoutOwed then
    if Display.LayoutMemberDebuffs(region) then native.screenLayoutOwed = nil else lockedUnits[region] = true end
  end
  if frameMode then
    local group = Display.FlowGroup(data)
    local children = group and group.controlledChildren
    -- Relinking places only visible entries for this token. A one-child
    -- plate row has none after its sole cell has been parked.
    local gone = removedUnit and plateIndex and native.instances[plateIndex]
    if not (gone and frameMode == "NAMEPLATE" and gone.visible == false and gone.container.faEnabled == false
      and children and children[1] == data.id and not children[2]) then
      if unitFramesByToken and unitFramesByToken.deferUnitRows and frameMode == "UNITFRAME"
        and not changedUnit and not removedUnit and children and children[2] then
        unitFramesByToken.deferUnitRows[group] = (unitFramesByToken.deferUnitRows[group] or 0) + 1
      else
        Display.RelinkFlowUnits(group, changedUnit, unitFramesByToken)
      end
    end
  end
  Private.StopProfileSystem("aura (modern) - units: relink")
  Private.StartProfileSystem("aura (modern) - units: levels")
  Display.UpdateDetachedFrameLevels(region)
  Private.StopProfileSystem("aura (modern) - units: levels")
  Private.StartProfileSystem("aura (modern) - units: preview")
  RefreshPreview(region)
  Private.StopProfileSystem("aura (modern) - units: preview")
  Private.StartProfileSystem("aura (modern) - units: grid")
  Display.RefreshGridFor(region)
  Private.StopProfileSystem("aura (modern) - units: grid")
end
Display.RefreshUnits = RefreshUnits

-- A sibling entering or leaving a row normally changes only an offset.
-- Replace that point in place without refreshing the unit's aura list or
-- touching the independently anchored glow. First placement needs binding.
function Display.MoveFrameGroupSlot(region, previous, slot)
  if not previous or previous.point ~= slot.point then
    RefreshUnits(region)
    return
  end
  for _, instance in ipairs(region.blizzardAuraDisplay.instances) do
    if instance.visible and instance.anchored and not instance.frameAbandoned then
      local frame, container = instance.anchoredTo, instance.container
      if instance.frameSlot == previous and frame and not frame:IsForbidden() and not Locked(container)
        and pcall(container.SetPoint, container, slot.point, frame, slot.relative, slot.x, slot.y) then
        instance.frameSlot = slot
      else
        lockedUnits[region] = true
      end
    end
  end
end

local function ForgetRosterClass(native, unit)
  if native.rosterClassRetry then native.rosterClassRetry.units[unit] = nil end
  local unresolved = native.unresolvedRosterClasses
  if unresolved then
    unresolved[unit] = nil
    if not next(unresolved) then native.unresolvedRosterClasses = nil end
  end
end

-- A new member's class may arrive after the roster event. Give this batch two
-- checks of its unresolved roster tokens if no member event settles them first.
function Display.WaitForRosterClass(region, trigger, unit)
  local native = region.blizzardAuraDisplay
  -- An unloaded lead still supplies the shared row's active unit bindings.
  if not ClassFilteredGroupFrame(native.data, trigger) or IsPreview()
    or not (region:IsShown() or region.faFrameBinding) then return end
  -- The roster can announce a slot before UnitExists or UnitClass is ready.
  -- Keep it eligible for member notifications after the two timer probes end.
  native.unresolvedRosterClasses = native.unresolvedRosterClasses or {}
  native.unresolvedRosterClasses[unit] = true
  local exists = UnitExists(unit)
  if issecretvalue(exists) or not exists then return end
  local job = native.rosterClassRetry
  if job and job.data == native.data then job.units[unit] = true; return end
  job = {units = {[unit] = true}, data = native.data}
  native.rosterClassRetry = job
  local function retry()
    local live = Display.GetSavedTrigger(native.data)
    if region.blizzardAuraDisplay ~= native or not native.active or native.data ~= job.data or IsPreview()
      or not (region:IsShown() or region.faFrameBinding) or not ClassFilteredGroupFrame(native.data, live) then return end
    local admitted = false
    for token in pairs(job.units) do
      local present = UnitExists(token)
      if not issecretvalue(present) and present then
        local matches, unknown = ClassMatches(live, token)
        if not unknown and not matches then ForgetRosterClass(native, token) end
        if matches then admitted = true end
      elseif not issecretvalue(present) then
        job.units[token] = nil
      end
    end
    if admitted then RefreshUnits(region, nil, nil, true); SyncSounds(region) end
    return next(job.units) ~= nil
  end
  local function run(final)
    if native.rosterClassRetry ~= job then return end
    local ok, more = xpcall(retry, geterrorhandler())
    if native.rosterClassRetry == job then
      if ok and more and not final then
        C_Timer.After(0.75, function() run(true) end)
      else
        native.rosterClassRetry = nil
      end
    end
  end
  C_Timer.After(0.25, function() run(false) end)
end

-- ForeverAuras (1.4.6-dev.12, Dan; Astra's delayed-finder build and review of the hook removal):
-- Blizzard's frames announce it themselves when they are given their units
-- (CompactUnitFrame_SetUnit for raid-style frames, UnitFrame_SetUnit for the party frames).
-- Such an assignment asks the finder for its existing one-second delayed scan, once per frame
-- and only while a shown display is placed on unit frames. Before, it asked for a scan at
-- once: a walk of every frame on screen, followed by a refresh of the displays placed on
-- unit frames when frames were found added, changed or removed. Bursts share a pending scan;
-- an assignment during a running scan still queues the follow-up pass. The hooks are kept:
-- a frame can be assigned without any roster, combat or world event to ask for the scan.
local unitFrameRescanQueued = false
local function QueueUnitFrameRescan(unit)
  if unitFrameRescanQueued or (issecretvalue and issecretvalue(unit)) then return end
  if type(unit) ~= "string" or not (unit:find("^party") or unit:find("^raid")) then return end
  local needed
  for region in pairs(activeRegions) do
    local data = region.blizzardAuraDisplay.data
    if data.anchorFrameType == "UNITFRAME" or Display.FlowFrameMode(data) == "UNITFRAME" then needed = true; break end
  end
  if not needed then return end
  unitFrameRescanQueued = true
  C_Timer.After(0, function()
    unitFrameRescanQueued = false
    local LGF = LibStub and LibStub("LibGetFrame-1.0", true)
    if LGF and LGF.ScanForUnitFrames then
      if LGF.GetScanProfile then
        LGF.ScanForUnitFrames(false, "FA_UNIT_FRAME_ASSIGNED")
      else
        LGF.ScanForUnitFrames(false)
      end
    end
  end)
end
if CompactUnitFrame_SetUnit then hooksecurefunc("CompactUnitFrame_SetUnit", function(_, unit) QueueUnitFrameRescan(unit) end) end
if UnitFrame_SetUnit then hooksecurefunc("UnitFrame_SetUnit", function(_, unit) QueueUnitFrameRescan(unit) end) end

-- A clip/spare denial still owes a refresh of the tracker that supplies
-- the reminder. The main list on a Missing-only display draws nothing.
-- Skip its separate request only while the same client group is still
-- disabled and has no other slots. RefreshSingle below still runs with
-- force, including its normal binding and placement corrections.
function Display.DisabledReminderMain(instance, unit, saved)
  local single, container = instance.single, instance.container
  local m = single and single.missing
  if instance ~= saved.instance or unit ~= saved.unit or instance.slotMain or instance.frameSelectors
    or instance.centerLead or instance.chained or instance.unitGlow or instance.frameLeadOff
    or not m or m ~= saved.missing or not m.active or m.sharedReminder ~= saved.reader
    or m.boundUnit ~= unit or m.restoreReader ~= nil or not Display.FrameReminderLive(m)
    or not single.listDisabled or single.listEnabledApplied ~= false
    or single.listEnabledOn ~= container or single.slots and next(single.slots)
    or container.faPending ~= nil or instance.previewMuted or instance.retainedMuted then
    return false
  end
  local ok, enabled = pcall(container.IsAuraGroupEnabled, container, "Auras")
  return ok and not issecretvalue(enabled) and enabled == false
end

-- Validate only the affected borrowed readers, once, before the normal
-- unlock pass. Any unexpected provider failure retains the full retry.
function Display.CanRepairFrameMembers(native, repairs)
  for index, saved in pairs(repairs) do
    local instance = native.instances[index]
    local m = instance and instance.single and instance.single.missing
    if instance ~= saved.instance or not m or m ~= saved.missing or not m.active or not instance.visible
      or instance.boundUnit ~= saved.unit or m.boundUnit ~= saved.unit or not saved.reader
      or m.sharedReminder ~= saved.reader or m.restoreReader ~= nil
      or instance.recipientRetry or instance.retainedMuted or instance.previewMuted
      or Display.Busy(instance.container) or Display.Busy(m.container) or Display.Busy(m.clip)
      or Display.Busy(saved.reader.host) or not Display.FrameReminderLive(m)
      or m.container.faEnabled ~= false or m.container.faPending ~= nil
      or instance.container.faEnabled ~= true or instance.container.faPending ~= nil then
      return false
    end
  end
  return true
end

-- On a borrowed-reader retry, two full provider searches per member used
-- to find the same raid parent. Keep a known exact binding provisionally.
-- The final row pass still resolves the real winner for every unit. Any
-- missing, replaced or unverified result triggers normal binding again
-- within this dispatch. Never carry a candidate to the next event.
function Display.RepairFrameParent(instance, unit)
  local current = instance.anchoredTo
  local m = instance.single and instance.single.missing
  if issecretvalue(unit) or type(unit) ~= "string" or not unit:match("^raid%d+$")
    or not m or not m.active or not m.sharedReminder or m.boundUnit ~= unit or m.restoreReader ~= nil
    or not instance.visible or not instance.anchored or instance.boundUnit ~= unit
    or instance.retainedMuted or instance.previewMuted or instance.recipientRetry or instance.retryRaidParent
    or instance.flowShadowActive or instance.flowMeasureActive or instance.frameSelectors or instance.unitGlow
    or not instance.container.faEnabled or instance.container.faPending ~= nil
    or not current or current:IsForbidden() or not Display.FrameReminderLive(m) then return end
  local exists = UnitExists(unit)
  if issecretvalue(exists) or not exists then return end
  local parent = instance.container:GetParent()
  if issecretvalue(parent) or parent ~= current then return end
  local token = SecureButton_GetUnit(current)
  if not issecretvalue(token) and token == unit then return current end
end

-- A raid of deferred glows otherwise searches all provider buttons for
-- each member at unlock. Validate winners for this display together. The
-- regular binding pass still checks each live token before using a parent.
function Display.GlowRetryParents(region)
  local native = region.blizzardAuraDisplay
  local data = native.data
  local trigger = Display.GetSavedTrigger(data)
  if not trigger or trigger.unit ~= "group" or data.regionType ~= "icon"
    or not data.blizzardAuraDisplay or not data.blizzardAuraDisplay.unitGlow
    or not SecureButton_GetUnit or Restricted() or IsPreview() or not IsInRaid() then return end
  local finder = LibStub and LibStub("LibGetFrame-1.0", true)
  local original = finder and finder.GetUnitFrame
  local confirm = finder and finder.ForeverAurasConfirmRaidParents
  if type(confirm) ~= "function" or WeakAuras.GetUnitFrame ~= original then return end
  local parents, count = {}, 0
  for _, item in ipairs(native.instances) do
    if item.visible then
      local unit, parent = item.boundUnit, item.anchoredTo
      if issecretvalue(unit) or type(unit) ~= "string" or not unit:match("^raid%d+$")
        or not item.anchored or not parent or parent == region or parents[unit]
        or not item.unitGlow or item.retainedMuted or item.previewMuted or item.retryRaidParent then return end
      parents[unit], count = parent, count + 1
    end
  end
  if count < 3 then return end
  local valid = confirm(parents)
  if not issecretvalue(valid) and valid == true and finder.GetUnitFrame == original
    and WeakAuras.GetUnitFrame == original and finder.ForeverAurasConfirmRaidParents == confirm then
    return parents, finder, original, confirm, count
  end
end

function Display.PlaceGlowRetry(region, lookup)
  local native = region.blizzardAuraDisplay
  local ok, parents, finder, original, confirm, count = pcall(Display.GlowRetryParents, region)
  if ok and parents then
    local probe = {knownParents = parents, recheckBindings = true, deferUnitRows = lookup and {}}
    RefreshUnits(region, nil, nil, false, nil, probe, nil, nil, nil, nil, true)
    if region.blizzardAuraDisplay ~= native or not native.active then return end
    -- Reassignment or a higher-priority provider can arrive during a
    -- placement callback. Verify the frames actually used as well as the
    -- final winners. Leave all deferred content to its existing owner.
    local read, same = pcall(confirm, parents)
    if read and not issecretvalue(same) and same == true and finder.GetUnitFrame == original
      and WeakAuras.GetUnitFrame == original and finder.ForeverAurasConfirmRaidParents == confirm then
      for _, item in ipairs(native.instances) do
        if item.visible then
          local unit = item.boundUnit
          if issecretvalue(unit) or not parents[unit] or parents[unit] ~= item.anchoredTo then
            same = false
            break
          end
          count = count - 1
        end
      end
      if same and count == 0 then
        if probe.deferUnitRows then
          for group, n in pairs(probe.deferUnitRows) do
            lookup.deferUnitRows[group] = (lookup.deferUnitRows[group] or 0) + n
            lookup.glowRowParents = lookup.glowRowParents or {}
            lookup.glowRowParents[group] = parents
          end
        end
        return
      end
    end
  end
  RefreshUnits(region, nil, nil, false, nil, lookup, nil, nil, nil, nil, true)
end

-- Every live unit in a row used to be laid out again after each sibling.
-- Keep this set on the current pass so a nested callback owns its own work.
-- Re-evaluate the final frame binding at combat exit as the provider can
-- replace a frame while another display is being attached.
function Display.RefreshFramePlacement(region, force, frames, repairs, placementRetry)
  local data = region.blizzardAuraDisplay.data
  local group = Display.FlowGroup(data)
  local lookup
  if group and group.blizzardFlowFrames == "UNITFRAME" then
    if not frames then
      local finder = LibStub and LibStub("LibGetFrame-1.0", true)
      if finder and finder.NewLiveRosterLookup and WeakAuras.GetUnitFrame == finder.GetUnitFrame and IsInRaid() then
        frames = finder.NewLiveRosterLookup()
      end
    end
    if group.controlledChildren and group.controlledChildren[2] then
      frames = frames or {recheckBindings = true}
      frames.deferUnitRows = frames.deferUnitRows or {}
    end
    lookup = frames
  elseif frames and not frames.recheckBindings then
    lookup = frames
  end
  if placementRetry and not force and not repairs
    and ((not group and data.anchorFrameType == "UNITFRAME" and not lookup)
      or (group and lookup and lookup.deferUnitRows and group.blizzardFlowFrames == "UNITFRAME")) then
    if frames and frames.deferUnitRows then
      if not xpcall(Display.PlaceGlowRetry, geterrorhandler(), region, lookup) then
        frames.failedRegions = frames.failedRegions or {}
        frames.failedRegions[region] = true
      end
    else
      Display.PlaceGlowRetry(region, lookup)
    end
    return frames
  end
  -- Once a row is waiting, even an unrelated display must not abort its
  -- placement. Return failed work only after the lock drain has finished.
  local borrowed
  if not repairs and frames and frames.recheckBindings and not frames.deferUnitRows
    and group and group.blizzardFlowFrames == "UNITFRAME" and group.controlledChildren
    and not group.controlledChildren[2] and not Restricted() and IsInRaid() and not IsPreview() then
    -- A priority takeover can replace the whole row without changing a
    -- single button's unit token. Do not force any old binding first.
    local finder = LibStub and LibStub("LibGetFrame-1.0", true)
    local confirm = finder and finder.ForeverAurasConfirmRaidParents
    if type(confirm) == "function" and WeakAuras.GetUnitFrame == finder.GetUnitFrame then
      local known, count = {}, 0
      for _,instance in ipairs(region.blizzardAuraDisplay.instances) do
        local m = instance.single and instance.single.missing
        if m and m.sharedReminder and instance.visible then
          local unit, parent = instance.boundUnit, instance.anchoredTo
          if issecretvalue(unit) or type(unit) ~= "string" or not unit:match("^raid%d+$")
            or not parent or known[unit] then count = 0; break end
          known[unit], count = parent, count + 1
        end
      end
      if count >= 3 then
        local ok, valid = pcall(confirm, known)
        borrowed = ok and not issecretvalue(valid) and valid == true
          and WeakAuras.GetUnitFrame == finder.GetUnitFrame and confirm == finder.ForeverAurasConfirmRaidParents
      end
    end
  end
  if (borrowed or repairs and not force) and frames and frames.recheckBindings and not frames.deferUnitRows
    and data.anchorFrameParent ~= false and group and group.blizzardFlowFrames == "UNITFRAME"
    and group.controlledChildren and group.controlledChildren[1] == data.id and not group.controlledChildren[2]
    and SecureButton_GetUnit and C_AddOns and C_AddOns.IsAddOnLoaded and IsInRaid()
    and not C_AddOns.IsAddOnLoaded("Cell") and not IsPreview() and not Restricted() then
    local probe = {recheckBindings = true, checkParents = {}}
    RefreshUnits(region, nil, nil, force, nil, probe, nil, nil, repairs or {}, nil, placementRetry)
    if next(probe.checkParents) and region.blizzardAuraDisplay and region.blizzardAuraDisplay.active then
      -- Rebind changed or unconfirmed winners now. A priority change
      -- on a single member must not trigger a second whole-raid pass.
      for unit in pairs(probe.checkParents) do probe.checkParents[unit] = true end
      RefreshUnits(region, nil, probe.checkParents, true, nil, frames)
    end
  elseif frames and frames.deferUnitRows then
    if not xpcall(RefreshUnits, geterrorhandler(), region, nil, nil, force, nil, lookup, nil, nil, repairs, nil, placementRetry) then
      frames.failedRegions = frames.failedRegions or {}
      frames.failedRegions[region] = true
    end
  else
    RefreshUnits(region, nil, nil, force, nil, lookup, nil, nil, repairs, nil, placementRetry)
  end
  return frames
end

function Display.FinishFramePlacement(frames)
  local groups = frames and frames.deferUnitRows
  if not groups then return end
  for group, count in pairs(groups) do
    -- UnitAnchor confirms this set afresh, expires it before a point
    -- write, and consumes it only within this group's final relink.
    local old, confirmed = frames.checkParents, frames.confirmedParents
    if frames.glowRowParents and frames.glowRowParents[group] then
      frames.checkParents, frames.confirmedParents = frames.glowRowParents[group], nil
    end
    -- A later sibling used to give a refused point another attempt.
    -- Retry only on failure, never beyond the original number of passes.
    local reported
    for attempt = 1, count do
      if WeakAuras.GetData(group.id) ~= group or group.blizzardFlowFrames ~= "UNITFRAME" then break end
      frames.retryUnitRow = nil
      -- A provider can fail during a frame swap. Use only the passes the
      -- siblings already requested. Report the first hard error once.
      local ok
      if reported then
        ok = pcall(Display.RelinkFlowUnits, group, nil, frames)
      else
        ok = xpcall(Display.RelinkFlowUnits, geterrorhandler(), group, nil, frames)
        if not ok then reported = true end
      end
      if ok and not frames.retryUnitRow then break end
    end
    frames.checkParents, frames.confirmedParents = old, confirmed
  end
  frames.deferUnitRows, frames.retryUnitRow, frames.glowRowParents = nil, nil, nil
  if frames.failedRegions then
    for region in pairs(frames.failedRegions) do lockedUnits[region] = true end
    frames.failedRegions = nil
  end
end

-- Seed only the existing dispatch-local placement cache. A finder
-- notification can affect a single unrelated button in a large raid.
-- Verify the actual provider winners together, even on such a notification.
-- Never trust the old frames after a layout callback without rechecking.
function Display.PlacementParents(finder)
  if Restricted() or not SecureButton_GetUnit or not finder or type(finder.ForeverAurasConfirmRaidParents) ~= "function"
    or WeakAuras.GetUnitFrame ~= finder.GetUnitFrame or not IsInRaid()
    or IsPreview() then return end
  local known, count = {}, 0
  for region in pairs(activeRegions) do
    local native = region.blizzardAuraDisplay
    local data = native.data
    if native.active and not native.instanceQueue and not native.applying
      and (data.anchorFrameType == "UNITFRAME" or Display.FlowFrameMode(data) == "UNITFRAME")
      and (region:IsShown() or region.faFrameBinding) then
      for _,item in ipairs(native.instances) do
        local unit, parent = item.boundUnit, item.anchoredTo
        if item.visible and item.anchored and parent and parent ~= region and not issecretvalue(unit)
          and type(unit) == "string" and unit:match("^raid%d+$") then
          if known[unit] and known[unit] ~= parent then return end
          if not known[unit] then known[unit],count = parent,count+1 end
        end
      end
    end
  end
  if count < 3 then return end
  local verified = finder.ForeverAurasConfirmRaidParents(known)
  if not issecretvalue(verified) and verified == true then return known,count end
end

function Display.PlaceUnitFrames(known)
  local frames = {glowPlacementGUIDs = {}}
  frames.knownParents = known
  for region in pairs(activeRegions) do
    local data = region.blizzardAuraDisplay.data
    if (region:IsShown() or region.faFrameBinding) and (data.anchorFrameType == "UNITFRAME" or Display.FlowFrameMode(data) == "UNITFRAME") then
      -- An error in one display must not keep the others on frames that show
      -- somebody else by now. It gets one full pass later (lockedUnits).
      if not xpcall(Display.RefreshFramePlacement, geterrorhandler(), region, nil, frames) then lockedUnits[region] = true end
    end
  end
  Display.FinishFramePlacement(frames)
  return frames
end

local unitFrameRefreshPending
function Display.UnitFramesChanged()
  if unitFrameRefreshPending then return end
  local needed
  for region in pairs(activeRegions) do
    local data = region.blizzardAuraDisplay.data
    if data.anchorFrameType == "UNITFRAME" or Display.FlowFrameMode(data) == "UNITFRAME" then needed = true; break end
  end
  if not needed then return end
  unitFrameRefreshPending = true
  -- LibGetFrame can report several frame changes together during a roster update.
  C_Timer.After(0, function()
    unitFrameRefreshPending = nil
    local finder = LibStub and LibStub("LibGetFrame-1.0", true)
    local original = finder and finder.GetUnitFrame
    local confirm = finder and finder.ForeverAurasConfirmRaidParents
    local ok, parents, count = pcall(Display.PlacementParents, finder)
    if not ok or not parents then
      Display.PlaceUnitFrames()
      return
    end
    local placed = Display.PlaceUnitFrames(parents)
    local valid, same = pcall(confirm, parents)
    -- A provider can change a token and then undo the change before
    -- final validation. Check what was actually used, including nil.
    for unit, parent in pairs(parents) do
      if placed[unit] ~= parent then valid = false; break end
    end
    if not valid or issecretvalue(same) or same ~= true or WeakAuras.GetUnitFrame ~= original
      or finder.GetUnitFrame ~= original or finder.ForeverAurasConfirmRaidParents ~= confirm then
      -- The provider changed during placement. Do one ordinary pass
      -- immediately, with its own normal per-token lookups and debts.
      Display.PlaceUnitFrames()
    elseif false then

    end
  end)
end

-- ForeverAuras (dev.90, Dan's A icons; Astra's order-stability note): what the
-- container's aura group is configured with, as one key: a build whose key
-- is the one already applied to a live container leaves the container alone
-- (no disable, no processing policy, no sort/candidate setters), because each
-- of those makes the client release every aura's button and hand the buttons
-- out again from a free list it walks in hash order - the cells of a chained
-- member then show the same auras in another order ("the A icons swap" after
-- the editor closes). The key covers the group's mode, sort and direction, the
-- filter string, the candidate filters (serialised whole) and the batch size;
-- the enabled state of the list is kept apart (ConfigureSingle). The key is
-- recorded only after the writes went through.
local function ApplyInstance(region, data, index, instance, batch)
  if instance.timeTail then Display.LeaveTimeTail(instance.timeTail, region, nil, true) end
  instance.data = data
  -- New settings may place the container elsewhere: RefreshUnits anchors again.
  instance.anchored = nil
  local trigger = Display.GetTrigger(data)
  -- A display's ordinary instances have the same selector. Compile it once
  -- per synchronous slice, never across frames, edits or roster changes.
  -- Runtime lists and merged groups resolve their filters independently.
  if batch and (Display.UsesSpellList(trigger) or Display.FlowGroup(data)) then batch = nil end
  local config
  if batch and batch.config and batch.trigger == trigger and batch.slot == instance.slotMain then
    config = batch.config
  else
    local function SerializeValue(value, depth)
      depth = depth or 0
      if type(value) ~= "table" then return tostring(value) end
      if depth > 6 then return "{...}" end
      -- The comparison key only needs a stable order. Sort spell IDs
      -- numerically instead of converting each pair to strings repeatedly.
      local keys, numeric = {}, true
      for k in pairs(value) do
        keys[#keys + 1] = k
        if type(k) ~= "number" then numeric = false end
      end
      if numeric then
        table.sort(keys)
      else
        table.sort(keys, function(a, b) return tostring(a) < tostring(b) end)
      end
      local parts = {}
      for _, k in ipairs(keys) do parts[#parts + 1] = tostring(k) .. "=" .. SerializeValue(value[k], depth + 1) end
      return "{" .. table.concat(parts, ",") .. "}"
    end
    local okM, maxAuras = pcall(Display.MaxAuras, data)
    local method, direction = Display.SortOrder(data, trigger)
    local filter, candidates = FilterString(trigger), CandidateFilters(data)
    config = table.concat({tostring(instance.slotMain), tostring(method), tostring(direction), tostring(filter),
      SerializeValue(candidates), tostring(okM and maxAuras or "?")}, "|")
    if batch and okM then
      batch.trigger, batch.slot, batch.config = trigger, instance.slotMain, config
      batch.method, batch.direction = method, direction
      batch.filter, batch.candidates = filter, candidates
    else
      batch = nil
    end
  end
  -- (dev.90) a live container applied again with the same configuration keeps its auras' buttons
  local keep = instance.applied == true and instance.appliedConfig == config and instance.container.faEnabled == true
    and not instance.styleEarly and not Restricted()
  instance.keptConfig = keep
  if Display.FlowChain and Display.FlowChain(data) then instance.container.faReportDisable = data.id end   -- (dev.94 diagnostic, SecretAuraFlow.lua TrackEnabled)
  -- (dev.91) said with "/fa cells debug on", for a member of a row with cells: whether the list was kept or
  -- configured again, and why (Dan: the A icons still move)
  if Display.FlowChain and Display.FlowChain(data) and Display.BuildReporting and Display.BuildReporting() then
    CombatBuildReport(("%s: list %s (%s)"):format(tostring(data.id), keep and "kept" or "configured again",
      keep and "same configuration" or (not instance.applied and "first build" or instance.appliedConfig ~= config and ("configuration changed: " .. tostring(instance.appliedConfig) .. " -> " .. tostring(config))
        or instance.container.faEnabled ~= true and "container not live" or instance.styleEarly and "styled early" or Restricted() and "restricted" or "?")))
  end
  if not keep then instance.container:SetEnabled(false) end
  -- Timed per phase for the profiler (see ApplyDisplay).
  Private.StartProfileSystem("aura (modern) - build: style buttons")
  -- ForeverAuras (combat-reload probe): a button styled early (Create) is
  -- not styled again now; one that was not is styled under pcall while
  -- restrictions are on, so the failure is counted and the build reported
  -- incomplete (the caller queues the display for a rebuild when the
  -- restrictions end) instead of counted as done.
  local probe = instance.styleEarly
  instance.lateFailed = 0
  for _, button in ipairs(instance.buttons) do
    if button.styledEarly then
      button.styledEarly = nil
    elseif probe then
      local ok, err = pcall(Style, button, data, region)
      if not ok then
        instance.lateFailed = instance.lateFailed + 1
        instance.styleError = instance.styleError or tostring(err)
      end
    else
      Style(button, data, region)
    end
  end
  Private.StopProfileSystem("aura (modern) - build: style buttons")
  -- ForeverAuras (cell chain): the member's end on the last record
  -- (FinishChain checks every record's link first). In a probe build a
  -- refusal or an incomplete link is counted with the build's failures
  -- (NoteSlotFailure: the report below names it and the build stops); in
  -- an ordinary build it takes the chain's failure contract
  -- (NoteChainFailure: counted, said, a bounded re-apply; dev.40 review).
  if instance.chained and Display.FinishChain then
    local native = region.blizzardAuraDisplay
    local okEnd, whyEnd = Display.FinishChain(region, instance, native and native.chainCalib)
    if not okEnd then
      if instance.styleEarly then
        if Display.NoteSlotFailure then Display.NoteSlotFailure(instance, "chain end", whyEnd) end
      elseif Display.NoteChainFailure then
        Display.NoteChainFailure(region, instance, "end", whyEnd)
      end
    end
  end
  Private.StartProfileSystem("aura (modern) - build: layout")
  Layout(instance, region, data)
  Private.StopProfileSystem("aura (modern) - build: layout")
  if instance.prefixUnsafe then return false end
  if not keep then
    instance.appliedConfig = nil
    ConfigureProcessing(instance.container, trigger)
    -- The native setters copy their incoming filters. Each host keeps its
    -- own assignments, candidate snapshot and enabled state.
    local method, direction, filter, candidates
    if batch then
      method, direction = batch.method, batch.direction
      filter, candidates = batch.filter, batch.candidates
    else
      method, direction = Display.SortOrder(data, trigger)
      filter, candidates = FilterString(trigger), CandidateFilters(data)
    end
    if instance.slotMain then
      instance.container:SetAuraSlotSortMethod("Auras", method, direction)
      instance.container:SetAuraSlotFilterString("Auras", filter)
      instance.container:SetAuraSlotCandidateFilters("Auras", candidates)
    else
      instance.container:SetAuraGroupSortMethod("Auras", method, direction)
      instance.container:SetAuraGroupFilterString("Auras", filter)
      instance.container:SetAuraGroupCandidateFilters("Auras", candidates)
    end
    instance.appliedConfig = config
  end
  ConfigureUnitGlow(instance, region, data)
  Private.StartProfileSystem("aura (modern) - build: single")
  Display.ConfigureSingle(instance, region, data, index)
  Private.StopProfileSystem("aura (modern) - build: single")
  if region.faFrameReader then Display.FrameReaderReserve(region,instance) end
  -- From here on, buttons the client adds are styled as they are made (Create).
  instance.applied = true
  -- A >= duration gate lives on the buttons, outside appliedConfig.
  -- Only carry a plain or total-duration bar through an interrupted edit.
  if region.blizzardAuraDisplay.memberBarDirection and not trigger.secretUseRem and not trigger.secretUseStacks then
    local op, seconds = Display.TotalFilter(trigger)
    -- With the text as typed: "10 20" and "20" are different filters.
    instance.memberBarGate = op and table.concat({op, seconds, trigger.secretTotalOperator or "=", tostring(trigger.secretTotal)}, " ") or "off"
  elseif instance.memberBarGate then
    instance.memberBarGate = nil
  end
  -- ForeverAuras (combat-reload probe): the result of a probe build, with
  -- the early styling, the later styling and the build errors counted
  -- apart; printed by the caller, which stops the build on any failure.
  if instance.styleEarly then
    instance.styleEarly = nil
    local failed = (instance.earlyFailed or 0) + (instance.lateFailed or 0)
    CombatBuildReport(("%s: %d buttons, %d styled early, %d failed early, %d failed later%s"):format(
      tostring(data.id), #instance.buttons, instance.earlyOK or 0, instance.earlyFailed or 0, instance.lateFailed or 0,
      instance.styleError and (" (" .. instance.styleError .. ")") or ""))
    -- The condition look recorded so far was painted with the early styling
    -- (setup = true reaches the buttons); a value or reset that arrives while
    -- the restrictions last marks the display dirty itself (SetConditionProperty,
    -- ResetConditionProperty), so nothing is marked here. Marking every probe
    -- build dirty repainted every button of every display built in combat in
    -- the one frame the restrictions ended (seen in game: a 67 ms hitch with
    -- 40 nameplate instances), for displays whose look was already right.
    region.secretAuraConditionValues = region.secretAuraConditionValues or {}
    instance.probeFailed = failed > 0
    return failed == 0
  end
  return true
end

local EDITOR_INSTANCES_NOW, EDITOR_INSTANCES_PER_FRAME = 2, 4
-- Only the units present now are built at once; the rest of the reserve
-- follows in the background, a few milliseconds per frame.
-- ForeverAuras: 2 ms rather than 4. The builds after login ran beside other
-- addons' work in the same frames; a smaller slice per frame keeps those
-- frames shorter and spreads the builds over a few more.
local BACKGROUND_BUDGET = 2
-- ForeverAuras: one build budget per frame, shared by the two drains
-- (DrainPending and DrainInstanceQueues): each used to keep its own, and
-- both timers can fire in the same frame (seen in game: a 17.9 ms timer
-- frame made of a 4 ms drain overrunning on a heavy display plus the 2 ms
-- background drain overrunning on another). The drain that comes second in
-- a frame already spent finds nothing left and waits for the next one.
-- GetTime() is constant within a frame, so it serves as the frame's stamp.
local FRAME_BUDGET = 4
-- After a login, a reload or a loading screen everything that is loaded has to
-- be built at once. Nobody sees a long frame while the loading screen is up or
-- in the first few frames after it, but everybody sees icons that are missing.
-- So those frames take much more, and the next seconds somewhat more.
local settle = { hidden = 100, hiddenFrames = 5, after = 12, seconds = 5, budget = FRAME_BUDGET, frames = 0 }
local frameStamp, frameUsed = nil, 0
local function FrameBudgetLeft()
  local stamp = GetTime()
  if stamp ~= frameStamp then
    frameStamp, frameUsed, settle.budget = stamp, 0, FRAME_BUDGET
    local since = settle.at and stamp - settle.at
    if since and since >= settle.seconds then settle.at, since = nil, nil end
    -- Work that comes after a pause is no longer hidden, nor is any after a
    -- fight. Combat uses up the long frames, so that none is left for its end.
    if since and (stamp - settle.last > 0.5 or since >= 2 or InCombatLockdown()) then settle.frames = 0 end
    if (WeakAuras.InLoadingScreen() or since and settle.frames > 0) and not InCombatLockdown() then
      settle.frames, settle.budget = settle.frames - 1, settle.hidden
    elseif since then
      settle.budget = settle.after
    end
    settle.last = stamp
  end
  -- A fight can also start within such a frame.
  if settle.budget > settle.after and InCombatLockdown() then
    settle.frames, settle.budget = 0, settle.at and settle.after or FRAME_BUDGET
  end
  return settle.budget - frameUsed
end
function Display.BuildsSettle() return settle.budget > FRAME_BUDGET end
-- The login has finished, or a loading screen has gone.
function Display.SettleBuilds()
  settle.at, settle.last, settle.frames = GetTime(), GetTime(), InCombatLockdown() and 0 or settle.hiddenFrames











end
local function FrameBudgetSpend(ms)
  frameUsed = frameUsed + ms










end








-- Fresh tracker entries on roster changes use this same frame budget.
Display.FrameBudgetLeft,Display.FrameBudgetSpend=FrameBudgetLeft,FrameBudgetSpend
-- For work nobody sees yet: spare lists for members or nameplates to come,
-- filters of displays that are not loaded. It used to run first in every frame
-- if its timer had been started first, and took the whole frame. Displays that
-- should be on screen then waited for seconds after a reload. While one of them
-- had to wait for want of time (DrainPending), spare work now stands back, but
-- not for a build pass that does not come. With seen, the work is for lists on
-- screen: it waits its turn as well, but then may use all that is left. So may
-- what is prepared for the next fight ("prepare"), once nothing else waits. Spare
-- work also lets trackers go first that still set up their members, or that go
-- back to shared lists after a fight.
function Display.CountPending()
  local count = 0
  for _ in pairs(pending) do count = count + 1 end
  return count
end
function Display.BuildsWaiting()
  local due = buildTrace.dueSince
  return due ~= nil and GetTime() - due <= BUILD_PASS_OVERDUE and next(pending) ~= nil
end
function Display.SpareBudgetLeft(kind)
  local left = FrameBudgetLeft()
  if buildTrace.short and Display.BuildsWaiting() then return 0 end
  if kind == true then return left end
  if Display.MembersWarming and Display.MembersWarming() or Display.ReadersWaiting and Display.ReadersWaiting() then return 0 end
  return kind == "prepare" and left or math.min(left, FRAME_BUDGET - frameUsed)
end
local instanceQueues = {}
-- ForeverAuras (combat-reload probe): a probe build that failed is undone
-- (its containers retired, as a re-created display's are) and the display
-- is set aside until the restrictions end, when it is built again as new.
-- Nothing of it is counted as finished meanwhile.
local function AbandonProbeBuild(region, data, why)
  -- ForeverAuras (1.4.8-dev.8, Astra's dev.7 recovery review): the retirement
  -- contract. Before, the retry was recorded last, after steps the client
  -- can refuse: a refusal there threw away the retry and replaced the error
  -- that stopped the build. Now:
  --   1. Ownership is settled first, in plain Lua that cannot be refused:
  --      the build is no longer a display, and its retry is recorded with
  --      the settings rule below.
  --   2. Every frame the build owned goes on the abandoned-frame ledger
  --      (plain Lua again where the usual call was refused), so the ledger,
  --      which every rebuild waits for, knows all of them.
  --   3. Each step the client can refuse runs guarded. One that is refused
  --      stays owed on region.faRetireOwed; CleanAbandoned tries it again
  --      and holds the rebuild until it is done. No replacement is built
  --      while an old container is not retired.
  --   4. A refusal here is reported through the error handler and never
  --      raised, so the caller's own error is the one that is seen.
  local native = region.blizzardAuraDisplay
  local instances = native and native.instances or {}
  if native then
    native.applying = nil -- ForeverAuras (cell chain): no longer being applied (RequestReapply)
    for _, instance in ipairs(instances) do
      local missing = instance.single and instance.single.missing
      if missing then missing.active = false end
    end
    native.instances, native.statusSlots, native.statusIndexedCount = {}, nil, nil
    -- (A probe build keeps its own allocation list, RetainAllocations below;
    -- the ordinary-reserve ledger does not exist for it.)
    native.instanceQueue, instanceQueues[region] = nil, nil
    native.rosterClassRetry = nil
    native.unresolvedRosterClasses = nil
    if native.memberNameRoster then native.memberNameRoster = nil end
    native.active = false
    native.probeBuild = nil
  end
  pendingTokens[region] = nil -- (1.3.6-dev.12) a stopped build owes no token work
  activeRegions[region] = nil
  if Display.recipientNameDisplays then Display.StopDebuffRecipientNames(region) end
  if plateObservers then Display.RemoveUnitObservers(region) end
  if statusObservers then statusObservers[region] = nil end
  if Display.CancelPlateAdds then Display.CancelPlateAdds(region) end
  -- ForeverAuras (cell chain, dev.48 review): the settings the retry builds
  -- are the display's CURRENT ones. A newer saved table already queued for
  -- this display (a Modify made while this build was held or its reserve
  -- still going, under restrictions) is that intent and is kept as the
  -- retry; the failed build's own table is revived only when nothing newer
  -- was asked for. Stale tables are dropped by the handoff as before.
  local queued = pending[region]
  pending[region] = nil
  if queued and queued ~= data and WeakAuras.GetData(data.id) == queued then data = queued end
  retryAfterRestrictions[region] = data
  local firstError
  local function Step(fn, ...)
    local ok, err = pcall(fn, ...)
    if not ok and firstError == nil then firstError = err end
    return ok
  end
  local owed = {}
  local function Owe(key, value)
    if value == true then owed[key] = true return end
    owed[key] = owed[key] or {}
    owed[key][#owed[key] + 1] = value
  end
  for _, instance in ipairs(instances) do
    if not Step(RetainInstanceFrames, region, instance) then
      -- Its glow bindings were refused: the frames are noted by name all the
      -- same, and the bindings are retired when CleanAbandoned next runs.
      Step(function() for frame in pairs(InstanceFrames(instance)) do RetainFrame(region, frame) end end)
      Owe("bindings", instance)
    end
    if Display.CancelPendingListAlpha and not Step(Display.CancelPendingListAlpha, instance) then Owe("alpha", instance) end
  end
  -- ForeverAuras (dev.68): the stopped build's spine is let go (the retry prepares it again).
  if native and Display.ReleaseChainSpine and not Step(Display.ReleaseChainSpine, native) then owed.spine = native end
  if not Step(RetainAllocations, region) then Owe("allocations", true) end
  if next(owed) ~= nil then
    region.faRetireOwed = owed
    abandonedFrames[region] = abandonedFrames[region] or {}
  end
  Step(CleanAbandoned, region)
  -- ForeverAuras: shown on the aura (cleared by Finish when the display is
  -- built), so a display missing during a fight is explained in the editor.
  -- Seen in game: Remaining Time (slot) displays, whose slot buttons the
  -- client locks together with every frame under them once made in combat.
  Step(Warn, data, L["This display will be built when aura restrictions end."])
  Step(CombatBuildReport, ("%s stopped (%s); built again when restrictions end."):format(tostring(data.id), tostring(why)))
  if firstError ~= nil then
    local handler = geterrorhandler and geterrorhandler()
    if handler then pcall(handler, "ForeverAuras: retiring a stopped build of " .. tostring(data.id) .. ": " .. tostring(firstError)) end
  end
end
-- Whether a display set aside must still wait (Apply, Activate).
local function WaitingForRetry(region)
  return retryAfterRestrictions[region] ~= nil and Restricted()
end

local instanceDraining = false

-- The units a display needs right away, at login.
local function UnitsNow(trigger)
  local unit = trigger and trigger.unit
  if unit == "boss" or unit == "arena" then return UnitCount(unit) end
  if unit == "nameplate" then
    -- Plate tokens are not packed: build up to the highest one shown now.
    local highest = 1
    local ok, plates = pcall(C_NamePlate.GetNamePlates)
    for _, plate in ipairs(ok and plates or {}) do
      local token = plate.namePlateUnitToken or (plate.UnitFrame and plate.UnitFrame.unit)
      local index = type(token) == "string" and not issecretvalue(token) and tonumber(token:match("^nameplate(%d+)$"))
      if index and index > highest then highest = index end
    end
    return highest
  end
  return math.max(1, #UnitTokens(trigger))
end

local function FinishApply(region, data)
  local native = region.blizzardAuraDisplay
  -- ForeverAuras (dev.31 diagnostics): the build history notes the finish.
  if Display.NoteCarrierEvent then Display.NoteCarrierEvent(region, "finish", ("%d instances"):format(#native.instances)) end
  -- Where the next display in a Modern Aura Group starts, then the whole chain.
  local single = native.instances[1] and native.instances[1].single
  -- Timed per part for the profiler (see Style).
  Private.StartProfileSystem("aura (modern) - finish: flow")
  -- ForeverAuras (dev.78): an ordinary member of a row with cells marks its end with a measurement chain
  -- (before the shadows: a Centered shadow reuses its calibration, dev.79)
  if Display.EnsureFlowMeasure then Display.EnsureFlowMeasure(region, data, native) end
  Display.EnsureFlowShadows(region, data)
  Display.EnsureFlowRemaining(region, data)
  Display.SetFlowEnd(region, data, single and single.missing and single.missing.active and single.missing.presenceActive and single.missing.presence)
  if Display.ReconcileAlwaysGroup then Display.ReconcileAlwaysGroup(Display.FlowGroup(data)) end
  Private.StopProfileSystem("aura (modern) - finish: flow")
  Private.StartProfileSystem("aura (modern) - finish: rechain")
  -- ForeverAuras (cell chain, dev.46 review): a chained display with a
  -- prepared end asks this chain pass to take it and commit (CommitChain at
  -- the end of RechainFlow; kept pending while a batch holds the pass).
  local chainedInstance = native.instances[1]
  if chainedInstance and chainedInstance.chained and native.flow and native.flow.chainEndReady then
    native.chainCommitPending, native.chainCommitResult = {instance = chainedInstance}, nil
  end
  -- A refusal found by this pass asks for its re-apply as one made during
  -- the apply (wanted): this finish drops pending[region] below and then
  -- makes the request once (RequestReapply).
  local wasApplying = native.applying
  native.applying = true
  Display.RechainFlow(Display.FlowGroup(data))
  native.applying = wasApplying
  -- A display that is only prepared has no part in that pass, so its cells
  -- would stay covered until it loads. That can be in a fight, when the client
  -- refuses to show them. Its list is off, so nothing is drawn by showing them
  -- now, and the pass that places the display still checks its place.
  if native.chainCommitPending and native.chainQuiet and Private.loaded[data.id] == false and not Restricted()
    and Display.RevealChain(chainedInstance) == 0 then native.chainQuiet = nil end
  Private.StopProfileSystem("aura (modern) - finish: rechain")
  Private.StartProfileSystem("aura (modern) - finish: units")
  RefreshUnits(region)
  Private.StopProfileSystem("aura (modern) - finish: units")
  -- ForeverAuras (cell chain, dev.49 review): this build's own request was
  -- taken when it started (ApplyDisplay); a request made since (a Modify
  -- while a reserve or a held probe finished in the background) is NEWER
  -- and stays for the paced apply. (The stamp is read through a global
  -- lookup where a review harness runs this function alone.)
  if pending[region] and not (requestStamp and (requestStamp[region] or 0) ~= (native.buildStamp or 0)) then pending[region] = nil end
  -- ForeverAuras (dev.82): a Centered row with cells under restrictions binds
  -- its shadows' records once no member of it is queued any more (this build
  -- may have been the last; ActivateShadows); the new containers take the
  -- unit as this display's did above.
  if Display.ActivateShadows and Restricted and Restricted() then
    local activated = Display.ActivateShadows(Display.FlowGroup(data))
    for _, other in ipairs(activated or {}) do RefreshUnits(other) end
  end
  Private.StartProfileSystem("aura (modern) - finish: sounds and warnings")
  SyncSounds(region)
  Warn(data)
  -- ForeverAuras (dev.36 review): a display whose reserve is stopped for
  -- these settings keeps its explanation after a refresh of its working
  -- instances (ReserveStopped / StoppedWarning, defined with the drain).
  if Display.StoppedWarning then Display.StoppedWarning(region, data) end
  -- ForeverAuras (cell chain, dev.40 review): the display's row-cell texts
  -- follow its current state here too, so a display that left the row (no
  -- flow: SetFlowEnd returned before publishing) drops them. The re-apply
  -- this finish completes is no longer pending; a chain that went through
  -- whole closes the record of refusals (a stopped one keeps it, with its
  -- warning).
  if Display.PublishChainWarnings and not (native and native.flow) then Display.PublishChainWarnings(region, data) end
  local record = native and native.reapplyRequests
  if record then
    record.pending = nil
    if native.chainFailure then
      if record.wanted then record.wanted = nil; Display.RequestReapply(region, record.why) end
    elseif not record.stopped and not native.chainCommitPending then
      -- Verified (or no chain): the record is closed. A commit still held by
      -- a batch keeps it until the flush's pass decides (dev.46 review).
      native.reapplyRequests = nil
    end
  end
  -- A whole chain needs no restricted hand-over of its own any more (dev.45
  -- review: an apply that completed before the restriction-end handler ran
  -- left it, and the handler built the display again); another refusal's
  -- hand-over stays. Only once verified (not while the commit is held).
  if native and not native.chainFailure and not native.chainCommitPending and Display.CancelPendingRelayout then Display.CancelPendingRelayout(region, "chain") end
  if Display.WakeHeldCentreBuild then Display.WakeHeldCentreBuild(region) end
  Private.StopProfileSystem("aura (modern) - finish: sounds and warnings")
end

-- ForeverAuras: a probe build's finishing, for the first pass (ApplyDisplay)
-- and for a reserve finished in the background (DrainInstanceQueues) alike.
-- The build's failure accounting stays open through it (the row measurement
-- is made there): a slot setup, formatter or binding refused in it counts
-- (NoteSlotFailure, instance.finishFailed) and stops the build like a failure
-- in the buttons would (rc.51 and rc.52 reviews: the measurement was made
-- after success had been reported, and the background pass skipped the
-- check). Returns true when the build may be kept. A build stopped after the
-- restrictions already ended is tried again next frame (AbandonProbeBuild
-- otherwise waits for the restriction-end handler, which has passed).
-- ForeverAuras (cell chain, dev.47 review): a chained probe build whose
-- chain pass a batch holds (the paced drain's own hold, an outer load hold)
-- is neither finished nor failed when its finish returns: the pass that
-- verifies its place decides (CommitChain -> SettleProbeCommit). Until then
-- the build keeps its failure accounting (instance.finishing) and its frame
-- ownership (native.probeBuild, region.faProbeAllocations). Returns true, true.
-- Stopped after the restrictions already ended: the restriction-end
-- handler, which moves set-aside builds to the paced drain, has passed,
-- so the same hand-over is made here (the drain's shared frame budget
-- paces it with everything else; rc.53 review). The request is dropped
-- by whatever completes the display first (FinishApply clears pending,
-- a finished build clears the retry), so nothing is built twice.
-- (The retry holds the current settings, dev.48 review: a newer table
-- queued while the build was held is built, not this build's own.)
-- (1.2.0, Astra's audit 4) shared by the finish-stage failure and the
-- reserve-stage failures of a probe build: the latter only recorded the
-- retry, which nothing serviced once restrictions had already ended.
function Display.HandOverStoppedBuild(region)
  local retry = retryAfterRestrictions[region]
  if not Restricted() and CleanAbandoned(region) and retry and WeakAuras.GetData(retry.id) == retry then
    retryAfterRestrictions[region] = nil
    pending[region] = retry
    if MarkRequest then MarkRequest(region) end
    -- the drain runs a frame later (never a rebuild inside the reserve loop); one already scheduled sees it
    if buildTrace.Idle() then
      draining = true
      ScheduleBuildPass()
    end
  end
end
local function FinishProbeBuild(region, data)
  local native = region.blizzardAuraDisplay
  for _, instance in ipairs(native.instances) do instance.finishing, instance.finishFailed = true, 0 end
  native.probeHeld = nil
  local okFinish, err = pcall(FinishApply, region, data)
  if okFinish and native.chainCommitPending then
    -- Held: nothing failed so far and the chain pass has not decided; the
    -- accounting stays open for it (SettleProbeCommit closes it once).
    local counted = 0
    for _, instance in ipairs(native.instances) do counted = counted + (instance.finishFailed or 0) end
    if counted == 0 then
      native.probeHeld = data
      return true, true
    end
  end
  local finishFailed, finishError = 0, nil
  for _, instance in ipairs(native.instances) do
    finishFailed = finishFailed + (instance.finishFailed or 0)
    finishError = finishError or (instance.finishFailed and instance.finishFailed > 0 and instance.styleError) or nil
    instance.finishing, instance.finishFailed = nil, nil
  end
  if okFinish and finishFailed == 0 then return true end
  if not okFinish then
    AbandonProbeBuild(region, data, "finishing failed: " .. tostring(err))
  else
    CombatBuildReport(("%s: %d failed while finishing%s"):format(tostring(data.id), finishFailed, finishError and (" (" .. finishError .. ")") or ""))
    AbandonProbeBuild(region, data, "the row measurement could not be made")
  end
  -- (HandOverStoppedBuild above, kept inline here: the finish is checked on its own by the harnesses.)
  local retry = retryAfterRestrictions[region]
  if not Restricted() and CleanAbandoned(region) and retry and WeakAuras.GetData(retry.id) == retry then
    retryAfterRestrictions[region] = nil
    pending[region] = retry
    if MarkRequest then MarkRequest(region) end
    if buildTrace.Idle() then
      draining = true
      ScheduleBuildPass()
    end
  end
  return false
end
-- The held probe build's decision, made by the chain pass that verified its
-- place (CommitChain, both outcomes): accepted when nothing was counted
-- against it (the frames belong to the live display, unless its reserve is
-- still being built), stopped and set aside otherwise (a refused placement
-- or reveal was counted by NoteChainFailure into the open finishing), with
-- the same hand-over as a finish that failed at once (above). Made exactly
-- once; nothing to do for a build that was not held.
function Display.SettleProbeCommit(region)
  local native = region and region.blizzardAuraDisplay
  local data = native and native.probeHeld
  if not data then return end
  native.probeHeld = nil
  local finishFailed, finishError = 0, nil
  for _, instance in ipairs(native.instances) do
    finishFailed = finishFailed + (instance.finishFailed or 0)
    finishError = finishError or (instance.finishFailed and instance.finishFailed > 0 and instance.styleError) or nil
    instance.finishing, instance.finishFailed = nil, nil
  end
  if native.data ~= data then return end -- replaced meanwhile: the new apply owns the display
  if finishFailed == 0 and native.chainCommitResult == true then
    if not native.instanceQueue then region.faProbeAllocations, native.probeBuild = nil, nil end
    retryAfterRestrictions[region] = nil
    return
  end
  CombatBuildReport(("%s: %d failed while finishing%s"):format(tostring(data.id), math.max(1, finishFailed), finishError and (" (" .. finishError .. ")") or ""))
  AbandonProbeBuild(region, data, "the row did not take the display's place")
  -- (The retry holds the current settings, dev.48 review: a newer table
  -- queued while the build was held is built, not this build's own.)
  local retry = retryAfterRestrictions[region]
  if not Restricted() and CleanAbandoned(region) and retry and WeakAuras.GetData(retry.id) == retry then
    retryAfterRestrictions[region] = nil
    pending[region] = retry
    if MarkRequest then MarkRequest(region) end
    if buildTrace.Idle() then
      draining = true
      ScheduleBuildPass()
    end
  end
end

-- ForeverAuras (dev.34, reserve fix): a reserve instance of an ordinary
-- build that failed while restrictions were on (or whose container could
-- not be made). The partial instance (if any) is removed from the display's
-- list, quieted and its frames retained for cleaning (RetainInstanceFrames,
-- as a stopped probe build does), the rest of the reserve is dropped, and
-- the display is set aside for a new apply when restrictions end
-- (retryAfterRestrictions; Apply then creates the missing instances afresh).
-- Already unrestricted: handed to the paced drain at once, as FinishProbeBuild
-- does after a late failure. The display's built instances keep working.
local RESERVE_RETRIES = 2
local function StoppedText(count, why)
  return L["Blizzard refused the extra units of this display %d times (%s). They are left out until the display's settings change or the interface is reloaded."]:format(count, tostring(why))
end
-- ForeverAuras (dev.34-36 reviews, reserve fix): the failure handling of an
-- ORDINARY build's background reserve, per ATTEMPT (one drain of one queue).
--  - Ownership: queue.owned holds the instances THIS attempt created; only
--    they can be retired. queue.ledger holds every FRAME allocated while the
--    attempt runs (NoteAllocation through region.faAttemptAllocations, kept
--    open through the creation, the setup of new and existing instances and
--    the finish, closed on every exit): on failure, each ledger frame that no
--    surviving instance took over (InstanceFrames) is retained for cleaning,
--    so a sibling made and refused before it was attached (a presence or
--    shadow container) never escapes; a kept instance's working frames are
--    not touched.
--  - RetireReserveInstance: a failed instance of this attempt is taken out of
--    the display's list, quieted and its known frames retained.
--  - FailReserveAttempt: ONE record per failed attempt on the display
--    (native.reserveFailure: settings epoch, count, why); recovery once:
--    under restrictions a retry when they end (not counted); unrestricted a
--    paced retry at once, at most RESERVE_RETRIES times for the same settings
--    epoch (Display.Modify counts it; activation and layout do not); then
--    "stopped": no further reserve for these settings (ReserveStopped gates
--    ApplyDisplay), the working instances stay, the editor says why
--    (StoppedWarning, re-published after every finish while stopped).
local function ReserveStopped(native)
  local record = native and native.reserveFailure
  return record ~= nil and record.stopped == true and record.epoch == (native.settingsEpoch or 0)
end
function Display.StoppedWarning(region, data)
  local native = region and region.blizzardAuraDisplay
  if native and ReserveStopped(native) and native.data == data then
    Warn(data, StoppedText(native.reserveFailure.count, native.reserveFailure.why))
  end
end
local function RetireReserveInstance(region, instance)
  local native = region.blizzardAuraDisplay
  if native then
    for i = #native.instances, 1, -1 do if native.instances[i] == instance then table.remove(native.instances, i) end end
    native.statusIndexedCount = nil
  end
  pcall(QuietInstance, region, instance)
  RetainInstanceFrames(region, instance)
  if Display.CancelPendingListAlpha then Display.CancelPendingListAlpha(instance) end
end
local function FailReserveAttempt(region, queue, failed, why)
  local native = region.blizzardAuraDisplay
  for _, instance in ipairs(failed or {}) do if queue.owned and queue.owned[instance] then RetireReserveInstance(region, instance) end end
  ReconcileLedger(region, queue)
  if native then native.instanceQueue = nil end
  instanceQueues[region] = nil
  local data = queue.data
  if WeakAuras.GetData(data.id) ~= data then return end
  local epoch = native and native.settingsEpoch or 0
  local record = native and native.reserveFailure
  if not (record and record.epoch == epoch) then record = {epoch = epoch, count = 0}; if native then native.reserveFailure = record end end
  record.why, record.data = tostring(why), data
  if Restricted() then
    retryAfterRestrictions[region] = data
    return
  end
  record.count = record.count + 1
  if record.count > RESERVE_RETRIES then
    record.stopped = true
    Warn(data, StoppedText(record.count, record.why))
    return
  end
  CleanAbandoned(region)
  pending[region] = data
  if MarkRequest then MarkRequest(region) end
  if buildTrace.Idle() then
    draining = true
    ScheduleBuildPass()
  end
end

-- ForeverAuras (cell chain, SecretAuraChain.lua; dev.40 review): a display
-- asking to be applied again because a link or the end of its chain was
-- refused (NoteChainFailure). One record per settings epoch
-- (native.reapplyRequests), counted per JOB, not per refusal: while a
-- re-apply is pending (record.pending, cleared by FinishApply) further
-- requests join it. Under restrictions the request is the pending relayout
-- their end applies (not counted, as a refused reserve); otherwise the
-- paced drain, at most RESERVE_RETRIES times for the same epoch, then
-- stopped: no further re-apply for these settings from any entry, the
-- display keeps one spot in the row and the editor says why
-- (PublishChainWarnings; a successful apply closes the record).
function Display.RequestReapply(region, why)
  local native = region and region.blizzardAuraDisplay
  if not native or not (native.active or native.applying) or not native.data then return end
  local data = native.data
  if WeakAuras.GetData(data.id) ~= data then return end
  local epoch = native.settingsEpoch or 0
  local record = native.reapplyRequests
  if not (record and record.epoch == epoch) then record = {epoch = epoch, count = 0}; native.reapplyRequests = record end
  record.why = tostring(why)
  if record.stopped then return end
  -- Asked while the display is being applied (the pending job itself, or a
  -- first apply): FinishApply drops this apply's pending entry at its end,
  -- so it makes the request then, once.
  if native.applying then record.wanted = true; return end
  if record.pending then return end
  record.pending = true
  if Restricted() then
    if Display.NotePendingRelayout then Display.NotePendingRelayout(region, "chain") end
    return
  end
  record.count = record.count + 1
  if record.count > RESERVE_RETRIES then
    record.stopped, record.pending = true, nil
    if Display.PublishChainWarnings then Display.PublishChainWarnings(region, data) end
    return
  end
  pending[region] = data
  record.stamp = MarkRequest and MarkRequest(region) or nil -- (guarded: review harnesses run this function alone)
  if buildTrace.Idle() then
    draining = true
    ScheduleBuildPass()
  end
end
-- ForeverAuras (cell chain, dev.43 review): a chain completed outside an
-- apply (CompleteChain): the repair job it may have queued is cancelled (no
-- duplicate repair) and the epoch's record closed, unless stopped.
function Display.ChainRepaired(region)
  local native = region and region.blizzardAuraDisplay
  local record = native and native.reapplyRequests
  if not record then return end
  if record.pending then
    -- Its own job only: a request made since (a Modify of the same saved
    -- table under restrictions) is newer and stays (dev.49 review).
    if pending[region] == native.data and (not requestStamp or record.stamp == requestStamp[region]) then pending[region] = nil end
    -- The restricted hand-over too (its own reason; another refusal's stays).
    if Display.CancelPendingRelayout then Display.CancelPendingRelayout(region, "chain") end
  end
  record.pending, record.wanted = nil, nil
  if not record.stopped then native.reapplyRequests = nil end
end
-- Whether the chain's re-apply is stopped for the display's current settings.
function Display.ReapplyStopped(native)
  local record = native and native.reapplyRequests
  return record ~= nil and record.stopped == true and record.epoch == (native.settingsEpoch or 0)
end

-- The finishing pass after an ordinary build's reserve, with the attempt's
-- failure contract. EVERY instance is marked finishing, so a refused slot
-- write during the finish (NoteSlotFailure) is counted wherever it lands:
-- on an instance this attempt made, which is then retired, or on an
-- existing one (its measurement is made again by the retry; the instance
-- itself is kept). A finishing exception fails every new instance. Any
-- failure is one failed attempt; success closes the record.
local function FinishReserve(region, queue)
  local native = region.blizzardAuraDisplay
  for _, instance in ipairs(native.instances) do instance.finishing, instance.finishFailed = true, 0 end
  local okFinish, err = pcall(FinishApply, region, queue.data)
  local failed, any, why = {}, false, nil
  for _, instance in ipairs(native.instances) do
    local refused = (instance.finishFailed or 0) > 0
    if refused then any = true; why = why or instance.styleError end
    if queue.owned[instance] and (not okFinish or refused) then failed[#failed + 1] = instance end
    instance.finishing, instance.finishFailed = nil, nil
  end
  if okFinish and not any then
    -- Success too is reconciled: an allocation refused and left unattached
    -- inside a handled path (EnsureMissing) is retained for cleaning.
    ReconcileLedger(region, queue)
    native.reserveFailure = nil
    return true
  end
  if not okFinish then geterrorhandler()(err); why = "finishing failed: " .. tostring(err) end
  FailReserveAttempt(region, queue, failed, why)
  return false
end

-- When many people or nameplates come at once, the lists made for the first of
-- them are switched on right away and do not wait for the last one's.
function Display.BindNewSlots(region, from, to)
  local native = region.blizzardAuraDisplay
  local data = native and native.active and native.data
  local trigger = data and Display.GetTrigger(data)
  if not trigger then return end
  local set, indices = {}, nil
  if trigger.unit == "nameplate" then
    indices = {}
    for slot = from, to do
      local plate = C_NamePlate.GetNamePlateForUnit("nameplate" .. slot)
      if plate and not plate:IsForbidden() then
        set["nameplate" .. slot], indices[#indices + 1] = true, slot
      end
    end
  elseif groupModes[trigger.unit] then
    local units = UnitTokens(trigger, region, native.screenMemberMode)
    if Display.FlowFrameMode(data) == "UNITFRAME" then
      -- The slots of a row are not in the order of the group (KeepFrameSlots).
      -- A list that has just been set up again is switched off.
      for _, unit in ipairs(units) do set[unit] = true end
      for _, instance in ipairs(native.instances) do
        if instance.visible and instance.boundUnit and (instance.container.faEnabled or instance.frameParked) then set[instance.boundUnit] = nil end
      end
    elseif data.regionType == "icon" and data.anchorFrameType == "UNITFRAME" and not Display.FlowGroup(data) then
      for slot = from, to do if units[slot] then set[units[slot]] = true end end
    end
  end
  if next(set) then RefreshUnits(region, nil, set, true, indices) end
end

local function DrainInstanceQueues()
  instanceDraining = false
  local more, abandoned = false, false
  -- How many displays wait for a list for somebody who is there (RefreshUnits).
  -- Such lists do not wait for anything. At least one is made in every frame,
  -- even if other work has used up the budget, and the spare ones wait meanwhile.
  local needed, served, first = 0, false, nil
  for region in pairs(instanceQueues) do
    buildTrace.reserve = region -- whose lists fail, if an error comes
    local native = region.blizzardAuraDisplay
    local queue = native and native.active and native.instanceQueue
    -- A nameplate can be gone by now.
    while queue and queue.plates and queue.needed and not C_NamePlate.GetNamePlateForUnit("nameplate" .. queue.needed) do
      queue.needed = queue.needed > queue.nextIndex and queue.needed - 1 or nil
    end
    if queue and queue.needed and queue.data == native.data then
      needed = needed + 1
      -- The one that has waited longest comes first.
      if not first or (queue.turn or 0) < (first.turn or 0) then first = queue end
    end
  end
  -- Nothing left of this frame's budget: the next frame (Display.SpareBudgetLeft).
  local left = needed > 0 and FrameBudgetLeft() or Display.SpareBudgetLeft()
  if left <= 0 and needed == 0 then
    instanceDraining = true
    C_Timer.After(0, DrainInstanceQueues)
    return
  end
  local startedAt = debugprofilestop()
  local deadline = startedAt + math.min(needed > 0 and FRAME_BUDGET or BACKGROUND_BUDGET, left)
  for region in pairs(instanceQueues) do
    buildTrace.reserve = region
    local native = region.blizzardAuraDisplay
    local queue = native and native.instanceQueue
    if not queue or not native.active or native.data ~= queue.data then
      -- ForeverAuras (dev.37 review): a stale or inactive attempt's ledger is
      -- reconciled before the queue is forgotten.
      ReconcileLedger(region, queue)
      instanceQueues[region] = nil
    elseif Restricted() and not queue.background then
      -- An editor rebuild waits for restrictions to end (Apply). The reserve
      -- of a display built in the background keeps growing in combat: its
      -- new containers hold no auras yet, and a nameplate display loaded
      -- during a fight needs them for the plates that appear in it.
      ReconcileLedger(region, queue)
      native.instanceQueue, instanceQueues[region] = nil, nil
      pending[region] = queue.data
      if MarkRequest then MarkRequest(region) end
    elseif queue.growing and not queue.needed and Restricted() then
      -- A member can join while this growth queue sleeps. RefreshUnits
      -- marks the newly required slots and wakes it. The restriction-end
      -- handler already resumes the rest. Never park an initial build.
    elseif needed == 0 and queue.background and region.faFrameReader and Display.FrameReaderFilling(region) then
      -- Its spare lists wait (SecretAuraSharedRow.lua). During a fight nothing
      -- has to look after them, see Display.WakeReserve.
      if not Restricted() then more = true end
    elseif needed > 0 and (not queue.needed or not served and queue ~= first) or debugprofilestop() > deadline and (needed == 0 or served) then
      more = true
    else
      local last = queue.background and queue.total or math.min(queue.nextIndex + EDITOR_INSTANCES_PER_FRAME - 1, queue.total)
      if needed > 0 then
        -- Several displays take turns, so that one that needs many lists does
        -- not hold up the others.
        served, queue.turn = true, startedAt
        last = math.min(last, queue.needed, queue.nextIndex + math.max(1, math.floor(8 / needed)) - 1)
      end
      local index = queue.nextIndex
      local batch = index < last and {} or nil
      -- ForeverAuras (combat-reload probe): a probe build that fails here
      -- (a container not made, a button not styled, setup or finishing
      -- failed) is stopped and set aside (AbandonProbeBuild); the other
      -- displays in the queue go on.
      local probeBuild = native.probeBuild
      -- The roster can grow while spare bars are being made. Like the
      -- initial build, give new buttons their public member label inside
      -- initializeFrame. Use one fresh roster per restricted reserve slice.
      local reserveUnits
      if native.memberBarDirection and Restricted() and native.appliedTrigger then
        local ok, units = pcall(UnitTokens, native.appliedTrigger)
        if ok then reserveUnits = units end
      end
      while index <= last do
        local ok, instance = true, native.instances[index]
        local startedInstance = debugprofilestop()
        -- ForeverAuras (dev.35/36 reviews): an ordinary build's attempt owns
        -- what it makes: queue.owned takes the instances made here, and the
        -- attempt ledger (queue.ledger, open for the whole attempt: creation,
        -- setup of new and existing instances, finish) takes every frame
        -- allocated meanwhile (NoteAllocation); reconciled by ReconcileLedger on exit.
        if not probeBuild then
          queue.owned = queue.owned or {}
          queue.ledger = queue.ledger or {}
          region.faAttemptAllocations = queue.ledger
        end
        if not instance then
          if reserveUnits then native.initialRecipient = reserveUnits[index] end
          ok, instance = pcall(Create, region, queue.data, index)
          if ok and not probeBuild then queue.owned[instance] = true end
        end
        if ok then
          native.instances[index] = instance
          local probe = instance.styleEarly
          local okApply, complete = xpcall(ApplyInstance, geterrorhandler(), region, queue.data, index, instance, batch)
          -- ForeverAuras: a reserve instance built in the background is
          -- named like a main build when it takes long (Display.Apply).
          local tookInstance = debugprofilestop() - startedInstance
          if tookInstance > 5 then CombatBuildReport(("%s reserve instance %d built in %.1f ms"):format(tostring(queue.data.id), index, tookInstance)) end
          -- ForeverAuras (dev.34, reserve fix): a failed reserve of an
          -- ORDINARY build (its buttons could not all be built or styled, or
          -- its setup raised) is handled on its own: the instance is taken
          -- out, quieted and its frames retained (never offered as a unit's
          -- instance), the queue stops, and the display is set to be applied
          -- again when restrictions end (or at once, paced, if they already
          -- have). The healthy instances stay active. The probe-build path
          -- below is unchanged (the whole build is its unit of failure).
          if (not okApply or complete == false) and not probeBuild then
            FailReserveAttempt(region, queue, {instance}, okApply and (instance.styleError or "a button could not be made or styled") or tostring(complete))
            abandoned = true
            break
          elseif probe and (not okApply or complete == false) then
            AbandonProbeBuild(region, queue.data, okApply and "a button could not be made or styled" or "setup failed")
            if Display.HandOverStoppedBuild then Display.HandOverStoppedBuild(region) end   -- (1.2.0, Astra's audit 4)
            abandoned = true
            break
          end
        elseif probeBuild then
          AbandonProbeBuild(region, queue.data, "container could not be made: " .. tostring(instance))
          if Display.HandOverStoppedBuild then Display.HandOverStoppedBuild(region) end   -- (1.2.0, Astra's audit 4)
          abandoned = true
          break
        else
          -- ForeverAuras (dev.34, reserve fix): a reserve container that
          -- could not be made is a failure of this reserve, reported and
          -- retried like a failed reserve instance, not the end of the queue
          -- taken as done.
          geterrorhandler()(instance)
          FailReserveAttempt(region, queue, nil, "container could not be made: " .. tostring(instance))
          abandoned = true
          break
        end
        index = index + 1
        if queue.background and debugprofilestop() > deadline then break end
      end
      -- The ledger stays on the queue between frames; the region-level hook is
      -- closed whenever this pass leaves the queue (reopened by the next pass).
      region.faAttemptAllocations = nil
      if abandoned then
        abandoned = false
      else
      local from = queue.nextIndex
      queue.nextIndex = index
      if queue.needed and index > from and index <= queue.needed then
        xpcall(Display.BindNewSlots, geterrorhandler(), region, from, index - 1)
      elseif queue.needed and index > queue.needed and index <= queue.total then
        -- Everybody who is there has a list now. The rest goes on as spare work.
        queue.needed = nil
        xpcall(RefreshUnits, geterrorhandler(), region)
      end
      if index > queue.total then
        native.instanceQueue, instanceQueues[region] = nil, nil
        if native.memberBarTail then native.memberBarTail = nil end
        if native.slotFailure then native.slotFailure = nil end
        if queue.background then
          if probeBuild then
            -- The same guarded finishing as the first pass (FinishProbeBuild);
            -- a held chain pass keeps the ownership open (dev.47 review).
            local okProbe, held = FinishProbeBuild(region, queue.data)
            if okProbe and not held then region.faProbeAllocations, native.probeBuild = nil, nil end
          else
            -- ForeverAuras (dev.34-36 reviews): guarded and counted (FinishReserve),
            -- with the attempt ledger open through the finish.
            region.faAttemptAllocations = queue.ledger
            FinishReserve(region, queue)
            region.faAttemptAllocations = nil
          end
        else
          -- ForeverAuras (dev.38 review, Astra's patch): the completed editor
          -- queue is a terminal transition too: its attempt ledger is
          -- reconciled before the units refresh.
          ReconcileLedger(region, queue)
          RefreshUnits(region)
        end
      else
        more = true
      end
      end
    end
  end
  buildTrace.reserve = nil
  FrameBudgetSpend(debugprofilestop() - startedAt)
  if more and not instanceDraining then
    instanceDraining = true
    C_Timer.After(0, DrainInstanceQueues)
  end
end

-- ForeverAuras (memory): the group has grown past the lists that were prepared for it
-- (ReserveTotal). highest = how many members are there. During a fight only what
-- somebody needs is made, never spare lists.
function Display.GrowReserve(region, trigger, highest)
  local native = region.blizzardAuraDisplay
  local count = #native.instances
  if native.instanceQueue or count == 0 or native.applying or native.probeBuild or not native.active or IsPreview() then return end
  local goal = math.max(highest, Display.ReserveTotal(trigger, native.data, native))
  if goal <= count or highest <= count and Restricted() or ReserveStopped(native) then return end
  if Restricted() then goal = highest end
  native.instanceQueue = {data = native.data, nextIndex = count + 1, total = math.min(goal, Capacity(trigger, native.data)), background = true, growing = true, owned = {}, ledger = {}}
  instanceQueues[region] = true
  Display.WakeReserve()
end

-- Whether a display has fewer lists than the group needs by now. One that is not
-- shown hears nothing of the group (its events are skipped), so it is asked after
-- a change (TopUp in ForeverAuras.lua).
function Display.ListsShort(region)
  local native = region.blizzardAuraDisplay
  if not native or not native.instances or not native.instances[1] or native.instanceQueue or native.groupResultOwned or ReserveStopped(native) then return false end
  local trigger = Display.GetSavedTrigger(native.data)
  return trigger ~= nil and groupModes[trigger.unit] ~= nil and #native.instances < Display.ReserveTotal(trigger, native.data, native)
end
-- Makes them. A display that was unloaded goes on as one prepared ahead of its first load.
function Display.TopUp(region, data)
  local native = region.blizzardAuraDisplay
  if native.active then Display.GrowReserve(region, Display.GetTrigger(native.data), 0) else Display.Activate(region, data) end
end

-- Somebody needs a list that is still to be made (RefreshUnits).
function Display.WakeReserve()
  if instanceDraining or not next(instanceQueues) then return end
  instanceDraining = true
  C_Timer.After(0, DrainInstanceQueues)
end

function Display.FlushInstanceQueue(region)
  local native = region.blizzardAuraDisplay
  local queue = native and native.instanceQueue
  if not queue or queue.background then return end
  ReconcileLedger(region, queue)
  native.instanceQueue, instanceQueues[region] = nil, nil
  if Restricted() then pending[region] = queue.data; if MarkRequest then MarkRequest(region) end; return end
  if native.data ~= queue.data then return end
  local batch = queue.nextIndex < queue.total and {} or nil
  for index = queue.nextIndex, queue.total do
    native.instances[index] = native.instances[index] or Create(region, queue.data, index)
    ApplyInstance(region, queue.data, index, native.instances[index], batch)
  end
  if native.memberBarTail then native.memberBarTail = nil end
end

-- An error in it counts as a failed try of the display it came from: made again a few
-- times, then left out. The others would all wait for the end of the next fight.
DrainInstanceQueues = Private.Guarded(DrainInstanceQueues, function()
  local region = buildTrace.reserve
  buildTrace.reserve, instanceDraining = nil, false
  if not region then return end
  local queue = region.blizzardAuraDisplay and region.blizzardAuraDisplay.instanceQueue
  region.faAttemptAllocations, instanceQueues[region] = nil, nil
  if queue then
    region.blizzardAuraDisplay.instanceQueue = nil
    xpcall(FailReserveAttempt, geterrorhandler(), region, queue, nil, "an error")
  end
  Display.WakeReserve()
end)

-- ForeverAuras (1.4.8-dev.8, Astra's dev.7 recovery review): an apply that
-- raises before its own guarded stages (EnsureFlowStart writes the start
-- and content geometry ahead of them) used to clear "applying" and nothing
-- else. Its request had already been taken off the paced queue, so a
-- restricted first build left nothing for the end of the restrictions to
-- build. A restricted probe build that had ENTERED construction (applying
-- was set; an older healthy probe whose reserve is still finishing is not
-- this apply's to retire) now goes through the usual retirement and retry.
-- Nothing raised here replaces the apply's own error, which the caller
-- raises again.
local function RetireFailedProbeApply(region, data, why)
  local native = region.blizzardAuraDisplay
  if not native then return end
  local applying = native.applying
  native.applying = nil
  if not applying or not native.probeBuild then return end
  local handler = geterrorhandler and geterrorhandler()
  local ok, err = pcall(AbandonProbeBuild, region, data, "apply failed: " .. tostring(why))
  if not ok and handler then pcall(handler, err) end
  ok, err = pcall(Display.HandOverStoppedBuild, region)
  if not ok and handler then pcall(handler, err) end
end

local ApplyDisplay
function Display.Apply(region, data)
  -- ForeverAuras (combat-reload probe): a build set aside is not tried
  -- again before the restrictions end.
  if WaitingForRetry(region) then retryAfterRestrictions[region] = data; return end
  -- Frames of a stopped build still locked: the replacement waits too.
  if abandonedFrames[region] and not CleanAbandoned(region) then retryAfterRestrictions[region] = data; return end
  if Display.ForgetAppearanceKey then Display.ForgetAppearanceKey(data) end
  local profile = Private.loadProfile
  if not profile or profile.done then
    Private.StartProfileSystem("aura (modern) - build")
    -- ForeverAuras: with the build report on, a build over 5 ms is named,
    -- so the one display behind a long frame can be found.
    local startedBuild = debugprofilestop()
    -- ForeverAuras (cell chain): an apply that raises (an unguarded write
    -- in an ordinary build) is no longer being applied: the flag
    -- RequestReapply reads is dropped before the error goes on to the
    -- caller's handler with its message (which names where it happened;
    -- the frames below this one are not in the handler's stack any more).
    local okApply, errApply = pcall(ApplyDisplay, region, data)
    if not okApply then
      RetireFailedProbeApply(region, data, errApply)
      error(errApply, 0)
    end
    local tookBuild = debugprofilestop() - startedBuild
    -- Builds outside the paced queue count as well (ApplyDisplay, queueLate).
    if not drainingNow then FrameBudgetSpend(tookBuild) end
    if tookBuild > 5 then
      local native = region.blizzardAuraDisplay
      -- (dev.81) a row member says whether its row's cells are on (the group opted in) and whether it is chained
      local rowNote = ""
      local group = Display.FlowGroup and Display.FlowGroup(data)
      if group then
        local cells = Display.FlowIndependentGroup and Display.FlowIndependentGroup(group)
        rowNote = cells and (Display.FlowChain and Display.FlowChain(data) and "; cells on, chained" or "; cells on") or "; cells off"
      end
      CombatBuildReport(("%s built in %.1f ms (%d instances%s)"):format(tostring(data.id), tookBuild, native and #native.instances or 0, rowNote))
    end
    Private.StopProfileSystem("aura (modern) - build")
    return
  end
  local started = debugprofilestop()
  local okApply, errApply = pcall(ApplyDisplay, region, data) -- ForeverAuras (cell chain): as above
  if not okApply then
    RetireFailedProbeApply(region, data, errApply)
    error(errApply, 0)
  end
  profile.modern[data.id] = (profile.modern[data.id] or 0) + debugprofilestop() - started
end

-- Re-enter the normal build queue only for the same live display.
-- With prepared also for one that is only made ready for its next load.
function Display.SharedRowRestore(region, data, prepared)
  local entry = Private.regions[data.id]
  local load = Private.loaded[data.id]
  if not (entry and entry.region == region and (load == true or prepared and load == false) and WeakAuras.GetData(data.id) == data) then return end
  pending[region] = data
  if MarkRequest then MarkRequest(region) end
  if buildTrace.Idle() then
    draining = true
    ScheduleBuildPass()
  end
end

-- A delayed target grid stages its new buttons while these ordinary readers
-- still draw. Only a finished, single-unit list with its own grey fallback
-- can be parked. The same instances can then be restored without a new pool.
function Display.CanTakeTargetOrdinary(region, data)
  local native = region.blizzardAuraDisplay
  if not native or not native.active or native.data ~= data or native.parkedTargetInstances
    or native.applying or native.instanceQueue or native.rebuildFresh or native.probeBuild
    or native.probeHeld or native.editorApplyOwed or not activeRegions[region]
    or editorRetaining or pending[region] or lockedHide[region]
    or lockedUnits[region] or pendingTokens[region] or abandonedFrames[region] or Restricted() then return false end
  local instance = native.instances and native.instances[1]
  local missing = instance and instance.single and instance.single.missing
  return instance and not native.instances[2] and instance.applied and not instance.retainedMuted
    and not instance.previewMuted and missing and missing.active and missing.container and missing.clip ~= nil
end

function Display.TakeTargetOrdinary(region, data)
  if not Display.CanTakeTargetOrdinary(region, data) then return false end
  local native = region.blizzardAuraDisplay
  local instance = native.instances[1]
  local missing = instance.single.missing
  -- Save ownership before the first client write. A failure halfway through
  -- disabling either reader takes the same rollback path as a successful park.
  native.parkedTargetInstances = native.instances
  QuietHidden(region, instance)
  if lockedHide[region] or instance.container.faEnabled ~= false or instance.container.faPending ~= nil
    or missing.container.faEnabled ~= false or missing.container.faPending ~= nil then return false end
  native.instances = {}
  native.active = false
  activeRegions[region] = nil
  if plateObservers then Display.RemoveUnitObservers(region) end
  if statusObservers then statusObservers[region] = nil end
  Display.ReleaseAuraLearning(region)
  return true
end

-- A player row can be prepared while its individual lists still draw.
-- Reuse the same standby storage and rollback as the grid handover.
function Display.CanTakeFlowOrdinary(region, data, live)
  local native = region.blizzardAuraDisplay
  if not native or native.data ~= data or native.parkedTargetInstances or native.applying
    or native.instanceQueue or native.rebuildFresh or native.probeBuild or native.probeHeld
    or native.editorApplyOwed or editorRetaining or pending[region] or lockedHide[region]
    or lockedUnits[region] or pendingTokens[region] or abandonedFrames[region] or Restricted() then return false end
  local instance = native.instances and native.instances[1]
  return instance and not native.instances[2] and instance.applied and not instance.retainedMuted
    and not instance.previewMuted and (not live or native.active and activeRegions[region])
end

function Display.TakeFlowOrdinary(region, data, live)
  if not Display.CanTakeFlowOrdinary(region, data, live) then return false end
  local native = region.blizzardAuraDisplay
  local original = native.instances
  local instance = original[1]
  native.parkedTargetInstances = original
  QuietHidden(region, instance)
  if native.parkedTargetInstances ~= original or native.instances ~= original
      or region.blizzardAuraDisplay ~= native then return false end
  local main, shadow, measure = instance.container, instance.flowShadow, instance.flowMeasure
  if lockedHide[region] or main.faEnabled ~= false or main.faPending ~= nil
      or shadow and (shadow.faEnabled ~= false or shadow.faPending ~= nil)
      or measure and (measure.faEnabled ~= false or measure.faPending ~= nil) then return false end
  native.instances = {}
  native.active = false
  activeRegions[region] = nil
  if plateObservers then Display.RemoveUnitObservers(region) end
  if statusObservers then statusObservers[region] = nil end
  Display.ReleaseAuraLearning(region)
  return true
end

-- Called after the staged/shared viewport is muted and its owner removed.
-- Reattach even on unload. The next normal activation can reuse the pool.
function Display.RestoreTargetOrdinary(region, data, restoreLive)
  local native = region.blizzardAuraDisplay
  if not native or not native.parkedTargetInstances then return native and native.active end
  native.instances, native.parkedTargetInstances = native.parkedTargetInstances, nil
  if not restoreLive then return true end
  if native.data ~= data or Private.loaded[data.id] ~= true or WeakAuras.GetData(data.id) ~= data then return false end
  local ok = pcall(Display.Activate, region, data)
  return ok and native.active and not lockedHide[region] and not lockedUnits[region]
end

-- A refused list must stay hidden. Release removes it from activeRegions,
-- so let the next scale change try again for this exact loaded display.
function Display.StopPermanentList(region, data, native, reason, slotFailed)
  native.applying = nil
  native.editorApplyOwed = true
  region.faFitPermanentWindow = nil
  Display.Release(region)
  Suppress(region)
  Warn(data, reason)
  if Private.loaded[data.id] then
    -- A refused slot can leave a retired native container. Allow only
    -- one scale-triggered retry until a successful build or a new edit.
    if slotFailed then
      local epoch = native.settingsEpoch or 0
      if native.permanentSlotErrorEpoch == epoch then return end
      native.permanentSlotErrorEpoch = epoch
    end
    local failed = Display.failedPermanentLists
    if type(failed) ~= "table" then failed = setmetatable({}, {__mode = "k"}) end
    Display.failedPermanentLists = failed
    failed[region] = {data = data, epoch = native.settingsEpoch}
  end
end

function ApplyDisplay(region, data)
  local failedLists = Display.failedPermanentLists
  if failedLists and type(failedLists) == "table" then failedLists[region] = nil end
  if not Display.Enabled(data) then Display.Release(region); Warn(data); SoundWarning(data); return end
  -- Remember rejected layouts too. A parent-only edit can make its child
  -- eligible again without changing the child's saved settings.
  local aggregate = Display.GetSavedTrigger(data)
  region.faScreenMemberLayout = Display.ScreenMemberLayout(data, aggregate)
  aggregate = Display.GroupMatchMode and Display.GroupMatchMode(data, aggregate)
  local previous = region.blizzardAuraDisplay
  if previous and (previous.groupResultOwned or region.faGroupResultRetireOwed) and not aggregate then
    if not Display.StopGroupResultRoster(region) then
      previous.active = false
      pending[region] = data
      return
    end
    previous.active = false
  end
  Suppress(region)
  local problem = Display.Validate(data)
  if problem then Display.Release(region); Warn(data, problem); return end
  region.faSelectedGroupPreview = nil -- normal apply takes ownership of suppression and samples
  -- Public editor frames can update while native container changes are deferred.
  -- They never bind units or consume live aura state.
  if IsPreview() then
    Display.ShowPreview(region, data, StyleOptionsSample)
    Display.ArrangeFlowPreview(Display.FlowGroup(data))
    Suppress(region)
  else
    Display.HidePreview(region)
    Display.RestorePreviewRegion(region)
    -- ForeverAuras: as above, the group's box is arranged again, not restored.
    local flowGroup = Display.FlowGroup(data)
    if flowGroup and WeakAuras.IsOptionsOpen() then Display.ArrangeFlowPreview(flowGroup) else Display.RestoreGroupPreview(flowGroup) end
  end
  -- Built right after login, a few per frame, instead of during the loading screen.
  if not IsPreview() and not WeakAuras.IsLoginFinished() then
    pending[region] = data
    if MarkRequest then MarkRequest(region) end
    return
  end
  -- ForeverAuras: only a display that already exists waits for restrictions
  -- to end, since its buttons may hold live auras the client will not let
  -- an addon touch. A first build has none: the client lets an addon create
  -- a container, add its group, bind a unit and enable it in combat (probed
  -- in game with auras secret), so an aura whose load conditions first
  -- become true in combat is drawn then, not when the fight is over.
  local existing = region.blizzardAuraDisplay
  -- A failed cold build may unload before the restriction-end queue runs.
  -- Bound rapid repeat failures without locking out combat-only loads. No
  -- timer. Check the deadline only on a new request after repeated refusals.
  if existing and existing.slotFailure and existing.slotFailure.after
    and existing.slotFailure.epoch == (existing.settingsEpoch or 0)
    and existing.data == data and existing.permanentBars and not aggregate
    and #existing.instances == 0 and Restricted() and GetTime() < existing.slotFailure.after then
    pending[region] = nil
    retryAfterRestrictions[region] = data
    Warn(data, L["This display will be built when aura restrictions end."])
    return
  end
  local reusableResult = aggregate and existing and existing.resultConfigData == data
    and existing.resultConfigEpoch == existing.settingsEpoch
  if Restricted() and existing and #existing.instances > 0 and not reusableResult then
    pending[region] = data
    if MarkRequest then MarkRequest(region) end
    Warn(data, L["Display changes will apply when aura restrictions end."])
    return
  end
  -- ForeverAuras: a first build under restrictions that arrives from a load
  -- scan (an aura whose load conditions became true as the fight began) is
  -- queued for the paced drain (DrainPending, a few milliseconds per frame)
  -- instead of being built inside the scan's own frame. Seen in game: with
  -- 48 extra displays the combat-start frame carried the load scan plus
  -- 12 ms of Modern builds. The display appears a frame or two later.
  -- A tracker can load directly from a zone change before the raid
  -- settles. Charge its first construction to the normal display queue.
  local queueTracker = not drainingNow and aggregate == "clones" and not IsPreview()
    and data.parent and IsInRaid and IsInRaid() and not (region.faGroupClones and region.faGroupClones.data)
    and Display.SharedCloneLayout and Display.SharedCloneLayout(Display.FlowGroup(data))
  -- The same goes for a load scan that has used up this frame's budget, at the
  -- end of a fight for example. The rest follows in the next frames. Not for a
  -- display that is only prepared, not for a tracker that has its lists already
  -- (one that still waits for a spell name has none, resultConfigData),
  -- not while the options close, and not when a fight starts, as the lists would
  -- then be built inside it.
  local queueLate = not drainingNow and FrameBudgetLeft() <= 0 and Private.loaded[data.id] == true and not editorRetaining
    and not (existing and existing.groupResultOwned and existing.resultConfigData) and not (region.faGroupClones and region.faGroupClones.data)
    and not IsPreview() and not WeakAuras.IsOptionsOpen() and not UnitAffectingCombat("player")
  if (Restricted() or queueTracker or queueLate) and not (existing and #existing.instances > 0) and not drainingNow then
    pending[region] = data
    if MarkRequest then MarkRequest(region) end
    if buildTrace.Idle() then
      draining = true
      ScheduleBuildPass()
    end
    return
  end
  if not C_AddOns.IsAddOnLoaded("Blizzard_AuraContainer") then
    local loaded, reason = C_AddOns.LoadAddOn("Blizzard_AuraContainer")
    if not loaded then Warn(data, L["Cannot load Blizzard_AuraContainer: %s"]:format(tostring(reason))); return end
  end
  if aggregate then
    if Display.SharedRowFallback and Display.SharedRowFallback(region, data, false, "group-result renderer") then return end
    local native = region.blizzardAuraDisplay
    if not native then
      native = {instances = {}, data = data}
      region.blizzardAuraDisplay = native
    elseif native.active and not native.groupResultOwned then
      -- The old per-member containers can survive region reuse. Finish their
      -- normal lifecycle before handing the region to the shared indicator.
      Display.Release(region)
      Display.InstallGroupResultHooks(region)
      if lockedHide[region] then
        pending[region] = data
        return
      end
    end
    native.data, native.appliedTrigger = data, Display.GetSavedTrigger(data)
    native.groupResultOwned, native.active = aggregate, true
    pending[region] = nil
    Display.EnsureFlowStart(region, data)
    Display.EnsureFlowShadows(region, data)
    Display.SetFlowEnd(region, data)
    Display.RechainFlow(Display.FlowGroup(data))
    local ok = Display.StartGroupResultRoster(region, data, IsPreview())
    Warn(data, not ok and L["The group reminder is waiting for Blizzard's aura display."] or nil)
    return
  end
  if Display.SharedRowTry then
    local stamp = requestStamp and requestStamp[region]
    local handled
    local editing = IsPreview() or WeakAuras.IsOptionsOpen()
    local ordinary = existing and #existing.instances > 0
    if editing or ordinary or Restricted() then
      handled = Display.SharedRowFallback(region, data, not editing and not ordinary,
        editing and "options preview" or ordinary and "ordinary reader already present" or "restricted build", Style)
    else
      handled = Display.SharedRowTry(region, data, Style)
    end
    if handled then
      if pending[region] == data and (not requestStamp or requestStamp[region] == stamp) then pending[region] = nil end
      return
    end
  end
  local native = region.blizzardAuraDisplay
  if not native then
    native = {instances = {}, data = data}
    region.blizzardAuraDisplay = native
  end
  -- ForeverAuras: the spell list this build reads (SecretAuraTrigger.lua,
  -- Display.ListSignature); a later publish compares against it.
  native.listSignature = Display.ListSignature and Display.ListSignature(data) or nil
  -- ForeverAuras (combat-reload probe): a build that starts under
  -- restrictions on an eligible display is a probe build for its whole
  -- lifetime, its background reserve included, whatever combat does
  -- meanwhile; its frames are noted from allocation (NoteAllocation) until
  -- it finishes cleanly, when the list is dropped (both finishing paths).
  -- A build starting while an earlier probe build's reserve is still going
  -- drops that list: its frames are either kept by this build (live) or
  -- retired by it; a failure of this build inventories the live instances
  -- itself (RetainInstanceFrames).
  region.faProbeAllocations = nil
  native.probeBuild = (Restricted() and ProbeEligible(data)) or nil
  if native.probeBuild then region.faProbeAllocations = {} end
  if not native.hooksInstalled then
    native.hooksInstalled = true
    TimedHookScript(region, "OnHide", function()
      if native.groupResultOwned or region.faFrameReader and Display.KeepFrameBinding(region,true) then return end
      if Display.recipientNameDisplays then Display.StopDebuffRecipientNames(region) end
         -- (1.4.6-dev.9, capture only)
      Display.HideUnitGlows(region)
      for _, instance in ipairs(native.instances) do
        -- Match WatchFlowVisibility. Leave timer slots alone only for an
        -- inherited hide. Explicit hides and unloads still retire them.
        if not (instance.timeTail and region:IsShown() and Restricted()) then
          QuietHidden(region, instance)
        end
      end
      SyncSounds(region)
      Display.RefreshGridFor(region)
    end)
    TimedHookScript(region, "OnShow", function()
      if native.groupResultOwned then return end
         -- (1.4.6-dev.9, capture only)
      native.unitGlowsHidden = false
      if native.active then RefreshUnits(region); SyncSounds(region) end
    end)
  end
  -- ForeverAuras (dev.35 review): the record of refused reserves belongs
  -- to a settings epoch (counted by Display.Modify); another epoch starts
  -- afresh. Activation and layout do not change the epoch.
  if native.reserveFailure and native.reserveFailure.epoch ~= (native.settingsEpoch or 0) then native.reserveFailure = nil end
  -- ForeverAuras (cell chain): the chain's re-apply record belongs to an epoch too.
  if native.reapplyRequests and native.reapplyRequests.epoch ~= (native.settingsEpoch or 0) then native.reapplyRequests = nil end
  native.data = data
  local savedTrigger = Display.GetTrigger(data)
  native.screenMemberMode = region.faScreenMemberLayout and Display.ShowOn(savedTrigger) or nil
  native.screenLayoutOwed = native.screenMemberMode and true or nil
  Display.ConfigureDebuffRecipientText(region, data)
  Display.ConfigureMemberBarWindow(region, data)
  if native.memberBarDirection or native.permanentBars then
    local ok, reason = pcall(Display.PreparePermanentBars, region, data, native)
    if not ok or reason then
      -- Only our own translated outcomes can reach the warning. A thrown
      -- client error can contain private data or be a non-string object.
      if not ok then reason = L["The game could not measure the permanent aura list."] end
      if native.probeBuild then AbandonProbeBuild(region, data, reason); return end
      Display.StopPermanentList(region, data, native, reason)
      return
    end
    if native.permanentBars then native.permanentBars.scaleEvent = Display.permanentScaleEvent end
  end
  if activeRegions[region] and plateObservers then Display.IndexPlateObserver(region, data) end
  if activeRegions[region] and statusObservers then IndexStatusObserver(region, data) end
  -- ForeverAuras (cell chain): measured again by the first link of this
  -- apply; this apply's refusals and records past the batch are counted
  -- afresh (every record is styled again below). The display counts as
  -- being applied (RequestReapply) until it is active.
  native.chainCalib, native.chainFailure, native.chainOverflow = nil, nil, nil
  -- ForeverAuras (dev.70; dev.74 wording): the optional combat fallback
  -- ("/fa cells fallback on", off by default): a chained display applied
  -- under aura restrictions is built as its ordinary construction (one
  -- spot, the release's gates: FlowChain reads native.chainDeferred and
  -- answers "deferred"), kept active, and built again as chained when the
  -- restrictions end. The packed construction itself IS built in combat
  -- (dev.72, Dan's combat reload: the spine and every connection are written
  -- before any record is bound, the cells from the last back to the first,
  -- the row from its last member back); this is a chosen one-spot mode, not
  -- a necessity.
  native.chainDeferred = nil
  if Restricted() and type(ForeverAurasSaved) == "table" and ForeverAurasSaved.rowCellsFallback and Display.FlowChain and Display.FlowChain(data) then
    native.chainDeferred = true
    chainDeferredRetry[region] = data
  end
  -- ForeverAuras (cell chain, dev.46 review): an unrestricted build stages
  -- its cells quiet; FinishApply asks the row to take the end and the chain
  -- pass reveals them (CommitChain). A probe build (in combat) shows them
  -- inline, where its records are still writable; its placement is verified
  -- the same way and a refusal counts with the build's failures.
  native.chainQuiet = (not native.probeBuild and Display.FlowChain and Display.FlowChain(data)) and {refused = 0} or nil
  native.chainCommitPending, native.chainCommitResult = nil, nil
  -- ForeverAuras (cell chain, dev.49 review): this build fulfils or
  -- supersedes any request queued before it (the drain took its own; a
  -- direct Modify builds the saved table a queued request asked for);
  -- FinishApply acknowledges no request made after this point.
  pending[region] = nil
  if MarkRequest then native.buildStamp = requestStamp[region] or 0 end
  -- A probe build still waiting for its held chain pass is replaced by this
  -- apply: its open accounting closes with it (dev.47 review).
  if native.probeHeld then
    native.probeHeld = nil
    for _, instance in ipairs(native.instances) do instance.finishing, instance.finishFailed = nil, nil end
  end
  native.applying = true
  -- ForeverAuras (dev.31 diagnostics): the build history, recorded at the
  -- event itself with the editor/combat/secret state of that moment.
  if Display.NoteCarrierEvent then Display.NoteCarrierEvent(region, "apply", IsPreview() and "preview" or "live") end
  -- A Modern Aura Group child draws from its start frame (SecretAuraFlow.lua).
  Display.EnsureFlowStart(region, data)
  -- The samples were styled above; RefreshPreview keeps them.
  native.previewStyled = IsPreview() and data or nil
  if IsPreview() then UpdatePreviewNotice(region) end
  native.unitGlowsHidden = false
  -- Joining or leaving a Modern Aura Group needs containers made for it: the old
  -- ones are retired (frames cannot be destroyed, so they stay hidden).
  -- The same when the display changes between one aura (a slot) and a list
  -- or a gated display (a group): the slot or group is fixed at creation.
  local wantsFlow = Display.FlowGroup(data) ~= nil
  local first = native.instances[1]
  -- ForeverAuras: also when a button the client added under restrictions
  -- could not be built (Create): only new containers get new, buildable
  -- buttons. Never under restrictions (Apply waits for them to end).
  local fresh = native.rebuildFresh and not Restricted()
  if fresh then native.rebuildFresh = nil end
  -- ForeverAuras (independent carriers): joining or leaving the experiment
  -- changes how every button is built (its box), so the containers are
  -- made again, as for a slot/group change.
  local wantsIndependent = wantsFlow and Display.FlowIndependent ~= nil and Display.FlowIndependent(data) or false
  -- ForeverAuras (cell chain): joining or leaving the chain changes the
  -- buttons' construction (box) too.
  local wantsChained = wantsFlow and Display.FlowChain ~= nil and Display.FlowChain(data) ~= nil or false
  if first and (fresh or first.flowContainer ~= wantsFlow
    or (first.permanentBar ~= nil) ~= (native.permanentBars ~= nil)
    or (first.slotMain ~= nil and Display.SlotModeChanged(first, data, wantsFlow))
    or (first.independent or false) ~= wantsIndependent
    or (first.chained or false) ~= wantsChained) then
    -- (dev.91) said with "/fa cells debug on": the containers made new, and why
    local why = fresh and "a fresh rebuild was asked" or first.flowContainer ~= wantsFlow and "row membership changed" or (first.chained or false) ~= wantsChained and "chain mode changed" or "mode changed"
    if wantsChained then CombatBuildReport(("%s: containers made new (%s)"):format(tostring(data.id), why)) end
    -- (1.2.5 summary) the containers made new, by reason
    local reasons = type(Display.summaryCounts) == "table" and Display.summaryCounts.freshBuilds
    if reasons then reasons[why] = (reasons[why] or 0) + 1 end
    for _, instance in ipairs(native.instances) do
      RetireInstanceGlowBindings(region, instance)
      instance.container:SetEnabled(false)
      instance.container:Hide()
      Display.RefreshSingle(instance, nil, false)
      local missing = instance.single and instance.single.missing
      if missing then
        -- A slot/list change replaces the whole instance. Its placeholder and
        -- separate probe are still children of the region, even after a hide.
        missing.active = false
        Display.CancelListTimer(missing)
        for _, key in ipairs({"clip", "container", "presence", "flowShadow"}) do
          local frame = missing[key]
          if frame and not CleanFrame(frame) then RetainFrame(region, frame) end
        end
      end
      -- Retired frames leave the region: every frame under it is walked again
      -- whenever its parent, strata or level is set.
      Display.RetireFrame(instance.container)
      local stage = instance.single and instance.single.stage
      if stage and not CleanFrame(stage) then
        -- The old stage belongs to a discarded construction. Retry its
        -- retirement independently if a native hide or reparent is refused.
        RetainFrame(region, stage)
      end
      if instance.flowShadow then Display.RetireFrame(instance.flowShadow) end
      if instance.flowMeasure then Display.RetireFrame(instance.flowMeasure) end
      if instance.unitGlow then Display.RetireFrame(instance.unitGlow.container) end
      -- ForeverAuras (combat-reload probe): a discarded instance needs no alpha repair.
      if Display.CancelPendingListAlpha then Display.CancelPendingListAlpha(instance) end
    end
    native.instances, native.statusSlots, native.statusIndexedCount = {}, nil, nil
    -- ForeverAuras (cell chain): the retired frames are hidden; nothing of an
    -- old construction can stay drawn (chainReserve, chainBuilt; SetFlowEnd).
    native.chainReserve, native.chainBuilt = nil, nil
    -- ForeverAuras (dev.68): the spine of the retired construction is let go with it.
    if Display.ReleaseChainSpine then Display.ReleaseChainSpine(native) end
  end
  -- ForeverAuras (dev.67/68): a chained display's calibration and spine are
  -- made HERE, outside the client's record callbacks (SecretAuraChain.lua,
  -- PrepareChain): the hypothesis this build tests is that under aura
  -- restrictions a frame made inside a record's callback is locked with that
  -- record afterwards, whatever its parent (Dan's combat reloads: "holder to
  -- the previous cell: Attempt to access forbidden object" from record 6 on,
  -- with the spans under the button and under the region alike). The
  -- preparation is part of the build's contract (Astra's dev.67 review): a
  -- probe build that cannot prepare is stopped and set aside like one whose
  -- container could not be made; an ordinary build records the refusal as a
  -- chain failure (one spot, explained, the bounded repair) and goes on - its
  -- links then fail "not prepared" without allocating anything in a callback.
  if Display.PrepareChain then
    local prepared, why = Display.PrepareChain(region, data, native)
    if not prepared then
      if native.probeBuild then
        AbandonProbeBuild(region, data, "the row cells could not be prepared: " .. tostring(why))
        return
      end
      Display.NoteChainFailure(region, nil, "link", why)
    end
  end
  -- Reserve containers before combat; roster and plate events only rebind existing ones.
  local trigger = Display.GetTrigger(data)
  -- For a group: enough for everybody there now and some more (ReserveTotal).
  local total = Capacity(trigger, data)
  if total > 5 and Display.ReserveTotal then total = math.max(Display.ReserveTotal(trigger, data, native), math.min(total, UnitsNow(trigger))) end
  total = math.max(total, #native.instances)
  if native.permanentBars then
    local ok = pcall(Display.PreparePermanentPoints, region, total)
    if not ok then
      local reason = L["The game could not position the permanent aura list rows."]
      if native.probeBuild then AbandonProbeBuild(region, data, reason); return end
      Display.StopPermanentList(region, data, native, reason)
      return
    end
  end
  local now, background, initialUnits = total, false
  native.screenMemberSlots = native.screenMemberMode and #UnitTokens(trigger, nil, true) or nil
  if IsPreview() then
    now = math.min(total, EDITOR_INSTANCES_NOW)
  else
    -- Reuse the initial public roster during restricted construction. After
    -- initializeFrame returns the game may already have locked the label.
    if native.memberBarDirection and Restricted() then initialUnits = UnitTokens(trigger) end
    now = math.min(total, initialUnits and math.max(1, #initialUnits)
      or native.screenMemberSlots and math.max(1, native.screenMemberSlots) or UnitsNow(trigger))
    background = true
  end
  -- Phases are timed separately (/fa phitch, /fa pprint) so a slow build can
  -- be read: container creation, per-instance styling, the finishing pass.
  Private.StartProfileSystem("aura (modern) - build: create")
  for index = 1, now do
    if not native.instances[index] then
      if initialUnits then native.initialRecipient = initialUnits[index] end
      if native.probeBuild then
        local ok, created = pcall(Create, region, data, index)
        if not ok then
          Private.StopProfileSystem("aura (modern) - build: create")
          AbandonProbeBuild(region, data, "container could not be made: " .. tostring(created))
          return
        end
        native.instances[index] = created
      elseif native.permanentBars then
        local ok, created = pcall(Create, region, data, index)
        if not ok then
          Private.StopProfileSystem("aura (modern) - build: create")
          Display.StopPermanentList(region, data, native, L["The game could not create row %d of the permanent aura list."]:format(index), true)
          return
        end
        native.instances[index] = created
      else
        native.instances[index] = Create(region, data, index)
      end
    end
  end
  Private.StopProfileSystem("aura (modern) - build: create")
  Display.ClearSingleWarning(data)
  -- ForeverAuras (dev.37 review): a queue replaced by this apply has its
  -- attempt ledger reconciled first (unattached leftovers retained).
  if ReconcileLedger then ReconcileLedger(region, native.instanceQueue) end
  native.instanceQueue, instanceQueues[region] = nil, nil
  -- ForeverAuras (dev.35 review): a display whose reserve was refused
  -- repeatedly for these settings builds no further reserve (ReserveStopped);
  -- its working instances are kept. New settings reopen it (Modify).
  if now < total and not (ReserveStopped and ReserveStopped(native)) then
    native.instanceQueue = {data = data, nextIndex = now + 1, total = total, background = background, owned = {}, ledger = {}}
    instanceQueues[region] = true
  end
  -- ForeverAuras (combat-reload probe): a probe build whose buttons could
  -- not all be made and styled, or whose setup failed, is stopped here and
  -- built again when the restrictions end (AbandonProbeBuild), not left
  -- half styled nor counted as finished.
  local batch = now > 1 and {} or nil
  for index = 1, now do
    local instance = native.instances[index]
    if instance.styleEarly then
      local ok, complete = pcall(ApplyInstance, region, data, index, instance, batch)
      if not ok or complete == false then
        AbandonProbeBuild(region, data, ok and "a button could not be made or styled" or ("setup failed: " .. tostring(complete)))
        return
      end
    elseif ApplyInstance(region, data, index, instance, batch) == false then
      -- Only an unrestricted leading list can reach this branch.
      -- Never publish a half-built spacer. Use the normal cleanup ledger
      -- and replace this one instance once with the old two-list layout.
      native.noLeadingPrefix = true
      local retired = pcall(RetireReserveInstance, region, instance)
      if not retired then native.instances[index] = instance end
      if not retired or Restricted() or not CleanAbandoned(region) then
        AbandonProbeBuild(region, data, "centred list cleanup pending")
        return
      end
      local ok, replacement = pcall(Create, region, data, index)
      if ok then
        native.instances[index] = replacement
        ok, replacement = pcall(ApplyInstance, region, data, index, replacement)
      end
      if not ok or replacement == false then
        AbandonProbeBuild(region, data, "centred list fallback refused")
        return
      end
    end
  end
  native.active = true
  native.applying = nil -- ForeverAuras (cell chain): applied; RequestReapply goes by active from here
  native.appliedTrigger = Display.GetSavedTrigger(data)
  activeRegions[region] = true
  if plateObservers then Display.IndexPlateObserver(region, data) end
  if statusObservers then IndexStatusObserver(region, data) end
  Private.StartProfileSystem("aura (modern) - build: finish")
  if native.probeBuild then
    local okProbe, held = FinishProbeBuild(region, data)
    if not okProbe then
      Private.StopProfileSystem("aura (modern) - build: finish")
      return
    end
    -- Built: the frames belong to the live display now, unless a reserve is
    -- still being built in the background (dropped when that finishes) or
    -- the chain pass that verifies the display's place is held by a batch
    -- (decided by SettleProbeCommit; dev.47 review).
    if not native.instanceQueue and not held then region.faProbeAllocations, native.probeBuild = nil, nil end
  else
    FinishApply(region, data)
  end
  -- Remember an unfinished pass over *existing* slots until its last
  -- batch runs. The editor queue can stop before Release, and a live
  -- reserve can itself be interrupted by another unload.
  if native.memberBarDirection and native.instanceQueue and now < #native.instances then
    native.memberBarTail = native.settingsEpoch or 0
  elseif native.memberBarTail then
    native.memberBarTail = nil
  end
  if native.slotFailure and not native.instanceQueue then
    native.slotFailure = nil
  end
  if native.permanentSlotErrorEpoch then native.permanentSlotErrorEpoch = nil end
  native.editorApplyOwed = nil
  -- ForeverAuras: a finished build is not tried again (a retry noted by an
  -- earlier stopped build would have rebuilt it once more).
  retryAfterRestrictions[region] = nil
  Private.StopProfileSystem("aura (modern) - build: finish")
  if region.faLateFlowReady then region.faLateFlowReady() end
  if region.faLateTargetReady then region.faLateTargetReady() end
  if native.instanceQueue and not instanceDraining then
    instanceDraining = true
    C_Timer.After(0, DrainInstanceQueues)
  end
end

-- Shared with SecretAuraSingle.lua.
Display.FilterString = FilterString
Display.CandidateFilters = CandidateFilters
Display.StyleNative = Style
Display.StyleText = StyleText

local function Install(region)
  if not region.blizzardOriginalUpdate then
    local update = region.Update
    region.blizzardOriginalUpdate = {func = update}
    region.Update = function(self, ...)
      if update then update(self, ...) end
      Suppress(self)
      if Display.UpdateMissingSource then Display.UpdateMissingSource(self) end
    end
  end
  if not region.blizzardOriginalPreShow then
    region.blizzardOriginalPreShow = {func = region.PreShow}
    region.PreShow = function(self) Suppress(self) end
  end
  Suppress(region)
end
Display.InstallGroupResultHooks = Install

-- A restriction may already be active when the options window closes.
-- Keep a complete, compatible list running while the last layout changes
-- wait. Never combine two spell filters, sort rules, caps or stale edits.
function Display.CanKeepMemberBar(native, data)
  if native.permanentBars or not Restricted() or native.memberBarTail ~= (native.settingsEpoch or 0)
    or native.appliedTrigger ~= Display.GetSavedTrigger(data)
    or (Display.ListSignature and native.listSignature ~= Display.ListSignature(data)) then return false end
  local first = native.instances[1]
  if not first or not first.appliedConfig or not first.memberBarGate then return false end
  for _, instance in ipairs(native.instances) do
    if not instance.applied or instance.appliedConfig ~= first.appliedConfig
      or instance.memberBarGate ~= first.memberBarGate then return false end
  end
  return true
end

-- A spell tracker or one icon for the whole group: nothing but its frame is made
-- before it is shown (StartGroupResultRoster).
function Display.ListsWhenShown(data)
  local trigger = Display.GetSavedTrigger(data)
  return trigger ~= nil and Display.GroupMatchMode ~= nil and Display.GroupMatchMode(data, trigger) ~= nil
end

-- Whether a display can be shown with the lists it has. The spare ones for more
-- members or nameplates are made in the background, and an unload stops that
-- (Release). Nothing that exists may be built again during a fight, so a display
-- that comes back in one would wait for its end and be missing in every fight of
-- the session. Its lists are complete and styled, only the number is short: they
-- are used, and the rest is made from there on.
function Display.ListsReady(region, native, data)
  local trigger = Display.GetTrigger(data)
  local count, total = #native.instances, Display.ReserveTotal(trigger, data, native)
  if count >= total then return true end
  local queue = native.instanceQueue
  if queue then return native.active and queue.data == data and (queue.background or region.faFrameBinding) and true or false end
  -- A group may outgrow a previously complete reserve before the next
  -- top-up. The combat load event can arrive before restrictions start.
  -- Extend an intact reserve by the same budgeted queue in either order,
  -- including a dormant region waking up for an out-of-combat top-up.
  local growGroup = groupModes[trigger.unit] and not Display.IncludesPets(trigger)
    and count >= 5 and not ReserveStopped(native)
  if count == 0 or native.probeBuild or native.applying or native.permanentBars or not native.instances[count].applied
    or not growGroup and not Restricted() and count < UnitsNow(trigger) then return false end
  if not ReserveStopped(native) then
    native.instanceQueue = {data = data, nextIndex = count + 1, total = total, background = true, growing = growGroup, owned = {}, ledger = {}}
    instanceQueues[region] = true
    Display.WakeReserve()
  end
  return true
end

-- Trigger.LoadDisplays has updated the display. If that did not show it, it is
-- bound while hidden, as always, so that it is ready to be shown in combat.
function Display.FinishLoading(region)
  if region.faBindOwed and region.faBindOwed == region.blizzardAuraDisplay then RefreshUnits(region) end
  region.faBindOwed = nil
end

function Display.Activate(region, data)
  -- Set by Trigger.LoadDisplays, which updates the display right after this.
  local loading = region.faLoading == true
  region.faLoading = nil
  if not Display.Enabled(data) then Display.Release(region); return end
  if region.faFrameReader and region.faFrameReader.asleep then Display.FrameReaderWake(region, data) end
  if WaitingForRetry(region) then retryAfterRestrictions[region] = data; return end
  Install(region)
  local native = region.blizzardAuraDisplay
  local aggregate = Display.GetSavedTrigger(data)
  if region.faScreenMemberLayout ~= nil and region.faScreenMemberLayout ~= Display.ScreenMemberLayout(data, aggregate) then
    Display.Apply(region, data)
    return
  end
  if (native and native.groupResultOwned) or (Display.GroupMatchMode and Display.GroupMatchMode(data, aggregate)) then
    Display.Apply(region, data)
    return
  end
  if Display.AlwaysRowNeedsRebuild and Display.AlwaysRowNeedsRebuild(data, native) then
    Display.Apply(region, data)
    return
  end
  -- ForeverAuras: a display holding a button it could not build (Create,
  -- rebuildFresh) is not switched back on as it is; Apply makes it new.
  -- ForeverAuras (cell chain, dev.43 review): a pending entry that is the
  -- chain's own queued repair of these settings does not force a build now;
  -- the display is reused quiet and the one budgeted job stays queued.
  local ownRepair = native and native.data == data and pending[region] == data and native.reapplyRequests ~= nil and native.reapplyRequests.pending == true
  -- ForeverAuras (dev.72, Astra's dev.70 review): a construction built as one
  -- spot under restrictions (the combat fallback) keeps the intent to be
  -- packed when it is shown again: under restrictions the restriction-end
  -- request is restored, otherwise the repack is queued (the kept instance
  -- shows meanwhile).
  local repack = false
  if native and native.chainDeferred and native.data == data then
    if Restricted() then chainDeferredRetry[region] = data
    else
      if not pending[region] then
        pending[region] = data
        if MarkRequest then MarkRequest(region) end
        if buildTrace.Idle() then draining = true; ScheduleBuildPass() end
      end
      repack = pending[region] == data   -- the kept one-spot instance is reused meanwhile
    end
  end
  -- ForeverAuras (1.4.2-dev.2, Dan's reminder report, reviewer's list-reactivation patch): a display can
  -- unload, have its spell list corrected while unloaded (the queued re-apply visits loaded displays only)
  -- and load again after that re-apply ran; reusing its construction then keeps the old list's pictures.
  -- Outside restrictions the construction is reused only while it was built from the current list;
  -- otherwise the ordinary Apply below rebuilds it. Under restrictions reuse stays as before and the
  -- existing combat-end stale-list recovery (SecretAuraTrigger.lua) catches up.
  -- A group-only edit can change the button's anchor without editing
  -- its child. Honour that change on reuse, including an unloaded child.
  local firstSlot = native and native.instances and native.instances[1]
  if firstSlot and firstSlot.slotMain and firstSlot.frameSlotPoint ~= Display.SlotPoint(data) then
    native.editorApplyOwed = true
  end
  -- Active displays receive both scale events. Unloaded permanent bars
  -- need to catch up once, keeping live instances until restrictions end.
  local staleScale = native and native.permanentBars and native.permanentBars.scaleEvent ~= Display.permanentScaleEvent
  if native and native.data == data and not native.leadingStale and not native.editorApplyOwed and (not pending[region] or ownRepair or repack) and not native.rebuildFresh and Display.Validate(data) == nil
    and (not staleScale or Restricted())
    and (Restricted() or not Display.ListSignature or native.listSignature == Display.ListSignature(data))
    and (not native.memberBarTail or Display.CanKeepMemberBar(native, data))
    -- Spare lists can be missing. ListsReady comes last, as it goes on with them.
    and (#native.instances >= Capacity(Display.GetTrigger(data), data)
      or Display.ListsReady and Display.ListsReady(region, native, data)) then
    Display.FlushInstanceQueue(region)
    if native.permanentBars and native.permanentBars.failed and not Restricted() then
      Display.RetryPermanentBars(region)
    end
    if (native.memberBarTail or staleScale) and not pending[region] then
      pending[region] = data
      if MarkRequest then MarkRequest(region) end
    end
    native.unitGlowsHidden = false
    native.active = true
    activeRegions[region] = true
    if plateObservers then Display.IndexPlateObserver(region, data) end
    if statusObservers then IndexStatusObserver(region, data) end
    -- ForeverAuras (cell chain, dev.41/42 reviews): a display whose chain is
    -- incomplete (a refused link or end, chainFailure) is switched on as it
    -- is (quiet, one spot) and its bounded PACED repair is asked for again
    -- (RequestReapply: the paced drain, counted per job, within the epoch's
    -- allowance; the unload dropped the earlier job's latch). A stopped one
    -- is reused as it is, with its explanation published again (Release
    -- cleared it). Nothing is built in this frame.
    if native.chainFailure then
      if Display.ReapplyStopped and Display.ReapplyStopped(native) then
        if Display.PublishChainWarnings then Display.PublishChainWarnings(region, data) end
      elseif Display.RequestReapply then
        Display.RequestReapply(region, native.chainFailure.what)
      end
    elseif native.chainQuiet and native.instances[1] and native.instances[1].chained then
      -- ForeverAuras (cell chain, dev.47 review): a healthy construction
      -- staged quiet whose commit the unload cancelled while a batch held
      -- it (Release): the same prepared frames ask this chain pass to take
      -- them again (CommitChain reveals them once the row has verifiably
      -- taken the end; held, they stay quiet and pending until the flush).
      -- The current instance, not the cancelled request's; the epoch's
      -- repair allowance is untouched (no refusal happened). A quiet display
      -- without a prepared end has nothing to commit: its bounded repair is
      -- asked for, as for a refused end.
      if native.flow and native.flow.chainEndReady then
        native.chainCommitPending, native.chainCommitResult = {instance = native.instances[1]}, nil
      elseif Display.RequestReapply and not (Display.ReapplyStopped and Display.ReapplyStopped(native)) then
        Display.RequestReapply(region, L["the member's end (%s)"]:format("the end is not in place"))
      end
    end
    Display.RechainFlow(Display.FlowGroup(data))
    -- Showing a display runs this pass too (OnShow above). For one that is
    -- about to be shown it ran twice, for every member of a raid.
    if loading and native.hooksInstalled and not region:IsShown() and not region.faFrameBinding
      and not editorRetaining and not IsPreview() then
      region.faBindOwed = native
    else
      RefreshUnits(region)
    end
    SyncSounds(region)
    if region.faLateFlowReady then region.faLateFlowReady()
    elseif region.faLateTargetReady then region.faLateTargetReady()
    elseif data.parent and Display.SharedGridActivated then Display.SharedGridActivated(region, data) end
  elseif region.faFrameBinding then
    -- A borrowed reader must never start a new build for a sleeping member.
    -- The owning row can restore its live members through the paced queue.
    Display.FrameReaderEdit(data)
  else
    Display.Apply(region, data)
  end
end

function Display.SyncProgressSource(region, data)
  if not data then return end
  local trigger = Display.GetTrigger(data)
  local key = trigger and (data.progressSource and data.progressSource[1] or -1) or 0
  if key < 0 then key = (data.triggers.activeTriggerMode and data.triggers.activeTriggerMode > 0 and data.triggers.activeTriggerMode)
    or (Private.GetActiveTriggerFor and Private.GetActiveTriggerFor(data.id)) or 1 end
  if region.secretAuraProgressSourceIndex ~= key then
    -- Another trigger turning on or off can change the index while the same
    -- Aura (Modern) trigger still drives the display: nothing to rebuild.
    local native = region.blizzardAuraDisplay
    if native and native.active and native.data == data and native.appliedTrigger
      and native.appliedTrigger == Display.GetSavedTrigger(data) then
      region.secretAuraProgressSourceIndex = key
      return
    end
    -- The same Aura (Modern) trigger selected again after another trigger
    -- supplied the information (its unit did not exist): the display is still
    -- built, so it is only switched back on. This also works in combat, where
    -- a rebuild waits for restrictions to end.
    if native and not native.active and native.data == data and native.appliedTrigger
      and native.appliedTrigger == Display.GetSavedTrigger(data) then
      region.secretAuraProgressSourceIndex = key
      Display.Activate(region, data)
      return
    end
    Display.Modify(region, data)
  end
end

-- In the editor one action can modify a display several times in one frame, and
-- many displays at once: multi-select setters, texture pickers, paste. A display
-- that is already built is rebuilt once, on the next frame, a few per frame.
local EDITOR_APPLIES_PER_FRAME = 2
local editorQueue = {}
local editorDraining = false
local function DrainEditorQueue()
  local regions = {}
  for region in pairs(editorQueue) do regions[#regions + 1] = region end
  local done = 0
  for _, region in ipairs(regions) do
    if done >= EDITOR_APPLIES_PER_FRAME then break end
    local data = editorQueue[region]
    editorQueue[region] = nil
    -- An earlier apply can also cancel a later item in this snapshot.
    local entry = data and Private.regions[data.id]
    if entry and entry.region == region and (WeakAuras.GetData(data.id) or data) == data and Display.Enabled(data) then
      xpcall(Display.Apply, geterrorhandler(), region, data)
      done = done + 1
    end
  end
  if next(editorQueue) then C_Timer.After(0, DrainEditorQueue) else editorDraining = false end
end

function Display.CancelEditorApply(region)
  editorQueue[region] = nil
end

-- The next frame may already be in combat. Finish only the edited icon's
-- queued preview while its existing native list can still be configured.
-- Activate can then reuse it when combat closes the editor.
function Display.FlushSpellEdit(data)
  if not IsPreview() or Restricted() or data.regionType ~= "icon" then return end
  local entry = Private.regions[data.id]
  local region = entry and entry.region
  if not region or editorQueue[region] ~= data or WeakAuras.GetData(data.id) ~= data then return end
  local native = region.blizzardAuraDisplay
  if not native or native.data ~= data or not native.active or native.applying
    or not native.editorApplyOwed or not native.instances or #native.instances ~= 1 then return end
  local trigger = Display.GetSavedTrigger(data)
  if not trigger or UnitCount(trigger.unit) ~= 1 or not Display.Enabled(data) then return end
  editorQueue[region] = nil
  xpcall(Display.Apply, geterrorhandler(), region, data)
end

-- ForeverAuras (diagnostic, Dan's stray numbers after the editor closes):
-- "/fa bindcheck" lists Modern displays whose native binding and frame
-- disagree: a binding whose data names another display than the frame now
-- serves, an active binding on a hidden frame, a container whose parent is
-- not the frame it was bound to, and a frame in the editor or pending
-- queues that no longer belongs to the display queued for it. Read only;
-- it changes nothing.
function Display.BindingCheck()
  local lines, checked = {}, 0
  local function note(text) lines[#lines + 1] = "  " .. text end
  for region in pairs(activeRegions) do
    checked = checked + 1
    local native = region.blizzardAuraDisplay
    local data = native and native.data
    if data and data.id ~= region.id then
      note(("%s (clone %s): bound as %s"):format(tostring(region.id), tostring(region.cloneId), tostring(data.id)))
    end
    if native and native.active and not (region:IsShown() or region.faFrameBinding) then
      note(("%s (clone %s): active binding on a hidden frame"):format(tostring(region.id), tostring(region.cloneId)))
    end
    for index, instance in ipairs(native and native.instances or {}) do
      local container = instance.container
      if container then
        local ok, parent = pcall(container.GetParent, container)
        if ok and parent ~= nil and parent ~= region and parent ~= native.memberBarWindow and (not region.GetParent or parent ~= region:GetParent()) then
          local name = parent.GetName and parent:GetName() or (parent.id and tostring(parent.id)) or "?"
          note(("%s (clone %s): container %d parented to %s"):format(tostring(region.id), tostring(region.cloneId), index, tostring(name)))
        end
        if container.IsShown and container:IsShown() and not (region:IsShown() or region.faFrameBinding) then
          note(("%s (clone %s): container %d shown while its display is hidden"):format(tostring(region.id), tostring(region.cloneId), index))
        end
      end
    end
  end
  for region, data in pairs(editorQueue) do
    if data and data.id ~= region.id then note(("editor queue: frame of %s queued for %s"):format(tostring(region.id), tostring(data.id))) end
  end
  for region, data in pairs(pending) do
    if data and data.id ~= region.id then note(("pending queue: frame of %s queued for %s"):format(tostring(region.id), tostring(data.id))) end
  end
  local prettyPrint = WeakAuras.prettyPrint or print
  prettyPrint(("Binding check: %d active Modern displays, %d problem(s)."):format(checked, #lines))
  for _, line in ipairs(lines) do prettyPrint(line) end
end

-- ForeverAuras: a Remaining Time window on an Icon shows one aura, the first
-- the client picks by the sort order, and the window only opens and closes
-- over that one (the client cannot filter by remaining time). With no spell
-- selected it is whatever sorts first among all matching auras, usually not
-- the one meant (seen in game: all player buffs with 55 s or less showed
-- nothing, the slot holding an hour-long buff). Other filters can narrow
-- the display to one aura without a spell list, so this warns, not forbids.
local function RemainingSelectionProblem(data)
  local trigger = Display.GetSavedTrigger(data)
  if not trigger or data.regionType ~= "icon" or not Display.Enabled(data) then return end
  if not Display.RemainingWindow(trigger) or Display.ShowOn(trigger) ~= "showOnActive" then return end
  if #Display.GetSpellIDs(trigger, true) > 0 then return end
  return L["Remaining Time shows one aura: the first that matches the trigger, and the time window applies to that one only. Select the spell(s) in the trigger so the window applies to the aura you mean."]
end

-- A Dynamic Group edit changes only placement. The existing member hosts
-- keep their buttons, filters and bindings. RefreshUnits reanchors them
-- after Layout and handles transitions into or out of the clipping window.
function Display.RelayoutMemberBar(region, data)
  local native = region.blizzardAuraDisplay
  local direction, spacing = native.memberBarDirection, native.memberBarSpacing
  Display.ConfigureMemberBarWindow(region, data)
  if direction ~= native.memberBarDirection or spacing ~= native.memberBarSpacing then
    for _, instance in ipairs(native.instances) do
      instance.anchored = nil
      Layout(instance, region, data)
    end
  end
  RefreshUnits(region)
end

function Display.RefreshMemberBarChild(parent, id)
  local entry = Private.regions[id]
  local member = entry and entry.region
  if not member or member.regionType ~= "aurabar" then return end
  local child = WeakAuras.GetData(id)
  if not child or child.parent ~= parent.id or not Display.Enabled(child) or not Display.HasMemberBarLabel(child) then return end
  local native = member.blizzardAuraDisplay
  -- Compare the effective layout, including the sibling-dependent clip.
  -- A cosmetic edit must not cause a rebuild on the next encounter load.
  local preview = IsPreview()
  local current = preview and native and native.data == child and native.memberBarDirection and not native.editorApplyOwed
  if current then
    local direction, spacing, group = Display.MemberBarLayout(child)
    if direction == native.memberBarDirection and spacing == native.memberBarSpacing then
      local frame, limit = Display.MemberBarWindowTarget(child, group)
      if frame == native.memberBarFrame and limit == native.memberBarLimit then return end
    end
  end
  -- Keep the normal build path for unfinished edits, restrictions or a
  -- refused placement. Only the public samples need moving for Load Never.
  local ready = current and Private.loaded[id] and native.active and not native.permanentBars
    and not (native.instanceQueue or native.applying or native.rebuildFresh or pending[member] or Restricted())
  if not (ready and pcall(Display.RelayoutMemberBar, member, child)) then
    if native then native.editorApplyOwed = true end
    if Private.loaded[id] then Display.SharedRowRestore(member, child) end
  end
  if member.secretAuraSamplesActive and preview then
    local samples = member.secretAuraSamples
    for index, sample in ipairs(samples) do
      if sample.button:IsShown() then
        Display.PlaceOwnSample(member, child, sample.button, index, #samples)
      end
    end
  end
end

function Display.Modify(region, data)
  if Display.FrameReaderEdit then Display.FrameReaderEdit(data, nil, region) end
  if Display.CheckMemberReaders then Display.CheckMemberReaders(data) end
  if Display.InvalidateGroupMatchOptions then Display.InvalidateGroupMatchOptions(data) end
  if data.regionType == "dynamicgroup" and WeakAuras.IsLoginFinished() then
    -- Group edits can move the last child, resize its viewport or change
    -- growth without changing any of the child's own saved settings.
    for _, id in ipairs(data.controlledChildren or {}) do
      Display.RefreshMemberBarChild(data, id)
    end
  elseif editorRetaining and data.regionType == "aurabar" and data.parent and IsPreview() then
    -- Changing a sibling's Height condition can change clip eligibility
    -- without an edit of the parent. Only the last child can own a window.
    local parent = Display.MemberBarParent(data)
    local order = parent and parent.useLimit and parent.controlledChildren
    if order and order[#order] and order[#order] ~= data.id then
      Display.RefreshMemberBarChild(parent, order[#order])
    end
  end
  if data.regionType == "group" then
    for _, id in ipairs(data.controlledChildren or {}) do
      local entry = Private.regions[id]
      local member = entry and entry.region
      -- Parent-only moves may leave the old first child pointing at the centre.
      local owner = member and member.blizzardAuraDisplay
      local first = owner and owner.instances and owner.instances[1]
      if first and first.centerLead and first.centerLead ~= Display.LeadingInset(first, member, owner.data) then
        owner.leadingStale = true
        if not owner.applying and not Restricted() and not pending[member]
          and owner.data and owner.data == WeakAuras.GetData(id) then
          -- An unloaded combat-only child needs its ordinary position prepared
          -- before the next pull. Leave it dormant, as in normal prewarming.
          local wasActive = owner.active
          Display.Apply(member, owner.data)
          if not wasActive then Display.Release(member) end
        else
          Display.RequestReapply(member, "leading list order")
        end
      end
      if member and member.faScreenMemberLayout ~= nil and Private.loaded[id] then
        local child = WeakAuras.GetData(id)
        if child and member.faScreenMemberLayout ~= Display.ScreenMemberLayout(child, Display.GetSavedTrigger(child)) then
          Display.SharedRowRestore(member, child)
        end
      end
    end
  end
  -- ForeverAuras (dev.35 review): a settings change is a new epoch for the
  -- display's refused-reserve record (FailReserveAttempt, ReserveStopped).
  local native = region and region.blizzardAuraDisplay
  if Display.ReconcileAlwaysGroup then
    Display.ReconcileAlwaysGroup(data.regionType == "group" and data.blizzardFlow and data or Display.FlowGroup(data))
  end
  if native then native.settingsEpoch = (native.settingsEpoch or 0) + 1 end
  if activeRegions[region] and plateObservers then Display.IndexPlateObserver(region, native.data) end
  if activeRegions[region] and statusObservers then IndexStatusObserver(region, native.data) end
  -- ForeverAuras: a member's settings change is a new attempt for a Grid
  -- whose build the client refused (SecretAuraGrid.lua, GridSettingsChanged);
  -- visibility and condition changes do not come through here.
  -- Only a display that can take part in the Grid (a Modern trigger the
  -- Grid accepts) reopens it; an ordinary display or clone made in the same
  -- group does not (dev.9 review). A runtime trigger change
  -- (SyncProgressSource) comes through here too and may legitimately reopen it.
  -- A display that took part in the stopped attempt counts too, whatever it
  -- is now (editing the failing member out of the Grid frees the rest).
  if Display.GridSettingsChanged then
    local group = Display.FlowGroup(data)
    if group then
      local eligible = Display.Enabled(data) and not (Display.GridProblem and Display.GridProblem(data))
      if eligible or (Display.GridMemberAttempted and Display.GridMemberAttempted(group.id, data.id)) then
        Display.GridSettingsChanged(group.id)
      end
    end
  end
  local flowProblem = Display.FlowNormalProblem(data)
  Private.AuraWarnings.UpdateWarning(data.uid, "blizzard_aura_flow_member", flowProblem and "warning" or nil, flowProblem)
  local selectionProblem = RemainingSelectionProblem(data)
  Private.AuraWarnings.UpdateWarning(data.uid, "blizzard_aura_remaining_selection", selectionProblem and "warning" or nil, selectionProblem)
  local afterGate = Display.FlowAfterGateProblem and Display.FlowAfterGateProblem(data)
  Private.AuraWarnings.UpdateWarning(data.uid, "blizzard_aura_flow_after_gate", afterGate and "warning" or nil, afterGate)
  -- ForeverAuras: the order of a Modern Aura Group decides that warning for
  -- every member, and reordering changes the group, not the members: their
  -- warnings are refreshed here (rc.29 review: a warning stayed after the
  -- member was moved before the filtered one).
  -- A member's own filters decide the warning for the other members too (a
  -- second gated member of the row), so when a member's filters start or stop
  -- gating it, its row's members are refreshed as well (not on every rebuild:
  -- a large pack's load would check every member for every member).
  local warnGroup = (data.regionType == "group" and data.blizzardFlow) and data or nil
  if not warnGroup and Display.FlowGated then
    local gated = Display.FlowGated(data)
    if region.flowGatedWarned ~= nil and region.flowGatedWarned ~= gated then warnGroup = Display.FlowGroup(data) end
    region.flowGatedWarned = gated
  end
  if warnGroup and Display.FlowAfterGateProblem then
    for _, childID in ipairs(warnGroup.controlledChildren or {}) do
      local child = childID ~= data.id and WeakAuras.GetData(childID)
      if child then
        local childProblem = Display.FlowAfterGateProblem(child)
        Private.AuraWarnings.UpdateWarning(child.uid, "blizzard_aura_flow_after_gate", childProblem and "warning" or nil, childProblem)
      end
    end
  end
  -- ForeverAuras: a refused windowed countdown (SecretAuraAppearance.lua,
  -- BindText) is reported again by the build that follows, if it is still
  -- refused; a display whose Remaining Time filter was removed drops it here
  -- (rc.19 review).
  Private.AuraWarnings.UpdateWarning(data.uid, "blizzard_aura_countdown", nil)
  local trigger = Display.GetTrigger(data)
  local key = trigger and (data.progressSource and data.progressSource[1] or -1) or 0
  if key < 0 then key = (data.triggers.activeTriggerMode and data.triggers.activeTriggerMode > 0 and data.triggers.activeTriggerMode)
    or (Private.GetActiveTriggerFor and Private.GetActiveTriggerFor(data.id)) or 1 end
  region.secretAuraProgressSourceIndex = key
  region.secretAuraConditionValues = nil
  -- ForeverAuras: see Display.Restore; the rebuilt display starts clean.
  region.secretAuraPendingResets = nil
  if not Display.Enabled(data) then Display.Release(region); Warn(data); SoundWarning(data); return end
  Install(region)
  local native = region.blizzardAuraDisplay
  local editing = WeakAuras.IsOptionsOpen() and native and native.active and native.data == data
  -- Release can cancel either queue when combat closes the editor. An edit
  -- deferred under restrictions also invalidates the old live filters.
  if editing then native.editorApplyOwed = true end
  if editing and not Restricted() then
    editorQueue[region] = data
    if not editorDraining then
      editorDraining = true
      C_Timer.After(0, DrainEditorQueue)
    end
    return
  end
  editorQueue[region] = nil
  Display.Apply(region, data)
end

-- Native containers watch UNIT_AURA themselves. Only rebind when their unit can change.
local unitEvents = {
  GROUP_ROSTER_UPDATE = {group = true, party = true, raid = true, member = true},
  PLAYER_ROLES_ASSIGNED = {group = true, party = true, raid = true},
  PLAYER_TARGET_CHANGED = Display.fixedBindingModes.PLAYER_TARGET_CHANGED,
  PLAYER_FOCUS_CHANGED = Display.fixedBindingModes.PLAYER_FOCUS_CHANGED,
  UPDATE_MOUSEOVER_UNIT = Display.fixedBindingModes.UPDATE_MOUSEOVER_UNIT,
  INSTANCE_ENCOUNTER_ENGAGE_UNIT = {boss = true, member = true},
  ARENA_OPPONENT_UPDATE = {arena = true, member = true},
  -- Names only matter to group displays filtered by player name.
  UNIT_NAME_UPDATE = {group = true, party = true, raid = true},
  -- Combat and restriction changes do not change which units are watched.
  PLAYER_REGEN_ENABLED = {},
  ADDON_RESTRICTION_STATE_CHANGED = {},
}

local function NeedsUnitRefresh(mode, event, unit, trigger)
  -- A unit's class can arrive after the unit did (with its name): a display
  -- filtered by class re-judges its unit then, whatever the unit mode.
  if event == "UNIT_NAME_UPDATE" and trigger and trigger.useUnitClass then
    if groupModes[mode] then return true end
    -- Single units and nameplates: only when the named unit is one the display watches.
    for _, token in ipairs(UnitTokens(trigger)) do
      -- A pet is judged by its owner, so the owner's name update counts too.
      local owner = WeakAuras.petUnitToUnit and WeakAuras.petUnitToUnit[token] or token
      if token == unit or owner == unit then return true end
      local ok, same = pcall(UnitIsUnit, token, unit)
      if ok and not issecretvalue(same) and same == true then return true end
      if owner ~= token then
        ok, same = pcall(UnitIsUnit, owner, unit)
        if ok and not issecretvalue(same) and same == true then return true end
      end
    end
    return false
  end
  if event == "UNIT_TARGET" then
    local modes = Display.fixedBindingModes[unit]
    return modes ~= nil and modes[mode] == true
  elseif event == "UNIT_PET" then
    -- A new pet brings a new target of pet.
    return ((mode == "pet" or mode == "pettarget") and unit == "player") or mode == "member" or Display.IncludesPets(trigger) ~= nil
  end
  local modes = unitEvents[event]
  return modes == nil or modes[mode] == true
end

local function RosterSizeForMember(unit)
  local inRaid = IsInRaid()
  local index = tonumber(unit:match(inRaid and "^raid([1-9]%d*)$" or "^party([1-9]%d*)$"))
  if not index and (inRaid or unit ~= "player") then return end
  local size = inRaid and GetNumGroupMembers() or GetNumSubgroupMembers()
  if not index or index <= size then
    return inRaid and size or size + 1
  end
end

-- A class-filtered Smart Group on unit frames already has a roster token for
-- every player it tracks. Service that player's existing slot directly. A
-- change in eligibility, incomplete build or uncertain token needs normal placement.
function Display.RefreshNamedGroupFrame(region, trigger, unit, unitFramesByToken)
  local native = region.blizzardAuraDisplay
  if not issecretvalue(unit) and type(unit) == "string" and not IsPreview()
    and not native.instanceQueue and not lockedUnits[region] then
    if RosterSizeForMember(unit) then
      local eligible, unknown = ClassMatches(trigger, unit)
      if not unknown then ForgetRosterClass(native, unit) end
      local boundSlot
      for slot, instance in ipairs(native.instances) do
        if instance.boundUnit == unit then
          boundSlot = slot
          break
        end
      end
      if eligible and boundSlot then
        RefreshUnits(region, nil, unit, true, nil, unitFramesByToken, nil, boundSlot)
        return
      elseif not eligible and not boundSlot then
        if unknown then Display.WaitForRosterClass(region, trigger, unit) end
        return
      end
    end
  end
  RefreshUnits(region, nil, nil, true, nil, unitFramesByToken)
end

-- Unit-frame rows have a separate position for each player. If all seats are
-- prepared, one newly eligible member can take a free slot without rebinding peers.
function Display.RefreshAvailableGroupMember(region, trigger, unit)
  local native = region.blizzardAuraDisplay
  if not native.active or not (region:IsShown() or region.faFrameBinding) or IsPreview()
    or not ClassFilteredGroupFrame(native.data, trigger) then return end
  local size = RosterSizeForMember(unit)
  if not size then ForgetRosterClass(native, unit); return end
  local exists = UnitExists(unit)
  if issecretvalue(exists) or not exists then return end
  local matches, unknown = ClassMatches(trigger, unit)
  if unknown then return end
  if not matches then ForgetRosterClass(native, unit); return end

  local slot
  if not (native.applying or native.instanceQueue or lockedUnits[region] or pendingTokens[region] or pending[region])
    and #native.instances >= size then
    for index, instance in ipairs(native.instances) do
      if instance.boundUnit == unit then slot = index; break end
      if not slot and not instance.boundUnit then slot = index end
    end
  end
  if slot then
    RefreshUnits(region, nil, unit, true, nil, nil, nil, slot)
  else
    RefreshUnits(region, nil, nil, true)
  end
  SyncSounds(region)
  ForgetRosterClass(native, unit)
end

-- A nameplate may be another token for a group member or their pet.
-- Skip its update only when both membership checks give a definite no.
local function OutsideGroupNameplate(unit)
  if issecretvalue(unit) or type(unit) ~= "string" or not unit:match("^nameplate%d+$") or not IsInGroup() then return false end
  local exists = UnitExists(unit)
  if not issecretvalue(exists) and exists == false then return true end
  if issecretvalue(exists) or exists ~= true then return false end
  local party = UnitPlayerOrPetInParty(unit)
  if issecretvalue(party) or party ~= false then return false end
  local raid = UnitPlayerOrPetInRaid(unit)
  return not issecretvalue(raid) and raid == false
end

local events = CreateFrame("Frame")
events:RegisterEvent("PLAYER_REGEN_DISABLED")
events:RegisterEvent("PLAYER_REGEN_ENABLED")
events:RegisterEvent("ADDON_RESTRICTION_STATE_CHANGED")
-- Reconfigure physical-pixel borders when the screen's pixel-to-UI ratio changes.
events:RegisterEvent("UI_SCALE_CHANGED")
events:RegisterEvent("DISPLAY_SIZE_CHANGED")
for _, event in ipairs({"PLAYER_ENTERING_WORLD", "GROUP_ROSTER_UPDATE", "PLAYER_TARGET_CHANGED", "PLAYER_FOCUS_CHANGED",
  "UPDATE_MOUSEOVER_UNIT", "UNIT_TARGET", "UNIT_PET", "INSTANCE_ENCOUNTER_ENGAGE_UNIT", "ARENA_OPPONENT_UPDATE",
  "NAME_PLATE_UNIT_ADDED", "NAME_PLATE_UNIT_REMOVED", "UNIT_NAME_UPDATE", "PLAYER_ROLES_ASSIGNED", "UNIT_FACTION"}) do events:RegisterEvent(event) end
-- The unit-frame glow follows its instance's status (ApplyUnitStatus): shown
-- only when the binding wanted it, the display has not hidden its glows, and
-- the unit is not ignored. A glow the client will not let addon code touch
-- right now (combat) is noted and brought up to date when combat ends.
local glowStatusPending = {}
local function SyncGlowStatus(region, instance)
  local glow = instance.unitGlow
  local native = region.blizzardAuraDisplay
  if not glow or not glow.container or not native then return end
  if Locked(glow.container) then glowStatusPending[region] = true; return end
  local shown = glow.wanted == true and not native.unitGlowsHidden and not instance.statusHidden
  if glow.container:IsShown() ~= shown then
    glow.playerGUID = nil
    glow.container:SetShown(shown)
    glow.container:SetEnabled(shown)
    if shown then glow.container:UpdateAllAuras() end
  end
end

-- Deaths, releases and disconnects only change the affected unit's alpha.
local statusEvents = CreateFrame("Frame")
for _, event in ipairs({"UNIT_CONNECTION", "UNIT_HEALTH", "UNIT_FLAGS", "PLAYER_FLAGS_CHANGED"}) do statusEvents:RegisterEvent(event) end
-- ForeverAuras 1.2.10 (Dan's reminders gone after a death until a reload): Ignore Out of Range
-- (ignoreInvisible) hides every member's part while the player is a ghost (nobody is visible from
-- the graveyard), and nothing re-checked it: a member's own flags do not change when the PLAYER
-- comes back. The player's own death, release and return re-check every bound unit's status.
for _, event in ipairs({"PLAYER_DEAD", "PLAYER_ALIVE", "PLAYER_UNGHOST"}) do statusEvents:RegisterEvent(event) end
local playerStatusEvents = {PLAYER_DEAD = true, PLAYER_ALIVE = true, PLAYER_UNGHOST = true}
-- A group member coming into or leaving the client's view (UnitIsVisible), for
-- Ignore out of checking range: the events Aura (Legacy) uses for it. (Not
-- UNIT_IN_RANGE_UPDATE, which tracks UnitInRange and costs the client extra.)
statusEvents:RegisterEvent("PARTY_MEMBER_ENABLE")
statusEvents:RegisterEvent("PARTY_MEMBER_DISABLE")
statusEvents:RegisterEvent("PLAYER_REGEN_ENABLED")
statusEvents:RegisterEvent("ADDON_RESTRICTION_STATE_CHANGED")   -- (1.2.10) the owed status alphas
statusEvents:RegisterEvent("UNIT_AURA")
statusEvents:SetScript("OnEvent", function(_, event, unit, state)
  -- Never put off an owed write. A repull may arrive already locked
  -- before the next timer gets a turn, even when the fight ended writable.
  -- Keep UNIT_FLAGS synchronous here to catch the last public answer.
  if (event == "PLAYER_REGEN_ENABLED" or event == "ADDON_RESTRICTION_STATE_CHANGED")
    and Display.AfterFight and not next(pendingStatusAlpha) and not next(glowStatusPending)
    and Display.AfterFight("status", event, state, Display.OnStatusEvent) then return end
  if event == "UNIT_AURA" then
    -- A buff can disappear after the last health / flags event. Recheck
    -- just its reminder. Never infer death from the buff removal itself.
    if issecretvalue(unit) or type(unit) ~= "string" then return end
    local instance, region = Display.FrameReminderStatus(unit)
    if not instance then return end
    local native = region and region.blizzardAuraDisplay
    if not native or not native.active or not region:IsShown() then return end
    local trigger = Display.GetSavedTrigger(native.data)
    if not trigger or not trigger.ignoreDead then return end
    local ignored, confirmed = UnitIgnored(trigger, unit)
    if (confirmed or ignored) and (ignored or nil) ~= instance.statusHidden then
      ApplyUnitStatus(instance, trigger, ignored, confirmed)
      Display.RefreshSingleStatus(instance)
      SyncGlowStatus(region, instance)
    end
    return
  end
  if event == "PLAYER_REGEN_ENABLED" or event == "ADDON_RESTRICTION_STATE_CHANGED" then
    -- (1.2.10) the status alphas the client refused in combat are written now, from the current status
    if next(pendingStatusAlpha) then
      for region in pairs(activeRegions) do
        local native = region.blizzardAuraDisplay
        local trigger
        for _, instance in ipairs(native and native.instances or {}) do
          local missing = instance.single and instance.single.missing
          if instance.statusAlphaPending or (missing and missing.active and missing.statusAlphaPending) then
            trigger = trigger or Display.GetSavedTrigger(native.data)
            if not trigger then break end
               -- (1.4.6-dev.9, capture only)
            if instance.statusAlphaPending then ApplyUnitStatus(instance, trigger) end
            Display.RefreshSingleStatus(instance)
          end
        end
      end
    end
    if event ~= "PLAYER_REGEN_ENABLED" then return end
    -- Glow status changes skipped in combat are replayed.
    for region in pairs(glowStatusPending) do
      glowStatusPending[region] = nil
      local native = region.blizzardAuraDisplay
      for _, instance in ipairs(native and native.instances or {}) do SyncGlowStatus(region, instance) end
    end
    return
  end
  local everyUnit = playerStatusEvents[event] == true   -- (1.2.10) the player's death, release or return
  if not everyUnit and type(unit) ~= "string" then return end
  local memberAvailable = (event == "PARTY_MEMBER_ENABLE" or event == "UNIT_FLAGS" or event == "PLAYER_FLAGS_CHANGED")
    and not issecretvalue(unit)
  if not statusObservers then
    statusObservers = {}
    for region in pairs(activeRegions) do IndexStatusObserver(region, region.blizzardAuraDisplay.data) end
  end
  local nameplateEvent
  for region in pairs(statusObservers) do
    local native = region.blizzardAuraDisplay
    -- Read only: the saved trigger, without the copy GetTrigger may make.
    local trigger = Display.GetSavedTrigger(native.data)
    if memberAvailable and native.unresolvedRosterClasses and native.unresolvedRosterClasses[unit] then
      local ok = xpcall(Display.RefreshAvailableGroupMember, geterrorhandler(), region, trigger, unit)
      if not ok and region.blizzardAuraDisplay == native and native.active then
        lockedUnits[region], pendingSounds[region] = true, true
        native.unresolvedRosterClasses = native.unresolvedRosterClasses or {}
        native.unresolvedRosterClasses[unit] = true
      end
    end
    -- ForeverAuras: hidden displays skip this too (see the event dispatch).
    if trigger and (trigger.ignoreDead or trigger.ignoreDisconnected or trigger.ignoreInvisible) and region:IsShown() then
      -- ForeverAuras: a grid member draws in the grid's container, not its own.
      if native.gridMember and Display.RefreshGridStatus then
        if everyUnit then
          for _, instance in ipairs(native.instances) do if instance.boundUnit then Display.RefreshGridStatus(region, instance.boundUnit) end end
        else
          Display.RefreshGridStatus(region, unit)
        end
      end
      local single = #native.instances == 1
      local checkSlots = true
      if not everyUnit and not single and groupModes[trigger.unit] and not native.statusMayHaveNameplates then
        if nameplateEvent == nil then
          nameplateEvent = not issecretvalue(unit) and unit:find("^nameplate%d+$") ~= nil
        end
        checkSlots = not nameplateEvent
      end
      if checkSlots then
        local first, last = 1, #native.instances
        if not everyUnit and not single and (trigger.unit == "nameplate"
          or groupModes[trigger.unit] and not native.statusMayHaveNameplates) and not issecretvalue(unit) then
          -- Slots can be filtered, duplicated or retained across a refused rebind.
          -- Index their actual bound tokens and keep the full walk for duplicates.
          if native.statusIndexedCount ~= last then
            local slots = native.statusSlots or {}
            wipe(slots)
            native.statusSlotsBlocked = nil
            for index, instance in ipairs(native.instances) do
              local token = instance.boundUnit
              if issecretvalue(token) then
                -- Nameplate displays normally have plate tokens. A refused
                -- token, however, rules out this index until the next bind.
                native.statusMayHaveNameplates, native.statusSlotsBlocked = true, true
                break
              end
              if token then slots[token] = slots[token] and 0 or index end
            end
            native.statusSlots, native.statusIndexedCount = slots, last
          end
          if not native.statusSlotsBlocked then
            local index = native.statusSlots[unit]
            if index == nil then last = 0
            elseif index ~= 0 then
              local slot = native.instances[index]
              if trigger.unit == "nameplate" and (not slot or issecretvalue(slot.boundUnit) or slot.boundUnit ~= unit) then
                native.statusIndexedCount = nil
              else
                first, last = index, index
              end
            end
          end
        end
        for index = first, last do
          local instance = native.instances[index]
          if not instance then break end
          local bound = instance.visible and instance.boundUnit
          if bound and (everyUnit or bound == unit or (single and Private.ExecEnv.UnitIsUnit(bound, unit))) then
            local ignored, confirmed = UnitIgnored(trigger, bound)
            -- An unavailable answer is not evidence of a resurrection.
            local missing = instance.single and instance.single.missing
            if (ignored or nil) ~= instance.statusHidden
              and (confirmed or ignored or not (missing and missing.statusInstance == instance)) then
              -- The comparison and update are consecutive on this same slot.
              -- Repeat a refused read before deciding what alpha to apply.
              ApplyUnitStatus(instance, trigger, ignored, confirmed)
              Display.RefreshSingleStatus(instance)
              if native.screenMemberMode then
                instance.screenPresent = (not instance.statusHidden and not instance.retainedMuted and not instance.previewMuted) or nil
                native.screenStatusLayout = true
              end
              -- The unit-frame glow follows Ignore Dead / Ignore Disconnected too.
              SyncGlowStatus(region, instance)
            end
          end
        end
        if native.screenStatusLayout then
          native.screenStatusLayout = nil
          if not Display.LayoutMemberDebuffs(region) then native.screenLayoutOwed, lockedUnits[region] = true, true end
        end
      end
    end
  end
end)

-- Displays waiting for restrictions to end are rebuilt a few per frame, so
-- the end of combat does not rebuild every display in one frame.
-- The budget covers only the Lua side; each rebuild also costs the client
-- drawing time afterwards, so it is kept small (FRAME_BUDGET).
draining = false
-- ForeverAuras: Modern Aura Groups whose Grid must be built or rebuilt once
-- restrictions allow it (SecretAuraGrid.lua, RebuildGrid), by id. Drained by
-- DrainPending with the displays, under the same frame budget, one group per
-- job and each job on its own error boundary; a request is taken from the
-- set only when its job runs, and the group's data is looked up then, so a
-- group deleted, replaced or turned back into a row meanwhile is not rebuilt
-- from stale data. Started by the restriction-end handler (combat end, or
-- aura restrictions ending on their own), never inside the event itself.
local gridPending = {}
-- ForeverAuras: true while DrainPending applies its batch (see ApplyDisplay).
drainingNow = false
DrainPending = function()
  buildTrace.dueSince = nil   -- (dev.12) a pass is running: nothing is overdue (a direct entry too)
  buildTrace.passes = buildTrace.passes + 1
  buildTrace.at = GetTime()
  buildTrace.lastStep = "entered pass"
  -- Before login completes, the login callback starts the drain.
  if not WeakAuras.IsLoginFinished() then
    buildTrace.lastStep = "waiting for login"
    draining = false
    return
  end
  -- ForeverAuras (combat-reload probe): under restrictions (a reload in
  -- combat) only a display that already has buttons waits, as Apply itself
  -- decides; a first build goes ahead, its buttons styled in the client's
  -- initializeFrame call before they are restricted (Create). A build that
  -- still fails is queued again (DrainInstanceQueues) and waits.
  local restricted = Restricted()
  local started = debugprofilestop()
  -- The frame's shared budget (FrameBudgetLeft): none left, the next frame.
  local budget = FrameBudgetLeft()
  if budget <= 0 then
    buildTrace.budgetYields = buildTrace.budgetYields + 1
    buildTrace.short = true
    ScheduleBuildPass()
    return
  end
  -- Modern Aura Groups re-anchor once per group after this batch, not once
  -- per rebuilt display (the same batching a load scan uses).
  if Display.BeginFlowLoad then Display.BeginFlowLoad() end
  -- ForeverAuras: builds applied from here are not queued again (ApplyDisplay).
  drainingNow = true
  -- ForeverAuras (dev.70): under restrictions a chained member is built only
  -- after the NEXT chained member of its row is whole (every record made):
  -- a member's frames all hang from the previous member's end, which the
  -- client guards once that member's records are bound, so the row is built
  -- from its last member back to its first (ChainOrderWaits). A member
  -- waited for too long (a build that never completes) is built anyway and
  -- takes the ordinary refusal path.
  local function ChainOrderWaits(region, data)
    -- Use the existing drain for a brief out-of-combat transition. Never
    -- keep a fresh row waiting for the end of a fight or block other work.
    if data.parent and data.regionType=="icon" and not (region.faGroupClones and region.faGroupClones.data)
      and InCombatLockdown and not InCombatLockdown()
      and (restricted or WeakAuras.InLoadingScreen and WeakAuras.InLoadingScreen()) then
      local untilTime=region.faTrackerSettleUntil
      if untilTime==nil and Display.SharedCloneLayout then
        local trigger=Display.GetSavedTrigger(data)
        if trigger and trigger.showClones and trigger.unit=="group" and trigger.debuffType=="HELPFUL"
          and Display.SharedCloneLayout(Display.FlowGroup(data)) then
          untilTime=GetTime()+0.25
          region.faTrackerSettleUntil=untilTime
        end
      end
      if untilTime and GetTime()<untilTime then return true end
    end
    region.faTrackerSettleUntil=nil
    if not (restricted and Display.ChainOrderBlocker) then return false end
    -- (dev.72, Astra's dev.70 review) counted off the display's native state: a
    -- fresh combat load has none yet, and the order must hold there most of all;
    -- the count is per queued request (cleared when the wait ends)
    local waited = (chainOrderWaits[region] or 0)
    if waited >= 180 then chainOrderWaits[region] = nil; return false end
    local ok, blocker = pcall(Display.ChainOrderBlocker, region, data, pending)
    if not ok then
      -- A restricted row can refuse a read on its next member. Keep this
      -- request for the unrestricted pass and let the other rows finish.
      chainOrderWaits[region] = nil
      if pending[region] == data then
        pending[region] = nil
        if WeakAuras.GetData(data.id) == data and Private.regions[data.id] and Private.regions[data.id].region == region then
          retryAfterRestrictions[region] = data
        end
      end
      pcall(geterrorhandler(), blocker)
      return true
    end
    if blocker then
      chainOrderWaits[region] = waited + 1
      if waited == 0 then CombatBuildReport(("%s waits for %s (built from the row's last member back)"):format(tostring(data.id), tostring(blocker))) end
      return true
    end
    if Display.FlowChain and Display.FlowChain(data) then CombatBuildReport(("%s builds now (no member after it is queued, no chained one incomplete; waited %d frame(s))"):format(tostring(data.id), waited)) end
    chainOrderWaits[region] = nil
    return false
  end
  -- ForeverAuras (dev.74, Astra's dev.72 review): the queue is walked from
  -- where the last frame's walk stopped, not from its head: when the waiting
  -- members at the head use up the frame's budget on their order scans, the
  -- ready ones behind them are still reached on the next frames (a snapshot
  -- of the queue; every entry is checked against the live queue and the
  -- current data before it is built, as before).
  local queue, count = {}, 0
  -- Right after a login or a loading screen the displays for one unit go first.
  -- They are quick, and most of the player's own icons are among them. One for
  -- the whole group makes a list for every member at once.
  local quickFirst, group = not restricted and Display.BuildsSettle(), nil
  for region, data in pairs(pending) do
    buildTrace.region = region -- which display is set aside, if an error comes
    local trigger = quickFirst and Display.GetSavedTrigger(data)
    if trigger and groupModes[trigger.unit] then
      group = group or {}
      group[#group + 1] = region
    else
      count = count + 1
      queue[count] = region
    end
  end
  for _, region in ipairs(group or {}) do count = count + 1; queue[count] = region end
  -- (dev.79, Astra's dev.77 review: the cursor advanced inside the walk AND
  -- indexed by the step, a stride of two that starved every other entry)
  buildTrace.lastStep = "walking displays"
  local base, visited = quickFirst and 0 or drainCursor, 0
  buildTrace.short = false
  for step = 1, count do
    local region = queue[((base + step - 1) % count) + 1]
    local data = pending[region]
    visited = step
    buildTrace.region, buildTrace.data = region, data
    if data then
      local existing = region.blizzardAuraDisplay
      -- (dev.72) the order scans are charged to the budget as the builds are;
      -- an entry the budget stops before its scan is the next frame's first
      -- (one is looked at in every pass, however long the queue is)
      if step > 1 and debugprofilestop() - started > budget then visited = step - 1; buildTrace.short = true; break end
      visited = step
      if not (restricted and (not ProbeEligible(data) or (existing and #existing.instances > 0))) and not ChainOrderWaits(region, data) then
        pending[region] = nil
        if WeakAuras.GetData(data.id) == data and Private.regions[data.id] and Private.regions[data.id].region == region then
          buildTrace.applies = buildTrace.applies + 1
          buildTrace.lastApplyAt = buildTrace.at
          xpcall(Display.Apply, geterrorhandler(), region, data)
          if debugprofilestop() - started > budget then buildTrace.short = step < count; break end
        end
      end
    end
  end
  drainCursor = count > 0 and ((base + visited) % count) or 0
  buildTrace.region, buildTrace.data = nil, nil
  -- ForeverAuras: the groups' re-chains run here, so they are charged to the
  -- frame's budget with the builds (rc.50 review: charged before them, the
  -- reserve drain could start more work in a frame already past its budget).
  buildTrace.lastStep = "finishing row layout"
  drainingNow = false -- goes together with the hold on the rows, see below
  if Display.EndFlowLoad then Display.EndFlowLoad() end
  buildTrace.lastStep = "checking remaining work"
  -- ForeverAuras: Grid rebuilds set aside under restrictions, one group per
  -- job within the same budget (dev.4 review: they ran all at once inside
  -- the combat-end event, and one error there lost the rest). After the
  -- displays' batch is closed, so each job's rechain runs and is measured
  -- here, not merely queued for the batch flush (dev.5 review).
  -- While an outer hold is open (the editor's batched pick, OptionsFrame),
  -- a rechain would only join that batch and be flushed with every other
  -- one at once, outside this measured sequence: the requests wait for the
  -- hold to end, which restarts the drain (SecretAuraFlow.lua, EndFlowLoad).
  local held = Display.FlowLoadHeld and Display.FlowLoadHeld()
  if not restricted and not held then
    for id in pairs(gridPending) do
      if debugprofilestop() - started > budget then break end
      gridPending[id] = nil
      local data = WeakAuras.GetData(id)
      if data and Display.FlowGrid(data) and Private.regions[id] then
        xpcall(Display.RechainFlow, geterrorhandler(), data)
      end
    end
  end
  FrameBudgetSpend(debugprofilestop() - started)
  local profile = Private.loadProfile
  if profile and profile.done and not profile.deferredDone then
    profile.deferred = (profile.deferred or 0) + debugprofilestop() - started
    if profile.deferredAt ~= GetTime() then profile.deferredFrames, profile.deferredAt = (profile.deferredFrames or 0) + 1, GetTime() end
    -- From the end of the login, so that the wait before the first one counts.
    if not next(pending) then profile.deferredDone, profile.deferredTook = true, (debugprofilestop() - profile.loginStart) - profile.loginWall end
  end
  -- Only waiting displays left under restrictions: the restriction-end
  -- handler restarts the drain, rather than polling every frame.
  local again = false
  for region, data in pairs(pending) do
    local existing = region.blizzardAuraDisplay
    if not (restricted and (not ProbeEligible(data) or (existing and #existing.instances > 0))) then again = true; break end
  end
  if not restricted and not held and next(gridPending) then again = true end
  if again then
    ScheduleBuildPass()
  else
    draining = false
    buildTrace.lastStep = "pass ended without another timer"
  end
end
-- An error ended a pass half way. With its marks left on, nothing would be built
-- any more and no row laid out until the next /reload.
DrainPending = Private.Guarded(DrainPending, function()
  local region, data = buildTrace.region, buildTrace.data
  buildTrace.region, buildTrace.data = nil, nil
  if drainingNow then
    drainingNow = false
    if Display.EndFlowLoad then xpcall(Display.EndFlowLoad, geterrorhandler()) end
  end
  if region then
    -- This one would fail in every pass. It waits for the end of the next
    -- restrictions, as a refused build does, and the ones behind it go on.
    retryAfterRestrictions[region], pending[region] = pending[region] or data, nil
    ScheduleBuildPass()
  else
    -- Not the fault of one display. The queue is overdue in a second (Idle), so
    -- the next build or event tries again, and not every frame.
    buildTrace.dueSince = GetTime()
  end
end)
-- ForeverAuras: called when an outer flow hold ends (EndFlowLoad): Grid
-- rebuilds that waited for it are drained from the next frame on.
function Display.ResumeGridDrain()
  if Display.WakeHeldCentreFlow then Display.WakeHeldCentreFlow() end
  if next(gridPending) and WeakAuras.IsLoginFinished() and not Restricted() and buildTrace.Idle() then
    draining = true
    ScheduleBuildPass()
  end
end

-- ForeverAuras: asks for a group's Grid to be rebuilt by the paced drain once
-- restrictions allow it (SecretAuraGrid.lua). Out of restrictions the drain
-- starts on the next frame; under them, the restriction-end handler starts it.
function Display.QueueGridRebuild(id)
  if not id then return end
  gridPending[id] = true
  if WeakAuras.IsLoginFinished() and not Restricted() and buildTrace.Idle() then
    draining = true
    ScheduleBuildPass()
  end
end
-- Drops a group's queued Grid rebuild (the group was deleted or turned into a row).
function Display.CancelGridRebuild(id)
  if id then gridPending[id] = nil end
end

-- Only ordinary icon lists qualify for the one-time automatic rebind.
-- The caller separately verifies membership, ownership, binding and restrictions.
function Display.PlainCentreRefreshEligible(data, trigger, native)
  local settings = data and data.blizzardAuraDisplay
  if not (settings and data.regionType == "icon" and trigger and native)
    or trigger.secretShowOn == "showAlways" or Display.IsSingle(trigger, data) or Display.FlashSeconds(data) > 0
    or Display.AuraAnimation(data, "start") ~= "none"
    or Display.AuraAnimation(data, "main") ~= "none" then
    return false
  end
  -- Conditions can switch on a hidden glow or add a native pulse. A refresh
  -- should not restart the effect whichever branch currently owns the button.
  if (data.conditions and next(data.conditions)) or settings.glow or settings.unitGlow
    or (native.soundIDs and next(native.soundIDs)) then
    return false
  end
  local actions = data.actions
  if actions and ((actions.start and actions.start.do_sound)
    or (actions.finish and actions.finish.do_sound)
    or (actions.stack and actions.stack.do_sound)) then
    return false
  end
  -- Older exports migrate these settings into start/finish sound actions.
  if not settings.actionSounds and settings.soundMode and settings.soundMode ~= "none" then
    return false
  end
  local hasBorder = false
  if data.subRegions then
    for _, element in ipairs(data.subRegions) do
      if element.type == "subglow" and element.glow then return false end
      if not hasBorder and element.type == "subborder" and element.border_visible ~= false
        and (element.border_alpha or 1) > 0
        and (not element.border_color or (element.border_color[4] or 1) > 0)
        and SharedMedia:Fetch("border", element.border_edge or "Square Full White") then
        hasBorder = true
      end
    end
  end
  return hasBorder
end

-- Held buffs can acquire a borderless button during the first centred layout.
-- Rebind each eligible main container once, after its initial native dispatch.
do
  local worker = CreateFrame("Frame")
  local jobs, owners, first, last, parked
  local inWorld, epoch, tick = false, 0, 0
  local checkAt, quietUntil, buildWaitUntil
  local spacing, settle = 0.05, 0.5

  local function Stop()
    worker:Hide()
    worker:UnregisterAllEvents()
    worker:SetScript("OnUpdate", nil)
    worker:SetScript("OnEvent", nil)
    Display.heldCentreAtLogin = nil
    Display.WakeHeldCentreBuild, Display.CancelHeldCentreBuild, Display.WakeHeldCentreFlow = nil, nil, nil
    Display.CancelHeldCentrePass = nil
    jobs, owners = nil, nil
  end

  local function Wake()
    if not (jobs and first <= last and inWorld) or Restricted() then worker:Hide(); return end
    if worker:IsShown() then return end
    local now = GetTime()
    epoch = epoch + 1
    checkAt, quietUntil, buildWaitUntil = now, now + settle, now + 15
    worker:Show()
  end

  local function CentreGroup(data)
    if not data or data.regionType ~= "icon" then return end
    local group = Display.FlowGroup(data)
    if group and Display.FlowGroupOwned(group) and not Display.FlowGrid(group)
        and group.blizzardFlowFrames ~= "UNITFRAME" and group.blizzardFlowFrames ~= "NAMEPLATE"
        and (group.blizzardFlowGrowth == "CENTER_HORIZONTAL" or group.blizzardFlowGrowth == "CENTER_VERTICAL") then
      return group
    end
  end

  local function Visit(job, now)
    local region, data = job.region, job.data
    local entry = Private.regions[data.id]
    if not owners[region] or not entry or entry.region ~= region or Private.loaded[data.id] ~= true
        or WeakAuras.GetData(data.id) ~= data or CentreGroup(data) ~= job.group then return end
    local native = region.blizzardAuraDisplay
    local trigger = Display.GetSavedTrigger(data)
    if not trigger or trigger.unit ~= "player" or trigger.debuffType ~= "HELPFUL"
        or Display.ShowOn(trigger) ~= "showOnActive" then return end
    if pending[region] or retryAfterRestrictions[region] or chainDeferredRetry[region]
        or (native and (native.applying or native.instanceQueue)) then
      job.main = nil
      if now >= buildWaitUntil then return "build" end
      return true
    end
    if not native or not native.active or native.data ~= data or native.appliedTrigger ~= trigger
        or not Display.PlainCentreRefreshEligible(data, trigger, native)
        or not native.instances or #native.instances ~= 1 then return end
    local flow, instance = native.flow, native.instances[1]
    if not (instance.independent or instance.chained) then return end
    local main, shadow = instance.container, instance.flowShadow
    local chain = flow and flow.shadowChain
    -- Check the public display region, never the assigned native button.
    local ok, visible = pcall(region.IsVisible, region)
    if not (ok and not issecretvalue(visible) and visible and flow and flow.startPlaced and (flow.shadowKind == "list" or
        (flow.shadowKind == "chain" and chain and not chain.scaffold and chain.flow and chain.flow.chainEndReady))
        and instance.applied and instance.visible and not instance.previewMuted and not instance.retainedMuted
        and instance.boundUnit == "player" and main and main.faEnabled == true and main.faRole == "main"
        and main.faOwnerId == data.id and instance.flowShadowActive and shadow and shadow.faEnabled == true
        and instance.flowShadowUnit == "player" and not Display.Locked(main)) then
      job.main = nil
      return now < buildWaitUntil
    end

    -- Native refresh requests can coalesce. Give unchanged, live bindings
    -- separate rendered-frame opportunities before requesting a second pass.
    if job.epoch ~= epoch or job.main ~= main or job.shadow ~= shadow or job.start ~= flow.start then
      if job.epoch == epoch and job.observed and now >= buildWaitUntil then return end
      job.epoch, job.main, job.shadow, job.start = epoch, main, shadow, flow.start
      job.readyAt, job.readyTick, job.observed = now + settle, tick + 2, true
      return true
    end
    if now < job.readyAt or tick < job.readyTick then return true end
    local accepted = Display.RequestBoundAuraRefresh(main, instance.boundUnit, "player", instance.visible, true)
    if accepted == 0 and not job.retried then
      job.retried, job.readyAt = true, now + settle
      return true
    end
  end

  local function Step()
    tick = tick + 1
    local now = GetTime()
    if now < checkAt then return end
    if Restricted() then worker:Hide(); return end
    if editorRetaining or WeakAuras.IsOptionsOpen() then Stop(); return end
    checkAt = now + spacing
    if Display.FlowLoadHeld() then
      -- EndFlowLoad calls ResumeGridDrain when the outer batch closes.
      worker:Hide()
      return
    end
    -- Allow slow unrelated construction to finish, but a stalled unrelated
    -- build cannot indefinitely hold a finished, independently bound row.
    if now < buildWaitUntil and (next(pending) or next(instanceQueues)) then
      quietUntil = now + settle
      return
    end
    if now < quietUntil then return end

    local job = jobs[first]
    jobs[first], first = nil, first + 1
    local firstObservation = job.epoch ~= epoch
    local ok, again = xpcall(Visit, geterrorhandler(), job, now)
    if not owners then return end
    if not owners[job.region] then again = nil end
    if ok and again == "build" then
      job.parked, parked = true, parked + 1
    elseif ok and again then
      last = last + 1
      jobs[last] = job
      -- Initial readiness observations need no extra native work. Examine at
      -- most one member per rendered frame, while spacing native requests.
      if firstObservation and job.epoch == epoch then checkAt = now end
    else
      owners[job.region] = nil
    end
    if first > last then
      if parked == 0 then Stop() else worker:Hide() end
    end
  end

  worker:Hide()
  worker:RegisterEvent("PLAYER_ENTERING_WORLD")
  worker:RegisterEvent("PLAYER_LEAVING_WORLD")
  worker:SetScript("OnEvent", function(_, event)
    if event == "PLAYER_ENTERING_WORLD" then inWorld = true
    elseif event == "PLAYER_LEAVING_WORLD" then inWorld = false end
    Wake()
  end)

  function Display.StartHeldCentreRefresh()
    Display.StartHeldCentreRefresh = nil
    if editorRetaining or WeakAuras.IsOptionsOpen() then Stop(); return end
    jobs, owners, first, last, parked = {}, {}, 1, 0, 0
    local function Include(region, data)
      if owners[region] or not data or Private.loaded[data.id] ~= true then return end
      local group = CentreGroup(data)
      if not group then return end
      local trigger = Display.GetSavedTrigger(data)
      if not (trigger and trigger.unit == "player" and trigger.debuffType == "HELPFUL"
          and Display.ShowOn(trigger) == "showOnActive") then return end
      last = last + 1
      jobs[last] = {region = region, data = data, group = group}
      owners[region] = jobs[last]
    end
    for region, data in pairs(pending) do Include(region, data) end
    for region, data in pairs(retryAfterRestrictions) do Include(region, data) end
    for region in pairs(activeRegions) do
      local native = region.blizzardAuraDisplay
      if native then Include(region, native.data) end
    end
    if last == 0 then Stop(); return end
    Display.heldCentreAtLogin = owners
    Display.CancelHeldCentrePass = Stop
    Display.WakeHeldCentreFlow = Wake
    function Display.WakeHeldCentreBuild(region)
      local job = owners[region]
      if job and job.parked then
        job.parked, job.epoch = nil, nil
        parked, last = parked - 1, last + 1
        jobs[last] = job
        Wake()
      end
    end
    function Display.CancelHeldCentreBuild(region)
      local job = owners[region]
      if not job then return end
      if job.parked then parked = parked - 1 end
      owners[region] = nil
      if first > last and parked == 0 then Stop() end
    end
    worker:RegisterEvent("PLAYER_REGEN_DISABLED")
    worker:RegisterEvent("PLAYER_REGEN_ENABLED")
    worker:RegisterEvent("ADDON_RESTRICTION_STATE_CHANGED")
    worker:SetScript("OnUpdate", Step)
    Wake()
  end
end

Private.callbacks:RegisterCallback("WEAKAURAS_LOGIN_COMPLETE", function()
  Display.SettleBuilds()
  -- With nothing to build now, a later build is not part of the login.
  local profile = Private.loadProfile
  if profile and profile.done and not next(pending) then profile.deferredDone = true end
  if next(pending) and buildTrace.Idle() then
    draining = true
    ScheduleBuildPass()
  end
  if Display.StartHeldCentreRefresh then Display.StartHeldCentreRefresh() end
end)

-- Native nameplate adds can arrive together. Keep removals synchronous and give
-- direct plate displays bounded slices of the new bindings on subsequent frames.
local plateAdds = {}
local QueuePlateAdd, AwaitingPlateBind
do
  local fullAdds, servingFull = {}, nil
  local head, tail
  local total, jobs, budget, scheduled = 0, 0, 0, false
  local FULL_PASS_REQUEST = "plates"

  local function Append(job)
    if tail then tail.following = job else head = job end
    tail = job
  end

  -- A released region can be reused with the very same native/data objects.
  -- Explicit cancellation prevents jobs crossing the release/activation boundary.
  function Display.CancelPlateAdds(region, token)
    local job = plateAdds[region]
    if not token then
      fullAdds[region] = nil
      if servingFull then servingFull[region] = nil end
    end
    if not job then return end
    if not token then
      total = total - job.count
      job.count, job.ready, job.arrivals = 0, nil, {}
    elseif job.arrivals[token] or (job.ready and job.ready[token]) then
      job.arrivals[token] = nil
      if job.ready then job.ready[token] = nil end
      job.count, total = job.count - 1, total - 1
    end
  end

  local function PlatePass(region, native, selection, mode)
    local owed
    if selection then
      -- Own this slice before selection or binding can fail. Existing restricted
      -- work remains the restriction-end drain's responsibility.
      owed = pendingTokens[region] or {}
      pendingTokens[region] = owed
      Display.refreshTokenSerial = Display.refreshTokenSerial + 1
      for token in pairs(selection) do owed[token] = Display.refreshTokenSerial end
    end
    if selection and mode == "nameplate" then
      local count, indices = 0, {}
      for token in pairs(selection) do
        local plate = C_NamePlate.GetNamePlateForUnit(token)
        if plate and not plate:IsForbidden() then
          count = count + 1
          if indices then
            local slot = type(token) == "string" and not issecretvalue(token)
              and tonumber(token:match("^nameplate([1-9]%d?)$"))
            if slot and slot <= UnitCount("nameplate") then indices[#indices+1] = slot else indices = nil end
          end
        else selection[token], owed[token] = nil, nil end
      end
      if not next(owed) then pendingTokens[region] = nil end
      if count == 0 then return end


      -- RefreshUnits retires owed entries as it completes, while the independent
      -- selection remains intact for relinking only those rows.
      if indices then table.sort(indices) end
      RefreshUnits(region, nil, selection, true, indices)
    else

      local before = lockedUnits[region]
      lockedUnits[region] = FULL_PASS_REQUEST
      RefreshUnits(region, nil, nil, true)
      if lockedUnits[region] == FULL_PASS_REQUEST then lockedUnits[region] = before end
    end
  end

  local function CurrentMode(region, native)
    if region:IsShown() then
      local trigger = Display.GetSavedTrigger(native.data)
      local mode = trigger and trigger.unit
      if Display.ModeUsesNameplates(native.data, mode) then return mode or true end
    end
  end

  local function Current(job)
    local region, native = job.region, job.native
    return activeRegions[region] and region.blizzardAuraDisplay == native and native.active and native.data == job.data
  end

  -- A faction event can overtake the paced ADD. Only an untouched, disabled
  -- slot may wait for that same queued bind, which tests current hostility.
  -- Live readers still change sides immediately. Keep pre-lockdown writes.
  function AwaitingPlateBind(region, token)
    local job = plateAdds[region]
    if not job or not (job.arrivals[token] or (job.ready and job.ready[token]))
      or not Current(job) or not InCombatLockdown() or editorRetaining or WeakAuras.IsOptionsOpen()
      or pending[region] or pendingTokens[region] or lockedUnits[region] or lockedHide[region] then return false end
    local native = job.native
    if native.applying or native.instanceQueue or native.recipientTextFields then return false end
    local index = tonumber(token:match("^nameplate([1-9]%d?)$"))
    local slot = index and index <= UnitCount("nameplate") and native.instances and native.instances[index]
    return slot and not issecretvalue(slot.boundUnit) and slot.boundUnit == token and slot.visible == false
      and not slot.frameAbandoned and not slot.retainedMuted and not slot.previewMuted
      and not slot.flowShadowActive and not slot.flowMeasureActive
      and not slot.recipientRetry and not slot.unitGlow and not slot.single
      and slot.container and not Locked(slot.container)
      and slot.container.faEnabled == false and slot.container.faPending == nil
  end

  local function Serve(job, selection)
    local region, native = job.region, job.native
    Private.StartProfileAura(region.id)
    local ok, mode = xpcall(CurrentMode, geterrorhandler(), region, native)
    if not ok then
      if selection then
        local owed = pendingTokens[region] or {}
        pendingTokens[region] = owed
        Display.refreshTokenSerial = Display.refreshTokenSerial + 1
        for token in pairs(selection) do owed[token] = Display.refreshTokenSerial end
      else lockedUnits[region] = true end
    elseif mode then
      if selection and mode ~= "nameplate" then Display.CancelPlateAdds(region) end
      ok = xpcall(PlatePass, geterrorhandler(), region, native, selection, mode)
      if not ok and lockedUnits[region] == FULL_PASS_REQUEST then lockedUnits[region] = true end
    else Display.CancelPlateAdds(region) end
    Private.StopProfileAura(region.id)
  end

  local function RunBatch()
    -- A player/target/etc. display anchored to a plate needs its original
    -- whole-display pass, once per arriving batch, on the original frame.
    local full = fullAdds
    fullAdds, servingFull = {}, full
    for region, job in pairs(full) do
      if Current(job) then Serve(job) end
    end

    -- Most pulls fit the minimum. Scale larger bursts toward five frames while
    -- bounding even a very large backlog. The budget persists until the burst ends.
    budget = math.max(budget, math.min(32, math.max(8, math.ceil(total / 5))))
    local left = budget
    local perJob = math.max(1, math.min(8, math.floor(budget / math.max(1, jobs))))
    while head and left > 0 do
      local job = head
      head, job.following = job.following, nil
      if not head then tail = nil end
      local region = job.region
      if job.count == 0 or not Current(job) then
        total = total - job.count
        plateAdds[region], jobs = nil, jobs - 1
      else
        -- Finish existing tokens before newly queued ones. Returning a display
        -- to the tail also lets other displays make progress under sustained churn.
        local slice, taken = {}, 0
        local limit = math.min(perJob, left, job.count)
        while taken < limit do
          if not job.ready or not next(job.ready) then
            job.ready, job.arrivals = job.arrivals, {}
          end
          local token = next(job.ready)
          job.ready[token], slice[token] = nil, true
          taken = taken + 1
        end
        job.count, total, left = job.count - taken, total - taken, left - taken
        if job.count > 0 then Append(job) else plateAdds[region], jobs = nil, jobs - 1 end
        Serve(job, slice)
      end
    end
  end

  local function FlushPlateAdds()
    Private.StartProfileSystem("aura (modern) - nameplate arrivals")
    Display.BeginFlowBatch()
    xpcall(RunBatch, geterrorhandler())
    servingFull = nil
    -- EndFlowBatch may run unrelated pending row work. A refusal there must
    -- not strand our timer flag, prevent a later arrival, or replay a spent batch.
    xpcall(Display.EndFlowBatch, geterrorhandler())
    Private.StopProfileSystem("aura (modern) - nameplate arrivals")
    if head or next(fullAdds) then C_Timer.After(0, FlushPlateAdds)
    else scheduled, budget = false, 0 end
  end

  function QueuePlateAdd(region, token)
    local native = region.blizzardAuraDisplay
    local job = plateAdds[region]
    local full = fullAdds[region]
    if full and not Current(full) then fullAdds[region], full = nil, nil end
    if full then return end
    if token == true then
      Display.CancelPlateAdds(region)
      fullAdds[region] = {region = region, native = native, data = native.data}
    else
      if not job then
        job = {region = region, count = 0, arrivals = {}, native = native, data = native.data}
        plateAdds[region], jobs = job, jobs + 1
        Append(job)
      elseif job.native ~= native or job.data ~= native.data then
        Display.CancelPlateAdds(region)
        job.native, job.data = native, native.data
      end
      if not job.arrivals[token] and not (job.ready and job.ready[token]) then
        job.arrivals[token] = true
        job.count, total = job.count + 1, total + 1
      end
    end
    if not scheduled then
      scheduled = true
      C_Timer.After(0, FlushPlateAdds)
    end
  end
end

-- Only a plain named member bar has one fixed screen slot per public roster
-- token. A name event can arrive before GROUP_ROSTER_UPDATE, even twice in
-- the same frame. Share reads across bars for this dispatch only.
do
  local function PublicGUID(token)
    local ok, value = pcall(UnitGUID, token)
    if ok and not issecretvalue(value) and type(value) == "string" and value ~= "" then return value end
  end

  local function MemberToken(raid, index)
    if raid then return WeakAuras.raidUnits[index] end
    return index == 1 and "player" or WeakAuras.partyUnits[index - 1]
  end

  local function ReadBarRoster(mode, unit, previous)
    if not UnitGUID or issecretvalue(unit) or type(unit) ~= "string" then return false end
    local inRaid = IsInRaid()
    if mode == "raid" and not inRaid then return false end
    local raid = mode == "raid" or (mode == "group" and inRaid) or false
    local size = raid and GetNumGroupMembers() or GetNumSubgroupMembers() + 1
    if size < 1 or size > (raid and 40 or 5) then return false end
    local current, slot = previous
    for i = 1, size do
      local token = MemberToken(raid, i)
      local guid = PublicGUID(token)
      if not guid then return false end
      -- A snapshot can still belong to another display. Copy its unchanged
      -- prefix only on the first difference. Never store this event's slot.
      if current == previous and (not previous or previous.raid ~= raid or #previous ~= size or previous[i] ~= guid) then
        current = { raid = raid }
        for j = 1, i - 1 do current[j] = previous[j] end
      end
      if current ~= previous then current[i] = guid end
      if token == unit then slot = i end
    end
    if current ~= previous then
      local slots = {}
      for i, guid in ipairs(current) do
        if slots[guid] then return false end
        slots[guid] = i
      end
      current.slots = slots
    end
    if not slot then
      -- A target, focus, player or other alias may be the member whose
      -- public name just arrived. Only skip an outside unit with proof.
      local guid = PublicGUID(unit)
      if not guid then return false end
      slot = current.slots[guid]
    end
    return current, slot
  end

  function Display.RefreshMemberBarName(region, trigger, unit, frames, reads)
    local native = region and region.blizzardAuraDisplay
    if not native or not native.active or native.groupResultOwned then return reads end
    local previous, fields = native.memberNameRoster, native.recipientTextFields
    if not fields or not fields.bar or trigger.useUnitNames or trigger.useUnitClass or trigger.useUnitRoles or trigger.ignoreSelf
      or trigger.ignoreDead or trigger.ignoreDisconnected or trigger.ignoreInvisible or Display.IncludesPets(trigger)
      or native.applying or native.instanceQueue or IsPreview() or not WeakAuras.raidUnits or not WeakAuras.partyUnits
      or pending[region] or pendingTokens[region] or lockedUnits[region] or lockedHide[region] then
      RefreshUnits(region, nil, nil, true, nil, frames)
      return reads
    end

    reads = reads or {}
    local mode, key = trigger.unit, trigger.unit .. "Slot"
    if reads[mode] == nil then reads[mode], reads[key] = ReadBarRoster(mode, unit, previous) end
    local current, slot = reads[mode], reads[key]
    if not current then
      -- No identity proof. Keep ordinary binding and exact-token labelling,
      -- even during a burst in which all GUIDs are withheld.
      RefreshUnits(region, nil, nil, true, nil, frames)
      return reads
    end
    local stable = previous and #current == #previous and #native.instances >= #current
    for i, instance in ipairs(native.instances) do
      local token = instance.boundUnit
      local wanted = i <= #current and MemberToken(current.raid, i) or nil
      local changed = not previous or current[i] ~= previous[i]
      if changed or token ~= wanted or (token and (not instance.visible or not instance.anchored
        or instance.retainedMuted or instance.previewMuted or instance.recipientRetry
        or instance.container.faEnabled ~= true or instance.container.faPending ~= nil)) then
        stable = false
      end
      -- RefreshDebuffRecipientEvent already handled the exact event token.
      -- Also repair another occupant and any alias before the lists refresh.
      if token and token ~= unit and not instance.recipientRetry and (changed or i == slot) then
        Display.RefreshDebuffRecipient(instance, fields, true)
      end
    end
    if not stable or lockedUnits[region] then
      RefreshUnits(region, nil, nil, true, nil, frames)
    elseif slot then
      RefreshUnits(region, nil, MemberToken(current.raid, slot), true, nil, frames, nil, slot)
    end
    if not lockedUnits[region] and not pendingTokens[region] and native.active then
      native.memberNameRoster = current
    end
    return reads
  end
end

local QueueRaidFrameRoster, FlushRaidFrameRoster
do
  local waiting

  local function RefreshMember(region, job, frames)
    local native = region.blizzardAuraDisplay
    if not activeRegions[region] or native ~= job.native or not native.active or native.data ~= job.data
      or not (region:IsShown() or region.faFrameBinding) or IsPreview() or (pending[region] and not Restricted()) then return end
    local trigger = Display.GetSavedTrigger(native.data)
    if trigger and groupModes[trigger.unit] and Display.FlowFrameMode(native.data) == "UNITFRAME" then
      RefreshUnits(region, nil, nil, true, nil, frames)
    end
  end

  function FlushRaidFrameRoster()
    if not waiting then return end
    local jobs, frames = waiting, {}
    waiting = nil
    Private.StartProfileSystem("aura (modern) - raid frame roster")
    Display.BeginFlowBatch()
    for region, job in pairs(jobs) do
      local ok = xpcall(RefreshMember, geterrorhandler(), region, job, frames)
      if not ok and job.repeated then
        -- A transient provider error used to get another try on the second event.
        frames = {}
        ok = xpcall(RefreshMember, geterrorhandler(), region, job, frames)
      end
      if not ok and activeRegions[region] and region.blizzardAuraDisplay == job.native and job.native.data == job.data then
        lockedUnits[region] = true
      end
    end
    xpcall(Display.EndFlowBatch, geterrorhandler(), frames)
    Private.StopProfileSystem("aura (modern) - raid frame roster")
  end

  function QueueRaidFrameRoster(region)
    local native = region.blizzardAuraDisplay
    -- A protected frame may move on the last event before combat locks it.
    -- Use that writable event immediately, as well as initial builds and repairs.
    if not InCombatLockdown() or not native.active or native.instanceQueue or native.applying or pending[region] or lockedUnits[region]
      or pendingTokens[region] or IsPreview() or Display.FlowFrameMode(native.data) ~= "UNITFRAME" then return false end
    -- Both events can describe one roster transition. Read the actual roles,
    -- units and frame assignments together after the event handlers finish.
    if not waiting then
      local jobs = {}
      waiting = jobs
      C_Timer.After(0, function() if waiting == jobs then FlushRaidFrameRoster() end end)
    end
    local job = waiting[region]
    if not job or job.native ~= native or job.data ~= native.data then
      waiting[region] = {native = native, data = native.data}
    else
      job.repeated = true
    end
    return true
  end
end

-- Only a completed, quiet binding can give up an outstanding request.
-- A refused visibility check must leave that slot owed.
local function QuietRetryBinding(frame, main)
  if not frame or Locked(frame) or frame.faPending ~= nil then return false end
  if main then return frame.faEnabled == false end
  local shown = frame:IsShown()
  return not issecretvalue(shown) and shown == false
end

-- Hidden displays can miss a roster shrink or party/raid conversion.
-- Match UnitTokens before any optional class, role, pet or name filters.
-- Only revisit bindings if the ordinary targeted retry left obsolete work.
local function RetireDepartedSlots(region, native, tokens, selection, through)
  if region.blizzardAuraDisplay ~= native or not native.active or native.applying
    or not native.instances or native.instanceQueue or native.groupResultOwned
    or pending[region] or lockedHide[region] or lockedUnits[region] or Restricted() then return end
  local trigger = Display.GetSavedTrigger(native.data)
  local mode = trigger and trigger.unit
  if not groupModes[mode] then return end
  local raid = IsInRaid()
  local raidCount = raid and GetNumGroupMembers() or 0
  local raidOnly = raid and mode == "group"
  local partyCount = not raidOnly and GetNumSubgroupMembers() or 0
  local departed
  for token, serial in pairs(tokens) do
    if serial <= through and selection[token] and type(token) == "string" and not issecretvalue(token) then
      local kind, index = token:match("^(%a+)([1-9]%d?)$")
      if ((kind == "raid" or kind == "raidpet") and tonumber(index) > raidCount)
        or ((kind == "party" or kind == "partypet") and tonumber(index) > partyCount)
        or (raidOnly and (token == "player" or token == "pet")) then
        departed = departed or {}
        departed[token] = serial
      end
    end
  end
  if not departed then return end
  -- One pass even if many members left. A live icon or glow vetoes removal.
  for _, inst in ipairs(native.instances) do
    local unit = inst.boundUnit
    if departed[unit] then
      local ok, quiet = pcall(QuietRetryBinding, inst.container, true)
      if not ok or not quiet or inst.visible ~= false then departed[unit] = nil end
    end
    local glow = inst.unitGlow
    if glow and departed[glow.boundUnit] then
      local bound = glow.boundUnit
      local ok, quiet = pcall(QuietRetryBinding, glow.container, false)
      if not ok or not quiet then departed[bound] = nil end
    end
  end
  -- A new owner or a newer refusal during the checks owns its own retry.
  if pendingTokens[region] ~= tokens or region.blizzardAuraDisplay ~= native then return end
  for token, serial in pairs(departed) do
    if tokens[token] == serial then tokens[token] = nil end
  end
  if not next(tokens) then pendingTokens[region] = nil end
end

-- ForeverAuras: what a fight left to do is done in the frames after it, not in the
-- one it ends in, which carries the game's own work and that of every other addon.
-- Each part runs once, however many events said that the fight is over. If the next
-- fight starts before that, what is left runs right then (AfterFightNow): until the
-- client locks the frames again, there is no later chance.
do
  local MS = 0.5 -- as long as these parts take less than this, the next one runs in the same frame
  local jobs, known, running, endedAt = {}, {}, false, nil
  local function Next(all)
    -- Never in the frame of the event itself.
    if all ~= true and endedAt == GetTime() then
      if jobs[1] then C_Timer.After(0, Next) end
      return
    end
    local started = debugprofilestop()
    Private.BeginWork()
    while jobs[1] do
      local job = jobs[1]
      local unit = job.units and table.remove(job.units)
      if unit then job.units[unit] = nil end
      if not job.units or not job.units[1] then
        table.remove(jobs, 1)
        known[job.name] = nil
      end
      running = true
      xpcall(job.work, geterrorhandler(), nil, unit and "UNIT_FLAGS" or "PLAYER_REGEN_ENABLED", unit)
      running = false
      if all ~= true and debugprofilestop() - started >= MS then break end
    end
    Private.EndWork()
    if jobs[1] then C_Timer.After(0, Next) end
  end
  -- true when the work is put off. It is then called like the handler of the event.
  function Display.AfterFight(name, event, state, work)
    if running or InCombatLockdown() or event ~= "PLAYER_REGEN_ENABLED"
      and (event ~= "ADDON_RESTRICTION_STATE_CHANGED" or state ~= 0) then return false end
    endedAt = GetTime()
    if known[name] then return true end
    known[name] = {name = name, work = work}
    jobs[#jobs + 1] = known[name]
    if #jobs == 1 then C_Timer.After(0, Next) end
    return true
  end
  -- The same for the flags of the group's members, which all change in the frame in
  -- which a fight ends or starts. They are asked for one after the other.
  -- alive: takes the members the game openly calls alive at that moment.
  function Display.AfterFightUnit(name, event, unit, work, alive)
    if running or event ~= "UNIT_FLAGS" or endedAt ~= GetTime() or issecretvalue(unit) or type(unit) ~= "string" then return false end
    -- A death can still be public on this event and unreadable on
    -- the timer. Process the normal handler now when death is confirmed.
    local ok, dead = pcall(UnitIsDeadOrGhost, unit)
    if ok and not issecretvalue(dead) and dead == true then return false end
    if alive then alive[unit] = ok and not issecretvalue(dead) and dead == false or nil end
    local job = known[name]
    if not job then
      job = {name = name, work = work, units = {}}
      known[name] = job
      jobs[#jobs + 1] = job
      if #jobs == 1 then C_Timer.After(0, Next) end
    end
    if not job.units[unit] then
      job.units[unit] = true
      job.units[#job.units + 1] = unit
    end
    return true
  end
  -- What still waits for one member, or for all of them, is done now.
  function Display.AfterFightUnitNow(name, unit)
    local job = known[name]
    if running or not job or not job.units or unit and not job.units[unit] then return end
    for i = #job.units, 1, -1 do
      local each = job.units[i]
      if not unit or each == unit then
        table.remove(job.units, i)
        job.units[each] = nil
        running = true
        xpcall(job.work, geterrorhandler(), nil, "UNIT_FLAGS", each)
        running = false
      end
    end
    if job.units[1] then return end
    known[name] = nil
    for i = #jobs, 1, -1 do if jobs[i] == job then table.remove(jobs, i) end end
  end
  -- A fight starts. The flags of the group's members change in that frame as well.
  function Display.AfterFightNow()
    if jobs[1] then Next(true) end
    endedAt = GetTime()
  end
end

local lastRosterRead
events:SetScript("OnEvent", function(_, event, unit, state)
  if Display.AfterFight and Display.AfterFight("lists", event, state, Display.OnListEvent) then return end
  if Display.AfterFightNow and (event == "PLAYER_REGEN_DISABLED"
    or event == "ADDON_RESTRICTION_STATE_CHANGED" and state ~= 0) then Display.AfterFightNow() end
  if event == "PLAYER_REGEN_DISABLED" then
    -- The long frames after a loading screen end with the first fight, however
    -- short it is and whether or not anything is built in it (FrameBudgetLeft).
    settle.frames = 0
    if settle.budget > settle.after then settle.budget = settle.at and settle.after or FRAME_BUDGET end
    return
  end
  if event == "GROUP_ROSTER_UPDATE" and Display.RosterChanged then Display.RosterChanged() end
  if Display.recipientNameDisplays then Display.RefreshDebuffRecipientEvent(event, unit) end
  if Display.NoteHiddenNames then Display.NoteHiddenNames(event, unit) end
  if event ~= "PLAYER_ROLES_ASSIGNED" then lastRosterRead = nil end
  -- Pending combat work gets the first writable opportunity even if another
  -- fight starts before the scheduled callback. Its timer expires harmlessly.
  if event == "PLAYER_REGEN_ENABLED" or (event == "ADDON_RESTRICTION_STATE_CHANGED" and not InCombatLockdown()) then
    FlushRaidFrameRoster()
  end
  if event == "UI_SCALE_CHANGED" or event == "DISPLAY_SIZE_CHANGED" then
    Display.permanentScaleEvent = (Display.permanentScaleEvent or 0) + 1
    local failed = Display.failedPermanentLists
    if type(failed) == "table" then
      Display.failedPermanentLists = nil
      for region, request in pairs(failed) do
        local native, data = region.blizzardAuraDisplay, request.data
        local entry = Private.regions[data.id]
        if native and native.editorApplyOwed and native.settingsEpoch == request.epoch
          and native.data == data and entry and entry.region == region and Private.loaded[data.id] == true
          and WeakAuras.GetData(data.id) == data and not pending[region] and not activeRegions[region] then
          pending[region] = data
          MarkRequest(region)
        end
      end
    end
    if Display.MemberReaderScaleChanged then Display.MemberReaderScaleChanged() end
    for region in pairs(activeRegions) do pending[region] = region.blizzardAuraDisplay.data; if MarkRequest then MarkRequest(region) end end
    if buildTrace.Idle() then
      draining = true
      DrainPending()
    end
    return
  end
  -- (1.4.8-dev.12) builds waiting on a pass that never arrived are started again here.
  if draining and (next(pending) or next(gridPending)) and buildTrace.Idle() then ScheduleBuildPass() end
  -- Only the target's, focus's and pet's targets are watched. (The pet was
  -- dropped here, so a Pet Target display kept the previous target's auras.)
  if event == "UNIT_TARGET" and unit ~= "target" and unit ~= "focus" and unit ~= "pet" then return end
  -- Modern Aura Groups re-anchor once after all their displays rebound units.
  Display.BeginFlowBatch()
  -- The roles event, a later name event or a frame provider can change the
  -- answer again, even before the next frame. Share only inside this dispatch.
  local unitFramesByToken
  if event == "GROUP_ROSTER_UPDATE" or event == "PLAYER_ROLES_ASSIGNED" or event == "UNIT_NAME_UPDATE" then
    unitFramesByToken = {}
  end
  local rosterRead
  if event == "GROUP_ROSTER_UPDATE" and UnitGUID then
    lastRosterRead = { at = GetTime(), combat = InCombatLockdown(), secret = C_Secrets and C_Secrets.ShouldAurasBeSecret(),
      completed = setmetatable({}, {__mode = "k"}) }
    rosterRead = { record = true, completed = lastRosterRead.completed, units = {} }
  elseif event == "PLAYER_ROLES_ASSIGNED" then
    if lastRosterRead and lastRosterRead.at == GetTime() and lastRosterRead.combat == InCombatLockdown()
      and lastRosterRead.secret == (C_Secrets and C_Secrets.ShouldAurasBeSecret()) then
      rosterRead = { completed = lastRosterRead.completed, units = {} }
    end
    lastRosterRead = nil
  end
  -- An empty mode set has no unit bindings or sound eligibility to update.
  -- Combat and restriction changes still service all deferred work below.
  local modes = unitEvents[event]
  if event == "NAME_PLATE_UNIT_ADDED" or event == "NAME_PLATE_UNIT_REMOVED" then
    InitPlateObservers()
    for region in pairs(plateObservers) do
      local native = region.blizzardAuraDisplay
      local data = native.data
      local trigger = Display.GetSavedTrigger(data)
      local mode = trigger and trigger.unit
      local tokens = mode == "nameplate" and event == "NAME_PLATE_UNIT_REMOVED" and pendingTokens[region]
      local serial = tokens and type(unit) == "string" and not issecretvalue(unit) and tokens[unit]
      -- A paused editor can keep this reader enabled even with the display
      -- hidden. End that binding before the same token can name a new unit.
      if mode == "nameplate" and event == "NAME_PLATE_UNIT_REMOVED" and (editorRetaining or not region:IsShown())
        and type(unit) == "string" and not issecretvalue(unit) then
        local index = tonumber(unit:match("^nameplate([1-9]%d?)$"))
        local instances = region.blizzardAuraDisplay.instances
        local instance = instances and index and instances[index]
        if instance and instance.retainedMuted and instance.boundUnit == unit then
          QuietRetained(instance)
        end
      end
      if Display.ModeUsesNameplates(data, mode) and region:IsShown() then
        if event == "NAME_PLATE_UNIT_ADDED" then
          -- Bind all additions at frame end. Plate anchors watching a different
          -- unit still require the whole display to be rebound.
          QueuePlateAdd(region, mode == "nameplate" and unit or true)
        else
          -- Remove the binding immediately, before this plate token can be reused.

          Private.StartProfileAura(region.id)
          if mode == "nameplate" then
            if Display.CancelPlateAdds then Display.CancelPlateAdds(region, unit) end
            RefreshUnits(region, unit, unit, true)
          else
            RefreshUnits(region, nil, nil, true)
          end
          Private.StopProfileAura(region.id)
        end
      end
      -- An absent slot in a stopped reserve cannot service a removed plate.
      -- Hidden displays also see removals. Keep pending builds and new arrivals.
      if serial and pendingTokens[region] == tokens and tokens[unit] == serial
        and region.blizzardAuraDisplay == native and ReserveStopped(native) and not native.instanceQueue then
        local slot = tonumber(unit:match("^nameplate([1-9]%d?)$"))
        if slot and slot <= UnitCount("nameplate") and native.instances and not native.instances[slot] then
          tokens[unit] = nil
          if not next(tokens) then pendingTokens[region] = nil end
        end
      end
      -- A display that watches eligibility can need new sounds even if its own
      -- unit is not a nameplate. A binding pass can also have hidden the region.
      if trigger and HasNativeSoundAction(data) and Display.UsesUnitEligibility(trigger) and region:IsShown() then SyncSounds(region) end
    end
  elseif not modes or next(modes) then
    local outsideGroupPlate, memberNameReads
    local worldRefresh = event == "PLAYER_ENTERING_WORLD" and {} or nil
    local plateName = event == "UNIT_NAME_UPDATE" and not issecretvalue(unit) and type(unit) == "string" and unit:match("^nameplate%d+$")
    local bindings = Display.FixedBindingObservers(event, unit)
    if plateName or bindings then InitPlateObservers() end
    for region in Display.UnitObserverPairs(bindings, (plateName and plateNameObservers) or activeRegions) do
      local data = region.blizzardAuraDisplay.data
      local trigger = Display.GetSavedTrigger(data)
      local mode = trigger and trigger.unit
      local classFrameName = event == "UNIT_NAME_UPDATE" and ClassFilteredGroupFrame(data, trigger)
      local skipUnrelatedPlate
      if plateName and not classFrameName and groupModes[mode] and (region:IsShown() or region.faFrameBinding) then
        -- Both public membership answers must exclude this plate, or its
        -- public token must be gone. A member/pet alias or unreadable result
        -- retains the ordinary rebind. This decision lives for one dispatch.
        if outsideGroupPlate == nil then
          local ok, outside = pcall(OutsideGroupNameplate, unit)
          outsideGroupPlate = ok and outside == true
        end
        skipUnrelatedPlate = outsideGroupPlate
      end
      -- ForeverAuras: a hidden display (unloaded, or prepared ahead of its
      -- first load, PrewarmRegions) does no unit work on events; its OnShow
      -- refreshes its units and sounds when it is shown again (rc.50 review:
      -- hidden target displays rebound on every target change).
      if skipUnrelatedPlate or not (region:IsShown() or region.faFrameBinding) then
        -- nothing
        if event == "PLAYER_TARGET_CHANGED" and mode == "target" and Display.BuildReporting and Display.BuildReporting() then CombatBuildReport(("%s: target changed, display hidden (no unit work)"):format(tostring(region.id))) end
      elseif event == "UNIT_FACTION" then
        -- A plate's side changed (PvP flag, mind control): re-check its hostility.
        if mode == "nameplate" then
          if type(unit) == "string" and not issecretvalue(unit) and unit:match("^nameplate%d+$") and Display.UsesHostility(trigger) then
            if AwaitingPlateBind(region, unit) then

            else
              RefreshUnits(region, nil, unit, true)
            end
          end
        elseif Display.UsesHostility(trigger) then
          -- A target, focus or specific unit changed side: its display re-checks the filter.
          RefreshUnits(region, nil, nil, true)
        end
      elseif pending[region] and not Restricted() then
        -- Rebuilt below; refreshing it first would be wasted.
        -- ForeverAuras 1.2.1 (Dan's stale target countdown, Astra's trace): said under /fa cells debug
        if event == "PLAYER_TARGET_CHANGED" and mode == "target" and Display.BuildReporting and Display.BuildReporting() then CombatBuildReport(("%s: target changed, a rebuild is pending (no refresh now)"):format(tostring(region.id))) end
      elseif classFrameName then
        if not plateName then Display.RefreshNamedGroupFrame(region, trigger, unit, unitFramesByToken) end
      elseif event == "UNIT_NAME_UPDATE" and groupModes[mode] and region.blizzardAuraDisplay
        and region.blizzardAuraDisplay.recipientTextFields
        and region.blizzardAuraDisplay.recipientTextFields.bar then
        memberNameReads = Display.RefreshMemberBarName(region, trigger, unit, unitFramesByToken, memberNameReads)
      elseif NeedsUnitRefresh(mode, event, unit, trigger) then
        if event == "PLAYER_TARGET_CHANGED" and mode == "target" and Display.BuildReporting and Display.BuildReporting() then CombatBuildReport(("%s: target changed, refreshing its units (restricted %s)"):format(tostring(region.id), tostring(Restricted()))) end
        if not ((event == "GROUP_ROSTER_UPDATE" or event == "PLAYER_ROLES_ASSIGNED")
          and groupModes[mode] and QueueRaidFrameRoster(region)) then
          RefreshUnits(region, nil, nil, true, nil, unitFramesByToken, rosterRead, nil, nil, worldRefresh)
        end
      end
      if skipUnrelatedPlate or (classFrameName and plateName) or not (region:IsShown() or region.faFrameBinding) then
        -- As above.
      elseif trigger and (event == "GROUP_ROSTER_UPDATE" or event == "PLAYER_ROLES_ASSIGNED"
        or (event == "UNIT_NAME_UPDATE" and (trigger.useUnitNames or trigger.useUnitClass))) and unitEvents.GROUP_ROSTER_UPDATE[mode] then
        SyncSounds(region)
      elseif trigger and Display.UsesUnitEligibility(trigger)
        and (event == "UNIT_FACTION" or NeedsUnitRefresh(mode, event, unit, trigger)) then
        -- A new target, focus, plate or side can change which units may sound.
        SyncSounds(region)
      end
    end
  end
  Display.EndFlowBatch(unitFramesByToken)
  if Restricted() then return end
  if event == "PLAYER_REGEN_ENABLED" or event == "ADDON_RESTRICTION_STATE_CHANGED" or event == "PLAYER_ENTERING_WORLD" then
    Display.RefreshPendingConditionAppearance(activeRegions)
    if type(Display.permanentBarRetries) == "table" then
      for region in pairs(Display.permanentBarRetries) do Display.RetryPermanentBars(region) end
    end
  end
  for region in pairs(pendingSounds) do SyncSounds(region) end
  -- (1.3.6-dev.1) the restriction-end drains, counted per region they visit










  -- ForeverAuras (1.4.6-dev.6, Astra's dev.5 review): a region's switch-off that throws used to
  -- end the whole drain with its request already taken out, so neither it nor the regions after
  -- it were visited again. Regions are listed first and each is served on its own: one that
  -- throws is owed again (QuietHidden kept its request) and its error goes to the error handler,
  -- the others are still served. A display that is live again owes nothing: its own refresh
  -- writes what it shows now.
  local hidden
  for region in pairs(lockedHide) do hidden = hidden or {}; hidden[#hidden + 1] = region end
  if hidden then
    for _, region in ipairs(hidden) do
      lockedHide[region] = nil
      if not xpcall(DrainHidden, geterrorhandler(), region) then lockedHide[region] = true end
    end
  end
  local exitFrames
  for region, reason in pairs(lockedUnits) do
    lockedUnits[region] = nil
    local retryNote = region.blizzardAuraDisplay and region.blizzardAuraDisplay.faUnitRetryNote
    if retryNote then region.blizzardAuraDisplay.faUnitRetryNote = nil end
    -- (1.3.6-dev.12) a full pass covers the region's owed tokens too (RefreshUnits drops them)
    if region.blizzardAuraDisplay and region.blizzardAuraDisplay.active then
      local repairs = type(reason) == "table" and reason or nil
      local native = region.blizzardAuraDisplay
      local placement = (reason == "placement" or repairs ~= nil) and not pendingTokens[region]
        and not pending[region] and not lockedHide[region] and not native.applying and not native.instanceQueue
      if placement and repairs then
        local ok, valid = pcall(Display.CanRepairFrameMembers, native, repairs)
        placement = ok and valid == true
      end






      if repairs then
        -- The provider may change again between validation and placement.
        -- Requeue a full retry on errors and let unrelated displays drain.
        local ok, frames = xpcall(Display.RefreshFramePlacement, geterrorhandler(), region, not placement, exitFrames, placement and repairs or nil)
        if ok then exitFrames = frames else lockedUnits[region] = true end
      else
        exitFrames = Display.RefreshFramePlacement(region, not placement, exitFrames, nil, placement)
      end
    else pendingTokens[region] = nil end
  end
  Display.FinishFramePlacement(exitFrames)
  -- ForeverAuras (1.3.6-dev.10/12, Astra's reviews): the tokens a region still
  -- owes are refreshed in ONE targeted pass per region (the set is handed to
  -- RefreshUnits), so the display-wide finishing work runs once however many
  -- plates changed. A token refused again is owed again by that pass; a
  -- token whose plate was removed and reassigned meanwhile is re-bound to its
  -- current plate and unit, exactly as the event would have. Regions are
  -- listed first: the pass may give back a region's entry while we walk.
  -- (Astra's dev.12 review) the set stays owned while the pass runs: the pass
  -- retires each token as its instance completes, so a pass that stops early
  -- leaves the failed token and the unvisited ones for the next drain.
  local owedRegions
  for region in pairs(pendingTokens) do owedRegions = owedRegions or {}; owedRegions[#owedRegions + 1] = region end
  if owedRegions then
    for _, region in ipairs(owedRegions) do
      local tokens = pendingTokens[region]
      if tokens then
        local native = region.blizzardAuraDisplay
        -- ForeverAuras (1.3.10-dev.3, the dev.2 review's layout case): the pass is handed a copy of
        -- the owed set for its row selection; it retires the owed set itself as each token completes,
        -- so handing that set left the relink with no rows to position.
        if native and native.active then
          local selection = {}
          for token in pairs(tokens) do selection[token] = true end
             -- (1.4.6-dev.9, capture only)
          local through = Display.refreshTokenSerial
          RefreshUnits(region, nil, selection, true)
          if pendingTokens[region] == tokens then
            RetireDepartedSlots(region, native, tokens, selection, through)
          end
        else pendingTokens[region] = nil end
      end
    end
  end
  -- ForeverAuras (Astra's overlay-reuse review, dev.4 follow-up): custom
  -- overlay retirements the client refused are tried again now, then the
  -- clones held out of the pool for them are pooled (AuraOverlay.lua,
  -- Private.PoolHeldClones in ForeverAuras.lua). Both sets are normally empty.
  if Private.RetryAuraOverlayRetirements then Private.RetryAuraOverlayRetirements() end
  -- ForeverAuras (Item Manager battleground report, 1.3.10-dev.2): overlay
  -- texture and border writes the client refused (AuraOverlay.lua).
  if Private.RetryAuraOverlayLooks then Private.RetryAuraOverlayLooks() end
  if Private.PoolHeldClones then Private.PoolHeldClones() end
  -- ForeverAuras (dev.95): retained containers that could not be quieted when the editor closed
  if Display.QuietRetainedLater then Display.QuietRetainedLater() end
  -- ForeverAuras (combat-reload probe): list alphas a build in combat
  -- could not set (SecretAuraSingle.lua, ApplyPendingListAlpha).
  if Display.ApplyPendingListAlpha then Display.ApplyPendingListAlpha() end
  -- ForeverAuras (combat-reload probe): a display whose aura slot buttons
  -- refused their layout during a build in combat (SecretAuraSingle.lua,
  -- SlotWrite) is applied again now that they can be reached; only the
  -- displays noted there are visited.
  for _, region in ipairs((Display.TakePendingRelayout and Display.TakePendingRelayout()) or {}) do
    local native = region.blizzardAuraDisplay
    -- ForeverAuras (dev.72): a display whose build was set aside (a retry
    -- waiting for its abandoned frames to be cleaned) is not queued by a
    -- relayout: the retry below rebuilds it, with the current settings, once
    -- those frames are released
    if native and native.data and activeRegions[region] and not pending[region] and not retryAfterRestrictions[region] and not abandonedFrames[region] then pending[region] = native.data; if MarkRequest then MarkRequest(region) end end
  end
  -- ForeverAuras (combat-reload probe): the builds set aside are tried
  -- again, as new, their leftover frames cleaned first.
  for region in pairs(abandonedFrames) do CleanAbandoned(region) end
  for region, data in pairs(retryAfterRestrictions) do
    if not abandonedFrames[region] then
      retryAfterRestrictions[region] = nil
      if WeakAuras.GetData(data.id) == data then pending[region] = data; if MarkRequest then MarkRequest(region) end end
    end
  end
  -- ForeverAuras (dev.70): chained displays built as one spot under the restrictions are built again, chained.
  for region, data in pairs(chainDeferredRetry) do
    chainDeferredRetry[region] = nil
    local current = WeakAuras.GetData(data.id)
    if current and Private.regions[data.id] and Private.regions[data.id].region == region and not pending[region] then
      pending[region] = current; if MarkRequest then MarkRequest(region) end
    end
  end
  -- ForeverAuras: drained from the next frame on, not inside this handler:
  -- the restriction-end event already carries the game's own work and the
  -- condition refresh above (seen in game: a 19 ms frame with the queued
  -- rebuilds applied here).
  if (next(pending) or next(gridPending)) and buildTrace.Idle() then
    draining = true
    ScheduleBuildPass()
  end
  if next(instanceQueues) and not instanceDraining then
    instanceDraining = true
    C_Timer.After(0, DrainInstanceQueues)
  end
end)

Display.OnListEvent = Private.ProfiledEvent("aura (modern) - events", events:GetScript("OnEvent"))
events:SetScript("OnEvent", Display.OnListEvent)
Display.OnStatusEvent = Private.ProfiledEvent("aura (modern) - status events", statusEvents:GetScript("OnEvent"))
statusEvents:SetScript("OnEvent", Display.OnStatusEvent)






































































-- ForeverAuras 1.2.5 (Astra's dev.8 review: bounded counts across combat and
-- death transitions, instead of frame polling or another heap scan): "/fa
-- modern" with no name prints the Modern displays' resource counts, the
-- builds made so far (fresh ones by reason, retired frames), the queues and
-- ledgers, and the same counts recorded at the last transitions (combat
-- start and end, death, resurrection), so growth across a series of fights
-- shows as rising numbers between entries. Enable history with /fa modernlog start.
Display.summaryCounts = {freshBuilds = {}}
local function CountKeys(t) local n = 0 for _ in pairs(t or {}) do n = n + 1 end return n end

function Display.DescribeBuildDispatch()
  local now = GetTime()
  local function Age(at)
    return at and ("%.1fs"):format(now - at) or "never"
  end
  local ok, restricted = pcall(Restricted)
  local status = "unknown"
  if ok and not issecretvalue(restricted) then status = tostring(not not restricted) end
  return ("attempted=%d posted=%d entered=%d passes=%d budgetYields=%d applies=%d lastApplyAge=%s lastStep=%s age=%s restricted=%s superseded=%d restarts=%d"):format(
    buildTrace.attempted, buildTrace.posted, buildTrace.entered, buildTrace.passes, buildTrace.budgetYields, buildTrace.applies,
    Age(buildTrace.lastApplyAt), buildTrace.lastStep, Age(buildTrace.at), status, buildTrace.superseded, buildTrace.restarts)
end

-- Only the named /fa modern report calls this. The queue keys are addon-owned
-- region identities. A matching name on an old frame does not own the current frame.
function Display.DescribeMissingBuild(region, data)
  local function Ownership(queue)
    if queue[region] then return queue[region] == data and "current" or "older settings" end
    for _, request in pairs(queue) do
      if request.id == data.id then return "other region" end
    end
    return "none"
  end
  local requested = ("pending=%s retry=%s deferred=%s requestStamp=%d restrictedOrderWaits=%d cleanup=%s"):format(
    Ownership(pending), Ownership(retryAfterRestrictions), Ownership(chainDeferredRetry),
    requestStamp[region] or 0, chainOrderWaits[region] or 0,
    tostring(abandonedFrames[region] ~= nil or abandonedGlowBindings[region] ~= nil))
  -- The drain flag can survive an error. It describes the addon's flag only.
  local drain = ("totalPending=%d drainFlag=%s insideDrainFlag=%s cursor=%d loginFinished=%s flowLoadHeld=%s"):format(
    CountKeys(pending), tostring(draining), tostring(drainingNow), drainCursor,
    tostring(WeakAuras.IsLoginFinished()), tostring(Display.FlowLoadHeld and Display.FlowLoadHeld() or false))
  return requested, drain
end
-- The counts are of the addon's own Lua structures (a subset: main instances and their addon-owned
-- button lists, the secondary containers each instance owns, the queues and ledgers); not native
-- record pools, not frames the client owns, and taken at the event, before paced repairs settle.
local function SummaryCounts()
  local c = Display.summaryCounts
  local regions, instances, buttons, visibleInstances, secondary, retained, abandoned, abandonedEntries = 0, 0, 0, 0, 0, 0, 0, 0
  local onHidden = 0
  for region in pairs(activeRegions) do
    regions = regions + 1
    local native = region.blizzardAuraDisplay
    for _, instance in ipairs(native and native.instances or {}) do
      instances = instances + 1
      buttons = buttons + #(instance.buttons or {})
      if instance.visible then
        visibleInstances = visibleInstances + 1
      elseif instance.container and instance.container.faEnabled ~= false then
        onHidden = onHidden + 1
      end
      -- the secondary containers an instance owns: the row shadow, the end measurement, the unit-frame
      -- glow's container, the Missing slot and the single display's Missing container
      if instance.flowShadow then secondary = secondary + 1 end
      if instance.flowMeasure then secondary = secondary + 1 end
      if instance.unitGlow and instance.unitGlow.container then secondary = secondary + 1 end
      if instance.missingSlot then secondary = secondary + 1 end
      if instance.single and instance.single.missing then secondary = secondary + 1 end
    end
  end
  for _ in pairs(retainedInstances) do retained = retained + 1 end
  for _, list in pairs(abandonedFrames) do abandonedEntries = abandonedEntries + 1; abandoned = abandoned + #list end
  -- (Astra's dev.1 review) the refused glow-binding owners inside every region's bucket, not the buckets
  local bindingRegions, bindingOwners = 0, 0
  for _, owners in pairs(abandonedGlowBindings) do bindingRegions = bindingRegions + 1; bindingOwners = bindingOwners + CountKeys(owners) end
  local fresh = 0
  for _, n in pairs(c.freshBuilds) do fresh = fresh + n end
  -- ForeverAuras (1.4.6-dev.2, measurement only): every aura container the addon made, by the
  -- last state it was given (on, off, never told), and the main containers left on for an
  -- instance that is not visible.
  local made, on, off, untold, refused = 0, 0, 0, 0, 0
  for container in pairs(Display.trackedContainers or {}) do
    made = made + 1
    if container.faEnabled == true then on = on + 1 elseif container.faEnabled == false then off = off + 1
    elseif container.faPending ~= nil then refused = refused + 1 else untold = untold + 1 end
  end
  return {
    containersMade = made, containersOn = on, containersOff = off, containersNeverTold = untold, containersLastWriteRefused = refused,
    mainNotOffWhileHidden = onHidden,
    regions = regions, instances = instances, buttons = buttons, visibleInstances = visibleInstances, secondaryContainers = secondary,
    containersSetUp = c.containersSetUp or 0, freshBuilds = fresh, retirementAttempts = c.retirementAttempts or 0,
    pending = CountKeys(pending), orderWaits = CountKeys(chainOrderWaits), retryAfterRestrictions = CountKeys(retryAfterRestrictions),
    deferredRetry = CountKeys(chainDeferredRetry), lockedUnits = CountKeys(lockedUnits), lockedHide = CountKeys(lockedHide),
    retained = retained, abandonedLedgers = abandonedEntries, abandonedFrames = abandoned,
    abandonedBindingRegions = bindingRegions, abandonedBindingOwners = bindingOwners,
    queues = CountKeys(instanceQueues), editorQueue = CountKeys(editorQueue), gridPending = CountKeys(gridPending), pendingSounds = CountKeys(pendingSounds),
    heapMB = collectgarbage("count") / 1024,
  }
end
local summaryOrder = {"regions", "instances", "buttons", "visibleInstances", "secondaryContainers", "containersSetUp",
  "containersMade", "containersOn", "containersOff", "containersNeverTold", "containersLastWriteRefused", "mainNotOffWhileHidden", "freshBuilds",
  "retirementAttempts", "pending", "orderWaits", "retryAfterRestrictions", "deferredRetry", "lockedUnits", "lockedHide", "retained",
  "abandonedLedgers", "abandonedFrames", "abandonedBindingRegions", "abandonedBindingOwners", "queues", "editorQueue", "gridPending", "pendingSounds"}
local summaryLog, SUMMARY_LOG_MAX = {}, 24
local function RecordSummary(label)
  local entry = SummaryCounts()
  entry.label, entry.at = label, GetTime()
  summaryLog[#summaryLog + 1] = entry
  while #summaryLog > SUMMARY_LOG_MAX do table.remove(summaryLog, 1) end
end
local summaryEvents = CreateFrame("Frame")
Private.frames["Modern Summary Events"] = summaryEvents
local recordingSummary = false
local summaryLabels = {PLAYER_REGEN_DISABLED = "+combat", PLAYER_REGEN_ENABLED = "-combat", PLAYER_DEAD = "dead", PLAYER_ALIVE = "alive", PLAYER_UNGHOST = "unghost"}
summaryEvents:SetScript("OnEvent", function(_, event) RecordSummary(summaryLabels[event] or event) end)
-- The census walks every active instance and every tracked native host.
-- Keep this diagnostic off the gameplay path unless explicitly requested.
function Display.ModernLog(command)
  if command == "start" then
    if not recordingSummary then
      for event in pairs(summaryLabels) do summaryEvents:RegisterEvent(event) end
      wipe(summaryLog)
      recordingSummary = true
    end
    WeakAuras.prettyPrint("Recording Modern transitions. Use /fa modernlog stop to finish.")
  elseif command == "stop" then
    summaryEvents:UnregisterAllEvents()
    recordingSummary = false
    WeakAuras.prettyPrint("Modern transition recording is off. Use /fa modern to see the results.")
  else
    WeakAuras.prettyPrint("Use /fa modernlog start or /fa modernlog stop.")
  end
end

function Display.PrintSummary()
  local now = SummaryCounts()
  local parts = {}
  for _, key in ipairs(summaryOrder) do parts[#parts + 1] = key .. " " .. tostring(now[key]) end
  WeakAuras.prettyPrint(("Modern displays now (heap %.0f MB; the addon's own structures, a subset, at this moment): %s"):format(now.heapMB, table.concat(parts, ", ")))
  print("  build dispatch", Display.DescribeBuildDispatch())
  local reasons = {}
  for why, n in pairs(Display.summaryCounts.freshBuilds) do reasons[#reasons + 1] = why .. " x" .. n end
  table.sort(reasons)
  if #reasons > 0 then print("  containers made new, by reason: " .. table.concat(reasons, "; ")) end
  if not recordingSummary then print("  Transition history is off. Use /fa modernlog start to record a new run.") end
  if #summaryLog == 0 then return end
  print(("  the last %d transitions (each line: what changed since the line before it; a number only when it changed):"):format(#summaryLog))
  local previous
  for _, entry in ipairs(summaryLog) do
    local changes = {}
    for _, key in ipairs(summaryOrder) do
      if previous and entry[key] ~= previous[key] then changes[#changes + 1] = ("%s %+d"):format(key, entry[key] - previous[key]) end
    end
    print(("    %s %.0fs ago, heap %.0f MB: %s"):format(entry.label, GetTime() - entry.at, entry.heapMB,
      previous and (#changes > 0 and table.concat(changes, ", ") or "no change") or "first"))
    previous = entry
  end
end

-- ForeverAuras 1.2.4 (Dan's session-long growth): the file's own tables are memory scan roots (/fa memscan), resolved to the CURRENT table only when the scan runs (Astra's dev.1 review: a saved reference would pin a table a reset has replaced)
Private.memoryRootAccessors = Private.memoryRootAccessors or {}
Private.memoryRootAccessors["BlizzardAuraDisplay: Display"] = function() return Display end
Private.memoryRootAccessors["BlizzardAuraDisplay: pending"] = function() return pending end
Private.memoryRootAccessors["BlizzardAuraDisplay: requestStamp"] = function() return requestStamp end
Private.memoryRootAccessors["BlizzardAuraDisplay: chainOrderWaits"] = function() return chainOrderWaits end
Private.memoryRootAccessors["BlizzardAuraDisplay: retryAfterRestrictions"] = function() return retryAfterRestrictions end
Private.memoryRootAccessors["BlizzardAuraDisplay: chainDeferredRetry"] = function() return chainDeferredRetry end
Private.memoryRootAccessors["BlizzardAuraDisplay: abandonedFrames"] = function() return abandonedFrames end
Private.memoryRootAccessors["BlizzardAuraDisplay: abandonedGlowBindings"] = function() return abandonedGlowBindings end
Private.memoryRootAccessors["BlizzardAuraDisplay: lockedHide"] = function() return lockedHide end
Private.memoryRootAccessors["BlizzardAuraDisplay: lockedUnits"] = function() return lockedUnits end
Private.memoryRootAccessors["BlizzardAuraDisplay: pendingSounds"] = function() return pendingSounds end
Private.memoryRootAccessors["BlizzardAuraDisplay: activeRegions"] = function() return activeRegions end
Private.memoryRootAccessors["BlizzardAuraDisplay: retainedInstances"] = function() return retainedInstances end
Private.memoryRootAccessors["BlizzardAuraDisplay: unitFrameGlowSizes"] = function() return unitFrameGlowSizes end
Private.memoryRootAccessors["BlizzardAuraDisplay: instanceQueues"] = function() return instanceQueues end
Private.memoryRootAccessors["BlizzardAuraDisplay: editorQueue"] = function() return editorQueue end
Private.memoryRootAccessors["BlizzardAuraDisplay: glowStatusPending"] = function() return glowStatusPending end
Private.memoryRootAccessors["BlizzardAuraDisplay: gridPending"] = function() return gridPending end
