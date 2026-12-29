if not WeakAuras.IsLibsOK() then return end
---@type string
local AddonName = ...
---@class Private
local Private = select(2, ...)
local Display = Private.BlizzardAuraDisplay
if not Display then return end

-- Taking turns. When the player's flags change (a fight starts or ends, a
-- stun), the client rebuilds every aura list that filters by spell, all in
-- one frame. A list does that work in its own OnUpdate, so each one is marked
-- as needing it and then told to wait. It keeps showing what it has. A few
-- lists go on every frame until all have had their turn. Any display on any
-- unit takes part, whatever it looks like. No list is hidden or moved, and no
-- aura or unit state is read. The client keeps its own answers about a list
-- secret, so everything here goes by the calls the addon made itself.
local modes = Enum and Enum.OnUpdateMode
local WAIT, GO = modes and modes.Disabled, modes and modes.RunWhenVisibleOnce

-- One frame's work, in aura checks. A list costs its unit's usual number of
-- auras for every filter, and about twice more to read them.
local BUDGET = 900
-- What the lists that would look the same anyway (faCalm) get of it.
local CALM_BUDGET = 450
-- That is for frames of this length and longer. When they are shorter a frame takes
-- less, down to half of it: on a fast computer the same work is a longer hitch than its
-- frames are, and there are more of them to spread it over.
local FULL_FRAME = 0.01
-- About what the client gets through in one millisecond.
local PER_MS = 400
-- How long a list should wait at most, in seconds.
local LIMIT = 0.3
-- The same for a list that would look the same anyway. So the work in one
-- frame does not grow with the number of auras, it only lasts longer.
local CALM_LIMIT = 2
-- From this age on, new work can no longer take the whole frame from a list.
local AGED = 0.1
-- One frame never counts for more than this. A single long frame, common when
-- a fight starts, would otherwise send all lists at once.
local LONGEST = 0.1
-- Whatever is late is still spread over this many frames. On a very slow
-- machine the last lists then take longer than LIMIT.
local SPREAD = 3
-- A list the addon changed this recently has something new to show.
local RECENT = 0.1
-- Frames in which a refused release is tried again before events take over.
local TRIES = 10
-- So long after a fight, in seconds, a refusal says nothing about the client: what a
-- fight had closed can stay closed for some frames. After the first TRIES frames it is
-- asked ten times a second only.
local GRACE = 2

local live = setmetatable({}, {__mode = "k"})   -- lists that are switched on
local units = {}                                -- unit -> its lists
local touched = {}                              -- unit -> last aura change
local owed = {}                                 -- lists the client would not release
local totals = {generation = 0, waves = 0, delayed = 0, early = 0, batches = 0, overlap = 0, refused = 0}
local held, tries, serial, clock, lastGo, lastSerial = 0, 0, 0, 0, 0, 0
local failed, warned, running, lastElapsed = false, false, false, nil
local spent, spentAt = 0, 0                     -- work that runs in this frame without waiting
local people, moves = {}, 0                     -- member unit -> who that is, and since which change of the group
local coming = false                            -- when the last sign of a fight came, until it is over
local openSince, triedAt = -GRACE, 0            -- when the last fight was over, when a refused release was last tried
local waves = {}                                -- first due first: when it is due and what is left of it
local newest = {}                               -- the last one made, for lists that are calm (true) or not (false)
local frame

-- Every waiting list stands in ALL or CALM, in the order the events came. Lists
-- of a unit whose auras changed also stand in one of the first four lines, and
-- lists the addon switched for a fight (TakeTurn) in the one after those.
-- STARTING is for switched lists whose unit's auras changed a frame or two
-- before. They were off then, so they have not shown that change (Astra).
-- LATELY is for members whose auras changed a frame or two before the list
-- started to wait. Most of these have been read already, so they go behind a
-- change that has just come in, or a wave of buffs could hold that one up (Astra).
local AHEAD, MEMBERS, LATELY, SWITCHED, ALL, CALM = {head = 1, tail = 0}, {head = 1, tail = 0}, {head = 1, tail = 0}, {head = 1, tail = 0}, {head = 1, tail = 0}, {head = 1, tail = 0}
local STARTING = {head = 1, tail = 0}
-- The first half of a frame prefers new changes to STARTING, the rest of it the
-- other way round. So a wave of one kind cannot hold up the other (Astra).
local lanes = {AHEAD, STARTING, MEMBERS, LATELY, SWITCHED, ALL, CALM}
local Run

local function Secret(value) return issecretvalue and issecretvalue(value) end

local function Member(unit)
  return unit ~= "player" and (Private.multiUnitUnits.raid[unit] or Private.multiUnitUnits.party[unit]) or false
end

-- raid7 can be somebody else after any change of the group. Every new person
-- behind a unit gets a number, and each list keeps the number at which it was
-- last read. A list with a lower number than its unit shows somebody else. A
-- person the client does not tell counts as a new one, once per frame.
local function Person(unit)
  local ok, guid = pcall(UnitGUID, unit)
  if not ok or Secret(guid) or type(guid) ~= "string" then guid = nil end
  local known = people[unit]
  if not known then
    known = {guid = guid, since = moves}
    people[unit] = known
  elseif guid ~= known.guid or guid == nil and known.at ~= GetTime() then
    moves = moves + 1
    known.guid, known.since, known.at = guid, moves, GetTime()
  end
  return known
