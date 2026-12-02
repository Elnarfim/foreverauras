-- Copyright (C) 2026 ForeverAuras. Part of ForeverAuras, licensed under the GNU GPL v2 (see LICENSE).
if not WeakAuras.IsLibsOK() then return end
local _, Private = ...
local L = WeakAuras.L
local CreateFrame, _, _, C_Timer = Private.TimedAPI("CDMClassPackChoice")
local moduleName = "EllesmereUICooldownManager"
local popup = "FOREVERAURAS_CLASS_PACK_CDM_MODULE"
local pending, events

local function LiveHelper(request)
  local data = WeakAuras.GetData(request.id)
  return data and data.uid == request.uid and WeakAuras.IsAuraRuntimeActive(request.id)
     and select(2, UnitClass("player")) == request.class
end

local function Character()
  local guid = UnitGUID("player")
  if not issecretvalue(guid) and type(guid) == "string" and guid ~= "" then return guid end
end

local function AlreadyAnswered(guid)
  return Private.db.cdmClassPackModuleChoice and Private.db.cdmClassPackModuleChoice[guid]
end

local function ModuleEnabled(guid)
  return C_AddOns.DoesAddOnExist(moduleName)
     and C_AddOns.GetAddOnEnableState(moduleName, guid) > Enum.AddOnEnableState.None
end

local function ShowPending()
  if not pending then return end
  events:UnregisterAllEvents()
  local request = pending
  pending = nil
  if WeakAuras.IsOptionsOpen() or not LiveHelper(request) then return end
  if InCombatLockdown() then
    pending = request
    events:RegisterEvent("PLAYER_REGEN_ENABLED")
    return
  end
  local guid = Character()
  if not guid then
    pending = request
    events:RegisterEvent("PLAYER_ENTERING_WORLD")
    return
  end
  if AlreadyAnswered(guid) or not ModuleEnabled(guid) then return end
  local visible = StaticPopup_FindVisible(popup)
  if visible and visible.data and LiveHelper(visible.data) then return end
  request.character = guid
  StaticPopup_Show(popup, nil, nil, request)
end

local function Choose(request, disable)
  if WeakAuras.IsOptionsOpen() or not LiveHelper(request) then return end
  if InCombatLockdown() then
    pending = request
    events:RegisterEvent("PLAYER_REGEN_ENABLED")
    return
  end
  local guid = Character()
  if not guid or guid ~= request.character or AlreadyAnswered(guid) then return end
  if disable then
    -- SaveAddOns commits the AddOns window's outstanding edits too.
    if AddonList and AddonList:IsShown() then
      print(L["Close the AddOns window, then choose again."])
      return true
    end
    if ModuleEnabled(guid) then
      C_AddOns.DisableAddOn(moduleName, guid)
      if ModuleEnabled(guid) then
        print(L["EllesmereUI Cooldown Manager is still enabled. You can turn it off in AddOns."])
        return
      end
      C_AddOns.SaveAddOns()
      print(L["EllesmereUI Cooldown Manager will turn off for this character on your next reload."])
    end
  end
  Private.db.cdmClassPackModuleChoice = Private.db.cdmClassPackModuleChoice or {}
  Private.db.cdmClassPackModuleChoice[guid] = disable and "disabled" or "kept"
end

StaticPopupDialogs[popup] = {
  text = L["Your class pack shows cooldowns. Turn off EllesmereUI Cooldown Manager for this character on the next reload?"],
  button1 = L["Turn it off"],
  button2 = L["Keep it on"],
  selectCallbackByIndex = true,
  OnButton1 = function(_, request) return Choose(request, true) end,
  OnButton2 = function(_, request) return Choose(request, false) end,
  hideOnEscape = true,
  timeout = 0,
  whileDead = true,
}

-- Only an opted-in class-pack helper supplies its own ID from its real On Load action.
function Private.OfferClassPackCDMModule(class, id)
  if type(id) ~= "string" or not WeakAuras.IsAuraRuntimeActive(id) then return end
  if not C_AddOns.DoesAddOnExist(moduleName) then return end
  local data = WeakAuras.GetData(id)
  if not data or not data.uid then return end
  if not events then
    events = CreateFrame("Frame")
    events:SetScript("OnEvent", ShowPending)
  end
  local scheduled = pending ~= nil
  pending = {class = class, id = id, uid = data.uid}
  if not scheduled then C_Timer.After(0, ShowPending) end
end
