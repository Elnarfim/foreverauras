-- One Blizzard container per compatible horizontal row. Each member keeps
-- its own filter, native sorting and independent button initializer.
if not WeakAuras.IsLibsOK() then return end
local _, Private = ...
local Display = Private.BlizzardAuraDisplay
local _, _, HookMember = Private.TimedAPI("shared rows")
local rows, owners, hosts, retiring, byAncestor = {}, {}, {}, {}, {}
local blockedGroups, waiting = {}, {}
local watched = setmetatable({}, {__mode = "k"})
local excluded = setmetatable({}, {__mode = "k"})
local firstFallback = setmetatable({}, {__mode = "k"})
local lateTargets, afterCombat = {}, {}
local QueueLate, AdvanceLate
local fallbackOrder = 0
local suspended, events, editorOpen, suspendReason = false, nil, false, nil
local recovery = {jobs={}}
local combatLogin
local wakeRows = setmetatable({}, {__mode = "k"})
local constructing = 0
local targetRows, targetEvents = {}, false
local petRows, petEvents = {}, false
local scaleEvents, buildEvents, recoveryEvents = false, false, false
local Stop, Commit, UpdateEvents, QueueFlow, SyncFlow
local nameWatchers, pendingRankUpdates = {}, {}
local updateScheduled = false
local worldEvents, watchWorld = false, false
local worldReadyAt, firstRepair, lastRepair, repairTimer
local settle = 0.6

local function Restricted()
  return InCombatLockdown() or (C_Secrets and C_Secrets.ShouldAurasBeSecret())
end

local function IsLive(owner)
  local id = owner.data.id
  local entry = Private.regions[id]
  return entry and entry.region == owner.region and Private.loaded[id] == true and WeakAuras.GetData(id) == owner.data
end

local function ExplicitlyShown(region)
  local ok, shown = pcall(region.IsShown, region)
  if ok and not issecretvalue(shown) then return shown end
end

local function HasOrdinary(region)
  local ordinary = region and region.blizzardAuraDisplay
  return ordinary and ordinary.instances and next(ordinary.instances) ~= nil
end

local function WatchLateLayout(late, host)
  if late.host == host then return end
  if late.host and late.host.faCheckTargetGridLayout == late.wake then
    late.host.faCheckTargetGridLayout = nil
  end
  late.host = host
  if host then host.faCheckTargetGridLayout = late.wake end
end

-- A compatible grid can wait for its next ordinary build or layout. The
-- ordinary renderer draws until the hidden replacement passes its checks.
local function ClearLate(late)
  if lateTargets[late.group.id] ~= late then return end
  lateTargets[late.group.id], afterCombat[late] = nil, nil
  WatchLateLayout(late)
  for region in pairs(late.bound) do
    if region.faLateTargetReady == late.wake then region.faLateTargetReady = nil end
  end
  UpdateEvents()
end

-- Store the first terminal decision in the existing weak-key exclusion map.
-- Only saved display names and our own messages can reach the chat query.
local knownErrors = {
  ["rank update listener unavailable"]=true, ["rank filter owner changed"]=true,
  ["target refresh refused"]=true, ["grid layout is suspended"]=true,
  ["grid control point is not ready"]=true, ["grid control point owner changed"]=true,
  ["grid cell scale differs from one"]=true, ["grid cell alpha differs from one"]=true,
  ["grid cell is not shown"]=true, ["target cells are not positioned"]=true,
  ["target display exceeds the preallocated batch"]=true, ["incomplete target group"]=true,
  ["target group artwork refused"]=true, ["target fallback not ready"]=true,
  ["target fallback visibility refused"]=true, ["target fallback picture unavailable"]=true,
  ["target artwork placement refused"]=true, ["grid font unavailable"]=true,
  ["grid template refused"]=true, ["grid membership changed"]=true, ["grid changed"]=true,
  ["grid layer unavailable"]=true, ["grid frame level changed"]=true, ["grid frame strata changed"]=true,
  ["target cells moved"]=true, ["grid owner changed"]=true, ["row commit restricted"]=true,
  ["group replaced during construction"]=true, ["group frame unavailable"]=true,
  ["group frame changed"]=true, ["group frame already owned"]=true,
}

local function PublicError(err)
  if issecretvalue(err) or type(err) ~= "string" then return end
  local message = err:match(":%d+: (.*)$") or err
  if knownErrors[message] then return message end
  -- For an unexpected error keep only a source location in our renderer.
  local file, line = err:match("(SecretAura[%a]+%.lua):(%d+)")
  if file == "SecretAuraSingle.lua" or file == "SecretAuraSharedRow.lua" or file == "SecretAuraSharedEligibility.lua" then
    return file .. ":" .. line
  end
end

local function Exclude(group, reason, member, err)
  if excluded[group] then return end
  if group.regionType == "dynamicgroup" and group.grow == "GRID" then
    local detail = PublicError(err)
    if detail then reason = reason .. " / " .. detail end
    if type(member) == "string" then reason = reason .. " (" .. member .. ")" end
    excluded[group] = reason
  else
    excluded[group] = reason or true
  end
end

local function FirstFallback(data, reason)
  if suspended or not data or not data.parent or firstFallback[data] then return end
  local entry = data.triggers and data.triggers[1]
  local t = entry and entry.trigger
  if t and t.type == "secretAura" and t.unit == "target" and t.debuffType == "HARMFUL" then
    local group = WeakAuras.GetData(data.parent)
    if group and group.regionType == "dynamicgroup" and group.parent and group.grow == "GRID" then
      fallbackOrder = fallbackOrder + 1
      firstFallback[data] = {reason = reason, order = fallbackOrder}
    end
  end
end

local function WatchPendingNames(owner, groupKey, ids)
  local names = Private.PendingAuraSpellNames(ids)
  if not names then return end
  assert(Private.OnSameNameScanned, "rank update listener unavailable")
  owner.pendingNames, owner.rankIDs, owner.groupKey = names, ids, groupKey
  for name in pairs(names) do
    local watchers = nameWatchers[name] or {}
    watchers[owner] = true
    nameWatchers[name] = watchers
  end
end

local function ForgetPendingNames(owner)
  pendingRankUpdates[owner] = nil
  if not owner.pendingNames then return end
  for name in pairs(owner.pendingNames) do
    local watchers = nameWatchers[name]
    watchers[owner] = nil
    if not next(watchers) then nameWatchers[name] = nil end
  end
  owner.pendingNames, owner.rankIDs, owner.groupKey = nil, nil, nil
end

local function SameIDs(a, b)
  for id in pairs(a) do if not b[id] then return false end end
  for id in pairs(b) do if not a[id] then return false end end
  return true
end

local function RefreshRankFilter(owner)
  local row = owner.row
  local entry = Private.regions[owner.data.id]
  assert((owners[owner.region] == owner or (row.late or row.recovering or owner.inactive) and row.members[owner.region] == owner) and entry and entry.region == owner.region
    and WeakAuras.GetData(owner.data.id) == owner.data, "rank filter owner changed")
  local filters = Display.RawCandidateFilters(owner.data)
  if not SameIDs(owner.rankIDs, filters.includeSpellIDs) then
    if row.plan.target then
      -- Both views use the same expanded ranks, including a late spell scan.
      row.container:SetAuraGroupCandidateFilters(owner.groupKey, filters)
      row.container:SetAuraSlotCandidateFilters(owner.fallbackKey, filters)
    elseif not row.slots then
      if not owner.pet and not row.mixedOnly then row.container:SetAuraGroupCandidateFilters(owner.groupKey, filters) end
      if owner.main then
        if owner.main ~= row.container then owner.main:SetAuraGroupCandidateFilters(owner.groupKey, filters) end
        owner.measure:SetAuraGroupCandidateFilters(owner.groupKey, filters)
      end
    else row.container:SetAuraSlotCandidateFilters(owner.groupKey, filters) end
    owner.rankIDs = filters.includeSpellIDs
  end
  if not next(owner.pendingNames) then owner.pendingNames, owner.rankIDs, owner.groupKey = nil, nil, nil end
  if not row.slots then QueueFlow(row)
  elseif row.late and row.parked then QueueLate(row.late)
  elseif not row.complete then Commit(row) end
end

local function RunRankUpdate()
  updateScheduled = false
  if not Restricted() then
    local owner = next(pendingRankUpdates)
    if owner then
      pendingRankUpdates[owner] = nil
      if not owner.row.dead then
        local ok, err = pcall(RefreshRankFilter, owner)
        if not ok then Stop(owner.row, nil, "rank filter update", owner.data.id, err) end
      end
    end
    if next(pendingRankUpdates) then
      updateScheduled = true
      C_Timer.After(0, RunRankUpdate)
    end
  end
  UpdateEvents()
end

local function ScheduleRankUpdate()
  if not updateScheduled and next(pendingRankUpdates) and not Restricted() then
    -- One native filter setter can refresh an entire container. Bound a
    -- large batch of discovered names to one member per rendered frame.
    updateScheduled = true
    C_Timer.After(0, RunRankUpdate)
  end
end

local function RankNamesReady(names)
  if not next(nameWatchers) then return end
  for name in pairs(names) do
    local watchers = nameWatchers[name]
    if watchers then
      nameWatchers[name] = nil
      for owner in pairs(watchers) do
        owner.pendingNames[name] = nil
        pendingRankUpdates[owner] = true
      end
    end
  end
  if next(pendingRankUpdates) then
    ScheduleRankUpdate()
    UpdateEvents()
  end
end
if Private.OnSameNameScanned then Private.OnSameNameScanned(RankNamesReady) end

-- Pace physical list refreshes across rows. Row removal unlinks the pending
-- job immediately, including while combat or a loading screen has paused it.
local function CancelRepair(row)
  if not row.repairDue then return end
  if row.repairPrev then row.repairPrev.repairNext = row.repairNext else firstRepair = row.repairNext end
  if row.repairNext then row.repairNext.repairPrev = row.repairPrev else lastRepair = row.repairPrev end
  row.repairPrev, row.repairNext, row.repairDue = nil, nil, nil
end

local QueueRepairTimer

local function RunRepair()
  repairTimer = nil
  local row = firstRepair
  if row and worldReadyAt and not Restricted() and GetTime() >= math.max(row.repairDue, worldReadyAt) then
    CancelRepair(row)
    if not row.dead and row.complete then
      local ok, accepted = pcall(Display.RequestBoundAuraRefresh, row.mixed and row.extra[4] or row.container, "player", "player", true, true)
      if not ok or accepted ~= 1 then Stop(row, nil, "border refresh refused") end
    end
  end
  QueueRepairTimer()
  UpdateEvents()
end

QueueRepairTimer = function()
  if not repairTimer and firstRepair and worldReadyAt and not Restricted() then
    local delay = math.max(0.05, math.max(firstRepair.repairDue, worldReadyAt) - GetTime())
    repairTimer = C_Timer.NewTimer(delay, RunRepair)
  end
end

local function QueueRepair(row)
  if row.repairDue then return end
  row.repairDue, row.repairPrev = GetTime() + settle, lastRepair
  if lastRepair then lastRepair.repairNext = row else firstRepair = row end
  lastRepair = row
  QueueRepairTimer()
end

-- A restricted frame can refuse the method lookup before the call starts.
local function FrameAction(frame, method, ...)
  frame[method](frame, ...)
end

local function FinishRetirement(row)
  -- A refused Hide and a refused disable can coincide in combat. Keep
  -- ownership until one of them succeeds, so stock cannot overlap the row.
  local hidden = not row.viewport or pcall(FrameAction, row.viewport, "Hide")
  local muted = hidden or ((row.slots or row.extra) and pcall(FrameAction, row.viewport, "SetAlpha", 0))
  -- If both ways of hiding the row failed, keep both halves together.
  if row.extra and not muted then blockedGroups[row.id] = row; return end
  -- Without a successful mute, clearing a grid reader would show all
  -- its fallback pictures. Retain ownership and retry at restriction end.
  local disabled = not row.container or (muted or not row.slots)
    and pcall(FrameAction, row.container, "SetEnabled", false)
  if row.extra then
    for _, reader in pairs(row.extra) do
      if not pcall(FrameAction, reader, "SetEnabled", false) then disabled = false end
    end
  end
  -- Unassigned grid art lives outside the native reader. Disabling that
  -- reader alone would still leave the grey pictures on screen.
  if muted or (disabled and not row.slots) then
    if blockedGroups[row.id] == row then blockedGroups[row.id] = nil end
    local restore = row.members
    row.members = nil
    if restore then
      for region, owner in pairs(restore) do
        if owners[region] == owner then owners[region] = nil end
      end
      for _, owner in pairs(restore) do
        local live = not owner.released and IsLive(owner)
        if owner.taken then
          local restored = Display.RestoreTargetOrdinary(owner.region, owner.data, live)
          if live and not restored then Display.SharedRowRestore(owner.region, owner.data) end
        elseif not row.promotion and live then
          Display.SharedRowRestore(owner.region, owner.data)
        end
      end
    end
    for region, request in pairs(row.waiting or {}) do
      waiting[region] = nil
      if IsLive(request) then Display.SharedRowRestore(region, request.data) end
    end
    row.waiting = nil
  else
    blockedGroups[row.id] = row
  end
  if disabled and row.container and pcall(Display.RetireFrame, row.container) then row.container = nil end
  if disabled and row.extra then
    for i, reader in pairs(row.extra) do
      if pcall(Display.RetireFrame, reader) then row.extra[i] = nil end
    end
    if not next(row.extra) then row.extra = nil end
  end
  if row.extra then return end
  if row.joint then
    if row.container or not pcall(Display.RetireFrame, row.joint) then return end
    row.joint = nil
  end
  if hidden and not row.container and row.viewport and pcall(Display.RetireFrame, row.viewport) then row.viewport = nil end
  if not row.container and not row.viewport then retiring[row] = nil end
end