end

-- While a fight or another restriction lasts, the client refuses the addon everything
-- inside an aura icon, and every frame whose place depends on such a thing. A list that
-- still waits when this begins cannot be released and stands still to the end of it.
local function Hidden()
  return C_Secrets and C_Secrets.ShouldAurasBeSecret() or false
end
local function Closed()
  return InCombatLockdown() or Hidden()
end

-- Whether a frame or a text is part of an aura icon: there is a list above it.
local inside = setmetatable({}, {__mode = "k"})
local function Inside(region)
  if inside[region] ~= nil then return inside[region] end
  local ok, parent = pcall(region.GetParent, region)
  if not ok or Secret(parent) then return true, true end
  local known, uncertain = parent ~= nil and Display.trackedContainers[parent] == true
  if parent and not known then known, uncertain = Inside(parent) end
  if uncertain then return true, true end
  inside[region] = known
  return known
end

-- Whether the place of a frame depends on a part of an aura icon, or with `target` on
-- that frame. It follows the anchors as the client tells them, and what the client does
-- not tell counts as yes. `known` holds the answers of one look.
local function Depends(frame, known, target)
  if known[frame] ~= nil then return known[frame] end
  known[frame] = false -- a circle ends here
  local answer = frame == target or not target and Inside(frame)
  if not answer then
    local ok, count = pcall(frame.GetNumPoints, frame)
    if not ok or Secret(count) then
      answer = true
    else
      for i = 1, count do
        local read, _, to = pcall(frame.GetPoint, frame, i)
        if not read or Secret(to) or type(to) == "table" and Depends(to, known, target) then answer = true; break end
      end
    end
  end
  known[frame] = answer
  return answer
end

-- Whether a fight will close a list. Lists on unit frames and nameplates, and those of a
-- display outside a Smart Group, hang on no icon. A list the client refused during a
-- fight (faCloses) counts whatever its anchors say.
local look, lookAt = {}, nil
local function WillClose(list)
  if list.faCloses then return true end
  local data = list.faOwnerId and WeakAuras.GetData(list.faOwnerId)
  if data then
    -- The owner of a list that serves a whole row is the group itself.
    local group = data.blizzardFlow and data or Display.FlowGroup(data)
    if not group or group.blizzardFlowFrames == "UNITFRAME" or group.blizzardFlowFrames == "NAMEPLATE" then return false end
  end
  if lookAt ~= GetTime() then wipe(look); lookAt = GetTime() end
  return Depends(list, look)
end

local function Off()
  return failed or not WAIT or Private.db and Private.db.disableTrackerPacing
end

-- Kept with the list, as hundreds of them are asked in one frame.
local function Weigh(list)
  list.faWeight = (list.faUnit == "player" and 40 or 24) * ((list.faOn or 0) + 2)
end

-- The client always lets a list filter the buffs of the player and of group
-- members by spell. So a list with nothing but such buffs looks the same
-- after the event as before, until an aura of its unit changes (Hurry). All
-- its spells have to be known as public ones, as the client does not tell the
-- addon when a private aura changes.
local function Settle(list)
  list.faCalm = (list.faOrder == 1 or list.faOrder == 3) and not list.faOther and (list.faUnsure or 0) == 0 or nil
end

-- Refused releases are kept, shown by /fa exittrace paceinfo and tried again.
local function Resume(list)
  if pcall(list.SetOnUpdateMode, list, GO) then owed[list] = nil; return true end
  if not owed[list] then owed[list], totals.refused = true, totals.refused + 1 end
  return false
end

local function Join(lane, list)
  lane.tail = lane.tail + 1
  lane[lane.tail] = list
  if lane == ALL or lane == CALM then list.faBase, list.faSlot = lane, lane.tail
  else list.faLane, list.faEarly = lane, lane.tail end
end

-- An entry is out of date once its list has gone, or stands elsewhere.
local function Stands(lane, i)
  local list = lane[i]
  if lane == ALL or lane == CALM then return list.faBase == lane and list.faSlot == i end
  return list.faLane == lane and list.faEarly == i
end

-- The client said no. During a fight that list goes on when the fight is over
-- (OnEvent), right after one it is asked for in the next frames (Tick). Neither is a
-- reason to stop the others. Any other refusal is.
local function Refused(list)
  if Closed() then list.faCloses = true; return end
  failed, tries = failed or GetTime() - openSince >= GRACE, TRIES
  Run(true)
end

-- The list does its work in its next OnUpdate, this frame or the next.
local function Go(list, fromQueue)
  local weight = list.faTurn
  if not weight then return end
  -- Only normal, low priority work, once. Never take another turn from
  -- a list released for a change, a deadline repair or an imminent lock.
  list.faQuietAt = fromQueue == true and not list.faRepeat and list.faBase == CALM and not list.faLane and GetTime() or nil
  list.faRepeat = nil
  held = held - 1
  list.faWave.left = list.faWave.left - weight
  list.faTurn, list.faWave, list.faSlot, list.faLane, list.faEarly, list.faBase = nil, nil, nil, nil, nil, nil
  list.faGone, lastSerial, lastGo = serial, serial, GetTime()
  if not Resume(list) then Refused(list) end
