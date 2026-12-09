-- Copyright (C) 2026 ForeverAuras. Licensed under the GNU GPL v2.
if not WeakAuras.IsLibsOK() then return end
local _, Private = ...
local Display = Private.BlizzardAuraDisplay

-- Keep an absent pet's token in the candidate roster. UNIT_PET supplies the
-- owner's token when the slot first acquires a pet or gets a replacement.
function Display.GroupPetRoster(owners, mode)
  local roster = {}
  for _, owner in ipairs(owners) do
    if mode == "PlayersAndPets" then roster[#roster + 1] = owner end
    roster[#roster + 1] = WeakAuras.unitToPetUnit[owner]
  end
  return roster
end

local function ReadBool(fn, token)
  local ok, value = pcall(fn, token)
  if ok and not issecretvalue(value) and type(value) == "boolean" then return value end
end

-- An empty pet slot is normal. During a join or while the owner is outside
-- the client's view it can also mean the pet is not yet observable. Only the
-- former contributes a definite zero to group count or Missing predicates.
function Display.GroupPetAbsence(owner, exists, trigger)
  if exists == true then return end
  if exists == nil then return "unknown" end
  local present = ReadBool(UnitExists, owner)
  if present == false then return "pending" end
  if present ~= true then return "unknown" end
  local connected = ReadBool(UnitIsConnected, owner)
  if connected == false and trigger.ignoreDisconnected then return "excluded" end
  if connected ~= true then return "unknown" end
  local visible = ReadBool(UnitIsVisible, owner)
  if visible == false and trigger.ignoreInvisible then return "excluded" end
  if visible ~= true then return "unknown" end
  if UnitPhaseReason then
    local ok, phase = pcall(UnitPhaseReason, owner)
    if not ok or issecretvalue(phase) then return "unknown" end
    if phase ~= nil then return trigger.ignoreInvisible and "excluded" or "unknown" end
  end
  return "excluded"
end
