-- Combat transition recorder. Only the slash command installs the observer and timing hooks.
if not WeakAuras.IsLibsOK() then return end
local addon, Private = ...
local precise = GetTimePreciseSec
local clock = precise and function() return precise() * 1000 end or debugprofilestop
local say = WeakAuras.prettyPrint
local isSecret = issecretvalue or function() return false end
local observer, run, window, activeMode
local entry = {name="entry", label="Entry", command="entrytrace", event="PLAYER_REGEN_DISABLED",
  saved="entryTraceReport", windows="entries", near="entryFrames"}
local exit = {name="exit", label="Exit", command="exittrace", event="PLAYER_REGEN_ENABLED",
  saved="exitTraceReport", windows="exits", near="exitFrames"}
local savedHooks = {}
local stack, depth = {}, 0
local roots, nodes, touched, actions
local nodeCount, newPaths, seq, covered, broken, lastClock, lastHeap, lastProbe
local marked, discardBoundary, waitingCPU
local flags, faction, auras, flagsBefore
local plateUnits, plateBindings
local flagHandlerCalls, flagHandlerHeap
local roster, roles, rosterBefore, rolesBefore, rosterBatches
local slotObservers, partyFlags, raidFlags, partyBefore, raidBefore
local function partyDelivery() partyFlags = partyFlags + 1 end
local function raidDelivery() raidFlags = raidFlags + 1 end
-- Validate our own registrations once at arm. A successful call can still
-- leave an unreadable or shorter-than-requested list of tokens.
local function exactFlagFilter(a, b, registered, ...)
  if isSecret(registered) or registered ~= true then return false end
  local sawA, sawB = false, false
  for i = 1, select("#", ...) do
    local token = select(i, ...)
    if isSecret(token) then return false end
    if token ~= nil then
      if token == a and not sawA then sawA = true
      elseif token == b and not sawB then sawB = true
      else return false end
    end
  end
  return sawA and (not b or sawB)
end
local function readFlagFilter(frame, a, b)
  return exactFlagFilter(a, b, frame:IsEventRegistered("UNIT_FLAGS"))
end
local function armSlotFlags()
  local coverage = {party=0, raid=0}
  slotObservers = slotObservers or {}
  for i = 1, 22 do
    local frame = slotObservers[i]
    if not frame then frame = CreateFrame("Frame"); slotObservers[i] = frame end
    local group, n = i <= 2 and "party" or "raid", i <= 2 and 2*i or 2*(i-2)
    local a, b = group .. (n-1), group .. n
    local ok, receipt = pcall(frame.RegisterUnitEvent, frame, "UNIT_FLAGS", a, b)
    local verified, exact
    if ok and (isSecret(receipt) or receipt ~= false) then
      verified, exact = pcall(readFlagFilter, frame, a, b)
    end
    if verified and exact then
      coverage[group] = coverage[group] + 2
      frame:SetScript("OnEvent", group == "party" and partyDelivery or raidDelivery)
    else
      frame:UnregisterAllEvents()
    end
  end
  return coverage
end
local batchSource = {
  ["BlizzardAuraDisplay OnEvent PLAYER_REGEN_DISABLED"] = "entry",
  ["BlizzardAuraDisplay OnEvent PLAYER_REGEN_ENABLED"] = "exit",
  ["BlizzardAuraDisplay OnEvent ADDON_RESTRICTION_STATE_CHANGED"] = "restriction",
  ["BlizzardAuraDisplay timer"] = "timer",
}
local OTHER = "(additional paths)"
local LIMIT, MAX_WINDOWS, MAX_ROWS = 12000, 5, 6
local function isFlagHandler(kind, id)
  return kind == "handler" and type(id) == "string" and id:find(" OnEvent UNIT_FLAGS$") ~= nil
end
local function newNode(kind, id, parent)
  return {kind=kind, id=id, parent=parent, children={}, flagHandler=not parent and isFlagHandler(kind, id) or nil}
end
local overflow