Stop = function(row, skip, reason, member, err)
  if not row then return end
  local owner = skip and owners[skip]
  if owner and owner.row == row then owner.released = true end
  if row.dead then return end
  row.dead = true
  if row.recovering then recovery.cancel(row.recovering) end
  if row.late then ClearLate(row.late); row.late = nil end
  CancelRepair(row)
  targetRows[row], petRows[row] = nil, nil
  for region, owner in pairs(row.members) do
    ForgetPendingNames(owner)
    if region.faSharedTargetOwner == owner then region.faSharedTargetOwner = nil end
  end
  if not row.complete then constructing = constructing - 1 end
  if row.host and hosts[row.host] == row then
    if row.plan.target then row.host.faCheckTargetGridLayout = nil end
    row.host.faSharedAuraRowMembers = nil
    hosts[row.host] = nil
  end
  row.host = nil
  rows[row.id] = nil
  if row.slots then
    local stage = row.complete and "shared reader stopped: " or "shared reader setup stopped: "
    if row.failureReason then reason = reason .. " / " .. row.failureReason end
    Exclude(row.group, stage .. reason, row.failureMember or member, err)
  else
    -- A non-grid row only retains the existing reason string. Never keep
    -- a frame, member, client error or extra record for a status request.
    excluded[row.group] = reason or true
  end
  for _, id in ipairs(row.ancestors) do
    local children = byAncestor[id]
    children[row] = nil
    if not next(children) then byAncestor[id] = nil end
  end
  for _, context in ipairs(row.callbacks) do
    context.owner, context.container = nil, nil
    for _, native in ipairs(context.buttons) do native.previewRowOwner = nil end
    context.row, context.region, context.data, context.style, context.buttons = nil, nil, nil, nil, nil
  end
  row.callbacks, row.indices, row.group, row.plan, row.ancestors = nil, nil, nil, nil, nil
  if row.timeout then row.timeout:Cancel(); row.timeout = nil end
  retiring[row] = true
  FinishRetirement(row)
  UpdateEvents()
end

-- If even our public visibility parent cannot be changed, retire the row
-- through the normal ownership path and recover its ordinary displays.
function Display.UpdateSharedTargetFallback(owner)
  if not Display.RefreshSharedTargetFallback(owner) then
    Stop(owner.row, nil, "target fallback visibility refused", owner.data.id)
  end
end

-- The target token can name a different unit without a UNIT_AURA. Match
-- the ordinary explicit refresh once per reader. Its native ID filters
-- already register both units' UNIT_FLAGS and UNIT_FACTION events.
local function TargetVisibility(row)
  local exists = Display.SingleUnitExists(Display.GetSavedTrigger(row.plan.members[1]))
  if row.targetExists ~= exists then
    row.viewport:SetAlpha(exists and 1 or 0)
    row.targetExists = exists
  end
end

local function TargetChanged(row)
  TargetVisibility(row)
  local accepted = Display.RequestBoundAuraRefresh(row.container, "target", "target", true, true)
  assert(accepted == 1, "target refresh refused")
end

local function ResumeAfterRestrictions()
  if recovery.waiting then recovery.run() end
  Display.FrameReaderRetry()
  for row in pairs(retiring) do FinishRetirement(row) end
  for late in pairs(afterCombat) do afterCombat[late] = nil; QueueLate(late) end
  ScheduleRankUpdate()
  QueueRepairTimer()
end

local function RefreshPet(row)
  for i = 2, 3 do
    assert(Display.RequestBoundAuraRefresh(row.extra[i], "pet", "pet", true, true) == 1, "pet refresh refused")
  end
end

local function OnEvent(_, event, unit)
  if event == "UNIT_PET" or event == "PLAYER_ENTERING_WORLD" then
    if event == "UNIT_PET" and (issecretvalue(unit) or unit ~= "player") then return end
    for row in pairs(petRows) do
      local ok, err = pcall(RefreshPet, row)
      if not ok then Stop(row, nil, event, nil, err) end
    end
    if event == "UNIT_PET" then return end
  end
  if event == "PLAYER_TARGET_CHANGED" or event == "PLAYER_ENTERING_WORLD" then
    for row in pairs(targetRows) do
      local ok, err = pcall(TargetChanged, row)
      if not ok then Stop(row, nil, event, nil, err) end
    end
    if event == "PLAYER_TARGET_CHANGED" then return end
  end
  if event == "PLAYER_ENTERING_WORLD" then
    worldReadyAt = GetTime() + settle
    if recoveryEvents and not Restricted() then ResumeAfterRestrictions() end
  elseif event == "PLAYER_LEAVING_WORLD" then
    worldReadyAt = nil
  elseif event == "UI_SCALE_CHANGED" or event == "DISPLAY_SIZE_CHANGED" then
    Display.FrameReaderReset(event)
    for _, row in pairs(rows) do Stop(row, nil, event) end
  elseif Restricted() then
    for _, row in pairs(rows) do
      if row.late then afterCombat[row.late] = true
      elseif not row.complete and row.slots then Stop(row, nil, "restrictions began during setup") end
    end
  else
    ResumeAfterRestrictions()
  end
  UpdateEvents()
end

UpdateEvents = function()
  local needScale = next(rows) ~= nil or Display.FrameReaderActive()
  local needBuild = constructing > 0
  local needRecovery = recovery.waiting or Display.FrameReaderOwed() or next(retiring) ~= nil or next(pendingRankUpdates) ~= nil or firstRepair ~= nil or next(afterCombat) ~= nil
  local needTarget = next(targetRows) ~= nil
  local needPet = next(petRows) ~= nil
  local needWorld = watchWorld or needTarget or needRecovery or needPet
  if scaleEvents == needScale and buildEvents == needBuild and recoveryEvents == needRecovery
    and worldEvents == needWorld and targetEvents == needTarget and petEvents == needPet then return end
  if not events then
    events = CreateFrame("Frame")
    events:SetScript("OnEvent", OnEvent)
  end
  local function listen(name, enabled)
    if enabled then events:RegisterEvent(name) else events:UnregisterEvent(name) end
  end
  if petEvents ~= needPet then listen("UNIT_PET", needPet); petEvents = needPet end
  if targetEvents ~= needTarget then
    listen("PLAYER_TARGET_CHANGED", needTarget)
    targetEvents = needTarget
  end
  if worldEvents ~= needWorld then
    listen("PLAYER_ENTERING_WORLD", needWorld)
    listen("PLAYER_LEAVING_WORLD", needWorld)
    worldEvents = needWorld
  end
  if scaleEvents ~= needScale then
    listen("UI_SCALE_CHANGED", needScale)
    listen("DISPLAY_SIZE_CHANGED", needScale)
  end
  if buildEvents ~= needBuild then listen("PLAYER_REGEN_DISABLED", needBuild) end
  if recoveryEvents ~= needRecovery then listen("PLAYER_REGEN_ENABLED", needRecovery) end
  if (buildEvents or recoveryEvents) ~= (needBuild or needRecovery) then
    listen("ADDON_RESTRICTION_STATE_CHANGED", needBuild or needRecovery)
  end
  scaleEvents, buildEvents, recoveryEvents = needScale, needBuild, needRecovery
end

local function Geometry(group, region, data)
  local width, height = Display.Dimensions(data)
  local px = Display.CarrierPixelScale(region)
  assert(px and px > 0, "row scale unavailable")
  local w, h = Display.CarrierIconDimensions(region, width, height)
  local spacing = Display.FlowSpacing(group, region, width) + width - w
  local limit = Display.FlowLimit(data)
  assert(limit and limit >= 1 and w > 0 and h > 0 and w + spacing > 0, "unsupported row geometry")
  return w, h, spacing, limit, px, height
end

