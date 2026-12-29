-- Copyright (C) 2026 ForeverAuras. GNU GPL v2 (see LICENSE).
if not WeakAuras.IsLibsOK() then return end
local _, Private = ...
local Display = Private.BlizzardAuraDisplay
-- Stock registers every modern icon with Masque when the library is loaded.
-- An external skin may draw beyond the artwork-sized first-line viewport.
local masque = LibStub and LibStub("Masque", true)

local function finite(value)
  return type(value) == "number" and value == value and math.abs(value) < math.huge
end

local function denseLength(list)
  if type(list) ~= "table" then return end
  local count, last = 0, 0
  for index in pairs(list) do
    if not finite(index) or index < 1 or index ~= math.floor(index) then return end
    count = count + 1
    last = math.max(last, index)
  end
  if count == last then return count end
end

local function staticIDs(list)
  if not list then return 0 end
  local count = denseLength(list)
  if not count then return end
  for i = 1, count do
    local id = tonumber(list[i])
    if not finite(id) or id < 1 or id >= 2147483647 or id ~= math.floor(id) then return end
  end
  return count
end

local function numberIDs(enabled, list)
  if not enabled then return 0 end
  return staticIDs(list)
end

-- Compare only supported active load predicates. Picker payloads left by the
-- editor have no effect when their use_ flag is absent. More complex predicates
-- can depend on auxiliary fields; leave those rows with the ordinary builder.
local emptyLoad = {}
local stateLoads = {
  use_combat=true, use_alive=true, use_encounter=true, use_warmode=true, use_pvpmode=true,
  use_petbattle=true, use_vehicle=true, use_vehicleUi=true, use_mounted=true,
  use_addonRestrictionsActive=true,
}
local pickerLoads = {
  use_class="class", use_class_and_spec="class_and_spec", use_race="race",
  use_faction="faction", use_role="role", use_ingroup="ingroup",
}

local function validChoice(value)
  return type(value) == "string" or finite(value)
end

local function pickerMatches(single, left, right)
  if type(left) ~= "table" or type(right) ~= "table" then return false end
  if single then return validChoice(left.single) and left.single == right.single end
  local a, b = left.multi, right.multi
  if type(a) ~= "table" or type(b) ~= "table" or not next(a) then return false end
  for key, value in pairs(a) do
    if not validChoice(key) or type(value) ~= "boolean" or b[key] ~= value then return false end
  end
  for key in pairs(b) do if a[key] == nil then return false end end
  return true
end

-- The selected member must carry every active condition of its containing
-- group. Comparing both directions for siblings also checks extra conditions.
local function includesLoad(member, required, inheritedGroup, flowMember)
  if member == nil then member = emptyLoad end
  if required == nil then required = emptyLoad end
  if type(member) ~= "table" or type(required) ~= "table" then return false end
  for key, value in pairs(required) do
    if type(key) == "string" and key:sub(1, 4) == "use_" and not (key == "use_never" and value == false)
       and not (inheritedGroup and key == "use_class_and_spec")
       and not (flowMember and (key == "use_never" or key == "use_talent") and type(value) == "boolean") then
      if type(value) ~= "boolean" or member[key] ~= value then return false end
      local picker = pickerLoads[key]
      if picker then
        if not pickerMatches(value, member[picker], required[picker]) then return false end
      elseif not stateLoads[key] then
        return false
      end
    end
  end
  return true
end

local function effects(data, checkedLook)
  if not checkedLook and data.conditions and (type(data.conditions) ~= "table" or next(data.conditions)) then return true end
  if data.actions and type(data.actions) ~= "table" then return true end
  for _, action in pairs(data.actions or {}) do
    if type(action) ~= "table" then return true end
    for key, enabled in pairs(action) do
      if type(key) == "string" and key:sub(1, 3) == "do_" and enabled then return true end
    end
  end
  if data.animation and type(data.animation) ~= "table" then return true end
  for _, anim in pairs(data.animation or {}) do
    if type(anim) ~= "table" or (anim.type and anim.type ~= "none") then return true end
  end
  return false
end

-- The ordinary and shared first-line windows have room above and below each
-- cell. Admit bounded, single-line native countdowns and stack counts. Other
-- text can run custom code or project onto a second line outside that window.
local textPoints = {CENTER=true, LEFT=true, RIGHT=true, TOP=true, BOTTOM=true,
  TOPLEFT=true, TOPRIGHT=true, BOTTOMLEFT=true, BOTTOMRIGHT=true}
local textAnchorPoints = {}
for point in pairs(textPoints) do
  textAnchorPoints[point], textAnchorPoints["INNER_"..point], textAnchorPoints["OUTER_"..point] = true, true, true
end
local textOffsetKeys = {"anchorXOffset", "anchorYOffset", "text_anchorXOffset", "text_anchorYOffset",
  "text_shadowXOffset", "text_shadowYOffset"}