end

-- The last moment in which every list can be released. The ones that may be closed
-- in a moment go now, with the rest of their row. The others go on waiting.
local closing = {}
local function BeforeFight()
  coming = GetTime()
  if held == 0 then return end
  for list in pairs(live) do
    if list.faTurn and WillClose(list) then closing[list.faRow or list] = true end
  end
  if next(closing) then
    for list in pairs(live) do
      if list.faTurn and closing[list.faRow or list] then Go(list) end
    end
    wipe(closing)
  end
end

-- Told by the row layout (SecretAuraFlow.lua) before it hangs a frame on something. In a
-- fight that can close the lists behind this frame, so the ones that wait go first.
function Display.BeforePlaced(frame, to)
  wipe(look)
  if held == 0 or not to or not (Closed() or coming and GetTime() - coming < 1) or not Depends(to, look) then return end
  local behind = {}
  for list in pairs(live) do
    if list.faTurn and Depends(list, behind, frame) then Go(list) end
  end
end

-- Told by every handler that has lists read again for this event, whichever
-- of them runs first. A list that already waited for its turn, and is another
-- person's now, goes at once.
local function CheckMember(unit)
  -- Not only when this call finds the change: another handler may have
  -- found it before.
  local since = Person(unit).since
  if held > 0 then
    for list in pairs(units[unit] or {}) do
      if list.faTurn and (list.faRead or -1) < since then list.faNewAt = GetTime(); Go(list) end
    end
  end
end

function Display.RosterChanged(only)
  if only then
    if people[only] then CheckMember(only) end
    return
  end
  for unit in pairs(people) do CheckMember(unit) end
end

local cut -- the line in which a big row was split, to go on with it first
local function Drain()
  for _, lane in ipairs(lanes) do
    for i = lane.head, lane.tail do
      -- Each for itself, as this is the way out after an error too. The client
      -- gets its list back whatever is wrong with the books.
      if lane[i] and Stands(lane, i) and not xpcall(Go, geterrorhandler(), lane[i]) then
        lane[i].faTurn = nil
        Resume(lane[i])
      end
      lane[i] = nil
    end
    lane.head, lane.tail = 1, 0
  end
  cut, held = nil, 0
  wipe(waves)
  wipe(newest)
end

local function Warn()
  if warned then return end
  warned = true
  if WeakAuras.prettyPrint then
    WeakAuras.prettyPrint("Aura list pacing stopped. If an icon looks out of date, /reload outside combat.")
  end
end

-- Lists of one row can depend on each other, icons in one and their widths in
-- another. They go in the same frame, unless the row is a very big one.
-- With aged, only lists that have waited that long.
local function Release(lane, budget, aged)
  local row
  while lane.head <= lane.tail do
    local i = lane.head
    local list = lane[i]
    if Stands(lane, i) then
      if budget <= 0 and (list.faRow ~= row or budget <= -BUDGET)
        or aged and list.faWave.due - clock > LIMIT - AGED then
        if list.faRow == row then cut = lane end
        return budget
      end
      row, budget = list.faRow, budget - list.faTurn
      Go(list, true)
    end
    lane[i] = nil
    lane.head = i + 1
  end
  lane.head, lane.tail = 1, 0
  return budget
end

local Tick
Run = function(on)
  if running == on then return end
  running = on
  frame:SetScript("OnUpdate", on and Tick or nil)
  lastElapsed = nil
end

