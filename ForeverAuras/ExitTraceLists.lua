-- Only registrations on hosts in Modern's existing trackedContainers set.
-- Grids, unit glows, linked text, CDM timer slots and custom overlays allocate
-- their own hosts outside that registry. No per-host state is added here.
if not WeakAuras.IsLibsOK() then return end
local _, Private = ...

local function classify(registered, ...)
  if issecretvalue(registered) or type(registered) ~= "boolean" then return "unknown" end
  if not registered then return "unregistered" end
  local n = select("#", ...)
  local hasUnit, hasPlayer = false, false
  for i = 1, n do
    local unit = select(i, ...)
    if issecretvalue(unit) then
      return "unknown"
    elseif type(unit) == "string" then
      if unit == "player" then hasPlayer = true end
      hasUnit = true
    elseif unit ~= nil then
      return "unknown"
    end
  end
  if hasPlayer then return "player" end
  return hasUnit and "otherUnits" or "noUnits"
end

local function registration(host)
  return classify(host:IsEventRegistered("UNIT_FLAGS"))
end

function Private.ExitTracePlayerLists()
  local tracked = Private.BlizzardAuraDisplay and Private.BlizzardAuraDisplay.trackedContainers
  local counts = {available = tracked ~= nil, hosts = 0, player = 0, otherUnits = 0, noUnits = 0, unknown = 0, unregistered = 0}
  if tracked then
    for host in pairs(tracked) do
      local ok, key = pcall(registration, host)
      if not ok then key = "unknown" end
      counts.hosts = counts.hosts + 1
      counts[key] = counts[key] + 1
    end
  end
  return counts
end

-- This one-shot inventory reads the settings FA recorded on its own containers.
-- Neither a native registration nor the completion of a refresh is observable here.
local function ownedHostInfo(host)
  local enabled, pending = host.faEnabled, host.faPending
  if issecretvalue(enabled) or issecretvalue(pending) then return "unknown" end
  if pending ~= nil then return "pending" end
  if enabled == false then return "disabled" end
  if enabled ~= true then return "unknown" end
  local owner, role = host.faOwnerId, host.faRole
  if issecretvalue(owner) or type(owner) ~= "string" then owner = "(unassigned)" end
  if issecretvalue(role) or type(role) ~= "string" then role = "(unspecified)" end
  return "enabled", owner, role
end

-- Once at capture stop, outside all recorded intervals. Only inspect the
-- same owned fields as /fa exittrace hosts. Count enabled lists across
-- all clone rows, including those using the ordinary fallback.
function Private.PrintHitchCloneCounts()
  local hosts = Private.BlizzardAuraDisplay and Private.BlizzardAuraDisplay.trackedContainers
  if not hosts then return end
  local shared, separate, pending, unknown = 0, 0, 0, 0
  for host in pairs(hosts) do
    local ok, state, _, role = pcall(ownedHostInfo, host)
    if not ok or state == "unknown" then unknown = unknown + 1
    elseif state == "pending" then pending = pending + 1
    elseif state == "enabled" then
      if role == "shared group clones" then shared = shared + 1
      elseif role == "group clones" then separate = separate + 1 end
    end
  end
  WeakAuras.prettyPrint(("At capture stop | enabled group clone readers %d shared, %d separate | all tracked lists %d pending, %d unknown")
    :format(shared, separate, pending, unknown))
end

function Private.ExitTraceHostReport()
  local display = Private.BlizzardAuraDisplay
  local hosts = display and display.trackedContainers
  if not hosts then WeakAuras.prettyPrint("Modern host inventory unavailable."); return end
  local r = {enabled=0,disabled=0,pending=0,unknown=0,byOwner={}}
  for host in pairs(hosts) do
    local ok, state, owner, role = pcall(ownedHostInfo, host)
    if not ok then state = "unknown" end
    r[state] = r[state] + 1
    if state == "enabled" then
      local group = r.byOwner[owner]
      if not group then group = {count=0,roles={}}; r.byOwner[owner] = group end
      group.count = group.count + 1
      group.roles[role] = (group.roles[role] or 0) + 1
    end
  end
  ForeverAurasSaved.exitTraceHostReport = r
  local names = {}
  for name in pairs(r.byOwner) do names[#names+1] = name end
  table.sort(names,function(a,b)
    local x,y=r.byOwner[a].count,r.byOwner[b].count
    if x == y then return a < b end
    return x > y
  end)
  WeakAuras.prettyPrint(("FA tracked Modern lists now: %d enabled, %d disabled, %d pending, %d unknown; %d enabled owners")
    :format(r.enabled,r.disabled,r.pending,r.unknown,#names))
  for i=1,math.min(8,#names) do
    local name=names[i]
    local group=r.byOwner[name]
    local roles={}
    for role, count in pairs(group.roles) do roles[#roles+1] = role.." x"..count end
    table.sort(roles)
    WeakAuras.prettyPrint(("  %d  %s  (%s)"):format(group.count,name,table.concat(roles,", ")))
  end
end