-- The mixed layout uses different cell sizes and no wrap. Keep its
-- measured lists separate from the single, clipped player-only view.
-- Only one view can be enabled. Both are bounded by saved child count.
local function ExtraReader(row, data, unit, measure)
  local reader, accepted = Display.CreateAuraContainer(row.viewport, data, true, measure and "measure" or "pet row")
  row.extra[#row.extra+1] = reader
  assert(accepted, "native layout template refused")
  reader:Hide()
  reader:SetEnabled(false)
  reader.faOwnerId = row.group.id
  if reader.SetRoundLayoutToNearestPixel then reader:SetRoundLayoutToNearestPixel(false) end
  reader:SetAuraProcessingPolicy(CustomAuraContainerAuraProcessingPolicy.None)
  reader:SetUnit(unit)
  reader:SetFlowLayoutAxis(AnchorUtil.FlowLayoutAxis.Horizontal)
  reader:SetFlowLayoutAnchorPoint(measure and "TOPRIGHT" or "TOPLEFT")
  reader:SetFlowLayoutGrowthDirection(measure and AnchorUtil.FlowDirection.Left or AnchorUtil.FlowDirection.Right, AnchorUtil.FlowDirection.Down)
end

local function Configure(row, region, data)
  local w, h, spacing, limit, px, height = Geometry(row.group, region, data)
  row.growth = Display.FlowGrowthKey(row.group)
  row.centred = row.growth == "CENTER_HORIZONTAL"
  row.corner = row.growth == "LEFT" and "TOPRIGHT" or "TOPLEFT"
  if row.centred then
    -- The stock capped row switches to a fixed rounded left edge once it
    -- overflows. A wrapped native line has the same width both at and above
    -- the cap. Share only if both starts cover the same physical pixels.
    local gapPx = math.floor(spacing * px + 0.5)
    local stepPx = math.floor((w + spacing) * px + 0.5)
    -- The old half-step lists round down on odd pixel widths. Center
    -- the native line as a whole and keep tiny legacy cells ordinary.
    if row.plan.legacy and stepPx <= limit + 1 then
      assert(row.plan.petTail, "small legacy cell")
      row.mixedOnly = true
    end
    local width = Display.Dimensions(data)
    local capLengthPx = (limit - 1) * stepPx + width * px
    local nativeLeft = math.floor(0.25 + math.floor(gapPx / 2) - limit * stepPx / 2 + 0.5)
    if nativeLeft ~= -math.floor(capLengthPx / 2 + 0.501) then
      assert(row.plan.petTail, "centred overflow would shift a pixel")
      row.mixedOnly = true
    end
  end
  row.width, row.height, row.spacing, row.limit, row.px, row.authoredHeight = w, h, spacing, limit, px, height
  local parent = Private.regions[row.group.id]
  local viewport = CreateFrame("Frame", nil, parent and parent.region or UIParent, "DisableUntrustedLayoutScriptsTemplate")
  row.viewport = viewport
  viewport:Hide()
  viewport:EnableMouse(false)
  if viewport.SetRoundLayoutToNearestPixel then viewport:SetRoundLayoutToNearestPixel(false) end
  viewport:SetClipsChildren(true)
  local container, accepted = Display.CreateAuraContainer(viewport, data, true, "shared row")
  row.container = container
  assert(accepted, "native layout template refused")
  container:SetEnabled(false)
  container.faOwnerId = row.group.id
  if container.SetRoundLayoutToNearestPixel then container:SetRoundLayoutToNearestPixel(false) end
  container:SetAuraProcessingPolicy(CustomAuraContainerAuraProcessingPolicy.None)
  container:SetUnit("player")
  container:SetFlowLayoutAxis(AnchorUtil.FlowLayoutAxis.Horizontal)
  container:SetFlowLayoutAnchorPoint(row.corner)
  local horizontal = row.growth == "LEFT" and AnchorUtil.FlowDirection.Left or AnchorUtil.FlowDirection.Right
  container:SetFlowLayoutGrowthDirection(horizontal, AnchorUtil.FlowDirection.Down)
  container:SetFlowLayoutPadding(0, 0, 0, 0)
  local span = w + (limit - 1) * (w + spacing)
  row.wrapSize = span + (w + spacing) / 2
  container:SetFlowLayoutMaximumLineSize(row.wrapSize)
  if row.plan.petTail then
    -- An authored icon can differ from a whole-pixel button at fractional
    -- scales. Reuse its pool whenever the two art boxes agree. Never
    -- resize, restyle or read a live aura button when a member changes.
    local authored = Display.Dimensions(data)
    row.sameArt = not row.mixedOnly and math.abs(authored - w) < 0.0001 and math.abs(height - h) < 0.0001
  end
end

local function CheckGeometry(row, region, data)
  local w, h, spacing, limit, px, authoredHeight = Geometry(row.group, region, data)
  assert(w == row.width and h == row.height and spacing == row.spacing and limit == row.limit
    and px == row.px and authoredHeight == row.authoredHeight, "mixed row geometry")
end

local function BuildButton(context, button)
  local container = context.container or context.row.container
  button:SetPoint(context.row.corner, container, context.row.corner, 0, 0)
  local native = Display.BuildNativeButton(container, button, false)
  -- Legacy leftward lists round the placement interval but give the
  -- artwork its authored size for cropping, borders and text.
  if context.row.growth ~= "LEFT" and not context.container then native.previewRowOwner = context.region end
  context.buttons[#context.buttons + 1] = native
  context.style(native, context.data, context.region)
end

local function InstallView(row, owner, mixed)
  local region, data, index, style = owner.region, owner.data, owner.index, row.style
  local trigger = Display.GetTrigger(data)
  local method, direction = Display.SortOrder(data, trigger)
  if row.centred and not row.hasBorder then
    for _, element in ipairs(data.subRegions or {}) do
      if element.type == "subborder" and element.border_visible ~= false and (element.border_alpha or 1) > 0
          and (not element.border_color or (element.border_color[4] or 1) > 0) then
        row.hasBorder = true
        break
      end
    end
  end
  local cap = Display.MaxAuras(data)
  assert(cap >= 1 and cap <= 10, "display exceeds the preallocated batch")
  local lineGap = Display.SharedRowWrapSpacing
  local groupKey = "member"..index
  local filters = Display.RawCandidateFilters(data)
  local layout = {layoutIndex = index, elementWidth = row.width, elementHeight = row.height,
    elementSpacing = row.spacing, groupSpacing = 0, lineSpacing = lineGap, groupLineSpacing = lineGap}
  if mixed then
    local pet = owner.pet
    owner.main = pet and row.extra[2] or row.extra[4] or row.container
    owner.measure = pet and row.extra[3] or row.extra[1]
    -- Ordinary compact lists keep one UI unit at the end even when empty.
    layout.elementWidth, layout.elementSpacing = row.width + row.spacing + 1, -1
    local half, height = row.half + 1, row.authoredHeight
    local initialized = 0
    owner.measure:AddAuraGroup(groupKey, Display.FilterString(trigger), {
      candidateFilters = filters, maxFrameCount = cap,
      layout = {layoutIndex = index, elementWidth = half, elementHeight = row.authoredHeight, elementSpacing = -1},
      initializeFrame = function(button)
        button:SetSize(half, height)
        button:SetAlpha(0)
        button:EnableMouse(false)
        initialized = initialized + 1
      end,
    })
    assert(initialized >= cap, "incomplete measurement group")
    if Private.loaded[data.id] ~= true then
      owner.measure:SetAuraGroupEnabled(groupKey, false)
      owner.pairOff = true
    end
    if row.sameArt and not pet then
      owner.pairLayout = layout
      return
    end
  elseif row.sameArt then
    owner.soloLayout = layout
  end
  local context = {row=row, region=region, data=data, style=style, buttons={}, container=mixed and owner.main or nil}
  row.callbacks[#row.callbacks + 1] = context
  local container = context.container or row.container
  container:AddAuraGroup(groupKey, Display.FilterString(trigger), {
    candidateFilters = filters, maxFrameCount = cap,
    sortMethod = method, sortDirection = direction,
    layout = layout,
    initializeFrame = function(button)
      if not context.row or context.failed then return end
      -- A native callback refusal need not propagate through AddAuraGroup.
      if not pcall(BuildButton, context, button) then context.failed = true end
    end,
  })
  assert(not context.failed and #context.buttons >= cap, "incomplete native group")
  if Private.loaded[data.id] ~= true then
    container:SetAuraGroupEnabled(groupKey, false)
    if not mixed then owner.soloOff = true end
  end
  if not owner.watching and Display.UsesRankSpellIDs(trigger) then
    owner.watching = true
    WatchPendingNames(owner, groupKey, filters.includeSpellIDs)
  end
end

-- A Dynamic Group owns the public control points. The shared host follows
-- the group, while every button follows its own member at its original size.
local function GridParent(host, region, data, inherited, checkLayout)
  local points = host.controlledChildren[data.id]
  local cp = points and points[""]
  local entry = cp and cp.regionData
  if not inherited and host:IsSuspended() then error("grid layout is suspended") end
  if not entry then error("grid control point is not ready") end
  if entry.data ~= data or entry.region ~= region or entry.parent ~= host or entry.controlPoint ~= cp
    or region:GetParent() ~= cp or cp:GetParent() ~= host then error("grid control point owner changed") end
  if cp:GetScale() ~= 1 or region:GetScale() ~= 1 then error("grid cell scale differs from one") end
  if cp:GetAlpha() ~= 1 or region:GetAlpha() ~= 1 then error("grid cell alpha differs from one") end
  local shown = ExplicitlyShown(cp)
  if not region.toShow or not ExplicitlyShown(region) then error("grid cell is not shown") end
  -- Only an explicit false from our own control point is repairable.
  if not shown and not (checkLayout and shown == false) then error("grid cell is not shown") end
  return shown
end

-- A child can be removed while its whole parent is invisible without a
-- second OnHide. Recheck the control points on the next parent show.
local function CheckGridShow(viewport)
  local row = hosts[viewport:GetParent()]
  if not row or row.viewport ~= viewport or row.dead or row.parked then return end
  for _, owner in ipairs(row.indices) do
    local region = owner.region
    if not owner.inactive then
      if not IsLive(owner) then Stop(row, nil, "member changed while hidden", owner.data.id); return end
      local ok, err = pcall(GridParent, row.host, region, owner.data, true)
      if not ok then Stop(row, nil, "group shown", owner.data.id, err); return end
    end
  end
end

-- Relative positions come from the Dynamic Group's own placement of equal
-- sized cells. No native aura frame or assignment is inspected.
local function TargetOffset(row, host, data)
  local origin = host.controlledChildren[row.plan.members[1].id][""].regionData
  local cell = host.controlledChildren[data.id][""].regionData
  if not origin.shown or not cell.shown then
    row.failureMember = not origin.shown and row.plan.members[1].id or data.id
    error("target cells are not positioned")
  end
  return cell.xOffset - origin.xOffset, cell.yOffset - origin.yOffset
end

local function TargetPlacementMatches(row, host)
  for region, owner in pairs(row.members) do
    local x, y = TargetOffset(row, host, owner.data)
    if x ~= owner.offsetX or y ~= owner.offsetY or region:GetFrameStrata() ~= owner.strata
      or region:GetFrameLevel() ~= owner.level then return false, owner.data.id end
  end
  return true
end

local function AfterTargetLayout(host)
  local row = hosts[host]
  if row and row.complete and not row.parked and not row.dead and row.plan.target then
    local ok, stable, member = pcall(TargetPlacementMatches, row, host)
    if not ok then Stop(row, nil, "after layout", nil, stable)
    elseif not stable then Stop(row, nil, "cell position or layer changed", member) end
  end
end

local function InstallTargetCell(row, owner, index, trigger, filters)
  local container, data = row.container, owner.data
  local key = "cell"..index
  local fallbackKey = "fallback"..index
  local width, height = Display.Dimensions(data)
  local method, direction = Display.SortOrder(data, trigger)
  local filter = Display.FilterString(trigger)
  local cap = Display.MaxAuras(data)
  assert(cap >= 1 and cap <= 10, "target display exceeds the preallocated batch")
  local context = {owner = owner, buttons = {}}
  row.callbacks[#row.callbacks + 1] = context
  local count, failed, cause = 0, false, nil
  -- A separate native group retains each display's sort, cap and duplicate
  -- matches. Start each group on the same line origin; each button's art
  -- adds its own cell offset. The client still positions subsequent matches.
  container:AddAuraGroup(key, filter, {
    candidateFilters=filters, sortMethod=method, sortDirection=direction, maxFrameCount=cap,
    layout={layoutIndex=index, elementWidth=width, elementHeight=height,
      elementSpacing=(data.blizzardAuraDisplay or {}).spacing or 6,
      forceNewLine=true, groupLineSpacing=-height},
    initializeFrame=function(button)
      local current = context.owner
      if current and not failed then
        local ok, err = pcall(Display.SharedTargetGroupButton, button, current.row, current)
        if ok then count = count + 1 else failed, cause = true, PublicError(err) end
      end
    end,
  })
  if failed then error(cause or "target group artwork refused", 0) end
  assert(count >= cap, "incomplete target group")
  local built
  container:AddAuraSlot(fallbackKey, filter, {
    candidateFilters=filters, sortMethod=method, sortDirection=direction,
    initializeFrame=function(button)
      local current = context.owner
      if current and built == nil then
        local ok, err = pcall(Display.SharedTargetFallbackButton, button, current.row, current)
        built = ok
        if not ok then cause = PublicError(err) end
      end
    end,
  })
  if not built then error(cause or "target fallback not ready", 0) end
  if Display.UsesRankSpellIDs(trigger) then
    owner.fallbackKey = fallbackKey
    WatchPendingNames(owner, key, filters.includeSpellIDs)
  end
end

local function InstallSlot(row, owner, index)
  local region, data = owner.region, owner.data
  local host = Private.regions[row.id].region
  GridParent(host, region, data)
  if row.plan.target then owner.offsetX, owner.offsetY = TargetOffset(row, host, data) end
  if not row.container then
    local viewport = CreateFrame("Frame", nil, host, "DisableUntrustedLayoutScriptsTemplate")
    row.viewport = viewport
    viewport:Hide()
    viewport:EnableMouse(false)
    viewport:SetAllPoints(host)
    viewport:SetScript("OnShow", CheckGridShow)
    local container, accepted = Display.CreateAuraContainer(viewport, data, true, row.plan.target and "shared target grid" or "shared grid")
    row.container = container
    assert(accepted, "grid template refused")
    container:SetEnabled(false)
    container.faOwnerId = row.id
    container:SetAuraProcessingPolicy(CustomAuraContainerAuraProcessingPolicy.None)
    if row.plan.target then
      local first = Private.regions[row.plan.members[1].id].region
      container:SetPoint("TOPLEFT", first, "TOPLEFT")
      container:SetUnit("target")
      container:SetFlowLayoutAxis(AnchorUtil.FlowLayoutAxis.Horizontal)
      container:SetFlowLayoutAnchorPoint("TOPLEFT")
      container:SetFlowLayoutGrowthDirection(AnchorUtil.FlowDirection.Right, AnchorUtil.FlowDirection.Down)
      container:SetFlowLayoutPadding(0, 0, 0, 0)
      container:SetFlowLayoutMaximumLineSize(nil)
    else
      container:SetPoint("TOPLEFT", viewport, "TOPLEFT")
      container:SetUnit("player")
    end
  end
  local trigger, key = Display.GetTrigger(data), "cell"..index
  local filters = Display.RawCandidateFilters(data)
  if row.plan.target then return InstallTargetCell(row, owner, index, trigger, filters) end
  local built
  owner.cellKey = key
  row.container:AddAuraSlot(key, Display.FilterString(trigger), {
    candidateFilters=filters, sortMethod=Display.SortOrder(data, trigger),
    initializeFrame=function(button)
      if built ~= nil or row.dead then return end
      built = pcall(Display.SharedGridButton, button, row, owner)
    end,
  })
  assert(built, "grid button not ready")
  if Display.UsesRankSpellIDs(trigger) then WatchPendingNames(owner, key, filters.includeSpellIDs) end
end

local function CheckSlots(row, host, resume, checkLayout)
  local plan, reason, member = Display.SharedGridPlan(row.group)
  if not plan then
    row.failureReason, row.failureMember = reason, member
    error("grid membership changed")
  end
  assert(#plan.members == row.count and plan.target == row.plan.target and row.viewport:GetParent() == host, "grid changed")
  local misplaced
  if row.plan.target and not resume then
    local stable, moved = TargetPlacementMatches(row, host)
    if not stable then row.failureMember = moved; error("target cells moved") end
  end
  for i, data in ipairs(plan.members) do
    local owner = row.indices[i]
    local region = owner.region
    local ownershipOK
    if row.late then
      ownershipOK = not owners[region] and Display.CanTakeTargetOrdinary(region, data)
    else
      ownershipOK = owners[region] == owner and not HasOrdinary(region)
    end
    if owner.data ~= data or not ownershipOK or not IsLive(owner) or (resume and not row.late and not owner.resumed) then
      row.failureMember = data.id
      error("grid owner changed")
    end
    if row.plan.target or resume then row.failureMember = data.id end
    if resume then
      local shown = GridParent(host, region, data, false, checkLayout)
      local strata, level = region:GetFrameStrata(), region:GetFrameLevel()
      if issecretvalue(strata) or issecretvalue(level) or not strata or not level then error("grid layer unavailable") end
      if not shown then
        misplaced = true
      elseif strata ~= owner.strata then
        if not checkLayout then error("grid frame strata changed") end
        misplaced = true
      elseif level ~= owner.level then
        if not checkLayout then error("grid frame level changed") end
        misplaced = true
      end
    else
      if region:GetFrameStrata() ~= owner.strata or region:GetFrameLevel() ~= owner.level then
        row.failureMember = data.id
        error("grid owner changed")
      end
      GridParent(host, region, data)
    end
    row.failureMember = nil
    if pendingRankUpdates[owner] then return false end
  end
  if misplaced then return false, true end
  if resume and row.plan.target then
    for _, owner in ipairs(row.indices) do
      local x, y = TargetOffset(row, host, owner.data)
      if x ~= owner.offsetX or y ~= owner.offsetY then
        if checkLayout then return false, true end
        row.failureMember = owner.data.id
        error("target cells moved")
      end
    end
  end
  return true
end


local function PositionPair(row, origin, point, x, y, width)
  local rule = assert(Display.SharedRowClamp(), "centred clamp unavailable")
  local measure, pet, petMeasure = row.extra[1], row.extra[2], row.extra[3]
  measure:SetPoint("TOPRIGHT", origin, point, x, y)
  petMeasure:SetPoint("TOPRIGHT", measure, "TOPLEFT", 1, 0)
  local joint = row.joint
  if not joint then
    joint = CreateFrame("Frame", nil, row.viewport, "DisableUntrustedLayoutScriptsTemplate")
    row.joint = joint
    joint:SetSize(1, 1)
    joint:EnableMouse(false)
  else
    joint:ClearAllPoints()
  end
  local span = (row.limit - 1) * (row.width + row.spacing) + width
  local left = x - (0.25 + math.floor(span * row.px / 2 + 0.501)) / row.px
  local function Cap() joint:SetPoint(rule.capPoint, origin, point, left, y) end
  local function Start() joint:SetPoint(rule.startPoint, petMeasure, "TOPLEFT", 1, 0) end
  if rule.capFirst then Cap(); Start() else Start(); Cap() end
  local player = row.extra[4] or row.container
  row.pairPoint = rule.readPoint
  if row.mixed or not row.sameArt then player:SetPoint("TOPLEFT", joint, rule.readPoint) end
  pet:SetPoint("TOPLEFT", player, "TOPRIGHT", -1, 0)
end

local function PositionFlow(row, group, first, parent)
  -- RechainFlow snaps the first icon's starting point in the old layout.
  local layout = group
  if row.plan.legacy then
    layout = {id=first.data.id, selfPoint=row.centred and "TOP" or row.corner, blizzardFlowGrowth=group.blizzardFlowGrowth,
      blizzardFlowUseLimit=true, blizzardFlowLimit=group.blizzardFlowLimit, blizzardFlowSpacing=0}
  end
  local origin, point, x, y = Display.SharedRowOrigin(layout, first.region, row.authoredHeight)
  assert(origin and point, "group anchor unavailable")
  if row.plan.anchorID or row.plan.externalFrameName then
    local target
    if row.plan.anchorID then
      local entry = Private.regions[row.plan.anchorID]
      target = entry and entry.region
    else
      -- Share only a real frame that the ordinary resolver accepts. The
      -- ordinary path also handles named textures, font strings and targets
      -- that are still loading. Keep the host's existing position-only anchor.
      target = Private.GetSanitizedFrame(row.plan.externalFrameName, true)
    end
    local _, relative = parent.region:GetPoint(1)
    assert(target and not issecretvalue(relative) and relative == target,
      "selected row anchor is still pending")
  end
  if row.viewport:GetParent() ~= parent.region then row.viewport:SetParent(parent.region) end
  assert(Display.SharedRowClip(row.viewport, layout, first.region, first.data), "row clip unavailable")
  row.container:ClearAllPoints()
  if row.extra then
    for _, reader in ipairs(row.extra) do reader:ClearAllPoints() end
    PositionPair(row, origin, point, x, y, Display.Dimensions(first.data))
  end
  if not row.mixedOnly and (not row.mixed or not row.sameArt) then
    row.container:SetPoint(row.centred and "TOP" or row.corner, origin, point, x, y)
  end
  row.positioned, row.positionedPair = first, row.extra ~= nil
  row.origin, row.point, row.x, row.y = origin, point, x, y
end

Commit = function(row, resume, positioned)
  if not row.dead and not row.slots then return SyncFlow(row, resume) end
  if row.dead or row.complete and not resume or row.count < #row.plan.members then return end
  if row.late and Restricted() then QueueLate(row.late); return end
  assert(not Restricted(), "row commit restricted")
  local group = row.group
  assert(WeakAuras.GetData(group.id) == group, "group replaced during construction")
  local first = row.indices[1]
  local parent = Private.regions[group.id]
  assert(parent and parent.region, "group frame unavailable")
  if resume then
    assert(row.host == parent.region and hosts[row.host] == row and row.viewport:GetParent() == row.host,
      "group frame changed")
  else
    assert(not hosts[parent.region], "group frame already owned")
  end
  if row.slots then
    local ready, reposition = CheckSlots(row, parent.region, resume, resume and not positioned and row.parked)
    if reposition then
      -- Only a parked, eligible, non-animated grid can get here. Ask its
      -- own layout to publish the live positions once, before enabling
      -- anything. Repeat every check, including membership and restrictions.
      parent.region:PositionChildren()
      if row.dead or not row.parked or editorOpen then return end
      return Commit(row, true, true)
    end
    if not ready then return end
  end
  if row.plan.target then
    for region, owner in pairs(row.members) do
      row.failureMember = owner.data.id
      if not row.late then
        region.faSharedTargetOwner = owner
        firstFallback[owner.data] = nil
      end
      assert(Display.RefreshSharedTargetFallback(owner), "target fallback visibility refused")
      row.failureMember = nil
    end
    TargetVisibility(row)
  end
  row.container:SetEnabled(true)
  row.container:Show()
  if row.late then
    -- The shared reader is enabled behind a hidden viewport. An exception
    -- at any point here restores each original that we have touched.
    for _, owner in ipairs(row.indices) do
      row.failureMember = owner.data.id
      owner.taken = true
      assert(Display.TakeTargetOrdinary(owner.region, owner.data), "ordinary reader handover refused")
      owners[owner.region] = owner
    end
    row.failureMember = nil
    if row.plan.target then
      for region, owner in pairs(row.members) do
        region.faSharedTargetOwner = owner
        firstFallback[owner.data] = nil
      end
    end
  end
  row.viewport:Show()
  row.complete = true
  row.host = parent.region
  hosts[row.host] = row
  row.host.faSharedAuraRowMembers = row.count
  if row.late then ClearLate(row.late); row.late = nil end
  if row.plan.target then
    row.host.faCheckTargetGridLayout = AfterTargetLayout
    targetRows[row] = true
  end
  if row.hasBorder then QueueRepair(row) end
  if resume then row.parked = nil else constructing = constructing - 1 end
  if row.timeout then row.timeout:Cancel(); row.timeout = nil end
  UpdateEvents()
end

-- The native cell and its grey fallback have different parents. Change
-- both together. An already-installed personal cell can go quiet without
-- waking every sibling's ordinary reader, even on a restricted load scan.
local function SetPlayerCell(owner, enabled)
  local row = owner.row
  if enabled then
    assert(IsLive(owner) and not HasOrdinary(owner.region), "grid owner changed")
    GridParent(row.host, owner.region, owner.data)
    local strata, level = owner.region:GetFrameStrata(), owner.region:GetFrameLevel()
    assert(not issecretvalue(strata) and not issecretvalue(level) and strata == owner.strata and level == owner.level,
      "grid layer unavailable")
  end
  row.container:SetAuraSlotEnabled(owner.cellKey, enabled)
  owner.gridClip:SetShown(enabled)
  owner.inactive = not enabled
  row.hiddenCells = (row.hiddenCells or 0) + (enabled and -1 or 1)
  row.host.faSharedAuraRowMembers = row.count - row.hiddenCells
end

local function QueuePlayerCell(owner)
  if not owner.inactive or owner.wake or owner.row.parked then return end
  owner.wake = true
  C_Timer.After(0, function()
    owner.wake = nil
    local row = owner.row
    if row.dead or row.parked or not owner.inactive or owners[owner.region] ~= owner
      or Private.loaded[owner.data.id] ~= true then return end
    local ok, err = pcall(SetPlayerCell, owner, true)
    if not ok then Stop(row, nil, "restoring grid cell", owner.data.id, err) end
  end)
end

local function OnMemberHide(region)
  if region.faFrameReader and not ExplicitlyShown(region) then Display.FrameReaderVisibility(region,false) end
  local owner = owners[region]
  if owner and owner.inactive then return end
  if owner and owner.row.slots and not owner.row.dead and not owner.row.parked then
    -- UIParent hiding also sends OnHide to all the cells. An intact
    -- control point is still owned and follows its group's visibility.
    local host = Private.regions[owner.row.id]
    if not host then Stop(owner.row, nil, "group frame missing while hiding", owner.data.id); return end
    local ok, err = pcall(GridParent, host.region, region, owner.data, true)
    if not ok then Stop(owner.row, nil, "member hide", owner.data.id, err) end
    return
  end
  if owner and not owner.row.dead and not owner.row.parked and not ExplicitlyShown(region) then
    QueueFlow(owner.row)
  end
end

local function OnMemberShow(region)
  if region.faFrameReader then Display.FrameReaderVisibility(region,true) end
  local owner = owners[region]
  if not owner then
    if region.faLateFlowReady then region.faLateFlowReady() end
    if region.faLateTargetReady then region.faLateTargetReady() end
    return
  end
  if not owner.row.dead and not owner.row.slots then QueueFlow(owner.row); return end
  if owner.inactive then QueuePlayerCell(owner); return end
  if owner.row.dead or owner.row.complete then return end
  local row = owner.row
  if row.count < #row.plan.members or row.commitQueued then return end
  row.commitQueued = true
  C_Timer.After(0, function()
    row.commitQueued = nil
    local ok, err = pcall(Commit, row)
    if not ok then Stop(row, nil, "deferred commit", nil, err) end
  end)
end

local function WatchMember(region)
  if not watched[region] then
    HookMember(region, "OnHide", OnMemberHide)
    HookMember(region, "OnShow", OnMemberShow)
    watched[region] = true
  end
end

-- Stable filters use saved child indices, not the current visible order.
-- Only public region ownership and the load scan decide participation.
-- Never sample a native button, match, timer or measured width.
local function PrepareMember(row, region, data, index)
  local owner = row.indices[index]
  if owner then
    assert(owner.region == region and owner.data == data and (row.recovering or owners[region] == owner), "row member replaced")
    return owner
  end
  assert(not owners[region] and (row.recovering or not HasOrdinary(region)) and not waiting[region], "member already bound")
  if row.container then CheckGeometry(row, region, data) else Configure(row, region, data) end
  owner = {row=row, region=region, data=data, index=index, key="member"..index, pet=index==row.plan.petTail}
  row.indices[index], row.members[region] = owner, owner
  if not row.recovering then owners[region] = owner end
  if not owner.pet and not row.mixedOnly then InstallView(row, owner, false) end
  if row.extra then InstallView(row, owner, true) end
  WatchMember(region)
  return owner
end

local function PrepareMixed(row, first)
  assert(not Restricted(), "mixed row preparation restricted")
  row.half = Display.FlowHalf(first.region, row.width + row.spacing)
  assert(row.half > 0, "small mixed cell")
  row.extra = {}
  ExtraReader(row, first.data, "player", true)
  ExtraReader(row, first.data, "pet", false)
  ExtraReader(row, first.data, "pet", true)
  if not row.sameArt then ExtraReader(row, first.data, "player", false) end
  for _, owner in pairs(row.members) do InstallView(row, owner, true) end
end

local function SwitchReader(reader, enable)
  if not enable then reader:Hide() end
  reader:SetEnabled(enable)
  if enable then reader:Show() end
end

local function SetView(row, mixed, enable)
  if mixed then
    for _, reader in ipairs(row.extra) do SwitchReader(reader, enable) end
    petRows[row] = enable or nil
  end
  if not mixed or row.sameArt then SwitchReader(row.container, enable) end
end

local function EnableMember(row, owner)
  local enabled, changed = owner.wanted, false
  if not owner.pet and (not row.mixed or row.sameArt) then
    -- A newly prepared group starts enabled. Store disabled state so
    -- nil and false are equivalent without issuing a redundant refresh.
    if row.sameArt and (owner.pairPosition == true) ~= row.mixed then
      row.container:SetAuraGroupLayout(owner.key, row.mixed and owner.pairLayout or owner.soloLayout)
      owner.pairPosition = row.mixed
    end
    if (owner.soloOff ~= true) ~= enabled then
      row.container:SetAuraGroupEnabled(owner.key, enabled)
      owner.soloOff = not enabled
      changed = true
    end
  end
  if row.mixed and (owner.pairOff ~= true) ~= enabled then
    if owner.main ~= row.container then owner.main:SetAuraGroupEnabled(owner.key, enabled) end
    owner.measure:SetAuraGroupEnabled(owner.key, enabled)
    owner.pairOff = not enabled
    changed = true
  end
  return changed
end

SyncFlow = function(row, resume)
  if row.dead or row.parked and not resume then return end
  local group, plan = row.group, row.plan
  assert(WeakAuras.GetData(group.id) == group and #group.controlledChildren == #plan.members, "group replaced")
  if resume or row.loadEdited then
    local current = Display.SharedRowPlan(group)
    assert(current and current.legacy == plan.legacy and current.petTail == plan.petTail
      and current.anchorID == plan.anchorID and current.externalFrameName == plan.externalFrameName
      and Display.FlowGrowthKey(group) == row.growth, "row settings changed")
    row.loadEdited = nil
  end
  local parent = Private.regions[group.id]
  assert(parent and parent.region and (not hosts[parent.region] or hosts[parent.region] == row)
    and (not row.host or row.host == parent.region), "group frame changed")
  local count, first, mixed = 0, nil, false
  for i, data in ipairs(plan.members) do
    assert(group.controlledChildren[i] == data.id and data.parent == group.id
      and WeakAuras.GetData(data.id) == data, "row membership changed")
    local owner = row.indices[i]
    local entry = Private.regions[data.id]
    local region = entry and entry.region
    assert(not HasOrdinary(region), "ordinary reader present")
    if not owner and region and Private.loaded[data.id] == false and not Restricted()
        and not (data.load and data.load.use_never) and not (Private.pacedLoads and Private.pacedLoads.queued[data.id]) then
      owner = PrepareMember(row, region, data, i)
    end
    if owner then
      assert(region == owner.region and owners[region] == owner, "stale owner")
      local wanted = Private.loaded[data.id] == true and not owner.released and ExplicitlyShown(region) == true
      if wanted and pendingRankUpdates[owner] and (resume or not owner.live) then wanted = false end
      if wanted then
        if not owner.live or resume then CheckGeometry(row, region, data) end
        first = first or owner
        mixed = mixed or owner.pet
        count = count + 1
      end
      owner.wanted = wanted
    end
  end
  mixed = row.mixedOnly or mixed
  if first and not row.extra and plan.petTail and (mixed or row.indices[plan.petTail]) then
    PrepareMixed(row, first)
  end
  -- Keep an empty row dormant. A batch can release every owner twice.
  -- No disabled reader should receive unit events or layout calls.
  if count == 0 or resume or row.mixed ~= mixed or row.first ~= first then
    if row.showing then
      row.viewport:Hide()
      SetView(row, row.mixed, false)
      row.showing = nil
    end
    CancelRepair(row)
    row.first = nil
  end
  if first then
    if row.sameArt and (row.mixed == true) ~= mixed then
      if mixed then row.container:SetFlowLayoutMaximumLineSize(nil)
      else row.container:SetFlowLayoutMaximumLineSize(row.wrapSize) end
    end
    row.mixed = mixed
    local changed = not row.showing
    if resume or row.positioned ~= first or row.positionedPair ~= (row.extra ~= nil) then
      PositionFlow(row, group, first, parent)
    elseif row.sameArt and row.placedMixed ~= mixed then
      -- Both origins were prepared without combat restrictions. Never
      -- rebuild the clamp, shadow chain or clip as the pet joins/leaves.
      row.container:ClearAllPoints()
      if mixed then row.container:SetPoint("TOPLEFT", row.joint, row.pairPoint)
      else row.container:SetPoint("TOP", row.origin, row.point, row.x, row.y) end
    end
    row.first, row.placedMixed = first, mixed
    for region, owner in pairs(row.members) do
      if EnableMember(row, owner) or owner.live ~= owner.wanted then changed = true end
      owner.live = owner.wanted
    end
    if not row.showing then
      SetView(row, mixed, true)
      row.viewport:Show()
      row.showing = true
    end
    if changed and row.hasBorder then QueueRepair(row) end
  else
    for _, owner in pairs(row.members) do owner.live = false end
  end
  if not row.complete then
    constructing = constructing - 1
    row.complete = true
    row.host = parent.region
    hosts[row.host] = row
    if row.timeout then row.timeout:Cancel(); row.timeout = nil end
  end
  row.count, row.parked = count, nil
  row.host.faSharedAuraRowMembers = count > 0 and count or nil
  UpdateEvents()
end

local function FlushFlow(row)
  row.commitQueued = nil
  if row.dead or row.parked then return end
  local ok, err = pcall(SyncFlow, row)
  if not ok then Stop(row, nil, "row membership update refused", nil, err) end
end

-- Coalesce one load batch (including show, release and both unload calls)
-- into one refresh. There is no work on ordinary flags or aura events.
QueueFlow = function(row)
  if row.recovering then row.recovering.wake(); return end
  if row.dead or row.parked or row.commitQueued then return end
  row.commitQueued = true
  if not row.flush then row.flush = function() FlushFlow(row) end end
  C_Timer.After(0, row.flush)
end

local function JoinFlow(row, region, data, index, style)
  row.style = style
  local owner = PrepareMember(row, region, data, index)
  -- Add measurement groups with the existing paced member jobs. Starting
  -- with an inactive pet must not build every player's mirror in one tick.
  local tail = row.plan.petTail and row.plan.members[row.plan.petTail]
  if tail and not row.extra and (row.mixedOnly or Private.loaded[tail.id] ~= nil and not (tail.load and tail.load.use_never)) then
    PrepareMixed(row, owner)
  end
  owner.released = nil
  QueueFlow(row)
end

-- For simple unit-frame rows the ordinary first live reader owns binding,
-- reserve pacing, reparenting and roster refresh. Other members own separate
-- native groups on that reader. No dependency between different players.
do
  local active = {}
  local stopped = setmetatable({}, {__mode="k"})

  local deferred = {}
  local function Disable(host,key)
    if host:HasAuraGroup(key) then host:SetAuraGroupEnabled(key,false) end
  end

  local function DisableNow(host,key)
    host:SetAuraGroupEnabled(key,false)
  end

  local function SetVisible(host,key,on)
    host:SetAuraGroupEnabled(key,on)
  end

  local function Retire(row,skip)
    local lead = row.lead
    local native = lead.region.blizzardAuraDisplay
    local blocked
    for _,instance in ipairs(native.instances) do
      local keys = instance.frameSelectors
      if keys then
        local host = instance.container
        for key,context in pairs(keys) do
          -- A failed AddAuraGroup may register before reporting failure.
          local ok = pcall(context.complete and DisableNow or Disable,host,key)
          if not ok and not Restricted() and not Display.Busy(host) then
            -- Some clients cannot confirm that an interrupted add is absent.
            -- Retire this pool once, using the normal fresh-build path.
            ok = pcall(host.SetEnabled,host,false)
            if ok then native.rebuildFresh = true; instance.frameAbandoned = true end
          end
          if ok then
            context.member, context.instance = nil,nil
            keys[key] = nil
          else
            blocked = true
          end
        end
        if not next(keys) then instance.frameSelectors = nil end
      end
    end
    -- Never bring a second set up while a forbidden host may still draw the
    -- same spells. Reuse the ordinary unlock and world-entry notifications.
    if blocked then
      deferred[row] = true
      UpdateEvents()
      return
    end
    -- If the row borrowed an unloaded binding, return the dormant pool
    -- before restoring its normal filter. Never reactivate an unloaded icon.
    local region = lead.region
    if region.faFrameBinding then
      region.faFrameBinding = nil
      if not IsLive(lead) then Display.Release(region) end
    end
    for _,instance in ipairs(native.instances) do
      if instance.frameLeadOff or lead.uncertain then
        if pcall(SetVisible,instance.container,"Auras",true) then
          instance.frameLeadOff = nil
        else
          native.rebuildFresh = true
        end
      end
    end
    deferred[row],active[row.group.id] = nil,nil
    for _,m in ipairs(row.list) do
      if m.region and m.region.faFrameReader == row then m.region.faFrameReader = nil end
      if m.region ~= skip and ((m.joined and m ~= lead) or m.retry or m == lead and native.rebuildFresh) then
        Display.SharedRowRestore(m.region,m.data)
      end
    end
    UpdateEvents()
  end

  local function StopFrames(row,skip,reason)
    if not row or row.dead then return end
    row.dead = true
    stopped[row.group] = reason
    row.lead.region.blizzardAuraDisplay.frameSharingStopped = true
    Retire(row,skip)
  end

  -- The first group uses the original Auras key. It can sleep independently too.
  -- Disabled groups release their assignments and take no space.
  local function Toggle(row,m,on)
    if m.visible == on and not m.owed then return end
    m.visible,m.owed = on,nil
    for _,instance in ipairs(row.lead.region.blizzardAuraDisplay.instances) do
      local primary = m == row.lead
      local context = instance.frameSelectors and instance.frameSelectors[m.key]
      if primary and (m.uncertain or (not instance.frameLeadOff) ~= on) or context and context.on ~= on then
        local h = instance.container
        if pcall(SetVisible,h,primary and "Auras" or m.key,on) then
          if primary then instance.frameLeadOff = not on or nil else context.on = on end
        elseif Restricted() or Display.Busy(h) then
          if primary then m.uncertain = true else context.on = nil end
          m.owed,deferred[row] = true,true
        else
          StopFrames(row,nil,"filter toggle refused")
          return
        end
      end
    end
    if m.owed then UpdateEvents() else m.uncertain = nil end
  end

  function Display.FrameReaderOwed()
    return next(deferred) ~= nil
  end

  function Display.FrameReaderRetry()
    for row in pairs(deferred) do
      if row.dead then
        Retire(row)
      else
        deferred[row] = nil
        for _,m in ipairs(row.list) do
          if m.owed and not row.dead then Toggle(row,m,m.visible) end
        end
      end
    end
  end

  local function AnyLive(row,except)
    for _,m in ipairs(row.list) do
      if m ~= except and IsLive(m) then return true end
    end
  end

  -- Hosts are anchored to the unit frames, independent of the icon that
  -- built them. Keep that binding subscribed while other spells use it.
  -- Never keep a binding for an editor preview, replacement or deletion.
  function Display.KeepFrameBinding(region,hidden)
    local row = region.faFrameReader
    if not row or row.dead or row.asleep or row.parked or row.lead.region ~= region then return end
    local lead = row.lead
    -- A state driver can hide an icon before ScanForLoads has run.
    if IsLive(lead) and (not hidden or ExplicitlyShown(region)) then return end
    if not AnyLive(row,lead) or WeakAuras.GetData(lead.data.id) ~= lead.data then return end
    local n = region.blizzardAuraDisplay
    if n and n.active and not n.rebuildFresh and n.data == lead.data then
      region.faFrameBinding = true
      Toggle(row,lead,false)
      return not row.dead
    end
  end

  function Display.FrameReaderVisibility(region,shown)
    local row = region.faFrameReader
    if not row or row.dead or row.parked or row.asleep then return end
    local m = row.members[region]
    if m == row.lead then
      if shown and IsLive(m) then
        region.faFrameBinding = nil
        Toggle(row,m,true)
      elseif not shown and not region.faFrameBinding and IsLive(m) then
        StopFrames(row,nil,"reader hidden")
      end
    elseif m.joined then
      Toggle(row,m,shown and IsLive(m) or false)
    end
  end

  function Display.FrameReaderPause(editor)
    for _,row in pairs(active) do
      if not row.dead then
        if editor and not Restricted() then
          row.parked = true
          local r = row.lead.region
          if r.faFrameBinding then
            r.faFrameBinding = nil
            Display.Release(r)
          end
        else
          StopFrames(row,nil,"editor or restricted login")
        end
      end
    end
  end

  local function SyncFilters(row,loading)
    local lead = row.lead
    for _,m in ipairs(row.list) do
      if m.joined then
        Toggle(row,m,IsLive(m) and (loading or ExplicitlyShown(m.region)) or false)
        if row.dead then return end
      elseif not loading and IsLive(m) then
        Display.SharedRowRestore(m.region,m.data)
      end
    end
    if not IsLive(lead) then
      lead.region.faFrameBinding = true
      if not lead.region.blizzardAuraDisplay.active then
        Display.Activate(lead.region,lead.data)
      end
    end
  end

  function Display.FrameReaderResume()
    for _,row in pairs(active) do
      if row.parked and not row.dead then
        row.parked,row.asleep = nil,nil
        local lead = row.lead
        local n = lead.region.blizzardAuraDisplay
        if not AnyLive(row) then
          row.asleep = true
        elseif n.rebuildFresh or n.data ~= lead.data or (IsLive(lead) and (not n.active or not ExplicitlyShown(lead.region))) then
          StopFrames(row,nil,"reader unavailable on resume")
        else
          SyncFilters(row,false)
        end
      end
    end
  end

  local function Build(m,instance,button)
    local native = Display.BuildNativeButton(instance.container,button,false,nil,true)
    native.region, native.instance = m.region, instance
    m.style(native,m.data,m.region)
  end

  local function Attach(instance,m)
    local host = instance.container
    local context = {count=0,member=m,instance=instance,on=true}
    instance.frameSelectors[m.key] = context
    host:AddAuraGroup(m.key,m.filter,{
      candidateFilters=m.filters,maxFrameCount=m.cap,sortMethod=m.method,sortDirection=m.direction,
      layout=m.layout,
      initializeFrame=function(button)
        if context.failed or not context.member then return end
        local ok = pcall(Build,context.member,context.instance,button)
        if ok then
          context.count = context.count+1
        else
          context.failed = true
          -- A late batch can be created inside a native assignment pass.
          -- Finish that pass before retiring the row, only if it still owns this callback.
          if context.complete then
            local owner = context.member.region.faFrameReader
            if owner and not owner.dead and not owner.recovery then
              owner.recovery = true
              C_Timer.After(0,function()
                if not owner.dead and active[owner.group.id] == owner then
                  StopFrames(owner,nil,"native button refused")
                end
              end)
            end
          end
        end
      end,
    })
    context.complete = true
    if not m.visible then host:SetAuraGroupEnabled(m.key,false); context.on = false end
    assert(not context.failed and context.count >= math.min(m.cap,10), "incomplete frame selector")
  end

  local function InstallFrame(row, instance, member)
    assert(instance.flowContainer and not instance.slotMain and not instance.chained and not instance.independent)
    if not instance.frameSelectors then
      instance.container:SetAuraGroupLayout("Auras",row.lead.layout)
      instance.frameSelectors = {}
      if not row.lead.visible then
        instance.container:SetAuraGroupEnabled("Auras",false)
        instance.frameLeadOff = true
      end
    end
    if member then
      Attach(instance,member)
    else
      for _,m in ipairs(row.list) do
        if m.joined and m ~= row.lead then Attach(instance,m) end
      end
    end
  end

  -- Extra reserve slots are prepared by the same paced job as the first
  -- display. No extra roster subscriptions or per-frame refresh callbacks.
  function Display.FrameReaderReserve(region,instance)
    local row = region.faFrameReader
    if row and not row.dead and row.lead.region == region and not instance.frameSelectors then
      if not pcall(InstallFrame,row,instance) then StopFrames(row,nil,"reserve refused") end
    end
  end

  local function Join(row, member)
    local lead = row.lead
    local native = lead.region.blizzardAuraDisplay
    assert(native and native.active and native.data == lead.data and not native.rebuildFresh
      and not native.applying and native.instances[1] and (lead.region.faFrameBinding or ExplicitlyShown(lead.region)))
    member.visible = IsLive(member) and ExplicitlyShown(member.region) or false
    for _,instance in ipairs(native.instances) do InstallFrame(row,instance,member) end
    member.joined = true
    row.joined = row.joined+1
  end

  local function Start(group,region,style)
    local row = Display.FrameReaderPlan(group)
    if not row or not row.members[region] then return end
    for _,m in ipairs(row.list) do
      if HasOrdinary(m.region) then
        local n = m.region.blizzardAuraDisplay
        if not IsLive(m) or not n.active or n.frameSharingStopped or row.lead then return end
        row.lead = m
      end
    end
    if not row.lead then return end -- let the first member take the normal path
    for _,m in ipairs(row.list) do
      if m.region then WatchMember(m.region) end
      m.style = style
    end
    for _,m in ipairs(row.list) do if m.region then m.region.faFrameReader = row end end
    active[group.id] = row
    row.joined, row.lead.joined, row.lead.visible = 1, true, true
    UpdateEvents()
    return row
  end

  function Display.FrameReaderTry(group,region,data,style)
    if stopped[group] then return false end
    local row = active[group.id]
    -- An unloaded member may be prewarmed before any visible member.
    -- Let an active member take the binding, not a dormant placeholder.
    if not row and Private.loaded[data.id] ~= true then
      local plan = Display.FrameReaderPlan(group)
      if plan and AnyLive(plan) then return true end
      return false -- no live binding planned, preserve ordinary combat prewarming
    end
    if not row then
      local ok, candidate = pcall(Start,group,region,style)
      if not ok then StopFrames(active[group.id],region,"configuration refused"); stopped[group]="configuration refused"; return false end
      row = candidate
    end
    if not row then return false end
    local m = row.members[region]
    if not m or row.group ~= group or m.data ~= data or HasOrdinary(region)
      or Private.loaded[data.id] and not IsLive(m) then
      StopFrames(row,region,"member unavailable")
      return false
    end
    if m.joined then return true end
    if not pcall(Join,row,m) then
      StopFrames(row,region,"native join refused")
      if region.faFrameReader then m.retry = true; return true end
      return false
    end
    return true
  end

  -- A load scan commits the full membership before individual releases.
  -- A row with no members keeps its selectors, with no hosts enabled.
  local function CheckReturn(row)
    row.waking = nil
    if row.dead or row.asleep or row.parked or active[row.group.id] ~= row then return end
    local r = row.lead.region
    if not r.blizzardAuraDisplay.active or not (r.faFrameBinding or ExplicitlyShown(r)) then
      StopFrames(row,nil,"absent reader on reload")
      return
    end
    SyncFilters(row,false)
  end

  function Display.FrameReaderWake(region, data)
    local row = region.faFrameReader
    if not row or not row.asleep or row.dead or row.parked then return end
    row.asleep = nil
    local native = row.lead.region.blizzardAuraDisplay
    if row.members[region].data ~= data or WeakAuras.GetData(row.group.id) ~= row.group
      or not native or native.active or native.rebuildFresh or native.data ~= row.lead.data
      or not native.instances[1] or row.recovery then
      StopFrames(row,region,"reader unavailable on reload")
      return
    end
    for _,m in ipairs(row.list) do
      local entry = Private.regions[m.data.id]
      if (entry and entry.region) ~= m.region or WeakAuras.GetData(m.data.id) ~= m.data
        or (m.region and m.region.faFrameReader ~= row) or m.data.parent ~= row.group.id then
        StopFrames(row,region,"row changed while unloaded")
        return
      end
    end
    row.waking = true
    SyncFilters(row,true)
    C_Timer.After(0,function() CheckReturn(row) end)
  end

  function Display.FrameReaderRelease(region)
    local row = region.faFrameReader
    if not row or row.dead or row.parked or row.asleep then return end
    local r = row.lead.region
    if not AnyLive(row) then
      row.asleep,row.waking = true,nil
      if r.faFrameBinding then
        r.faFrameBinding = nil
        if r ~= region then Display.Release(r) end
      end
    elseif r == region then StopFrames(row,region,"reader released")
    else Display.FrameReaderVisibility(region,false) end
  end

  function Display.FrameReaderHolds(region,data)
    local row = region.faFrameReader
    if not row then return false end
    local m = row.members[region]
    if row.dead then m.retry = true; return true end
    if m.data ~= data or data.parent ~= row.group.id then
      StopFrames(row,region,"display replaced")
      return region.faFrameReader ~= nil
    end
    if not m.joined and (row.parked or not IsLive(m)) then return true end
    if m ~= row.lead and m.joined then
      if not row.parked and not row.waking then Display.FrameReaderVisibility(region, ExplicitlyShown(region)) end
      return true
    end
    return false
  end

  function Display.FrameReaderEdit(data, loadOnly, newRegion)
    if loadOnly or not next(active) then return end
    local entry = Private.regions[data.id]
    local row = active[data.id] or active[data.parent] or entry and entry.region and entry.region.faFrameReader
    local m = row and row.byId[data.id]
    -- Never and deferred loads can have saved rules without a region.
    -- Only adopt the first region of that exact, unchanged display. A real
    -- edit invokes SharedRowBeforeEdit first, without the newRegion argument.
    if newRegion and m and not m.region and m.data == data and entry and entry.region == newRegion and not row.dead then
      WatchMember(newRegion)
      m.region,row.members[newRegion],newRegion.faFrameReader = newRegion,m,row
      return
    end
    StopFrames(row,nil,"settings changed")
  end

  function Display.FrameReaderReset(reason)
    for _,row in pairs(active) do StopFrames(row,nil,reason) end
  end

  function Display.FrameReaderActive() return next(active) ~= nil end

  function WeakAuras.GetSharedFrameStatus(id)
    local row = active[id]
    if not row then
      local group = id and WeakAuras.GetData(id)
      local reason = group and stopped[group]
      return "Separate",reason or "no compatible active row"
    end
    if row.dead or deferred[row] then return "Waiting for raid frame access" end
    if row.parked or row.asleep then return "Shared readers parked" end
    local count,filters = 0,0
    for _,instance in ipairs(row.lead.region.blizzardAuraDisplay.instances) do
      if instance.visible and instance.container.faEnabled and instance.frameSelectors then
        count=count+1
        if not instance.frameLeadOff then filters=filters+1 end
        for _,context in pairs(instance.frameSelectors) do
          if context.on then filters=filters+1 end
        end
      end
    end
    if count == 0 then return "No active frame readers" end
    local status = filters > count and "Shared" or "Single filter"
    return ("%s - %d readers, %d filters"):format(status,count,filters)
  end
end

local function Add(row, region, data, index, style)
  local owner = {row = row, region = region, data = data}
  row.members[region], row.indices[index] = owner, owner
  if not row.late then owners[region] = owner end
  InstallSlot(row, owner, index)
  WatchMember(region)
  row.count = row.count + 1
  Commit(row)
  -- The last owner's load flag can be published after its build returns.
  if not row.complete then OnMemberShow(region) end
end

local function HoldWhileRetiring(region, data)
  local owner = owners[region]
  if owner and owner.row.dead then
    -- A region may already have been reassigned by the time the client
    -- permits retirement. Wake the current live request when it does.
    owner.released, owner.data = false, data
    return true
  end
  local row = waiting[region] or data and blockedGroups[data.parent]
  if row then
    -- Release and re-acquire may also supply a replacement region object.
    -- An old shared copy can still be on screen until restrictions clear.
    row.waiting = row.waiting or {}
    row.waiting[region] = {region = region, data = data}
    waiting[region] = row
    return true
  end
  return false
end

local function StartRow(group, plan)
  local row = {group = group, id = group.id, plan = plan, slots = plan.slots, ancestors = {}, callbacks = {}, members = {}, indices = {}, count = 0}
  local ancestor = group.parent
  while ancestor do
    local dependents = byAncestor[ancestor] or {}
    if dependents[row] then break end
    dependents[row] = true
    byAncestor[ancestor] = dependents
    row.ancestors[#row.ancestors + 1] = ancestor
    local config = WeakAuras.GetData(ancestor)
    ancestor = config and config.parent
  end
  for _, id in ipairs(plan.anchorAncestors or {}) do
    local dependents = byAncestor[id] or {}
    if not dependents[row] then
      dependents[row] = true
      byAncestor[id] = dependents
      row.ancestors[#row.ancestors + 1] = id
    end
  end
  rows[group.id] = row
  constructing = constructing + 1
  UpdateEvents()
  return row
end

-- A cold combat start has to draw with individual lists first. Treat the
-- row as the subscriber. Prepare at most one member across all such rows
-- each frame, leaving the original lists responsible until the handover.
-- Only load/build callbacks can wake an incomplete row. No UNIT_FLAGS work.
do
  local queued, scheduled = {}, false
  local function cancel(job)
    queued[job] = nil
    if recovery.jobs[job.group.id] == job then recovery.jobs[job.group.id] = nil end
    for region in pairs(job.bound) do
      if region.faLateFlowReady == job.wake then region.faLateFlowReady = nil end
    end
    if job.row then job.row.recovering = nil end
    if not next(queued) then recovery.waiting = false end
  end
  recovery.cancel = cancel

  local function watch(job, region)
    if not job.bound[region] then
      job.bound[region] = true
      region.faLateFlowReady = job.wake
    end
  end

  local function advance(job)
    local group, row = job.group, job.row
    if WeakAuras.GetData(group.id) ~= group or excluded[group] or rows[group.id] ~= row then
      if row then Stop(row, nil, "pending group changed") else cancel(job) end
      return
    end
    local plan = job.plan
    if not plan then
      plan = Display.SharedRowPlan(group)
      if not plan then return cancel(job) end
      job.plan = plan
    end
    local active, nextIndex = 0, nil
    for i, data in ipairs(plan.members) do
      local id = data.id
      assert(group.controlledChildren[i] == id and WeakAuras.GetData(id) == data and data.parent == group.id,
        "pending member replaced")
      local entry = Private.regions[id]
      local region = entry and entry.region
      if region then watch(job, region); WatchMember(region) end
      local live = Private.loaded[id] == true
      local prepared = row and row.indices[i]
      if prepared then assert(prepared.region == region, "pending region changed") end
      if live then
        if not region or not ExplicitlyShown(region) or not HasOrdinary(region) then return end
        active = active + 1
      end
      if region and HasOrdinary(region) and not Display.CanTakeFlowOrdinary(region, data, live) then return end
      if not prepared and region and (live or HasOrdinary(region) or
          (Private.loaded[id] == false and not (data.load and data.load.use_never)
            and not (Private.pacedLoads and Private.pacedLoads.queued[id]))) then
        nextIndex = nextIndex or i
      end
    end
    if active == 0 then return end
    if nextIndex then
      if not row then
        row = StartRow(group, plan)
        job.row, row.recovering, row.promotion, row.style = row, job, true, job.style
      end
      local data = plan.members[nextIndex]
      local item = PrepareMember(row, Private.regions[data.id].region, data, nextIndex)
      if plan.petTail and not row.extra and (row.mixedOnly or Private.loaded[plan.members[plan.petTail].id] ~= nil) then
        PrepareMixed(row, item)
      end
      queued[job] = true
      return
    end
    -- The public layout and identities must still be valid at publication.
    -- Save original ownership before muting any member. Stop restores every
    -- taken list on failure, including a write refused part way through.
    local current = Display.SharedRowPlan(group)
    assert(current and #current.members == #plan.members and current.legacy == plan.legacy
      and current.petTail == plan.petTail and current.anchorID == plan.anchorID
      and current.externalFrameName == plan.externalFrameName and Display.FlowGrowthKey(group) == row.growth,
      "pending layout changed")
    local parent = Private.regions[group.id]
    if not parent or not parent.region then return end
    for region, owner in pairs(row.members) do
      if pendingRankUpdates[owner] then return end
      assert(not owners[region] and not waiting[region], "pending ownership changed")
      CheckGeometry(row, region, owner.data)
    end
    for region, owner in pairs(row.members) do
      if HasOrdinary(region) then
        owner.taken = true
        assert(Display.TakeFlowOrdinary(region, owner.data, Private.loaded[owner.data.id] == true), "row handover refused")
        assert(not row.dead and row.recovering == job, "row stopped during handover")
      end
    end
    for region, owner in pairs(row.members) do owners[region] = owner end
    cancel(job)
    SyncFlow(row)
    row.promotion = nil
  end

  local function step()
    scheduled = false
    if editorOpen or Restricted() then recovery.run(); return end
    local job = next(queued)
    if job and Display.FrameBudgetLeft() > 0 then
      local start = debugprofilestop()
      queued[job] = nil
      if not pcall(advance, job) then
        cancel(job)
        if job.row then Stop(job.row, nil, "late row handover refused")
        else Exclude(job.group, "late row preparation refused") end
      end
      Display.FrameBudgetSpend(debugprofilestop() - start)
    end
    recovery.run()
  end
  function recovery.run()
    recovery.waiting = next(queued) ~= nil and Restricted()
    if not scheduled and not editorOpen and not recovery.waiting and next(queued) then
      scheduled = true
      C_Timer.After(0, step)
    end
    UpdateEvents()
  end
  function recovery.arm(group, region, style)
    if not group or group.regionType ~= "group" or not group.blizzardFlow or group.blizzardFlowFrames
        or wakeRows[group] or excluded[group] or editorOpen or not style then return end
    local job = recovery.jobs[group.id]
    if not job then
      if rows[group.id] or blockedGroups[group.id] then return end
      job = {group=group, style=style, bound={}}
      job.wake = function()
        if recovery.jobs[group.id] == job and not queued[job] then
          queued[job] = true
          recovery.run()
        end
      end
      recovery.jobs[group.id] = job
    end
    watch(job, region)
    job.wake()
  end
end

local function FailLate(late, reason, member, err)
  if late.row then
    Stop(late.row, nil, reason, member, err)
  else
    ClearLate(late)
    Exclude(late.group, reason, member, err)
  end
end

local function BindLate(late, region)
  if not late.bound[region] then
    late.bound[region] = true
    region.faLateTargetReady = late.wake
  end
  if late.plan then WatchMember(region) end
end

local ParkUnloadedGrid

-- Player cells attach to their own dynamic-group regions. Keep each native
-- slot keyed to its original region even if the active subset reorders.
-- Only the enabled cells participate in the handover. Limit retained cells
-- to the normal grid maximum, and install at most one new slot per pass.
local function PreparePlayerCells(row, plan, late)
  local cells = {}
  local allocated = 0
  for region, owner in pairs(row.members) do
    local data = owner.data
    assert(WeakAuras.GetData(data.id) == data and data.parent == row.id
      and Private.regions[data.id] and Private.regions[data.id].region == region, "grid owner changed")
    allocated = allocated + 1
  end
  for i, data in ipairs(plan.members) do
    local region = Private.regions[data.id].region
    local owner = row.members[region]
    if not owner then
      assert(allocated < 20 and not owners[region], "grid changed")
      row.failureMember = data.id
      owner = {row=row, region=region, data=data}
      row.members[region] = owner
      InstallSlot(row, owner, allocated + 1)
      WatchMember(region)
      row.failureMember = nil
      QueueLate(late)
      return false
    end
    assert(owner.data == data, "grid owner changed")
    cells[i] = owner
  end
  for _, owner in pairs(row.members) do
    local off = plan.indices[owner.data.id] == nil
    if off ~= (owner.inactive == true) then
      row.container:SetAuraSlotEnabled(owner.cellKey, not off)
      owner.gridClip:SetShown(not off)
      owner.inactive = off
    end
  end
  row.plan, row.indices, row.count, row.hiddenCells = plan, cells, #cells, nil
  return true
end

local function TryLate(late)
  local group, row = late.group, late.row
  if WeakAuras.GetData(group.id) ~= group or (not group.parent) ~= late.player then
    FailLate(late, "target setup was superseded")
    return
  end
  if not row or row.parked then
    if not late.plan or late.player then
      -- Target layout requires every configured member. A personal grid
      -- uses the current loaded, shown subset, which may change while waiting.
      local plan, reason, member = Display.SharedGridPlan(group, not late.player)
      late.plan = plan
      late.waitingMember = nil
      if not plan then
        if late.player and reason == "grid needs 2 to 20 members" and #group.controlledChildren >= 2 and #group.controlledChildren <= 20 then
          -- A lone or fully unloaded cell waits for the next activation.
          return
        elseif late.player and reason == "player grid member not ready" then
          -- Only this member's registration, load or show can advance the plan.
          late.waitingMember = member
          WatchLateLayout(late)
          local entry = Private.regions[member]
          if entry and entry.region then
            BindLate(late, entry.region)
            WatchMember(entry.region)
          end
        else
          FailLate(late, reason or "incompatible grid", member)
        end
        return
      end
      for _, data in ipairs(plan.members) do
        local entry = Private.regions[data.id]
        if entry and entry.region then BindLate(late, entry.region) end
      end
    end
    local host = Private.regions[group.id]
    if not host or not host.region then return end
    host = host.region
    if not late.player then WatchLateLayout(late, host) end
    -- Wait for the normal load and layout callbacks. An optional cell may
    -- remain unloaded for the whole session; there is no periodic timer.
    for _, data in ipairs(late.plan.members) do
      local entry = Private.regions[data.id]
      local region = entry and entry.region
      if not region or Private.loaded[data.id] ~= true or not region.toShow or not ExplicitlyShown(region)
        or not Display.CanTakeTargetOrdinary(region, data) then
        if late.player then WatchLateLayout(late) end
        return
      end
      local points = host.controlledChildren and host.controlledChildren[data.id]
      local cp = points and points[""]
      if host:IsSuspended() or not cp or not cp.regionData or (late.player and not ExplicitlyShown(cp))
        or (not late.player and not cp.regionData.shown) then
        WatchLateLayout(late, host)
        return
      end
    end
    local plan = late.plan
    if not late.player then
      local reason, member
      plan, reason, member = Display.SharedGridPlan(group)
      if not plan then FailLate(late, reason or "incompatible target grid", member); return end
    end
    if row then
      -- Keep the ordinary lists live until the parked grid passes every check.
      if late.player and not PreparePlayerCells(row, plan, late) then return end
      Commit(row, true)
      return
    end
    row = StartRow(group, plan)
    late.row, row.late, row.promotion = row, late, true
  end
  -- Stage one cell at a time. Changes while staging invalidate the
  -- candidate before any ordinary reader is disabled.
  local index = row.count + 1
  local data = row.plan.members[index]
  if data then
    local entry = Private.regions[data.id]
    assert(entry and entry.region and Private.loaded[data.id] == true and WeakAuras.GetData(data.id) == data,
      "grid member changed during setup")
    row.failureMember = data.id
    Add(row, entry.region, data, index)
    row.failureMember = nil
    if row.count < #row.plan.members then QueueLate(late) end
  else
    Commit(row)
  end
end

AdvanceLate = function(late)
  late.queued = nil
  if editorOpen or lateTargets[late.group.id] ~= late then return end
  if Restricted() then afterCombat[late] = true; UpdateEvents(); return end
  if Display.FrameBudgetLeft() <= 0 then QueueLate(late); return end
  local start = debugprofilestop()
  local ok, err = pcall(TryLate, late)
  Display.FrameBudgetSpend(debugprofilestop() - start)
  if not ok then FailLate(late, late.player and "preparing the player reader" or "preparing the target reader", nil, err) end
end

QueueLate = function(late)
  if not editorOpen and not late.queued and not afterCombat[late] and lateTargets[late.group.id] == late then
    late.queued = true
    C_Timer.After(0, late.advance)
  end
end

-- pAdd also finishes for a saved sibling whose load is now known to be
-- inactive. It has no region to send a build or show notification.
Private.callbacks:RegisterCallback("Add", function(_, _, id, data)
  local late = data and data.parent and lateTargets[data.parent]
  if late and late.waitingMember == id then QueueLate(late) end
end)

local function ArmLate(data, region)
  if editorOpen or not data or not data.parent then return false end
  local group = WeakAuras.GetData(data.parent)
  if not group or group.regionType ~= "dynamicgroup" or group.grow ~= "GRID"
    or excluded[group] or rows[group.id] then return false end
  local trigger = Display.GetSavedTrigger(data)
  if not trigger then return false end
  if group.parent then
    if trigger.unit ~= "target" or trigger.debuffType ~= "HARMFUL" then return false end
  elseif trigger.unit ~= "player" or trigger.debuffType ~= "HELPFUL" then return false end
  local late = lateTargets[group.id]
  if not late then
    late = {group=group, player=not group.parent, bound=setmetatable({}, {__mode="k"})}
    late.advance = function() AdvanceLate(late) end
    late.wake = function() if not late.row then QueueLate(late) end end
    lateTargets[group.id] = late
  end
  BindLate(late, region)
  QueueLate(late)
  return true
end

-- A newly loaded member might not exist in the committed subset.
-- Coalesce such arrivals after the load batch. The ordinary renderer
-- continues to own the new cell until its grid is ready to take it.
local function GridCellArrived(row, region, data)
  if row.late then
    if row.parked or not row.complete then BindLate(row.late, region); QueueLate(row.late) end
    return true
  end
  if row.complete and not row.plan.target and not row.plan.indices[data.id] then
    if not row.parked and not row.joinQueued and Private.loaded[data.id] == true then
      row.joinQueued = true
      C_Timer.After(0, function()
        row.joinQueued = nil
        if row.dead or row.parked or editorOpen then return end
        local ok, parked = pcall(ParkUnloadedGrid, row)
        if not ok or not parked then Stop(row, nil, "parking grid for new member", data.id, parked) end
      end)
    end
    return true
  end
end

-- Activating a retained ordinary instance bypasses the build path.
function Display.SharedGridActivated(region, data)
  local row = rows[data.parent]
  if row and row.slots and not owners[region] then GridCellArrived(row, region, data) end
end

function Display.SharedRowTry(region, data, style)
  if region.faFrameReader and Display.FrameReaderHolds(region,data) then return true end
  local owner = owners[region]
  if HoldWhileRetiring(region, data) then return true end
  if not data then return false end
  local flow = data.parent and rows[data.parent]
  if data.parent and recovery.jobs[data.parent] then
    recovery.arm(WeakAuras.GetData(data.parent), region, style)
    return false
  end
  if flow and not flow.slots then
    local index = flow.plan.indices[data.id]
    if index and flow.plan.members[index] == data and not owner and Private.loaded[data.id] ~= true
      and (data.load and data.load.use_never or Private.pacedLoads and Private.pacedLoads.queued[data.id])
      and not HasOrdinary(region) then return true end
    if index and flow.plan.members[index] == data and not HasOrdinary(region) then
      local ok, err = pcall(JoinFlow, flow, region, data, index, style)
      if ok then return true end
      Stop(flow, region, "rejoining row", data.id, err)
    else
      Stop(flow, region, "member ownership changed", data.id)
    end
    return HoldWhileRetiring(region, data)
  end
  if not owner and flow and flow.slots and GridCellArrived(flow, region, data) then return false end
  if suspended and not owner and not region.faFrameReader then
    if editorOpen and Private.preparingDeferred and data.parent and not HasOrdinary(region) then
      local group = WeakAuras.GetData(data.parent)
      if group and group.regionType == "group" and group.blizzardFlow and not group.blizzardFlowFrames
        and Display.SharedRowMatch(data) then return true end
    end
    if data.parent and not editorOpen then recovery.arm(WeakAuras.GetData(data.parent), region, style) end
    ArmLate(data, region)
    if combatLogin or not data.parent or not wakeRows[WeakAuras.GetData(data.parent)] then return false end
  end
  if not owner and data.parent and lateTargets[data.parent] then
    local late = lateTargets[data.parent]
    if not late.row then BindLate(late, region); QueueLate(late) end
    return false
  end
  if owner then
    local row = owner.row
    if owner.data ~= data or row.group.id ~= data.parent or HasOrdinary(region) then
      Stop(row, region, "member ownership changed", data.id)
    else
      local ok, err = pcall(Commit, row)
      if ok then
        if row.parked then owner.resumed = true elseif owner.inactive then QueuePlayerCell(owner) end
        return true
      end
      Stop(row, region, "commit", data.id, err)
    end
    return HoldWhileRetiring(region, data)
  end
  local group = data.parent and WeakAuras.GetData(data.parent)
  if group and group.blizzardFlowFrames == "UNITFRAME" and group.blizzardFlow then
    return Display.FrameReaderTry(group,region,data,style)
  end
  if not group or excluded[group] then return false end
  local row = rows[group.id]
  local eligible, index, plan
  local restricted = Restricted()
  if not restricted and not HasOrdinary(region) then
    if group.regionType == "dynamicgroup" then
      if row then plan = row.plan
      elseif region.toShow then
        local ok, candidate, reason, member = pcall(Display.SharedGridPlan, group)
        if ok then
          plan = candidate
          if not plan then
            local transient = reason == "member not loaded at check" or reason == "member region unavailable"
              or reason == "member not marked to show at check" or reason == "player grid member not ready"
              or reason == "grid needs 2 to 20 members" and #group.controlledChildren >= 2 and #group.controlledChildren <= 20
            if not transient or not ArmLate(data, region) then Exclude(group, reason or "grid configuration is ineligible", member) end
          end
        else
          Exclude(group, "grid plan failed", data.id, candidate)
        end
      else
        FirstFallback(data, "member not marked to show at first setup")
        ArmLate(data, region)
      end
      if not plan or not plan.indices[data.id] then return false end
      eligible, index = group, plan.indices[data.id]
    else
      eligible, index, plan = Display.SharedRowMatch(data, row and row.plan)
    end
  end
  if eligible ~= group or not index then
    local reason = restricted and "restricted at initial setup" or "ordinary reader or ineligible member at initial setup"
    if row then Stop(row, nil, reason, data.id) else Exclude(group, reason, data.id) end
    return HoldWhileRetiring(region, data)
  end
  if not row then
    -- A prewarmed combat-only member can prepare its filter now, while
    -- creating native buttons is safe. Never and paced leaves wait.
    if not plan.slots and (Private.loaded[data.id] == nil or data.load and data.load.use_never
      or Private.pacedLoads and Private.pacedLoads.queued[data.id]) then return true end
    -- A restricted or ordinary build may already own a sibling. Avoid
    -- replacing a working native renderer with a second one mid-session.
    for _, planned in ipairs(plan.members) do
      local id = planned.id
      local entry = Private.regions[id]
      -- The initial scan publishes the whole load batch before dispatch.
      -- An excluded or deferred sibling must not leave a partial row waiting.
      if plan.slots and (Private.loaded[id] ~= true or not entry or not entry.region
          or not ExplicitlyShown(entry.region)) then
        local reason = Private.loaded[id] ~= true and "member not loaded at initial setup"
          or (not entry or not entry.region) and "member frame missing at initial setup"
          or "member frame not explicitly shown at initial setup"
        if not plan.slots or not ArmLate(data, region) then Exclude(group, reason, id) end
        return false
      end
      if entry and HasOrdinary(entry.region) then
        if plan.slots and not plan.target and ArmLate(data, region) then return false end
        local fallback = firstFallback[planned]
        Exclude(group, fallback and fallback.reason or "ordinary reader already present before shared setup", id)
        return false
      end
    end
    row = StartRow(group, plan)
    if not plan.slots then
      wakeRows[group] = nil
      local ok, err = pcall(JoinFlow, row, region, data, index, style)
      if not ok then
        Stop(row, region, "building member", data.id, err)
        return HoldWhileRetiring(region, data)
      end
      return true
    end
    row.timeout = C_Timer.NewTimer(15, function()
      row.timeout = nil
      if not row.dead and not row.complete then
        local member
        for i, planned in ipairs(plan.members) do
          if not row.indices[i] then member = planned.id; break end
        end
        Stop(row, nil, "setup timed out", member)
      end
    end)
  end
  if row.group ~= group or row.indices[index] or row.complete then
    Stop(row, nil, "group or member slot was already claimed", data.id)
    return HoldWhileRetiring(region, data)
  end
  local ok, err = pcall(Add, row, region, data, index, style)
  if not ok then
    Stop(row, region, "building member", data.id, err)
    return HoldWhileRetiring(region, data)
  end
  return true
end

function Display.SharedRowParked(region, data)
  local owner = owners[region]
  return owner and owner.row.parked and not owner.row.dead and owner.data == data
    and owner.row.id == data.parent and not HasOrdinary(region)
end

function Display.SharedRowFallback(region, data, keepCommitted, reason, style)
  if region.faFrameReader then
    if Display.FrameReaderHolds(region,data) then return true end
    local row = region.faFrameReader
    if row and not row.parked then
      Display.FrameReaderEdit(data)
      if region.faFrameReader then return true end
    end
  end
  if data and data.parent and (reason == "restricted build" or recovery.jobs[data.parent]) then
    recovery.arm(WeakAuras.GetData(data.parent), region, style)
    if recovery.jobs[data.parent] then return false end
  end
  if editorOpen and Display.SharedRowParked(region, data) then
    if keepCommitted and Private.loaded[data.id] == true then owners[region].released = nil end
    return true
  end
  if editorOpen and reason == "options preview" and data and data.parent and not rows[data.parent]
    and not HasOrdinary(region) then
    local group = WeakAuras.GetData(data.parent)
    if group and group.regionType == "group" and group.blizzardFlow and not group.blizzardFlowFrames
      and not excluded[group] and Display.SharedRowMatch(data) then
      wakeRows[group] = true
      return true
    end
  end
  local owner = owners[region]
  local row = owner and owner.row or data and data.parent and rows[data.parent]
  if row and not row.slots and not row.dead and data and row.plan.indices[data.id]
    and row.plan.members[row.plan.indices[data.id]] == data and not HasOrdinary(region) then
    if editorOpen and row.parked and reason == "options preview" then return true end
    if keepCommitted then
      if owner and owner.data == data then
        owner.released = nil
        QueueFlow(row)
        return true
      end
      if Private.loaded[data.id] ~= true then return true end
    end
  end
  if keepCommitted and owner and owner.row.complete and not owner.row.dead and owner.data == data
    and owner.row.id == data.parent then
    if owner.inactive then QueuePlayerCell(owner) end
    return true
  end
  if row and row.slots and not owner and data and GridCellArrived(row, region, data) then return false end
  if row and row.late then
    -- A staged owner has no authority over the ordinary renderer yet.
    return false
  elseif row then
    if not row.slots or owner or row.plan.indices[data.id] then
      Stop(row, region, reason or "ordinary renderer requested", data and data.id)
    end
  elseif reason and reason ~= "ordinary reader already present" then
    FirstFallback(data, reason)
    if reason == "restricted build" then ArmLate(data, region) end
  end
  return HoldWhileRetiring(region, data)
end

function Display.SharedRowRelease(region)
  if region.faLateFlowReady then region.faLateFlowReady() end
  if region.faFrameReader then Display.FrameReaderRelease(region) end
  local pending = waiting[region]
  if pending then
    pending.waiting[region], waiting[region] = nil, nil
    return true
  end
  local owner = owners[region]
  if not owner then return false end
  -- Resume unloads every trigger before rescanning. Keep ownership until
  -- that batch finishes. A real edit still retires the whole row below.
  if owner.row.parked and not owner.row.dead then owner.resumed = nil; return true end
  if not owner.row.slots and not owner.row.dead and Private.loaded[owner.data.id] ~= true then
    owner.released = true
    QueueFlow(owner.row)
    return true
  end
  if owner.row.slots and owner.row.complete and not owner.row.dead and Private.loaded[owner.data.id] == false then
    local row = owner.row
    if owner.inactive then return true end
    if not row.plan.target and row.count - (row.hiddenCells or 0) > 2 and not HasOrdinary(region) then
      local single = true
      for _, peer in ipairs(row.indices) do
        if peer ~= owner and not peer.inactive and not IsLive(peer) then single = false; break end
      end
      if single then
        local ok, err = pcall(SetPlayerCell, owner, false)
        if not ok then Stop(row, region, "quieting grid cell", owner.data.id, err) end
        return true
      end
    end
    local ok, parked = pcall(ParkUnloadedGrid, row)
    if not ok then Stop(owner.row, region, "parking unloaded grid", owner.data.id, parked); return true end
    if parked then return true end
  end
  Stop(owner.row, region, "member released", owner.data.id)
  return true
end

function Display.SharedRowBeforeEdit(data, loadOnly)
  if not data then return end
  local job = recovery.jobs[data.id] or data.parent and recovery.jobs[data.parent]
  if job then
    if loadOnly and data.parent == job.group.id then job.wake(); return end
    recovery.cancel(job)
  end
  if loadOnly and data.parent then
    local row = rows[data.parent]
    if (row and row.slots and row.complete or lateTargets[data.parent]) and WeakAuras.GetData(data.id) == data then
      return
    elseif row and not row.slots and row.plan.members[row.plan.indices[data.id]] == data then
      row.loadEdited = true
      QueueFlow(row)
      return
    elseif not row and editorOpen then
      local group = WeakAuras.GetData(data.parent)
      if group and group.regionType == "group" and group.blizzardFlow and not group.blizzardFlowFrames then
        wakeRows[group] = true
      end
    end
  end
  Display.FrameReaderEdit(data, loadOnly)
  for _, late in pairs(lateTargets) do
    local group = late.group
    if group.id == data.id or group.id == data.parent or group.parent == data.id or late.waitingMember == data.id
      or late.plan and late.plan.indices[data.id] then
      FailLate(late, "waiting target grid edited", data.id)
    end
  end
  if next(firstFallback) then
    firstFallback[data] = nil
    for _, id in ipairs(data.controlledChildren or {}) do
      local child = WeakAuras.GetData(id)
      if child then firstFallback[child] = nil end
    end
  end
  if not next(rows) then return end
  -- The editor may already have changed data.parent in the saved table.
  -- The region still identifies the row that rendered the old parent.
  local entry = Private.regions[data.id]
  local owner = entry and owners[entry.region]
  if owner then Stop(owner.row, nil, "member edited", data.id) end
  local row = rows[data.id] or (data.parent and rows[data.parent])
  if row then Stop(row, nil, "group or member edited", data.id) end
  -- Pixel-rounded dimensions also depend on the effective scale inherited
  -- from ordinary enclosing groups. Only retire their own descendants.
  local children = byAncestor[data.id]
  if children then for child in pairs(children) do Stop(child, nil, "ancestor edited", data.id) end end
end

-- A load-only edit preserves native owner identity. SyncFlow checks the
-- saved order, live owners, anchor and geometry after the final rescan.
-- Do not allocate a replacement pool on close. Stop remains the fallback
-- for a real edit, a missing member, changed geometry or a client refusal.
local function Park(row)
  CancelRepair(row)
  row.parked = true
  row.showing = nil
  if row.plan.target then
    targetRows[row] = nil
    if hosts[row.host] == row then row.host.faCheckTargetGridLayout = nil end
    for region in pairs(row.members) do region.faSharedTargetOwner = nil end
  end
  for _, owner in pairs(row.members) do owner.resumed = nil end
  row.viewport:Hide()
  if row.extra then
    petRows[row] = nil
    for _, reader in ipairs(row.extra) do reader:SetEnabled(false) end
  end
  row.container:SetEnabled(false)
  -- Options can open after installation but before the first queued
  -- membership commit. That row has no public host or count to clear yet.
  if row.host then row.host.faSharedAuraRowMembers = nil end
end

-- A load scan publishes its batch before releasing the first display.
-- Load flags are membership, not geometry. Withdraw the shared viewport
-- first, then return live cells to their normal renderers while waiting
-- for stable membership, layout and an unrestricted handover.
ParkUnloadedGrid = function(row)
  local target = row.plan.target
  if editorOpen or row.late then return false end
  for _, owner in ipairs(row.indices) do
    local region = owner.region
    local data = owner.data
    if owners[region] ~= owner or WeakAuras.GetData(data.id) ~= data or HasOrdinary(region) then return false end
    if owner.taken and not (region.blizzardAuraDisplay and region.blizzardAuraDisplay.parkedTargetInstances) then return false end
    if Private.loaded[data.id] == true and not IsLive(owner) then return false end
  end
  if not row.parked then Park(row) end
  local late = {group=row.group, player=not target, row=row, plan=row.plan, bound={}}
  late.advance = function() AdvanceLate(late) end
  late.wake = function() QueueLate(late) end
  row.late, lateTargets[row.id] = late, late
  for region, owner in pairs(row.members) do
    if owners[region] == owner then owners[region] = nil end
    BindLate(late, region)
  end
  -- A grid built directly has no standby readers on its first unload.
  -- Restore the remaining live siblings exactly as retirement would.
  for _, owner in ipairs(row.indices) do
    local region = owner.region
    local live = IsLive(owner)
    if owner.taken then
      local restored = Display.RestoreTargetOrdinary(region, owner.data, live)
      owner.taken = nil
      if live and not restored then Display.SharedRowRestore(region, owner.data) end
    elseif live then
      Display.SharedRowRestore(region, owner.data)
    end
  end
  row.promotion = true
  QueueLate(late)
  UpdateEvents()
  return true
end

function Display.SharedRowSuspend(forEditor)
  Display.FrameReaderPause(forEditor)
  if forEditor then combatLogin = nil end
  suspendReason = suspendReason or (forEditor and "new readers suspended after opening options" or "new readers suspended by combat at login")
  suspended = true
  editorOpen = forEditor == true
  for _, late in pairs(lateTargets) do
    if not editorOpen or late.row and not late.row.complete then FailLate(late, suspendReason) end
  end
  if repairTimer then repairTimer:Cancel(); repairTimer = nil end
  for _, row in pairs(rows) do
    if editorOpen and row.recovering then
      row.recovering.wake()
    elseif editorOpen and (row.complete or not row.slots) and not Restricted() then
      if not row.parked then
        local ok, err = pcall(Park, row)
        if not ok then Stop(row, nil, "parking for options", nil, err) end
      end
    else
      Stop(row, nil, suspendReason)
    end
  end
  if not next(rows) then watchWorld, worldReadyAt = false, nil end
  UpdateEvents()
end

function Display.SharedRowResumeEditor()
  Display.FrameReaderResume()
  if not editorOpen then return end
  editorOpen = false
  recovery.run()
  for _, row in pairs(rows) do
    if row.parked and not row.late then
      local fn = Commit
      if row.slots then
        if Restricted() or (row.hiddenCells or 0) > 0 then fn = ParkUnloadedGrid end
        for _, owner in ipairs(row.indices) do
          if not IsLive(owner) then fn = ParkUnloadedGrid; break end
        end
        if not row.plan.target then
          for _, id in ipairs(row.group.controlledChildren) do
            if Private.loaded[id] == true and not row.plan.indices[id] then fn = ParkUnloadedGrid; break end
          end
        end
      end
      local ok, err = pcall(fn, row, true)
      if not ok or (row.parked and not row.late and not editorOpen) then Stop(row, nil, "resuming after options", nil, err) end
      if editorOpen then break end
    end
  end
  if not next(rows) then watchWorld, worldReadyAt = false, nil end
  for _, late in pairs(lateTargets) do QueueLate(late) end
  UpdateEvents()
end

-- Called only on request. Do not rerun eligibility or inspect native aura data.
function Private.SharedPlayerGridCounts()
  local counts = {}
  for id, row in pairs(rows) do
    if row.slots and row.complete and not row.parked and not row.plan.target then
      counts[id] = row.count - (row.hiddenCells or 0)
    end
  end
  return counts
end

-- Called only on request. Keep the grid diagnostics independent.
function WeakAuras.GetSharedRowStatus(id)
  local group = WeakAuras.GetData(id)
  if not group then return 0, "group not found" end
  if group.regionType ~= "group" or not group.blizzardFlow then return 0, "not a Modern Aura Group" end
  if recovery.jobs[id] then return 0, "waiting to restore shared row" end
  local row = rows[id]
  if row and row.group == group then
    if row.parked then return 0, "shared reader parked for options" end
    if row.complete and row.count == 0 then return 0, "shared row waiting for active members" end
    if row.complete then return row.count, "shared reader active" end
    return 0, "building shared reader (" .. row.count .. "/" .. #row.plan.members .. " members)"
  end
  local reason = excluded[group]
  if reason == "UI_SCALE_CHANGED" or reason == "DISPLAY_SIZE_CHANGED" then
    return 0, "shared reader stopped after a scale or resolution change"
  end
  if reason == "resuming after options" then return 0, "could not reuse the row after options" end
  if reason == "commit" or reason == "deferred commit" or reason == "building member" then
    return 0, "could not prepare the shared row"
  end
  if type(reason) == "string" then return 0, reason end
  if suspended then return 0, suspendReason end
  local ordinary = 0
  for _, member in ipairs(group.controlledChildren or {}) do
    local entry = Private.regions[member]
    if entry and HasOrdinary(entry.region) then ordinary = ordinary + 1 end
  end
  return 0, "no shared setup recorded; " .. ordinary .. " members currently have ordinary readers"
end

local function GridStatus(id, targetOnly)
  local group = WeakAuras.GetData(id)
  if not group then return 0, "group not found" end
  if group.regionType ~= "dynamicgroup" or (targetOnly and not group.parent) or group.grow ~= "GRID" then
    return 0, targetOnly and "group is not a nested Dynamic Group grid" or "group is not a Dynamic Group grid"
  end
  local row = rows[id]
  if row then
    if row.parked and row.late then
      return 0, row.late.player and "waiting for player grid cells to return" or "waiting for unloaded target cells to return"
    end
    if row.parked then return 0, "shared reader parked for options" end
    if row.complete then return row.count - (row.hiddenCells or 0), "shared reader active" end
    return 0, "building shared reader (" .. row.count .. "/" .. #row.plan.members .. " members)"
  end
  local late = lateTargets[id]
  if late then
    return 0, afterCombat[late] and "waiting for restrictions to end"
      or (late.player and "waiting for loaded, positioned player cells" or "waiting for loaded, positioned target cells")
  end
  local reason = excluded[group]
  if type(reason) == "string" then return 0, reason end
  if reason then return 0, "group previously excluded" end
  local ordinary, first, firstMember = 0, nil, nil
  for _, member in ipairs(group.controlledChildren or {}) do
    local entry = Private.regions[member]
    local region = entry and entry.region
    local fallback = firstFallback[WeakAuras.GetData(member)]
    if fallback and type(member) == "string" and (not first or fallback.order < first.order) then
      first, firstMember = fallback, member
    end
    if HasOrdinary(region) then ordinary = ordinary + 1 end
  end
  if first then return 0, first.reason .. " (" .. firstMember .. ")" end
  if suspended then return 0, suspendReason end
  return 0, "no shared setup recorded; " .. ordinary .. " members currently have ordinary readers"
end

function WeakAuras.GetSharedTargetStatus(id)
  return GridStatus(id, true)
end

function WeakAuras.GetSharedGridStatus(id)
  return GridStatus(id, false)
end

function Display.SharedRowLogin(inCombat)
  -- Paced construction can continue after combat ends. A combat login
  -- leaves all startup rows with their existing ordinary builder.
  if inCombat then
    combatLogin = true
    Display.SharedRowSuspend()
  else
    watchWorld = true
    UpdateEvents()
  end
end
