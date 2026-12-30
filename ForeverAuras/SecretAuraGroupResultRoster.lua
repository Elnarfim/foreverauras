-- A whole-group Modern icon has one screen position. The ordinary Modern
-- renderer retains one separate position per unit for all existing displays.
if not WeakAuras.IsLibsOK() then return end
local _, Private = ...
local Display, L = Private.BlizzardAuraDisplay, WeakAuras.L
local CreateFrame, _, TimedHookScript, C_Timer = Private.TimedAPI("Modern group roster")
local live, stopped = {}, {}
local events, listening, healthEvents, roleEvents, markEvents, petEvents, combatLabelEvents, leaving
local shareLabelNames, multipleRows
local Subscriptions

function Display.GroupResultProblem(data, trigger)
  if not (trigger.unit == "group" or trigger.unit == "party" or trigger.unit == "raid") then
    return L["Choose Smart Group, Party or Raid for one group icon."]
  end
  local group = Display.FlowGroup(data)
  if data.regionType == "aurabar" then
    local parent = data.parent and (group or WeakAuras.GetData(data.parent))
    if (data.parent and (not parent or parent.regionType ~= "group"))
      or (parent and (parent.anchorFrameType == "UNITFRAME" or parent.anchorFrameType == "NAMEPLATE"))
      or (data.anchorFrameType and data.anchorFrameType ~= "SCREEN") then
      return L["Unit Count == 0 requires a screen bar outside Dynamic Groups."]
    end
    if Display.HasMemberBarLabel(data) or trigger.debuffType ~= "HELPFUL"
      or (trigger.secretShowOn and trigger.secretShowOn ~= "showOnActive")
      or trigger.showClones or trigger.useMatch_count or trigger.useMatchPerUnit_count
      or (trigger.useGroup_count and not Display.ZeroBarRule(trigger)) then
      return L["Unit Count == 0 requires a buff bar without member names, Auto-Clone or other count settings."]
    end
  elseif data.regionType ~= "icon" or trigger.debuffType ~= "HELPFUL" then
    return L["Group matching requires a buff icon."]
  end
  if Display.FrameAnchorType(data) ~= "SCREEN" or Display.InDynamicGroup(data)
    or (group and (Display.FlowGrid(group) or Display.MergesAcross(group))) then
    if data.regionType == "aurabar" then
      return L["Use a screen bar outside Dynamic Groups, Grid and shared sorting."]
    end
    return L["Anchor this icon to the screen or use a screen-based Modern row without shared sorting or Grid."]
  end
  local n = (Display.UsesSpellIDs(trigger) and #(trigger.auraspellids or {}) or 0)
    + (Display.UsesRankSpellIDs(trigger) and #(trigger.auraRankSpellIDs or {}) or 0)
  if n < 1 or Display.UsesSpellList(trigger) then
    return L["Select the spell IDs or rank families to track."]
  end
  local saved = Display.GetSavedTrigger(data) or trigger
  local bar = data.regionType == "aurabar"
  if trigger.secretGained or trigger.secretUseTotal or trigger.secretUseStacks or trigger.secretUseRem
    or Display.UsesApproximate(trigger) or Display.UsesExcludedSpellIDs(trigger)
    or (saved.processedAuraType and saved.processedAuraType ~= "any") then
    if bar then return L["Remove additional aura filters to use Unit Count == 0."] end
    return L["One group icon supports a spell selection and Blizzard aura filters. Remove any additional aura filters."]
  end
  for key in pairs(Display.RawCandidateFilters(data)) do
    if key ~= "includeSpellIDs" then
      if bar then return L["Remove additional aura filters to use Unit Count == 0."] end
      return L["One group icon supports a spell selection and Blizzard aura filters. Remove any additional aura filters."]
    end
  end
  if (data.conditions and next(data.conditions)) or (data.blizzardAuraDisplay and data.blizzardAuraDisplay.unitGlow) then
    if bar then return L["Remove conditions and unit-frame glows to use Unit Count == 0."] end
    return L["One group icon does not support conditions or unit-frame glows."]
  end
  for _,when in ipairs({"start", "finish", "stack"}) do
    local action = data.actions and data.actions[when]
    if action and (action.do_sound or action.do_message or action.do_custom or action.do_glow) then
      if bar then return L["Remove actions on buff changes to use Unit Count == 0."] end
      return L["One group icon does not support actions when a buff appears or disappears."]
    end
  end
end

function Display.GroupResultAppearanceProblem(data,trigger)
  if not trigger.showClones and Display.GroupPositiveDisposition(trigger,40,false)~=false then
    for _,element in ipairs(data.subRegions or {}) do
      local kind = element.type
      if kind == "subtext" and element.text_visible ~= false then
        local text = element.text_text or ""
        if text ~= "%p" and text ~= "%s" and text ~= "" and not Display.GroupCountToken(text, data)
          and Display.GroupRosterTextToken(text, data) ~= "%maxUnitCount" then
          return L["For one group icon, use %p, %s, %unitCount or %matchCount for each text."]
        end
      elseif kind == "subborder" and element.border_visible ~= false and
        ((element.border_edge and element.border_edge ~= "Square Full White") or (element.border_alpha or 1) ~= 1 or ((element.border_color or {})[4] or 1) ~= 1) then
        return L["For one group icon, use an opaque Square Full White border or turn off the border."]
      elseif (kind == "subglow" and element.glow) or (kind ~= "subbackground" and kind ~= "subborder" and kind ~= "subtext" and kind ~= "subglow") then
        return L["One group icon supports its spell picture, border, count and time. Remove any other active elements."]
      end
    end
  end
end

local function ReadBool(fn, token)
  if not fn then return end
  local ok, value = pcall(fn, token)
  if ok and not issecretvalue(value) and type(value) == "boolean" then return value end
end

-- Compile the existing comma-list setting with Legacy's name/realm parser.
-- Modern names have always been case-insensitive. Only public roster data
-- participates; an unavailable realm cannot certify that nobody matched.
local lower = strlower or string.lower
-- The editor accepts "First Surname". A regional client can return that
-- label as one field or as two. Index split labels once per name setting.
local function IndexRegionalNames(check)
  if not (RegionalUniqueNamesEnabled and RegionalUniqueNamesEnabled()) then return end
  for full in pairs(check.name) do
    local first, surname = full:match("^(%S+) (.+)$")
    if first then
      local byFirst = check.regionalNames or {}
      check.regionalNames = byFirst
      local names = byFirst[first] or {}
      byFirst[first] = names
      names[surname] = true
    end
  end
end

local function NameMatch(check, unit)
  if not (next(check.name) or next(check.realm) or next(check.full)) then return false end
  local ok, name, realm = pcall(UnitName, unit)
  if not ok or issecretvalue(name) then return nil end
  if type(name) ~= "string" or name == "" then return nil, true end
  name = lower(name)
  if check.name[name] then return true end
  local surnames = check.regionalNames and check.regionalNames[name]
  if surnames then
    if issecretvalue(realm) then return nil end
    if type(realm) == "string" and surnames[lower(realm)] then return true end
  end
  if not (next(check.realm) or next(check.full)) then return false end
  if issecretvalue(realm) then return nil end
  if realm == nil or realm == "" then
    ok, realm = pcall(GetNormalizedRealmName)
    if not ok or issecretvalue(realm) then return nil end
  end
  if type(realm) ~= "string" or realm == "" then return nil end
  return check:Check(name, lower(realm)) == true
end

local function MemberFilter(trigger, token, owner, names)
  local unresolved, pending
  if trigger.ignoreSelf then
    if owner == "player" then return "excluded" end
    -- partyN always names another player; raidN may name the local player.
    if owner:sub(1, 4) == "raid" then
      local ok, self = pcall(UnitIsUnit, "player", owner)
      if not ok or issecretvalue(self) or type(self) ~= "boolean" then
        local known, index = pcall(UnitInRaid, "player")
        if known and not issecretvalue(index) and type(index) == "number" then
          self = owner == "raid" .. index
        else self = nil end
      end
      if self then return "excluded" elseif self == nil then unresolved = true end
    end
  end
  if trigger.useUnitClass then
    local ok, _, class = pcall(UnitClass, owner)
    if not ok or issecretvalue(class) then unresolved = true
    elseif type(class) ~= "string" or class == "" then pending = true
    elseif not (trigger.unitClass and trigger.unitClass[class]) then return "excluded" end
  end
  if names then
    local matched, waiting = NameMatch(names, token)
    if matched == false then return "excluded"
    elseif waiting then pending = true
    elseif matched == nil then unresolved = true end
  end
  if trigger.useUnitRoles then
    local ok, role = pcall(UnitGroupRolesAssigned, owner)
    if not ok or issecretvalue(role) or type(role) ~= "string" then unresolved = true
    elseif not (trigger.unitRoles and trigger.unitRoles[role]) then return "excluded" end
  end
  return pending and "pending" or unresolved and "unknown" or "eligible"
end

-- An unobservable but eligible member suppresses Missing and public counts.
-- A member explicitly excluded by the author's status filter does not.
local flagsAlive = {}
local function Status(trigger, token, state, filters, reuseFilter)
  local owner = state.pets and WeakAuras.petUnitToUnit[token]
  local exists = ReadBool(UnitExists,token)
  if owner and exists ~= true then
    local absence = Display.GroupPetAbsence(owner,exists,trigger)
    if absence == "unknown" and (trigger.ignoreSelf or trigger.useUnitClass or trigger.useUnitRoles)
      and MemberFilter(trigger, token, owner, nil) == "excluded" then
      return "excluded"
    end
    return absence
  end
  if not exists then return "pending" end
  local eligible
  if filters then
    eligible = reuseFilter and filters[token] or MemberFilter(trigger, token, owner or token, state.names)
    filters[token] = eligible
    if eligible == "excluded" then return eligible end
  end
  local connected = ReadBool(UnitIsConnected,owner or token)
  if connected == false then return trigger.ignoreDisconnected and "excluded" or "unknown", true end
  if connected == nil then return "unknown" end
  if trigger.ignoreDead then
    local dead = ReadBool(UnitIsDeadOrGhost,owner or token)
    -- The flags of this member are looked at a frame after their event. The game said
    -- openly with the event that the member is alive, and says nothing any more.
    if dead == nil and not owner and flagsAlive[token] then dead = false end
    if dead then return "excluded" elseif dead == nil then return "unknown" end
    if owner then
      local petDead = ReadBool(UnitIsDeadOrGhost,token)
      if petDead then return "excluded" elseif petDead == nil then return "unknown" end
    end
  end
  local visible = ReadBool(UnitIsVisible,token)
  if visible == true then
    -- Blizzard's spell-ID filter accepts helpful auras on friendly units.
    -- A mind-controlled member is not evidence of a missing spell.
    local ok, friendly = pcall(UnitCanAssist,"player",token)
    if not ok or issecretvalue(friendly) or friendly ~= true then return "unknown" end
    if UnitPhaseReason then
      local ok, reason = pcall(UnitPhaseReason,token)
      if not ok or issecretvalue(reason) then return "unknown" end
      if reason ~= nil then return trigger.ignoreInvisible and "excluded" or "unknown" end
    end
    return eligible or "eligible"
  end
  return visible == false and trigger.ignoreInvisible and "excluded" or "unknown", visible == false
end

local function Park(region)
  if Display.HideGroupResult(region) then
    stopped[region], region.faGroupResultRetireOwed = nil, nil
    return true
  end
  stopped[region] = true
  return false
end

-- A spell name can be configured before the client has resolved its IDs.
-- Leave the settings available and the result hidden until every selection
-- is known. An incomplete union could otherwise satisfy Unit Count == 0.
local function SelectionReady(data, trigger)
  local ids = Display.RawCandidateFilters(data).includeSpellIDs
  if not ids or not next(ids) then return false end
  if Display.UsesRankSpellIDs(trigger) then
    local pending = Private.PendingAuraSpellNames and Private.PendingAuraSpellNames(ids)
    for _, value in ipairs(trigger.auraRankSpellIDs or {}) do
      local id = tonumber(value)
      if id and pending and pending[Private.SpellNameOf(id)] then
        return false
      elseif type(value) == "string" and value ~= "" and not id then
        local matches = Private.SpellIDsByName and Private.SpellIDsByName(value)
        if not matches or not next(matches) then return false end
      end
    end
  end
  return true
end

-- On combat exit an unobservable member still needs another status check.
-- An already painted, ordinary positive clone row can keep its native lists
-- when every observable identity and slot is still the one it last painted.
local function SameIncompleteCloneRow(clones, state, units, ids)
  if not (state.ready and state.info and clones and clones.shown and clones.units == state.info.units)
    or clones.data ~= state.data or clones.perUnit or clones.needFacts or clones.complete or clones.centered
    or not clones.units or #clones.units ~= #units then return false end
  for _, entry in pairs(clones.entries) do
    if entry.erase or entry.zeroErase or entry.measure or not entry.host or entry.host.faPending ~= nil then return false end
  end
  for index, unit in ipairs(units) do
    local entry = clones.entries[unit]
    if not ids[unit] or ids[unit] ~= state.ids[unit] or clones.units[index] ~= unit
      or not entry or not entry.active or entry.generation ~= clones.generation
      or entry.host.faEnabled ~= true then return false end
  end
  return true
end

local function OrdinaryStatus(state, trigger, filters)
  return not state.pets and not state.hasFilters and not filters
    and not trigger.ignoreDead and not trigger.ignoreDisconnected and not trigger.ignoreInvisible
end

-- These lists contain only slot tokens. Every row still checks the current
-- occupants. Replace a list on resize so a nested event cannot edit a loop
-- already in progress. At most the last party and raid lists are retained.
local partySelection, raidSelection = {unit="party"}, {unit="raid"}
local function GroupOwners(selection)
  local mode = selection.unit
  if (mode ~= "group" and mode ~= "party" and mode ~= "raid") or selection.ignoreSelf
    or selection.useUnitNames or selection.useUnitRoles or selection.useUnitClass or selection.useIncludePets then
    return Display.UnitTokens(selection)
  end
  local inRaid = mode ~= "party" and IsInRaid()
  local raid = inRaid or mode == "raid"
  local size = raid and (inRaid and GetNumGroupMembers() or 0) or (1 + GetNumSubgroupMembers())
  local source = raid and raidSelection or partySelection
  local owners = source.owners
  if not owners or #owners ~= size then
    owners = Display.UnitTokens(source)
    source.owners = owners
  end
  return owners
end

-- In a tracker row each new member allocates a full native
-- batch per spell. A roster that fills in after login must use the same
-- frame budget as the display loader, not do it all in a roster event.
local warming, posted, DrainMembers, atRegion = {}

function Display.MemberReadersLeaving()
  return leaving
end
local function ScheduleMembers()
  if not posted then
    posted = GetTime()
    C_Timer.After(0, DrainMembers)
  end
end
-- For work that can wait (Display.SpareBudgetLeft). A pass that has not come
-- after a second does not hold it up any longer.
function Display.MembersWarming()
  return posted and next(warming) ~= nil and GetTime() - posted <= 1
end

local function StageMembers(region, state, clones, units, publishing)
  local prior = warming[region]
  if prior then
    warming[region] = nil
    if prior.clones ~= clones or prior.state ~= state or prior.generation ~= clones.generation then prior = nil end
  end
  if not clones or not clones.memberCandidate or clones.waitingOn or not units[1]
    or clones.centered or state.hasFilters or state.pets then return end
  local shared = clones.shared
  -- A place in the queue that was taken while restrictions were on has no lists
  -- of its own yet. It may still join the shared ones. Kept separate, it would
  -- take all other spells of the tracker off them as well.
  if not shared and #units > 8 and (not next(clones.entries) or not prior and clones.converted) and Display.BeginCloneBatch then
    shared = Display.BeginCloneBatch(clones,units)
  end
  local suspended
  if shared then
    if shared.collecting or shared.cancelled or shared.busy then return end
    suspended = not InCombatLockdown or InCombatLockdown()
      or not C_Secrets or not C_Secrets.ShouldAurasBeSecret or C_Secrets.ShouldAurasBeSecret()
  elseif not next(clones.entries) then
    -- Do not claim a new row that can still choose the shared renderer.
    local parent = WeakAuras.GetRegion(state.data.parent)
    if not parent then return end
    local readers = parent.faMemberReaders
    if readers and not readers.blocked then return end
    -- An empty row already queued for ordinary preparation keeps its
    -- reservation if restrictions lift before the first batch runs.
    if not readers and not prior and C_Secrets and C_Secrets.ShouldAurasBeSecret
      and not C_Secrets.ShouldAurasBeSecret() then return end
  end
  local fresh = 0
  for _, unit in ipairs(units) do
    local entry = clones.entries[unit]
    if not entry or not shared and entry.generation ~= clones.generation then
      fresh = fresh + 1
      if fresh > 1 then break end
    end
  end
  -- Preserve the reservation through repeated restriction events even if
  -- this spell was the first to finish. No partial row is published.
  local hold = clones.batchHeld and (suspended or not publishing)
  if fresh <= 1 and not prior and not hold then
    clones.batchHeld = nil
    return
  end
  -- Keep only previously active slots until all spells finish. Existing
  -- removals and occupant changes still go through the normal dispatcher.
  local keep = {}
  for _, unit in ipairs(units) do
    local entry = clones.entries[unit]
    if entry and entry.active and entry.generation == clones.generation then keep[#keep+1] = unit end
  end
  if #keep == #units then clones.batchHeld = nil; return end
  clones.batchHeld = shared and true or nil
  if suspended then return keep end
  warming[region] = {state=state, epoch=state.epoch, clones=clones, generation=clones.generation, units=units, shared=shared}
  ScheduleMembers()
  return keep
end

-- Lend only discarded work to a new roster dispatch. Remove it from the
-- pool while in use so a nested event cannot overwrite the outer check.
local spareRosterWork
-- Nested notifications invalidate any sample from an earlier pass.
local rosterDispatch = 0
function Display.CurrentRosterPass()
  return rosterDispatch
end
local function Rebind(region, state, refresh, changedPet, rosterWork, flagToken, flagStatus, worldReads, pass, previous, requests)
  local data = state.data
  if leaving or not region:IsShown() or (WeakAuras.IsOptionsOpen() and not InCombatLockdown()) then
    state.epoch = state.epoch + 1
    state.info, state.ready = nil, false
    return Park(region)
  end
  local trigger = Display.GetTrigger(data)
  if state.configure then
    rosterWork, flagToken = nil, nil
    if not SelectionReady(data, trigger) then
      state.epoch = state.epoch + 1
      state.info, state.ready = nil, false
      region.blizzardAuraDisplay.resultConfigData = nil
      return Park(region)
    end
    if not Display.ConfigureGroupResult(region,data) then Park(region); return false end
    local native = region.blizzardAuraDisplay
    native.resultConfigData, native.resultConfigEpoch, native.resultConfigAnchor = data, native.settingsEpoch, Display.ContentAnchor(region)
    state.configure = nil
  end
  local clones = trigger.showClones and region.faGroupClones
  local labels = clones and clones.data==data and clones.rosterDemand or nil
  if state.labels ~= labels then
    state.labels=labels
    Subscriptions()
  end
  local complete, changed = true, false
  local force = refresh == "world" and true or nil
  local pending, pendingFilter
  -- Enumerate owners before filters so a missing identity is tracked as
  -- unresolved rather than silently removed from the denominator.
  local owners = GroupOwners(state.ownerSelection or trigger)
  local roster = state.pets and Display.GroupPetRoster(owners, state.pets) or owners
  local filters = state.hasFilters and {} or nil
  if flagToken and not OrdinaryStatus(state, trigger, filters) then flagToken = nil end
  -- A restrictions change may also change readable group counts, selected
  -- timers or filters. Only ordinary rows rendered entirely by native lists
  -- can use the same incomplete-roster check as combat exit.
  local checkBindings = refresh == "combatExit" or refresh == "restrictions"
    and clones and not clones.needFacts and not clones.perUnit and OrdinaryStatus(state,trigger,filters)
  local shareRoster = state.ready and state.info
    and (refresh == "roster" or multipleRows and checkBindings and not state.info.complete)
    and OrdinaryStatus(state, trigger, filters)
  -- An unchanged row below discards its calculations. Hand those four
  -- temporary tables to the next comparable row in this dispatch. A row
  -- that installs them as live state never hands them on.
  local units, statuses, ids, seenIds, previousIDs, unavailable
  local shareUnavailable = shareRoster and (refresh == "combatExit" or refresh == "restrictions"
    or refresh == "roster" and clones and clones.shared ~= nil)
  -- Consecutive spell filters on a shared member reader have identical
  -- eligibility rules. Borrow only an eligible slot from this notification.
  -- Each filter still confirms the public occupant before using it.
  local tracker = pass and (refresh == "world" or refresh == "roster" or refresh == "status")
    and clones and clones.memberCandidate and OrdinaryStatus(state, trigger, filters)
  local sharedIDs = tracker and previous and previous.data.parent == data.parent and previous.ids
  local borrowed = shareRoster and not rosterWork and spareRosterWork
  if borrowed then
    rosterWork, spareRosterWork = spareRosterWork, nil
  end
  if shareRoster and rosterWork then
    units, statuses, ids, seenIds = rosterWork.units, rosterWork.statuses, rosterWork.ids, rosterWork.seenIds
    previousIDs, unavailable = rosterWork.checkedIDs, rosterWork.unavailable
    if not borrowed then
      wipe(units); wipe(statuses); wipe(ids); wipe(seenIds)
    end
  else
    units, statuses, ids, seenIds = {}, {}, {}, {}
  end
  -- During a handover the overall party count can arrive before the unit
  -- tokens, or two raid slots can still describe the same player.
  if trigger.unit ~= "raid" and not IsInRaid() and IsInGroup() and #owners ~= GetNumGroupMembers() then complete = false end
  for _,token in ipairs(roster) do
    -- Consecutive unchanged rows can share the eligible identities
    -- confirmed earlier in this roster or combat-exit dispatch. Only confirmed disconnections or visibility losses
    -- can also be reused on combat exit or a restriction change. Retry refused answers.
    local priorID = previousIDs and previousIDs[token]
    local status = priorID and "eligible" or token == flagToken and flagStatus
    local checked, currentID
    if not status and sharedIDs and sharedIDs[token] and sharedIDs[token] ~= "" and pass == rosterDispatch then
      checked = true
      local ok, value = pcall(UnitGUID, token)
      if ok and not issecretvalue(value) and type(value) == "string" then
        currentID = value
        if pass == rosterDispatch and value == sharedIDs[token] then
          priorID, status = value, "eligible"
        end
      end
    end
    if not status and shareUnavailable and unavailable and unavailable[token] then status = "unknown" end
    if not status then
      local confirmed
      status, confirmed = Status(trigger, token, state, filters)
      if shareUnavailable and confirmed and status == "unknown" then
        unavailable = unavailable or {}
        unavailable[token] = true
      end
    end
    statuses[token] = status
    if status == "pending" and filters and filters[token] == "pending" then pendingFilter = true end
    if status == "pending" then pending, complete = true, false
    elseif status == "unknown" then complete = false end
    if status == "eligible" then
      units[#units + 1] = token
      local id = priorID or currentID
      if not id and not checked then
        local ok, value = pcall(UnitGUID, token)
        if ok and not issecretvalue(value) and type(value) == "string" then id = value end
      end
      if id then
        ids[token] = id
        if seenIds[id] then complete = false end
        seenIds[id] = true
      end
      if force ~= true and state.statuses and state.statuses[token] == "eligible"
        and (changedPet == token or ids[token] and ids[token] ~= state.ids[token]
          or refresh == "roster" and not ids[token]) then
        force = force or {}
        force[token] = true
      end
    end
    if not state.statuses or state.statuses[token] ~= status then changed = true end
  end
  for token in pairs(state.statuses or {}) do if not statuses[token] then changed = true end end
  state.filterStatuses = filters
  if state.pendingFilter ~= pendingFilter then
    state.pendingFilter = pendingFilter
    Subscriptions()
  end
  -- A repeated public roster without a replacement doesn't restart every
  -- observer or its pending settling pass. Unknown identity cannot be reused.
  if state.info and complete ~= state.info.complete then changed = true end
  if not changed and not force and state.info then
    local unchanged = refresh == "roster" or refresh == "role" or refresh == "pet" or refresh == "filters"
      or checkBindings and not complete and not pending and not state.retry
        and SameIncompleteCloneRow(clones, state, units, ids)
    if unchanged then
      if shareRoster then
        rosterWork = rosterWork or {units=units, statuses=statuses, ids=ids, seenIds=seenIds}
        -- No replacement or unidentified eligible member can reach this branch.
        rosterWork.checkedIDs, rosterWork.unavailable = state.ids, unavailable
        return true, rosterWork
      end
      return true
    end
  end
  state.epoch = state.epoch + 1
  local epoch = state.epoch
  local kept
  if pass or refresh == "retry" or refresh == "prepared" or warming[region]
    or clones and (clones.batchHeld or #units > 8 and clones.memberCandidate) then
    kept = StageMembers(region, state, clones, units, refresh == "prepared")
    if kept then units, complete = kept, false end
  end
  local allowsZero = Display.GroupResultZeroAllowed(trigger,#units)
  local missing = allowsZero or (trigger.showClones and trigger.combinePerUnit and (trigger.perUnitMode=="all" or trigger.perUnitMode=="unaffected"))
  local show = #units > 0 or (complete and allowsZero)
  local info = {units=units,complete=complete}
  -- Only this synchronous roster callback may combine requests. A nested
  -- event advances the serial, and retries have no pass of their own.
  if tracker and clones.shared and pass == rosterDispatch and type(force) == "table" then
    requests = requests or {}
    force.rosterPass, force.rosterIDs, force.requests = pass, ids, requests
  end
  state.info, state.statuses, state.ids = info, statuses, ids
  local settling = missing and complete and show and (changed or force or not state.ready)
  -- What is missing is only known once every list was read (SecretAuraTurns.lua).
  Display.rereadAt = missing and GetTime() or nil
  local ok = Display.RefreshGroupResult(region,data,units,show and not settling,info,force,worldReads,worldReads and ids)
  Display.rereadAt = nil
  if ok then stopped[region] = nil end
  state.ready = ok and not kept and not settling and not (clones and clones.memberPending)
  if ok and settling then
    -- Native UpdateAllAuras queues parsing and assignment. Leave slots visible
    -- to the native OnUpdate; only the painted reminder is muted. This is a
    -- short transition guard, not an assertion that remote data is current.
    C_Timer.After(0,function() C_Timer.After(0,function()
      if live[region] == state and epoch == state.epoch and not leaving and region:IsShown()
        and not (WeakAuras.IsOptionsOpen() and not InCombatLockdown()) then
        state.ready = Display.RefreshGroupResult(region,data,units,true,info)
      end
    end) end)
  end
  if pending and not state.retry and refresh ~= "retry" then
    -- A roster event can precede UnitExists without another roster change.
    -- Two bounded probes cover short joins; unit-specific events cover
    -- members that take longer. Nothing polls a settled group.
    state.retry = true
    local function probe(last)
      if live[region] ~= state or leaving then state.retry = nil; return end
      local unresolved
      for _,status in pairs(state.statuses or {}) do if status=="pending" then unresolved=true; break end end
      if unresolved then Rebind(region,state,"retry") end
      if unresolved and not last then C_Timer.After(0.75,function() probe(true) end)
      else state.retry=nil end
    end
    C_Timer.After(0.25,function() probe(false) end)
  end
  if tracker and state.ready and not state.configure and clones.shared and state.epoch == epoch then
    return ok, nil, state, requests
  end
  return ok
end

-- A single refused registration can retire the shared host even when
-- no further restriction event is due. Re-enter the paced fallback once,
-- only for the exact displays still waiting for that failed handover.
function Display.RetrySeparateRoster(rows, paced)
  local retry = {}
  for index, row in pairs(rows) do
    local state = live[row.region]
    if state and state.data == row.data then
      retry[index] = {state=state, epoch=state.epoch, row=row}
    end
  end
  -- Preallocated ordinary hosts need no preparation, so StageMembers
  -- cannot limit the enable pass. Restore one selector per available
  -- frame after a failed live handover, retaining epoch checks throughout.
  local function restore()
    if leaving then return end
    if paced and Display.FrameBudgetLeft()<=0 then C_Timer.After(0,restore); return end
    for index=1,8 do
      local item=retry[index]
      if item then
        retry[index]=nil
        local region=item.row.region
        local state=live[region]
        if state == item.state and state.epoch == item.epoch and not state.info and not state.ready
          and region.faGroupClones == item.row and not item.row.shared and region:IsShown() then
          local start=paced and debugprofilestop()
          Rebind(region,state,"retry")
          if paced then
            Display.FrameBudgetSpend(debugprofilestop()-start)
            if next(retry) then C_Timer.After(0,restore) end
            return
          end
        end
      end
    end
  end
  C_Timer.After(0,restore)
end

local function Current(region, job)
  return live[region] == job.state and job.epoch == job.state.epoch and region.faGroupClones == job.clones
    and job.generation == job.clones.generation and job.clones.shared == job.shared and not job.clones.waitingOn
    and not leaving and region:IsShown() and not (WeakAuras.IsOptionsOpen() and not InCombatLockdown())
end

DrainMembers = function()
  posted = nil
  if not next(warming) then return end
  if not next(live) or leaving then wipe(warming); return end
  -- Displays that are still to be built go first (Display.SpareBudgetLeft).
  local left = Display.SpareBudgetLeft(true)
  if left <= 0 then ScheduleMembers(); return end
  local start, count = debugprofilestop(), 0
  for region, job in pairs(warming) do
    atRegion = region
    if not Current(region,job) then
      warming[region] = nil
    elseif job.shared and (InCombatLockdown() or C_Secrets.ShouldAurasBeSecret()) then
      -- A restriction may start before the roster receives its event.
      -- Leave every selector reserved for the existing unlock retry.
      warming[region] = nil
      job.state.ready, job.state.info = false, nil
    else
      for slot, unit in ipairs(job.units) do
        local entry = job.clones.entries[unit]
        if not entry or not job.shared and entry.generation ~= job.generation then
          local prepare = job.shared and Display.StageSharedClone or Display.PrepareGroupCloneEntry
          local ok, warmed = pcall(prepare,job.clones,unit,slot)
          count = count + 1
          if warming[region] ~= job or not Current(region,job) then
            -- A nested event installed newer work. Continue on a fresh pass.
            Display.FrameBudgetSpend(debugprofilestop()-start)
            ScheduleMembers()
            return
          end
          if not ok or not warmed then
            warming[region] = nil
            job.state.ready, job.state.info = false, nil
            break
          end
          -- Right after a login or a loading screen only the time counts.
          if count >= 8 and not Display.BuildsSettle() or debugprofilestop()-start >= left then
            Display.FrameBudgetSpend(debugprofilestop()-start)
            ScheduleMembers()
            return
          end
        end
      end
    end
  end
  atRegion = nil
  -- Recheck current membership and labels before enabling prepared hosts.
  if count > 0 then
    Display.FrameBudgetSpend(debugprofilestop()-start)
    ScheduleMembers()
    return
  end
  local prepared, pass = warming, rosterDispatch
  warming = {}
  for region, job in pairs(prepared) do
    if Current(region,job) then
      if pass == rosterDispatch then
        -- Each for itself: the other spells show the new members all the same.
        xpcall(Rebind,geterrorhandler(),region,job.state,"prepared")
      elseif not warming[region] then
        -- Another roster dispatch interrupted this publication.
        warming[region] = job
        ScheduleMembers()
      end
    end
  end
  Display.FrameBudgetSpend(debugprofilestop()-start)
end
-- An error drops only the spell it came from, as a refused list does. The next
-- change of the group sets that one up again.
DrainMembers = Private.Guarded(DrainMembers,function()
  posted = nil
  local job = atRegion and warming[atRegion]
  if job then
    warming[atRegion] = nil
    job.state.ready, job.state.info = false, nil
  end
  if atRegion and next(warming) then ScheduleMembers() end
  atRegion = nil
end)

local rosterEvents = {"PLAYER_ENTERING_WORLD","PLAYER_LEAVING_WORLD","GROUP_ROSTER_UPDATE","UNIT_CONNECTION",
  "UNIT_PHASE","PARTY_MEMBER_ENABLE","PARTY_MEMBER_DISABLE","PLAYER_DEAD","PLAYER_ALIVE","PLAYER_UNGHOST",
  "PLAYER_REGEN_ENABLED","ADDON_RESTRICTION_STATE_CHANGED","UNIT_FLAGS","UNIT_FACTION","UNIT_NAME_UPDATE"}

Subscriptions = function()
  if not events then return end
  if not next(live) and not next(stopped) then
    if listening then events:UnregisterAllEvents() end
    listening, healthEvents, roleEvents, markEvents, petEvents, combatLabelEvents, leaving = nil,nil,nil,nil,nil,nil,nil
    shareLabelNames, multipleRows, spareRosterWork = nil, nil, nil
    return
  end
  if not listening then
    for _,event in ipairs(rosterEvents) do events:RegisterEvent(event) end
    listening = true
  end
  local health, roles, marks, pets, combatLabels
  local nameRows, rows=0, 0
  for _,state in pairs(live) do
    rows=rows+1
    if state.ignoreDead or state.pendingFilter then health = true end
    if state.pets then pets = true end
    local labels = state.labels
    if labels and labels.name then nameRows=nameRows+1 end
    if state.roles or labels and labels.role then roles = true end
    if labels and labels.mark then marks = true end
    if state.identityFilters or state.pets or labels and (labels.name or labels.role or labels.mark) then combatLabels = true end
  end
  shareLabelNames=nameRows>1
  multipleRows=rows>1
  if health ~= healthEvents then
    if health then events:RegisterEvent("UNIT_HEALTH") else events:UnregisterEvent("UNIT_HEALTH") end
    healthEvents = health
  end
  if roles ~= roleEvents then
    if roles then events:RegisterEvent("PLAYER_ROLES_ASSIGNED") else events:UnregisterEvent("PLAYER_ROLES_ASSIGNED") end
    roleEvents = roles
  end
  if marks ~= markEvents then
    if marks then events:RegisterEvent("RAID_TARGET_UPDATE") else events:UnregisterEvent("RAID_TARGET_UPDATE") end
    markEvents=marks
  end
  if pets ~= petEvents then
    if pets then events:RegisterEvent("UNIT_PET") else events:UnregisterEvent("UNIT_PET") end
    petEvents = pets
  end
  if combatLabels ~= combatLabelEvents then
    if combatLabels then events:RegisterEvent("PLAYER_REGEN_DISABLED") else events:UnregisterEvent("PLAYER_REGEN_DISABLED") end
    combatLabelEvents=combatLabels
  end
end

local unitRosterEvents = {
  UNIT_CONNECTION="status", UNIT_PHASE="status", PARTY_MEMBER_ENABLE="status", PARTY_MEMBER_DISABLE="status",
  UNIT_FLAGS="status", UNIT_FACTION="status", UNIT_NAME_UPDATE="name", UNIT_HEALTH="health", UNIT_PET="pet",
}

-- A nested roster event can invalidate the caller's answers. This token
-- never contains player data or references to the borrowed workspace.
local currentWorldPass
local function OnRosterEvent(_, event, unit)
  if event == "GROUP_ROSTER_UPDATE" and Display.RosterChanged then Display.RosterChanged() end
  if currentWorldPass then currentWorldPass.interrupted = true; currentWorldPass = nil end
  -- The roster and its name labels are keyed only by group owners and pets.
  -- Other tokens never select an entry, even when they refer to the same unit.
  local publicUnit = not issecretvalue(unit) and type(unit) == "string"
  -- ForeverAuras: a new name can arrive ahead of the raid change. A list that
  -- waits for its turn with the old member goes before that name is painted.
  if event == "UNIT_NAME_UPDATE" and publicUnit and Display.RosterChanged then Display.RosterChanged(unit) end
  local unitEvent = unitRosterEvents[event]
  if publicUnit and unitEvent
    and WeakAuras.unitToPetUnit and not WeakAuras.unitToPetUnit[unit] and not WeakAuras.petUnitToUnit[unit] then
    return
  end
  local returning = leaving and event == "PLAYER_ENTERING_WORLD" and shareLabelNames
  if event == "PLAYER_LEAVING_WORLD" then leaving = true
  elseif event == "PLAYER_ENTERING_WORLD" then leaving = nil end
  if event == "PLAYER_REGEN_ENABLED" or event == "ADDON_RESTRICTION_STATE_CHANGED" then
    for region in pairs(stopped) do Park(region) end
  end
  rosterDispatch = rosterDispatch + 1
  local pass, previous, requests = rosterDispatch
  local checkedUnit, checkedStatus, raidToken, rosterWork, labelReads, worldReads
  for region,state in pairs(live) do
    local mode, token, changedPet, rebindToken, rebindStatus = nil, unit
    if publicUnit and (unit == "player" or state.pets and unit == "pet")
      and state.statuses and not state.statuses[unit] and UnitInRaid
      and (unitEvent ~= "health" or state.ignoreDead or state.filterStatuses) then
      if raidToken then
        token = raidToken
      else
        local ok, index = pcall(UnitInRaid,"player")
        if ok and not issecretvalue(index) and type(index) == "number" then
          token = (unit == "pet" and "raidpet" or "raid") .. index
          -- The event's unit stays the same for every row in this dispatch.
          if unitEvent == "status" then raidToken = token end
        end
      end
    end
    if event == "GROUP_ROSTER_UPDATE" then mode = "roster"
    elseif event == "PLAYER_ROLES_ASSIGNED" and state.roles then mode = "role"
    elseif event == "PLAYER_ENTERING_WORLD" or event == "PLAYER_LEAVING_WORLD" then mode = "world"
    elseif event == "PLAYER_REGEN_ENABLED" or event == "ADDON_RESTRICTION_STATE_CHANGED" then
      if not state.ready or state.info and not state.info.complete then
        mode = event == "PLAYER_REGEN_ENABLED" and "combatExit" or "restrictions"
      elseif state.identityFilters or state.pets then mode = "filters" end
    elseif event == "PLAYER_REGEN_DISABLED" and (state.identityFilters or state.pets) then mode = "filters"
    elseif event == "PLAYER_DEAD" or event == "PLAYER_ALIVE" or event == "PLAYER_UNGHOST" then mode = "status"
    elseif publicUnit and state.statuses then
      -- Health updates can also settle a new member's identity. Read names
      -- and classes only for a token whose public data was pending.
      local pet = state.pets and WeakAuras.unitToPetUnit[token]
      local health = event == "UNIT_HEALTH"
      local filters = state.filterStatuses
      if event == "UNIT_PET" then
        if pet and state.statuses[pet] then
          local current = Status(Display.GetTrigger(state.data),pet,state,filters)
          if current ~= state.statuses[pet] then mode, changedPet = "pet", pet
          elseif current == "eligible" then
            local ok, id = pcall(UnitGUID,pet)
            if not ok or issecretvalue(id) or type(id) ~= "string" or id ~= state.ids[pet] then
              mode, changedPet = "pet", pet
            end
          end
        end
      elseif (state.statuses[token] or pet and state.statuses[pet])
        and (not health or state.ignoreDead or filters and (filters[token] == "pending" or pet and filters[pet] == "pending")) then
        local trigger = Display.GetTrigger(state.data)
        local status = state.statuses[token]
        local pending = filters and filters[token] == "pending"
        if status and (not health or state.ignoreDead or pending)
          and (event ~= "UNIT_NAME_UPDATE" or state.names or trigger.useUnitClass or status == "pending" or status == "unknown") then
          -- These rows ask identical questions for the same member's status event.
          -- A confirmed disconnect or loss of visibility is just as reusable
          -- as confirmed eligibility. A refused or secret answer is retried.
          local ordinary = unitEvent == "status" and OrdinaryStatus(state, trigger, filters)
          local current = ordinary and checkedUnit == token and checkedStatus
          if not current then
            local confirmedUnavailable
            current, confirmedUnavailable = Status(trigger,token,state,filters,health and not pending)
            if ordinary and (current == "eligible" or confirmedUnavailable) then
              checkedUnit, checkedStatus = token, current
            end
          end
          if current ~= status then
            mode = "status"
            -- The same row's immediate rebind can use this successful read.
            if event == "UNIT_FLAGS" and ordinary and checkedUnit == token then rebindToken, rebindStatus = token, checkedStatus end
          end
        end
        if not mode and pet and state.statuses[pet] then
          local petPending = filters and filters[pet] == "pending"
          if (not health or state.ignoreDead or petPending)
            and Status(trigger,pet,state,filters,health and not petPending) ~= state.statuses[pet] then mode = "status" end
        end
      end
    end
    if mode then
      checkedUnit, checkedStatus, raidToken = nil, nil, nil
      -- After zoning, all ordinary rows re-enable their own native lists.
      -- Reuse only the public label of the same confirmed player in this event.
      local resume
      if returning then
        local clones = region.faGroupClones
        if state.labels and state.labels.name and not state.configure and clones and clones.memberCandidate
          and not clones.shared and not clones.shown and not state.hasFilters and not state.pets then
          if not worldReads then
            currentWorldPass = {}
            worldReads = Display.AcquireGroupLabelReads()
            worldReads.worldPass = currentWorldPass
          end
          if not worldReads.worldPass.interrupted then resume = worldReads end
        end
      end
      local ok, nextWork, source, refreshed = Rebind(region,state,mode,changedPet,rosterWork,rebindToken,rebindStatus,resume,pass,previous,requests)
      previous, requests = source, refreshed
      if worldReads and (not resume or not ok) then worldReads.generation = worldReads.generation + 1 end
      rosterWork = nextWork
      if labelReads and not nextWork then labelReads.generation=labelReads.generation+1 end
    end
    local labels=state.labels
    if labels then
      if event=="UNIT_NAME_UPDATE" and labels.name and publicUnit then
        -- A targeted name event needs at most one public identity at a time.
        local entry = region.faGroupClones and region.faGroupClones.entries[token]
        if shareLabelNames and not labelReads and entry and entry.active then
          labelReads = Display.AcquireGroupLabelReads(true)
        end
        Display.RefreshGroupCloneLabels(region,token,"name",labelReads)
      elseif event=="PLAYER_ROLES_ASSIGNED" and labels.role then Display.RefreshGroupCloneLabels(region,nil,"role")
      elseif event=="RAID_TARGET_UPDATE" and labels.mark then Display.RefreshGroupCloneLabels(region,nil,"mark")
      elseif (event=="PLAYER_REGEN_DISABLED" or event=="PLAYER_REGEN_ENABLED" or event=="ADDON_RESTRICTION_STATE_CHANGED")
        and (labels.name or labels.role or labels.mark or event~="PLAYER_REGEN_DISABLED"
          and region.faGroupClones and region.faGroupClones.memberCandidate) then
        if shareLabelNames and labels.name and not labelReads then labelReads=Display.AcquireGroupLabelReads() end
        local generation = labelReads and labelReads.generation
        Display.RefreshGroupCloneLabels(region,nil,nil,labelReads,true)
        -- A text write can run a hook that replaces a member before the next row.
        if rosterWork and (not labelReads or generation ~= labelReads.generation) then rosterWork = nil end
      end
    end
  end
  -- Only an unchanged row returns its scratch tables. Changed rows own
  -- theirs as live state. No occupant or roster answer crosses events.
  if rosterWork then
    rosterWork.checkedIDs = nil
    if rosterWork.unavailable then wipe(rosterWork.unavailable) end
    wipe(rosterWork.units); wipe(rosterWork.statuses); wipe(rosterWork.ids); wipe(rosterWork.seenIds)
    spareRosterWork = rosterWork
  end
  if worldReads then
    currentWorldPass, worldReads.worldPass = nil, nil
    Display.ReleaseGroupLabelReads(worldReads)
  end
  if labelReads then Display.ReleaseGroupLabelReads(labelReads) end
  if Display.ResumeMemberReaders and (event=="PLAYER_REGEN_ENABLED" or event=="ADDON_RESTRICTION_STATE_CHANGED"
    or event=="PLAYER_ENTERING_WORLD") then Display.ResumeMemberReaders() end
  if not next(live) then Subscriptions() end
end

function Display.StartGroupResultRoster(region,data,preview)
  if not events then
    events = CreateFrame("Frame")
    -- A resurrection can be public with this event and unknown a frame later. So a
    -- member that a tracker leaves out at the moment is never put off, nor the player,
    -- who can stand in the roster under another name.
    local function LeftOut(unit)
      if issecretvalue(unit) or unit == "player" or unit == "pet" then return true end
      for _,row in pairs(live) do
        local status = row.statuses and row.statuses[unit]
        if status and (status ~= "eligible" or row.ignoreDead and row.pets) then return true end
      end
    end
    local function OnEvent(frame,event,unit,state)
      if Display.AfterFight and (Display.AfterFight("roster",event,state,OnEvent)
        or event == "UNIT_FLAGS" and not LeftOut(unit)
          and Display.AfterFightUnit("roster flags",event,unit,OnEvent,flagsAlive)) then return end
      -- frame is nil when it is the work that was put off. Something else is heard about
      -- this member, or about the group, before its turn: its flags come first, as they did.
      if frame and Display.AfterFightUnitNow and not issecretvalue(unit) then
        if event == "GROUP_ROSTER_UPDATE" then Display.AfterFightUnitNow("roster flags")
        elseif type(unit) == "string" then Display.AfterFightUnitNow("roster flags",unit) end
      end
      Private.BeginWork()
      OnRosterEvent(frame,event,unit)
      Private.EndWork()
      if not frame and type(unit) == "string" then flagsAlive[unit] = nil end
    end
    events:SetScript("OnEvent",OnEvent)
  end
  local state = region.faGroupRosterState
  if not state then
    state = {epoch=0}
    region.faGroupRosterState = state
  end
  stopped[region] = nil
  local native = region.blizzardAuraDisplay
  local trigger = Display.GetTrigger(data)
  state.data, state.ready, state.ignoreDead, state.roles = data, false, trigger.ignoreDead, trigger.useUnitRoles
  state.pets = Display.IncludesPets(trigger)
  state.identityFilters = trigger.useUnitNames or trigger.useUnitClass or trigger.ignoreSelf
  state.hasFilters = state.identityFilters or trigger.useUnitRoles
  if state.hasFilters or state.pets then
    state.ownerSelection = state.ownerSelection or {}
    state.ownerSelection.unit = trigger.unit
  else state.ownerSelection = nil end
  state.configure = native.resultConfigData ~= data or native.resultConfigEpoch ~= native.settingsEpoch
    or native.resultConfigAnchor ~= Display.ContentAnchor(region)
  if not trigger.useUnitNames then state.names, state.nameSetting = nil, nil
  elseif state.configure or state.nameSetting ~= trigger.unitNames or not state.names then
    state.names = Private.ExecEnv.ParseNameCheck(lower(table.concat(trigger.unitNames or {}, ",")))
    IndexRegionalNames(state.names)
    state.nameSetting = trigger.unitNames
  end
  if not region.faGroupRosterHooks then
    region.faGroupRosterHooks = true
    TimedHookScript(region,"OnHide",function()
      local current = region.faGroupRosterState
      -- Only something above it was hidden, the whole interface with Alt+Z or for
      -- a cinematic. A row can join the shared lists again only when restrictions
      -- are over, so the tracker would stay away for the rest of the fight. It
      -- keeps them. Hidden lists read nothing, and as the row stays live, every
      -- change of the group still gives it the right members and names.
      local clones = region.faGroupClones
      if region:IsShown() and clones and clones.shared then return end
      if current then
        current.epoch = current.epoch+1
        current.ready = false
        live[region] = nil
        Park(region)
        Subscriptions()
      end
    end)
    TimedHookScript(region,"OnShow",function()
      local current = region.faGroupRosterState
      if current and not (WeakAuras.IsOptionsOpen() and not InCombatLockdown()) then
        live[region] = current
        Subscriptions()
        Rebind(region,current,"world")
      end
    end)
  end
  if preview or not region:IsShown() then
    state.epoch = state.epoch+1
    live[region] = nil
    local ok = Park(region)
    Subscriptions()
    return ok
  end
  live[region] = state
  Subscriptions()
  return Rebind(region,state,"world")
end

function Display.StopGroupResultRoster(region)
  live[region] = nil
  region.faGroupRosterState = nil
  local ok = Park(region)
  if region.faGroupRowWindow and not Display.SetGroupResultRowWindow(region, nil) then ok = false end
  region.faGroupResultRetireOwed = not ok or nil
  region.blizzardAuraDisplay.groupResultOwned = nil
  Subscriptions()
  return ok
end

-- Pausing hides every row. While the interface is hidden there is no OnHide for
-- that, and OnHide lets a row under a hidden interface keep its lists: they would
-- stay on screen until the editor is closed.
function Display.ParkHiddenRows()
  local hidden
  for region in pairs(live) do
    if not region:IsShown() then hidden = hidden or {}; hidden[#hidden+1] = region end
  end
  if not hidden then return end
  for _, region in ipairs(hidden) do
    local current = live[region]
    if current then
      current.epoch, current.ready = current.epoch+1, false
      live[region] = nil
      Park(region)
    end
  end
  Subscriptions()
end

function Display.CountGroupResults()
  local displays, containers, enabled = 0, 0, 0
  for region in pairs(live) do
    displays = displays+1
    local result = region.faGroupResult
    if result then
      for _, entry in pairs(result.entries) do
        containers = containers+1
        if entry.active then enabled = enabled+1 end
      end
    end
    if region.faGroupClones and Display.CountGroupClones then
      local made,active=Display.CountGroupClones(region)
      containers,enabled=containers+made,enabled+active
    end
  end
  return displays, containers, enabled
end
