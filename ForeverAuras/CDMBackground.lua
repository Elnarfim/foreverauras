-- Copyright (C) 2026 ForeverAuras. Part of ForeverAuras, licensed under the GNU GPL v2 (see LICENSE).
-- Keep hiding limited to opacity. Calling Edit Mode setting updaters from addon
-- code taints Blizzard's aura refresh path; visibility/tooltips must be set in its UI.
if not WeakAuras.IsLibsOK() then return end
local _, Private = ...
-- Frames and hooks from this file are timed by the profiler (see Private.TimedAPI).
local CreateFrame, hooksecurefunc, _, C_Timer = Private.TimedAPI("CDMBackground")
local names = {"EssentialCooldownViewer", "UtilityCooldownViewer", "BuffIconCooldownViewer", "BuffBarCooldownViewer"}
local viewers = setmetatable({}, {__mode = "k"})
-- ForeverAuras: another addon driving Blizzard's CDM. EllesmereUI's Cooldown
-- Manager module keeps the viewers Always visible on the player's own layout,
-- hides them and draws its own bars, so the "-FA" layout copy and the tooltip
-- setting would change nothing the player sees. Its enabled flag is read from
-- its profile; a disabled module leaves the setup to ForeverAuras.
function Private.ExternalCDM()
  local modules = EllesmereUI and EllesmereUI._ModuleNS
  local module = modules and modules.EllesmereUICooldownManager
  local profile = module and module.ECME and module.ECME.db and module.ECME.db.profile
  if profile and profile.cdmBars and profile.cdmBars.enabled then return "EllesmereUI Cooldown Manager" end
end

local function HideRequested()
  return Private.db and Private.db.cdmHideBlizzard == true
end
local function Hidden()
  return HideRequested() and not Private.ExternalCDM()
end
local function Accessible(frame) return not frame.IsForbidden or not frame:IsForbidden() end
local function SetAlpha(frame, record, alpha)
  record.applying = true
  frame:SetAlpha(alpha)
  record.applying = false
end
local function OnSetAlpha(frame, alpha)
  local record = viewers[frame]
  if record.applying or not Accessible(frame) then return end
  if not Hidden() then
    -- This write already belongs to the viewer's owner. Never replay an older alpha over it.
    record.held = false
    return
  end
  if not (issecretvalue and issecretvalue(alpha)) then record.alpha = alpha end
  record.held = true
  SetAlpha(frame, record, 0)
end
function Private.ApplyCDMBackground()
  if InCombatLockdown() then return end
  local hide = Hidden()
  if HideRequested() and C_CVar and C_CVar.GetCVarBool and not C_CVar.GetCVarBool("cooldownViewerEnabled") then
    C_CVar.SetCVar("cooldownViewerEnabled", "1")
  end
  for _, name in ipairs(names) do
    local viewer = _G[name]
    if viewer and Accessible(viewer) then
      local record = viewers[viewer]
      if hide and not record then
        record = {}
        viewers[viewer] = record
        hooksecurefunc(viewer, "SetAlpha", OnSetAlpha)
      end
      if hide and not record.held then
        local alpha = viewer:GetAlpha()
        record.alpha = issecretvalue and issecretvalue(alpha) and 1 or alpha
        record.held = true
        SetAlpha(viewer, record, 0)
      elseif not hide and record and record.held then
        record.held = false
        SetAlpha(viewer, record, record.alpha or 1)
      end
    end
  end
  -- Queued with the viewer hooks' own refresh (CooldownViewerCatalog.lua), so
  -- the end of combat runs the CDM triggers once, not once here and once for
  -- Blizzard's viewer refresh in the next frame.
  if Private.QueueCDMRefresh then Private.QueueCDMRefresh()
  elseif Private.ScanEvents then Private.ScanEvents("FA_CDM_REFRESH") end
end
local events = CreateFrame("Frame")
for _, event in ipairs({"PLAYER_ENTERING_WORLD", "PLAYER_REGEN_ENABLED", "COOLDOWN_VIEWER_DATA_LOADED", "CVAR_UPDATE", "ADDON_LOADED"}) do events:RegisterEvent(event) end
events:SetScript("OnEvent", function(_, event, name)
  if event == "ADDON_LOADED" then
    if name == "EllesmereUICooldownManager" then C_Timer.After(0, Private.ApplyCDMBackground) end
    return
  end
  if event == "CVAR_UPDATE" and name ~= "cooldownViewerEnabled" then return end
  Private.ApplyCDMBackground()
end)