local function boundedText(element)
  if element.text_visible == false then return true end
  if element.secretAuraDetached then return false end
  local text = element.text_text
  if text ~= "%p" and text ~= "%s" then return false end
  if element.rotateText and element.rotateText ~= "NONE" then return false end
  if element.anchor_point and not textAnchorPoints[element.anchor_point] then return false end
  if element.text_selfPoint and element.text_selfPoint ~= "AUTO" and not textPoints[element.text_selfPoint] then return false end
  if element.text_automaticWidth and element.text_automaticWidth ~= "Auto" then return false end
  local size = element.text_fontSize or 18
  if not finite(size) or size <= 0 or size > 32 then return false end
  for _, key in ipairs(textOffsetKeys) do
    local offset = element[key] or 0
    if not finite(offset) or math.abs(offset) > 32 then return false end
  end
  return true
end

local function simpleAppearance(data, grid, reference, frame)
  -- In a first-child row a common offset moves the origin once. Different
  -- offsets still need the ordinary per-member anchors.
  local x, y = tonumber(data.xOffset or 0), tonumber(data.yOffset or 0)
  if reference then
    if not finite(x) or not finite(y) or x ~= tonumber(reference.xOffset or 0)
      or y ~= tonumber(reference.yOffset or 0) then return false end
  elseif x ~= 0 or y ~= 0 then return false end
  local settings = data.blizzardAuraDisplay or {}
  if type(settings) ~= "table" or settings.glow or settings.unitGlow
    or (not settings.actionSounds and settings.soundMode and settings.soundMode ~= "none")
    or Display.AuraAnimation(data, "start") ~= "none" or Display.AuraAnimation(data, "main") ~= "none"
    or (data.alpha ~= nil and data.alpha ~= 1) or (data.frameStrata ~= nil and data.frameStrata ~= 1 and not (grid and data.frameStrata == 3) and not frame)
    or data.frameLevel ~= nil or (data.scale ~= nil and data.scale ~= 1) or data.useTooltip
    or (data.anchorFrameType and data.anchorFrameType ~= "SCREEN") or (not frame and data.anchorFrameParent) then return false end
  local elements = data.subRegions
  if elements == nil then return true end
  local count = denseLength(elements)
  if not count then return false end
  for i = 1, count do
    local element = elements[i]
    if type(element) ~= "table" then return false end
    if element.type == "subborder" then
      if element.border_visible ~= false and (not finite(element.border_offset or 0) or (element.border_offset or 0) > 0) then return false end
    elseif element.type ~= "subbackground" and not (element.type == "subglow" and not element.glow)
      and not (element.type == "subtext" and boundedText(element)) then
      -- A glyph/shadow/texture that extends beyond the artwork needs its own
      -- viewport parity proof, even if its anchor is inside the icon.
      return false
    end
  end
  return true
end

function Display.SharedRowSpellSelection(trigger)
  local exact = numberIDs(Display.UsesSpellIDs(trigger), trigger.auraspellids)
  -- The authored selection must be numeric. Its expanded ranks can change
  -- after a name scan; the shared renderer listens for its completion.
  local ranks = numberIDs(Display.UsesRankSpellIDs(trigger), trigger.auraRankSpellIDs)
  return exact and ranks and exact + ranks > 0
end

local function plainMember(data, reference, pet, token)
  if type(data) ~= "table" or data.regionType ~= "icon"
    or effects(data) or type(data.triggers) ~= "table" then return false end
  if (data.width ~= nil and not finite(data.width)) or (data.height ~= nil and not finite(data.height))
    or (data.progressSource and (type(data.progressSource) ~= "table" or not finite(data.progressSource[1])))
    or (data.triggers.activeTriggerMode and not finite(data.triggers.activeTriggerMode)) then return false end
  for key in pairs(data.triggers) do
    if type(key) == "number" and key ~= 1 then return false end
  end
  local entry = data.triggers[1]
  if type(entry) ~= "table" or type(entry.trigger) ~= "table" then return false end
  local trigger = Display.GetSavedTrigger(data)
  if trigger ~= entry.trigger or trigger.type ~= "secretAura" or trigger.unit ~= (pet and "pet" or token)
    or (trigger.debuffType ~= "HELPFUL" and (pet or trigger.debuffType ~= "HARMFUL"))
    or Display.ShowOn(trigger) ~= "showOnActive" or Display.IsSingle(trigger, data) or Display.UsesSpellList(trigger)
    or trigger.secretUseTotal or trigger.secretUseStacks or trigger.secretGained or trigger.secretTracking
    or trigger.ignoreDead or trigger.ignoreSelf or trigger.ignoreDisconnected or trigger.ignoreInvisible
    or trigger.useUnitNames or trigger.useUnitRoles or trigger.useUnitClass or trigger.useHostility
    or trigger.unitExists or (trigger.auraTracking and trigger.auraTracking ~= "native") then return false end
  if (trigger.auraspellids and type(trigger.auraspellids) ~= "table")
    or (trigger.excludedAuraSpellIDs and type(trigger.excludedAuraSpellIDs) ~= "table")
    or (trigger.nativeFilters and type(trigger.nativeFilters) ~= "table")
    or (trigger.includeDispelTypes and type(trigger.includeDispelTypes) ~= "table")
    or (trigger.excludeDispelTypes and type(trigger.excludeDispelTypes) ~= "table")
    or Display.HasAdditionalFilters(trigger, not pet) or not simpleAppearance(data, nil, reference) then return false end
  return Display.SharedRowSpellSelection(trigger),
    trigger.debuffType == "HARMFUL" or trigger.isFromPlayerOrPlayerPet ~= nil
      or trigger.nativeFilters and trigger.nativeFilters.PLAYER ~= nil