Tick = function(_, elapsed)
  serial = serial + 1
  if failed then
    Drain()
    Warn()
    for list in pairs(owed) do Resume(list) end
    tries = tries - 1
  elseif held > 0 then
    -- What the rest of the addon did in this frame comes off the lists' share:
    -- displays loading, names, cooldowns. The lists can wait, those cannot.
    local part = math.max(0.5, math.min(1, math.min(elapsed, lastElapsed or elapsed) / FULL_FRAME))
    -- Keep the original cap while recently changed units are waiting.
    if AHEAD.head <= AHEAD.tail or MEMBERS.head <= MEMBERS.tail
        or STARTING.head <= STARTING.tail or LATELY.head <= LATELY.tail then part = 1 end
    local whole = BUDGET * part
    local budget = whole - PER_MS * (Private.WorkThisFrame() + (Private.CooldownWorkToCome and Private.CooldownWorkToCome() or 0))
    -- The frame of the event itself says nothing about the frame rate. It has
    -- enough to do without these lists, which start in the next one.
    if not lastElapsed then budget = 0 end
    local calm = budget - whole + CALM_BUDGET * part
    local need = 0
    if lastElapsed then
      clock = clock + math.min(elapsed, LONGEST)
      local length, due = math.max(0.001, math.min(elapsed, lastElapsed, LONGEST)), 0
      for i = #waves, 1, -1 do if waves[i].left <= 0 then table.remove(waves, i) end end
      -- No later list may join one that has just been taken out.
      wipe(newest)
      -- Slow frames carry more each, so that no list is late.
      for _, wave in ipairs(waves) do
        due = due + wave.left
        local share = due / math.max(SPREAD, math.floor((wave.due - clock) / length + 0.01))
        budget, calm = math.max(budget, share), math.max(calm, share)
        -- What the ones that have waited longest need to be on time.
        if wave.due - clock <= LIMIT - AGED then need = math.max(need, share) end
      end
    end
    -- How much of the frame the calm ones leave to the others.
    local others = budget - calm
    if spentAt == GetTime() then budget = budget - spent end
    totals.batches = totals.batches + 1
    if cut then
      local lane = cut
      cut = nil
      budget = budget - 1 + Release(lane, 1)
    end
    -- Auras that changed come first, with up to half of the frame. After a few
    -- changes of the group in a row the oldest lists could need all of it.
    if lastElapsed and (AHEAD.head <= AHEAD.tail or MEMBERS.head <= MEMBERS.tail
        or STARTING.head <= STARTING.tail or LATELY.head <= LATELY.tail) then
      local share = math.max(1, budget / 2)
      local used = share - Release(LATELY, Release(STARTING, Release(MEMBERS, Release(AHEAD, share))))
      budget = budget - used
      -- The oldest lists need that much less to be on time.
      need = math.max(0, need - used)
    end
    -- With a second event on top of an older one, the lists that have waited
    -- longest get half of the frame, so that new work cannot pass them again
    -- and again. At least one row of them goes, and as many as they need to be
    -- on time, even if the addon's own changes already used up this frame.
    local oldest = waves[1]
    if oldest and (waves[2] or budget - others <= 0) and oldest.due - clock <= LIMIT - AGED then
      local share = math.max(1, budget / 2, need)
      budget = budget - share + Release(CALM, Release(ALL, share, true), true)
    end
    for _, lane in ipairs(lanes) do
      if lane == CALM then budget = budget - others end
      budget = Release(lane, budget)
    end
  end
  -- What is still refused some frames after a fight was not closed by the fight.
  local again = not failed and next(owed) and not Closed()
  if again and (tries > 0 or GetTime() - triedAt >= 0.1) then
    tries, triedAt = math.max(0, tries - 1), GetTime()
    for list in pairs(owed) do Resume(list) end
    if tries == 0 and next(owed) and GetTime() - openSince >= GRACE then failed, tries = true, TRIES end
  end
  lastElapsed = elapsed
  -- Stay one more frame, in which the last released lists run at the latest.
  -- Nothing waits any more, so this only clears what is left in the lines.
  if held == 0 and serial > lastSerial and not (next(owed) and (again or failed and tries > 0)) then
    Drain()
    Run(false)
  end
end
-- An error would come again in every frame, and all lists that wait would keep
-- what they show. The way out for a refused release takes over: every list goes,
-- whatever the books say about it, and none waits any more in this session.
Tick = Private.Guarded(Tick, function()
  if failed then Run(false); return end
  failed, tries = true, TRIES
  for list in pairs(live) do owed[list] = true end
end)

-- Lists of one row are kept next to each other: one Modern Aura Group on one
-- unit, or the lists of one display. A list without an owner stands alone.
local function Row(list)
  if not list.faRow then
    local owner = list.faOwnerId
    local data = owner and WeakAuras.GetData(owner)
    if data and Display.FlowGroup(data) then owner = data.parent end
    list.faRow = owner and tostring(list.faUnit) .. ":" .. tostring(owner) or list
  end
  return list.faRow
end

local rows = {{}, {}, {}}
local function Sort(list, order)
  local row, heads = Row(list), rows[order]
  list.faNext = heads[row]
  heads[row] = list
end

local function EachRow(call, value)
  for _, heads in ipairs(rows) do
    for _, list in pairs(heads) do
      while list do
        local nextList = list.faNext
        list.faNext = nil
        call(list, value)
        list = nextList
      end
    end
    wipe(heads)
  end
end

-- The lists that start to wait in one frame belong together.
local function Wave(now, calm)
  local wave = newest[calm]
  if wave and wave.at == now then return wave end
  -- The way out comes first.
  Run(true)
  wave = {at = now, due = clock + (calm and CALM_LIMIT or LIMIT), left = 0}
  newest[calm] = wave
  local i = #waves + 1
  while i > 1 and waves[i - 1].due > wave.due do i = i - 1 end
  table.insert(waves, i, wave)
  return wave
end

