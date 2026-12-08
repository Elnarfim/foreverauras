-- A whole-group Modern icon has one screen position. The ordinary Modern
-- renderer retains one separate position per unit for all existing displays.
if not WeakAuras.IsLibsOK() then return end
local _, Private = ...
local Display, L = Private.BlizzardAuraDisplay, WeakAuras.L
local CreateFrame, _, TimedHookScript, C_Timer = Private.TimedAPI("Modern group roster")
local live, stopped = {}, {}
local events, listening, healthEvents, roleEvents, markEvents, petEvents, combatLabelEvents, leaving
local Subscriptions

function Display.GroupResultProblem(data, trigger)
  if not (trigger.unit == "group" or trigger.unit == "party" or trigger.unit == "raid") then
    return L["Choose Smart Group, Party or Raid for one group icon."]
  end
  local group = Display.FlowGroup(data)
  if data.regionType ~= "icon" or trigger.debuffType ~= "HELPFUL" then
    return L["Group matching requires a buff icon."]
  end
  if Display.FrameAnchorType(data) ~= "SCREEN" or Display.InDynamicGroup(data)
    or (group and (Display.FlowGrid(group) or Display.MergesAcross(group))) then
    return L["Anchor this icon to the screen or use a screen-based Modern row without shared sorting or Grid."]
  end
  local n = (Display.UsesSpellIDs(trigger) and #(trigger.auraspellids or {}) or 0)
    + (Display.UsesRankSpellIDs(trigger) and #(trigger.auraRankSpellIDs or {}) or 0)
  if n < 1 or Display.UsesSpellList(trigger) then
    return L["Select the spell IDs or rank families to track."]
  end
  local saved = Display.GetSavedTrigger(data) or trigger
  if trigger.secretGained or trigger.secretUseTotal or trigger.secretUseStacks or trigger.secretUseRem
    or Display.UsesApproximate(trigger) or Display.UsesExcludedSpellIDs(trigger)
    or (saved.processedAuraType and saved.processedAuraType ~= "any") then
    return L["One group icon supports a spell selection and Blizzard aura filters. Remove any additional aura filters."]
  end
  for key in pairs(Display.RawCandidateFilters(data)) do
    if key ~= "includeSpellIDs" then
      return L["One group icon supports a spell selection and Blizzard aura filters. Remove any additional aura filters."]
    end
  end
  if (data.conditions and next(data.conditions)) or (data.blizzardAuraDisplay and data.blizzardAuraDisplay.unitGlow) then
    return L["One group icon does not support conditions or unit-frame glows."]
  end
  for _,when in ipairs({"start", "finish", "stack"}) do
    local action = data.actions and data.actions[when]
    if action and (action.do_sound or action.do_message or action.do_custom or action.do_glow) then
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
local function NameMatch(check, unit)
  if not (next(check.name) or next(check.realm) or next(check.full)) then return false end
  local ok, name, realm = pcall(UnitName, unit)
  if not ok or issecretvalue(name) then return nil end
  if type(name) ~= "string" or name == "" then return nil, true end
  name = lower(name)
  if check.name[name] then return true end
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
  if connected == false then return trigger.ignoreDisconnected and "excluded" or "unknown" end
  if connected == nil then return "unknown" end
  if trigger.ignoreDead then
    local dead = ReadBool(UnitIsDeadOrGhost,owner or token)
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
  return visible == false and trigger.ignoreInvisible and "excluded" or "unknown"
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

local function Rebind(region, state, refresh, changedPet)
  local data = state.data
  if leaving or not region:IsShown() or (WeakAuras.IsOptionsOpen() and not InCombatLockdown()) then
    state.epoch = state.epoch + 1
    state.info, state.ready = nil, false
    return Park(region)
  end
  local trigger = Display.GetTrigger(data)
  if state.configure then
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
  local units, statuses, ids, seenIds, complete, changed = {}, {}, {}, {}, true, false
  local force = refresh == "world" and true or nil
  local pending, pendingFilter
  -- Enumerate owners before filters so a missing identity is tracked as
  -- unresolved rather than silently removed from the denominator.
  local owners = Display.UnitTokens(state.ownerSelection or trigger)
  local roster = state.pets and Display.GroupPetRoster(owners, state.pets) or owners
  local filters = state.hasFilters and {} or nil
  -- During a handover the overall party count can arrive before the unit
  -- tokens, or two raid slots can still describe the same player.
  if trigger.unit ~= "raid" and not IsInRaid() and IsInGroup() and #owners ~= GetNumGroupMembers() then complete = false end
  for _,token in ipairs(roster) do
    local status = Status(trigger,token,state,filters)
    statuses[token] = status
    if status == "pending" and filters and filters[token] == "pending" then pendingFilter = true end
    if status == "pending" then pending, complete = true, false
    elseif status == "unknown" then complete = false end
    if status == "eligible" then
      units[#units + 1] = token
      local ok, id = pcall(UnitGUID, token)
      if ok and not issecretvalue(id) and type(id) == "string" then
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
  if (refresh == "roster" or refresh == "role" or refresh == "pet" or refresh == "filters")
    and not changed and not force and state.info then return true end
  state.epoch = state.epoch + 1
  local epoch = state.epoch
  local allowsZero = Display.GroupResultZeroAllowed(trigger,#units)
  local missing = allowsZero or (trigger.showClones and trigger.combinePerUnit and (trigger.perUnitMode=="all" or trigger.perUnitMode=="unaffected"))
  local show = #units > 0 or (complete and allowsZero)
  local info = {units=units,complete=complete}
  state.info, state.statuses, state.ids = info, statuses, ids
  local settling = missing and complete and show and (changed or force or not state.ready)
  local ok = Display.RefreshGroupResult(region,data,units,show and not settling,info,force)
  if ok then stopped[region] = nil end
  state.ready = ok and not settling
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
  return ok
end

local rosterEvents = {"PLAYER_ENTERING_WORLD","PLAYER_LEAVING_WORLD","GROUP_ROSTER_UPDATE","UNIT_CONNECTION",
  "UNIT_PHASE","PARTY_MEMBER_ENABLE","PARTY_MEMBER_DISABLE","PLAYER_DEAD","PLAYER_ALIVE","PLAYER_UNGHOST",
  "PLAYER_REGEN_ENABLED","ADDON_RESTRICTION_STATE_CHANGED","UNIT_FLAGS","UNIT_FACTION","UNIT_NAME_UPDATE"}

Subscriptions = function()
  if not events then return end
  if not next(live) and not next(stopped) then
    if listening then events:UnregisterAllEvents() end
    listening, healthEvents, roleEvents, markEvents, petEvents, combatLabelEvents, leaving = nil,nil,nil,nil,nil,nil,nil
    return
  end
  if not listening then
    for _,event in ipairs(rosterEvents) do events:RegisterEvent(event) end
    listening = true
  end
  local health, roles, marks, pets, combatLabels
  for _,state in pairs(live) do
    if state.ignoreDead or state.pendingFilter then health = true end
    if state.pets then pets = true end
    local labels = state.labels
    if state.roles or labels and labels.role then roles = true end
    if labels and labels.mark then marks = true end
    if state.identityFilters or state.pets or labels and (labels.name or labels.role or labels.mark) then combatLabels = true end
  end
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

local function OnRosterEvent(_, event, unit)
  if event == "PLAYER_LEAVING_WORLD" then leaving = true
  elseif event == "PLAYER_ENTERING_WORLD" then leaving = nil end
  if event == "PLAYER_REGEN_ENABLED" or event == "ADDON_RESTRICTION_STATE_CHANGED" then
    for region in pairs(stopped) do Park(region) end
  end
  for region,state in pairs(live) do
    local mode, token, changedPet = nil, unit
    if not issecretvalue(unit) and (unit == "player" or state.pets and unit == "pet")
      and state.statuses and not state.statuses[unit] and UnitInRaid then
      local ok, index = pcall(UnitInRaid,"player")
      if ok and not issecretvalue(index) and type(index) == "number" then
        token = (unit == "pet" and "raidpet" or "raid") .. index
      end
    end
    if event == "GROUP_ROSTER_UPDATE" then mode = "roster"
    elseif event == "PLAYER_ROLES_ASSIGNED" and state.roles then mode = "role"
    elseif event == "PLAYER_ENTERING_WORLD" or event == "PLAYER_LEAVING_WORLD" then mode = "world"
    elseif event == "PLAYER_REGEN_ENABLED" or event == "ADDON_RESTRICTION_STATE_CHANGED" then
      if not state.ready or state.info and not state.info.complete then mode = "status"
      elseif state.identityFilters or state.pets then mode = "filters" end
    elseif event == "PLAYER_REGEN_DISABLED" and (state.identityFilters or state.pets) then mode = "filters"
    elseif event == "PLAYER_DEAD" or event == "PLAYER_ALIVE" or event == "PLAYER_UNGHOST" then mode = "status"
    elseif not issecretvalue(token) and type(token) == "string" and state.statuses then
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
          and (event ~= "UNIT_NAME_UPDATE" or state.names or trigger.useUnitClass or status == "pending" or status == "unknown")
          and Status(trigger,token,state,filters,health and not pending) ~= status then mode = "status" end
        if not mode and pet and state.statuses[pet] then
          local petPending = filters and filters[pet] == "pending"
          if (not health or state.ignoreDead or petPending)
            and Status(trigger,pet,state,filters,health and not petPending) ~= state.statuses[pet] then mode = "status" end
        end
      end
    end
    if mode then Rebind(region,state,mode,changedPet) end
    local labels=state.labels
    if labels then
      if event=="UNIT_NAME_UPDATE" and labels.name and not issecretvalue(token) and type(token)=="string" then
        Display.RefreshGroupCloneLabels(region,token,"name")
      elseif event=="PLAYER_ROLES_ASSIGNED" and labels.role then Display.RefreshGroupCloneLabels(region,nil,"role")
      elseif event=="RAID_TARGET_UPDATE" and labels.mark then Display.RefreshGroupCloneLabels(region,nil,"mark")
      elseif (event=="PLAYER_REGEN_DISABLED" or event=="PLAYER_REGEN_ENABLED" or event=="ADDON_RESTRICTION_STATE_CHANGED")
        and (labels.name or labels.role or labels.mark) then Display.RefreshGroupCloneLabels(region) end
    end
  end
  if not next(live) then Subscriptions() end
end

function Display.StartGroupResultRoster(region,data,preview)
  if not events then
    events = CreateFrame("Frame")
    events:SetScript("OnEvent",OnRosterEvent)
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
    state.nameSetting = trigger.unitNames
  end
  if not region.faGroupRosterHooks then
    region.faGroupRosterHooks = true
    TimedHookScript(region,"OnHide",function()
      local current = region.faGroupRosterState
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
  region.faGroupResultRetireOwed = not ok or nil
  region.blizzardAuraDisplay.groupResultOwned = nil
  Subscriptions()
  return ok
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
