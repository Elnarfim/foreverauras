-- Modified for ForeverAuras, 2026-09-18.
-- Modifications Copyright (C) 2026 ForeverAuras. Licensed under the GNU GPL v2 (see LICENSE).
if not WeakAuras.IsLibsOK() then return end
---@type string
local AddonName = ...
---@class Private
local Private = select(2, ...)
local L = WeakAuras.L

--- @class AuraEnvironmentWrappedSystem
--- @field Get fun(systemName: string, id: auraId, cloneId: string?): any
--- @field ReleaseClone fun(id: auraId, cloneId: string)

--- @type AuraEnvironmentWrappedSystem
Private.AuraEnvironmentWrappedSystem = {
  Get = function(systemName, id, cloneId)
  end
}

-- Each system holds active clones strongly. A weak lookup lets recurring
-- clone IDs reuse a timer helper while it is still available.
local wrappers = {}
local weakValues = {__mode = "v"}

-- Lua can keep a weak table's storage after its values are collected. Rotate
-- the recent-ID table so a burst of short-lived clones cannot leave it large.
local function RememberRetired(cache, cloneId, wrapped)
  if cache.recent[cloneId] == wrapped then return end
  if cache.additions >= 128 then
    cache.recent = setmetatable({}, weakValues)
    cache.additions = 0
  end
  cache.recent[cloneId] = wrapped
  cache.additions = cache.additions + 1
end

-- Forget the retired clone's lookup. Pending callbacks and handles from C_Timer
-- have their own owners and keep their normal lifetime.
function Private.AuraEnvironmentWrappedSystem.ReleaseClone(id, cloneId)
  local owner = wrappers[id]
  if owner and cloneId and cloneId ~= "" then
    for _, cache in pairs(owner) do
      local wrapped = cache.active[cloneId]
      if wrapped then
        cache.active[cloneId] = nil
        RememberRetired(cache, cloneId, wrapped)
      end
    end
  end
end

--- @type fun(_: any, uid: uid, id: auraId)
local function OnDelete(_, uid, id)
  wrappers[id] = nil
end

--- @type fun(_: any, uid: uid, oldId: auraId, newId: auraId)
local function OnRename(_, uid, oldId, newId)
  wrappers[newId] = wrappers[oldId]
  wrappers[oldId] = nil
end

Private.callbacks:RegisterCallback("Delete", OnDelete)
Private.callbacks:RegisterCallback("Rename", OnRename)

local WrapData = {
  C_Timer = {
    { name = "After", arg = 2},
    { name = "NewTimer", arg = 2},
    { name = "NewTicker", arg = 2}
  }
}

--- @type fun(id: auraId, cloneId: string, system: any, funcs: {name: string, arg: number}[])
--- @return table wrappedSystem
local function Wrap(id, cloneId, system, funcs)
  local wrappedSystem = {}
  for _, data in ipairs(funcs) do
    wrappedSystem[data.name] = function(...)
      local packed = SafePack(...)
      local oldArg = select(data.arg, ...)
      if type(oldArg) == "function" then
        packed[data.arg] = function(...)
          -- Timed as "aura <id> timer" while profiling runs. Both paths are
          -- protected so the profiling system is always stopped.
          local timing = Private.handlerTiming
          local label = timing and ("aura " .. tostring(id) .. " timer")
          if timing then Private.StartProfileSystem(label) end
          local region = WeakAuras.GetRegion(id, cloneId)
          if region then
            Private.ActivateAuraEnvironmentForRegion(region)
            xpcall(oldArg, Private.GetErrorHandlerId(id, L["Callback function"]), ...)
            Private.ActivateAuraEnvironment()
          elseif timing then
            xpcall(oldArg, geterrorhandler(), ...)
          else
            oldArg(...)
          end
          if timing then Private.StopProfileSystem(label) end
        end
      end
      return system[data.name](SafeUnpack(packed))
    end
  end
  setmetatable(wrappedSystem, { __index = system, __metatable = false })
  return wrappedSystem
end

Private.AuraEnvironmentWrappedSystem.Get = function(systemName, id, cloneId)
  local cloneIdKey = cloneId or ""
  local owner = wrappers[id]
  local cache = owner and owner[systemName]
  local wrapped = cache and cache.active[cloneIdKey]
  if wrapped then return wrapped end
  wrapped = cache and cache.recent[cloneIdKey] or Wrap(id, cloneId, _G[systemName], WrapData[systemName])
  -- A running callback can hide its clone or delete the entire display.
  -- It can still use C_Timer, but must not recreate an owner after deletion.
  if not (WeakAuras.GetRegion(id, cloneId) or (cloneIdKey == "" and WeakAuras.GetData(id))) then
    if cache then RememberRetired(cache, cloneIdKey, wrapped) end
    return wrapped
  end
  if not owner then
    owner = {}
    wrappers[id] = owner
  end
  if not cache then
    cache = {active = {}, recent = setmetatable({}, weakValues), additions = 0}
    owner[systemName] = cache
  end
  cache.active[cloneIdKey] = wrapped
  return wrapped
end