-- Marking a list that is already marked does not wake it, so the client's own
-- answer to the same event changes nothing. The list is on the books before
-- the client is asked, so whatever goes wrong here is released again.
local function Hold(list, now, asked)
  -- Between the first sign of a fight and its start nothing may begin to wait that
  -- the fight could close. A sign that no fight follows, as some other restriction
  -- begins, counts for a second only.
  if failed or coming and GetTime() - coming < 1 and not Hidden() and WillClose(list) then list.faSoon = nil; return end
  -- What the addon itself asked for, after a change of the group or a loading
  -- screen, may bring something new.
  local calm, weight = list.faCalm == true and not list.faSoon and not asked, list.faWeight
  list.faRepeat = not asked and running and list.faGone and serial <= list.faGone or nil
  local wave = Wave(now, calm)
  list.faTurn, list.faWave = weight, wave
  -- What it was set up with before is read when its turn comes. So a change of
  -- the group after this is no reason to read it at once (Reread).
  list.faSetAt = nil
  wave.left = wave.left + weight
  held, totals.delayed = held + 1, totals.delayed + 1
  Join(calm and CALM or ALL, list)
  -- faSoon is the line itself, or true for the one its unit belongs in.
  local soon = list.faSoon
  if soon then Join(soon ~= true and soon or list.faOrder == 3 and MEMBERS or AHEAD, list) end
  list.faSoon = nil
  local marked = pcall(list.faRebuild, list)
  -- Gone already: something in that call asked for it right away.
  if marked and not list.faTurn then return end
  if marked and pcall(list.SetOnUpdateMode, list, WAIT) then return end
  if Closed() or GetTime() - openSince < GRACE then Go(list) else failed, tries = true, TRIES end
end

-- A calm list that can have something new waits no longer than any other.
local function Sooner(list)
  if list.faBase == CALM then
    local wave = Wave(GetTime(), false)
    if wave.due < list.faWave.due then
      list.faWave.left, wave.left = list.faWave.left - list.faTurn, wave.left + list.faTurn
      list.faWave = wave
      Join(ALL, list)
    end
  end
end

local function Early(list, lane)
  Join(lane, list)
  totals.early = totals.early + 1
  -- It has something to show now.
  Sooner(list)
end

-- An aura that changed just before a list starts to wait is among the work it
-- then waits with, if it has not run since. That can also be a change of the
-- frame before, when the lists had their turn earlier in that frame.
local function Since(now)
  return now - (GetTickTime and 2 * GetTickTime() + 0.005 or RECENT)
end
local function JustTouched(unit, now)
  local at = touched[unit]
  return at and at >= Since(now) and at or nil
end

-- A waiting list with a new aura goes ahead of the others, within the same
-- amount of work per frame. With lately, the change is from a frame before this
-- one. A new change takes a list out of that line again, and out of STARTING.
local function Hurry(unit, lately)
  local lists = units[unit]
  if not lists then return end
  local lane = Member(unit) and (lately and LATELY or MEMBERS) or AHEAD
  for list in pairs(lists) do
    if list.faTurn and list.faRepeat then
      -- A real update ends this extra wait for flags alone. Charge this
      -- release to the frame, as Collect did before the extra wait.
      local now = GetTime()
      if spentAt ~= now then spent, spentAt = 0, now end
      spent = spent + list.faTurn
      Go(list)
    elseif list.faTurn and (not list.faLane or list.faLane == SWITCHED
      or (list.faLane == LATELY or list.faLane == STARTING) and not lately) then Sort(list, 1) end
  end
  EachRow(Early, lane)
end

-- Lists the client rebuilds for this event: shown, and filtering by spell.
-- One with something new to show, or released a moment ago, is left alone. The
-- client does not say whether it has run yet. If the addon changed many lists
-- just before, the rest of those wait too, ahead of the others. A change made
-- late in a long frame is still recent in the next one.
local function Collect(unit)
  local total, now, recently = 0, GetTime(), RECENT + (GetTickTime and GetTickTime() or 0)
  local closed = Closed()
  for _, heads in ipairs(rows) do wipe(heads) end
  if spentAt ~= now then spent, spentAt = 0, now end
  for list in pairs(unit == "player" and live or units[unit] or {}) do
    if live[list] and not list.faTurn and (list.faSpells or 0) > 0 then
      local ok, visible = pcall(list.IsVisible, list)
      if closed and not ok then list.faCloses = true end
      if ok and not Secret(visible) and visible then
        local weight = list.faWeight
        local recent = math.max(list.faChanged or 0, list.faShown or 0) >= now - recently
        -- One that is read for a new person never waits: the label already
        -- names that person. Nor does one that was hidden when that person
        -- came (faUnread) and has not been read since.
        local known = list.faOrder == 3 and people[list.faUnit]
        local unread = list.faUnread or known and (list.faRead or -1) < known.since
        if unread then list.faUnread, list.faRead = nil, moves end
        if unread or list.faChanged == now or list.faNewAt and now - list.faNewAt <= recently or recent and spent + weight <= 3 * BUDGET
          or running and list.faGone and serial <= list.faGone and
            (not list.faQuietAt or list.faQuietAt == now or not list.faCalm or recent
              or not list.faUnit or JustTouched(list.faUnit, now) or WillClose(list))
          or owed[list] then
          spent = spent + weight
        else
          total = total + weight
          list.faSoon = recent or nil
          Sort(list, list.faOrder or 2)
        end
      end
    end
  end
  return total
end