-- A path identifies both who called and what ran. Numbers are reset lazily per interval.
function Private.ExitTraceBegin(kind, id)
  if not run then return end
  if isSecret(id) then id = "(unreadable)" end
  id = id or "(unknown)"
  local parent = depth > 0 and stack[depth].node
  local children = parent and parent.children or roots
  local group = children[kind]
  local node = group and group[id]
  if not node then
    if nodeCount < LIMIT then
      group = group or {}
      children[kind] = group
      node = newNode(kind, id, parent)
      group[id] = node
      nodeCount = nodeCount + 1
      newPaths = newPaths + 1
    else
      node = overflow
      run.capped = true
    end
  end
  depth = depth + 1
  local span = stack[depth]
  if not span then span = {}; stack[depth] = span end
  span.node, span.kind, span.id, span.child, span.stop = node, kind, id, 0, nil
  -- Only sample the heap in outer callbacks around a drop. The client can
  -- collect inside a callback; this is a net change, never an allocation bill.
  -- A flags handler can finish before our frame receives the combat event.
  span.flagHandler = depth == 1 and (node.flagHandler or node == overflow and isFlagHandler(kind, id))
  if depth == 1 and (span.flagHandler or window or marked or
      (kind == "handler" and type(id) == "string" and id:find(activeMode.event, 1, true))) then
    span.heap = collectgarbage("count")
  else
    span.heap = nil
  end
  span.start = clock()
  return depth
end