end

local function screenAncestors(group, load, anchorAncestors, rowID, inheritedGroup)
  local seen
  while group.parent do
    seen = seen or {}
    if seen[group] then return false end
    seen[group] = true
    group = WeakAuras.GetData(group.parent)
    if not group or group.id == rowID or group.regionType ~= "group" or group.blizzardFlow or group.anchorFrameParent
      or (group.anchorFrameType and group.anchorFrameType ~= "SCREEN")
      or not includesLoad(load, group.load, inheritedGroup) or effects(group) then return false end
    if anchorAncestors then anchorAncestors[#anchorAncestors + 1] = group.id end
  end
  return true
end

-- A plan contains only public saved configurations. Its owner discards it on
-- edits, retirement or roster changes. No aura assignment or live geometry is read.
function Display.CanShareTimerArtwork()
  return not masque
end

-- The exceptional leading members still draw themselves. Eligibility of
-- the trailing lists is as strict as an ordinary shared player row.
function Display.PopupPlain(data, reference)
  return not masque and not (data.blizzardAuraDisplay and data.blizzardAuraDisplay.tooltip)
    and not Display.IconsPerRow(data) and plainMember(data, reference, false, "player")
end

function Display.SharedRowPlan(group)
  if masque or type(group) ~= "table" or group.regionType ~= "group" or not group.blizzardFlow
    or Display.FlowGrid(group) or group.blizzardFlowFrames ~= nil
    or group.anchorFrameParent or Display.FlowSortMode(group) ~= "none"
    or effects(group) then return end
  local growth = Display.FlowGrowthKey(group)
  -- The first icon supplies TOP for a centered row or TOPRIGHT for
  -- a leftward row. Both require a zero gap. Membership uses live load flags.
  local legacy = not Display.FlowGroupOwned(group)
  local singleLane = not group.blizzardFlowUseLimit
  if singleLane and legacy then return end
  local left = legacy and growth == "LEFT"
  if legacy and (group.blizzardFlowOrigin ~= nil or (growth ~= "CENTER_HORIZONTAL" and not left)
      or tonumber(group.blizzardFlowSpacing) ~= 0) then return end
  if growth ~= "RIGHT" and growth ~= "CENTER_HORIZONTAL" and not left then return end
  local anchorID, target, externalFrameName
  if group.anchorFrameType and group.anchorFrameType ~= "SCREEN" then
    if group.anchorFrameType ~= "SELECTFRAME" or group.anchorFrameParent ~= false or not Private.AuraFrameTarget then return end
    anchorID = Private.AuraFrameTarget(group.anchorFrameFrame)
    if anchorID then
      target = WeakAuras.GetData(anchorID)
      if not target or target.id ~= anchorID or target == group
        or (target.regionType ~= "group" and target.regionType ~= "dynamicgroup")
        or target.blizzardFlow or target.anchorFrameParent
        or (target.anchorFrameType and target.anchorFrameType ~= "SCREEN") or effects(target) then return end
    else
      -- The ordinary anchor resolver validates the actual object at commit.
      -- A dotted path, custom expression, or unavailable resolver stays ordinary.
      local name = group.anchorFrameFrame
      if not Private.GetSanitizedFrame or type(name) ~= "string" or not name:match("^[%a_][%w_]*$")
        or name == "_G" or name == "getglobal" then return end
      externalFrameName = name
    end
  end
  local cap = singleLane and 1 or tonumber(group.blizzardFlowLimit or 5)
  local space = tonumber(group.blizzardFlowSpacing or 2)
  if not finite(cap) or cap < 1 or cap > 10 or cap ~= math.floor(cap) or not finite(space) or space < 0 then return end
  local count = denseLength(group.controlledChildren)
  if not count or count < 2 then return end
  -- A flow reader has one stable token. Changing its occupant never
  -- changes the identity, order or placement of the subscriber groups.
  if type(group.controlledChildren[1]) ~= "string" then return end
  local firstData = WeakAuras.GetData(group.controlledChildren[1])
  local firstEntries = type(firstData) == "table" and firstData.triggers
  local firstEntry = type(firstEntries) == "table" and firstEntries[1]
  local firstTrigger = type(firstEntry) == "table" and firstEntry.trigger
  local token = type(firstTrigger) == "table" and firstTrigger.unit
  if token ~= "player" and token ~= "target" and token ~= "focus" then return end
  -- A final pet list can follow a continuous block of player lists.
  -- Both tokens keep their own native readers and their original order.
  local petTail, filtered
  local members, indices, width, height, anchorAncestors = {}, {}
  for i, id in ipairs(group.controlledChildren) do
    if type(id) ~= "string" or indices[id] then return end
    local child = WeakAuras.GetData(id)
    if not child or child.id ~= id or child.parent ~= group.id then return end
    if token == "player" and legacy and growth == "CENTER_HORIZONTAL" and i == count and count >= 3 then
      local last = Display.GetSavedTrigger(child)
      if type(last) == "table" and last.unit == "pet" then petTail = i end
    end
    local supported, sourceFilter = plainMember(child, left and (members[1] or child), petTail, token)
    if not supported then return end
    -- Without a row limit, a cloning member can grow beyond the ten
    -- prebuilt buttons. Keep that case on its normal independent path.
    if singleLane and (child.flowOne ~= true or Display.RawMaxAuras(child) ~= 1) then return end
    filtered = filtered or sourceFilter or token ~= "player"
    if legacy and (child.flowOne or child.selfPoint ~= "CENTER" or child.anchorPoint ~= "CENTER") then return end
    -- The scan decides each child's membership. An inactive slot is
    -- disabled in Blizzard's reader. Its load rules need not match its
    -- neighbours, but every possible origin must satisfy the anchor chain.
    local load = child.load
    if not includesLoad(load, load, false, true) or not includesLoad(load, group.load, true)
      or not screenAncestors(group, load, nil, nil, true) then return end
    if target then
      if i == 1 then anchorAncestors = {anchorID} end
      if not includesLoad(load, target.load)
        or not screenAncestors(target, load, i == 1 and anchorAncestors or nil, group.id) then return end
    end
    local w, h = Display.Dimensions(child)
    if not finite(w) or not finite(h) or (width and (w ~= width or h ~= height)) then return end
    width, height = w, h
    members[i], indices[id] = child, i
  end
  if filtered then
    -- Toggling a single native group can refresh all its neighbours.
    -- Expand sharing only for one unit with matching state transitions.
    -- Existing plain rows keep their independent load and pet behaviour.
    if petTail then return end
    local first = members[1].load or emptyLoad
    for i = 2, count do
      local other = members[i].load or emptyLoad
      for key in pairs(stateLoads) do
        if first[key] ~= other[key] then return end
      end
    end
  end
  return {group=group, unitToken=token, singleLane=singleLane, legacy=legacy, petTail=petTail, members=members, indices=indices, anchorID=anchorID, anchorAncestors=anchorAncestors, externalFrameName=externalFrameName}
end

function Display.SharedRowMatch(data, plan)
  local group = Display.FlowGroup(data)
  if not group then return end
  plan = plan or Display.SharedRowPlan(group)
  if not plan or plan.group ~= group then return end
  local index = plan.indices[data.id]
  if index and plan.members[index] == data then return group, index, plan end
end

-- A grid cell with a fixed Always look can keep its own position, trigger,
-- missing artwork and sort order. Only the unit scan belongs to the group.
local function slotLook(data, target)
  local conditions = data.conditions
  if not conditions or not next(conditions) then return true end
  if denseLength(conditions) ~= 1 then return false end
  local rule = conditions[1]
  local check = rule.check
  if not check or check.trigger ~= 1 or check.variable ~= "faAuraActive" or check.value ~= 0
    or check.checks or rule.linked or not denseLength(rule.changes) then return false end
  for _, change in ipairs(rule.changes) do
    if target and change.property == "alpha" then
      if not finite(change.value) or change.value < 0 or change.value > 1 then return false end
    elseif change.property ~= "desaturate" and (target or change.property ~= "color") then
      return false
    end
  end
  return true
end

local function gridCell(data)
  if type(data) ~= "table" or data.regionType ~= "icon" or data.anchorFrameType ~= "SCREEN"
    or type(data.triggers) ~= "table" or data.selfPoint ~= "CENTER" or data.alwaysClone
    or data.anchorPoint ~= "CENTER" or data.blizzardFlow or data.flowOne
    or not finite(data.width) or data.width < 12 or data.width > 96
    or not finite(data.height) or data.height < 12 or data.height > 96
    or not simpleAppearance(data, true) or effects(data, true) or not slotLook(data) then return false end
  local ts = data.triggers
  for k in pairs(ts) do if type(k) == "number" and k ~= 1 then return false end end
  local t = ts[1] and ts[1].trigger
  if not t or t ~= Display.GetSavedTrigger(data) or t.unit ~= "player" or t.debuffType ~= "HELPFUL"
    or Display.ShowOn(t) ~= "showAlways" or not Display.IsSingle(t, data)
    or Display.MaxAuras(data) ~= 1 or Display.UsesSpellList(t) or Display.HasAdditionalFilters(t)
    or t.secretUseTotal or t.secretUseStacks or t.secretUseRem or t.secretGained or t.secretTracking
    or t.useUnitClass or t.useUnitNames or t.useUnitRoles or Display.UsesUnitEligibility(t)
    or (t.auraTracking and t.auraTracking ~= "native") or t.unitExists
    or Display.Validate(data) ~= nil or Display.MissingSource(data, t) then return false end
  if ts.disjunctive == "custom" then
    -- A fixed on/off preference, never an arbitrary script or live gate.
    if type(ts.customTriggerLogic) ~= "string"
      or ts.customTriggerLogic:gsub("%s+", "") ~= "function(t)returnaura_env.config.options.enabledandt[1]end"
      or not (data.config and data.config.options and data.config.options.enabled == true) then return false end
  end
  for _, e in ipairs(data.subRegions or {}) do
    -- The client's single applications binding belongs to the fallback clip.
    if e.type == "subtext" and (e.text_text == "%s" or e.text_visible ~= false and e.text_text ~= "%p") then return false end
    if e.type == "subborder" and ((e.border_offset or 0) ~= 0 or (e.border_size or 1) > 4) then return false end
  end
  local exact = numberIDs(Display.UsesSpellIDs(t), t.auraspellids)
  local ranks = numberIDs(Display.UsesRankSpellIDs(t), t.auraRankSpellIDs)
  return exact and ranks and exact + ranks > 0
end

-- The regular target list shows every matching debuff and follows the second
-- trigger for its inactive picture. Only share layouts with that same contract.
local function targetCellProblem(data)
  if type(data) ~= "table" or data.regionType ~= "icon" then return "member is not an icon" end
  if data.anchorFrameType ~= "SCREEN" or data.selfPoint ~= "CENTER" or data.anchorPoint ~= "CENTER" then
    return "icon anchor or anchor point"
  end
  if data.alwaysClone or data.flowOne then return "icon clone or flow setting" end
  if not finite(data.width) or data.width < 12 or data.width > 96
    or not finite(data.height) or data.height < 12 or data.height > 96 then return "icon size outside 12 to 96" end
  if not simpleAppearance(data, true) then return "icon appearance or sub-elements" end
  if effects(data, true) then return "icon actions or animation" end
  if not slotLook(data, true) then return "icon fallback conditions" end
  local triggers = data.triggers
  if type(triggers) ~= "table" or not triggers[1] or not triggers[2] or triggers.disjunctive ~= "any"
    or triggers.activeTriggerMode ~= 1 then return "expected two triggers, Any, with Trigger 1 active" end
  for key in pairs(triggers) do
    if type(key) == "number" and key ~= 1 and key ~= 2 then return "additional trigger" end
  end
  local trigger, follow = triggers[1].trigger, triggers[2].trigger
  if not trigger or trigger ~= Display.GetSavedTrigger(data) or trigger.type ~= "secretAura"
    or trigger.unit ~= "target" or trigger.debuffType ~= "HARMFUL" or trigger.auraTracking ~= "native" then
    return "Trigger 1 is not a native target debuff"
  end
  if Display.IsSingle(trigger, data) or not Display.FoundFollow(data, trigger) then return "Trigger 1 clone or fallback setting" end
  if not follow or follow.type ~= "unit" or follow.event ~= "Unit Characteristics" or follow.unit ~= "target"
    or follow.use_unit ~= true or follow.use_hostility ~= true or follow.hostility ~= "hostile" or follow.use_attackable ~= true then
    return "Trigger 2 is not hostile attackable target"
  end
  if trigger.unitExists or trigger.useHostility or Display.UsesUnitEligibility(trigger)
    or trigger.useUnitNames or trigger.useUnitRoles or trigger.ignoreDead or trigger.ignoreDisconnected or trigger.ignoreInvisible then
    return "Trigger 1 unit filter"
  end
  if trigger.secretUseTotal or trigger.secretUseStacks or trigger.secretUseRem or trigger.secretGained or trigger.secretTracking then
    return "duration, stack, gained or tracking filter"
  end
  if Display.UsesSpellList(trigger) or Display.HasAdditionalFilters(trigger) then return "spell list or additional aura filter" end
  local problem = Display.Validate(data)
  if problem then return problem end
  if Display.Growth(data) ~= "RIGHT" or Display.IconsPerRow(data) then return "icon growth or wrapping" end
  local cap, spacing = Display.MaxAuras(data), (data.blizzardAuraDisplay or {}).spacing or 6
  if not finite(cap) or cap < 1 or cap > 10 or cap ~= math.floor(cap) or not finite(spacing) or spacing < 0 then
    return "icon limit or spacing"
  end
  local exact = numberIDs(Display.UsesSpellIDs(trigger), trigger.auraspellids)
  local ranks = numberIDs(Display.UsesRankSpellIDs(trigger), trigger.auraRankSpellIDs)
  if not exact or not ranks or exact + ranks <= 0 then return "missing or invalid numeric spell selection" end
end

local function targetGridProblem(group)
  if group.sharedFrameLevel then return "grid shares frame levels" end
  if group.gridType ~= "LU" or not finite(group.gridWidth) or group.gridWidth < 1
    or group.gridWidth ~= math.floor(group.gridWidth) then return "grid direction or width" end
  if (group.rowSpace or 0) ~= 0 or (group.columnSpace or 0) ~= 0 or (group.scale or 1) ~= 1 then
    return "grid spacing or scale"
  end
  local parent = WeakAuras.GetData(group.parent)
  if not parent or parent.regionType ~= "group" or parent.parent or parent.blizzardFlow then return "outer group type or nesting", group.parent end
  if parent.anchorFrameParent or (parent.anchorFrameType ~= "UIPARENT" and parent.anchorFrameType ~= "SCREEN") then
    return "outer group anchor", group.parent
  end
  if (parent.alpha or 1) ~= 1 or effects(parent) then return "outer group alpha, conditions, actions or animation", group.parent end
end

-- Additional returns describe the first failed check using public configuration
-- and addon bookkeeping already needed to build the plan.
function Display.SharedGridPlan(group, targetSettingsOnly)
  if masque then return nil, "Masque loaded" end
  if not group or group.regionType ~= "dynamicgroup" or group.blizzardFlow then return nil, "group type" end
  if group.grow ~= "GRID" or group.animate or group.sort ~= "none" then return nil, "grid growth, animation or sorting" end
  if group.useAnchorPerUnit or group.useLimit or group.anchorFrameParent or group.anchorFrameType ~= "SCREEN" then
    return nil, "grid anchor or limit"
  end
  if (group.alpha or 1) ~= 1 or group.border or effects(group) then return nil, "grid alpha, border, conditions, actions or animation" end
  if not denseLength(group.controlledChildren) then return nil, "invalid grid member list" end
  if not (C_StringUtil and C_StringUtil.CreateNumericRuleFormatter) then return nil, "numeric rule formatter unavailable" end
  local target = group.parent ~= nil
  if target then
    local problem, parentID = targetGridProblem(group)
    if problem then return nil, problem, parentID end
  end
  local members, indices = {}, {}
  local waitingFor
  for _, id in ipairs(group.controlledChildren) do
    local entry = Private.regions[id]
    local region = entry and entry.region
    if (targetSettingsOnly and target) or (Private.loaded[id] == true and region and region.toShow) then
      local child = WeakAuras.GetData(id)
      if indices[id] or not child or child.parent ~= group.id or child.id ~= id then return nil, "member identity or parent", id end
      if target then
        local problem = targetCellProblem(child)
        if problem then return nil, problem, id end
        if members[1] and (child.width ~= members[1].width or child.height ~= members[1].height) then
          return nil, "icon dimensions differ from the first member", id
        end
      elseif not gridCell(child) then return nil, "player grid member settings", id end
      members[#members + 1], indices[id] = child, #members + 1
    elseif target then
      -- A skipped cell could later move the other members to another column.
      if Private.loaded[id] ~= true then return nil, "member not loaded at check", id end
      if not region then return nil, "member region unavailable", id end
      return nil, "member not marked to show at check", id
    elseif not waitingFor then
      -- pAdd creates a clones table even for a non-cloning or deferred icon.
      -- A registered cell with no current load may stay absent. An eligible
      -- sibling still awaiting Add, its paced load or its first show can arrive.
      local pendingLoad = Private.pacedLoads and Private.pacedLoads.queued[id]
      local awaitingAdd = not region and Private.loaded[id] == nil and Private.clones and not Private.clones[id]
        and not (Private.IsDeferredDisplay and Private.IsDeferredDisplay(id))
      if Private.loaded[id] == true or pendingLoad or awaitingAdd then
        local child = WeakAuras.GetData(id)
        if gridCell(child) and not (awaitingAdd and Private.NeverLoadableHere and Private.NeverLoadableHere(child)) then
          waitingFor = id
        end
      end
    end
  end
  if waitingFor and #members <= 20 then return nil, "player grid member not ready", waitingFor end
  if #members < 2 or #members > 20 then return nil, "grid needs 2 to 20 members" end
  return {group=group, slots=true, target=target, members=members, indices=indices}
end

-- Spell-ordered member lists require the same clipped presentation on every child.
do
  local function plain(d)
    return type(d) == "table" and d.anchorFrameType == "SCREEN" and not d.anchorFrameParent
      and d.anchorPoint == "CENTER" and d.selfPoint == "CENTER" and (d.scale or 1) == 1
      and (d.alpha or 1) == 1 and (d.frameStrata or 1) == 1 and not d.frameLevel
      and not d.sharedFrameLevel and not effects(d)
  end

  -- Only artwork is translated. Exclude hover surfaces, additional anchors
  -- and users of the application count binding.
  local function text(s, token, point, optional)
    return type(s) == "table" and s.type == "subtext" and (optional or s.text_visible ~= false)
      and not s.secretAuraDetached and s.text_text == token and s.anchor_point == point
      and finite(s.text_fontSize) and s.text_fontSize > 0
      and s.text_selfPoint == "AUTO" and s.text_justify == "CENTER"
      and s.text_automaticWidth == "Auto" and (s.rotateText or "NONE") == "NONE"
      and (s.anchorXOffset or 0) == 0 and (s.anchorYOffset or 0) == 0
      and (s.text_anchorXOffset or 0) == 0 and (s.text_anchorYOffset or 0) == 0
      and (s.text_shadowXOffset or 0) == 1 and (s.text_shadowYOffset or 0) == -1
  end

  local function artwork(d)
    local a, s = d.blizzardAuraDisplay, d.subRegions
    if (d.xOffset or 0) ~= 0 or (d.yOffset or 0) ~= 0
      or d.iconSource ~= -1 or not d.icon or d.useTooltip or d.flowOne or d.inverse
      or not d.cooldown or d.cooldownEdge or not d.cooldownSwipe or not d.cooldownTextDisabled
      or type(a) ~= "table" or not a.sharedDisplay or a.tooltip or a.glow or a.unitGlow
      or (not a.actionSounds and a.soundMode and a.soundMode ~= "none")
      or Display.AuraAnimation(d,"start") ~= "none" or Display.AuraAnimation(d,"main") ~= "none" then return false end
    local count = denseLength(s)
    if count ~= 4 and count ~= 5 then return false end
    local b = s[2]
    return type(s[1]) == "table" and s[1].type == "subbackground"
      and type(b) == "table" and b.type == "subborder" and b.border_visible ~= false
      and b.border_edge == "Square Full White" and b.border_size == 1 and (b.border_offset or 0) == 0
      and text(s[3], "%p", "CENTER") and text(s[4], "%unitName", "BOTTOM")
      and (count == 4 or text(s[5], "%casterName", "TOP", true))
  end

  local function selector(d, tail)
    local entries = d.triggers
    if type(entries) ~= "table" or type(entries[1]) ~= "table"
      or (entries.activeTriggerMode or 1) ~= 1 or type(d.progressSource) ~= "table"
      or d.progressSource[1] ~= -1 then return false end
    for k in pairs(entries) do if type(k) == "number" and k ~= 1 then return false end end
    local t = entries[1].trigger
    if type(t) ~= "table" or t.type ~= "secretAura" or t.unit ~= "group" or t.debuffType ~= "HELPFUL"
      or t.auraTracking ~= "native" or t.showClones ~= (not tail) or t.combinePerUnit
      or t.useGroup_count or t.useMatch_count or t.useMatchPerUnit_count
      or t.secretUseRem or t.secretUseTotal or t.secretUseStacks or t.secretGained or t.secretTracking
      or t.useUnitNames or t.useUnitRoles or t.useUnitClass or t.useHostility or t.unitExists
      or t.ignoreDead or t.ignoreDisconnected or t.ignoreInvisible or t.ignoreSelf or Display.IncludesPets(t)
      or (t.auraspellids and type(t.auraspellids) ~= "table")
      or (t.excludedAuraSpellIDs and type(t.excludedAuraSpellIDs) ~= "table")
      or (t.nativeFilters and type(t.nativeFilters) ~= "table")
      or (t.includeDispelTypes and type(t.includeDispelTypes) ~= "table")
      or (t.excludeDispelTypes and type(t.excludeDispelTypes) ~= "table")
      or Display.ShowOn(t) ~= "showOnActive" or Display.UsesSpellList(t)
      or Display.HasAdditionalFilters(t) or Display.UsesApproximate(t) then return false end
    -- Both paths supply the same per-selector candidate map. Leave rank
    -- expansion to the trigger and keep exact IDs exact.
    local exact, ranks = Display.UsesSpellIDs(t), Display.UsesRankSpellIDs(t)
    local ids = numberIDs(exact, t.auraspellids)
    local names = numberIDs(ranks, t.auraRankSpellIDs)
    if not ids or not names or (exact and ids == 0) or (ranks and names == 0)
      or ids + names < 1 or ids + names > 5 or Display.GetSavedTrigger(d) ~= t then return false end
    if not tail then return Display.GroupMatchMode(d,t) == "clones" end
    -- A saved aggregate with per-member text already fails stock validation.
    -- Never drop a ninth selector which could display anything.
    return Display.GroupMatchMode(d,t) == "aggregate" and Display.GroupResultAppearanceProblem(d,t) ~= nil
  end

  function Display.SharedCloneLayout(group)
    if masque then return nil, "Masque" end
    if not plain(group) or group.regionType ~= "group" or not group.blizzardFlow
      or group.blizzardFlowOrigin ~= "group" or group.blizzardFlowGrowth ~= "LEFT"
      or not finite(group.blizzardFlowSpacing) or group.blizzardFlowSpacing < 0
      or not group.blizzardFlowUseLimit or not finite(group.blizzardFlowLimit)
      or group.blizzardFlowLimit < 1 or group.blizzardFlowLimit > 8
      or group.blizzardFlowLimit ~= math.floor(group.blizzardFlowLimit)
      or group.blizzardFlowFrames ~= nil or Display.FlowGrid(group) or Display.FlowSortMode(group) ~= "none"
      or group.border then return nil, "row layout" end
    local children = group.controlledChildren
    local count = denseLength(children)
    -- Selector count is independent of the number of icons the clip can show.
    -- The calibrated raid layout reserves eight lanes of five-player blocks.
    if not count or count < 2 or count > 9 then return nil, "row size" end
    -- The clip and shared origin use one cell size. Include unloaded members
    -- so a late selector cannot change the step of an already visible row.
    local width, height
    for i = 1, count do
      local id = children[i]
      for j = 1, i-1 do if children[j] == id then return nil, "duplicate member" end end
      local d = type(id) == "string" and WeakAuras.GetData(id)
      if not plain(d) or d.id ~= id or d.parent ~= group.id or d.regionType ~= "icon"
        or Display.FlowGroup(d) ~= group then return nil, "row member", i end
      if not finite(d.width) or not finite(d.height) or d.width < 4 or d.height < 4 then
        return nil, "invalid icon dimensions", i
      end
      local w, h = Display.Dimensions(d)
      if width and (width ~= w or height ~= h) then return nil, "different icon sizes", i end
      width, height = w, h
      if not artwork(d) then return nil, "icon artwork", i end
      if not selector(d, i == 9) then return nil, "selector", i end
    end
    return true, width, height
  end
end

-- A frame row can follow one ordinary unit binding only when every child
-- selects the same roster. Preserve per-spell native matches and order.
do
  -- The lead supplies the entire row's roster. Only ordinary Smart Group
  -- class selections have the late-class retry path. Check every member,
  -- including unloaded ones, before installing any shared filters.
  local function sameFrameClasses(first, trigger)
    if not trigger.useUnitClass then return not first.useUnitClass end
    if first.useUnitClass ~= true or trigger.useUnitClass ~= true or trigger.unit ~= "group" then return false end
    local selected, other = first.unitClass, trigger.unitClass
    if type(selected) ~= "table" or type(other) ~= "table"
      or getmetatable(selected) or getmetatable(other) then return false end
    local any = false
    for class, enabled in pairs(selected) do
      if type(class) ~= "string" or type(enabled) ~= "boolean" or other[class] ~= enabled then return false end
      if enabled then any = true end
    end
    for class in pairs(other) do if selected[class] == nil then return false end end
    return any
  end

  -- Only the roster, layout and native filtering rules have to agree.
  -- Each spell has its own enable switch, including the original owner.
  function Display.FrameReaderPlan(group)
    if masque or group.regionType ~= "group" or group.blizzardFlowFrames ~= "UNITFRAME"
      or not group.blizzardFlow or Display.FlowGrid(group)
      or Display.FlowSortMode(group) ~= "none" or effects(group) then return end
    -- ForeverAuras: a limit is no obstacle. On unit frames it is a limit for
    -- each display, not for the row, and part of every member's own cap below.
    local growth = Display.FlowGrowthKey(group)
    local horizontal = growth == "LEFT" or growth == "RIGHT"
    if not (horizontal or growth == "UP" or growth == "DOWN") then return end
    local count = denseLength(group.controlledChildren)
    if not count or count < 2 or count > 8 then return end
    local plan = {group=group, list={}, members={}, byId={}}
    local first, unit, kind
    for i, id in ipairs(group.controlledChildren) do
      local d = WeakAuras.GetData(id)
      local r = Private.regions[id] and Private.regions[id].region
      if not d or d.id ~= id or plan.byId[id] or plan.members[r] or d.parent ~= group.id
        or Display.FlowGroup(d) ~= group or d.regionType ~= "icon" or not Display.Enabled(d)
        or effects(d) or not simpleAppearance(d, nil, nil, true) or d.anchorFrameParent == false
        or (d.blizzardAuraDisplay and d.blizzardAuraDisplay.tooltip)
        or (first and first.frameStrata ~= d.frameStrata)
        or not d.triggers or not d.triggers[1] or #d.triggers ~= 1 then return end
      for k in pairs(d.triggers) do if type(k) == "number" and k ~= 1 then return end end
      local t = d.triggers[1].trigger
      if not t or t.type ~= "secretAura" or Display.GetSavedTrigger(d) ~= t
        or (t.unit ~= "group" and t.unit ~= "raid" and t.unit ~= "party")
        or (t.debuffType ~= "HELPFUL" and t.debuffType ~= "HARMFUL")
        or (first and (unit ~= t.unit or kind ~= t.debuffType))
        or (t.auraTracking and t.auraTracking ~= "native") or Display.UsesSpellList(t)
        or t.useGroup_count or t.useUnitNames or t.useUnitRoles or t.useHostility
        or not sameFrameClasses(first and first.triggers[1].trigger or t, t)
        or t.unitExists or t.ignoreDead or t.ignoreDisconnected or t.ignoreInvisible or t.ignoreSelf
        or Display.IncludesPets(t) or t.secretUseTotal or t.secretUseRem or t.secretUseStacks
        or t.secretGained or t.secretTracking or Display.UsesApproximate(t) or Display.HasAdditionalFilters(t)
        or Display.ShowOn(t) ~= "showOnActive" or Display.IsSingle(t,d) or Display.GroupMatchMode(d,t)
        or Display.UsesGate(d) or Display.Validate(d) then return end
      if t.useUnitClass then
        -- Joining a late member installs its buttons on every reserve host
        -- immediately. Only start a class row with all members loaded and
        -- before the first reader has finished a reserve of spare hosts.
        if not r or Private.loaded[id] ~= true then return end
        local native = r.blizzardAuraDisplay
        local instances = native and native.instances
        if instances and #instances > 1 and not native.instanceQueue and not instances[#instances].boundUnit then return end
      end
      local ids = numberIDs(Display.UsesSpellIDs(t),t.auraspellids)
      local ranks = numberIDs(Display.UsesRankSpellIDs(t),t.auraRankSpellIDs)
      if not ids or not ranks or ids+ranks < 1 then return end
      local filters = Display.RawCandidateFilters(d)
      if not filters.includeSpellIDs or not next(filters.includeSpellIDs)
        or (ranks > 0 and Private.PendingAuraSpellNames and Private.PendingAuraSpellNames(filters.includeSpellIDs)) then return end
      local w,h = Display.Dimensions(d)
      local _,space = Display.FlowGrowth(d)
      if not finite(w) or not finite(h) or not finite(space) or space < 0 or w <= 0 or h <= 0
        or (first and (w ~= plan.w or h ~= plan.h or space ~= plan.space)) then return end
      first,unit,kind = first or d,t.unit,t.debuffType
      plan.w,plan.h,plan.space = w,h,space
      local cap = Display.MaxAuras(d)
      if not finite(cap) or cap < 1 or cap > 20 then return end
      local method, direction = Display.SortOrder(d,t)
      local m = {data=d,region=r,key="FrameAura"..i,filters=filters,filter=Display.FilterString(t),
        method=method,direction=direction,cap=cap,layout={layoutIndex=i,groupSpacing=0,elementSpacing=-1,
        elementWidth=w+(horizontal and space+1 or 0),elementHeight=h+(horizontal and 0 or space+1)}}
      plan.list[i],plan.byId[id]=m,m
      if r then plan.members[r]=m end
    end
    return plan
  end
end