local function OnEvent(_, event, unit, state)
  if event == "GROUP_ROSTER_UPDATE" then
    Display.RosterChanged()
    return
  elseif event == "UNIT_AURA" then
    if Secret(unit) or type(unit) ~= "string" then return end
    touched[unit] = GetTime()
    if held > 0 then Hurry(unit) end
    return
  elseif event == "PLAYER_REGEN_DISABLED" or event == "ADDON_RESTRICTION_STATE_CHANGED" and state ~= 0 and not Hidden() then
    -- Both come before anything is closed, the second one for a boss fight as well.
    BeforeFight()
    return
  elseif event == "PLAYER_REGEN_ENABLED" or event == "PLAYER_ENTERING_WORLD" or event == "ADDON_RESTRICTION_STATE_CHANGED" then
    if not Closed() and (coming or event == "PLAYER_ENTERING_WORLD") then openSince = GetTime() end
    coming = Closed() and GetTime()
    for list in pairs(owed) do Resume(list) end
    -- No fight closes what is refused now. It is asked for in the next frames too (Tick).
    if not coming and next(owed) then tries = TRIES; Run(true) end
    return
  elseif event == "PLAYER_LEAVING_WORLD" then
    if held > 0 then Drain() end
    return
  end
  if Off() or Secret(unit) or type(unit) ~= "string" then return end
  if unit ~= "player" and not Member(unit) then return end
  local total, now = Collect(unit), GetTime()
  -- A little work needs no turns. Many members can report in one frame.
  if total == 0 or held == 0 and spent + total <= BUDGET / 3 then
    spent = spent + total
    -- None of the lists just collected waits. The next rows start empty.
    for _, heads in ipairs(rows) do wipe(heads) end
    return
  end
  if held > 0 then totals.overlap = totals.overlap + 1 else totals.waves = totals.waves + 1 end
  EachRow(Hold, now)
  local since = Since(now)
  for changed, at in pairs(touched) do
    if at >= since then Hurry(changed, at < now) end
  end
end

-- What the addon told a list, kept once the client took it: which filters are
-- on, which of those name spells, and which name public spells only. Lists with
-- a filter by spell are rebuilt for the events.
local public = {}  -- spells the client said are not private, asked once a session
local function OnlyPublic(filters)
  local ids = type(filters) == "table" and filters.includeSpellIDs
  local private = C_UnitAuras and C_UnitAuras.AuraIsPrivate
  if type(ids) ~= "table" or not private then return false end
  for id in pairs(ids) do
    if Secret(id) or type(id) ~= "number" then return false end
    if not public[id] then
      local ok, answer = pcall(private, id)
      if not ok or Secret(answer) or answer ~= false then return false end
      public[id] = true
    end
  end
  return true
end

local function Note(list, slot, key, on, spells, sure)
  local known = slot and "faSlots" or "faGroups"
  local filters = list[known]
  if not filters then filters = {}; list[known] = filters end
  local old = filters[key] or 0
  if on == nil then on = old % 2 == 1 end
  if spells == nil then spells, sure = old % 4 >= 2, old >= 4 end
  filters[key] = (on and 1 or 0) + (spells and 2 or 0) + (sure and 4 or 0)
  list.faUnsure = (list.faUnsure or 0) - (old % 2 == 1 and old < 4 and 1 or 0) + (on and not sure and 1 or 0)
  Settle(list)
  list.faOn = (list.faOn or 0) - old % 2 + (on and 1 or 0)
  list.faSpells = (list.faSpells or 0) - (old % 4 == 3 and 1 or 0) + (on and spells and 1 or 0)
  Weigh(list)
end

-- Anything but buffs can look different after such an event.
local function Kind(list, filter)
  if type(filter) ~= "string" or Secret(filter) or not filter:find("HELPFUL", 1, true) or filter:find("HARMFUL", 1, true) then
    list.faOther = true
    Settle(list)
  end
end

local function BySpell(filters)
  return type(filters) == "table" and (filters.includeSpellIDs ~= nil or filters.excludeSpellIDs ~= nil)
end

