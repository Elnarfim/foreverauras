-- Modified for ForeverAuras, 2026-10-07.
-- Modifications Copyright (C) 2026 ForeverAuras. Licensed under the GNU GPL v2 (see LICENSE).
if not WeakAuras.IsLibsOK() then return end
local _, Private = ...

local gcdStates = {}
local gcdStateSince = {}
-- Spells last seen on a real cooldown: an unreadable moment (a GCD in combat)
-- keeps them on cooldown until Blizzard reports the cooldown inactive.
local knownOnCooldown = {}

-- ForeverAuras (1.3.6-cd.1, Astra's combat-start candidate): the per-frame
-- reader cache is declared here so the GCD sweep can leave its raw cooldown
-- read in it (ReadSpellCooldownInfo, below the cache's description).
local cooldownCache, cooldownCacheFrame = {}, nil
local baseCache = {}
local cacheGeneration = 0
local ReadSpellCooldownInfo

-- A dynamic request can visit a different spell each frame. Keep a working
-- set for ordinary cooldowns, but retire older raw answers, native timers and
-- display variants together. Never evict this generation's reads, including
-- the raw sweep before any display has asked for a variant. GCD flags and
-- real cooldown history are evidence across generations and stay independent.
local cacheKeys, cacheHand = {}, 1
local CACHE_TARGET, KEEP_GENERATIONS = 128, 16
local function TrimSpellCache(budget, target)
  local oldest = cacheGeneration - KEEP_GENERATIONS
  for i = 1, budget do
    local count = #cacheKeys
    if count <= target then break end
    if cacheHand > count then cacheHand = 1 end
    local id = cacheKeys[cacheHand]
    local base = baseCache[id]
    if (base.generation or 0) < oldest and (base.rawGeneration or 0) < oldest then
      baseCache[id], cooldownCache[id] = nil, nil
      cacheKeys[cacheHand] = cacheKeys[count]
      cacheKeys[count] = nil
    else
      cacheHand = cacheHand + 1
    end
  end
end

local function NewSpellBase(id)
  -- An unusually large set of new IDs in one generation should not grow
  -- the backlog faster than subsequent generations can drain it.
  if #cacheKeys >= CACHE_TARGET then TrimSpellCache(2, CACHE_TARGET - 1) end
  local base = {}
  baseCache[id] = base
  cacheKeys[#cacheKeys + 1] = id
  return base
end

-- isOnGCD is authoritative only while handling SPELL_UPDATE_COOLDOWN.
function Private.UpdateSpellCooldownGCD(spellID)
  local info = ReadSpellCooldownInfo(spellID, "cooldown info query (GCD flags)")
  local wasOnGCD = gcdStates[spellID] == true
  gcdStates[spellID] = nil
  -- Only cache an explicit public flag; an unavailable/secret value is unknown.
  if info and not issecretvalue(info.isOnGCD) and type(info.isOnGCD) == "boolean" then
    gcdStates[spellID] = info.isOnGCD
  end
  if gcdStates[spellID] ~= true then
    gcdStateSince[spellID] = nil
  elseif not wasOnGCD then
    gcdStateSince[spellID] = GetTime()
  end
end

function Private.GetSpellCooldownGCDFlag(spellID)
  return gcdStates[spellID], gcdStateSince[spellID]
end

-- Prefer the fresh filtered timer; the event-scoped flag may be stale.
function Private.IsSpellCooldownGCD(spellID, freshGeneration)
  -- The built-in spell trigger may have read a fresh duration in this invocation.
  -- Discard its generation if another cooldown event or frame intervened.
  local duration, info
  if freshGeneration and freshGeneration == cacheGeneration and cooldownCacheFrame == GetTime() then
    local base = baseCache[spellID]
    if base and base.generation == freshGeneration then
      duration = base.cooldown
      -- A sweep can predate the first swipe. Reuse only a numeric clock
      -- fetched directly with this timer.
      if not base.infoFromSweep then info = base.info end
    end
  end
  duration = duration or C_Spell.GetSpellCooldownDuration(spellID, true)
  if duration then
    local zero = duration:IsZero()
    if not issecretvalue(zero) then return zero, info end
    return nil
  end
  return gcdStates[spellID]
end

function Private.ClearSpellCooldownGCD()
  wipe(gcdStates)
  wipe(gcdStateSince)
  wipe(knownOnCooldown)
end

-- Clear known GCD-only displays with an owned zero duration; otherwise use Blizzard's timer.
local emptyCooldownDuration
function Private.GetSpellCooldownDurationWithoutGCD(spellID, onGCD)
  if onGCD == true then
    if not emptyCooldownDuration then
      emptyCooldownDuration = C_DurationUtil.CreateDuration()
    end
    return emptyCooldownDuration
  end
  return C_Spell.GetSpellCooldownDuration(spellID, true)
end

-- The cooldown APIs are slow on this client (a few tenths of a millisecond
-- each), and one cooldown icon reads them several times per update. Results
-- are kept for the rest of the frame: game state only changes between frames.
-- The tables are kept across frames too, and refilled: a cast makes every
-- cooldown icon read its spell, and the tables and client results that used
-- to be made for each read (over a hundred kilobytes per cast) kept the
-- garbage collector busy for milliseconds in the frames that followed.
-- The client is asked once per spell and frame (ReadSpellBase); each variant
-- of the data (track, GCD, loss of control) is derived from that.
-- (The cache tables are declared above UpdateSpellCooldownGCD.)

-- ForeverAuras (1.3.6-cd.1): the frame the cache serves. A new frame, or an
-- invalidation (a cooldown event), starts a new generation: nothing read
-- before it is served after it.
local function BeginCacheFrame()
  local now = GetTime()
  if cooldownCacheFrame ~= now then
    cooldownCacheFrame = now
    cacheGeneration = cacheGeneration + 1
    -- Drain an old burst incrementally. No timers, events or full cache walks.
    if #cacheKeys > CACHE_TARGET then TrimSpellCache(8, CACHE_TARGET) end
  end
end

-- ForeverAuras (1.3.6-cd.1, Astra's combat-start candidate): the GCD sweep on
-- SPELL_UPDATE_COOLDOWN asks C_Spell.GetSpellCooldown for every watched spell,
-- and the cooldown check that follows in the same frame asked again for each
-- of them (ReadSpellBase). The sweep's raw answer is kept with the spell's
-- base record, stamped with the current generation; ReadSpellBase reuses it
-- only while that generation stands (same frame, no cooldown/charge/
-- restriction event since - each of those invalidates the cache, so a second
-- event in the same frame reads afresh). The answer is stored as given, nil
-- included; nothing in it is compared here. No update is delayed by this.
function ReadSpellCooldownInfo(spellID, counter)
  BeginCacheFrame()
  local base = baseCache[spellID]
  if not base then base = NewSpellBase(spellID) end
  local info = C_Spell.GetSpellCooldown(spellID)
  base.rawInfo, base.rawGeneration = info, cacheGeneration

  return info
end

-- The immediate numeric check for the named spell can use this callback's raw answer.
-- Full sweeps and independent public callers read the game again.
function Private.NamedEventCooldownInfo(spellID)
  local base = baseCache[spellID]
  if cooldownCacheFrame == GetTime() and base and base.rawGeneration == cacheGeneration then
    local info = base.rawInfo
    if info and not hasanysecretvalues(info.startTime, info.duration, info.isEnabled, info.modRate) then return info end
  end
end

-- Called when a cooldown event arrives: a cast finishing and the cooldown it
-- starts can be reported in the same frame, so values read before the event
-- must not be served to the trigger that handles it.
function Private.InvalidateSpellCooldownCache()
  cooldownCacheFrame = nil
end
local cooldownCacheFields = {"cooldown", "wandLockout", "lockoutGate", "conditionOnCooldown", "conditionDuration", "gcdOnly", "onCooldown",
  "paused", "count", "ready", "charges", "maxCharges", "recharging", "chargeDuration", "textDuration",
  "wandAppearanceDuration", "duration"}
local ReadSpellBase, FillSpellCooldownData

-- A test override or the current variant. The next cache refresh may refill either table.
local function ReadSpellCooldownVariant(spellID, track, showGCD, showLossOfControl, realOnly, wantFreshGCD, readinessOnly)
  local test = Private.testSpellCooldown
  if test and test.id == spellID and track ~= "charges" and not realOnly then
    return test.data, nil, true
  end
  BeginCacheFrame()
  local variant = (track == "charges" and 1 or track == "cooldown" and 2 or 0) + (showGCD and 4 or 0) + (showLossOfControl and 8 or 0)
  local bySpell = cooldownCache[spellID]
  if not bySpell then bySpell = {}; cooldownCache[spellID] = bySpell end
  local entry = bySpell[variant]
  if not entry then entry = {generation = 0, data = {}, present = false}; bySpell[variant] = entry end
  local freshGeneration, readyGeneration
  if entry.generation ~= cacheGeneration then
    entry.generation = cacheGeneration
    local base
    base, freshGeneration, readyGeneration = ReadSpellBase(spellID, wantFreshGCD, readinessOnly)
    -- Never publish a timerless readiness result as a display variant.
    if base and base.timerOwed then entry.generation = 0 end
    entry.present = base ~= nil and FillSpellCooldownData(entry.data, base, spellID, track, showGCD, showLossOfControl)
  else
       -- (dev.104) a second request this frame, no client query
  end
  if not entry.present then return end
  return entry.data, freshGeneration, nil, readyGeneration
end

-- Pass an output table to retain a copy across later cache refreshes.
function Private.GetSpellCooldownData(spellID, track, showGCD, showLossOfControl, into, realOnly, wantFreshGCD, readinessOnly)
  local data, generation, isTest = ReadSpellCooldownVariant(spellID, track, showGCD, showLossOfControl, realOnly, wantFreshGCD, readinessOnly)
  if not data then return end
  if not into then return data end
  wipe(into)
  if isTest then
    for key, value in pairs(data) do into[key] = value end
  else
    for _, key in ipairs(cooldownCacheFields) do into[key] = data[key] end
  end
  if generation then return into, generation end
  return into
end

-- ForeverAuras (dev.104, Astra's combat polish candidate): borrow only this
-- frame's current-generation info; invalidation still forces a fresh read.
function Private.GetCachedSpellCooldownInfo(spellID)
  local base = baseCache[spellID]
  if cooldownCacheFrame == GetTime() and base and base.generation == cacheGeneration and base.valid then

    return base.info
  end
     -- the fallback's own client query
  return C_Spell.GetSpellCooldown(spellID)
end

-- The client's answers for a spell, read once per frame and shared by every
-- variant: the cooldown info and charges tables, the filtered (GCD-free) and
-- unfiltered duration objects, the charge duration and the cast count.
function ReadSpellBase(spellID, wantFreshGCD, readinessOnly)
  local base = baseCache[spellID]
  if base and base.generation == cacheGeneration then
    if base.timerOwed and not readinessOnly then
      base.cooldown = C_Spell.GetSpellCooldownDuration(spellID, true)
      base.timerOwed = nil

      return base, nil, base.cooldown and cacheGeneration
    end
    return base.valid and base or nil
  end
  if not base then base = NewSpellBase(spellID) end
  base.generation, base.timerOwed = cacheGeneration, nil
  local info
  local rawAvailable = base.rawGeneration == cacheGeneration
  if rawAvailable then
    -- The GCD sweep or the displayed wand comparison already read the raw clock.
    info = base.rawInfo


  else
    info = C_Spell.GetSpellCooldown(spellID)
    if spellID == 5019 then base.rawInfo, base.rawGeneration = info, cacheGeneration end

  end
  local charges = C_Spell.GetSpellCharges(spellID)
  -- (dev.106, Astra's dev.105 review) the cache core's own queries, counted whether or not the spell has
  -- data: the two reads above, then the derived reads below; not every cooldown API call of the addon
  if not info then knownOnCooldown[spellID] = nil end
  local wasValid = base.valid
  base.valid = (info or charges) ~= nil
  if not base.valid then
    -- An unavailable spell can remain watched. Do not pin the previous
    -- snapshot or its timer in the base while invalid reads keep it hot.
    base.info, base.charges, base.cooldown = nil, nil, nil
    base.chargeDuration, base.unfiltered, base.count = nil, nil, nil
    base.rawInfo = nil
    -- Drop ownership once on a transition to missing. An outer caller may
    -- still be finishing its previous read, so leave its table untouched.
    if wasValid then cooldownCache[spellID] = nil end
    return
  end
  base.info, base.charges = info, charges
  -- Only the readiness sweep may defer creating a duration object.
  -- A public, enabled but inactive spell with no charges needs no timer
  -- to classify it. Keep every active, paused, unknown and wand read intact.
  if readinessOnly and info and not charges and not hasanysecretvalues(info.isEnabled, info.isActive)
      and info.isEnabled == true and info.isActive == false
      and Private.WandSnapshotsIdle and Private.WandSnapshotsIdle() then
    base.cooldown, base.timerOwed = nil, true
  else
    base.cooldown = C_Spell.GetSpellCooldownDuration(spellID, true)
  end
  base.unfiltered = nil
  base.chargeDuration = charges and C_Spell.GetSpellChargeDuration(spellID) or nil
  base.count = C_Spell.GetSpellCastCount(spellID)
  local zero
  -- Only an enabled, active spell uses the filtered timer to distinguish its
  -- own cooldown from the GCD. Keep the timer itself for every display.
  if base.cooldown and info and info.isEnabled and info.isActive then
    local result = base.cooldown:IsZero()
    if not issecretvalue(result) then zero = result end
  end
  base.zero = zero


  -- The filtered timer is always fresh here. Record where the raw answer
  -- came from before returning its generation. Shoot (5019) also stamps
  -- rawGeneration on a direct read, so that stamp cannot tell us later.
  if wantFreshGCD and info and base.cooldown then
    base.infoFromSweep = rawAvailable
    return base, cacheGeneration, cacheGeneration
  end
  return base, nil, base.cooldown and cacheGeneration
end

-- Reuse only the filtered clock acquired inside this very invocation.
-- Earlier sweeps, another event, a new frame and simulated spells do
-- not qualify. Never substitute the charge clock or an unfiltered GCD.
function Private.FreshReadyTimer(id, generation)
  if cacheGeneration == generation and cooldownCacheFrame == GetTime() then
    local base = baseCache[id]
    if base and base.generation == generation and base.valid then return base.cooldown end
  end
end

-- The wand comparison only uses Shoot's start and duration. Keep the same
-- snapshot as other displayed cooldowns without fetching its charges, count
-- and filtered duration. A configured Shoot icon still requests those itself.
local function ReadShootCooldownInfo()
  local base = baseCache[5019]
  local info
  if base and base.rawGeneration == cacheGeneration then
    info = base.rawInfo
  else
    info = ReadSpellCooldownInfo(5019, "cooldown wand comparison query")
  end
  if not info then knownOnCooldown[5019] = nil end
  return info
end

-- Fills `result` for one variant from the spell's base reads. Returns true
-- when the spell has cooldown data.
function FillSpellCooldownData(result, base, spellID, track, showGCD, showLossOfControl)
  wipe(result)
  -- Only a readiness sweep with public enabled + inactive flags, no
  -- charges and no wand work may defer its timer. It needs no display
  -- calculations. The caller already marked this variant non-reusable.
  if base.timerOwed and track == "cooldown" and not showGCD and not showLossOfControl then
    knownOnCooldown[spellID] = nil
    result.ready, result.count = true, base.count
    result.conditionOnCooldown, result.onCooldown = false, false
    result.wandLockout, result.gcdOnly, result.paused = false, false, false
    return true
  end
  local info, charges, cooldown, zero = base.info, base.charges, base.cooldown, base.zero
  -- ForeverAuras (1.4.6-dev.15, "Wand auto-shots trigger cooldown auras" report; corrected in dev.19 after
  -- Astra's dev.17 review): a wand shot puts Shoot's lockout on every spell, and the GCD-free timer read
  -- here is then that lockout, so a ready spell answered "on cooldown" for the length of each shot.
  -- dev.15 let the timer copied before the shot decide; that copy is an appearance aid and proves nothing
  -- about now: a cooldown started since by another spell's cast, or by anything else, was reported ready.
  -- One rule decides, and only during the Shoot hold (WandCooldown.lua): with readable numbers, the live
  -- timer is the lockout when its start and length are exactly Shoot's own (the comparison WeakAuras
  -- makes on classic clients). A cooldown of the spell's own, shared or not, has another timer and is
  -- reported as it is.
  -- (dev.20, Astra's dev.19 review) Without readable numbers nothing is concluded. dev.19 still let the
  -- pre-shot copy say "ready" there when no cast had followed it; repeated shots renew the hold, so a
  -- cooldown that began with no cast of the player's was reported ready for as long as the shooting
  -- went on (20 seconds reproduced). The copy is back to what it was made for, the countdown text and
  -- the desaturation; it takes no part in the ready/on-cooldown answer.
  -- Unresolved, and stated: when the client hides cooldown numbers (in combat, for many spells) the
  -- answer is the live one, and an icon shown only on cooldown can still follow the wand.
  local heldDuration, held, holding = Private.GetWandCooldownDuration(spellID, cooldown)
  local wandLockout = false
  if info and info.isEnabled and holding then
    local start, length = info.startTime, info.duration
    if not issecretvalue(start) and not issecretvalue(length) and type(start) == "number" and type(length) == "number" and length > 0 then
      local shoot = ReadShootCooldownInfo()
      if shoot and not issecretvalue(shoot.startTime) and not issecretvalue(shoot.duration)
         and shoot.startTime == start and shoot.duration == length then
        wandLockout = true
        zero = true
      end
    end
  end
  local onCooldown
  if info then
    if not info.isEnabled then
      onCooldown = true
    elseif not info.isActive then
      onCooldown = false
    elseif zero ~= nil then
      onCooldown = not zero
    end
  end

  -- Logical checks use public flags; desaturation follows the fresh timer.
  local conditionOnCooldown = onCooldown
  if onCooldown == nil and info and info.isActive and gcdStates[spellID] ~= nil then
    onCooldown = not gcdStates[spellID]
  end
  if onCooldown == nil and info and info.isActive and knownOnCooldown[spellID] then
    onCooldown = true
  elseif onCooldown ~= nil and info and info.isEnabled then
    knownOnCooldown[spellID] = onCooldown or nil
  end
  result.cooldown = cooldown
  result.wandLockout = wandLockout
  result.conditionOnCooldown = conditionOnCooldown
  result.conditionDuration = cooldown
  result.gcdOnly = info and info.isActive and info.isEnabled and zero == true or false
  result.onCooldown = onCooldown
  result.paused = info and not info.isEnabled or false
  result.count = base.count
  if onCooldown ~= nil then result.ready = not onCooldown end
  if charges then
    result.charges = charges.currentCharges
    result.maxCharges = charges.maxCharges
    result.recharging = charges.isActive
    result.chargeDuration = base.chargeDuration
  end

  -- Share the copied timer with desaturation without changing logical cooldown state.
  result.textDuration = heldDuration
  result.wandAppearanceDuration = held and not result.paused and result.textDuration or nil
  -- ForeverAuras (1.4.6-dev.24): the timer a display shown only on cooldown follows with its alpha
  -- (Private.LockoutGateAlpha) while a wand hold is on and nothing above could tell a lockout from a
  -- cooldown of the spell's own: the numbers are hidden and the client says a timer is running. It is
  -- the live GCD-free timer, never the copy from before the shot. Not set for a paused cooldown, a
  -- recharge or a loss of control (below); those keep what they had.
  result.lockoutGate = nil
  if cooldown and info and info.isEnabled and info.isActive and onCooldown ~= false and not wandLockout
     and (issecretvalue(info.startTime) or issecretvalue(info.duration))
     and holding then
    result.lockoutGate = cooldown
  end
  local useCharges = track == "charges"
  if track ~= "cooldown" and track ~= "charges" and charges then
    local shortCooldown = info and not issecretvalue(info.duration) and info.duration <= 1.5
    -- An idle charge timer must not replace a requested GCD with an empty swipe.
    -- When timing is restricted, the public recharge flag can still select it.
    useCharges = charges.isActive == true and (conditionOnCooldown ~= true or shortCooldown or not info)
  end
  if useCharges then
    result.duration = result.chargeDuration
    result.conditionDuration = result.chargeDuration
    result.textDuration = result.chargeDuration
    result.wandAppearanceDuration = nil -- Recharge appearance keeps its own timer.
    result.lockoutGate = nil
    result.gcdOnly = false
    result.onCooldown = charges and charges.isActive or false
    result.conditionOnCooldown = result.onCooldown
    result.paused = false
  else
    if showGCD then
      -- The unfiltered timer (with the GCD) is read once per frame as well.
      if base.unfiltered == nil then base.unfiltered = C_Spell.GetSpellCooldownDuration(spellID) or false end
      result.duration = base.unfiltered or cooldown
    else
      result.duration = cooldown
    end
  end
  if showLossOfControl then
    local lossOfControl = C_Spell.GetSpellLossOfControlCooldownInfo(spellID)
    if lossOfControl and lossOfControl.shouldReplaceNormalCooldown then
      result.duration = C_Spell.GetSpellLossOfControlCooldownDuration(spellID)
      result.conditionDuration = result.duration
      result.textDuration = result.duration
      result.wandAppearanceDuration = nil -- Loss of control takes precedence.
      result.lockoutGate = nil
      result.gcdOnly = false
      result.onCooldown = lossOfControl.isActive
      result.conditionOnCooldown = result.onCooldown
      result.paused = false
    end
  end
  return true
end

Private.ExecEnv.GetSpellCooldownData = Private.GetSpellCooldownData
-- Copy values onto the evaluating trigger's Lua stack. A nested trigger or an
-- invalidation may refill the cached table before the outer trigger finishes.
function Private.ExecEnv.GetSpellCooldownTriggerValues(spellID, track, showGCD, showLossOfControl)
  local data, generation, isTest, readyGeneration = ReadSpellCooldownVariant(spellID, track, showGCD, showLossOfControl, nil, showGCD)
  if not data then return end
  return true, generation, isTest and data.testCooldown, data.duration, data.ready, data.onCooldown,
    data.charges, data.maxCharges, data.count, data.paused, data.gcdOnly, data.conditionDuration,
    data.conditionOnCooldown, data.wandAppearanceDuration, data.lockoutGate, data.textDuration, readyGeneration
end
-- Identify the built-in caller without passing its mutable state to public hooks.
Private.ExecEnv.spellCooldownReadMarker = function() end

local customStateScratch = {}
function WeakAuras.SetSpellCooldownState(state, spellID, showGCD, showGCDText)
  local cooldown = Private.GetSpellCooldownData(spellID, nil, showGCD, nil, customStateScratch)
  local hideGCDText = not showGCDText and not (cooldown and cooldown.testCooldown)
  state.changed = true
  state.progressType = "durationObject"
  state.expirationTime, state.duration, state.modRate = nil, nil, nil
  state.paused, state.remaining, state.value, state.total = nil, nil, nil, nil
  state.durationObject = cooldown and cooldown.duration
  state.onCooldown = cooldown and cooldown.onCooldown
  state.spellCooldownConditionDuration = cooldown and cooldown.conditionDuration
  state.spellCooldownConditionOnCooldown = cooldown and cooldown.conditionOnCooldown
  state.wandAppearanceDuration = cooldown and not cooldown.paused and cooldown.wandAppearanceDuration or nil
  state.cdmTextPreview = false
  state.cdmHideGCDText = hideGCDText
  state.cdmGCDOnly = cooldown and cooldown.gcdOnly or false
  state.cdmTextDurationRequired = hideGCDText
  state.cdmTextDurationObject = hideGCDText and cooldown and cooldown.textDuration or nil
  state.cdmNativePaused = cooldown and cooldown.paused or false
end

-- GCD-length classification for countdown text, as EllesmereUI does it.
-- A cooldown whose TOTAL duration is at most one global cooldown (plus a
-- margin) is a GCD or a wand Shoot lockout, never a real spell cooldown, so its
-- countdown text is hidden. The game evaluates the curve against the duration
-- object, so this works on secret timers without reading them. The step
-- follows spell haste, read once per frame and rounded to 0.05s; it rises at
-- once but only falls after 2s, so a haste gain mid-GCD cannot reclassify the
-- GCD already running.
local gcdStep, gcdStepAt, gcdStepHold, gcdTextCurve, gcdTextCurveStep
local function GCDStep()
  local now = GetTime()
  if gcdStepAt ~= now then
    gcdStepAt = now
    local haste = UnitSpellHaste and UnitSpellHaste("player") or 0
    if issecretvalue(haste) or type(haste) ~= "number" then haste = 0 end
    local length = math.max(0.75, 1.5 / (1 + haste / 100))
    -- With a wand, Shoot locks the other spells for the wand's attack speed,
    -- which can be longer than a GCD; that lockout is classified the same way.
    -- Forever has no global IsEquippedItemType; it lives under C_Item.
    local isEquippedType = (C_Item and C_Item.IsEquippedItemType) or IsEquippedItemType
    local wand = isEquippedType and isEquippedType("Wands")
    if not issecretvalue(wand) and wand == true and UnitRangedDamage then
      local speed = UnitRangedDamage("player")
      if not issecretvalue(speed) and type(speed) == "number" and speed > length and speed < 5 then
        length = speed
      end
    end
    local step = math.floor((length + 0.15) * 20 + 0.5) / 20
    if not gcdStep or step >= gcdStep or now >= (gcdStepHold or 0) then
      gcdStep = step
      gcdStepHold = now + 2
    end
  end
  return gcdStep
end

-- Step curve: 0 for a total duration up to one GCD, 1 above it; nil when the
-- client has no curve support.
function Private.GetGCDTextCurve()
  if not (C_CurveUtil and C_CurveUtil.CreateCurve and Enum.LuaCurveType) then return end
  local step = GCDStep()
  if gcdTextCurveStep ~= step then
    gcdTextCurve = C_CurveUtil.CreateCurve()
    gcdTextCurve:SetType(Enum.LuaCurveType.Step)
    gcdTextCurve:AddPoint(0, 0)
    gcdTextCurve:AddPoint(step, 1)
    gcdTextCurveStep = step
  end
  return gcdTextCurve
end

-- ForeverAuras (1.4.6-dev.24, the wand report, restricted case; Dan: cooldown numbers are hidden in combat):
-- the alpha for a whole display that is shown only on cooldown, while a wand hold is on and the numbers
-- cannot be read. `wanted` for a timer whose total length is above one GCD step (a cooldown of the spell's
-- own, started by anything), 0 for a GCD-length or wand lockout. The client evaluates the live timer's
-- total length; the addon reads nothing and remembers nothing, so this is not a guess from an older
-- state: it is the classification the countdown text already uses (GCDTextAlpha, below), applied to the
-- display. One curve per step and alpha (alphas rounded to a hundredth, so the set stays small).
local lockoutCurves, lockoutCurveStep = {}, nil
function Private.LockoutGateAlpha(duration, wanted)
  if not duration or type(duration) ~= "userdata" and type(duration) ~= "table" then return end
  if not duration.EvaluateTotalDuration then return end
  if issecretvalue(wanted) or type(wanted) ~= "number" then return end
  if not (C_CurveUtil and C_CurveUtil.CreateCurve and Enum.LuaCurveType) then return end
  local step = GCDStep()
  if lockoutCurveStep ~= step then
    lockoutCurveStep = step
    wipe(lockoutCurves)
  end
  local key = math.floor(wanted * 100 + 0.5)
  local curve = lockoutCurves[key]
  if not curve then
    curve = C_CurveUtil.CreateCurve()
    curve:SetType(Enum.LuaCurveType.Step)
    curve:AddPoint(0, 0)
    curve:AddPoint(step, key / 100)
    lockoutCurves[key] = curve
  end
  return duration:EvaluateTotalDuration(curve, 0)
end

-- Alpha for a countdown text drawn from duration: 0 while it is a GCD-length
-- (or wand) lockout, 1 for a real cooldown. nil when it cannot be evaluated.
-- Evaluations are kept per duration object for the rest of the frame.
local alphaCache, alphaCacheFrame = setmetatable({}, {__mode = "k"}), nil
function Private.GCDTextAlpha(duration)
  if not duration or type(duration) ~= "userdata" and type(duration) ~= "table" then return end
  if not duration.EvaluateTotalDuration then return end
  local now = GetTime()
  if alphaCacheFrame ~= now then
    alphaCacheFrame = now
    wipe(alphaCache)
  end
  local alpha = alphaCache[duration]
  if alpha ~= nil then return alpha end
  local curve = Private.GetGCDTextCurve()
  if not curve then return end
  alpha = duration:EvaluateTotalDuration(curve, 0)
  alphaCache[duration] = alpha
  return alpha
end

-- Copied durations keep their total span after expiry. Evaluate remaining time
-- directly into desaturation; nested condition endpoints may also be secret.
local wandAppearanceCurve
local function SelectWandDesaturation(state, needle, valueIfTrue, valueIfFalse)
  local duration = state.wandAppearanceDuration
  if not duration then return end
  if not wandAppearanceCurve then wandAppearanceCurve = C_CurveUtil.CreateCurve() end
  wandAppearanceCurve:SetToDefaults()
  local expired, active = valueIfFalse, valueIfTrue
  if needle ~= 1 then expired, active = valueIfTrue, valueIfFalse end
  wandAppearanceCurve:AddPoint(0, expired)
  wandAppearanceCurve:AddPoint(0.001, active)
  return duration:EvaluateRemainingDuration(wandAppearanceCurve), true
end

-- Use CDM's public condition result when no copied Shoot timer applies.
function Private.ExecEnv.SelectCDMCooldownDesaturation(state, needle, valueIfTrue, valueIfFalse, publicResult)
  if not state or not state.show then return valueIfFalse end
  local value, applied = SelectWandDesaturation(state, needle, valueIfTrue, valueIfFalse)
  if applied then return value end
  if publicResult then return valueIfTrue end
  return valueIfFalse
end

function Private.ExecEnv.SelectSpellCooldownDesaturation(state, needle, valueIfTrue, valueIfFalse, publicResult)
  if not state or not state.show then return valueIfFalse end
  local value, applied = SelectWandDesaturation(state, needle, valueIfTrue, valueIfFalse)
  if applied then return value end
  if state.progressType ~= "durationObject" then
    if publicResult then return valueIfTrue end
    return valueIfFalse
  end
  local duration = state.spellCooldownConditionDuration
  -- Use fresh timer metadata for appearance and public flags for logical checks.
  local onCooldown = state.spellCooldownConditionOnCooldown
  if onCooldown == nil and not duration then onCooldown = state.onCooldown end
  if onCooldown ~= nil then
    if onCooldown == (needle == 1) then return valueIfTrue end
    return valueIfFalse
  end
  if duration and duration.IsZero and C_CurveUtil and C_CurveUtil.EvaluateColorValueFromBoolean then
    if needle == 1 then
      return C_CurveUtil.EvaluateColorValueFromBoolean(duration:IsZero(), valueIfFalse, valueIfTrue)
    end
    return C_CurveUtil.EvaluateColorValueFromBoolean(duration:IsZero(), valueIfTrue, valueIfFalse)
  end
  return valueIfFalse
end

function Private.ValidateSpellCooldownSupport(data)
  local triggers = {}
  local comparisons, chargeIndex, progressTexture
  for index, entry in ipairs(data.triggers or {}) do
    local trigger = entry.trigger
    if trigger.type == "spell" and trigger.event == "Cooldown Progress (Spell)" then
      triggers[index] = true
      -- The Remaining Time filter is applied natively on a restricted
      -- cooldown (RegionPrototype, secretRemainingWindow): no warning for it.
      comparisons = comparisons or trigger.use_charges or trigger.use_spellCount
      chargeIndex = chargeIndex or trigger.use_trackcharge
      progressTexture = progressTexture or data.regionType == "progresstexture"
    end
  end
  local function CheckCondition(check)
    if not check then return end
    if triggers[check.trigger] and check.value ~= nil then
      local variable = check.variable
      comparisons = comparisons or variable == "expirationTime" or variable == "duration"
        or variable == "charges" or variable == "spellCount" or variable == "stacks"
        or variable == "readyTime" or variable == "chargeGainTime" or variable == "chargeLostTime"
    end
    for _, child in ipairs(check.checks or {}) do CheckCondition(child) end
  end
  for _, condition in ipairs(data.conditions or {}) do
    if not Private.TimerConditionHandled(data, condition) then CheckCondition(condition.check) end
  end

  local messages = {}
  if comparisons then
    table.insert(messages, "Charge and spell count comparisons, and conditions on cooldown times, cannot be evaluated while the client restricts their values. Timers and the Remaining Time filter still work, and On Cooldown uses the public cooldown status.")
  end
  if chargeIndex then
    table.insert(messages, "Tracking a specific numbered charge requires readable charge counts and is unavailable while cooldown values are restricted. Tracking the current recharge is supported.")
  end
  if progressTexture then
    table.insert(messages, "Progress textures cannot render restricted duration objects. Use an icon cooldown or progress bar for this trigger.")
  end
  if #messages > 0 then
    Private.AuraWarnings.UpdateWarning(data.uid, "restricted_cooldown_options", "warning", table.concat(messages, "\n"))
  else
    Private.AuraWarnings.UpdateWarning(data.uid, "restricted_cooldown_options")
  end
end

-- ForeverAuras 1.2.4 (Dan's session-long growth): the file's own tables are memory scan roots (/fa memscan), resolved to the CURRENT table only when the scan runs (Astra's dev.1 review: a saved reference would pin a table a reset has replaced)
Private.memoryRootAccessors = Private.memoryRootAccessors or {}
Private.memoryRootAccessors["SpellCooldown: gcdStates"] = function() return gcdStates end
Private.memoryRootAccessors["SpellCooldown: gcdStateSince"] = function() return gcdStateSince end
Private.memoryRootAccessors["SpellCooldown: knownOnCooldown"] = function() return knownOnCooldown end
Private.memoryRootAccessors["SpellCooldown: baseCache"] = function() return baseCache end
Private.memoryRootAccessors["SpellCooldown: cooldownCache"] = function() return cooldownCache end
Private.memoryRootAccessors["SpellCooldown: customStateScratch"] = function() return customStateScratch end

-- ForeverAuras (1.4.2-dev.1, Dan's Earth Shock report: the icon stays desaturated in
-- combat after the cooldown ends): "/fa cd <spell id>" prints what the client hands the
-- addon for that spell right now and what the addon concluded from it. Statuses are kept
-- apart from values: a hidden field is reported as hidden, never read.
local function Describe(value)
  if issecretvalue(value) then return "hidden" end
  if value == nil then return "none" end
  return tostring(value)
end
function Private.PrintSpellCooldownDebug(spellID)
  local say = function(...) print("|cff88ccffFA cd|r", ...) end
  spellID = tonumber(spellID)
  if not spellID then say("usage: /fa cd <spell id>") return end
  local name = C_Spell.GetSpellName(spellID)
  say(spellID, Describe(name), "restricted:", Describe(C_Secrets.ShouldSpellCooldownBeSecret(spellID)), "combat:", tostring(InCombatLockdown()))
  local info = C_Spell.GetSpellCooldown(spellID)
  if not info then
    say("GetSpellCooldown: none")
  else
    say("GetSpellCooldown: isActive", Describe(info.isActive), "isEnabled", Describe(info.isEnabled), "isOnGCD", Describe(info.isOnGCD),
      "startTime", Describe(info.startTime), "duration", Describe(info.duration))
  end
  local filtered = C_Spell.GetSpellCooldownDuration(spellID, true)
  local unfiltered = C_Spell.GetSpellCooldownDuration(spellID, false)
  say("duration without GCD: IsZero", filtered and Describe(filtered:IsZero()) or "none",
    "with GCD: IsZero", unfiltered and Describe(unfiltered:IsZero()) or "none")
  local usable, noPower = C_Spell.IsSpellUsable(spellID)
  say("IsSpellUsable:", Describe(usable), "insufficient power:", Describe(noPower))
  local since = gcdStateSince[spellID]
  say("addon GCD flag (last SPELL_UPDATE_COOLDOWN):", Describe(gcdStates[spellID]), "since", since and string.format("%.2fs ago", GetTime() - since) or "none",
    "remembered on cooldown:", tostring(knownOnCooldown[spellID] or false))
  local data = Private.GetSpellCooldownData(spellID, "cooldown")
  if data then
    say("addon conclusion: onCooldown", Describe(data.onCooldown), "ready", Describe(data.ready), "gcdOnly", Describe(data.gcdOnly),
      "conditionOnCooldown", Describe(data.conditionOnCooldown), "paused", Describe(data.paused))
  else
    say("addon conclusion: no cooldown data")
  end
  -- (dev.19/20) what the wand rule saw: whether a Shoot hold is on for this spell, and whether the live
  -- timer was proven to be Shoot's lockout (possible only with readable numbers)
  say("wand: hold", tostring(Private.IsWandHeldSpell and Private.IsWandHeldSpell(spellID) or false),
    "live timer proven to be Shoot's lockout:", data and tostring(data.wandLockout == true) or "none")
  if Private.PrintSpellDetailsDebug then Private.PrintSpellDetailsDebug(spellID, say) end
end