local function closeSpan(token, now)
  local span = stack[token]
  local occupied = math.max(0, now - span.start)
  local elapsed = span.stop and math.max(0, span.stop - span.start) or occupied
  -- Only a nonempty FlushRaidFrameRoster enters this existing scope. Count its
  -- direct caller, even if the recorder's path table is full or the work is
  -- too small to rank. An unrelated scope in the same interval is not a caller.
  if span.kind == "system" and span.id == "aura (modern) - raid frame roster" then
    local p = stack[token - 1]
    local source = (p and not p.stop and p.kind == "handler" and batchSource[p.id]) or "other"
    local b = rosterBatches[source]
    if not b then b = {}; rosterBatches[source] = b end
    if b.seq ~= seq then b.seq, b.calls, b.ms = seq, 0, 0 end
    b.calls, b.ms = b.calls + 1, b.ms + elapsed
  end
  local n = span.node
  if n.seq ~= seq then
    n.seq, n.self, n.total, n.calls, n.heap = seq, 0, 0, 0, 0
    touched[#touched + 1] = n
  end
  n.calls, n.total = n.calls + 1, n.total + elapsed
  n.self = n.self + (span.stop and span.selfAtStop or math.max(0, elapsed - span.child))
  if span.heap then
    local delta = collectgarbage("count") - span.heap
    n.heap = n.heap + delta
    if span.flagHandler then
      flagHandlerCalls = flagHandlerCalls + 1
      flagHandlerHeap = flagHandlerHeap + delta
    end
  end
  depth = token - 1
  if depth > 0 then
    stack[depth].child = stack[depth].child + occupied
  else
    covered = covered + occupied
  end
end
function Private.ExitTraceEnd(token)
  if not run or not token or token < 1 or token > depth then return end
  local now = clock()
  if depth ~= token then broken = true end
  closeSpan(token, now)
  while depth > 0 and stack[depth].stop do closeSpan(depth, now) end
end

local function closeNamed(kind, id)
  if isSecret(id) then id = "(unreadable)" end
  for i = depth, 1, -1 do
    local s = stack[i]
    if not s.stop and s.kind == kind and s.id == id then
      if i == depth then
        Private.ExitTraceEnd(i)
      else
        -- Dynamic groups end their system marker before their aura marker.
        -- Close the named interval now and let the overlapping child finish.
        s.stop = clock()
        s.selfAtStop = math.max(0, stack[i+1].start - s.start - s.child)
      end
      return
    end
  end
  -- Profiling may have started in the middle of a callback.
end

function Private.ExitTraceAction(action, id)
  if not run or isSecret(id) or not id then return end
  local group = actions[action]
  if not group then group = {}; actions[action] = group end
  group[id] = (group[id] or 0) + 1
end

local function order(a, b)
  if a.self ~= b.self then return a.self > b.self end
  return a.total > b.total
end
local function ranked(list, n)
  local i = #list + 1
  while i > 1 and order(n, list[i-1]) do i = i - 1 end
  if i <= MAX_ROWS then
    for j = math.min(#list + 1, MAX_ROWS), i + 1, -1 do list[j] = list[j-1] end
    list[i] = n
  end
end
local function path(n)
  local parts = {}
  while n do
    table.insert(parts, 1, n.kind .. " " .. tostring(n.id))
    n = n.parent
  end
  return table.concat(parts, " > ")
end
local function snapshot(wall, heap, offset)
  local f = {offset=offset, wall=wall, heap=heap, covered=covered, priorProbe=lastProbe,
    flagHandlerCalls=flagHandlerCalls, flagHandlerHeap=flagHandlerHeap,
    plateUnits=plateUnits, plateBindings=plateBindings,
    partial=broken, rows={}, actions={}, flags=flags, flagsBefore=flagsBefore, faction=faction, auras=auras,
    newPaths=newPaths, roster=roster, roles=roles, rosterBefore=rosterBefore, rolesBefore=rolesBefore,
    partyFlags=partyFlags, raidFlags=raidFlags, partyBefore=partyBefore, raidBefore=raidBefore}
  for source, b in pairs(rosterBatches) do
    if b.seq == seq then
      f.rosterBatches = f.rosterBatches or {}
      f.rosterBatches[source] = {calls=b.calls, ms=b.ms}
    end
  end
  local top = {}
  local heapLeader, outer
  local categories, loadTime = {}, 0
  for _, n in ipairs(touched) do
    ranked(top, n)
    if n.heap > 0 and (not heapLeader or n.heap > heapLeader.heap) then heapLeader = n end
    if not n.parent and (not outer or n.total > outer.total) then outer = n end
    categories[n.kind] = (categories[n.kind] or 0) + n.self
    if n.kind == "load scan" then
      local parent = n.parent
      while parent and parent.kind ~= "load scan" do parent = parent.parent end
      if not parent then loadTime = loadTime + n.total end
    end
  end
  f.categorySelf, f.loadScan = categories, loadTime
  if outer then f.outer = {path=path(outer), total=outer.total} end
  if heapLeader then f.heapScope = {path=path(heapLeader), net=heapLeader.heap} end
  for i, n in ipairs(top) do
    f.rows[i] = {path=path(n), self=n.self, total=n.total, calls=n.calls}
  end
  for action, group in pairs(actions) do
    if next(group) then
      local copy = {}
      for id, count in pairs(group) do copy[id] = count end
      f.actions[action] = copy
    end
  end
  return f
end
local function finishWindow()
  if window and window.edge then
    local windows = run[activeMode.windows]
    if #windows == MAX_WINDOWS then table.remove(windows, 1) end
    windows[#windows+1] = window
  end
  window = nil
end
local function event(_, e)
  if e == "UNIT_FLAGS" then
    if flags == 0 and Private.TracePlateCounts and run.slotFlagsCoverage.player == 1 then
      plateUnits, plateBindings = Private.TracePlateCounts()
    end
    flags = flags + 1
  elseif e == "UNIT_FACTION" then faction = faction + 1
  elseif e == "UNIT_AURA" then auras = auras + 1
  elseif e == "GROUP_ROSTER_UPDATE" then roster = roster + 1
  elseif e == "PLAYER_ROLES_ASSIGNED" then roles = roles + 1
  elseif e == activeMode.event then
    marked = true
  elseif e == "PLAYER_REGEN_ENABLED" or e == "PLAYER_REGEN_DISABLED" then
    if activeMode == entry and marked then run.interrupted = run.interrupted + 1 end
    finishWindow()
    marked = false
    discardBoundary = true
  else
    if window or marked then run.interrupted = run.interrupted + 1 end
    window, waitingCPU, marked = nil, nil, false
    discardBoundary = true
  end
end
local function clientMetric(name, metric)
  local ok, value = pcall(C_AddOnProfiler.GetAddOnMetric, name, metric)
  if ok and not isSecret(value) and type(value) == "number" then return value end
end
local function boundary()
  local now = clock()
  local heap = collectgarbage("count")
  if waitingCPU then
    local metric = Enum and Enum.AddOnProfilerMetric
    if metric and C_AddOnProfiler and C_AddOnProfiler.GetAddOnMetric and
        (not C_AddOnProfiler.IsEnabled or C_AddOnProfiler.IsEnabled()) then
      waitingCPU.nextCPU = clientMetric(addon, metric.LastTime)
      waitingCPU.nextContainerCPU = clientMetric("Blizzard_AuraContainer", metric.LastTime)
    end
    waitingCPU = nil
  end
  if depth > 0 then broken = true; depth = 0 end
  if lastClock and not discardBoundary then
    if marked then
      finishWindow()
      window = {start=now, index=0}
    end
    local comparison = (window and run[activeMode.near] or run.otherFrames)[flags > 0 and 1 or 2]
    comparison.total = comparison.total + 1
    if now - lastClock >= 25 then comparison.slow = comparison.slow + 1 end
    if heap - lastHeap >= 1024 then comparison.rises = comparison.rises + 1 end
    if window then
      local wall, delta = now - lastClock, heap - lastHeap
      -- Keep the old flags summary even when the first following frame is quiet.
      if window.index == 1 and window.edge then
        window.edge.flagsAfter, window.edge.partyAfter, window.edge.raidAfter = flags, partyFlags, raidFlags
      end
      local worstWall = not window.worst or wall > window.worst.wall
      local worstFA = not window.hot or covered > window.hot.covered
      local following = activeMode == entry and window.index == 1
      if following or worstWall or worstFA then
        local f = snapshot(wall, delta, window.index)
        if not window.edge then
          window.edge = f
          if activeMode == entry and Private.SharedPlayerGridCounts then
            f.playerGrids = Private.SharedPlayerGridCounts()
          end
        end
        if following then window.following = f end
        if worstWall then window.worst = f end
        if worstFA then window.hot = f end
        waitingCPU = f
      end
      window.index = window.index + 1
      if now - window.start >= 1000 then finishWindow() end
    elseif flags > 0 then
      local wall = now - lastClock
      if not run.flagControl or wall > run.flagControl.wall then
        run.flagControl = snapshot(wall, heap - lastHeap, 0)
        waitingCPU = run.flagControl
      end
    elseif partyFlags > 0 or raidFlags > 0 then
      local wall = now - lastClock
      if not run.slotControl or wall > run.slotControl.wall then
        run.slotControl = snapshot(wall, heap - lastHeap, 0)
        waitingCPU = run.slotControl
      end
    end
  elseif marked then
    run.interrupted = run.interrupted + 1
  end
  -- A partial interval (arm, loading, re-pull) is not evidence about the
  -- previous complete interval. Preserve a genuine zero separately.
  if lastClock and not discardBoundary then
    flagsBefore, rosterBefore, rolesBefore, partyBefore, raidBefore = flags, roster, roles, partyFlags, raidFlags
  else flagsBefore, rosterBefore, rolesBefore, partyBefore, raidBefore = nil, nil, nil, nil, nil end
  partyFlags, raidFlags = 0, 0
  roster, roles = 0, 0
  marked, discardBoundary = false, false
  plateUnits, plateBindings = nil, nil
  flags, faction, auras = 0, 0, 0
  flagHandlerCalls, flagHandlerHeap = 0, 0
  seq, covered, broken, newPaths = seq + 1, 0, false, 0
  for _, group in pairs(actions) do wipe(group) end
  wipe(touched)
  lastClock, lastHeap = now, heap
  lastProbe = clock() - now
end
local function slotCount(value, coverage, limit)
  if value == nil or coverage == 0 then return "?" end
  return tostring(value) .. (coverage < limit and "+" or "")
end
local function showFrame(label, f, slots, edge)
  say(("%s | %.1f ms interval | %.1f ms timed | %.1f ms outside timed scopes | UI heap %+.0f KB | next FA CPU %s | prior observer %.2f ms%s")
    :format(label, f.wall, f.covered, math.max(0,f.wall-f.covered), f.heap,
      f.nextCPU and ("%.1f ms"):format(f.nextCPU) or "unavailable", f.priorProbe,
      f.partial and " | incomplete scope" or ""))
  local cpu = f.nextContainerCPU and ("%.1f ms"):format(f.nextContainerCPU) or "unavailable"
  if f.flagHandlerCalls and (f.flagHandlerCalls > 0 or (f.flags or 0) > 0) then
    say(("  FA outer UNIT_FLAGS handlers: %d calls, %+.0f KB combined net UI heap during those calls")
      :format(f.flagHandlerCalls, f.flagHandlerHeap))
  end
  if f.plateUnits and f.plateBindings then
    say(("  First player flags | nameplates %d | Modern plate bindings %d"):format(f.plateUnits, f.plateBindings))
  end
  if f.playerGrids then
    local groups = {}
    for id, count in pairs(f.playerGrids) do groups[#groups+1] = id .. " (" .. count .. ")" end
    table.sort(groups)
    say("  Committed personal buff grids at interval end (cells per reader): "
      .. (#groups > 0 and table.concat(groups, ", ") or "none"))
  end
  if slots and f.partyFlags ~= nil then
    say(("  Player events: faction %d, aura %d | next Blizzard_AuraContainer CPU %s | new recorder paths %d")
      :format(f.faction, f.auras, cpu, f.newPaths))
  else
    say(("  Player events: flags %d (prior interval %s), faction %d, aura %d | next Blizzard_AuraContainer CPU %s | new recorder paths %d")
      :format(f.flags, tostring(f.flagsBefore or "?"), f.faction, f.auras, cpu, f.newPaths))
  end
  if f.roster ~= nil then -- Old saved frames did not observe either event.
    say(("  Raw events (current/prior): GROUP_ROSTER_UPDATE %d/%s, PLAYER_ROLES_ASSIGNED %d/%s")
      :format(f.roster, tostring(f.rosterBefore or "?"), f.roles, tostring(f.rolesBefore or "?")))
    if f.rosterBatches then
      for _, source in ipairs({"entry", "exit", "restriction", "timer", "other"}) do
        local b = f.rosterBatches[source]
        if b then
          say(("  Completed Modern raid-frame roster batches | caller %s | %d calls, %.2f ms inclusive")
            :format(source, b.calls, b.ms))
        end
      end
    else say("  Completed Modern raid-frame roster batches: 0") end
  end
  if slots and f.partyFlags ~= nil then
    say(("  UNIT_FLAGS deliveries (this/prior): player %s/%s, party slots %s/%s, raid slots %s/%s")
      :format(slotCount(f.flags, slots.player, 1), slotCount(f.flagsBefore, slots.player, 1),
        slotCount(f.partyFlags, slots.party, 4), slotCount(f.partyBefore, slots.party, 4),
        slotCount(f.raidFlags, slots.raid, 40), slotCount(f.raidBefore, slots.raid, 40)))
    if edge then
      say(("  UNIT_FLAGS deliveries at +1: player %s, party slots %s, raid slots %s")
        :format(slotCount(f.flagsAfter, slots.player, 1), slotCount(f.partyAfter, slots.party, 4),
          slotCount(f.raidAfter, slots.raid, 40)))
    end
  end
  if f.outer then
    say(("  Largest outer scope %.1f ms %s | load scans %.1f ms inclusive"):format(f.outer.total, f.outer.path, f.loadScan))
  end
  for i, row in ipairs(f.rows) do
    if i <= 3 then
      say(("  %.1f ms self (%.1f inclusive, x%d) %s"):format(row.self,row.total,row.calls,row.path))
    end
  end
  if f.heapScope then
    say(("  Largest observed net heap rise inside an outer scope: %+.0f KB during %s"):format(f.heapScope.net, f.heapScope.path))
  end
  for action, group in pairs(f.actions) do
    local ids = {}
    for id, count in pairs(group) do ids[#ids+1] = count > 1 and (id .. " x" .. count) or id end
    table.sort(ids)
    say("  " .. action .. " | " .. table.concat(ids, ", "))
  end
end
local function report(r, mode)
  if not r then say("No combat-" .. mode.name .. " trace saved."); return end
  local windows = r[mode.windows]
  say(("Combat-%s trace %s | %d saved %s | %d interrupted%s"):format(mode.name,r.version,#windows,mode.windows,r.interrupted,
    r.capped and " | path limit reached" or ""))
  local slots = r.slotFlagsCoverage
  if slots then
    say(("  UNIT_FLAGS filters verified at start: player %d/1, party %d/4, raid %d/40. Slots can alias one member. ? = unavailable; + = incomplete coverage."):format(slots.player,slots.party,slots.raid))
  end
  for _, label in ipairs({"start", "stop"}) do
    local c = r[label .. "Lists"]
    if c and c.available then
      say(("  %s: %d tracked Modern hosts, player UNIT_FLAGS explicitly registered on %d, %d other units, %d without unit tokens, %d unreadable, %d unregistered")
        :format(label, c.hosts, c.player, c.otherUnits, c.noUnits, c.unknown, c.unregistered))
    end
  end
  if slots and slots.player == 0 then
    say("  Player filter unverified. Player flags comparison unavailable.")
  else
    for _, key in ipairs({mode.near, "otherFrames"}) do
      local a,b = r[key][1],r[key][2]
      say(("  %s: player flags %d intervals, %d slow, %d grew 1 MiB; no player flags %d intervals, %d slow, %d grew 1 MiB (slow = 25 ms+)")
        :format(key == mode.near and "Near " .. mode.name or "Outside " .. mode.windows,a.total,a.slow,a.rises,b.total,b.slow,b.rises))
    end
  end
  for i, w in ipairs(windows) do
    showFrame(mode.label .. " " .. i .. " +0", w.edge, slots, true)
    local lastShown = 0
    if mode == entry then
      if w.following then
        showFrame("Entry " .. i .. " +1", w.following, slots)
        lastShown = 1
      else say("  +1 unavailable (no complete following interval).") end
    end
    if w.worst.offset > lastShown then
      showFrame("Worst after " .. mode.name .. " " .. i .. " +" .. w.worst.offset .. " frames", w.worst, slots)
    end
    if w.hot.offset > lastShown and w.hot.offset ~= w.worst.offset then
      showFrame("Most timed FA work after " .. mode.name .. " " .. i .. " +" .. w.hot.offset .. " frames", w.hot, slots)
    end
  end
  local playerVerified = not slots or slots.player == 1
  if r.flagControl and playerVerified then
    showFrame("Slowest player flags interval outside " .. mode.name .. " windows", r.flagControl, slots)
  end
  if r.slotControl then
    local qualifier = playerVerified and " with no player-filter delivery" or " (player filter unavailable)"
    showFrame("Slowest slot flags interval outside " .. mode.windows .. qualifier, r.slotControl, slots)
  end
end
local function stop()
  Private.exitTraceActive = false
  observer:SetScript("OnUpdate", nil)
  observer:UnregisterAllEvents()
  for _, frame in ipairs(slotObservers) do
    frame:SetScript("OnEvent", nil)
    frame:UnregisterAllEvents()
  end
  for name, old in pairs(savedHooks) do Private[name] = old end
  wipe(savedHooks)
  Private.exitTraceFrameNames = nil
  if activeMode == entry and marked then run.interrupted = run.interrupted + 1 end
  finishWindow()
  local r, mode = run, activeMode
  r.stopLists = Private.ExitTracePlayerLists()
  run, window, waitingCPU, roots, touched, actions, overflow, rosterBatches = nil,nil,nil,nil,nil,nil,nil,nil
  wipe(stack)
  depth = 0
  activeMode = nil
  ForeverAurasSaved[mode.saved] = r
  report(r, mode)
end
local function start(mode)
  if Private.ExitTraceProfilerBusy() then say("Stop the active or scheduled FA profile before starting the " .. mode.name .. " trace."); return end
  partyFlags, raidFlags, partyBefore, raidBefore = 0, 0, nil, nil
  local slots = armSlotFlags()
  if not observer then observer = CreateFrame("Frame"); observer:SetScript("OnEvent",event) end
  roots, touched, actions = {}, {}, {}
  overflow = newNode("scope",OTHER)
  activeMode = mode
  run = {version=WeakAuras.versionString or addon, [mode.windows]={}, interrupted=0, startLists=Private.ExitTracePlayerLists()}
  run.slotFlagsCoverage = slots
  for _, key in ipairs({mode.near,"otherFrames"}) do
    run[key] = {{total=0,slow=0,rises=0},{total=0,slow=0,rises=0}}
  end
  seq, covered, depth, broken, nodeCount, newPaths = 1, 0, 0, false, 0, 0
  flagHandlerCalls, flagHandlerHeap = 0, 0
  plateUnits, plateBindings = nil, nil
  flags, flagsBefore, faction, auras = 0, nil, 0, 0
  roster, roles, rosterBefore, rolesBefore, rosterBatches = 0, 0, nil, nil, {}
  lastClock, lastHeap, lastProbe, marked, discardBoundary = nil, 0, 0, false, false
  for _, pair in ipairs({{"System","system"},{"Aura","aura"},{"UID","animation"}}) do
    local suffix, kind = pair[1], pair[2]
    local a,b = "StartProfile"..suffix,"StopProfile"..suffix
    savedHooks[a],savedHooks[b] = Private[a],Private[b]
    Private[a] = function(id)
      if suffix == "UID" then id = Private.UIDtoID(id) or id end
      Private.ExitTraceBegin(kind,id)
    end
    Private[b] = function(id)
      if suffix == "UID" then id = Private.UIDtoID(id) or id end
      closeNamed(kind,isSecret(id) and "(unreadable)" or id or "(unknown)")
    end
  end
  local scan = Private.ScanForLoads
  savedHooks.ScanForLoads = scan
  Private.ScanForLoads = function(displays, eventName, ...)
    return Private.ExitTraceCallback("load scan", eventName, scan, displays, eventName, ...)
  end
  Private.exitTraceFrameNames = Private.ExitTraceBuildFrameNames()
  Private.exitTraceActive = true
  for _, e in ipairs({"PLAYER_REGEN_ENABLED","PLAYER_REGEN_DISABLED","PLAYER_LEAVING_WORLD","PLAYER_ENTERING_WORLD",
    "GROUP_ROSTER_UPDATE","PLAYER_ROLES_ASSIGNED"}) do observer:RegisterEvent(e) end
  local registered, receipt = pcall(observer.RegisterUnitEvent, observer, "UNIT_FLAGS", "player")
  local ok, exact
  if registered and (isSecret(receipt) or receipt ~= false) then
    ok, exact = pcall(readFlagFilter, observer, "player")
  end
  slots.player = ok and exact and 1 or 0
  if slots.player == 0 then observer:UnregisterEvent("UNIT_FLAGS") end
  for _, e in ipairs({"UNIT_FACTION","UNIT_AURA"}) do observer:RegisterUnitEvent(e,"player") end
  observer:SetScript("OnUpdate",boundary)
  say("Combat-" .. mode.name .. " trace armed. Play through the hitch, then use /fa " .. mode.command .. " stop between pulls.")
end
function Private.ExitTraceCommand(cmd, command)
  local mode = command == "entrytrace" and entry or exit
  if cmd == "hosts" then Private.ExitTraceHostReport()
  elseif cmd == "report" then report(ForeverAurasSaved[mode.saved], mode)
  elseif activeMode and activeMode ~= mode then
    say("Stop /fa " .. activeMode.command .. " first.")
  elseif cmd == "stop" or (not cmd and run) then
    if run then stop() else report(ForeverAurasSaved[mode.saved], mode) end
  elseif not cmd or cmd == "start" then
    if not run then start(mode) else say("Combat-" .. mode.name .. " trace is already running.") end
  else say("/fa " .. mode.command .. " start, stop, report, or hosts") end
end