local after = {
  SetEnabled = function(list, enabled) live[list] = enabled and true or nil end,
  SetUnit = function(list, unit)
    if list.faUnit and units[list.faUnit] then units[list.faUnit][list] = nil end
    list.faUnit, list.faRow = not Secret(unit) and type(unit) == "string" and unit or nil, nil
    list.faOrder = list.faUnit == "player" and 1 or list.faUnit and Member(list.faUnit) and 3 or 2
    Weigh(list)
    Settle(list)
    list.faNewAt = GetTime()
    if list.faOrder == 3 and not people[list.faUnit] then Person(list.faUnit) end
    if not list.faUnit then return end
    local lists = units[list.faUnit]
    if not lists then lists = setmetatable({}, {__mode = "k"}); units[list.faUnit] = lists end
    lists[list] = true
  end,
  AddAuraGroup = function(list, key, filter, options)
    Kind(list, filter)
    local filters = options and options.candidateFilters
    Note(list, false, key, true, BySpell(filters), OnlyPublic(filters))
  end,
  AddAuraSlot = function(list, key, filter, options)
    Kind(list, filter)
    local filters = options and options.candidateFilters
    Note(list, true, key, true, BySpell(filters), OnlyPublic(filters))
  end,
  SetAuraGroupFilterString = function(list, _, filter) Kind(list, filter) end,
  SetAuraSlotFilterString = function(list, _, filter) Kind(list, filter) end,
  -- A weapon enchant is no aura of the unit and has events of its own.
  AddItemEnchantment = function(list) list.faOther = true; Settle(list) end,
  SetAuraGroupCandidateFilters = function(list, key, filters) Note(list, false, key, nil, BySpell(filters), OnlyPublic(filters)) end,
  SetAuraSlotCandidateFilters = function(list, key, filters) Note(list, true, key, nil, BySpell(filters), OnlyPublic(filters)) end,
  SetAuraGroupEnabled = function(list, key, enabled) Note(list, false, key, enabled and true or false) end,
  SetAuraSlotEnabled = function(list, key, enabled) Note(list, true, key, enabled and true or false) end,
}
local changes = {"SetEnabled", "SetUnit", "UpdateAllAuras", "AddAuraGroup", "AddAuraSlot",
  "SetAuraGroupCandidateFilters", "SetAuraSlotCandidateFilters", "SetAuraGroupEnabled", "SetAuraSlotEnabled",
  "SetAuraGroupFilterString", "SetAuraSlotFilterString", "SetAuraGroupSortMethod", "SetAuraSlotSortMethod",
  "SetAuraGroupMaxFrameCount", "SetAuraGroupLayout", "SetFlowLayoutAxis", "SetFlowLayoutAnchorPoint",
  "SetFlowLayoutGrowthDirection", "SetFlowLayoutPadding", "SetFlowLayoutMaximumLineSize",
  "AddItemEnchantment", "SetItemEnchantmentEnabled", "SetItemEnchantmentSortMethod", "SetItemEnchantmentLayout"}

-- A calm list that turns out to have something new waits no longer than others.
local function Wake(list)
  if list.faTurn and list.faBase == CALM and not list.faLane then Early(list, list.faOrder == 3 and MEMBERS or AHEAD) end
end

local function Shown(list)
  list.faShown = GetTime()
  Wake(list)
end

-- Something new to show does not wait.
local function Changed(list)
  list.faChanged, list.faRead = GetTime(), moves
  if list.faTurn then Go(list) elseif owed[list] then Resume(list) end
end

-- A change in the raid: the addon has every member's lists read again, since
-- raid7 can be somebody else now. All of that ran in one frame. Lists of a
-- member who stayed show the right auras already and take their turn. A slot
-- with somebody new in it is read at once, whatever it costs: its label has
-- the new name, and the old person's auras under it would be wrong.
-- A display that says "nobody has it" is read at once (Display.rereadAt), as
-- it cannot tell a list that is late from an aura that is missing. So is one
-- that is hidden until its first flash is over (faAtOnce).
local atOnce, atOnceAt = {}, nil
local function Reread(list, original)
  local now, unit = GetTime(), list.faUnit
  if spentAt ~= now then spent, spentAt = 0, now end
  if atOnceAt ~= now then wipe(atOnce); atOnceAt = now end
  if list.faAtOnce == now then atOnce[Row(list)] = true end
  local wait = not Off() and live[list] and unit and unit ~= "pet" and Member(unit)
    -- One the addon has just changed is read at once. But if it waits already,
    -- nothing has changed it since (Changed lets a list go), as after TakeTurn.
    -- A message of the group in the frame of the pull is no reason to read it.
    and (list.faChanged ~= now or list.faTurn)
    and Display.rereadAt ~= now and list.faAtOnce ~= now and not owed[list]
    -- Released a moment ago and maybe not run yet: not held a second time.
    and not (running and list.faGone and serial <= list.faGone)
  if wait then
    local ok, visible = pcall(list.IsVisible, list)
    wait = ok and not Secret(visible) and visible
  end
  if not wait then
    if live[list] then spent = spent + list.faWeight end
    if unit and list.faOrder == 3 then
      local new = (list.faRead or -1) < Person(unit).since
      if new then list.faNewAt = now end
      -- A visible list reads in this frame. A hidden one only once it is shown.
      if new or list.faUnread then
        local ok, visible = pcall(list.IsVisible, list)
        list.faUnread = not (ok and not Secret(visible) and visible) or nil
      end
    end
    Changed(list)
    return original(list)
  end
  local stayed = (list.faRead or -1) >= Person(unit).since and not list.faUnread
  list.faUnread = nil
  local row, weight = Row(list), list.faWeight
  if not stayed then atOnce[row], list.faNewAt = true, now
  else
    -- Set up or told of a new person a moment ago, and maybe not read since.
    local last = math.max(list.faSetAt or 0, list.faNewAt or 0, list.faShown or 0)
    if now - last <= RECENT + (GetTickTime and GetTickTime() or 0) then atOnce[row] = true end
  end
  if list.faTurn and not atOnce[row] then
    -- Not ahead of the others: this is every list of the group, and one with a
    -- new aura could not pass them then.
    Sooner(list)
    atOnce[row] = false
    return original(list)
  end
  -- The lists of one row do the same.
  if atOnce[row] == nil then atOnce[row] = spent + weight <= BUDGET / 3 end
  if atOnce[row] then
    spent = spent + weight
    Changed(list)
    return original(list)
  end
  -- A refusal is the caller's, as before. Nothing waits yet.
  original(list)
  -- The aura change can come before the news of the group, or in the frame before
  -- the addon answers to that. A short buff could be over before the list has
  -- its turn, so this one goes ahead of the lists without a change (Astra).
  local touch = JustTouched(unit, now)
  list.faSoon = touch and (touch < now and LATELY or true) or nil
  local wave = newest[false]
  if not wave or wave.at ~= now then
    if held > 0 then totals.overlap = totals.overlap + 1 else totals.waves = totals.waves + 1 end
  end
  Hold(list, now, true)
end

-- For a caller that has just changed many lists in the first frame of a fight.
-- What does not fit into that frame is read in the next ones, ahead of the
-- lists that only wait because of the event. An aura that changes meanwhile
-- goes before all of them.
function Display.TakeTurn(list)
  local now = GetTime()
  if Off() or not live[list] or list.faTurn or list.faOrder ~= 3 or owed[list] or list.faNewAt == now then return end
  local ok, visible = pcall(list.IsVisible, list)
  if not ok or Secret(visible) or not visible then return end
  if spentAt ~= now then spent, spentAt = 0, now end
  if spent + list.faWeight <= BUDGET / 3 then spent = spent + list.faWeight; return end
  -- What was off until now cannot have shown a change of a moment ago. The
  -- other lists of its unit listened all along and stay where they are (Astra).
  list.faSoon = JustTouched(list.faUnit, now) and STARTING or SWITCHED
  -- Release tells the rows apart by it. In the first fight nobody has asked yet.
  Row(list)
  Hold(list, now, true)
end

local function Finish(note, list, a, b, c, ...)
  if note then note(list, a, b, c) end
  return ...
end

-- One function for all lists, not one per list.
local shared = {}
local function Notify(name, original)
  local entry = shared[name]
  if not entry or entry.original ~= original then
    local note = after[name]
    entry = {original = original, call = name == "UpdateAllAuras" and function(list) return Reread(list, original) end
      or function(list, a, b, c, ...)
      Changed(list)
      list.faSetAt = list.faChanged
      return Finish(note, list, a, b, c, original(list, a, b, c, ...))
    end}
    shared[name] = entry
  end
  return entry.call
end

-- Called for every list the addon makes.
function Display.TrackTurns(list)
  if not WAIT or not list.SetOnUpdateMode or list.faRebuild then return end
  Weigh(list)
  -- A hidden list hears of no aura. What it shows when it comes back is old
  -- until it is read, so that moment counts like a change by the addon.
  list.faShown = GetTime()
  if not (list.HookScript and pcall(list.HookScript, list, "OnShow", Shown)) then list.faOther = true end
  list.faRebuild = list.UpdateAllAuras
  for _, name in ipairs(changes) do
    if list[name] then list[name] = Notify(name, list[name]) end
  end
  if not frame then
    frame = CreateFrame("Frame")
    Private.frames["Aura List Turns"] = frame
    frame:SetScript("OnEvent", Private.ProfiledEvent("aura (modern) - turns", OnEvent))
    for _, event in ipairs({"UNIT_AURA", "UNIT_FLAGS", "UNIT_FACTION", "GROUP_ROSTER_UPDATE", "PLAYER_REGEN_DISABLED", "PLAYER_REGEN_ENABLED",
        "ADDON_RESTRICTION_STATE_CHANGED", "PLAYER_LEAVING_WORLD", "PLAYER_ENTERING_WORLD"}) do
      frame:RegisterEvent(event)
    end
  end
end

-- The capture, the load queue and /fa exittrace paceon, paceoff and paceinfo.
local function Owed()
  local count = 0
  for _ in pairs(owed) do count = count + 1 end
  return count
end

function Private.TrackerPaceReturning()
  return held > 0 or lastGo == GetTime()
end

function Private.TrackerPaceSnapshot()
  local t = {on = not Off(), failed = failed, pending = held, owed = Owed()}
  for key, value in pairs(totals) do t[key] = value end
  return t
end

function Display.TrackerPaceBusy()
  return not Off()
end

function WeakAuras.TrackerPace(mode)
  if mode == "off" or mode == "on" then
    if Private.db then Private.db.disableTrackerPacing = mode == "off" or nil end
    totals.generation = totals.generation + 1
    if mode == "off" and held > 0 then Drain() end
    for list in pairs(owed) do Resume(list) end
    if mode == "on" and not next(owed) then failed, warned = false, false end
  end
  if not WAIT then return "Aura list pacing unavailable | the client has no OnUpdate modes" end
  local lists, calm, count = 0, 0, Owed()
  for list in pairs(live) do lists, calm = lists + 1, calm + (list.faCalm and 1 or 0) end
  return ("Aura list pacing %s | %d lists, %d of them calm, %d waiting%s | waves %d, delayed %d, early %d, overlapping %d, refused %d"):format(
    failed and "STOPPED" or Off() and "off | saved for all characters" or "ON", lists, calm, held,
    count > 0 and (" | %d could not resume, /reload outside combat"):format(count) or "",
    totals.waves, totals.delayed, totals.early, totals.overlap, totals.refused)
end
