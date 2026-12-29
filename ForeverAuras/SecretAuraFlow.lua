-- Copyright (C) 2026 ForeverAuras. Part of ForeverAuras, licensed under the GNU GPL v2 (see LICENSE).
-- Modern Aura Group: a normal Group whose Aura (Modern) children grow together.
--
-- Nothing in Lua can know in combat which of these displays has an aura, so
-- the group cannot move its children like a Dynamic Group. Instead each child
-- draws from a "start" frame anchored to the end of the previous child's
-- content, and Blizzard's own frame sizes decide where that end is:
--   Aura(s) Found: the child's aura container, one icon (and spacing) wide per
--     aura shown, one pixel when empty.
--   Aura(s) Missing: a second, invisible container that is one icon wide when
--     the aura is present; it is anchored backwards, so the end moves back.
--   Always, and Total Duration = / >= lists: a fixed icon.
-- The group applies the chain at safe time; Blizzard keeps it in step in combat.
-- Grouped by unit frame or nameplate, each display's aura area for a unit is
-- attached to the previous display's area for the same unit instead
-- (RelinkFlowUnits). The group also sets sort order and limit.
--
-- Centered growth: nothing can halve a secret size, so every part above also
-- gets an invisible "shadow" copy at half its size, with the same filters and
-- unit. The shadows are chained backwards from the centre point; their far
-- end is where the visible row starts, so the row stays centred.
if not WeakAuras.IsLibsOK() then return end
local L = WeakAuras.L
local _, Private = ...
-- Frames and hooks from this file are timed by the profiler (see Private.TimedAPI).
local CreateFrame, hooksecurefunc, TimedHookScript, C_Timer = Private.TimedAPI("SecretAuraFlow")
local Display = Private.BlizzardAuraDisplay
-- ForeverAuras: the rechain queue and the load-scan hold (see QueueRechain,
-- Display.BeginFlowLoad), declared here so the preview arrangement above
-- them can honour the hold as the rechain does (issue #136).
-- Rows to lay out again after the fight. "again" is the usual second pass,
-- true means that something in the row is known to be left in the wrong place.
local afterCombat, queued, loadScan = {}, {}, 0
local layingOut -- the row that is laid out right now, during a fight
-- Session-only development A/B. A request during restrictions keeps the old graph until release.
-- ForeverAuras (1.4.8): on by default. Compared in game on 1.4.8-dev.14, same
-- session, same rows: with it off the old layout's zero-spacing rows showed
-- a one pixel gap after two or three joins at every scale but 1 (and a
-- single separator at 1.5); with it on, all eighteen old-layout rows of the
-- two test packs had touching borders at every join. Every path that
-- cannot use the helper (restrictions, mixed scales, the editor open, a
-- refused anchor) still falls back to the original join, as before.
local legacyJoinEnabled, pendingLegacyJoinMode = true, nil
local function Locked(frame) return Display.Locked ~= nil and Display.Locked(frame) end
local function Busy(frame)
  if Locked(frame) then return true end
  return InCombatLockdown() and frame.IsProtected ~= nil and frame:IsProtected()
end
-- ForeverAuras (dev.70): under aura restrictions a placement already made
-- with exactly these arguments is not written again: a start prewired on a
-- chained member's end (PrewireFollower) must not be rewritten once that
-- end depends on a secret (the client refuses the write); out of
-- restrictions every placement is written (the callers clear the frame
-- first). The record is the frame's own and is dropped on a refusal.
local function RestrictedNow()
  return InCombatLockdown() or (C_Secrets and C_Secrets.ShouldAurasBeSecret())
end
local function Place(frame, point, rel, relPoint, x, y)
  -- ForeverAuras (dev.72): the placement record is consulted first: a frame
  -- placed with exactly these arguments needs no write, whether or not it
  -- could take one now (a prewired start that has since become protected)
  local last = frame.faPlace
  if last and RestrictedNow() and last[1] == point and last[2] == rel and last[3] == relPoint and last[4] == (x or 0) and last[5] == (y or 0) then return true end
  if Busy(frame) then
    if layingOut then afterCombat[layingOut] = true end
    return false, "busy"
  end
  if Display.BeforePlaced then Display.BeforePlaced(frame, rel) end -- lists that wait their turn (SecretAuraTurns.lua)
  local ok, err = pcall(frame.SetPoint, frame, point, rel, relPoint, x, y)
  frame.faPlace = ok and {point, rel, relPoint, x or 0, y or 0} or nil
  if not ok then
    frame.faPlaceError = err
    if layingOut then afterCombat[layingOut] = true end
  end
  return ok, err
end
-- ForeverAuras 1.2.9 (Dan's "ClearAllPoints on bad self" when combat began as the editor closed;
-- Astra's 1.2.7 review): a shadow is placed on its one point (sh.start) through Place, which replaces
-- that point without clearing first, so no clear can leave a live layout anchorless; under
-- restrictions a placement the record already holds is kept (Place), out of them it is written. A
-- locked container is skipped by Place itself. (1.2.5 cleared the frame first out of combat; 1.2.7
-- cleared it in combat too and then trusted the record: a reproduced anchor loss.)
-- A shadow frame keeps ONE wanted anchor point, recorded in frame.faPoint, and a set of other
-- points still installed on it (frame.faStalePoints), owed a removal. The same point is replaced
-- by Place in one write. A changed point (a Centered growth edited from horizontal to vertical) is
-- a staged replacement: the new point is placed first, so the frame is never without a resolvable
-- anchor; the point it replaces joins the owed set; then every owed point is removed on its own
-- (ClearPoint, the client's method for one point). A refused removal keeps the point owed, and a
-- later growth change back keeps every owed point owed: ownership is only dropped by a removal
-- that succeeded. The next pass through here (the regular rechains) tries again. (Astra's dev.1
-- and dev.2 reviews.)
local function Repoint(frame, point, rel, relPoint, x, y)
  local ok = Place(frame, point, rel, relPoint, x, y)
  if not ok then return false end
  local held = frame.faPoint
  if held and held ~= point then
    frame.faStalePoints = frame.faStalePoints or {}
    frame.faStalePoints[held] = true
  end
  frame.faPoint = point
  local stale = frame.faStalePoints
  if stale then
    stale[point] = nil   -- wanted again: not owed a removal
    if not Busy(frame) and frame.ClearPoint then
      for old in pairs(stale) do
        if pcall(frame.ClearPoint, frame, old) then stale[old] = nil end
      end
    end
    if next(stale) == nil then frame.faStalePoints = nil end
  end
  return true
end
-- A row start owns one point. Clear while unrestricted; under restrictions
-- replace the point in place so a cached or refused write keeps its anchor.
local function PlaceRowPoint(frame, point, rel, relPoint, x, y)
  if not RestrictedNow() then
    frame:ClearAllPoints()
    frame.faPlace, frame.faPoint, frame.faStalePoints = nil, nil, nil
  end
  return Repoint(frame, point, rel, relPoint, x, y)
end
local function SetShown(frame, shown)
  if not frame or Busy(frame) or frame:IsShown() == shown then return end
  if shown then frame:Show() else frame:Hide() end
end

-- A display's own X/Y Offset (Display settings) inside a Modern Aura Group:
-- added to that display's place in the row only. The next display keeps the
-- place the row gives it, so a nudged display does not drag the rest along.
local function OwnOffset(data)
  if type(data) ~= "table" then return 0, 0 end
  local x, y = tonumber(data.xOffset) or 0, tonumber(data.yOffset) or 0
  return x, y
end
-- A chained flow's own offset, none for the row's first flow (its region's
-- place, which already carries the offset, is where the row starts) or nil.
-- Only Aura (Modern) displays take it: an ordinary display in the row keeps
-- the placement it always had (its preview does not apply offsets either).
-- Relative to the first flow's own offset: the row already starts offset by
-- that much, so a later display with the same offset (members that all
-- anchor to one frame with one offset, say) adds nothing, and only the
-- difference between its offset and the first's moves it.
-- An ordinary display's own offset counts only as the row's first offset
-- (its region's place carries it like any first display's); chained, it
-- takes none (RowOffset).
local function FlowOwnOffset(flow)
  if not flow then return 0, 0 end
  if flow.normal then return OwnOffset(flow.normal.data) end
  local data = flow.region and flow.region.blizzardAuraDisplay and flow.region.blizzardAuraDisplay.data
  return OwnOffset(data)
end
local function RowOffset(flow, first)
  if not flow or flow == first or flow.normal then return 0, 0 end
  -- A row-start helper (the end of a centred row's shadows) is not a
  -- display and carries no offset of its own.
  if not flow.region then return 0, 0 end
  local x, y = FlowOwnOffset(flow)
  local fx, fy = FlowOwnOffset(first)
  return x - fx, y - fy
end

-- A chain frame (a display's start, or its shadow start) is anchored to
-- Blizzard's aura frames, and the client can make such a frame forbidden to
-- addon code once its position depends on their secret layout. After that
-- it can be neither re-anchored nor hidden (ClearAllPoints raised "Attempt
-- to access forbidden object"), so it is left where it is, drawing nothing,
-- and a fresh frame takes its place in the chain. Its size is kept on the
-- flow (sizeKey), since a forbidden frame cannot be measured either.
-- A start frame is where a display draws from. On a scaled group a step along
-- the row is a fraction of a pixel, so the engine rounds each start to the
-- pixel grid: every icon and its pixel-perfect border then land on whole
-- pixels, and the gaps vary by a pixel instead, as in a Dynamic Group.
local function OnPixels(frame)
  if frame.SetRoundLayoutToNearestPixel then frame:SetRoundLayoutToNearestPixel(true) end
  return frame
end

local function FreshFrame(flow, key, sizeKey, region)
  local frame = flow[key]
  if not frame or not Locked(frame) then return frame end
  frame = CreateFrame("Frame", nil, region, "DisableUntrustedLayoutScriptsTemplate")
  frame:EnableMouse(false)
  if key == "start" then OnPixels(frame) end
  local size = flow[sizeKey]
  frame:SetSize(size and size[1] or 1, size and size[2] or 1)
  if flow.endFrame == flow[key] then flow.endFrame = frame end
  flow[key] = frame
  return frame
end

Display.flowGrowths = {RIGHT = L["Right"], LEFT = L["Left"], DOWN = L["Down"], UP = L["Up"],
  CENTER_HORIZONTAL = L["Centered Horizontal"], CENTER_VERTICAL = L["Centered Vertical"]}

-- Per growth: the corner a child's content starts from, the corner of an
-- Aura(s) Found container where the next child starts (with the pixel an
-- empty container keeps), and the axis.
local GROWTH = {
  RIGHT = {start = "TOPLEFT", listEnd = "TOPRIGHT", pixel = {-1, 0}, far = "TOPRIGHT", sign = {1, 0}},
  LEFT = {start = "TOPRIGHT", listEnd = "TOPLEFT", pixel = {1, 0}, far = "TOPLEFT", sign = {-1, 0}},
  DOWN = {start = "TOPLEFT", listEnd = "BOTTOMLEFT", pixel = {0, 1}, far = "BOTTOMLEFT", sign = {0, -1}},
  UP = {start = "BOTTOMLEFT", listEnd = "TOPLEFT", pixel = {0, -1}, far = "TOPLEFT", sign = {0, 1}},
}
-- Centered: the visible row grows right (or down); its shadows grow the other
-- way from the centre point on the first display (top middle, or left middle).
local function Centered(visible, shadow, centerPoint)
  local result = CopyTable(GROWTH[visible])
  result.visible, result.shadow, result.centerPoint = visible, GROWTH[shadow], centerPoint
  result.shadowKey = shadow   -- ForeverAuras (dev.74): the shadows' growth by name (the chain's shadow geometry, ChainBound)
  return result
end
GROWTH.CENTER_HORIZONTAL = Centered("RIGHT", "LEFT", "TOP")
GROWTH.CENTER_VERTICAL = Centered("DOWN", "UP", "LEFT")
-- ForeverAuras (cell chain, SecretAuraChain.lua): the growth table and the
-- pixel scale, shared with the chain.
Display.GROWTH = GROWTH

-- The direction a display's own aura area grows in.
function Display.VisibleGrowth(growth)
  return GROWTH[growth] and GROWTH[growth].visible or growth
end

-- The Modern Aura Group this display belongs to, or nil.
function Display.FlowGroup(data)
  local parent = data and data.parent and WeakAuras.GetData(data.parent)
  if parent and parent.regionType == "group" and parent.blizzardFlow then return parent end
end

local function GrowthKey(group)
  local growth = GROWTH[group.blizzardFlowGrowth] and group.blizzardFlowGrowth or "RIGHT"
  local mode = group.blizzardFlowFrames
  if mode ~= "UNITFRAME" and mode ~= "NAMEPLATE" then return growth end
  local selfPoint = group.selfPoint or "CENTER"
  if growth == "CENTER_HORIZONTAL" then
    if selfPoint:find("LEFT") then return "RIGHT" end
    if selfPoint:find("RIGHT") then return "LEFT" end
  elseif growth == "CENTER_VERTICAL" then
    if selfPoint:find("TOP") then return "DOWN" end
    if selfPoint:find("BOTTOM") then return "UP" end
  end
  return growth
end
Display.FlowGrowthKey = GrowthKey

-- Screen pixels per UI unit where a region is drawn, or nil when unknown.
local function PixelsPerUnit(region)
  local factor = PixelUtil and PixelUtil.GetPixelToUIUnitFactor and PixelUtil.GetPixelToUIUnitFactor()
  local scale = region and region.GetEffectiveScale and region:GetEffectiveScale()
  if type(factor) ~= "number" or factor <= 0 or type(scale) ~= "number" or issecretvalue(scale) or scale <= 0 then return nil end
  return scale / factor
end

Display.PixelsPerUnit = PixelsPerUnit

-- Pixel sizing can wait when the client's scale read is refused during setup.
function Display.CarrierPixelScale(region)
  local ok, px = pcall(PixelsPerUnit, region)
  if ok then return px end
end

-- The measured row advances by a whole number of physical pixels. Its
-- independent artwork needs the same size rule, while the translation's
-- corner and its compensating offsets stay exact.
function Display.CarrierIconDimensions(region, width, height)
  local px = Display.CarrierPixelScale(region)
  -- All buttons in this display use the owner's effective scale. Preserve its
  -- last valid value if a subsequent style or placement cannot read it.
  local owner = region and region.blizzardAuraDisplay
  if owner then
    if px then owner.rowArtworkPixelScale = px else px = owner.rowArtworkPixelScale end
  end
  if not px then return width, height end
  local w = math.floor(width * px + 0.5)
  local h = math.floor(height * px + 0.5)
  if w < 1 or h < 1 then return width, height end
  return w / px, h / px
end

-- The spacing the row uses after a display of the given size along it: the
-- group's spacing, made a whole number of screen pixels on top of a whole
-- pixel icon (the icon boxes round to pixels). On a scaled group a step of
-- 37 units is 44.4 pixels, which would round to 44 or 45 depending on where
-- the row sits; this way every gap comes out the same, as in a Dynamic Group.
function Display.FlowSpacing(group, region, size)
  local spacing = tonumber(group.blizzardFlowSpacing) or 2
  local px = PixelsPerUnit(region)
  if not px or type(size) ~= "number" then return spacing end
  local icon = math.floor(size * px + 0.5)
  local gap = math.floor(spacing * px + 0.5)
  return (icon + gap) / px - size
end

-- Half a step, in whole pixels where the scale is known.
function Display.FlowHalf(region, step)
  local px = PixelsPerUnit(region)
  if not px then return math.floor(step / 2) end
  return math.floor(step * px / 2 + 0.0001) / px
end

-- The offset that puts a frame's start corner on a whole screen pixel. The
-- row's origin is a display's own frame, whose place is readable; every step
-- after it is a whole number of pixels, so this one nudge grids the whole row.
local function SnapOffset(frame, point, requireOrigin)
  local px = PixelsPerUnit(frame)
  if not px or not frame or not frame.GetLeft then
    if requireOrigin then return end
    return 0, 0
  end
  local left, right, top, bottom = frame:GetLeft(), frame:GetRight(), frame:GetTop(), frame:GetBottom()
  -- Each checked by name: a frame not laid out yet returns nil, and a nil
  -- ends ipairs before the values after it are seen.
  for _, value in pairs({left = left, right = right, top = top, bottom = bottom}) do
    if type(value) ~= "number" or issecretvalue(value) then
      if requireOrigin then return end
      return 0, 0
    end
  end
  if left == nil or right == nil or top == nil or bottom == nil then
    if requireOrigin then return end
    return 0, 0
  end
  point = point or "TOPLEFT"
  local x = point:find("LEFT") and left or point:find("RIGHT") and right or (left + right) / 2
  local y = point:find("TOP") and top or point:find("BOTTOM") and bottom or (top + bottom) / 2
  x, y = x * px, y * px
  return (math.floor(x + 0.5) - x) / px, (math.floor(y + 0.5) - y) / px
end

function Display.FlowGrowth(data)
  local group = Display.FlowGroup(data)
  if not group then return end
  local g = GROWTH[GrowthKey(group)]
  local width, height = Display.Dimensions(data)
  local entry = Private.regions[data.id]
  local region = entry and entry.region
  return GrowthKey(group), Display.FlowSpacing(group, region, (g.sign[1] ~= 0) and width or height)
end

Display.flowFrameModes = {SCREEN = L["Screen"], UNITFRAME = L["Unit Frames"], NAMEPLATE = L["Nameplates"]}

-- "UNITFRAME" or "NAMEPLATE" when the group places its displays on each
-- unit's frame, else nil.
function Display.FlowFrameMode(data)
  local group = Display.FlowGroup(data)
  local mode = group and group.blizzardFlowFrames
  if mode == "UNITFRAME" or mode == "NAMEPLATE" then return mode end
end

Display.flowSortModes = {
  none = "None", ascending = "Ascending", descending = "Descending",
  expiration = "Remaining time (Blizzard priority)", name = L["Name"], namePriority = "Name (Blizzard priority)",
  blizzard = "Blizzard default", important = "Importance only", bigDefensive = "Big defensives", applied = "Order applied",
}
Display.flowSortOrder = {"ascending", "descending", "expiration", "name", "namePriority", "blizzard", "important", "bigDefensive", "applied", "none"}
-- ForeverAuras: the Sort list offers the orders that differ on this client.
-- The "Blizzard priority" orders put the game's important and big-defensive
-- auras first, and that classification is empty on WoW Forever (Divine
-- Shield, Shield Wall and Recklessness all unflagged, forever-bugs #99), so
-- they sort like their plain twins; a group that already uses one keeps it
-- and still sees it in the list.
Display.flowSortShown = {"ascending", "descending", "name", "blizzard", "important", "applied", "none"}
-- The list's entries and their order; the order names only entries that are
-- in the list (a named entry that is not in it draws as an empty line).
function Display.FlowSortValues(group)
  local values, order, current = {}, {}, Display.FlowSortMode(group)
  for _, mode in ipairs(Display.flowSortOrder) do
    if tContains(Display.flowSortShown, mode) or mode == current then
      values[mode] = Display.flowSortModes[mode]
      order[#order + 1] = mode
    end
  end
  return values, order
end
local sortModeMethods = {
  none = "Default", ascending = "ExpirationOnly", descending = "ExpirationOnly", expiration = "Expiration",
  name = "NameOnly", namePriority = "Name", blizzard = "Default", important = "ImportantOnly",
  bigDefensive = "BigDefensive", applied = "AuraInstanceIDOnly",
}
local legacySortModes = {
  Expiration = "expiration", Name = "namePriority", NameOnly = "name", ImportantOnly = "important",
  BigDefensive = "bigDefensive", AuraInstanceIDOnly = "applied",
}

function Display.FlowSortMode(group)
  if not group then return "none" end
  if Display.flowSortModes[group.blizzardFlowSortMode] then return group.blizzardFlowSortMode end
  local legacy = group.blizzardFlowSort
  if legacy == "ExpirationOnly" then return group.blizzardFlowReverse and "descending" or "ascending" end
  return legacySortModes[legacy] or "none"
end

-- True when every candidate of a Total Duration = or >= filter stands on one
-- spot, so that nobody sees their order. It only decides which ten of them the
-- client hands out (RawMaxAuras). The cells of a row and the rows of a name list show it.
local function OrderUnseen(data, trigger, op)
  return (op == "=" or op == ">=") and Display.DurationGate(data, trigger) ~= nil
    and not (Display.FlowChain and Display.FlowChain(data))
    and not (data.regionType == "aurabar" and Display.MemberBarLayout(data))
end

-- The group's sort order for every display in it, else the trigger's own.
-- measured: for the one aura by which a row without cells makes room for the
-- display (MeasureText). There a shorter aura that came later and lasts longer
-- would come first, and the next display would stand on this one.
function Display.SortOrder(data, trigger, measured)
  local op, seconds
  if trigger and trigger.secretUseTotal then
    op, seconds = Display.TotalFilter(trigger)
    if seconds == 0 then
      -- Native ExpirationOnly treats non-expiring records as last in ascending order.
      return AuraContainerSortMethod.ExpirationOnly, AuraContainerSortDirection.Reverse
    end
  end
  local group = Display.FlowGroup(data)
  local method, reverse
  if group then
    local mode = Display.FlowSortMode(group)
    method = sortModeMethods[mode]
    reverse = mode == "descending"
  else
    method, reverse = trigger.sortMethod, trigger.sortReverse
  end
  -- Blizzard classification is not applied, so its sort has no meaning here.
  if not Display.sortMethods[method or "Default"] or method == "UnitFrameDebuff" then method = "Default" end
  -- Longest time left first, unless another order was chosen. Blizzard's
  -- default puts the player's own auras first, then the oldest: with ten of
  -- those on a raider, a new aura of the right length was never handed out.
  if not measured and (method or "Default") == "Default" and not reverse and OrderUnseen(data, trigger, op) then
    -- With "Remaining Time < X" beside it the wanted aura is one of the next to
    -- end: longest first would hand the ten buttons to all the others.
    local remaining = Display.TogetherFilters and Display.TogetherFilters(trigger)
    return AuraContainerSortMethod.ExpirationOnly,
      (remaining == "<" or remaining == "<=") and AuraContainerSortDirection.Normal or AuraContainerSortDirection.Reverse
  end
  return AuraContainerSortMethod[method or "Default"],
    reverse and AuraContainerSortDirection.Reverse or AuraContainerSortDirection.Normal
end

-- The anchor type that decides where a display's auras go: its Modern Aura
-- Group's mode when it is in one (the group is authoritative), else its own.
function Display.FrameAnchorType(data)
  if Display.FlowGroup(data) then return Display.FlowFrameMode(data) or "SCREEN" end
  return data.anchorFrameType
end

-- The group's limit of auras per display (20 without a limit), or nil.
function Display.FlowLimit(data)
  local group = Display.FlowGroup(data)
  if not group then return end
  if not group.blizzardFlowUseLimit then return 20 end
  return math.max(1, math.floor(tonumber(group.blizzardFlowLimit) or 5))
end

-- Why this display cannot join its Modern Aura Group's growth, or nil.
function Display.FlowProblem(data, trigger)
  if not Display.FlowGroup(data) then return end
  if not Display.missingTypes[data.regionType] then return L["In a Modern Aura Group, use an Icon, Progress Bar, Progress Texture, Texture or Text display."] end
  if Display.RemainingWindow(trigger) and Display.FlowGrid(Display.FlowGroup(data)) then return L["In a Grid, Remaining Time is not available."] end
  local mode = Display.FlowFrameMode(data)
  if mode then
    if Display.IsSingle(trigger) and not Display.NeedsMissing(trigger) then return L["Grouped by unit frame or nameplate, use Show On: Aura(s) Found."] end
    if mode == "NAMEPLATE" and trigger.unit ~= "nameplate" then return L["Grouped by nameplate, choose the Nameplate unit."] end
    if mode == "UNITFRAME" and trigger.unit == "nameplate" then return L["Grouped by unit frame, choose a unit other than Nameplate."] end
  end
end

-- Aura containers in a Modern Aura Group depend on other displays' secret sizes,
-- so they also opt out of untrusted layout scripts, like every frame anchored
-- to an aura container must. Returns the container and whether it opted out.
-- Every native container made here remembers the last value passed to its
-- SetEnabled (faEnabled; nil until the first call). Enabling a container makes
-- Blizzard evaluate and lay out all of its auras again on the client side, so
-- RefreshUnits (BlizzardAuraDisplay.lua) skips an enable, and the refresh that
-- follows it, when nothing about the container changed. The counts feed the
-- /fa phitch report.
-- ForeverAuras (1.4.6-dev.2, Dan's /fa modern summary: 115 instances, 39 visible): every
-- container made here, held weakly, so the summary can count how many the client has been
-- told to keep working (measurement only).
Display.trackedContainers = setmetatable({}, {__mode = "k"})
local function TrackEnabled(container)
  Display.trackedContainers[container] = true
  -- ForeverAuras: every list takes its turn when a fight starts or ends (SecretAuraTurns.lua).
  if Display.TrackTurns then Display.TrackTurns(container) end
  local setEnabled = container.SetEnabled
  container.SetEnabled = function(self, enabled)
    enabled = enabled and true or false
    -- (dev.94, diagnostic) a chained member's list disabled: where from (with "/fa cells debug on")
    if not enabled and self.faEnabled == true and self.faReportDisable and type(ForeverAurasSaved) == "table" and ForeverAurasSaved.rowCellsDebug and Display.BuildReport then
      local okS, stack = pcall(debugstack, 2, 5, 0)
      Display.BuildReport(("%s: list disabled by %s"):format(tostring(self.faReportDisable), okS and tostring(stack):gsub("\n", " | ") or "?"))
    end
    -- ForeverAuras (1.4.6-dev.1, Dan's combat-end capture: "container disable x12", six each for
    -- two displays): measurement only. Counts the calls that ask for the state the container
    -- was already given, to show whether those twelve are repeats. Nothing is skipped.








    -- ForeverAuras (1.4.6-dev.5, Astra's party-memory review, item 1): faEnabled was written
    -- before the client's SetEnabled ran, so a call the client refused (it raises an error)
    -- left the cache saying the requested state while the container kept its old one, and
    -- the refreshes that skip a container "already in that state" then never asked again.
    -- The state is now unknown (nil) while the call runs and is committed only when the
    -- call returns. A refused or half-done call leaves it unknown, with what was asked for
    -- in faPending, so every "faEnabled ~= wanted" owner asks again; the error still reaches
    -- the caller. nil with no faPending remains "never told", as before.
    -- ForeverAuras (1.4.6-dev.9, Astra's combat-drop handoff, item B): capture only. What was asked
    -- of this list, for which display and role, and whether the call came back; a call the client
    -- refuses raises an error and is seen as "asked" without an "accepted", and as "asked again
    -- after a refused write" the next time. These are this addon's requests, not layout passes.
    local counting = false
    local was
    if counting then
      was = self.faEnabled



    end
    -- ForeverAuras (1.4.79, Astra's interrupted switch): the client notes the new state before
    -- it registers the events. If switching on failed in between, the list counts as on and
    -- hears of no aura, and asking for the same state again does nothing. So it goes off first.
    -- One that was only refused is still off, where that does nothing. If going off is refused
    -- as well, the list is asked on all the same but stays in doubt (faEnabled nil), and every
    -- later pass asks again. No error then: it would stop a pass over all units in the middle.
    -- faDoubt: what was asked since the last call that came back, "on" if a switch-on was among it.
    local doubt = self.faDoubt
    if enabled and doubt == "on" and not pcall(setEnabled, self, false) then
      self.faEnabled, self.faPending = nil, true
      return setEnabled(self, true)
    end
    self.faEnabled, self.faPending = nil, enabled
    self.faDoubt = (enabled or doubt == "on") and "on" or "off"
    local result = setEnabled(self, enabled)
    -- The same the other way round (Astra's failed switch-off): the client notes that the list is
    -- off, fails before it takes the icons down, and asking again does nothing. So a list that
    -- goes off after a call that failed is asked to draw itself again, which takes them down.
    -- If that is refused, it stays in doubt as above.
    if doubt and not enabled and not pcall(self.UpdateAllAuras, self) then return result end
    self.faDoubt = nil
    self.faEnabled, self.faPending = enabled, nil






    return result
  end
  return container
end

-- (1.4.6-dev.9) role: which of a display's lists this is ("main", "measure", "presence",
-- "missing"), for the capture's attribution only.
function Display.CreateAuraContainer(parent, data, optOut, role)
  if optOut or Display.FlowGroup(data) then
    local ok, container = pcall(CreateFrame, "AuraContainer", nil, parent,
      "CustomAuraContainerTemplate, DisableUntrustedLayoutScriptsTemplate")
    if ok and container then
      -- ForeverAuras (combat-reload probe): noted at allocation (BlizzardAuraDisplay.lua, NoteAllocation).
      if Display.NoteAllocation then Display.NoteAllocation(parent, container) end
      container.faOwnerId = data and data.id   -- (1.3.6-dev.17, diagnostic) for the capture's attribution
      container.faRole = role

      return TrackEnabled(container), true
    end
  end
  local container = CreateFrame("AuraContainer", nil, parent, "CustomAuraContainerTemplate")
  if Display.NoteAllocation then Display.NoteAllocation(parent, container) end
  container.faOwnerId = data and data.id   -- (1.3.6-dev.17, diagnostic)
  container.faRole = role

  return TrackEnabled(container), false
end

-- Anchors a container to a Modern Aura Group start frame; falls back to the
-- region when Blizzard refuses the anchor.
-- Keep a successful leading point through the unit pass. A changed
-- start replaces TOP in place so a refusal leaves its original anchor.
function Display.PlaceLeadingPoint(container, region)
  local anchor, last = Display.ContentAnchor(region), container.faPlace
  if last and last[1] == "TOP" and last[2] == anchor and last[3] == "TOPLEFT"
      and last[4] == 0.5 and last[5] == 0 then return true end
  return Place(container, "TOP", anchor, "TOPLEFT", 0.5, 0)
end

function Display.AnchorToContent(container, point, region, relativePoint, x, y)
  -- ForeverAuras (independent carriers): the container is pinned to the
  -- group's frame instead; its artwork follows the row through its boxes
  -- (PlaceCarrierBox) and its end through TranslateEnd (SetFlowEnd).
  local native = region.blizzardAuraDisplay
  -- ForeverAuras (cell chain): a chained list's container is pinned too; its
  -- artwork follows the row through its chain, not through the carriers.
  local chained = native and native.data and Display.FlowChain ~= nil and Display.FlowChain(native.data) ~= nil
  -- A mouseover list follows the row itself. Its artwork stays on the
  -- real button. Measurements and shadow lists keep their separate pins.
  local direct = native and native.flow and native.flow.tooltipDirect and container.faRole == "main"
  if not direct and native and native.data and container.faRole ~= "missing" and (chained or Display.FlowIndependent(native.data)) then
    local pin = Display.CarrierPin(native.data)
    local ok, err = false, "no group frame"
    if pin then ok, err = Place(container, point, pin, "TOPLEFT", 0, 0) end
    if ok then
      if native.flow then native.flow.carrierPinned, native.flow.carrierPinError = true, nil end
      return true
    end
    -- The refused operation is kept for the end's report (dev.19 review).
    if native.flow then native.flow.carrierPinned, native.flow.carrierPinError = false, "pin: " .. tostring(err or "locked") end
  end
  local anchor = Display.ContentAnchor(region)
  local refused
  if anchor ~= region then
    if Place(container, point, anchor, relativePoint, x or 0, y or 0) then return true end
    refused = container.faPlaceError or "busy"
  end
  if Busy(container) then return false end
  -- ForeverAuras (dev.87, Dan's D after a combat reload; Astra's dev.85 review P1): under restrictions nothing
  -- is cleared before a write that may be refused (a container left with no anchors has no place and draws
  -- nothing: D's container, "left nil"); the fallback is written under protection and a refused content
  -- placement is said. (dev.88: a display whose content IS its region - an ordinary display - takes this
  -- write as its ordinary anchor, as before, and reports nothing.)
  if RestrictedNow() then
    local okF, errF = pcall(container.SetPoint, container, point, region, relativePoint, x or 0, y or 0)
    if refused and Display.BuildReport and native and native.data then
      Display.BuildReport(("%s: its container could not be placed on its content (%s)%s"):format(tostring(native.data.id), tostring(refused),
        okF and "; on the region instead" or ("; nor on the region: " .. tostring(errF))))
    end
    return anchor == region and okF
  end
  container:ClearAllPoints()
  container:SetPoint(point, region, relativePoint, x or 0, y or 0)
  return anchor == region
end

-- ForeverAuras (dev.70, Astra's dev.69 handoff): before a chained member's
-- records are bound (PrepareChain), the NEXT member's start frame is placed
-- on this member's prewired end, with the arguments RechainFlow will use for
-- it (so RechainFlow's own pass under restrictions skips the write: Place).
-- Only a group-owned row has chained members. The next member's flow is
-- made here if it does not exist yet (its own Apply comes later and keeps
-- the prewired place: EnsureFlowStart).
-- ForeverAuras (dev.72, Astra's dev.70 review): the members of a row that
-- take part in it are the LIVE ones: a member whose build is queued (a fresh
-- combat load has every member queued before any native state exists), or
-- one that is shown and built or being built. An unloaded or hidden member
-- that is not being built is not part of the row (RechainFlow skips it too),
-- so the next live member, not the next configured child, is prewired and
-- waited for. Returns the region, its data and its native state (which may
-- not exist yet).
-- ForeverAuras (dev.74, Astra's dev.73 review): an ordinary display copied
-- into the row (a text or icon with a stand, LinkFlowNormal) is a live
-- member too, in its place: it is prewired on the chained member before it
-- as the row's pass would place it, so that pass writes nothing new to a
-- bound end. One that leads the row at its own home (a bar, no stand) is not
-- a follower and is not listed. Returns region, data, native state (nil for
-- an ordinary member) and the ordinary member's flow state.
local function LiveMember(id, group)
  local entry = Private.regions[id]
  local region = entry and entry.region
  if not region then return nil end
  local d = WeakAuras.GetData(id)
  if not d then return nil end
  local native = region.blizzardAuraDisplay
  if Display.IsBuildPending and Display.IsBuildPending(region) then return region, d, native end
  if native and (native.active or native.applying) and region:IsShown() then return region, d, native end
  local normal = region.flowNormal
  if normal and normal.active and normal.flow and normal.flow.start and normal.stand and normal.stand.active
    and (not group or Display.FlowNormal(normal.data) == group) and region:IsShown() then return region, d, nil, normal end
  return nil
end
function Display.NextLiveMember(group, id)
  local order = Display.FlowOrder(group)
  local after = false
  for _, member in ipairs(order) do
    if after then
      local r, d, native, normal = LiveMember(member, group)
      if r then return r, d, native, member, normal end
    elseif member == id then after = true end
  end
  return nil
end
local prewireDepth = 0
function Display.PrewireFollower(region, data, endOwner)
  local group = Display.FlowGroup(data)
  if not group or not Display.FlowGroupOwned(group) then return true end
  local native = region.blizzardAuraDisplay
  -- (dev.78) the end the follower sits on: the member's chain, or its measurement chain (endOwner)
  local flow = endOwner and endOwner.flow or native and native.flow
  if not (flow and flow.chainEnd and flow.chainEndWired) then return false, "no prewired end" end
  local endFrame = endOwner and endOwner.out or flow.chainEnd
  local endPoint = endOwner and endOwner.outCorner or flow.chainCorner
  local nextRegion, nextData, nextNative, nextID, nextNormal = Display.NextLiveMember(group, data.id)
  if not nextRegion then return true end
  local nextFlow
  if nextNormal then
    -- (dev.74) an ordinary copied member: its own start, as the row's pass places it
    nextFlow = nextNormal.flow
  else
    -- (dev.72) a member queued at a fresh load has no native state yet: it is
    -- made here, owned by that member (its own Apply takes it over as is)
    if not nextNative then
      nextNative = {instances = {}, data = nextData}
      nextRegion.blizzardAuraDisplay = nextNative
    end
    nextFlow = nextNative.flow
    if not (nextFlow and nextFlow.start) then Display.EnsureFlowStart(nextRegion, nextData); nextFlow = nextNative.flow end
  end
  if not (nextFlow and nextFlow.start) then return true end
  local g = GROWTH[GrowthKey(group)] or GROWTH.RIGHT
  local px, py = OwnOffset(data)
  local point, rel, relPoint, x, y = g.start, endFrame, endPoint or g.start, 0 - px, 0 - py
  local last = nextFlow.start.faPlace
  if not (last and last[1] == point and last[2] == rel and last[3] == relPoint and last[4] == x and last[5] == y) then
    local ok = PlaceRowPoint(nextFlow.start, point, rel, relPoint, x, y)
    if not ok then return false, "the next member's start could not be prewired: " .. tostring(nextFlow.start.faPlaceError) end
  end
  nextFlow.startPrewired = true
  -- and the next member's own preparation, if it is chained: its content
  -- hangs from its start, its spine from its content, and all of it must be
  -- in place before THIS member's records bind (PrepareChain recurses along
  -- the row; a member already prepared is a no-op)
  if not nextNormal and Display.FlowChain and Display.FlowChain(nextData) and Display.PrepareChain then
    -- ForeverAuras (dev.75 watchdog): the preparation recurses along the
    -- row; a depth past any row's length is a loop, reported with its stack
    -- rather than a frozen client
    prewireDepth = prewireDepth + 1
    if prewireDepth > 64 then prewireDepth = 0; error("ForeverAuras watchdog: the row's preparation recursed past 64 members at " .. tostring(nextID)) end
    local okN, whyN = Display.PrepareChain(nextRegion, nextData, nextNative)
    prewireDepth = prewireDepth - 1
    if not okN then return false, tostring(nextID) .. ": " .. tostring(whyN) end
  end
  return true
end

-- ForeverAuras (dev.70): the member of this display's row that must be
-- whole before this (chained) display is built under restrictions: the next
-- member whose build is still pending, or the next chained member whose
-- records are not all made yet; nil when none (this display may be built
-- now). Only chained displays wait; ordinary members (Missing, Always) are
-- built as they come.
function Display.ChainOrderBlocker(region, data, pendingTable)
  if not ((Display.FlowChain and Display.FlowChain(data)) or (Display.MeasuresEnd and Display.MeasuresEnd(data))) then return nil end
  local group = Display.FlowGroup(data)
  if not group or not Display.FlowGroupOwned(group) then return nil end
  -- (dev.72) over the live members only, and a queued member blocks whether
  -- or not it has native state yet (a fresh combat load has none). Every
  -- queued live member after this one blocks, ordinary ones too: the chain
  -- pass that commits this member places the whole live row after it, and a
  -- member still queued then would be left out of that pass, so the member
  -- after it would be anchored afresh to this member's end, which the
  -- client refuses once the records are bound. Ordinary members never wait,
  -- so they are built first and the wait is bounded.
  local order = Display.FlowOrder(group)
  local after = false
  for _, id in ipairs(order) do
    if after then
      local r, d, native, normal = LiveMember(id, group)
      if r and not normal then
        if pendingTable[r] then return id end
        if Display.FlowChain(d) then
          if not native or #native.instances == 0 then return id end
          local instance = native.instances[1]
          if instance and #(instance.buttons or {}) < (Display.CHAIN_RECORDS or 10) then return id end
        elseif Display.MeasuresEnd and Display.MeasuresEnd(d) then
          -- (dev.78) a member whose end is a measurement chain is whole when that chain is
          local mc = native and native.flow and native.flow.measureChain
          -- A finished ordinary display can use its container edge when
          -- the detached ruler failed before it could build a chain. A new
          -- queued build, a partial chain or an unbound end still blocks.
          local fallback = mc and mc.unmeasured and mc.region == r and mc.data == d
            and not mc.applying and not mc.base
            and #mc.buttons == 0 and native.flow.endFrame and native.active
            and not native.applying and not native.instanceQueue and native.data == d
            and native.instances[1] and not native.instances[1].flowMeasure
            and native.flow.carrierPinned and native.flow.carrierEnd
            and native.flow.endFrame == native.flow.carrierEnd.out
            and not native.flow.carrierProblem and not native.flow.carrierBoxProblem
            and not native.flow.carrierPinError and not native.flow.tooltipDirect
            and Display.MeasuresEnd(data) and Display.FlowIndependent(data) and Display.FlowIndependent(d)
          if not fallback and not (mc and #mc.buttons >= (Display.CHAIN_RECORDS or 10)) then return id end
        end
      end
    elseif id == data.id then after = true end
  end
  return nil
end

-- ForeverAuras: row layout ("Use old row layout", Modern Aura Group Settings). A group-owned row
-- ("group") starts at the group's own anchor point, as a Dynamic Group's
-- children start at the group; a member's own X/Y Offset moves that
-- member's content only (its content frame, FlowContent), never the row.
-- In both modes the ordinary displays that cannot be copied (bars and the
-- like) lead the row: a frame placed from a secret-length container must opt
-- out of untrusted layout scripts, which a display's own frames do not, and
-- a Centered row starts a secret distance back. The legacy row (nil) starts
-- at the first display's own anchor and takes offsets relative to the first
-- display. Imported groups keep the legacy row; new Modern Aura Groups get
-- the group-owned one.
function Display.FlowGroupOwned(group)
  return group ~= nil and group.blizzardFlowOrigin == "group"
end

-- The frame and point a group-owned row starts from: the group's region at
-- its own anchor point (its selfPoint corner sits on the anchor; the frame's
-- size changes around it, as a Dynamic Group's does).
local function RowOrigin(group)
  local entry = Private.regions[group.id]
  return entry and entry.region, group.selfPoint or "CENTER"
end

---------------------------------------------------------------------------- independent carriers (row cells)
-- Supported group-owned rows use independent carriers by default. An absent
-- group setting and the older "independent" value both enable them; explicit
-- false is the group's emergency override. A Found list's native container
-- (its "carrier")
-- is pinned to the group's own frame, a place no secret measurement ever
-- moves, and only the artwork follows the row: each button's box is placed at
--   member start + (button corner - carrier corner)
-- and the member's end at
--   member start + (list end - carrier corner)
-- by two helper frames per point that the client's anchor solver resolves
-- (Translate below): nothing in Lua reads a native position. The carrier then
-- never hangs from another member's secret measurement, which is what left
-- buttons the client added in combat unbuildable (FlowOrder's workaround).
-- Grid, legacy row origins, Group by Frame and multi-unit members retain their
-- existing layouts. Missing and gated members use their own supported paths.
-- The supported unit tokens have one container per display, so the
-- padding (CarrierPadding) can count one list per member. A row member of
-- any other unit (party, raid, boss, arena, nameplate, group) lays out one
-- list per unit ahead of the next member, which that bound does not cover,
-- so such a group keeps its existing layout as a whole.
local SINGLE_UNITS = {player = true, target = true, focus = true, pet = true, targettarget = true, focustarget = true}
local function SingleUnitMember(child)
  local trigger = child and Display.GetTrigger(child)
  if not trigger then return true end -- an ordinary display, or no trigger: one place in the row
  return SINGLE_UNITS[trigger.unit] == true
end
function Display.FlowIndependentGroup(group)
  if not group then return false end
  if not Display.FlowGroupOwned(group) or Display.FlowGrid(group) then return false end
  if group.blizzardFlowFrames == "UNITFRAME" or group.blizzardFlowFrames == "NAMEPLATE" then return false end
  -- ForeverAuras (dev.74): a Centered row is taken too: its members' shadows
  -- (a chained member's shadow chain among them, EnsureChainShadow) run back
  -- from the centre as in the legacy row, and the visible row starts at
  -- their end (RechainFlow).
  local g = GROWTH[GrowthKey(group)]
  if not g then return false end
  for _, childID in ipairs(group.controlledChildren or {}) do
    if not SingleUnitMember(WeakAuras.GetData(childID)) then return false end
  end
  return true
end

-- The same eligibility decision with its reason for the editor. Historical
-- experiment switches are ignored; Grid or legacy origin is "off".
-- Frame anchoring and multi-unit members keep their existing explanations.
function Display.FlowIndependentGroupProblem(group)
  if not group then return "off" end
  if not Display.FlowGroupOwned(group) or Display.FlowGrid(group) then return "off" end
  if group.blizzardFlowFrames == "UNITFRAME" or group.blizzardFlowFrames == "NAMEPLATE" then return "frame" end
  local g = GROWTH[GrowthKey(group)]
  if not g then return "growth" end   -- (dev.74) Centered is taken: see FlowIndependentGroup
  for _, childID in ipairs(group.controlledChildren or {}) do
    if not SingleUnitMember(WeakAuras.GetData(childID)) then return "unit" end
  end
end

-- A filtered cell chain must never hang downstream of a moving container
-- edge. Check the saved members too, since a gated sibling may load later.
local alwaysGroups = setmetatable({}, {__mode = "k"})
local waitingChains = setmetatable({}, {__mode = "k"})
function Display.FlowCanCloneAlways(data, group)
  -- The editor asks this too. Remember checked groups so a later sibling edit can repair the layout.
  alwaysGroups[group] = true
  if not Display.FlowIndependentGroup(group) then return false end
  for _, id in ipairs(group.controlledChildren or {}) do
    local child = WeakAuras.GetData(id)
    if child and child.id ~= data.id then
      -- A fixed progress source cannot switch to another saved trigger.
      -- Automatic source selection still accounts for every possible chain.
      local source = child.progressSource and child.progressSource[1] or -1
      if source < 0 then source = child.triggers and child.triggers.activeTriggerMode or -1 end
      for index, entry in ipairs(child.triggers or {}) do
        local trigger = entry.trigger
        if (source < 0 or source == index) and trigger and trigger.type == "secretAura"
          and Display.RawShowOn(trigger) == "showOnActive" then
          local duration = Display.TotalFilter(trigger)
          if duration == "=" or duration == ">=" or Display.StackFilter(trigger) or Display.RemainingWindow(trigger) then return false end
        end
      end
      -- A sibling being edited can still have its old construction until its
      -- queued rebuild finishes. Both the old and new graphs must be safe.
      local entry = Private.regions[id]
      local native = entry and entry.region and entry.region.blizzardAuraDisplay
      local first = native and native.active and native.instances and native.instances[1]
      if first and first.chained then return false end
    end
  end
  return true
end

function Display.FlowAlwaysBlocksChain(group, data)
  if not (group and alwaysGroups[group]) then return false end
  for _, id in ipairs(group.controlledChildren or {}) do
    local entry = id ~= data.id and Private.regions[id]
    local native = entry and entry.region and entry.region.blizzardAuraDisplay
    local first = native and native.active and native.instances and native.instances[1]
    if first and first.container and first.container.faAlwaysFlowPadding then
      waitingChains[data] = true
      return true
    end
  end
  return false
end

function Display.ClonesFlowAlways(data)
  local trigger = Display.GetTrigger(data)
  return trigger and Display.RawShowOn(trigger) == "showAlways"
    and Display.FlowGroup(data) ~= nil and not Display.IsSingle(trigger, data)
end

-- Edits, imports and progress-source changes can switch a sibling's shape.
-- Repair a live or reactivated member through the existing paced build
-- queue. An upstream measurement can change which mouseover lists may
-- follow the row directly. Check those opted-in members on the same edits.
function Display.AlwaysRowNeedsRebuild(data, native)
  local flow = native and native.flow
  if flow and flow.tooltipRow then
    local first = native.instances and native.instances[1]
    local independent = Display.FlowIndependent(data)
    if first and first.flowContainer and independent ~= (first.independent == true) then return true end
    local direct = independent and data.blizzardAuraDisplay and data.blizzardAuraDisplay.tooltip == true
      and Display.AuraTooltipSupported(data) or nil
    if direct ~= flow.tooltipDirect then return true end
  end
  if not flow or not (flow.alwaysMember or waitingChains[data] or native.instances and native.instances[1] and native.instances[1].chained) then return false end
  local first = native.instances and native.instances[1]
  if not (first and first.container) then return false end
  if flow.alwaysMember then
    return (first.container.faAlwaysFlowPadding ~= nil) ~= (Display.ClonesFlowAlways(data) == true)
  end
  if first.chained then return Display.FlowAlwaysBlocksChain(Display.FlowGroup(data), data) end
  return waitingChains[data] and not Display.FlowAlwaysBlocksChain(Display.FlowGroup(data), data) or false
end

local function RepairAlwaysRow(region, native)
  local flow, data = native.flow, native.data
  if not (flow and data and (flow.alwaysMember or flow.tooltipRow or waitingChains[data])) then return end
  if not Display.AlwaysRowNeedsRebuild(data, native) then flow.alwaysRepair = nil; return end
  if flow.alwaysRepair then return end
  flow.alwaysRepair = true
  C_Timer.After(0, function()
    if region.blizzardAuraDisplay == native and native.data == data and native.active and Display.AlwaysRowNeedsRebuild(data, native) then
      Display.SharedRowRestore(region, data)
    else
      flow.alwaysRepair = nil
    end
  end)
end

function Display.ReconcileAlwaysGroup(group)
  if not (group and alwaysGroups[group]) then return end
  for _, id in ipairs(group.controlledChildren or {}) do
    local entry = Private.regions[id]
    local region = entry and entry.region
    local native = region and region.blizzardAuraDisplay
    if native and native.active then RepairAlwaysRow(region, native) end
  end
end

-- Native layout bounds never shrink below one UI unit. The trailing padding
-- takes one whole step off the compact list's 1 + N * step extent. Its
-- endpoint is consequently identical at zero and one matches. No aura
-- count, native size or position is read back into Lua.
function Display.SetAlwaysFlowPadding(container, growth, step)
  local padding = step and -step or 0
  if container.faAlwaysFlowPadding == growth and container.faAlwaysFlowStep == step then return end
  container:SetFlowLayoutPadding(growth == "LEFT" and padding or 0, growth == "RIGHT" and padding or 0,
    growth == "UP" and padding or 0, growth == "DOWN" and padding or 0)
  container.faAlwaysFlowPadding, container.faAlwaysFlowStep = growth, step
end

function Display.FlowIndependent(data)
  local group = Display.FlowGroup(data)
  if not Display.FlowIndependentGroup(group) then return false end
  if Display.FlowFrameMode(data) then return false end
  if Display.IconsPerRow and Display.IconsPerRow(data) then return false end
  local trigger = Display.GetTrigger(data)
  if trigger and Display.RawShowOn(trigger) == "showAlways" then return Display.ClonesFlowAlways(data) end
  if not trigger or Display.ShowOn(trigger) ~= "showOnActive" or Display.UsesGate(data) then return false end
  if Display.RemainingRange and Display.RemainingRange(trigger) then return false end
  return SingleUnitMember(data)
end

-- The client builds one batch before binding the list. A late batch
-- cannot safely be built downstream of a restricted measurement (FlowOrder).
-- Keep large lists on plain list anchors only. Never change sort groups,
-- cap, filters or the member order to enable a tooltip.
function Display.CanAlignRowTooltip(group, data, trigger)
  if not trigger or data.regionType ~= "icon" or Display.RawShowOn(trigger) ~= "showOnActive" then return false end
  local ids = group.controlledChildren
  if not ids then return false end
  if #ids > 1 and Display.MergesAcross(group)
    and (Display.UsesSpellIDs(trigger) or Display.UsesRankSpellIDs(trigger)) then return false end
  if Display.FlowLimit(data) <= Display.CHAIN_RECORDS or data.flowOne then return true end
  local growth = GROWTH[GrowthKey(group)]
  if not growth then return false end
  local centered = growth.shadow
  for _, id in ipairs(ids) do
    if id == data.id then
      if not centered then return true end
    else
      local other = WeakAuras.GetData(id)
      local t = Display.GetSavedTrigger(other)
      if not t or other.flowOne or Display.RawShowOn(t) ~= "showOnActive" or Display.FlowGated(other) then return false end
    end
  end
  return true
end

-- The frame a carrier is pinned to: the group's own region (non-secret).
function Display.CarrierPin(data)
  local group = Display.FlowGroup(data)
  local region = group and RowOrigin(group)
  return region
end

-- The padding M of the translation helpers, from settings only: both helper
-- sizes stay positive while M exceeds every distance a member start or a
-- native corner can be from the pin, in either direction; the whole
-- configured membership counts (a row's Limit only clips), with every
-- member's own offset. Recomputed whenever a member's end is recorded.
function Display.CarrierPadding(group)
  local total = 0
  for _, childID in ipairs(group and group.controlledChildren or {}) do
    local child = WeakAuras.GetData(childID)
    if child then
      local okD, w, h = pcall(Display.Dimensions, child)
      local size = okD and math.max(tonumber(w) or 0, tonumber(h) or 0, 1) or 64
      local okM, max = pcall(Display.MaxAuras, child)
      local count = math.max(1, okM and tonumber(max) or 1)
      local okS, _, spacing = pcall(Display.FlowGrowth, child)
      spacing = okS and math.abs(tonumber(spacing) or 0) or 0
      total = total + count * (size + spacing + 1) + math.abs(tonumber(child.xOffset) or 0) + math.abs(tonumber(child.yOffset) or 0)
    end
  end
  return 2 * total + 64
end

-- The helpers carry NO explicit size: a frame with one takes its width and
-- height from it, and only opposite-corner anchors (H's TOPLEFT/BOTTOMRIGHT)
-- override that; P's TOPLEFT + CENTER pair does not, so a sized P stayed
-- 1x1 and every output landed on one point up-left of the pin (dev.25 trace,
-- plain control: "P 1.0 x 1.0 (expected 162.0 x 240.0)"). The sizes of H and
-- P come from their anchors alone.
local function CarrierFrames(parent)
  local frames = {}
  for _, key in ipairs({"h", "p"}) do
    local frame = CreateFrame("Frame", nil, parent, "DisableUntrustedLayoutScriptsTemplate")
    frame:EnableMouse(false)
    frames[key] = frame
  end
  return frames
end

-- Places "out" so that its outPoint corner is at startPoint of startFrame plus
-- (nativePoint of nativeFrame minus the pin's TOPLEFT), through the helpers:
--   H: TOPLEFT = S, BOTTOMRIGHT = B + (M, -M)      so H.CENTER = (S + B + M) / 2
--   P: TOPLEFT = R, CENTER = H.CENTER             so P.BOTTOMRIGHT = S + B - R + M
--   out: outPoint = P.BOTTOMRIGHT + (-M, M)        = S + (B - R)
-- Returns true, or false, the operation that failed and the client's error
-- (a locked frame is "locked", not a refusal), so a native refusal can be
-- named exactly (dev.18 review). Every write is guarded.
local function Translate(frames, startFrame, startPoint, nativeFrame, nativePoint, pin, M, out, outPoint, direct)
  local H, P = frames.h, frames.p
  for _, f in ipairs({H, P, out}) do
    if Busy(f) then return false, "locked", f == out and "box" or f == H and "helper H" or "helper P" end
  end
  -- ForeverAuras (dev.84, Dan's combat freeze): the TARGETS are checked before
  -- anything is cleared. The steps below clear H, P and out first and anchor
  -- them again; an anchor to a forbidden target (a start that depends on a
  -- bound end) is refused, and the three frames were then left with no
  -- anchors at all while the row still hung from out (the next shadow's
  -- start, the visible row's start): an unresolved dependency the client's
  -- layout walk revisits through every duplicate entry until it hangs (the
  -- same walk as the dev.77 import freezes). Nothing is cleared that cannot
  -- be anchored again.
  for _, pair in ipairs({{startFrame, "the member's start"}, {nativeFrame, "the native corner"}, {pin, "the pin"}}) do
    if Locked(pair[1]) then return false, "a forbidden target", pair[2] .. " is forbidden (it depends on a bound end); nothing cleared" end
  end
  -- (dev.89, Astra's dev.88 review P1) non-destructive: each anchor is written on the point it already has
  -- (replaced in one write); nothing is cleared first, so a refusal at any step leaves every frame with the
  -- anchors it had on the points not yet written - all resolvable, nothing to restore. A frame that carries
  -- a point of another name (the output's corner changed with the row's growth) is cleared first, out of
  -- restrictions only; under them it is refused and the caller keeps its old construction.
  do
    local wanted = {[H] = {TOPLEFT = true, BOTTOMRIGHT = true}, [P] = {TOPLEFT = true, CENTER = true}, [out] = {[outPoint] = true}}
    for _, f in ipairs({H, P, out}) do
      -- (a frame whose points cannot be read is written as it is: the writes below replace the points they name)
      local okN, n = pcall(function() return f:GetNumPoints() end)
      local stale = false
      -- A successful API call can still return secret values. They must not
      -- drive a loop or become a table key. Unknown points are left intact;
      -- the guarded writes below replace only the known points we own.
      local count = okN and not issecretvalue(n) and type(n) == "number" and n or 0
      for i = 1, count do
        local okP, point = pcall(function() return f:GetPoint(i) end)
        if okP and not issecretvalue(point) and type(point) == "string" and not wanted[f][point] then stale = true end
      end
      if stale then
        if RestrictedNow() then return false, "another corner", (f == out and "the output" or "a helper") .. " carries another point under restrictions; nothing written" end
        local okC, errC = pcall(f.ClearAllPoints, f)
        if not okC then return false, "clear", tostring(errC) end
      end
    end
  end
  -- Use the same guarded corner change as the offset layout. Reusing the
  -- existing box keeps the pixel sizing and avoids retiring a native batch
  -- on every checkbox change. This path never moves a bound button.
  if direct then
    local ok, err = pcall(out.SetPoint, out, outPoint, nativeFrame, nativePoint, 0, 0)
    if not ok then return false, "button corner", tostring(err) end
    return true
  end
  local steps = {
    {"H to the member's start", function() H:SetPoint("TOPLEFT", startFrame, startPoint, 0, 0) end},
    {"H to the native corner", function() H:SetPoint("BOTTOMRIGHT", nativeFrame, nativePoint, M, -M) end},
    {"P to the pin", function() P:SetPoint("TOPLEFT", pin, "TOPLEFT", 0, 0) end},
    {"P centred on H", function() P:SetPoint("CENTER", H, "CENTER", 0, 0) end},
    {"output to P", function() out:SetPoint(outPoint, P, "BOTTOMRIGHT", -M, M) end},
  }
  for _, step in ipairs(steps) do
    local ok, err = pcall(step[2])
    if not ok then return false, step[1], tostring(err) end
  end
  return true
end

Display.TranslatePoint = Translate   -- ForeverAuras (dev.79): a measurement chain's end translated into the row (SecretAuraChain.lua)
-- The padding a member's boxes and end use: computed once per member per
-- layout (SetFlowEnd) and kept on the flow, so a button's placement does
-- not scan the membership again.
local function CarrierM(flow, data)
  if not flow.carrierM then flow.carrierM = Display.CarrierPadding(Display.FlowGroup(data)) end
  return flow.carrierM
end

-- A list button's artwork box in an independent-carrier row: made with the
-- button (BuildButton, withBox) and placed here, inside the client's
-- initializeFrame and again by every layout (SetFlowEnd), at the member's
-- content corner plus the button's own corner offset inside its carrier.
-- The placement is recorded as complete only when every write succeeded,
-- with the references it was made for (content frame, pin, corner, padding,
-- size): a later call with the same references and a complete placement
-- writes nothing (a locked, finished box is kept); any difference, or an
-- incomplete placement, is placed again. Returns true, or false and
-- "operation: error" (dev.18 review).
function Display.PlaceCarrierBox(native, region, data)
  local owner = region.blizzardAuraDisplay
  local flow = owner and owner.flow
  if not flow or not flow.content or not flow.growth then return false, "no row content frame" end
  if not native.box then return false, "no box" end
  -- Keep the actual anchor in the existing placement record. Its identity
  -- invalidates the offset layout on either toggle without an extra field.
  local pin = flow.tooltipDirect and native.button or Display.CarrierPin(data)
  if not pin then return false, "no group frame" end
  local g = flow.growth
  local M = CarrierM(flow, data)
  local width, height = Display.Dimensions(data)
  if data.regionType == "icon" and Display.CarrierIconDimensions then
    width, height = Display.CarrierIconDimensions(region, width, height)
  end
  local placed = native.carrierPlaced
  if placed and placed.complete and placed.content == flow.content and placed.pin == pin and placed.start == g.start
    and placed.M == M and placed.width == width and placed.height == height and placed.box == native.box then
    return true
  end
  native.carrierPlaced = nil
  if not native.carrier then
    local ok, frames = pcall(CarrierFrames, native.button)
    if not ok then native.carrierFailure = {op = "helpers", err = tostring(frames)}; return false, "helpers: " .. tostring(frames) end
    native.carrier = frames
  end
  local okSize, errSize = pcall(native.box.SetSize, native.box, width, height)
  if not okSize then native.carrierFailure = {op = "box size", err = tostring(errSize)}; return false, "box size: " .. tostring(errSize) end
  local ok, op, err = Translate(native.carrier, flow.content, g.start, native.button, g.start, pin, M, native.box, g.start, flow.tooltipDirect)
  if not ok then
    native.carrierFailure = {op = op, err = err}
    return false, tostring(op) .. ": " .. tostring(err)
  end
  native.carrierFailure = nil
  native.carrierPlaced = {complete = true, content = flow.content, pin = pin, start = g.start, M = M, width = width, height = height, box = native.box}
  return true
end

-- Every box of the member placed (or left as it is when complete and
-- current); returns the number of failures and the first failure's text.
-- Every box of the member placed (or left as it is when complete and
-- current). A failure is counted against its instance's build (NoteSlotFailure:
-- a probe build's finishing or late styling then rejects the build, as a
-- refused measurement does) and the display's paced re-apply is requested.
-- Returns the number of failures and the first failure's text.
local function PlaceCarrierBoxes(region, data)
  local native = region.blizzardAuraDisplay
  local failures, first = 0, nil
  for _, instance in ipairs(native and native.instances or {}) do
    for _, button in ipairs(instance.buttons or {}) do
      if button.box then
        local ok, why = Display.PlaceCarrierBox(button, region, data)
        -- An existing batch is styled before placement on an editor change.
        -- Arm it only after this placement succeeds, and mute a failed one.
        if native.flow.tooltipDirect and (not ok or not button.tooltipWanted) then
          Display.StyleAuraTooltip(button, data)
        end
        if not ok then
          failures = failures + 1
          first = first or why
          if Display.NoteSlotFailure then Display.NoteSlotFailure(instance, "carrier box", why) end
        end
      end
    end
  end
  if failures > 0 and Display.NotePendingRelayout then Display.NotePendingRelayout(region) end
  -- ForeverAuras (dev.31 diagnostics): the build history notes each pass.
  if Display.NoteCarrierEvent then Display.NoteCarrierEvent(region, "boxes", ("%d failed"):format(failures)) end
  return failures, first
end

-- What the editor says about the experiment on this display, from the
-- CURRENT state: the boxes' recorded failures (so a late callback's refusal
-- shows at once, not after the next layout) and the end's problem. Called
-- by the row layout (SetFlowEnd) and by a late button's placement
-- (BlizzardAuraDisplay.lua, Create); cleared by both when nothing is wrong.
local function ClearMeasureOutputWarning(data)
  if data and data.uid and Private.AuraWarnings and Private.AuraWarnings.UpdateWarning then
    Private.AuraWarnings.UpdateWarning(data.uid, "blizzard_aura_row_measure", nil, nil)
  end
end
function Display.PublishCarrierWarnings(region, data, pending)
  if not Display.MeasuresEnd or not Display.MeasuresEnd(data) then ClearMeasureOutputWarning(data) end
  local native = region.blizzardAuraDisplay
  local flow = native and native.flow
  if not flow then return end
  local failures, first = 0, nil
  -- Outside the experiment nothing of it is reported, whatever old records
  -- the buttons still carry (their containers are made again on the change).
  local independent = Display.FlowIndependent(data)
  if not independent then flow.carrierProblem = nil end
  local seen = {}
  local function Note(button)
    if seen[button] then return end
    seen[button] = true
    if button.carrierFailure then
      failures = failures + 1
      first = first or (tostring(button.carrierFailure.op) .. ": " .. tostring(button.carrierFailure.err))
    end
  end
  for _, instance in ipairs(independent and native.instances or {}) do
    for _, button in ipairs(instance.buttons or {}) do Note(button) end
  end
  -- A record still being made (the client's callback has not returned it
  -- to its list yet) is counted with the rest (dev.20 review).
  if independent and pending then Note(pending) end
  flow.carrierBoxProblem = failures > 0 and (L["%d button(s): %s"]):format(failures, tostring(first)) or nil
  if Private and Private.AuraWarnings and data and data.uid then
    local problem = flow.carrierProblem and L["Row cells: %s. The next display is laid out from this display's carrier, which is the wrong place."]:format(tostring(flow.carrierProblem))
    Private.AuraWarnings.UpdateWarning(data.uid, "blizzard_aura_carrier", problem and "warning" or nil, problem)
    local boxes = flow.carrierBoxProblem and L["Row cells: a button's artwork could not be placed on the row: %s"]:format(tostring(flow.carrierBoxProblem))
    Private.AuraWarnings.UpdateWarning(data.uid, "blizzard_aura_carrier_box", boxes and "warning" or nil, boxes)
  end
  -- ForeverAuras (cell chain, dev.40 review): the chained list's own state
  -- (why a gated list is not chained; refused links; records past the batch).
  if Display.PublishChainWarnings then Display.PublishChainWarnings(region, data) end
end

-- The translated end of an independent carrier: where the next member starts,
-- from the member's start frame and the carrier's list end.
-- SetFlowEnd has already refreshed the member's boxes.
-- Returns the end frame (its TOPLEFT is the
-- point) or nil and why when the client refused.
local function TranslateEnd(region, flow, container, g, data, shadow)
  local pin = Display.CarrierPin(data)
  if not pin then return nil, "no group frame" end
  local key = shadow and "alwaysShadowEnd" or "carrierEnd"
  local start = shadow and flow.shadowStart or flow.start
  local frames = flow[key]
  local padding = CarrierM(flow, data)
  if shadow and frames and frames.source == container and frames.pin == pin and frames.start == start
    and frames.direction == g and frames.padding == padding then return frames.out end
  if not frames or Locked(frames.h) or Locked(frames.p) or Locked(frames.out) then
    frames = CarrierFrames(region)
    frames.out = CreateFrame("Frame", nil, region, "DisableUntrustedLayoutScriptsTemplate")
    frames.out:EnableMouse(false)
    frames.out:SetSize(1, 1)
    flow[key] = frames
  end
  local ok, op, err = Translate(frames, start, g.start, container, g.listEnd, pin, padding, frames.out, "TOPLEFT")
  -- ForeverAuras (dev.31 diagnostics): the build history notes the end.
  if Display.NoteCarrierEvent then Display.NoteCarrierEvent(region, "end", ok and "ok" or tostring(op)) end
  if not ok then return nil, tostring(op) .. ": " .. tostring(err) end
  if shadow then
    frames.source, frames.pin, frames.start, frames.direction, frames.padding = container, pin, start, g, padding
  end
  return frames.out
end

-- ForeverAuras (development, dev.31): the build history of a display, for
-- the carrier diagnostics. An explicit record made AT each lifecycle event
-- (not a cache relabelled afterwards: native.previewStyled is kept up to
-- date by RefreshPreview as well, so it is no history of the build). Each
-- entry: the apply epoch (counted up by every apply), the time, the event,
-- and whether the editor was open, combat was on and auras were secret at
-- that moment. The last 16 are kept per display. Called from ApplyDisplay
-- ("apply"), Create ("container"), FinishApply ("finish"), TranslateEnd
-- ("end") and PlaceCarrierBoxes ("boxes").
local CARRIER_EVENTS = 16
-- A guarded read of a state flag: true, false, or nil for unknown (the read
-- was refused or returned a secret value), kept distinct in the history.
local function Flag(read)
  local ok, value = pcall(read)
  if not ok or issecretvalue(value) then return nil end
  return value and true or false
end
function Display.NoteCarrierEvent(region, what, detail)
  local native = region and region.blizzardAuraDisplay
  if not native then return end
  -- Development history for the opted-in groups only (their every member,
  -- so an import's ordering across B, C and D stays visible); an ordinary
  -- Modern display records nothing (dev.32 review).
  local data = native.data
  if not (data and Display.FlowIndependentGroup(Display.FlowGroup(data))) then return end
  if what == "apply" then native.carrierEpoch = (native.carrierEpoch or 0) + 1 end
  local events = native.carrierEvents or {}
  native.carrierEvents = events
  local okT, now = pcall(GetTime)
  events[#events + 1] = {epoch = native.carrierEpoch or 0, time = okT and not issecretvalue(now) and now or nil, what = what, detail = detail,
    editor = Flag(function() return WeakAuras.IsOptionsOpen() end),
    combat = Flag(InCombatLockdown),
    secret = Flag(function() return C_Secrets and C_Secrets.ShouldAurasBeSecret() end)}
  while #events > CARRIER_EVENTS do table.remove(events, 1) end
end

-- Development print (/fa carriers <group>, dev.29-31): per member, its
-- configured settings (growth, size, spacing, capacity, padding), then the
-- COMPLETE readable constraints of every frame this addon anchored for the
-- experiment: the member's start and content frames, every container, the
-- end helpers (H, P, out) and EVERY tracked button record (stable index =
-- its place in the instance's list, the same number the markers show) with
-- its button, H, P and box. For each frame: how many points it has and, for
-- each point, its own corner, the frame it hangs from (named by identity:
-- the pin, start, content, a numbered container/button/box/helper of this
-- display, the display's own frame, or OTHER with the frame's name or type),
-- the relative corner and the offsets. Every value is guarded: a refused or
-- secret answer prints as "?" and is never compared or treated as zero. The
-- build history (NoteCarrierEvent) follows. Nothing is read from a native
-- position; only the arguments this addon passed, as the client reports them.
local function Readable(v) return not issecretvalue(v) and v ~= nil end
local function Num(v)
  if not Readable(v) or type(v) ~= "number" then return "?" end
  if v == math.floor(v) then return ("%d"):format(v) end
  return ("%.2f"):format(v)
end
local function SafeName(frame)
  local okN, name = pcall(function() return frame.GetName and frame:GetName() end)
  if okN and Readable(name) and name ~= "" then return tostring(name) end
  local okT, kind = pcall(function() return frame.GetObjectType and frame:GetObjectType() end)
  return okT and Readable(kind) and tostring(kind) or "?"
end
-- The readable constraints of one frame, with a naming function for the
-- frames it hangs from. "none" = no points; "?" = unreadable.
local function Constraints(frame, Name)
  if not frame then return "missing" end
  local okN, n = pcall(function() return frame:GetNumPoints() end)
  if not okN or not Readable(n) then return "points ?" end
  if n == 0 then return "no points" end
  local parts = {}
  for i = 1, n do
    local ok, point, rel, relPoint, x, y = pcall(frame.GetPoint, frame, i)
    if not ok then parts[#parts + 1] = "[?]"
    else
      parts[#parts + 1] = ("[%s -> %s.%s %s,%s]"):format(Readable(point) and tostring(point) or "?",
        Readable(rel) and Name(rel) or "?", Readable(relPoint) and tostring(relPoint) or "?", Num(x), Num(y))
    end
  end
  local okS, shown = pcall(function() return frame:IsShown() end)
  return table.concat(parts, " ") .. (okS and Readable(shown) and (shown and " shown" or " hidden") or " shown?")
end
function Display.PrintCarriers(id)
  local group = WeakAuras.GetData(id)
  if not group or not group.blizzardFlow then print(L["FA carriers: %s is not a Modern Aura Group."]:format(tostring(id))); return end
  local okE, editor = pcall(function() return WeakAuras.IsOptionsOpen() end)
  print(L["FA carriers: %s: setting %s, growth %s, independent group %s, editor open now %s, combat now %s"]:format(id, "automatic",
    tostring(GrowthKey(group)), tostring(Display.FlowIndependentGroup(group)), tostring(okE and editor or false), tostring(InCombatLockdown())))
  local pin = Display.CarrierPin({parent = id})
  -- Names by identity, across the whole group, so a start frame that hangs
  -- from the previous member's end (or its container) is named as such.
  local names = {}
  if pin then names[pin] = "pin" end
  for _, childID in ipairs(Display.FlowOrder(group)) do
    local entry = Private.regions[childID]
    local region = entry and entry.region
    local native = region and region.blizzardAuraDisplay
    local flow = native and native.flow
    if region then names[region] = childID .. ".region" end
    if flow then
      if flow.start then names[flow.start] = childID .. ".start" end
      if flow.content then names[flow.content] = childID .. ".content" end
      if flow.remain then names[flow.remain] = childID .. ".remain" end
      if flow.carrierEnd then
        names[flow.carrierEnd.h] = childID .. ".endH"; names[flow.carrierEnd.p] = childID .. ".endP"
        if flow.carrierEnd.out then names[flow.carrierEnd.out] = childID .. ".endOut" end
      end
    end
    for index, instance in ipairs(native and native.instances or {}) do
      if instance.container then names[instance.container] = childID .. ".container" .. index end
      -- ForeverAuras (dev.34): a Missing member's presence container (its end), named.
      local missing = instance.single and instance.single.missing
      if missing and missing.presence then names[missing.presence] = childID .. ".presence" end
      for i, button in ipairs(instance.buttons or {}) do
        if button.button then names[button.button] = childID .. ".button" .. i end
        if button.box then names[button.box] = childID .. ".box" .. i end
        if button.carrier then names[button.carrier.h] = childID .. ".H" .. i; names[button.carrier.p] = childID .. ".P" .. i end
      end
    end
  end
  local function Name(frame)
    if frame == nil then return "nil" end
    return names[frame] or ("OTHER(" .. SafeName(frame) .. ")")
  end
  print(L["  pin (group frame): %s"]:format(Constraints(pin, Name)))
  for _, childID in ipairs(Display.FlowOrder(group)) do
    local data = WeakAuras.GetData(childID)
    local entry = Private.regions[childID]
    local region = entry and entry.region
    local native = region and region.blizzardAuraDisplay
    local flow = native and native.flow
    if data and native then
      local okD, width, height = pcall(Display.Dimensions, data)
      local okG, growth, spacing = pcall(Display.FlowGrowth, data)
      local okM, max = pcall(Display.MaxAuras, data)
      print(L["  %s: independent %s, pinned %s, end %s, boxes %s; configured: growth %s, size %sx%s, spacing %s, capacity %s, padding %s, own offset %s,%s"]:format(childID,
        tostring(Display.FlowIndependent(data)), tostring(flow and flow.carrierPinned), flow and flow.carrierProblem or L["ok"], flow and flow.carrierBoxProblem or L["ok"],
        okG and tostring(growth) or "?", okD and Num(width) or "?", okD and Num(height) or "?", okG and Num(spacing) or "?", okM and Num(max) or "?",
        flow and flow.carrierM and Num(flow.carrierM) or "none", Num(tonumber(data.xOffset) or 0), Num(tonumber(data.yOffset) or 0)))
      if flow then
        print(L["    start: %s"]:format(Constraints(flow.start, Name)))
        print(L["    content: %s"]:format(Constraints(flow.content, Name)))
        print(L["    end in use: %s at %s %s,%s; translated end %s"]:format(Name(flow.endFrame), tostring(flow.endPoint), Num(flow.x), Num(flow.y),
          flow.carrierEnd and (flow.endFrame == flow.carrierEnd.out and "in use" or "NOT in use") or "none"))
        if flow.carrierEnd then
          print(L["    endH: %s"]:format(Constraints(flow.carrierEnd.h, Name)))
          print(L["    endP: %s"]:format(Constraints(flow.carrierEnd.p, Name)))
          print(L["    endOut: %s"]:format(Constraints(flow.carrierEnd.out, Name)))
        end
      end
      for index, instance in ipairs(native.instances or {}) do
        print(L["    container%d: %s"]:format(index, Constraints(instance.container, Name)))
        local placed, failed = 0, 0
        for i, button in ipairs(instance.buttons or {}) do
          local record = button.carrierPlaced
          local state = record and record.complete and "complete" or record and "incomplete" or "none"
          if record and record.complete then placed = placed + 1 end
          if button.carrierFailure then failed = failed + 1 end
          if button.box or button.carrier or record or button.carrierFailure then
            print(L["    #%d record %s%s; button %s; H %s; P %s; box %s"]:format(i, state,
              button.carrierFailure and ("; failure " .. tostring(button.carrierFailure.op) .. ": " .. tostring(button.carrierFailure.err)) or "",
              Constraints(button.button, Name), Constraints(button.carrier and button.carrier.h, Name),
              Constraints(button.carrier and button.carrier.p, Name), Constraints(button.box, Name)))
            -- ForeverAuras (dev.34): the artwork's own state, for the "picture
            -- missing, countdown present" observation: the icon texture, its
            -- frame (sharedBase, on the gate clip) and the elements holder.
            -- Every read guarded; a secret answer is "?".
            local function Tex(t)
              if not t then return "missing" end
              local okS, shown = pcall(function() return t:IsShown() end)
              local okA, alpha = pcall(function() return t:GetAlpha() end)
              local okT, tex = pcall(function() return t:GetTexture() end)
              local okL, layer = pcall(function() return t:GetDrawLayer() end)
              return ("%s a=%s tex=%s %s %s"):format(okS and Readable(shown) and (shown and "shown" or "hidden") or "shown?",
                okA and Num(alpha) or "?", (okT and not issecretvalue(tex)) and (tex ~= nil and "set" or "none") or "?",
                okL and Readable(layer) and tostring(layer) or "?", Constraints(t, Name))
            end
            local base = button.elementFrames and button.elementFrames.sharedBase
            if base then names[base] = childID .. ".base" .. i end
            if button.elements then names[button.elements] = childID .. ".elements" .. i end
            if button.gateClip then names[button.gateClip] = childID .. ".clip" .. i end
            print(L["      art: icon %s; base %s; elements %s; clip %s"]:format(Tex(button.icon), Constraints(base, Name), Constraints(button.elements, Name), Constraints(button.gateClip, Name)))
          else
            print(L["    #%d no box (not an independent-carrier button); button %s"]:format(i, Constraints(button.button, Name)))
          end
        end
        local cb = instance.callbacks or {initial = {attempts = 0, constructed = 0, failed = 0, operations = 0},
          later = {attempts = 0, built = 0, failed = 0, operations = 0, restricted = 0, restrictedBuilt = 0, restrictedFailed = 0}}
        print(L["    container %d: %d buttons; callbacks with the container: %d attempted, %d constructed (styled afterwards), %d failed (%d refused operations); later: %d attempted, %d built, %d failed (%d refused operations); of the later ones under restrictions: %d attempted, %d built, %d failed; boxes now: %d placed, %d failed%s"]:format(index,
          #(instance.buttons or {}), cb.initial.attempts, cb.initial.constructed, cb.initial.failed, cb.initial.operations,
          cb.later.attempts, cb.later.built, cb.later.failed, cb.later.operations, cb.later.restricted, cb.later.restrictedBuilt, cb.later.restrictedFailed, placed, failed,
          instance.lastCallbackFailure and ("; last callback failure: " .. tostring(instance.lastCallbackFailure)) or ""))
      end
      local history = native.carrierHistory
      if history then
        print(L["    history since login (all containers of this display, not the current state): later callbacks %d attempted, %d built, %d failed; under restrictions %d attempted, %d built, %d failed"]:format(
          history.attempts, history.built or 0, history.failed, history.restricted, history.restrictedBuilt or 0, history.restrictedFailed or 0))
      end
      local events = {}
      for _, e in ipairs(native.carrierEvents or {}) do
        -- A flag: named when true, "?" when its read was refused, silent when false.
        local function Shown(flag, name) if flag == nil then return " " .. name .. "?" elseif flag then return " " .. name else return "" end end
        events[#events + 1] = ("%d:%s%s@%s%s%s%s"):format(e.epoch, e.what, e.detail and ("(" .. tostring(e.detail) .. ")") or "", Num(e.time),
          Shown(e.editor, "editor"), Shown(e.combat, "combat"), Shown(e.secret, "secret"))
      end
      print(L["    events (epoch:event@time, flags at that moment): %s"]:format(#events > 0 and table.concat(events, "; ") or L["nothing"]))
    elseif data then
      print(L["  %s: not built"]:format(childID))
    end
  end
end

-- Development markers (/fa carriermarks <group>, dev.29-31): coloured marks
-- on the ACTUAL frames of a row's independent lists, so a screenshot shows
-- where each stage of the construction lands. Red 10 px square = the pin
-- (the group's TOPLEFT); cyan 8 px square = each member's start corner;
-- white 14 px RING = its content corner (a ring, so that the cyan square it
-- normally coincides with stays visible inside it); yellow 10 px = each
-- container's TOPLEFT and orange 10 px = its BOTTOMRIGHT (the container's own
-- rectangle, by anchor); blue 8 px square = each tracked button's start
-- corner, with the record's index written under it; green 6 px square = the
-- box's start corner (bright for a complete placement record, dim for an
-- incomplete or missing one), with the index written above it; magenta 10 px
-- = the translated list end. The button and box marks are children of the
-- button, so only shown buttons show them. Nothing is read, no live frame is
-- re-anchored: markers are new frames anchored to existing ones. Every
-- creation and placement is guarded; the print says how many failed, and
-- "off" removes every mark of a run, a partial one included.
local marks, markFailures = {}, 0
local function Mark(parent, r, g, b, size, label, labelBelow)
  local ok, f = pcall(CreateFrame, "Frame", nil, parent, "DisableUntrustedLayoutScriptsTemplate")
  if not ok or not f then markFailures = markFailures + 1; return nil end
  marks[#marks + 1] = f
  local okS = pcall(function()
    f:SetSize(size or 8, size or 8)
    f:SetFrameStrata("TOOLTIP")
    f:EnableMouse(false)
    local tex = f:CreateTexture(nil, "OVERLAY"); tex:SetAllPoints(); tex:SetColorTexture(r, g, b, 0.9)
    if label then
      local text = f:CreateFontString(nil, "OVERLAY", "GameFontNormalSmall")
      text:SetText(tostring(label))
      text:SetTextColor(r, g, b, 1)
      if labelBelow then text:SetPoint("TOP", f, "BOTTOM", 0, -1) else text:SetPoint("BOTTOM", f, "TOP", 0, 1) end
    end
  end)
  if not okS then markFailures = markFailures + 1 end
  return f
end
-- A hollow square (four 1 px edges), for a mark that sits on another mark.
local function Ring(parent, r, g, b, size)
  local ok, f = pcall(CreateFrame, "Frame", nil, parent, "DisableUntrustedLayoutScriptsTemplate")
  if not ok or not f then markFailures = markFailures + 1; return nil end
  marks[#marks + 1] = f
  local okS = pcall(function()
    f:SetSize(size, size)
    f:SetFrameStrata("TOOLTIP")
    f:EnableMouse(false)
    for _, edge in ipairs({{"TOPLEFT", "TOPRIGHT", 1, nil}, {"BOTTOMLEFT", "BOTTOMRIGHT", 1, nil}, {"TOPLEFT", "BOTTOMLEFT", nil, 1}, {"TOPRIGHT", "BOTTOMRIGHT", nil, 1}}) do
      local tex = f:CreateTexture(nil, "OVERLAY"); tex:SetColorTexture(r, g, b, 0.9)
      tex:SetPoint(edge[1]); tex:SetPoint(edge[2])
      if edge[3] then tex:SetHeight(1) else tex:SetWidth(1) end
    end
  end)
  if not okS then markFailures = markFailures + 1 end
  return f
end
local function Pin(mark, point, frame, relPoint)
  if not mark then return end
  local ok = pcall(mark.SetPoint, mark, point, frame, relPoint)
  if not ok then markFailures = markFailures + 1 end
end
-- ForeverAuras (development, 1.4.8-dev.5): "/fa rowpixels <group>" prints
-- where a Modern Aura Group's row sits in SCREEN PIXELS: per member, its
-- start frame, each aura container and each visible aura button (and its
-- artwork box, where it has one) on the row's axis. A value that is not a
-- whole number is a frame off the pixel grid. Every read is guarded: a
-- refused or secret answer prints as "?". Changes nothing.
function Display.PrintRowPixels(id)
  local choice = type(id) == "string" and id:lower():match("^seams%s+(%a+)$")
  if choice == "on" or choice == "off" then
    Display.SetLegacyJoinMode(choice == "on")
    return
  end
  local group = WeakAuras.GetData(id)
  if not group or not group.blizzardFlow then print(L["FA carriers: %s is not a Modern Aura Group."]:format(tostring(id))); return end
  local g = GROWTH[GrowthKey(group)]
  local along = g and g.sign[1] ~= 0
  local function Edges(frame)
    if not frame then return "none" end
    local px = PixelsPerUnit(frame)
    local okA, a = pcall(along and frame.GetLeft or frame.GetBottom, frame)
    local okB, b = pcall(along and frame.GetRight or frame.GetTop, frame)
    if not px or not okA or not okB or not Readable(a) or not Readable(b) then return "?" end
    return ("%.2f to %.2f"):format(a * px, b * px)
  end
  local function Visible(frame)
    if not frame then return false end
    local ok, shown = pcall(frame.IsVisible, frame)
    return ok and Readable(shown) and shown and true or false
  end
  local first = Private.regions[Display.FlowOrder(group)[1] or ""]
  print(("FA row pixels: %s, growth %s, %s pixels per unit, spacing %s, combat %s"):format(tostring(id), tostring(GrowthKey(group)),
    Num(first and first.region and PixelsPerUnit(first.region)), Num(tonumber(group.blizzardFlowSpacing)), tostring(InCombatLockdown())))
  for _, childID in ipairs(Display.FlowOrder(group)) do
    local entry = Private.regions[childID]
    local native = entry and entry.region and entry.region.blizzardAuraDisplay
    local flow = native and native.flow
    if flow then
      local parts = {("  %s: start %s"):format(childID, Edges(flow.start))}
      for index, instance in ipairs(native.instances or {}) do
        parts[#parts + 1] = ("list%d %s"):format(index, Edges(instance.container))
        for i, button in ipairs(instance.buttons or {}) do
          if Visible(button.button) then parts[#parts + 1] = ("button%d %s"):format(i, Edges(button.button)) end
          if Visible(button.box) then parts[#parts + 1] = ("box%d %s"):format(i, Edges(button.box)) end
        end
      end
      print(table.concat(parts, "; "))
    end
  end
end

function Display.MarkCarriers(id)
  Display.UnmarkCarriers()
  local group = WeakAuras.GetData(id)
  if not group or not group.blizzardFlow then print(L["FA carriermarks: %s is not a Modern Aura Group."]:format(tostring(id))); return end
  local pin = Display.CarrierPin({parent = id})
  local g = GROWTH[GrowthKey(group)]
  if pin then Pin(Mark(pin, 1, 0.2, 0.2, 10), "CENTER", pin, "TOPLEFT") end
  local boxes, containers = 0, 0
  for _, childID in ipairs(Display.FlowOrder(group)) do
    local entry = Private.regions[childID]
    local native = entry and entry.region and entry.region.blizzardAuraDisplay
    local flow = native and native.flow
    if flow and flow.start then
      Pin(Mark(entry.region, 0.2, 1, 1, 8), "CENTER", flow.start, g.start)
      if flow.content then Pin(Ring(entry.region, 1, 1, 1, 14), "CENTER", flow.content, g.start) end
      if flow.carrierEnd and flow.carrierEnd.out and flow.endFrame == flow.carrierEnd.out then
        Pin(Mark(entry.region, 1, 0.2, 1, 10), "CENTER", flow.carrierEnd.out, "TOPLEFT")
      end
      for _, instance in ipairs(native.instances or {}) do
        if instance.container and Display.FlowIndependent(native.data) then
          containers = containers + 1
          Pin(Mark(entry.region, 1, 0.9, 0.1, 10), "CENTER", instance.container, "TOPLEFT")
          Pin(Mark(entry.region, 1, 0.5, 0.1, 10), "CENTER", instance.container, "BOTTOMRIGHT")
        end
        for i, button in ipairs(instance.buttons or {}) do
          if button.button then Pin(Mark(button.button, 0.2, 0.4, 1, 8, i, true), "CENTER", button.button, g.start) end
          if button.box then
            local complete = button.carrierPlaced and button.carrierPlaced.complete
            Pin(Mark(button.button, complete and 0.3 or 0.1, complete and 1 or 0.5, complete and 0.3 or 0.1, 6, i, false), "CENTER", button.box, g.start)
            boxes = boxes + 1
          end
        end
      end
    end
  end
  print(L["FA carriermarks: %s: red pin, cyan member starts, white rings content corners, yellow/orange container TOPLEFT/BOTTOMRIGHT (%d containers), blue native button corners (index below), green box corners (index above; dim = no complete record; %d boxes), magenta translated list ends. %d marker operations failed. Type /fa carriermarks off to remove."]:format(id, containers, boxes, markFailures))
end
-- Removes every mark of the last run. Hide and ClearAllPoints are guarded
-- separately; a mark that refused either stays on the list and is tried
-- again by the next "off" or the next marking, so a partial run is never
-- forgotten (dev.32 review). Returns how many marks are still stuck.
function Display.UnmarkCarriers()
  local stuck = {}
  for _, f in ipairs(marks) do
    local hidden = pcall(f.Hide, f)
    local cleared = pcall(f.ClearAllPoints, f)
    if not (hidden and cleared) then stuck[#stuck + 1] = f end
  end
  marks, markFailures = stuck, 0
  if #stuck > 0 then print(L["FA carriermarks: %d mark(s) could not be removed yet; they will be tried again next time."]:format(#stuck)) end
  return #stuck
end

-- A member's content frame in a group-owned row: the same rectangle as its
-- start frame, moved by the member's own X/Y Offset. Containers, the Missing
-- look, samples and stand copies hang from it (ContentAnchor), so the offset
-- moves the content and the chain, which runs through the start frames, does
-- not see it. Made on demand; a locked one is replaced (FreshFrame).
function Display.FlowContent(flow, region)
  if not flow.content then
    flow.content = OnPixels(CreateFrame("Frame", nil, region, "DisableUntrustedLayoutScriptsTemplate"))
    flow.content:EnableMouse(false)
  end
  FreshFrame(flow, "content", "startSize", region)
  return flow.content
end

local function PlaceContent(flow, ox, oy)
  local content = flow.content
  if not content or Busy(content) then return end
  -- ForeverAuras (dev.70): under aura restrictions a content frame already
  -- on this start with these offsets is not written again (its start may
  -- hang from a chained member's end, which the client guards then).
  local last = content.faContent
  if last and RestrictedNow() and last[1] == flow.start and last[2] == (ox or 0) and last[3] == (oy or 0) then return end
  -- A child of the start frame, so it shows and hides with it (the editor
  -- hides a stand's start frame while its preview stands in).
  if content:GetParent() ~= flow.start and not InCombatLockdown() then content:SetParent(flow.start) end
  content:ClearAllPoints()
  content:SetPoint("TOPLEFT", flow.start, "TOPLEFT", ox or 0, oy or 0)
  content:SetPoint("BOTTOMRIGHT", flow.start, "BOTTOMRIGHT", ox or 0, oy or 0)
  content.faContent = {flow.start, ox or 0, oy or 0}
end

-- Where this display's content is drawn from: its content frame in a
-- group-owned row, its start frame in a legacy row, else the region itself.
function Display.ContentAnchor(region)
  local native = region.blizzardAuraDisplay
  local flow = native and native.flow
  return flow and (flow.content or flow.start) or region
end

-- Called by Apply before anything is laid out.
function Display.EnsureFlowStart(region, data)
  local native = region.blizzardAuraDisplay
  if native.flow and native.flow.rightPair then Display.ReleaseRightPair(native.flow.rightPair) end
  if native.flow and native.flow.centerMember then Display.ReleaseCenterMember(native.flow, true) end
  if not Display.FlowGroup(data) then
    ClearMeasureOutputWarning(data)
    if native.flow then
      SetShown(native.flow.start, false)
      -- A released row no longer publishes a join. Keep its drawing-free
      -- helper available for reuse and detach a readable obsolete anchor.
      local join = native.flow.legacyJoin
      if join and join.frame and not RestrictedNow() and not Locked(join.frame) then
        pcall(join.frame.ClearAllPoints, join.frame)
      end
      native.flow = nil
    end
    return
  end
  Display.WatchFlowVisibility(region)
  local flow = native.flow or {}
  native.flow = flow
  if not flow.start then
    -- Anchored to other displays' aura containers, whose size is secret.
    flow.start = OnPixels(CreateFrame("Frame", nil, region, "DisableUntrustedLayoutScriptsTemplate"))
    flow.start:EnableMouse(false)
  end
  local width, height = Display.Dimensions(data)
  flow.startSize = {width, height}
  FreshFrame(flow, "start", "startSize", region)
  flow.start:SetSize(width, height)
  SetShown(flow.start, true)
  local growth = Display.FlowGrowth(data)
  flow.growth = GROWTH[growth]
  local hoverGroup = data.blizzardAuraDisplay and data.blizzardAuraDisplay.tooltip == true
    and data.regionType == "icon" and Display.FlowGroup(data)
  if hoverGroup and Display.FlowGroupOwned(hoverGroup) and not Display.FlowGrid(hoverGroup)
      and not Display.FlowFrameMode(data) and Display.IsSingleUnit(Display.GetSavedTrigger(data)) then
    alwaysGroups[hoverGroup], flow.tooltipRow = true, true
    flow.tooltipDirect = Display.FlowIndependent(data) and Display.AuraTooltipSupported(data) or nil
    if flow.tooltipDirect then flow.carrierPinned, flow.carrierPinError, flow.carrierProblem = nil, nil, nil end
  elseif flow.tooltipRow then
    flow.tooltipRow, flow.tooltipDirect = nil, nil
  end
  -- Until the chain is built, start where the region is. ForeverAuras
  -- (dev.70): a start prewired on the previous member's chained end
  -- (PrewireFollower) keeps that place; it is not reset here.
  if not flow.startPrewired then
    flow.start:ClearAllPoints()
    flow.start:SetPoint(flow.growth.start, region, flow.growth.start)
    flow.start.faPlace, flow.start.faPoint, flow.start.faStalePoints = nil, flow.growth.start, nil
  end
  -- ForeverAuras: group-owned row: the content frame carries the display's
  -- own offset (FlowContent); a legacy row draws from the start frame.
  local hadContent = flow.content ~= nil
  if Display.FlowGroupOwned(Display.FlowGroup(data)) then
    Display.FlowContent(flow, region)
    PlaceContent(flow, OwnOffset(data))
    flow.contentOn = flow.start
  elseif flow.content then
    SetShown(flow.content, false)
    flow.content = nil
  end
  -- The content anchor changed with the row mode: the containers must be
  -- anchored again (RefreshUnits re-anchors an instance marked unanchored;
  -- its anchor record names the region either way, so it would not notice).
  if hadContent ~= (flow.content ~= nil) then
    for _, instance in ipairs(native.instances or {}) do instance.anchored = false end
  end
end

-- Called by Apply once the display's parts exist: records where the next
-- child starts. presence: the Aura(s) Missing end container, when there is one.
function Display.SetFlowEnd(region, data, presence)
  local native = region.blizzardAuraDisplay
  local flow = native and native.flow
  if not flow then return end
  local g = flow.growth
  local trigger = Display.GetTrigger(data)
  local _, spacing = Display.FlowGrowth(data)
  local width, height = Display.Dimensions(data)
  local showOn = Display.ShowOn(trigger)
  flow.alwaysMember = showOn == "showAlways" or nil
  if waitingChains and waitingChains[data] and (native.instances[1] and native.instances[1].chained
    or showOn ~= "showOnActive" or not (Display.StackFilter(trigger) or Display.TotalFilter(trigger) or Display.RemainingWindow(trigger))) then
    waitingChains[data] = nil
  end
  -- ForeverAuras: group-owned row: only the aura containers hang from the
  -- content frame (AnchorToContent) and so carry the display's own offset;
  -- the Remaining Time text and the Missing presence container are measured
  -- from the start frame and carry none. The chain takes the offset back off
  -- only where it is (RechainFlow); taken off a presence end, a Missing
  -- display's offset moved every member after it the other way.
  flow.endInContent = false
  -- Only the ordinary Found-list fallback publishes the native one-unit
  -- allowance. Presence, gated, remaining-time and measured ends differ.
  flow.legacyListEnd = nil
  if native.screenMemberMode then
    if not native.memberEnd then
      native.memberEnd = CreateFrame("Frame", nil, region, "DisableUntrustedLayoutScriptsTemplate")
      native.memberEnd:SetSize(1, 1)
      native.memberEnd:EnableMouse(false)
    end
    flow.endFrame, flow.endPoint, flow.x, flow.y = native.memberEnd, "TOPLEFT", 0, 0
    flow.endInContent, flow.remain = true, nil
    return
  end
  -- The aggregate's entire drawing and any public count occupy one fixed
  -- space. Private match changes do not enter the group's layout.
  if native.groupResultOwned then
    local endFrame = native.groupResultOwned ~= "aggregate" and Display.GroupCloneFlowEnd and Display.GroupCloneFlowEnd(region)
    if endFrame then
      flow.endFrame, flow.endPoint, flow.x, flow.y = endFrame, "TOPLEFT", 0, 0
      flow.endInContent = true
    else
      flow.endFrame, flow.endPoint, flow.x, flow.y = flow.start, g.start, g.sign[1] * (width + spacing), g.sign[2] * (height + spacing)
    end
    flow.remain = nil
    return
  end
  -- ForeverAuras (independent carriers): decided here for the whole display,
  -- so a display that left the experiment by any route (flag off, or its
  -- trigger changed to Missing or Remaining Time) drops the experiment's
  -- state and warnings whatever branch below it takes (dev.19 review).
  local independent = Display.FlowIndependent ~= nil and Display.FlowIndependent(data)
  if independent then
    -- A measured end still needs the artwork's placement refreshed.
    flow.carrierM = Display.CarrierPadding(Display.FlowGroup(data))
    PlaceCarrierBoxes(region, data)
  else
    flow.carrierProblem, flow.carrierBoxProblem, flow.carrierM = nil, nil, nil
    if flow.carrierEnd then for _, key in ipairs({"h", "p", "out"}) do pcall(flow.carrierEnd[key].Hide, flow.carrierEnd[key]) end end
  end
  -- ForeverAuras (cell chain, SecretAuraChain.lua): a chained filtered list
  -- ends on its end frame's start corner (FinishChain); the chain's advances
  -- include the spacing, so nothing is added. The end lives in the content
  -- frame (the chain hangs from it), so the member's own offset is taken
  -- back off by the chain as for a list's container.
  local chainSpec = Display.FlowChain ~= nil and Display.FlowChain(data)
  local measure = flow.measureChain
  if chainSpec and flow.chainEndReady and flow.chainEnd then
    flow.endFrame, flow.endPoint, flow.x, flow.y = flow.chainEnd, flow.chainCorner or g.start, 0, 0
    flow.endInContent = true
    flow.remain = nil
  elseif not chainSpec and measure and measure.flow.chainEndReady and measure.flow.chainEnd then
    -- ForeverAuras (dev.78): an ordinary member of a row with cells ends on
    -- its measurement chain (EnsureFlowMeasure), never on a container's edge.
    -- Local measurements publish their translated end in the member's content.
    flow.endFrame, flow.endPoint, flow.x, flow.y = measure.out or measure.flow.chainEnd, measure.outCorner or measure.flow.chainCorner or g.start, 0, 0
    flow.endInContent = true
    flow.remain = nil
  elseif chainSpec then
    -- The chain is not in place (a refused link or end, dev.40 review): the
    -- display keeps one spot and draws nothing, until the bounded re-apply
    -- (NoteChainFailure, QuietChain); the editor says so (PublishChainWarnings,
    -- below). When the client refused to hide some of its cells (restricted
    -- records), what is drawn is unknown, so the display reserves its full
    -- length instead: a gap, never an overlap (dev.42 review).
    -- (native.chainReserve, NoteChainFailure: ten cells at the measured
    -- advance, the longest of every construction those frames may hold).
    local extent = native.chainReserve or (width + spacing)
    if g.sign[2] ~= 0 and not native.chainReserve then extent = height + spacing end
    flow.endFrame, flow.endPoint = flow.start, g.start
    flow.x, flow.y = g.sign[1] * extent, g.sign[2] * extent
    flow.remain = nil
  elseif flow.remain then
    -- The measured pixels back from the text's end (MeasureText), in the
    -- next display's units.
    local px = PixelsPerUnit(flow.start) or 1
    local back = (flow.remainBack or 1) / px
    flow.endFrame, flow.endPoint, flow.x, flow.y = flow.remain, g.far, -g.sign[1] * back, -g.sign[2] * back
  elseif showOn == "showOnMissing" and presence then
    flow.endFrame, flow.endPoint, flow.x, flow.y = presence, g.start, 0, 0
    local p = flow.rightPair
    if p and p.live then
      if p.chunk then flow.endFrame=flow.missingEnd
      else flow.endFrame, flow.x = p.host, p[1].flow == flow and -p[2].cell.step or 0 end
    end
  -- A gate (Total Duration or Stack Count) keeps the candidates on one spot.
  elseif (showOn == "showOnActive" and not Display.UsesGate(data) or showOn == "showAlways" and Display.ClonesFlowAlways(data)) and native.instances[1] then
    -- Several units are chained one after another; the last one ends the display.
    local last = native.instances[#native.instances].container
    -- ForeverAuras (independent carriers): the pinned carrier's end is
    -- translated to the row (TranslateEnd); the pixel an empty container
    -- keeps is still taken off once, as below. The member's own offset is
    -- not in this end (it is measured from the start frame), so nothing is
    -- subtracted for it. A refused translation falls back to the carrier's
    -- own end, which is then the wrong place, and says so in the editor.
    local translated, why
    if independent and not flow.tooltipDirect and flow.carrierPinned then
      translated, why = TranslateEnd(region, flow, last, g, data)
    elseif independent and not flow.tooltipDirect then
      why = flow.carrierPinError or "the carrier could not be pinned to the group"
    end
    if translated then
      flow.endFrame, flow.endPoint = translated, "TOPLEFT"
      flow.x, flow.y = g.pixel[1], g.pixel[2]
      if last.faAlwaysFlowStep then
        flow.x, flow.y = g.sign[1] * (last.faAlwaysFlowStep - 1), g.sign[2] * (last.faAlwaysFlowStep - 1)
      end
      flow.endInContent = false
      flow.carrierProblem = nil
    else
      if last.faAlwaysFlowStep then
        -- A refused translation leaves the row resolvable. Reserve the
        -- full capacity until the existing repair queue can wire the end.
        local reserve = last.faAlwaysFlowStep * Display.MaxAuras(data)
        flow.endFrame, flow.endPoint = flow.start, g.start
        flow.x, flow.y = g.sign[1] * reserve, g.sign[2] * reserve
      else
        flow.endFrame, flow.endPoint = last, g.listEnd
        flow.x, flow.y = g.pixel[1], g.pixel[2]
        flow.endInContent = true
      end
      if not independent then flow.legacyListEnd = last end
      if independent and not flow.tooltipDirect then
        -- A refused pin or end: the wrong end is in use until the paced
        -- re-apply; counted against the build like a refused box.
        flow.carrierProblem = why
        local instance = native.instances[#native.instances]
        if Display.NoteSlotFailure then Display.NoteSlotFailure(instance, "carrier end", why) end
        if Display.NotePendingRelayout then Display.NotePendingRelayout(region) end
      end
    end
  else
    -- A fixed icon: Always, or a Total Duration list whose candidates overlap.
    flow.endFrame, flow.endPoint = flow.start, g.start
    flow.x, flow.y = g.sign[1] * (width + spacing), g.sign[2] * (height + spacing)
  end
  -- ForeverAuras (independent carriers): what is wrong, if anything, said in
  -- the editor from the current state; cleared when nothing is.
  if Display.PublishCarrierWarnings then Display.PublishCarrierWarnings(region, data) end
end

-- The Aura(s) Missing end container: one icon plus spacing along the growth
-- axis per present aura.
function Display.FlowPresenceSize(data)
  local growth, spacing = Display.FlowGrowth(data)
  local width, height = Display.Dimensions(data)
  if not growth then
    local settings = data.blizzardAuraDisplay
    growth, spacing = settings and settings.growth or "RIGHT", settings and settings.spacing or 6
  end
  local along = GROWTH[growth].sign[1] ~= 0
  local size = (along and width or height) + spacing + 1
  return along and {elementWidth = size, elementHeight = height} or {elementWidth = width, elementHeight = size}
end

-- Anchors a presence container (one element of size along the growth axis)
-- so its start edge moves back by that size when the aura is present: empty,
-- it is one pixel, so what follows starts size - 1 further on. Only after its
-- aura group exists: Blizzard refuses the anchor before that.
local OPPOSITE = {TOPLEFT = "TOPRIGHT", TOPRIGHT = "TOPLEFT", BOTTOMLEFT = "TOPLEFT"}
local function AnchorBackwards(container, g, startFrame, size, region)
  local along = g.sign[1] ~= 0
  local point = along and OPPOSITE[g.start] or (g.start == "TOPLEFT" and "BOTTOMLEFT" or "TOPLEFT")
  -- Keep an already placed edge through a restricted reapply. Clearing it
  -- first would also invalidate the placement that Place can reuse.
  local ok = Repoint(container, point, startFrame, g.start, g.sign[1] * size, g.sign[2] * size)
  if not ok then
    Repoint(container, "TOPLEFT", region, "TOPLEFT")
  end
  return ok and not container.faStalePoints
end

-- Screen member slots have fixed public identities. A native presence
-- container supplies the inverse width/height of a Missing entry. An Always
-- entry uses one fixed cell shared by its real debuff and its empty sample.
function Display.LayoutMemberDebuffs(region)
  local native = region.blizzardAuraDisplay
  local data, mode = native.data, native.screenMemberMode
  local direction, spacing = Display.FlowGrowth(data)
  local settings = data.blizzardAuraDisplay
  local g = GROWTH[direction or (settings and settings.growth) or "RIGHT"]
  local width, height = Display.Dimensions(data)
  local dx, dy = g.sign[1], g.sign[2]
  local step = (dx ~= 0 and width or height) + (spacing or (settings and settings.spacing) or 6)
  local prev, point, x, y = Display.ContentAnchor(region), g.start, 0, 0
  for _, instance in ipairs(native.instances) do
    local missing = instance.single and instance.single.missing
    if missing and missing.active and instance.visible and instance.boundUnit and not instance.statusHidden
      and not instance.retainedMuted and not instance.previewMuted then
      local slot = missing.slot
      if not slot or not Repoint(slot, g.start, prev, point, x, y) or slot.faStalePoints
        or not Repoint(instance.container, g.start, slot, g.start, 0, 0) or instance.container.faStalePoints then return false end
      if mode == "showOnMissing" then
        local presence = missing.presence
        if not presence or not Repoint(presence, g.far, slot, g.start, dx * (step + 1), dy * (step + 1))
          or presence.faStalePoints then return false end
        prev, point, x, y = presence, g.start, 0, 0
      else
        prev, point, x, y = slot, g.start, dx * step, dy * step
      end
    end
  end
  return not native.memberEnd or Repoint(native.memberEnd, "TOPLEFT", prev, point, x, y)
end

-- Returns false when Blizzard refuses it.
function Display.AnchorFlowPresence(region, data, container, layout)
  local flow = region.blizzardAuraDisplay and region.blizzardAuraDisplay.flow
  if not flow then return false end
  layout = layout or Display.FlowPresenceSize(data)
  local along = flow.growth.sign[1] ~= 0
  -- The empty container is one unit wide (measured), so anchoring its far
  -- edge icon + spacing + 1 on puts its near edge, where the next display
  -- starts, at exactly icon + spacing.
  return AnchorBackwards(container, flow.growth, flow.start, along and layout.elementWidth or layout.elementHeight, region)
end

---------------------------------------------------------------------------- centered growth
-- An invisible container with the display's filters that measures presence:
-- maxCount elements of the given size, laid out towards g.
local SHADOW_GROUP = "FAShadow"
-- These tables contain only our authored settings and resolved spell IDs.
-- Repassing an identical candidate set asks Blizzard to parse every aura.
local function SameMeasureSettings(a, b)
  if a == b then return true end
  if type(a) ~= "table" or type(b) ~= "table" then return false end
  for key, value in pairs(a) do
    if not SameMeasureSettings(value, b[key]) then return false end
  end
  for key in pairs(b) do
    if a[key] == nil then return false end
  end
  return true
end
local function SetMeasureFilters(holder, container, candidates)
  if SameMeasureSettings(holder.flowShadowFilters, candidates) then return end
  holder.flowShadowFilters = nil
  container:SetAuraGroupCandidateFilters(SHADOW_GROUP, candidates)
  holder.flowShadowFilters = candidates
end
local function MeasureContainer(holder, region, data, g, layout, maxCount, filter, candidates)
  local container = holder.flowShadow
  if container and container.faMeasureChain then
    -- The old invisible list owns FAMeasure, not FAShadow.
    Display.RetireFrame(container)
    container = nil
  end
  if not container then
    container = Display.CreateAuraContainer(region, data, nil, "measure")
    container:SetEnabled(false)
    container:SetAuraProcessingPolicy(CustomAuraContainerAuraProcessingPolicy.None)
    -- Placed on the region first, like every aura container; chained later. (1.2.9, Astra's dev.1
    -- review) on the point the chain will use (g.start), recorded, so the chain replaces that point
    -- instead of adding a second one
    container:SetPoint(g.start, region, g.start)
    container.faPoint = g.start
    local ok = pcall(container.AddAuraGroup, container, SHADOW_GROUP, filter, {
      candidateFilters = candidates, maxFrameCount = maxCount, layout = layout,
      initializeFrame = function(button)
        -- Draws nothing; only the container's size is used.
        button:SetSize(layout.elementWidth, layout.elementHeight)
        button:SetAlpha(0)
        button:EnableMouse(false)
      end,
    })
    if not ok then container:Hide(); Display.RetireFrame(container); return nil end
    holder.flowShadowFilters, holder.flowShadowLayout = candidates, layout
  else
    container:SetAuraGroupFilterString(SHADOW_GROUP, filter)
    SetMeasureFilters(holder, container, candidates)
    if not SameMeasureSettings(holder.flowShadowLayout, layout) then
      holder.flowShadowLayout = nil
      container:SetAuraGroupLayout(SHADOW_GROUP, layout)
      holder.flowShadowLayout = layout
    end
    container:SetAuraGroupMaxFrameCount(SHADOW_GROUP, maxCount)
    -- FAShadow starts enabled and only its owning container is toggled.
    -- SetAuraGroupEnabled(true) would force a second full aura update.
  end
  local vertical = g.sign[2] ~= 0
  container:SetFlowLayoutAxis(vertical and AnchorUtil.FlowLayoutAxis.Vertical or AnchorUtil.FlowLayoutAxis.Horizontal)
  container:SetFlowLayoutAnchorPoint(g.start)
  container:SetFlowLayoutGrowthDirection(g.sign[1] < 0 and AnchorUtil.FlowDirection.Left or AnchorUtil.FlowDirection.Right,
    g.sign[2] > 0 and AnchorUtil.FlowDirection.Up or AnchorUtil.FlowDirection.Down)
  return container
end

---------------------------------------------------------------------------- sort across displays
function Display.MergesAcross(group)
  return group and group.blizzardFlow and Display.FlowSortMode(group) ~= "none" and not Display.FlowGrid(group) or false
end

local function Serialize(value)
  if type(value) ~= "table" then return tostring(value) end
  local keys = {}
  for key in pairs(value) do keys[#keys + 1] = key end
  table.sort(keys, function(a, b) return tostring(a) < tostring(b) end)
  local parts = {}
  for _, key in ipairs(keys) do parts[#parts + 1] = tostring(key) .. "=" .. Serialize(value[key]) end
  return "{" .. table.concat(parts, ",") .. "}"
end

-- Merged displays are drawn by one host, so only identical looks may merge.
local notAppearance = {id = true, uid = true, parent = true, triggers = true, trigger = true, load = true, xOffset = true, yOffset = true,
  anchorPoint = true, anchorFrameType = true, anchorFrameFrame = true, selfPoint = true, information = true,
  authorOptions = true, config = true, actions = true, internalVersion = true, tocversion = true, semver = true,
  url = true, desc = true, version = true, preferToUpdate = true, sortHybridTable = true, controlledChildren = true,
  frameStrata = true, frameLevel = true, anchorFrameParent = true, anchorFramePoint = true, anchorFrameOffset = true,
  anchorPerUnit = true, useAnchorPerUnit = true, animation = true, source = true, wagoID = true,
  -- ForeverAuras (1.4.39-dev.2, Astra's dev.1 review): flowOne is how many
  -- auras a member shows, not how it looks; a saved choice that is not being
  -- applied must not stop two otherwise identical displays merging.
  ignoreWagoUpdate = true, skipWagoUpdate = true, flowOne = true, alwaysOne = true, alwaysClone = true, alwaysMax = true}
local appearanceKeys = setmetatable({}, {__mode = "k"})

-- Data can change in place without the options (imports, other addons): Apply forgets its key.
function Display.ForgetAppearanceKey(data)
  if data then appearanceKeys[data] = nil end
end

local function AppearanceKey(data)
  -- Options edit data in place: no keys are kept while they are open.
  local editing = WeakAuras.IsOptionsOpen()
  if editing then wipe(appearanceKeys) elseif appearanceKeys[data] then return appearanceKeys[data] end
  local parts = {}
  for key, value in pairs(data) do
    if not notAppearance[key] and not (key == "displayIcon" and data.iconSource ~= 0) then
      parts[#parts + 1] = tostring(key) .. "=" .. Serialize(value)
    end
  end
  table.sort(parts)
  local key = table.concat(parts, ",")
  if not editing then appearanceKeys[data] = key end
  return key
end

function Display.MergeKey(data)
  local trigger = Display.GetTrigger(data)
  if Display.GroupMatchMode and Display.GroupMatchMode(data, trigger) then return end
  if type(trigger) ~= "table" or Display.ShowOn(trigger) ~= "showOnActive" or Display.IsSingle(trigger, data)
    or Display.UsesGate(data) or Display.UsesApproximate(trigger)
    or not (Display.UsesSpellIDs(trigger) or Display.UsesRankSpellIDs(trigger)) then return end
  local filters = CopyTable(Display.RawCandidateFilters(data))
  filters.includeSpellIDs = nil
  local op, x = Display.RemainingWindow(trigger)
  -- Which units a display watches is part of the key: displays with
  -- different unit filters (names, roles, class, self, dead, offline, range,
  -- hostility) must not merge, or the first one's units would govern both.
  -- An enabled filter with nothing selected matches no unit: distinct from off.
  local units = Serialize({
    names = trigger.useUnitNames and (trigger.unitNames or {}) or false,
    roles = trigger.useUnitRoles and (trigger.unitRoles or {}) or false,
    class = trigger.useUnitClass and (trigger.unitClass or {}) or false,
    self = trigger.ignoreSelf or false, dead = trigger.ignoreDead or false,
    offline = trigger.ignoreDisconnected or false, range = trigger.ignoreInvisible or false,
    hostility = Display.UsesHostility(trigger) and (trigger.hostility or "hostile") or false,
  })
  return table.concat({tostring(trigger.unit), tostring((Display.SpecificUnit(trigger))), tostring((Display.IncludesPets(trigger))),
    units, Display.FilterString(trigger), Serialize(filters), tostring(op), tostring(x), AppearanceKey(data)}, "|")
end

-- ForeverAuras (1.4.39-dev.2, Astra's dev.1 review): why a member of a Modern
-- Aura Group cannot be limited to one aura by its Auto-Clone box, or nil when
-- it can. "filter": a stack, total duration or remaining time filter looks at
-- several candidates before it picks, so a cap of one could hide the aura that
-- passes. "sorted": the group sorts this display together with others, which
-- one host then draws from the joined spell list with a single maximum, so no
-- member has a count of its own. The options lock the box with the reason and
-- Display.RawMaxAuras ignores a saved choice while either holds.
function Display.FlowOneProblem(data)
  local group = Display.FlowGroup(data)
  if not group then return end
  if Display.UsesGate(data) then return "filter" end
  if Display.MergesAcross(group) and Display.MergeKey(data) then return "sorted" end
end

local merged = setmetatable({}, {__mode = "k"})

local function MergedFor(data)
  local entry = data and Private.regions[data.id]
  local info = entry and entry.region and merged[entry.region]
  -- A display that left its merging group draws with its own filters again.
  if info and not Display.MergesAcross(Display.FlowGroup(data)) then
    merged[entry.region] = nil
    return
  end
  return info
end

function Display.MergedCandidateFilters(data)
  local info = MergedFor(data)
  return info and info.filters
end

function Display.MergedMaxAuras(data)
  local info = MergedFor(data)
  return info and info.max
end

local function PushFilters(region, data, filters, max)
  local native = region.blizzardAuraDisplay
  local ok = true
  for _, instance in ipairs(native and native.instances or {}) do
    ok = pcall(instance.container.SetAuraGroupCandidateFilters, instance.container, "Auras", filters) and ok
    ok = pcall(instance.container.SetAuraGroupMaxFrameCount, instance.container, "Auras", max) and ok
    if instance.flowShadowActive and instance.flowShadow then
      ok = pcall(SetMeasureFilters, instance, instance.flowShadow, filters) and ok
      ok = pcall(instance.flowShadow.SetAuraGroupMaxFrameCount, instance.flowShadow, SHADOW_GROUP, max) and ok
    end
  end
  return ok
end

function Display.RefreshFlowMerge(group)
  local sets, order = {}, {}
  if Display.MergesAcross(group) then
    for _, childID in ipairs(group.controlledChildren or {}) do
      local entry = Private.regions[childID]
      local region = entry and entry.region
      local native = region and region.blizzardAuraDisplay
      if native and native.active and native.data and region:IsShown() then
        local key = Display.MergeKey(native.data)
        if key then
          if not sets[key] then sets[key] = {}; order[#order + 1] = key end
          table.insert(sets[key], region)
        end
      end
    end
  end
  local wanted = {}
  local limit = group.blizzardFlowUseLimit and math.max(1, math.floor(tonumber(group.blizzardFlowLimit) or 5)) or nil
  for _, key in ipairs(order) do
    local set = sets[key]
    if #set > 1 then
      local host = set[1]
      local filters = CopyTable(Display.RawCandidateFilters(host.blizzardAuraDisplay.data))
      local union, total = {}, 0
      for _, region in ipairs(set) do
        local data = region.blizzardAuraDisplay.data
        for id in pairs(Display.RawCandidateFilters(data).includeSpellIDs or {}) do union[id] = true end
        total = total + Display.RawMaxAuras(data)
      end
      filters.includeSpellIDs = union
      wanted[host] = {filters = filters, max = limit or math.min(total, 40)}
      for index = 2, #set do
        local native = set[index].blizzardAuraDisplay
        local data, first = native.data, native.instances and native.instances[1]
        local own
        if data.regionType == "icon" and first and #native.instances == 1 and not first.single
            and not first.slotMain and not first.chained and not first.flowMeasureActive
            and not Display.FlowGroupOwned(group) and not Display.FlowFrameMode(data) and SingleUnitMember(data) then
          -- The leader draws the union. Leave this empty list in the layout,
          -- with no permitted dispel types. An empty spell ID set would still
          -- subscribe it and its centring helper to identity changes.
          own = {includeDispelTypes = {}}
        else
          own = CopyTable(Display.RawCandidateFilters(data))
          own.includeSpellIDs = {}
        end
        wanted[set[index]] = {filters = own, max = 1}
      end
    end
  end
  for _, childID in ipairs(group.controlledChildren or {}) do
    local entry = Private.regions[childID]
    local region = entry and entry.region
    local native = region and region.blizzardAuraDisplay
    if native and native.data then
      local info, old = wanted[region], merged[region]
      local signature = info and Serialize(info) or nil
      if signature ~= (old and old.signature) then
        if info then
          info.signature = signature
          if PushFilters(region, native.data, info.filters, info.max) then
            merged[region] = info
          elseif info.filters.includeDispelTypes and not next(info.filters.includeDispelTypes) then
            -- A refused write, even on just the centring list, goes back to
            -- the previous empty selector for both. Keep the wanted signature
            -- so an unchanged row will not keep trying the refused setting.
            local fallback = CopyTable(Display.RawCandidateFilters(native.data))
            fallback.includeSpellIDs = {}
            if PushFilters(region, native.data, fallback, info.max) then
              info.filters = fallback
              merged[region] = info
            end
          end
        elseif PushFilters(region, native.data, Display.RawCandidateFilters(native.data), Display.RawMaxAuras(native.data)) then
          merged[region] = nil
        end
      end
    end
  end
end

local function HideShadow(holder, key)
  local container = holder and holder[key]
  if container and not Busy(container) then
    holder[key .. "Active"] = false
    container:SetEnabled(false)
    container:Hide()
  end
end

-- Called by Apply after the display's parts exist: builds or retires the
-- half-size shadows of a centred Modern Aura Group.
function Display.EnsureFlowShadows(region, data)
  local native = region.blizzardAuraDisplay
  local flow = native and native.flow
  if native and native.instances[1] and native.instances[1].shadowPool then
    Display.ReleaseShadowPool(native.instances[1].shadowPool)
  end
  local sh = flow and flow.growth.shadow
  local missing = native and native.instances[1] and native.instances[1].single and native.instances[1].single.missing
  for _, instance in ipairs(native and native.instances or {}) do
    if not sh then HideShadow(instance, "flowShadow") end
  end
  if not sh then
    HideShadow(missing, "flowShadow")
    if flow then SetShown(flow.shadowStart, false) end
    if flow and flow.shadowChain and Display.ReleaseChainSpine then Display.ReleaseChainSpine(flow.shadowChain); flow.shadowKind = nil end
    -- (dev.90, Astra's dev.89 review) no shadows here: a kept shadow explanation no longer applies
    if flow then flow.shadowChainProblem = nil end
    if data and data.uid and Private.AuraWarnings and Private.AuraWarnings.UpdateWarning then Private.AuraWarnings.UpdateWarning(data.uid, "blizzard_aura_shadow", nil, nil) end
    return
  end
  if not flow.shadowStart then
    flow.shadowStart = CreateFrame("Frame", nil, region, "DisableUntrustedLayoutScriptsTemplate")
    flow.shadowStart:EnableMouse(false)
    flow.shadowStart:SetSize(1, 1)
  end
  SetShown(flow.shadowStart, true)
  local trigger = Display.GetTrigger(data)
  local _, spacing = Display.FlowGrowth(data)
  local width, height = Display.Dimensions(data)
  local along = sh.sign[1] ~= 0
  -- Whole units only: a half-unit shadow puts every icon after it between
  -- two pixels, where 1 px borders draw 2 px wide. The row may sit up to half
  -- a unit per display off centre instead, which nothing can see.
  flow.half = Display.FlowHalf(region, (along and width or height) + spacing)
  if native.groupResultOwned then
    -- Centered rows also measure each member backwards at half size.
    -- Use the public single-icon extent for this result, including after a
    -- setting change from a per-member row with older cached shadow frames.
    for _, instance in ipairs(native.instances) do
      HideShadow(instance, "flowShadow")
      HideShadow(instance.single and instance.single.missing, "flowShadow")
    end
    if flow.shadowChain and Display.ReleaseChainSpine then Display.ReleaseChainSpine(flow.shadowChain) end
    flow.shadowKind = native.groupResultOwned ~= "aggregate" and Display.GroupCloneShadowEnd and "groupClones" or "fixed"
    flow.shadowList, flow.shadowChainProblem = nil, nil
    return
  end
  if native.instances[1] and native.instances[1].centerLead then
    if flow.shadowChain and Display.ReleaseChainSpine then Display.ReleaseChainSpine(flow.shadowChain) end
    HideShadow(native.instances[1], "flowShadow")
    flow.shadowKind, flow.shadowList, flow.half = "fixed", nil, 0
    return
  end
  local size = flow.half + 1
  local layout = along and {elementWidth = size, elementHeight = height, elementSpacing = -1}
    or {elementWidth = width, elementHeight = size, elementSpacing = -1}
  local filter, candidates = Display.FilterString(trigger), Display.CandidateFilters(data)
  local showOn = Display.ShowOn(trigger)
  flow.shadowKind, flow.shadowList = "fixed", nil
  -- ForeverAuras (dev.74): a chained member's shadow is a shadow chain (its
  -- own half-step spine on a second invisible container, SecretAuraChain.lua
  -- EnsureChainShadow); when it cannot be made the member keeps a fixed spot.
  local chainShadow = false
  if Display.EnsureChainShadow and native.instances[1] then
    -- (dev.78) every member that measures (a chained member, a Found list of
    -- at most a batch, a Missing member) shadows with a measurement chain;
    -- a row with cells must not hang from a container's edge (Dan's freezes)
    local made, why = Display.EnsureChainShadow(region, data, native, native.instances[1])
    if made then flow.shadowKind = "chain"; chainShadow = true
    elseif why == "off" or why == "nothing to measure" then
      -- (1.2.0, Astra's audit 5) this member no longer measures (its settings changed): a kept failure
      -- and its editor warning are obsolete
      flow.shadowChainProblem = nil
      if data.uid and Private.AuraWarnings and Private.AuraWarnings.UpdateWarning then Private.AuraWarnings.UpdateWarning(data.uid, "blizzard_aura_shadow", nil, nil) end
    else flow.shadowChainProblem = why end
    -- (dev.90, Astra's dev.89 review) an ordinary shadow BOUND whole drops a kept explanation and its editor
    -- warning (a prepared, still unbound scaffold does not: its binding decides, ActivateShadows)
    local sc = flow.shadowChain
    if made and sc and not sc.scaffold and sc.flow.chainEndReady then
      flow.shadowChainProblem = nil
      if data.uid and Private.AuraWarnings and Private.AuraWarnings.UpdateWarning then Private.AuraWarnings.UpdateWarning(data.uid, "blizzard_aura_shadow", nil, nil) end
    end
    if Display.BuildReport and why ~= "off" and why ~= "nothing to measure" then
      local sc = flow.shadowChain
      -- (dev.82) under restrictions the shadow is prepared without its records (ActivateShadows binds them)
      if made and sc and sc.scaffold then Display.BuildReport(("%s shadow prepared: its records are bound once the whole row is in place"):format(tostring(data.id)))
      else
      Display.BuildReport(made and ("%s shadow measured: %d records, end %s"):format(tostring(data.id), sc and #sc.buttons or 0, (sc and sc.flow.chainEndReady) and "ready" or "NOT ready")
        or ("%s shadow not measured (%s): a fixed half step"):format(tostring(data.id), tostring(why)))
      end
    end
  end
  if chainShadow then
    for index = 2, #native.instances do HideShadow(native.instances[index], "flowShadow") end
  elseif showOn == "showAlways" and Display.ClonesFlowAlways(data) then
    -- The shadow uses the same compact bounds at half a step. Keep its
    -- list at the group's pin and translate its end, as for the live row.
    local instance = native.instances[1]
    local pin = Display.CarrierPin(data)
    local container = instance and MeasureContainer(instance, region, data, sh, layout,
      Display.MaxAuras(data), filter, candidates)
    if instance then
      if instance.flowShadow ~= container then instance.flowShadowUnit = nil end
      instance.flowShadow, instance.flowShadowActive = container, false
    end
    if container and pin then
      Display.SetAlwaysFlowPadding(container, flow.growth.shadowKey, flow.half)
      if Repoint(container, sh.start, pin, "TOPLEFT") then
        local endpoint = TranslateEnd(region, flow, container, sh, data, true)
        if endpoint then
          flow.shadowKind, instance.flowShadowActive = "always", true
        end
      end
    end
    if flow.shadowKind ~= "always" then
      HideShadow(instance, "flowShadow")
      if Display.NotePendingRelayout then Display.NotePendingRelayout(region) end
    end
  -- Gated lists (Total Duration, Stack Count) keep a fixed spot.
  elseif showOn == "showOnActive" and not Display.UsesGate(data) then
    flow.shadowList = {}
    for _, instance in ipairs(native.instances) do
      local previous = instance.flowShadow
      instance.flowShadow = MeasureContainer(instance, region, data, sh, layout, Display.MaxAuras(data), filter, candidates)
      if previous ~= instance.flowShadow then instance.flowShadowUnit = nil end
      if instance.flowShadow and instance.flowShadow.faAlwaysFlowPadding then Display.SetAlwaysFlowPadding(instance.flowShadow) end
      instance.flowShadowActive = instance.flowShadow ~= nil
      if instance.flowShadow then flow.shadowList[#flow.shadowList + 1] = instance.flowShadow end
    end
    if #flow.shadowList > 0 then flow.shadowKind = "list" end
  else
    for _, instance in ipairs(native.instances) do HideShadow(instance, "flowShadow") end
  end
  if flow.shadowKind ~= "chain" and flow.shadowChain and Display.ReleaseChainSpine then Display.ReleaseChainSpine(flow.shadowChain) end
  if not chainShadow and showOn == "showOnMissing" and missing and missing.active and not missing.slot then
    local single = {elementWidth = along and size or width, elementHeight = along and height or size}
    missing.flowShadow = MeasureContainer(missing, region, data, sh, single, 1, filter, candidates)
    missing.flowShadowActive = missing.flowShadow ~= nil
      and AnchorBackwards(missing.flowShadow, sh, flow.shadowStart, size, region)
    missing.flowShadowBoundUnit = nil
    if missing.flowShadowActive then flow.shadowKind = "missing" end
  else
    HideShadow(missing, "flowShadow")
  end
end

-- Remaining Time: a hidden countdown text on its own aura slot is one display
-- (plus spacing) long inside the time window and empty outside it, or when
-- the aura is gone, so the next display follows the window.
local FLOW_REMAIN, FLOW_REMAIN_SHADOW = "FAFlowRemain", "FAFlowRemainShadow"
local measureCurve

-- ForeverAuras: everything drawn in the measure slot's button is made and
-- arranged in `setup`, inside the client's initializeFrame when the slot is
-- made and directly on later calls, since a slot button made under aura
-- restrictions is locked by the client, with every frame under it, the
-- moment AddAuraSlot returns (probed in game, 1.2.0-rc.7; the same rule as
-- the Remaining Time slots, SecretAuraSingle.lua EnsureSlot). Seen in game:
-- a Modern Aura Group member with a Remaining Time window stopped its build
-- in combat here ("finishing failed", CreateFrame on the locked button).
-- Only the bindings and the container's slot calls follow.
local function MeasureText(region, instance, key, data, trigger, g, startFrame, length, lower, upper, property)
  local container, store = instance.container, instance.flowRemainSlots
  local entry = store[key]
  local gate = entry and entry.inlineGate and entry.button
  local fill
  local function setup(button)
    -- Each frame made on its own, so a setup that failed part way is
    -- finished by the next one (rc.15 review).
    entry.complete = nil
    -- The text sits in a frame scaled so that one of its units is one screen
    -- pixel: the fill is then a whole number of pixels, and the one unit the
    -- text adds around it is exactly one pixel, so the next display's start
    -- needs no rounding (see SetFlowEnd). Only the creation is guarded: the
    -- settings are written every time, so a setup that failed between the
    -- two is finished by the next one (rc.17 review).
    entry.holder = entry.holder or CreateFrame("Frame", nil, button, "DisableUntrustedLayoutScriptsTemplate")
    entry.holder:EnableMouse(false)
    entry.holder:SetSize(1, 1)
    -- The fill is a plain texture that the text colour cannot hide; the holder
    -- is invisible (its size still measures), as the slot button is.
    entry.holder:SetAlpha(0)
    entry.text = entry.text or entry.holder:CreateFontString(nil, "ARTWORK")
    -- A plain copy of the text, to measure how wide the fill really renders.
    entry.probe = entry.probe or entry.holder:CreateFontString(nil, "ARTWORK")
    entry.probe:SetAlpha(0)
    if not gate then
      button:ClearAllPoints()
      Place(button, g.start, startFrame, g.start)
    end
    local holder, text = entry.holder, entry.text
    -- One holder unit is one screen pixel where the scale is known; the fill is
    -- the step in whole pixels. Unknown scale: units, as the row's own frames.
    local px = PixelsPerUnit(button)
    holder:SetScale(px and 1 / px or 1)
    holder:ClearAllPoints()
    if not Place(holder, g.start, startFrame, g.start) then return false end
    text:SetFont(STANDARD_TEXT_FONT, 12, "")
    text:SetWordWrap(false)
    text:SetJustifyH(g.sign[1] < 0 and "RIGHT" or "LEFT")
    -- Invisible: the fill texture ignores the text colour (seen as a dark line).
    text:SetAlpha(0)
    text:ClearAllPoints()
    -- Anchors see the text as exactly its fill, and as nothing when empty
    -- (GetRight reports a one-pixel minimum that anchors do not use), so the
    -- fill is the step in whole pixels and the text starts at the display.
    text:SetPoint(g.start, holder, g.start)
    local along = g.sign[1] ~= 0
    -- A texture in a text does not render at its stated size (a 44 pixel fill
    -- measured 43.27 on a scaled group), and an empty text is one pixel long.
    -- So the fill is chosen by measuring: the size whose rendered length is
    -- closest to the step plus one pixel; the next display then starts one
    -- pixel back from the text's end, filled or empty (SetFlowEnd), and any
    -- remainder of the match is folded into that offset.
    local target = math.max(1, math.floor(length * (px or 1) + 0.5)) + 1
    local probe = entry.probe
    probe:SetFont(STANDARD_TEXT_FONT, 12, "")
    probe:SetWordWrap(false)
    probe:ClearAllPoints()
    probe:SetPoint(g.start, holder, g.start)
    local function Markup(n) return ("|TInterface\\Buttons\\WHITE8X8:%d:%d|t"):format(along and 1 or n, along and n or 1) end
    local best, bestLength, smallest, largest
    for n = math.max(1, target - 3), target + 3 do
      probe:SetText(Markup(n))
      local rendered = along and probe:GetStringWidth() or probe:GetStringHeight()
      if gate and type(rendered) == "number" and not issecretvalue(rendered) and rendered > 0 then
        smallest = smallest and math.min(rendered,smallest) or rendered
        largest = largest and math.max(rendered,largest) or rendered
      end
      if type(rendered) == "number" and not issecretvalue(rendered) and rendered > 0
        and (not best or math.abs(rendered - target) < math.abs(bestLength - target)) then
        best, bestLength = n, rendered
      end
    end
    probe:SetText("")
    if gate and (not best or largest-smallest < 3 or math.abs(bestLength-target) > 0.6) then return false end
    if not best then best, bestLength = target, target end
    -- Pixels back from the text's end to the next display: one for the empty
    -- text, plus whatever the fill renders over the target.
    entry.back = 1 + (bestLength - target)
    fill = Markup(best)
    -- Stack Count: Blizzard writes the count through the formatter, also 0.
    if property == "stacks" then text:SetTextColor(0, 0, 0, 0) end
    text:Show()
    return true
  end
  if gate then
    if setup(gate) then return entry, fill end
    return
  end
  local native = region.blizzardAuraDisplay
  local probeBuild = native and native.probeBuild
  if not entry then
    entry = {}
    local placed, setupErr = false, nil
    local ok = pcall(container.AddAuraSlot, container, key, Display.FilterString(trigger), {
      candidateFilters = Display.CandidateFilters(data),
      initializeFrame = function(button)
        entry.button = button
        button:EnableMouse(false)
        button:SetAlpha(0)
        button:SetSize(1, 1)
        -- The client calls this through an error boundary of its own, so a
        -- failed setup is recorded, not raised.
        local okSetup, result = pcall(setup, button)
        placed = okSetup and result == true
        if not placed then setupErr = okSetup and "measurement not placed" or result end
      end,
    })
    if not ok or not entry.button then
      if Display.NoteSlotFailure then Display.NoteSlotFailure(instance, "measure " .. tostring(key), ok and "no button" or "AddAuraSlot failed") end
      return
    end
    store[key] = entry
    container:SetAuraSlotEnabled(key, false)
    if not placed then
      -- Counted with the build's failures (SecretAuraSingle.lua, NoteSlotFailure).
      if Display.NoteSlotFailure then Display.NoteSlotFailure(instance, "measure " .. tostring(key), setupErr) end
      if probeBuild and Display.NotePendingRelayout then Display.NotePendingRelayout(region) end
      return
    end
  else
    if probeBuild then
      -- A slot made earlier is locked now: it keeps measuring as it is,
      -- untouched (tried before it is disabled, rc.15 review), and the
      -- display is applied again when the restrictions end
      -- (SecretAuraSingle.lua, SlotWrite).
      local wasComplete = entry.complete
      local okSetup, result = pcall(setup, entry.button)
      if not (okSetup and result == true) then
        -- A measurement that had finished keeps working as it is: no failure.
        -- One that had not is incomplete, counted with the build's failures.
        if not wasComplete and Display.NoteSlotFailure then Display.NoteSlotFailure(instance, "measure " .. tostring(key), okSetup and "locked" or result) end
        if Display.NotePendingRelayout then Display.NotePendingRelayout(region) end
        -- Only a measurement whose setup had finished is kept (rc.17
        -- review: a partial one has unbound, unplaced text).
        entry.complete = wasComplete
        return wasComplete and entry or nil
      end
      container:SetAuraSlotEnabled(key, false)
    else
      container:SetAuraSlotEnabled(key, false)
      if not setup(entry.button) then return end
    end
  end
  container:SetAuraSlotFilterString(key, Display.FilterString(trigger))
  container:SetAuraSlotCandidateFilters(key, Display.CandidateFilters(data))
  container:SetAuraSlotSortMethod(key, Display.SortOrder(data, trigger, true))
  local text = entry.text
  local gaps = property == "TotalDuration" and Display.TotalGaps and Display.TotalGaps(trigger) or nil
  local formatter, formatterErr = (gaps and Display.GapFormatter or Display.GateFormatter)(lower, upper, fill, gaps)
  if not formatter then
    -- A refused formatter counts like a refused binding (rc.52 review).
    if Display.NoteSlotFailure then Display.NoteSlotFailure(instance, "measure " .. tostring(key) .. " formatter", formatterErr) end
    return
  end
  if not measureCurve then
    measureCurve = C_CurveUtil.CreateColorCurve()
    measureCurve:SetType(Enum.LuaCurveType.Step)
    measureCurve:AddPoint(0, CreateColor(0, 0, 0, 0))
  end
  pcall(entry.button.ClearDurationText, entry.button)
  pcall(entry.button.ClearApplicationCount, entry.button)
  -- A refused binding is counted with the build's failures too
  -- (SecretAuraSingle.lua, NoteSlotFailure), so a measurement left unbound
  -- never passes as a finished build (rc.51 review).
  if property == "stacks" then
    local okBind, errBind = pcall(entry.button.SetApplicationCount, entry.button, text, {formatter = formatter})
    if not okBind then
      if Display.NoteSlotFailure then Display.NoteSlotFailure(instance, "measure " .. tostring(key) .. " count", errBind) end
      return
    end
  else
    property = Enum.DurationTextBindingProperty[property or "RemainingDuration"]
    local okBind, errBind = pcall(entry.button.SetDurationText, entry.button, text, {
      binding = Display.gateBinding,
      textFormat = {formatString = "{}", components = {{property = property, formatter = formatter}}},
      textColor = {curve = measureCurve, property = property},
    })
    if not okBind then
      if Display.NoteSlotFailure then Display.NoteSlotFailure(instance, "measure " .. tostring(key) .. " text", errBind) end
      return
    end
  end
  container:SetAuraSlotEnabled(key, true)
  entry.enabledApplied = true   -- (dev.92) DisableMeasure writes the disable once
  -- Complete only now, bound and enabled (rc.18 review): a locked slot kept
  -- on a later build is one that measured.
  entry.complete = true
  return entry
end

local function DisableMeasure(instance, key)
  local entry = instance and instance.flowRemainSlots and instance.flowRemainSlots[key]
  -- (dev.92, Astra's dev.90 review) written once: the client refreshes the whole container on every
  -- SetAuraSlotEnabled, even to the state the slot already has, which hands the list's buttons out again
  if entry and entry.enabledApplied ~= false then
    if pcall(instance.container.SetAuraSlotEnabled, instance.container, key, false) then entry.enabledApplied = false end
  end
end

-- Called by Apply after the flow shadows, before the display's end is recorded.
function Display.EnsureFlowRemaining(region, data)
  local native = region.blizzardAuraDisplay
  local flow = native and native.flow
  local instance = native and native.instances[1]
  local trigger = Display.GetTrigger(data)
  local lower, upper
  local property
  -- ForeverAuras (cell chain): a chained list measures itself; no slot.
  local chained = Display.FlowChain ~= nil and Display.FlowChain(data) ~= nil
  if flow and instance and trigger and not chained and not Display.FlowFrameMode(data) and not Display.FlowGrid(Display.FlowGroup(data)) then
    lower, upper = Display.RemainingRange(trigger)
    -- Gated displays take space only while their gate is open.
    if not lower then
      local kind, n = Display.StackGate(data, trigger)
      if kind == "exactly" then lower, upper, property = n, n, "stacks"
      elseif kind == "atLeast" then lower, property = n, "stacks"
      elseif kind == "atMost" then lower, upper, property = 0, n, "stacks" end
    end
    if not lower then
      lower, upper = Display.DurationGate(data, trigger)
      -- An unassigned duration is also zero. Never measure it as an occupied cell.
      if lower == 0 and upper == 0 then lower = nil
      elseif lower then property = "TotalDuration" end
    end
    -- One text cannot say how long the row's part is when several filters
    -- decide. The display keeps its place, also while it is empty.
    if lower and Display.TogetherFilters and Display.TogetherFilters(trigger) ~= nil then lower = nil end
  end
  if flow then flow.remain, flow.shadowRemain = nil, nil end
  if not lower then
    DisableMeasure(instance, FLOW_REMAIN)
    DisableMeasure(instance, FLOW_REMAIN_SHADOW)
    return
  end
  instance.flowRemainSlots = instance.flowRemainSlots or {}
  local _, spacing = Display.FlowGrowth(data)
  local width, height = Display.Dimensions(data)
  local g = flow.growth
  local size = ((g.sign[1] ~= 0) and width or height) + spacing
  local main = MeasureText(region, instance, FLOW_REMAIN, data, trigger, g, flow.start, size, lower, upper, property)
  flow.remain = main and main.text
  flow.remainBack = main and main.back
  local shadow = main and g.shadow and flow.shadowStart
    and MeasureText(region, instance, FLOW_REMAIN_SHADOW, data, trigger, g.shadow, flow.shadowStart, Display.FlowHalf(region, size), lower, upper, property)
  if shadow then
    HideShadow(instance, "flowShadow")
    flow.shadowKind, flow.shadowList, flow.shadowRemain = "remain", nil, shadow.text
    flow.shadowRemainBack = shadow.back
  else
    DisableMeasure(instance, FLOW_REMAIN_SHADOW)
  end
end

-- The native content delegate can update a protected measurement without
-- moving or rebinding it. Only the currently active, same-token parts qualify.
function Display.RefreshFlowContent(instance, unit, shown, force)
  local accepted, refused = 0, 0
  if instance.flowMeasureActive and instance.flowMeasure then
    accepted, refused = Display.RequestBoundAuraRefresh(instance.flowMeasure, instance.flowMeasureUnit, unit, shown, force)
  end
  if instance.flowShadowActive and instance.flowShadow then
    local pool = instance.shadowPool
    if pool and pool.unit == unit then
      local a, r = Display.RequestBoundAuraRefresh(pool.host, pool.unit, unit, shown, force)
      return accepted + a, refused + r
    end
    local a, r = Display.RequestBoundAuraRefresh(instance.flowShadow, instance.flowShadowUnit, unit, shown, force)
    accepted, refused = accepted + a, refused + r
  end
  return accepted, refused
end

function Display.RefreshMeasureContainer(instance, container, unitKey, unit, shown, force)
  if Busy(container) then
    Display.RequestBoundAuraRefresh(container, instance[unitKey], unit, shown, force)
    return false
  end
  if unit and instance[unitKey] ~= unit then
    container:SetEnabled(false)
    container:SetUnit(unit)
    instance[unitKey] = unit
  end
  if container:IsShown() ~= shown then container:SetShown(shown) end
  if container.faEnabled ~= shown or (shown and force) then
    container:SetEnabled(shown)
    if shown then  container:UpdateAllAuras();  end
  end
end
-- Keeps a display's list shadow on the same unit as its aura area.
-- force: see Display.RefreshSingle.
function Display.RefreshFlowShadow(instance, unit, shown, force)
  -- ForeverAuras (dev.78): the end measurement's container follows the unit as the shadow does
  local ready = true
  if instance.flowMeasureActive and instance.flowMeasure then
    ready = Display.RefreshMeasureContainer(instance, instance.flowMeasure, "flowMeasureUnit", unit, shown, force) ~= false
  end
  local pool = instance.shadowPool
  if pool then
    if shown and unit == pool.unit and pool.host.faEnabled then
      if force then Display.RequestBoundAuraRefresh(pool.host, pool.unit, unit, shown, true) end
      return ready
    end
    Display.ReleaseShadowPool(pool, instance)
  end
  local container = instance.flowShadowActive and instance.flowShadow
  if not container then return ready end
  if Busy(container) then
    Display.RequestBoundAuraRefresh(container, instance.flowShadowUnit, unit, shown, force)
    return false
  end
  if unit and instance.flowShadowUnit ~= unit then
    container:SetEnabled(false)
    container:SetUnit(unit)
    instance.flowShadowUnit = unit
  end
  -- Enabled and refreshed only when its state changes (faEnabled, TrackEnabled).
  if container:IsShown() ~= shown then container:SetShown(shown) end
  if container.faEnabled ~= shown or (shown and force) then
    container:SetEnabled(shown)
    if shown then  container:UpdateAllAuras();  end
  end
  return ready
end

-- Chains one display's shadows from its shadow start; returns where the next
-- display's shadows start.
local function ChainShadows(flow)
  local sh = flow.growth.shadow
  if flow.centerMember then return {flow.shadowStart, sh.start, -flow.half, 0} end
  if flow.shadowKind == "groupClones" then
    local edge, point = Display.GroupCloneShadowEnd(flow.region,flow.shadowStart,sh.start)
    return {edge,point,0,0}
  elseif flow.shadowKind == "always" then
    -- A reimport or layout edit can replace the row's pin or start, or
    -- enlarge the padding. Reuse a correct translation even if it is locked.
    local native = flow.region.blizzardAuraDisplay
    local ending = TranslateEnd(flow.region, flow, native.instances[1].flowShadow, sh, native.data, true)
    if ending then return {ending, "TOPLEFT", sh.sign[1] * (flow.half - 1), sh.sign[2] * (flow.half - 1)} end
    local reserve = flow.half * Display.MaxAuras(native.data)
    return {flow.shadowStart, sh.start, sh.sign[1] * reserve, sh.sign[2] * reserve}
  elseif flow.shadowKind == "list" then
    for index, container in ipairs(flow.shadowList) do
      local ok
      if index == 1 then
        ok = Repoint(container, sh.start, flow.shadowStart, sh.start)
      else
        ok = Repoint(container, sh.start, flow.shadowList[index - 1], sh.listEnd, sh.pixel[1], sh.pixel[2])
      end
      if not ok then
        Repoint(container, sh.start, flow.region, sh.start)
      end
    end
    return {flow.shadowList[#flow.shadowList], sh.listEnd, sh.pixel[1], sh.pixel[2]}
  elseif flow.shadowKind == "remain" then
    -- The shadow measure's own pixels back (see SetFlowEnd).
    local px = PixelsPerUnit(flow.shadowStart) or 1
    local back = (flow.shadowRemainBack or 1) / px
    return {flow.shadowRemain, sh.far, -sh.sign[1] * back, -sh.sign[2] * back}
  elseif flow.shadowKind == "missing" then
    local single = flow.region.blizzardAuraDisplay.instances[1].single.missing
    if single.centerWait then
      local ok, done = pcall(Display.ResumeMissingShadow, single)
      if not ok and not Busy(single.flowShadow) then ok, done = pcall(Display.ResumeMissingShadow, single) end
      if not ok or not done then Display.NotePendingRelayout(flow.region) end
    end
    return {single.flowShadow, sh.start, 0, 0}
  elseif flow.shadowKind == "chain" then
    -- ForeverAuras (dev.74): the shadow chain's end, once every shadow cell
    -- is bound (its start corner is the last shadow cell's point: half the
    -- member's length back); a fixed spot until then
    local sc = flow.shadowChain
    if sc and sc.flow.chainEndReady and sc.flow.chainEnd then
      -- (dev.79) a locally measured shadow: its end translated to the shadow start (EnsureMeasureChain)
      if sc.out and sc.outCorner then return {sc.out, sc.outCorner, 0, 0} end
      return {sc.flow.chainEnd, sc.flow.chainCorner or sh.start, 0, 0}
    end
    -- ForeverAuras (dev.82): a shadow prepared under restrictions without its
    -- records (EnsureChainShadow, opts.defer) is chained by its translated
    -- end all the same: that end depends on nothing yet, so what hangs from
    -- it can be anchored there now, and follows the records once they bind.
    if sc and sc.scaffold and sc.out and sc.outCorner and sc.flow.chainEndWired then return {sc.out, sc.outCorner, 0, 0} end
  end
  return {flow.shadowStart, sh.start, sh.sign[1] * flow.half, sh.sign[2] * flow.half}
end

-- ForeverAuras (dev.82): a Centered row under restrictions. Each member's
-- shadow is prepared during its build without its records (EnsureChainShadow,
-- opts.defer), the row's pass chains the shadows and places the visible start
-- on their end while every end still depends on nothing, and once no live
-- member of the row is queued any more (the row built last-to-first, its
-- first member last) the records are bound here, member by member: every
-- anchor into the shadows exists by then, so the client moves the finished
-- row onto the centre itself. Before anything binds, the placements are
-- checked (Astra's dev.81 review: a built row is not a centred one): every
-- shadow start on the shadows before it (the first on the row's centre) and
-- the row's start on the shadows' end; a missing one is said and nothing is
-- bound (the row then starts at the centre, as it did, until restrictions
-- end). Called by FinishApply after each build under restrictions. Returns
-- the members whose shadows were bound (their containers take the unit
-- next, RefreshUnits), or nil while a member is still queued, a placement
-- is missing, or the row is not a Centered row with cells.
function Display.ActivateShadows(group)
  if not (group and InCombatLockdown() and Display.FlowGroupOwned(group)) then return nil end
  local g = GROWTH[GrowthKey(group)]
  if not (g and g.shadow and Display.FlowIndependentGroup(group) and Display.ShadowDeferred) then return nil end
  local waiting = {}
  local rowFrame = RowOrigin(group)
  local previousEnd, first = nil, true
  for _, id in ipairs(Display.FlowOrder(group)) do
    local r, _, native, normal = LiveMember(id, group)
    if r and Display.IsBuildPending and Display.IsBuildPending(r) then return nil, id end
    local flow = native and native.active and native.flow or normal and normal.flow
    if flow and flow.shadowStart and flow.shadowKind and r:IsShown() then
      local place = flow.shadowStart.faPlace
      local expected = previousEnd and previousEnd[1] or rowFrame
      if not (place and place[2] == expected) then
        -- (quiet while a load batch holds the row's pass: that pass places it and asks again, Astra's dev.83 review)
        if Display.BuildReport and not (Display.FlowLoadHeld and Display.FlowLoadHeld()) then Display.BuildReport(("%s's shadow is not on the shadows before it (%s): the shadows stay unbound until the row's pass places it"):format(tostring(id), place and "on another frame" or "not placed yet")) end
        return nil, id
      end
      local ok, chained = pcall(ChainShadows, flow)
      if not ok then return nil, id end
      previousEnd = chained
      if first then
        first = false
        if not flow.startPlaced then
          if Display.BuildReport then Display.BuildReport(("%s: the row's start is not on the shadows' end: the shadows stay unbound until the row's pass places it"):format(tostring(id))) end
          return nil, id
        end
      end
    end
    if r and native and Display.ShadowDeferred(native) then waiting[#waiting + 1] = {r, native} end
  end
  local done = {}
  -- bound from the LAST member's shadow back to the first: a shadow's start hangs from the shadow before it, so
  -- the one before binds after the one after it (nothing is written to it then anyway: EnsureMeasureChain keeps
  -- a prepared chain as it is, but the order costs nothing and asks nothing of the client)
  for index = #waiting, 1, -1 do
    local w = waiting[index]
    local r, native = w[1], w[2]
    local data = native.data
    local instance = native.instances and native.instances[1]
    local made, why
    -- (dev.84, Astra's dev.83 review P2) each member's binding under its own protection: an exception in one is
    -- that member's failure, reported, its chain no longer "applying", and the members bound before it keep
    -- their result (their containers take the unit all the same)
    if instance and data then
      local okB, madeB, whyB = pcall(Display.EnsureChainShadow, r, data, native, instance, true)
      if okB then made, why = madeB, whyB else made, why = nil, "exception: " .. tostring(madeB); if native.flow and native.flow.shadowChain then native.flow.shadowChain.applying = nil end end
    else why = "no instance" end
    if Display.BuildReport then
      local sc = native.flow and native.flow.shadowChain
      Display.BuildReport(made and ("%s shadow measured: %d records, end %s (bound with the row in place)"):format(tostring(data and data.id), sc and #sc.buttons or 0, (sc and sc.flow.chainEndReady) and "ready" or "NOT ready")
        or ("%s shadow could not be bound (%s): a fixed half step until restrictions end"):format(tostring(data and data.id), tostring(why)))
    end
    if made then
      done[#done + 1] = r
      -- (dev.89) a repaired shadow drops its explanation
      if native.flow then native.flow.shadowChainProblem = nil end
      if data and data.uid and Private.AuraWarnings and Private.AuraWarnings.UpdateWarning then Private.AuraWarnings.UpdateWarning(data.uid, "blizzard_aura_shadow", nil, nil) end
    elseif native.flow then
      native.flow.shadowKind, native.flow.shadowChainProblem = "fixed", why
      -- (dev.89, Astra's dev.88 review) said in the editor too, under its own key, until the repair
      if data and data.uid and Private.AuraWarnings and Private.AuraWarnings.UpdateWarning then
        Private.AuraWarnings.UpdateWarning(data.uid, "blizzard_aura_shadow", "warning", L["This display's share of the centred row could not be measured (%s); it keeps a fixed half step until restrictions end."]:format(tostring(why)))
      end
      if native.flow.shadowChain then native.flow.shadowChain.scaffold = nil end
      -- (dev.87, Astra's dev.85 review P2) a fixed half step until restrictions end, and then the member is
      -- applied again through the bounded relayout request (the restriction-end handler): its shadow is made
      -- anew then, out of restrictions
      if Display.NotePendingRelayout then Display.NotePendingRelayout(r, "shadow: " .. tostring(why)) end
    end
  end
  return done
end

-- Grouped by frame: for every unit, its aura area in the first display sits
-- on the unit's frame, and each later display's area follows the previous one.
-- Called after any display in the group rebinds its units, also in combat,
-- like the aura list's own unit anchoring.
-- The group's own frame: on the screen, the row starts (or centres) at its
-- anchor point, like a Dynamic Group's children. nil before it exists.
-- The editor's nameplate stand-in (the Personal Resource Display frame),
-- shown while the options are open, as for a Dynamic Group grouped by
-- nameplate. Released when the group no longer uses it.
local function NameplatePreview(group)
  if not (Private.ensurePRDFrame and WeakAuras.IsOptionsOpen()) then return end
  Private.ensurePRDFrame()
  local frame = Private.personalRessourceDisplayFrame
  if frame and frame.anchorFrame then frame:anchorFrame(group.id, "NAMEPLATE") end
  return frame
end

-- Grouped by frame, the editor's box for a display (the frame the mover and
-- selection outline use) is moved onto its preview icons, as a Dynamic Group
-- moves its children onto the nameplate stand-in. The display's own anchor is
-- kept and put back when the preview ends or the group stops using frames.
local deferredPreview = setmetatable({}, {__mode = "k"})
local function MovePreviewRegion(region, button)
  if InCombatLockdown() or not (region.SetAnchor and region.SetOffset) or Locked(region) then return end
  -- Anchored anywhere else, the anchor is the display's own (set again by
  -- the editor after a change), so it is the one to keep.
  -- Only an anchor that is not one of the preview samples is the display's own.
  if region.relativeTo ~= button and not (type(region.relativeTo) == "table" and region.relativeTo.bindings) then
    region.flowPreviewSaved = {region.anchorPoint, region.relativeTo, region.relativePoint,
      region.GetXOffset and region:GetXOffset() or 0, region.GetYOffset and region:GetYOffset() or 0}
  end
  deferredPreview[region] = nil
  if region.flowPreviewSaved then region.flowPreviewSaved.sample = button end
  region:SetAnchor("TOPLEFT", button, "TOPLEFT")
  region:SetOffset(0, 0)
end

function Display.RestorePreviewRegion(region)
  local saved = region and region.flowPreviewSaved
  if not saved then return end
  -- Activation can run before the restriction-end handler. Only retry a
  -- deferred restore for the same main region that owned the preview.
  if deferredPreview[region] then
    local entry = Private.regions[region.id]
    if not entry or entry.region ~= region then
      deferredPreview[region] = nil
      region.flowPreviewSaved = nil
      return
    end
  end
  -- SetAnchor and SetOffset both clear points and update their cached values
  -- before the client accepts the move. Leave both untouched during lockdown.
  if Busy(region) or (saved[2] and Busy(saved[2])) then
    deferredPreview[region] = true
    return
  end
  deferredPreview[region] = nil
  -- A live placement or a newer edit takes precedence over the old preview.
  if saved.sample and region.relativeTo ~= saved.sample then
    region.flowPreviewSaved = nil
    return
  end
  if saved[1] and saved[2] then region:SetAnchor(saved[1], saved[2], saved[3]) end
  region:SetOffset(saved[4], saved[5])
  region.flowPreviewSaved = nil
end

-- The group's own editor box: its frame is placed by the addon on the frame
-- the preview uses (Private.AnchorFrame, FlowPreviewFrame), and its bounds
-- are set to cover the first unit's preview row, which starts at the group's
-- anchor. Put back when the group no longer previews on a frame.
-- The group's editor rectangle (GetBoundingRect), in the group's units from
-- its anchor point: bottom-left and top-right corners.
local function SetGroupPreviewRect(group, blx, bly, trx, try)
  local entry = Private.regions[group.id]
  local region = entry and entry.region
  if not region then return end
  if region.GetBoundingRect ~= region.flowPreviewBoundsFn then
    region.flowPreviewBoundsSaved = region.GetBoundingRect
  end
  local changed = region.blx ~= blx or region.bly ~= bly or region.trx ~= trx or region.try ~= try
  region.flowPreviewBoundsFn = function(self)
    self.blx, self.bly, self.trx, self.try = blx, bly, trx, try
    return blx, bly, trx, try
  end
  region.GetBoundingRect = region.flowPreviewBoundsFn
  region:GetBoundingRect()
  -- ForeverAuras: the editor's box (MoverSizer) reads the rectangle when the
  -- group is picked, and the arrangement that sets it often runs after that
  -- (next frame, or after a batched pick): a changed rectangle moves the box
  -- of the picked group at once.
  if changed and WeakAuras.RefreshMoverSizer then WeakAuras.RefreshMoverSizer(group.id) end
end

-- Grouped by frame: the rectangle from the row's length and depth.
local function SetGroupPreviewBounds(group, g, length, cross, ox, oy)
  local blx, bly, trx, try
  if g.sign[1] > 0 then blx, trx, try, bly = 0, length, 0, -cross
  elseif g.sign[1] < 0 then blx, trx, try, bly = -length, 0, 0, -cross
  elseif g.sign[2] < 0 then blx, trx, try, bly = 0, cross, 0, -length
  else blx, trx, bly, try = 0, cross, 0, length end
  SetGroupPreviewRect(group, blx + ox, bly + oy, trx + ox, try + oy)
end

function Display.RestoreGroupPreview(group)
  local entry = group and Private.regions[group.id]
  local region = entry and entry.region
  if not region then return end
  if region.flowPreviewBoundsSaved then
    if region.GetBoundingRect == region.flowPreviewBoundsFn then region.GetBoundingRect = region.flowPreviewBoundsSaved end
    region.flowPreviewBoundsSaved, region.flowPreviewBoundsFn = nil, nil
    region.boundingRect = false
    region:GetBoundingRect()
    if WeakAuras.RefreshMoverSizer then WeakAuras.RefreshMoverSizer(group.id) end
  end
end

-- ForeverAuras: the group's editor rectangle around the given frames (the
-- union of their rectangles, cut to `clip` when it is shown), in the group's
-- units from the group's anchored point (its selfPoint: CENTER for most
-- groups, BOTTOMLEFT for groups with a group offset), which is what the
-- editor's box measures from. Restores the plain rectangle when nothing can
-- be measured. Used by the row preview (ArrangeFlowPreviewNow) and the Grid
-- preview (SecretAuraGrid.lua).
function Display.SetGroupPreviewUnion(group, groupRegion, frames, clip)
  local anchorX, anchorY
  if groupRegion then
    local selfPoint = group.selfPoint or "CENTER"
    local ok, l, b, w, h = pcall(groupRegion.GetRect, groupRegion)
    if ok and type(l) == "number" and not issecretvalue(l) and not issecretvalue(b) and not issecretvalue(w) and not issecretvalue(h) then
      anchorX = selfPoint:find("LEFT") and l or selfPoint:find("RIGHT") and l + w or l + w / 2
      anchorY = selfPoint:find("BOTTOM") and b or selfPoint:find("TOP") and b + h or b + h / 2
    end
  end
  local groupScale = groupRegion and groupRegion:GetEffectiveScale()
  if anchorX and type(groupScale) == "number" and groupScale > 0 then
    local minX, minY, maxX, maxY
    local function Extend(frame)
      local ok, l, b, w, h = pcall(frame.GetRect, frame)
      if not ok or type(l) ~= "number" or issecretvalue(l) or issecretvalue(b) or issecretvalue(w) or issecretvalue(h) then return end
      local scale = frame:GetEffectiveScale()
      if type(scale) ~= "number" or issecretvalue(scale) or scale <= 0 then return end
      -- Screen pixels first, the group's units from its anchor at the end.
      local x1, y1 = l * scale, b * scale
      local x2, y2 = (l + w) * scale, (b + h) * scale
      minX, maxX = math.min(minX or x1, x1), math.max(maxX or x2, x2)
      minY, maxY = math.min(minY or y1, y1), math.max(maxY or y2, y2)
    end
    for _, frame in ipairs(frames) do Extend(frame) end
    if clip and clip:IsShown() and minX then
      local ok, l, b, w, h = pcall(clip.GetRect, clip)
      local scale = clip:GetEffectiveScale()
      if ok and type(l) == "number" and not issecretvalue(l) and type(scale) == "number" and scale > 0 then
        minX, maxX = math.max(minX, l * scale), math.min(maxX, (l + w) * scale)
        minY, maxY = math.max(minY, b * scale), math.min(maxY, (b + h) * scale)
      end
    end
    if minX and maxX > minX and maxY > minY then
      local ax, ay = anchorX * groupScale, anchorY * groupScale
      SetGroupPreviewRect(group, (minX - ax) / groupScale, (minY - ay) / groupScale, (maxX - ax) / groupScale, (maxY - ay) / groupScale)
    else
      Display.RestoreGroupPreview(group)
    end
  else
    Display.RestoreGroupPreview(group)
  end
end

function Display.ReleaseNameplatePreview(group)
  local frame = Private.personalRessourceDisplayFrame
  if group and frame and frame.anchorFrame then frame:anchorFrame(group.id, nil) end
end

-- Grouped by frame, the group's Position and Size settings (To Frame's point
-- and offsets) place the first aura on each frame.
local function FramePosition(group)
  return group.anchorPoint or "CENTER", tonumber(group.xOffset) or 0, tonumber(group.yOffset) or 0
end

-- Grouped by frame, the group's Anchor point places the row on the To
-- Frame's point across its growth direction (icon size, known here): top,
-- middle or bottom of a horizontal row; left, middle or right of a vertical
-- one. Along the growth, Centered growth centres it; the others start there.
local function CrossOffset(group, g, cross)
  local selfPoint = group.selfPoint or "CENTER"
  if g.sign[1] ~= 0 then
    if selfPoint:find("TOP") then return 0, 0 end
    if selfPoint:find("BOTTOM") then return 0, cross end
    return 0, cross / 2
  end
  if selfPoint:find("LEFT") then return 0, 0 end
  if selfPoint:find("RIGHT") then return -cross, 0 end
  return -cross / 2, 0
end

local function AlignedPoints(group, g)
  local selfPoint = group.selfPoint or "CENTER"
  local horizontal = g.sign[1] ~= 0
  local cross
  if horizontal then
    cross = selfPoint:find("TOP") and "TOP" or selfPoint:find("BOTTOM") and "BOTTOM" or ""
  else
    cross = selfPoint:find("LEFT") and "LEFT" or selfPoint:find("RIGHT") and "RIGHT" or ""
  end
  local function Align(point)
    if horizontal then return cross .. (point:find("LEFT") and "LEFT" or "RIGHT") end
    return (point:find("TOP") and "TOP" or "BOTTOM") .. cross
  end
  return Align(g.start), Align(g.listEnd), Align(g.far)
end

-- ForeverAuras: the plate's visible bar (WeakAuras.GetUnitNameplate: the
-- nameplate addon's health bar, or the client's unit frame inside the
-- plate), as a Dynamic Group grouped by nameplate uses. The NamePlate frame
-- itself is wider than the bar drawn in it, so a row anchored to its edge
-- sat well clear of the plate.
-- The client's own plates on this client keep their bar in an unnamed frame
-- (no UnitFrame field for the lookup to find), so the first status bar
-- inside the plate is taken as the bar; the plate itself when there is none.
local barOf = setmetatable({}, {__mode = "k"})
local function FirstStatusBar(frame, depth)
  for _, child in ipairs({frame:GetChildren()}) do
    if child:GetObjectType() == "StatusBar" then return child end
    if depth > 1 then
      local found = FirstStatusBar(child, depth - 1)
      if found then return found end
    end
  end
end
local function NameplateAnchor(unit)
  local frame = WeakAuras.GetUnitNameplate and WeakAuras.GetUnitNameplate(unit)
  if frame and frame.IsForbidden and not frame:IsForbidden() then return frame end
  local plate = C_NamePlate.GetNamePlateForUnit(unit)
  if not plate or plate:IsForbidden() then return plate end
  local unitFrame = plate.UnitFrame
  local bar = unitFrame and (unitFrame.healthBar or (unitFrame.HealthBarsContainer and unitFrame.HealthBarsContainer.healthBar))
  if not bar then
    bar = barOf[plate]
    if bar == nil then
      bar = FirstStatusBar(plate, 3) or false
      barOf[plate] = bar
    end
  end
  if bar and bar.IsForbidden and not bar:IsForbidden() then return bar end
  return plate
end
Display.NameplateAnchor = NameplateAnchor

local frameFinder = LibStub("LibGetFrame-1.0", true)
-- ForeverAuras: displays on raid frames that load or unload in one load scan
-- all look for the same buttons, each time through every known frame. Within
-- that scan (BeginFlowLoad, EndFlowLoad) an answer is used again, if the
-- button still has the unit it had then. The options window can keep a scan
-- open over several frames, and another button can be the right one by then.
local scanFrames, scanTokens, scanTime
local function ScanFrame(unit)
  if scanTime ~= GetTime() then scanFrames, scanTokens, scanTime = {}, {}, GetTime() end
  local frame = scanFrames[unit]
  if frame and not frame:IsForbidden() then
    local token = SecureButton_GetUnit(frame)
    if not issecretvalue(token) and token ~= nil and token == scanTokens[unit] then return frame end
  end
  frame = WeakAuras.GetUnitFrame(unit)
  scanFrames[unit] = nil
  if frame and not frame:IsForbidden() then
    local token = SecureButton_GetUnit(frame)
    if not issecretvalue(token) and token ~= nil then scanFrames[unit], scanTokens[unit] = frame, token end
  end
  return frame
end

function Display.ResolveUnitFrame(unit, frames)
  if type(unit) ~= "string" or issecretvalue(unit) then return WeakAuras.GetUnitFrame(unit) end
  if not frames then
    if scanFrames and frameFinder and WeakAuras.GetUnitFrame == frameFinder.GetUnitFrame then return ScanFrame(unit) end
    return WeakAuras.GetUnitFrame(unit)
  end
  local frame = frames[unit]
  if not frame then
    if frameFinder and frameFinder.GetUnitFrameForRoster and WeakAuras.GetUnitFrame == frameFinder.GetUnitFrame then
      frame = frameFinder.GetUnitFrameForRoster(unit, frames)
    else
      frame = WeakAuras.GetUnitFrame(unit)
    end
    -- A provider can reassign a button while a combat-exit group is being placed.
    -- Share the roster candidate list, but resolve the winning button live.
    if not frames.recheckBindings then frames[unit] = frame end
  end
  return frame
end

local function UnitAnchor(mode, unit, frames)
  -- Only a single-child raid repair supplies checkParents. All of its
  -- per-member setup has finished. Reuse a verified set only while we
  -- are reading unchanged positions. Any placement ends this fast path.
  local parents = frames and frames.checkParents
  if parents and mode == "UNITFRAME" then
    local frame = parents[unit]
    if frame and not frame:IsForbidden() then
      if frames.confirmedParents == nil then
        frames.confirmedParents = false
        local first = next(parents)
        if first and next(parents, first) and frameFinder and type(frameFinder.ForeverAurasConfirmRaidParents) == "function"
          and WeakAuras.GetUnitFrame == frameFinder.GetUnitFrame and not RestrictedNow() then
          local ok, matched = pcall(frameFinder.ForeverAurasConfirmRaidParents, parents)
          frames.confirmedParents = ok and not issecretvalue(matched) and matched == true
        end
      end
      if frames.confirmedParents then

        parents[unit] = nil
        return frame
      end
    end
    frames.confirmedParents = false
  end
  local frame = mode == "UNITFRAME" and Display.ResolveUnitFrame(unit, frames) or (mode == "NAMEPLATE" and NameplateAnchor(unit))
  if frame and not frame:IsForbidden() then
    if frames and frames.checkParents and frames.checkParents[unit] == frame then
      frames.checkParents[unit] = nil
    end
    return frame
  end
end

-- While an event refreshes many displays, each group is re-anchored once at
-- the end (EndFlowBatch) instead of once per display.
local batching, batch, gridBatch
function Display.BeginFlowBatch() batching = true end
function Display.EndFlowBatch(frames)
  local groups, grids = batch, gridBatch
  batching, batch, gridBatch = false, nil, nil
  -- (1.3.8) a group noted for some units only is relinked for those; true means every unit
  if groups then
    for group, units in pairs(groups) do Display.RelinkFlowUnits(group, units ~= true and units or nil, frames) end
  end
  if grids then
    for group in pairs(grids) do Display.RefreshGrid(group) end
  end
end

-- ForeverAuras (1.3.8, Dan's combat garbage; the nameplate handlers at
-- 52 KB per plate event): a relink asked for one unit (a plate that came or
-- went, a unit frame that changed) works that unit's row only. The rows are
-- independent per unit (last[unit], lastShadow[unit]), so the result for that
-- unit is the same as a full relink's; the other units' containers are left
-- as they are, instead of every container of every member being re-anchored
-- and a placement table made for each on every plate event. onlyUnits is
-- nil (every unit), one token, or a set of tokens.
local function UnitWanted(onlyUnits, unit)
  if onlyUnits == nil then return true end
  if type(onlyUnits) == "table" then return onlyUnits[unit] == true end
  return onlyUnits == unit
end

-- During a batch, each grid is refreshed once at its end.
function Display.DeferGridRefresh(group)
  if not batching then return false end
  gridBatch = gridBatch or {}
  gridBatch[group] = true
  return true
end

function Display.FlowUnitStart(group)
  return (AlignedPoints(group, GROWTH[GrowthKey(group)]))
end

-- Unit frames can be replaced between roster events. Compare the live anchor,
-- including the effective offsets. A remembered SetPoint can outlive the point.
local function InspectUnitPoint(frame, point, rel, relPoint, x, y)
  local count = frame:GetNumPoints()
  if issecretvalue(count) or type(count) ~= "number" then return false, true end
  if count ~= 1 then return false, count > 1 end
  local p, r, rp, dx, dy = frame:GetPoint(1)
  if issecretvalue(p) or p ~= point then return false, true end
  if issecretvalue(r) or issecretvalue(rp) or issecretvalue(dx) or issecretvalue(dy) then return false end
  return r == rel and rp == relPoint and dx == x and dy == y
end

local function RemoveOtherUnitPoints(frame, wanted)
  local count = frame:GetNumPoints()
  if issecretvalue(count) or type(count) ~= "number" then return false end
  if count <= 1 then return true end
  local complete = true
  for i = count, 1, -1 do
    local point = frame:GetPoint(i)
    if issecretvalue(point) or type(point) ~= "string" then complete = false
    elseif point ~= wanted then frame:ClearPoint(point) end
  end
  return complete
end

local function RetryUnitGroup(group, frames)
  if RestrictedNow() then afterCombat[group] = true end
  if frames and frames.deferUnitRows then frames.retryUnitRow = true end
end

local function PlaceFlowUnitPoint(group, frames, frame, point, rel, relPoint, x, y)
  if group.blizzardFlowFrames == "NAMEPLATE" then
    -- These callers clear their plate anchors first. A previous point
    -- cannot stand in for the write, even on a recycled plate token.
    frame.faPlace = nil
    local ok = not Busy(frame) and pcall(frame.SetPoint, frame, point, rel, relPoint, x, y)
    if not ok then RetryUnitGroup(group, frames) end
    return ok
  end
  if not rel then
    if frames and frames.checkParents then frames.confirmedParents = false end
    if not pcall(frame.ClearAllPoints, frame) then RetryUnitGroup(group, frames) end
    return false
  end
  local readable, same, extra = pcall(InspectUnitPoint, frame, point, rel, relPoint, x, y)
  if readable and same then return true end
  if frames and frames.checkParents then frames.confirmedParents = false end
  -- SetPoint replaces a point of the same name. If the client refuses a new
  -- anchor, keep the old one. Remove any other corners only after success.
  if not pcall(frame.SetPoint, frame, point, rel, relPoint, x, y) then
    RetryUnitGroup(group, frames)
    return false
  end
  if not readable or extra then
    local ok, complete = pcall(RemoveOtherUnitPoints, frame, point)
    if not ok or not complete then RetryUnitGroup(group, frames) end
  end
  return true
end

function Display.RelinkFlowUnits(group, onlyUnits, frames)
  local mode = group and group.blizzardFlowFrames
  if mode ~= "UNITFRAME" and mode ~= "NAMEPLATE" then return end
  if batching then
    -- (1.3.8) the batch keeps the union of the units asked for; a request for every unit wins
    batch = batch or {}
    local noted = batch[group]
    if onlyUnits == nil or noted == true then batch[group] = true
    else
      if type(noted) ~= "table" then noted = {}; batch[group] = noted end
      if type(onlyUnits) == "table" then for unit in pairs(onlyUnits) do noted[unit] = true end else noted[onlyUnits] = true end
    end

    return
  end
  -- (1.4.0-dev.17, Astra's live review, item B) counted for /fa phitch, per group when capturing


  local g = GROWTH[GrowthKey(group)]
  local unitFrames = mode == "UNITFRAME"
  -- The group's own Position and Size settings, relative to each frame.
  local point, frameX, frameY = FramePosition(group)
  local start, listEnd, far = AlignedPoints(group, g)
  local spacing = tonumber(group.blizzardFlowSpacing) or 2
  local halfSpacing = math.floor(spacing / 2)
  -- Centred: per unit, the shadows run backwards from the frame point first.
  local lastShadow = {}
  local sh = g.shadow
  local shStart, shEnd
  if sh then shStart, shEnd = AlignedPoints(group, sh) end
  if sh then
    for _, childID in ipairs(group.controlledChildren or {}) do
      local entry = Private.regions[childID]
      local native = entry and entry.region and entry.region.blizzardAuraDisplay
      if native and native.active then
        for _, instance in ipairs(native.instances) do
          local unit = instance.visible and instance.boundUnit
          if unit and not UnitWanted(onlyUnits, unit) then unit = nil end   -- (1.3.8) another unit's row
          local shadow = unit and instance.flowShadowActive and instance.flowShadow
          if shadow and not Busy(shadow) then
            if not unitFrames then shadow:ClearAllPoints() end
            local linked = lastShadow[unit] and PlaceFlowUnitPoint(group, frames, shadow, shStart, lastShadow[unit], shEnd, sh.pixel[1], sh.pixel[2])
            if not linked then
              local frame = UnitAnchor(mode, unit, frames)
              if unitFrames or (frame and lastShadow[unit]) then PlaceFlowUnitPoint(group, frames, shadow, shStart, frame, point, frameX, frameY)
              elseif frame then shadow:SetPoint(shStart, frame, point, frameX, frameY) end
            end
            lastShadow[unit] = shadow
          end
        end
      end
    end
  end
  local last = {}
  for _, childID in ipairs(group.controlledChildren or {}) do
    local entry = Private.regions[childID]
    local native = entry and entry.region and entry.region.blizzardAuraDisplay
    if native and native.active then
      local missingOnly = Display.ShowOn(Display.GetTrigger(native.data) or {}) == "showOnMissing"
      local width, height = Display.Dimensions(native.data)
      local along = g.sign[1] ~= 0
      local spacing = Display.FlowSpacing(group, entry.region, along and width or height)
      halfSpacing = Display.FlowHalf(entry.region, spacing)
      -- The display's own X/Y Offset moves its part of each unit's row only
      -- (OwnOffset): the next display's anchor takes it back off.
      local ox, oy = OwnOffset(native.data)
      -- ForeverAuras: on unit frames the container hangs under the frame and
      -- takes its scale (RefreshUnits, anchorFrameParent), while the offsets
      -- of the frame-point start below are in the display's own units, as
      -- the preview applies them to a frame under the display
      -- (ArrangeFlowPreview). On a group scaled 1.2 over frames at 1.0, a
      -- 6.67-unit centring step is 8 pixels on the display and 6.67 on the
      -- frame, and a Missing icon sat a pixel right and up of its preview.
      -- That start's offsets are converted to the container's units. Its own
      -- scale may be secret; then the parent RefreshUnits gave it decides: the
      -- unit frame on unit frames, the display otherwise (nameplates). Only
      -- the frame-point start is converted (Astra's dev.1 review): the chained
      -- and centred placements mix a container's one-pixel edge correction
      -- (g.pixel, sh.pixel) into their offsets, which is not in display units.
      local regionPx = PixelsPerUnit(entry.region)
      local centeredBack
      local function ContainerUnits(container, frame, x, y)
        local to = PixelsPerUnit(container)
        if not to then to = (mode == "UNITFRAME" and native.data.anchorFrameParent ~= false and PixelsPerUnit(frame)) or regionPx end
        if regionPx and to and regionPx ~= to then return x * regionPx / to, y * regionPx / to end
        return x, y
      end
      for _, instance in ipairs(native.instances) do
        local unit = instance.visible and instance.boundUnit
        if unit and UnitWanted(onlyUnits, unit) and not Busy(instance.container) then
          local container = instance.container
          if not unitFrames then container:ClearAllPoints() end
          local previous = last[unit]
          local linked = previous and PlaceFlowUnitPoint(group, frames, container, start, previous[1], previous[2], previous[3] + ox, previous[4] + oy)
          if not linked and lastShadow[unit] then
            -- Centred: start where the shadows end, half a spacing on.
            linked = PlaceFlowUnitPoint(group, frames, container, start, lastShadow[unit], shEnd,
              sh.pixel[1] + g.sign[1] * halfSpacing + ox, sh.pixel[2] + g.sign[2] * halfSpacing + oy)
          end
          if not linked then
            local frame = UnitAnchor(mode, unit, frames)
            if frame then
              -- Centred without a list shadow on this unit (Show On: Missing,
              -- or a gated list): nothing ran backwards from the frame point,
              -- so the row would start there and sit half a display to the
              -- side. Start half a step back instead: half the display's
              -- step less half a spacing, each a whole number of pixels, the
              -- sum the options preview uses (ArrangeFlowPreview, Offset), so
              -- the live row lands on the preview's pixel.
              local back = 0
              if sh then
                -- The leading half-step uses the display's scale, common to
                -- its entire row. Keep the per-frame scale conversion below.
                if not centeredBack or not regionPx then
                  centeredBack = Display.FlowHalf(entry.region, (along and width or height) + spacing)
                    - Display.FlowHalf(entry.region, Display.FlowSpacing(group, entry.region, 0))
                end
                back = centeredBack
              end
              local x, y = ContainerUnits(container, frame, frameX - g.sign[1] * back + ox, frameY - g.sign[2] * back + oy)
              if unitFrames or previous or lastShadow[unit] then
                -- A failed plate link may also have its fallback refused.
                PlaceFlowUnitPoint(group, frames, container, start, frame, point, x, y)
              else
                container:SetPoint(start, frame, point, x, y)
              end
            elseif unitFrames then
              PlaceFlowUnitPoint(group, frames, container)
            end
          end
          local tail, endPoint = container, listEnd
          local dx, dy = g.pixel[1] - ox, g.pixel[2] - oy
          local missing = instance.single and instance.single.missing
          local slot = missing and missing.active and missing.slot
          if slot then
            local size = (along and width or height) + spacing
            tail = slot
            dx, dy = g.sign[1] * spacing - ox, g.sign[2] * spacing - oy
            local presence = missingOnly and missing.presenceActive and missing.presence
            if presence and (not unitFrames or not Busy(presence)) then
              if not unitFrames then presence:ClearAllPoints() end
              if PlaceFlowUnitPoint(group, frames, presence, far, slot, start, g.sign[1] * (size + 1), g.sign[2] * (size + 1)) then
                tail, endPoint, dx, dy = presence, start, -ox, -oy
              end
            end
          end
          if previous then
            previous[1], previous[2], previous[3], previous[4] = tail, endPoint, dx, dy
          else
            last[unit] = {tail, endPoint, dx, dy}
          end
        end
      end
    end
  end
end

-- Options preview: the samples are plain frames of known size, so they are
-- simply lined up in the group's order, on a nameplate or unit frame when the
-- group is grouped by frame (the first display's preview unit), else starting
-- at the first display.
-- The units a display previews on, grouped by unit frame: those of its unit
-- setting that exist and have a frame (Smart Group: you and your party),
-- like a Dynamic Group's preview clones. {false} otherwise: one row.
local MAX_PREVIEW_UNITS = 5
function Display.FlowPreviewUnits(data)
  if Display.FlowFrameMode(data) ~= "UNITFRAME" then return {false} end
  local units = {}
  for _, unit in ipairs(Display.UnitTokens(Display.GetTrigger(data) or {})) do
    if UnitExists(unit) and WeakAuras.GetUnitFrame(unit) then
      units[#units + 1] = unit
      if #units >= MAX_PREVIEW_UNITS then break end
    end
  end
  if #units == 0 then units[1] = "player" end
  return units
end

-- The frame a unit's preview row sits on: the editor's nameplate stand-in, or
-- the unit's frame.
local function PreviewFrame(group, unit)
  local frame
  if group.blizzardFlowFrames == "NAMEPLATE" then
    frame = NameplatePreview(group)
  elseif unit then
    frame = WeakAuras.GetUnitFrame(unit)
  end
  if frame and not frame:IsForbidden() then return frame end
end

-- The frame the group itself is anchored to in the editor, so its box and
-- Position and Size settings work on the frame, as for a Dynamic Group grouped
-- by frame. nil when the group is not grouped by frame or the options are closed.
function Display.FlowPreviewFrame(group)
  local mode = group and group.blizzardFlow and group.blizzardFlowFrames
  if (mode ~= "UNITFRAME" and mode ~= "NAMEPLATE") or not WeakAuras.IsOptionsOpen() then return end
  local unit
  for _, childID in ipairs(group.controlledChildren or {}) do
    local child = WeakAuras.GetData(childID)
    if child and Display.Enabled(child) then
      unit = Display.FlowPreviewUnits(child)[1]
      break
    end
  end
  return PreviewFrame(group, unit or "player")
end

-- ForeverAuras: a gated member of a row (a Remaining Time, Total Duration or
-- Stack Count filter) takes its row space from a measurement text inside a
-- locked aura slot. A member anchored after it hangs from that text, and the
-- client then treats the member's whole container as locked in combat: a
-- button the client adds to it then (a buff list growing, or the client's
-- own refresh making new buttons) cannot be built, an empty slot until the
-- fight ends (probed in game, 1.2.0-rc.28: the member after the Remaining
-- Time icon had an unreadable container in combat, the same member placed
-- before it did not).
function Display.FlowGated(data)
  if not data or not Display.Enabled(data) then return false end
  local trigger = Display.GetTrigger(data)
  if not trigger then return false end
  if Display.UsesGate(data) then return true end
  return Display.RemainingRange ~= nil and Display.RemainingRange(trigger) ~= nil
end

-- The order a row chains its members in: the group's order, with the gated
-- members moved to the end (keeping their order among themselves), so no
-- other member hangs from a locked measurement. Decided from the settings,
-- so the live row and the editor preview agree; only for the rows the
-- problem is known for: a Centered row's start hangs from every member's
-- shadow (the whole row would move), and Grid and Group by Frame rows are
-- laid out differently. Those keep the group's order.
function Display.FlowOrder(group)
  local ids = group and group.controlledChildren or {}
  if not group or Display.FlowGrid(group) or group.blizzardFlowFrames ~= nil then return ids end
  -- Supported independent-carrier rows preserve the configured member order.
  -- Other rows retain the ordinary filtered-last ordering below.
  if Display.FlowIndependentGroup and Display.FlowIndependentGroup(group) then return ids end
  if (GROWTH[group.blizzardFlowGrowth] or GROWTH.RIGHT).shadow then return ids end
  local order, gated = {}, nil
  for _, childID in ipairs(ids) do
    if Display.FlowGated(WeakAuras.GetData(childID)) then
      gated = gated or {}
      gated[#gated + 1] = childID
    else
      order[#order + 1] = childID
    end
  end
  if not gated then return ids end
  for _, childID in ipairs(gated) do order[#order + 1] = childID end
  return order
end

-- In a directional row, a second filtered member can still hang from the
-- first one's measurement. Centered growth alone does not warrant a badge.
function Display.FlowAfterGateProblem(data)
  local group = Display.FlowGroup(data)
  if not group or Display.FlowGrid(group) or group.blizzardFlowFrames ~= nil then return end
  if (GROWTH[group.blizzardFlowGrowth] or GROWTH.RIGHT).shadow or not Display.FlowGated(data) then return end
  -- ForeverAuras (cell chain): a chained list hangs from no measurement.
  if Display.FlowChain and Display.FlowChain(data) then return end
  for _, childID in ipairs(group.controlledChildren or {}) do
    if childID == data.id then return end
    if Display.FlowGated(WeakAuras.GetData(childID)) then
      return L["Another aura in this row also uses a time or stack filter. This aura may appear blank or in the wrong place during combat.\n\nMove it to a separate row or group."]
    end
  end
end

function Display.FlowNormalProblem(data)
  local group = Display.FlowGroup(data)
  if not group or Display.Enabled(data) or Display.FlowNormal(data) then return end
  for _, entry in ipairs(data.triggers or {}) do
    if type(entry) == "table" and type(entry.trigger) == "table" and entry.trigger.type == "secretAura" then return end
  end
  if data.regionType == "group" or data.regionType == "dynamicgroup" then
    return L["Groups inside a Modern Aura Group keep their own position."]
  end
  if group.blizzardFlowFrames ~= nil or Display.FlowGrid(group) then
    return L["With Grid or Group by Frame, only Aura (Modern) displays line up. This display keeps its own position."]
  end
  return L["Anchored to a unit frame, nameplate, the mouse or a custom anchor, this display keeps its own position."]
end

local function NormalSize(region, data)
  local width, height = region.width, region.height
  if type(width) ~= "number" or issecretvalue(width) then width = tonumber(data.width) or 1 end
  if type(height) ~= "number" or issecretvalue(height) then height = tonumber(data.height) or 1 end
  return width * math.abs(region.scalex or 1), height * math.abs(region.scaley or 1)
end

-- Options preview: the samples are plain frames of known size, so they are
-- lined up in the group's order: per unit on its frame (or on the nameplate
-- stand-in) when grouped by frame, else starting at the first display.
local PlaceNormalRegion
local previewOrigins = {}
local ArrangeFlowPreviewNow
function Display.ArrangeFlowPreview(group)
  if not group then return end
  -- During a load scan or the editor's batched pick of a large group the
  -- arrangement waits for Display.EndFlowLoad, like the rechain: every
  -- display's refresh arranged the whole pack's samples again, which grew
  -- with the square of the pack's size over the pick (issue #136).
  if loadScan > 0 then queued[group] = true; return end
  -- Timed here, so every caller is counted (/fa pprint).
  Private.StartProfileSystem("aura (modern) - group layout: preview")
  ArrangeFlowPreviewNow(group)
  Private.StopProfileSystem("aura (modern) - group layout: preview")
end
function ArrangeFlowPreviewNow(group)
  if Display.FlowGrid(group) then
    -- A group edit can change the layout without restyling the samples.
    for _, id in ipairs(group.controlledChildren or {}) do
      local entry = Private.regions[id]
      local region = entry and entry.region
      if region and region.secretAuraSamplesActive then
        for _, sample in ipairs(region.secretAuraSamples or {}) do
          if sample.button.faRowLabels then Display.PreviewRowLabels(sample) end
        end
      end
    end
    Display.ReleaseNameplatePreview(group)
    -- ForeverAuras: a row's editor rectangle does not carry over to a Grid;
    -- the Grid preview sets its own (ArrangeGridPreview) or restores it.
    if not Display.ArrangeGridPreview(group) then Display.RestoreGroupPreview(group) end
    return
  end
  local mode = group.blizzardFlowFrames
  local framed = mode == "UNITFRAME" or mode == "NAMEPLATE"
  if mode ~= "NAMEPLATE" then Display.ReleaseNameplatePreview(group) end
  local g = GROWTH[GrowthKey(group)]
  local spacing = tonumber(group.blizzardFlowSpacing) or 2
  local along = g.sign[1] ~= 0
  -- The gap after a display of a size, in whole pixels as the live row has it
  -- (Display.FlowSpacing), so the preview is spaced like the live row.
  local groupEntry = Private.regions[group.id]
  local function Spaced(size) return Display.FlowSpacing(group, groupEntry and groupEntry.region, size) end
  local point, frameX, frameY = FramePosition(group)
  -- ForeverAuras: group-owned row (FlowGroupOwned): the samples and ordinary
  -- displays are lined up from the group's anchor in the group's order, each
  -- member's own offset on that member only, as the live chain places them.
  local owned = not framed and Display.FlowGroupOwned(group)
  local originFrame, originPoint
  if owned then originFrame, originPoint = RowOrigin(group) end
  if owned and not originFrame then owned = false end
  for _, childID in ipairs(group.controlledChildren or {}) do
    local entry = Private.regions[childID]
    local region = entry and entry.region
    local normal = region and region.flowNormal
    if normal and normal.active and normal.stand then PlaceNormalRegion(region, normal) end
  end
  local function Key(sample) return framed and mode == "UNITFRAME" and sample.previewUnit or "" end
  -- Each row's length and depth, known here; centred rows start half back.
  local length, cross, firstKey, sampleStep, iconStep, anyStep = {}, {}, nil, nil, nil, nil
  -- The row's cross size as the live chain takes it (RowStep: the first
  -- Modern display's, else the first copied icon's, else the first display's).
  local sampleCross, iconCross, anyCross
  local mixedSampleSteps, shifted = false, false
  local leadSteps = {}
  -- The last display's spacing is not part of the row; the row's lengths
  -- were summed with the pixel gaps, so the gap taken off is the same kind.
  local lastSpacing = {}
  -- Centred: the live row's shadows run back half a step per display, each
  -- half a whole number of pixels (Display.FlowHalf); summed here the same way.
  local halves = {}
  local groupRegionForHalf = Private.regions[group.id] and Private.regions[group.id].region
  local function Half(step) return Display.FlowHalf(groupRegionForHalf, step) end
  -- ForeverAuras: the row's order (Display.FlowOrder: gated members last), as
  -- the live row chains them. The first sample's step is the Limit's step, so
  -- this loop runs in that order too (rc.31 review: the preview cut at the
  -- gated first display's size, the live row at its first chained display's).
  local rowOrder = Display.FlowOrder(group)
  -- The old row layout starts at the group's first member's own frame, and
  -- measures own offsets from that member's, even when the row's order moved
  -- it behind the others (RechainFlow, rowFlow): that member's region here.
  -- Only when the two orders differ in their first such member (rc.33
  -- review: with a leading ordinary display first in both, the Modern
  -- display after it was taken for a moved reference).
  local referenceRegion, startedAtReference
  if not framed and not owned and not g.shadow then
    local function FirstInRow(ids)
      for _, childID in ipairs(ids) do
        local entry = Private.regions[childID]
        local region = entry and entry.region
        if region and region:IsShown() and (region.secretAuraSamplesActive
          or (region.flowNormal and region.flowNormal.active and region.flowNormal.stand)) then
          return region
        end
      end
    end
    local firstInGroup = FirstInRow(group.controlledChildren or {})
    if firstInGroup and firstInGroup.secretAuraSamplesActive and firstInGroup ~= FirstInRow(rowOrder) then
      referenceRegion = firstInGroup
      -- Its box may still sit on its sample from the last arrangement; the
      -- row starts at the box's own anchor, so that is put back first.
      Display.RestorePreviewRegion(referenceRegion)
    end
  end
  for _, childID in ipairs(rowOrder) do
    local entry = Private.regions[childID]
    local region = entry and entry.region
    if region and region.secretAuraSamplesActive and region:IsShown() then
      local native = region.blizzardAuraDisplay
      local x = OwnOffset(native and native.data)
      if x ~= 0 then shifted = true end
      for _, sample in ipairs(region.secretAuraSamples or {}) do
        local button = sample.button
        if button:IsShown() then
          local key = Key(sample)
          firstKey = firstKey or key
          local width, height = button:GetWidth() or 0, button:GetHeight() or 0
          local size = along and width or height
          local gap = Spaced(size)
          local step = size + gap
          sampleStep = sampleStep or step
          if math.abs(step - sampleStep) > 0.000001 then mixedSampleSteps = true end
          sampleCross = sampleCross or (along and height or width)
          length[key] = (length[key] or 0) + step
          lastSpacing[key] = gap
          halves[key] = (halves[key] or 0) + Half(step)
          cross[key] = math.max(cross[key] or 0, along and height or width)
        end
      end
    elseif region and region.flowNormal and region.flowNormal.active and region:IsShown()
      and (not g.shadow or region.flowNormal.stand) then
      local width, height = NormalSize(region, region.flowNormal.data)
      local step = (along and width or height) + Spaced(along and width or height)
      anyStep = anyStep or step
      anyCross = anyCross or (along and height or width)
      if region.flowNormal.stand and region.flowNormal.data.regionType == "icon" then
        iconStep = iconStep or step
        iconCross = iconCross or (along and height or width)
      end
      if not region.flowNormal.stand then leadSteps[#leadSteps + 1] = step end
      length[""] = (length[""] or 0) + (along and width or height) + Spaced(along and width or height)
      lastSpacing[""] = Spaced(along and width or height)
      halves[""] = (halves[""] or 0) + Half(step)
      cross[""] = math.max(cross[""] or 0, along and height or width)
    end
  end
  local limit = not framed and group.blizzardFlowUseLimit and math.max(1, math.floor(tonumber(group.blizzardFlowLimit) or 5))
  local firstStep = sampleStep or iconStep or anyStep
  -- Only uniform, unshifted horizontal samples have a known slot boundary.
  -- Keep the real clip unchanged, including for mixed layouts and live rows.
  local labelClip = along and not shifted and not mixedSampleSteps and not anyStep
    and spacing >= 0 and limit and Display.PreviewClipFrame(group)
  if labelClip and not labelClip:IsShown() then labelClip = nil end
  -- ForeverAuras: a group-owned row's place across the row (RechainFlow,
  -- CrossOffset): added to the first member's offset and to the cut.
  local ownedCrossX, ownedCrossY = 0, 0
  if owned then ownedCrossX, ownedCrossY = CrossOffset(group, g, sampleCross or iconCross or anyCross or 0) end
  local rowStart
  -- How far back the row starts: the shadows' halves less half a spacing (the
  -- last display's gap is not part of the row; the live row steps forward by
  -- that half, RechainFlow), no further than half the limit's window, exactly
  -- as the live row is placed (see the shadow chain and CapRowStart), so the
  -- preview sits on the same pixel. Added instead, the preview sat a whole
  -- spacing behind the live row and the row jumped when the options closed.
  local function Offset(key)
    if not g.shadow then return 0, 0 end
    local half = (halves[key] or 0) - Half(Display.FlowSpacing(group, groupRegionForHalf, 0))
    if limit and firstStep then
      local window = (limit * firstStep - (lastSpacing[key] or spacing)) / 2
      local px = PixelsPerUnit(groupRegionForHalf)
      -- Half a pixel comes out a hair under it in floating point (109.49999
      -- for 109.5); the small addition rounds it up like the live cap.
      if px then
        window = math.floor(window * px + 0.5 + 0.001) / px
        if not owned and not framed and not anyStep and not mixedSampleSteps then
          -- The group and a selected child can fill the same window. Round
          -- the visible span once so clipped samples cannot shift its centre.
          local span = (length[key] or 0) - (lastSpacing[key] or spacing)
          half = math.floor(span * px / 2 + 0.5 + 0.001) / px
        end
      end
      half = math.min(half, window)
    end
    half = math.max(0, half)
    return -g.sign[1] * half, -g.sign[2] * half
  end
  local previous = {}
  -- ForeverAuras: every frame the arrangement placed (samples, stands and
  -- ordinary displays in the row), for the group's editor rectangle below.
  local placed = {}
  -- The previous sample's own display offset per row key, taken back off (OwnOffset).
  local previousOwn = {}
  -- The first display's own offset per row key, off a frame (see PlaceSamples).
  local firstOwn = {}
  local onFrame = false
  -- A centred row starts half its length back, which can fall between two
  -- pixels; nothing here is secret, so the start is put on a whole pixel.
  local function WholePixel(object, frame, anchor, ox, oy)
    local factor = PixelUtil and PixelUtil.GetPixelToUIUnitFactor and PixelUtil.GetPixelToUIUnitFactor()
    if not factor or factor <= 0 or not object.GetEffectiveScale then return ox, oy end
    local ok, left, bottom, width, height = pcall(frame.GetRect, frame)
    if not ok or type(left) ~= "number" or issecretvalue(left) or issecretvalue(bottom)
      or issecretvalue(width) or issecretvalue(height) then return ox, oy end
    local frameScale, objectScale = frame:GetEffectiveScale(), object:GetEffectiveScale()
    local x = anchor:find("LEFT") and left or anchor:find("RIGHT") and left + width or left + width / 2
    local y = anchor:find("TOP") and bottom + height or anchor:find("BOTTOM") and bottom or bottom + height / 2
    local function Round(position, offset)
      local pixels = (position * frameScale + offset * objectScale) / factor
      return offset + (math.floor(pixels + 0.5) - pixels) * factor / objectScale
    end
    return Round(x, ox), Round(y, oy)
  end
  -- Where the first display's box is, so its sample can start there while the
  -- box itself moves onto the sample.
  local function Origin(region)
    local origin = previewOrigins[group.id] or CreateFrame("Frame", nil, UIParent)
    previewOrigins[group.id] = origin
    origin:ClearAllPoints()
    if region.anchorPoint and region.relativeTo then
      origin:SetPoint(region.anchorPoint, region.relativeTo, region.relativePoint,
        region.GetXOffset and region:GetXOffset() or 0, region.GetYOffset and region:GetYOffset() or 0)
    else
      origin:SetPoint("CENTER", region, "CENTER")
    end
    local width, height = region:GetWidth(), region:GetHeight()
    if issecretvalue(width) or issecretvalue(height) then width, height = region.width or 1, region.height or 1 end
    -- The origin lives under UIParent, so it takes the display's scale (a
    -- scaled group) to be the display's size: sized in UIParent units it was
    -- smaller, and its corners, where the row starts, sat inside the display.
    local scale, parentScale = region:GetEffectiveScale(), UIParent:GetEffectiveScale()
    if type(scale) == "number" and type(parentScale) == "number" and not issecretvalue(scale)
      and not issecretvalue(parentScale) and parentScale > 0 then
      origin:SetScale(scale / parentScale)
    else
      origin:SetScale(1)
    end
    origin:SetSize(width, height)
    return origin
  end
  local function PlaceNormal(region)
    local normal = region.flowNormal
    local inRow = not g.shadow or normal.stand ~= nil
    -- Group-owned row: the display's own offset moves it alone, so it is put
    -- on and remembered for the next member to take back off.
    local ownX, ownY = 0, 0
    if owned then ownX, ownY = OwnOffset(normal.data) end
    if inRow and previous[""] then
      region:SetAnchor(g.start, previous[""], g.far)
      local gap = Spaced(along and previous[""]:GetWidth() or previous[""]:GetHeight())
      -- A preceding Modern sample's own offset is taken back off (OwnOffset),
      -- as the live row does; an ordinary display carries none itself.
      local back = previousOwn[""] or {0, 0}
      region:SetOffset(g.sign[1] * gap + ownX - back[1], g.sign[2] * gap + ownY - back[2])
      previousOwn[""] = owned and {ownX, ownY} or nil
    elseif inRow and owned then
      -- First member: on the group's anchor.
      local ox, oy = Offset("")
      ox, oy = WholePixel(region, originFrame, originPoint, ox + ownedCrossX, oy + ownedCrossY)
      region:SetAnchor(g.start, originFrame, originPoint)
      region:SetOffset(ox + ownX, oy + ownY)
      previousOwn[""] = {ownX, ownY}
    elseif inRow and g.shadow then
      local ox, oy = Offset("")
      ox, oy = WholePixel(region, normal.home, g.centerPoint, ox, oy)
      region:SetAnchor(g.start, normal.home, g.centerPoint)
      region:SetOffset(ox, oy)
    elseif inRow and normal.stand and referenceRegion and not previous[""] then
      -- ForeverAuras: a copied ordinary display starting the row when the
      -- group's first member (a gated Modern display) moved behind it: at
      -- that member's own anchor, as the live row starts (rowFlow). An
      -- ordinary display that leads the row starts at its own place, as live.
      startedAtReference = Origin(referenceRegion)
      region:SetAnchor(g.start, startedAtReference, g.start)
      region:SetOffset(0, 0)
    else
      region:SetAnchor(g.start, normal.home, g.start)
      region:SetOffset(0, 0)
    end
    if inRow then placed[#placed + 1] = region end
    if inRow and not previous[""] then
      rowStart = region
      -- An ordinary first display's offset is the row's first offset too
      -- (FlowOwnOffset), so a Modern sample after it adds the difference only.
      -- ForeverAuras: with a reference display, the offsets are measured
      -- from that display's (RowOffset), whichever display starts the row.
      local reference = normal.stand and referenceRegion and referenceRegion.blizzardAuraDisplay
      firstOwn[""] = {OwnOffset(reference and reference.data or normal.data)}
    end
    if inRow then previous[""] = region end
  end
  local function PlaceSamples(region)
    if not framed then Display.RestorePreviewRegion(region) end
    local moved = false
    local native = region.blizzardAuraDisplay
    local ownX, ownY = OwnOffset(native and native.data)
    for _, sample in ipairs(region.secretAuraSamples or {}) do
      local button = sample.button
      if button:IsShown() then
        -- The editor's stand-in can be clipped normally. Give it its
        -- own window so the live bar's padded surface never inherits it.
        if (button.faZeroBarSample or button.faBarPreviewWindow) and not InCombatLockdown() then
          local clip = button.faZeroBarSample and limit and Display.PreviewClipFrame(group)
          local window = button.faBarPreviewWindow
          if clip and clip:IsShown() then
            if not window then
              window = CreateFrame("Frame", nil, region)
              window:EnableMouse(false)
              button:SetParent(window)
              button.faBarPreviewWindow = window
            end
            window:ClearAllPoints()
            window:SetAllPoints(clip)
            window:SetClipsChildren(true)
          elseif window then
            window:SetClipsChildren(false)
            window:ClearAllPoints()
            window:SetAllPoints(region)
          end
        end
        local key = Key(sample)
        local frame = framed and PreviewFrame(group, sample.previewUnit or nil)
        local ox, oy = Offset(key)
        -- Off a frame, offsets are relative to the first display's, as in the
        -- live row (RowOffset): its place already carries its own offset, so
        -- it adds none, and a later display moves by the difference from the
        -- first's offset only, not by its whole offset again. The same
        -- relative offset is what the next display (a Modern sample or an
        -- ordinary display, PlaceNormal) takes back off.
        local addX, addY = ownX, ownY
        if not framed and not owned then
          if not previous[key] then
            -- ForeverAuras: measured from the reference display's offset when
            -- another display starts the row (see referenceRegion).
            local reference = referenceRegion and referenceRegion.blizzardAuraDisplay
            firstOwn[key] = {OwnOffset(reference and reference.data or native and native.data)}
          end
          local first = firstOwn[key] or {0, 0}
          addX, addY = ownX - first[1], ownY - first[2]
        end
        ox, oy = ox + addX, oy + addY
        -- The group's anchor point only places the row on a frame; on the
        -- screen the row sits on the first display's box, as the live auras do.
        local start, far = g.start, g.far
        if framed then
          local alignedStart, _, alignedFar = AlignedPoints(group, g)
          start, far = alignedStart, alignedFar
        end
        button:ClearAllPoints()
        if previous[key] then
          local gap = Spaced(along and previous[key]:GetWidth() or previous[key]:GetHeight())
          local back = previousOwn[key] or {0, 0}
          button:SetPoint(start, previous[key], far, g.sign[1] * gap + addX - back[1], g.sign[2] * gap + addY - back[2])
        elseif owned then
          -- Group-owned row: the first sample sits on the group's anchor, a
          -- centred row half its length back from it.
          ox, oy = WholePixel(button, originFrame, originPoint, ox + ownedCrossX, oy + ownedCrossY)
          button:SetPoint(g.start, originFrame, originPoint, ox, oy)
        elseif frame then
          button:SetPoint(start, frame, point, frameX + ox, frameY + oy)
        elseif g.shadow then
          -- Group by Frame with no frame found for this sample: the display's
          -- box may still sit on a sample from the last arrangement, and the
          -- origin follows the box, so anchoring the sample to it would be a
          -- cycle ("Cannot anchor to a region dependent on it"). Put the box
          -- back on its own anchor first; it is not moved again below.
          if framed then Display.RestorePreviewRegion(region) end
          local origin = Origin(region)
          ox, oy = WholePixel(button, origin, g.centerPoint, ox, oy)
          button:SetPoint(g.start, origin, g.centerPoint, ox, oy)
        else
          -- As above.
          if framed then Display.RestorePreviewRegion(region) end
          -- ForeverAuras: at the reference display's own anchor when another
          -- display starts the row (see referenceRegion), as the live row.
          -- Its own offset's difference from the reference display's is
          -- applied (addX/addY, in ox/oy), as the live row applies it to its
          -- first chained display.
          -- Only then: off a frame the own offset is already in the box's
          -- place (rc.33 review: it was added twice).
          if referenceRegion then
            startedAtReference = Origin(referenceRegion)
            button:SetPoint(g.start, startedAtReference, g.start, ox, oy)
          else
            button:SetPoint(g.start, Origin(region), g.start)
          end
        end
        -- The display's own box follows its first icon.
        if (frame or not framed) and not moved then
          MovePreviewRegion(region, button)
          moved = true
        end
        onFrame = onFrame or frame ~= nil and frame ~= false
        placed[#placed + 1] = button
        if labelClip or button.faRowLabels then
          Display.PreviewRowLabels(sample, groupRegionForHalf, #placed,
            labelClip and region:GetParent() == labelClip and limit, native and native.data)
        end
        if not framed and not previous[key] then rowStart = button end
        previous[key] = button
        previousOwn[key] = {addX, addY}
      end
    end
    if not moved then Display.RestorePreviewRegion(region) end
  end
  -- Ordinary displays that are not copied lead the row (in both row modes:
  -- they cannot hang from a secret-length container), then samples and
  -- stands in the row's order (Display.FlowOrder, as the live row chains
  -- them: gated members last).
  for _, childID in ipairs(rowOrder) do
    local entry = Private.regions[childID]
    local region = entry and entry.region
    if region and not region.secretAuraSamplesActive and region.flowNormal and region.flowNormal.active
      and not region.flowNormal.stand and region:IsShown() then
      PlaceNormal(region)
    end
  end
  for _, childID in ipairs(rowOrder) do
    local entry = Private.regions[childID]
    local region = entry and entry.region
    if region and region.secretAuraSamplesActive and region:IsShown() then
      PlaceSamples(region)
    elseif region and region.flowNormal and region.flowNormal.active and region.flowNormal.stand and region:IsShown() then
      PlaceNormal(region)
    end
  end
  -- Group-owned row: the cut starts at the group's anchor (a centred row
  -- half the limit's window back, like the live cap), not at the first
  -- sample, whose own offset moves the sample alone (see UpdateFlowClip).
  local clipOrigin
  if owned and rowStart and limit then
    local ox, oy = 0, 0
    if g.shadow and firstStep then
      local window = (limit * firstStep - (lastSpacing[""] or spacing)) / 2
      local px = PixelsPerUnit(groupRegionForHalf)
      if px then window = math.floor(window * px + 0.5 + 0.001) / px end
      ox, oy = -g.sign[1] * window, -g.sign[2] * window
    end
    ox, oy = WholePixel(rowStart, originFrame, originPoint, ox + ownedCrossX, oy + ownedCrossY)
    clipOrigin = {originFrame, originPoint, ox, oy}
  elseif startedAtReference and rowStart and limit then
    -- ForeverAuras: the row started at the reference display's own anchor
    -- (referenceRegion); the live cut starts there too (UpdateFlowClip,
    -- flows.origin), not at the first display, which its offset may move.
    -- The origin frame as it was placed then (startedAtReference): placed
    -- again here it would follow the reference display's box, which has
    -- moved onto its sample since, a sample that hangs from this origin
    -- (an anchor loop; rc.34 review).
    clipOrigin = {startedAtReference, g.start, 0, 0}
  end
  if limit and Display.PreviewFlowClip then Display.PreviewFlowClip(group, g, rowStart, leadSteps, firstStep, clipOrigin) end
  if onFrame and firstKey then
    local ox, oy = Offset(firstKey)
    local cx, cy = CrossOffset(group, g, cross[firstKey] or 0)
    ox, oy = ox + cx, oy + cy
    SetGroupPreviewBounds(group, g, math.max(0, (length[firstKey] or 0) - (lastSpacing[firstKey] or spacing)), cross[firstKey] or 0, ox, oy)
  elseif not framed and #placed > 0 then
    -- ForeverAuras: the row's box in the editor (its selection outline and
    -- mover, from GetBoundingRect) covers the previewed row as a Dynamic
    -- Group's box covers its children: the rectangle around every frame the
    -- arrangement placed, offsets and sizes included, cut to the Limit's
    -- window when there is one (the clip frame, PreviewFlowClip), in the
    -- group's units from its anchor point. Without this the box was the
    -- children's own frames, all sitting on the anchor: one icon centred on
    -- the row's start, half of it beside the row. Shared with the Grid
    -- preview (SecretAuraGrid.lua, ArrangeGridPreview).
    local clip = limit and Display.PreviewClipFrame and Display.PreviewClipFrame(group)
    Display.SetGroupPreviewUnion(group, groupRegionForHalf, placed, clip)
  else
    Display.RestoreGroupPreview(group)
  end
end


-- Limit: nothing can count the shown auras in combat, so the row is cut off
-- by a clipping frame between the group and its displays. A centred row is
-- also kept from starting further back than the limit allows: a frame
-- stretched from that cap to the row start collapses onto the cap when the
-- row is longer, so its far edge is whichever is further on.
local clips, caps = {}, {}
-- ForeverAuras: the group's cut frame, for the editor rectangle (ArrangeFlowPreviewNow).
function Display.PreviewClipFrame(group)
  return group and clips[group.id]
end
local CLIP_MARGIN = 600

-- How to stretch a frame between the cap and the row start so that one of its
-- edges is whichever of the two is further along the row. Learned once from
-- plain frames, out of combat; nil when no way works.
local stretchRules = {}
Display.flowStretchRules = stretchRules
local EDGE_POINT = {LEFT = "TOPLEFT", RIGHT = "TOPRIGHT", TOP = "TOPLEFT", BOTTOM = "BOTTOMLEFT"}
local function StretchRule(vertical)
  if stretchRules[vertical] ~= nil then return stretchRules[vertical] or nil end
  if InCombatLockdown() then return end
  local edges = vertical and {"TOP", "BOTTOM"} or {"LEFT", "RIGHT"}
  local cap = CreateFrame("Frame", nil, UIParent)
  local start = CreateFrame("Frame", nil, UIParent)
  local probe = CreateFrame("Frame", nil, UIParent, "DisableUntrustedLayoutScriptsTemplate")
  cap:SetSize(1, 1); start:SetSize(1, 1); probe:SetSize(1, 1)
  cap:SetPoint("CENTER", UIParent, "CENTER", 0, 0)
  local function Read(frame, edge)
    if edge == "LEFT" then return frame:GetLeft() elseif edge == "RIGHT" then return frame:GetRight()
    elseif edge == "TOP" then return frame:GetTop() else return frame:GetBottom() end
  end
  local found = false
  for _, capEdge in ipairs(edges) do
    local startEdge = capEdge == edges[1] and edges[2] or edges[1]
    for _, capFirst in ipairs({true, false}) do
      for _, readEdge in ipairs(edges) do
        local good = true
        -- Further along the row: right, or down.
        for _, distance in ipairs({20, -20}) do
          start:ClearAllPoints()
          start:SetPoint("CENTER", cap, "CENTER", vertical and 0 or distance, vertical and -distance or 0)
          probe:ClearAllPoints()
          local function ToCap() probe:SetPoint(EDGE_POINT[capEdge], cap, "CENTER") end
          local function ToStart() probe:SetPoint(EDGE_POINT[startEdge], start, "CENTER") end
          if capFirst then ToCap(); ToStart() else ToStart(); ToCap() end
          local capX, capY = cap:GetCenter()
          local startX, startY = start:GetCenter()
          local value = Read(probe, readEdge)
          local wanted = vertical and math.min(capY, startY) or math.max(capX, startX)
          if not value or math.abs(value - wanted) > 1 then good = false break end
        end
        if good then
          found = {capPoint = EDGE_POINT[capEdge], startPoint = EDGE_POINT[startEdge], readPoint = EDGE_POINT[readEdge], capFirst = capFirst}
          break
        end
      end
      if found then break end
    end
    if found then break end
  end
  for _, frame in ipairs({cap, start, probe}) do frame:ClearAllPoints(); frame:Hide() end
  stretchRules[vertical] = found
  return found or nil
end

-- Shared player and pet lists use the same clamp as ordinary centred rows.
function Display.SharedRowClamp()
  return StretchRule(false)
end

local function ClipWanted(group)
  if not group or not group.blizzardFlowUseLimit then return false end
  if Display.FlowGrid(group) or group.blizzardFlowFrames ~= nil then return false end
  local key = GrowthKey(group)
  if key == "CENTER_HORIZONTAL" or key == "CENTER_VERTICAL" then return StretchRule(key == "CENTER_VERTICAL") ~= nil end
  return true
end

local function GroupRegion(group)
  local entry = Private.regions[group.id]
  return entry and entry.region
end

-- Displays anchored to a chosen frame and parented to it keep that parent.
local function KeepsParent(data)
  return data and data.anchorFrameType == "SELECTFRAME" and data.anchorFrameParent ~= false
end

-- Keeps the display's own strata and level.
local function Reparent(region, parent)
  local strata = region:GetFrameStrata()
  -- Counted for /fa phitch: reparenting a display walks all of its frames.

  region:SetParent(parent)
  region:SetFrameStrata(strata)
  if Private.ApplyFrameLevel and region.id then Private.ApplyFrameLevel(region) end
end

-- A clip draws its children on its own strata, so it takes the lowest strata
-- its displays are set to; each display keeps its own strata and level.
local strataRank = {BACKGROUND = 1, LOW = 2, MEDIUM = 3, HIGH = 4, DIALOG = 5, FULLSCREEN = 6, FULLSCREEN_DIALOG = 7, TOOLTIP = 8}

local function RowStrata(data, groupRegion)
  local strata = Private.frame_strata_types and Private.frame_strata_types[data.frameStrata or 1]
  return strataRank[strata] and strata or groupRegion:GetFrameStrata()
end

local function MatchClipStrata(clip, groupRegion, detached)
  local lowest = detached and RowStrata(detached, groupRegion)
  for _, child in ipairs({clip:GetChildren()}) do
    local data = child.id and WeakAuras.GetData and WeakAuras.GetData(child.id)
    if data then
      local strata = RowStrata(data, groupRegion)
      if strataRank[strata] and (not lowest or strataRank[strata] < strataRank[lowest]) then lowest = strata end
    end
  end
  lowest = lowest or groupRegion:GetFrameStrata()
  if clip:GetFrameStrata() == lowest then return end
  local children = {clip:GetChildren()}
  local strata = {}
  for index, child in ipairs(children) do strata[index] = child:GetFrameStrata() end
  clip:SetFrameStrata(lowest)
  for index, child in ipairs(children) do
    child:SetFrameStrata(strata[index])
    if Private.ApplyFrameLevel and child.id then Private.ApplyFrameLevel(child) end
  end
end

local function EnsureClip(group)
  local groupRegion = GroupRegion(group)
  if not groupRegion then return end
  local clip = clips[group.id]
  if not clip then
    clip = CreateFrame("Frame", nil, groupRegion)
    clip:EnableMouse(false)
    clip:SetAllPoints(groupRegion)
    clips[group.id] = clip
  end
  if not Busy(clip) then
    if clip:GetParent() ~= groupRegion then clip:SetParent(groupRegion) end
    Display.ClipChildren(clip)
    clip:Show()
  end
  return clip
end

-- Keep the live group result's framebuffer outside the row clip. Its private
-- last layer applies the very same window. All other displays, including
-- options samples, keep the normal clipped parent.
local function SimpleResultRow(group)
  if group.sharedFrameLevel or (tonumber(group.blizzardFlowSpacing) or 0) < 0 then return false end
  local strata
  for _, id in ipairs(group.controlledChildren or {}) do
    local child = WeakAuras.GetData(id)
    if not child or child.regionType ~= "icon" or (child.xOffset or 0) ~= 0 or (child.yOffset or 0) ~= 0 then return false end
    local nextStrata = child.frameStrata or 1
    if strata and strata ~= nextStrata then return false end
    strata = nextStrata
  end
  return strata ~= nil
end

function Display.GroupBarWindow(data)
  local group = Display.FlowGroup(data)
  if not ClipWanted(group) then return end
  local clip = EnsureClip(group)
  if clip then clip.faHadGroupRowCrop = true end
  return clip
end

local function RowClipParent(region, clip, group, allowCrop, data)
  if not region then return clip end
  -- Keep the region outside the clip even during an edit. Combat can
  -- interrupt preview at any time and prevent a later parent change.
  if clip and data and data.regionType == "aurabar" then
    local trigger = Display.GetSavedTrigger(data)
    if trigger and Display.ZeroBarRule(trigger) and Display.GroupMatchMode(data, trigger) == "aggregate" then
      clip.faHadGroupRowCrop = true
      Display.SetGroupResultRowWindow(region, clip)
      return GroupRegion(group)
    end
  end
  local native = region.blizzardAuraDisplay
  if clip and native and native.active and native.groupResultOwned == "aggregate"
    and not (WeakAuras.IsOptionsOpen() and not InCombatLockdown())
    and (allowCrop == true or allowCrop == nil and region.faGroupRowWindow == clip) then
    if Display.SetGroupResultRowWindow(region, clip) then return GroupRegion(group) end
  end
  if region.faGroupRowWindow then Display.SetGroupResultRowWindow(region, nil) end
  return clip
end

-- The frame a display of the group is parented to, or nil for the group itself.
function Display.FlowClipParent(data, region)
  local group = Display.FlowGroup(data)
  if not ClipWanted(group) or KeepsParent(data) then return RowClipParent(region, nil) end
  -- With Centered growth only icons and texts join a legacy row; the rest keep
  -- their own place. A group-owned row takes every display (FlowGroupOwned).
  local inRow = Display.Enabled(data) or Display.FlowNormal(data)
    and (Display.FlowGroupOwned(group) or not GROWTH[GrowthKey(group)].shadow or Display.UsesStand ~= nil and Display.UsesStand(data))
  if inRow then return RowClipParent(region, EnsureClip(group), group, nil, data) end
  return RowClipParent(region, nil)
end

local function FlowData(flow)
  return flow.normal and flow.normal.data or flow.region.blizzardAuraDisplay and flow.region.blizzardAuraDisplay.data
end

-- One icon and its spacing along the row: from the first Aura (Modern)
-- display, else the first copied icon, else the first display.
local function RowStep(group, g, flows)
  local pick
  for _, flow in ipairs(flows) do
    if not flow.normal then pick = flow break end
  end
  if not pick then
    for _, flow in ipairs(flows) do
      if flow.stand and flow.normal.data.regionType == "icon" then pick = flow break end
    end
  end
  pick = pick or flows[1]
  local width, height
  if pick.normal then
    width, height = NormalSize(pick.region, pick.normal.data)
  else
    width, height = Display.Dimensions(pick.region.blizzardAuraDisplay.data)
  end
  local spacing = Display.FlowSpacing(group, pick.region, (g.sign[1] ~= 0) and width or height)
  return ((g.sign[1] ~= 0) and width or height) + spacing, spacing, width, height
end

local function Limit(group)
  return math.max(1, math.floor(tonumber(group.blizzardFlowLimit) or 5))
end

-- How far the first `limit` displays reach: displays that lead the row count
-- with their own length, the rest with one icon each.
local function WindowLength(limit, leadSteps, step, spacing)
  local length, count = 0, 0
  for _, lead in ipairs(leadSteps) do
    if count >= limit then break end
    length, count = length + lead, count + 1
  end
  return length + (limit - count) * step - spacing
end

local function LeadSteps(flows)
  local steps = {}
  for _, flow in ipairs(flows) do
    if flow.home and not flow.stand then steps[#steps + 1] = math.abs(flow.x) + math.abs(flow.y) end
  end
  return steps
end

-- Centred: where the visible row starts, no further back than the limit.
-- originFrame/originPoint: a group-owned row's start (RowOrigin); nil for the
-- legacy row, which starts at the first display.
local function CapRowStart(group, g, flows, previous, combat, snapX, snapY, originFrame, originPoint)
  if not previous or not ClipWanted(group) then return previous end
  local vertical = g.sign[1] == 0
  local rule = StretchRule(vertical)
  if not rule then return previous end
  local parent = GroupRegion(group) or UIParent
  local cap = caps[group.id]
  if not cap then
    cap = {left = CreateFrame("Frame", nil, parent),
      joint = CreateFrame("Frame", nil, parent, "DisableUntrustedLayoutScriptsTemplate")}
    cap.left:SetSize(1, 1)
    cap.left:EnableMouse(false)
    cap.joint:SetSize(1, 1)
    cap.joint:EnableMouse(false)
    caps[group.id] = cap
  end
  -- ForeverAuras (1.4.6-dev.13, a battleground report: "calling 'GetParent' on bad self (Attempt
  -- to access forbidden object ...)" from the line below, on opening and closing the options):
  -- the client can forbid these two helper frames to addon code (they hang from the group's
  -- frame, and so from whatever that is placed on). Nothing of a forbidden frame may be called,
  -- so the row is left uncapped for this pass, exactly as when placing the helpers is refused
  -- further down; the next layout pass caps it again once they can be reached.
  if Locked(cap.left) or Locked(cap.joint) then return previous end
  if not combat then
    for _, frame in ipairs({cap.left, cap.joint}) do
      if frame:GetParent() ~= parent then frame:SetParent(parent) end
    end
  end
  local step, spacing = RowStep(group, g, flows)
  local origin = originFrame or flows[1].home or flows[1].region
  local centerPoint = originFrame and originPoint or g.centerPoint
  local back = WindowLength(Limit(group), {}, step, spacing) / 2
  -- A whole number of pixels, so the cap does not depend on engine rounding
  -- (the options preview caps its row the same way).
  local px = PixelsPerUnit(origin)
  if px then back = math.floor(back * px + 0.5 + 0.001) / px end
  -- From the same whole-pixel centre the shadows start from (snapX, snapY),
  -- so a capped row starts on the pixel the options preview puts it on.
  Place(cap.left, "TOPLEFT", origin, centerPoint, (vertical and 0 or -back) + (snapX or 0), (vertical and back or 0) + (snapY or 0))
  if not combat then cap.joint:ClearAllPoints() end
  local function ToCap() return Place(cap.joint, rule.capPoint, cap.left, "TOPLEFT") end
  local function ToStart() return Place(cap.joint, rule.startPoint, previous.endFrame, previous.endPoint, previous.x, previous.y) end
  local ok
  if rule.capFirst then ok = ToCap() and ToStart() else ok = ToStart() and ToCap() end
  if not ok then return previous end
  return {endFrame = cap.joint, endPoint = rule.readPoint, x = 0, y = 0}
end

-- The cut: from well before the row start (glows and texts of the first icon)
-- to the end of the last display within the limit plus its spacing.
-- How far to move the cut so its corner lands on a whole screen pixel: a cut
-- between pixels redraws what it holds blurred. 0 when the anchor's place is unknown.
local function PixelNudge(clip, anchor, point, offsetX, offsetY)
  local factor = PixelUtil and PixelUtil.GetPixelToUIUnitFactor and PixelUtil.GetPixelToUIUnitFactor()
  if not factor or factor <= 0 then return 0, 0 end
  -- ForeverAuras: the anchor's point may be a centre (a group-owned row
  -- starts at the group's CENTER), read as such.
  local ok, x, y = pcall(function()
    local cx, cy = anchor:GetCenter()
    return point:find("LEFT") and anchor:GetLeft() or point:find("RIGHT") and anchor:GetRight() or cx,
      point:find("TOP") and anchor:GetTop() or point:find("BOTTOM") and anchor:GetBottom() or cy
  end)
  if not ok or type(x) ~= "number" or type(y) ~= "number" or issecretvalue(x) or issecretvalue(y) then return 0, 0 end
  local anchorScale, clipScale = anchor:GetEffectiveScale(), clip:GetEffectiveScale()
  local function Nudge(value, offset)
    local pixels = (value * anchorScale + offset * clipScale) / factor
    return (math.floor(pixels + 0.5) - pixels) * factor / clipScale
  end
  return Nudge(x, offsetX), Nudge(y, offsetY)
end

-- relativePoint, ox, oy: where on the anchor the row starts, when not the
-- clip's own corner (a group-owned row starts at the group's anchor point).
local function SetWindow(clip, g, point, anchor, length, width, height, spacing, relativePoint, ox, oy)
  relativePoint, ox, oy = relativePoint or point, ox or 0, oy or 0
  -- The cut ends at the last display's far edge, not after its spacing: a cut
  -- that reaches the next display shows that display's first pixel column
  -- (its border) when the edge falls between pixels. The length is rounded to
  -- whole pixels so the edge is a pixel boundary (the start corner is nudged
  -- onto one below), also in the options preview, whose spacing is unrounded.
  local after = length + CLIP_MARGIN
  local px = PixelsPerUnit(clip)
  if px then after = math.floor(after * px + 0.5) / px end
  local horizontal = point:find("LEFT") and -1 or 1
  local vertical = point:find("TOP") and 1 or -1
  local nudgeX, nudgeY = PixelNudge(clip, anchor, relativePoint, horizontal * CLIP_MARGIN + ox, vertical * CLIP_MARGIN + oy)
  clip:ClearAllPoints()
  clip:SetPoint(point, anchor, relativePoint, horizontal * CLIP_MARGIN + ox + nudgeX, vertical * CLIP_MARGIN + oy + nudgeY)
  if g.sign[1] ~= 0 then
    clip:SetSize(after, height + 2 * CLIP_MARGIN)
  else
    clip:SetSize(width + 2 * CLIP_MARGIN, after)
  end
end

-- The shared native list and the ordinary row use the same physical origin,
-- far-edge rounding, and space above and below the visible cells for text.
Display.SharedRowWrapSpacing = 2 * CLIP_MARGIN

function Display.SharedRowOrigin(group, firstRegion, cellHeight)
  local g = GROWTH[GrowthKey(group)]
  if not firstRegion or not (g == GROWTH.RIGHT or g == GROWTH.LEFT or g == GROWTH.CENTER_HORIZONTAL) then return end
  local origin, point = RowOrigin(group)
  if not origin or Locked(origin) then return end
  local sx, sy = SnapOffset(origin, point, true)
  if sx == nil then return end
  local cx, cy = CrossOffset(group, g, cellHeight)
  local x, y = sx + cx, sy + cy
  if g.shadow then
    local px = PixelsPerUnit(firstRegion)
    if not px or PixelsPerUnit(origin) ~= px then return end
    -- The ordinary chain starts with a quarter-pixel phase and adds only
    -- whole pixels for half the gap. The native width omits the last gap.
    local gapPx = math.floor(Display.FlowSpacing(group, firstRegion, 0) * px + 0.5)
    return origin, point, x + (0.25 + math.floor(gapPx / 2) - gapPx / 2) / px, y, x
  end
  return origin, point, x, y
end

function Display.SharedRowClip(clip, group, firstRegion, data)
  local width, height = Display.Dimensions(data)
  local origin, point, x, y, capOrigin = Display.SharedRowOrigin(group, firstRegion, height)
  if not origin then return false end
  local spacing = Display.FlowSpacing(group, firstRegion, width)
  local length = WindowLength(Limit(group), {}, width + spacing, spacing)
  if capOrigin then
    local px = PixelsPerUnit(origin)
    x = capOrigin - math.floor(length * px / 2 + 0.501) / px
  end
  local g = GROWTH[GrowthKey(group)]
  if g == GROWTH.LEFT then
    -- Legacy clip uses the unsnapped first corner. SetWindow rounds the
    -- margin and nudges the resulting edge onto a physical pixel.
    SetWindow(clip, g, g.start, origin, length, width, height, spacing)
  else
    SetWindow(clip, g, "TOPLEFT", origin, length, width, height, spacing, point, x, y)
  end
  return true
end

-- Options preview: the samples are placed in Lua, so the cut starts at the
-- first one. origin: a group-owned row's start (frame, point, x, y; see
-- ArrangeFlowPreviewNow), where the live cut starts too: the first sample's
-- own offset moves the sample, not the cut.
function Display.PreviewFlowClip(group, g, rowStart, leadSteps, step, origin)
  local clip = clips[group.id]
  if not clip or not ClipWanted(group) or not rowStart or not step or Busy(clip) then return end
  -- The same whole-pixel gap the samples are spaced by.
  local spacing = Display.FlowSpacing(group, rowStart, (g.sign[1] ~= 0) and rowStart:GetWidth() or rowStart:GetHeight())
  local length = WindowLength(Limit(group), leadSteps, step, spacing)
  if origin then
    SetWindow(clip, g, g.start, origin[1], length, rowStart:GetWidth() or 0, rowStart:GetHeight() or 0, spacing,
      origin[2], origin[3], origin[4])
  else
    SetWindow(clip, g, g.start, rowStart, length, rowStart:GetWidth() or 0, rowStart:GetHeight() or 0, spacing)
  end
end

function Display.UpdateFlowClip(group, flows, g)
  if not group then return end
  local wanted = ClipWanted(group)
  local clip = wanted and EnsureClip(group) or clips[group.id]
  if not clip or Busy(clip) then return end
  local groupRegion = GroupRegion(group)
  if not wanted or not groupRegion then
    if not InCombatLockdown() then
      -- Grid growth and an empty row both arrive without a flow list.
      if clip.faHadGroupRowCrop then
        clip.faHadGroupRowCrop = nil
        for _, id in ipairs(group.controlledChildren or {}) do
          local entry = Private.regions[id]
          local region = entry and entry.region
          if region and region.faGroupRowWindow == clip and not Display.SetGroupResultRowWindow(region, nil) then
            clip.faHadGroupRowCrop = true
          end
        end
      end
      for _, child in ipairs({clip:GetChildren()}) do Reparent(child, groupRegion or clip:GetParent()) end
    end
    -- In combat the displays may still be inside it; they leave after combat.
    if not InCombatLockdown() then
      clip:SetClipsChildren(false)
      clip:Hide()
    end
    return
  end
  if not InCombatLockdown() then
    local inRow = {}
    local simple, detached
    for _, flow in ipairs(flows or {}) do
      inRow[flow.region] = true
      local region = flow.region
      local current = region:GetParent()
      local native = region.blizzardAuraDisplay
      if current ~= clip or region.faGroupRowWindow or native and (native.groupResultOwned == "aggregate"
        or native.data and native.data.regionType == "aurabar" and WeakAuras.IsOptionsOpen()) then
        if not KeepsParent(FlowData(flow)) then
          local allowCrop = false
          if native and native.groupResultOwned == "aggregate" and g.shadow then
            local trigger = native.appliedTrigger or Display.GetSavedTrigger(native.data)
            if trigger and trigger.secretShowOn == "showOnMissing" then
              if simple == nil then simple = SimpleResultRow(group) end
              allowCrop = simple
            end
          end
          local parent = RowClipParent(region, clip, group, allowCrop, FlowData(flow))
          if current ~= parent then Reparent(region, parent) end
          if region.faGroupRowWindow == clip then detached = FlowData(flow) end
        elseif region.faGroupRowWindow then
          Display.SetGroupResultRowWindow(region, nil)
        end
      end
    end
    -- A centred row's display that could not be copied keeps its own place.
    if g.shadow then
      for _, child in ipairs({clip:GetChildren()}) do
        local normal = child.flowNormal
        if not inRow[child] and normal and normal.active and not (normal.stand and normal.stand.active) and child:IsShown() then
          Reparent(child, groupRegion)
        end
      end
    end
    if detached then clip.faHadGroupRowCrop = true end
    MatchClipStrata(clip, groupRegion, detached)
  end
  -- ForeverAuras: the row's reference display (RechainFlow, rowFlow), where
  -- the old row layout starts; the first chained display when none is noted.
  local first = flows and (flows.origin or flows[1])
  -- The options preview places its own cut.
  if not first or WeakAuras.IsOptionsOpen() then return end
  local step, spacing, width, height = RowStep(group, g, flows)
  local owned = Display.FlowGroupOwned(group)
  local length = WindowLength(Limit(group), g.shadow and {} or LeadSteps(flows), step, spacing)
  local cap = caps[group.id]
  local origin, point = first.home or first.region, g.start
  if g.shadow and cap then origin, point = cap.left, "TOPLEFT" end
  if owned and not (g.shadow and cap) then
    -- ForeverAuras: a group-owned row starts at the group's anchor point
    -- (RowOrigin), where the cut starts too. The cut is an ordinary frame, so
    -- it cannot be anchored to a member's start frame, which follows
    -- secret-length containers (the same client rule as for bars); the group
    -- region is a plain frame.
    local originFrame, originPoint = RowOrigin(group)
    if originFrame then
      local snapX, snapY = SnapOffset(originFrame, originPoint)
      -- Across the row as the chain is (RechainFlow, CrossOffset).
      local crossX, crossY = CrossOffset(group, g, g.sign[1] ~= 0 and height or width)
      SetWindow(clip, g, g.start, originFrame, length, width, height, spacing, originPoint, snapX + crossX, snapY + crossY)
      return
    end
  end
  SetWindow(clip, g, point, origin, length, width, height, spacing)
end

-- Changing the development switch visits only constructed OLD, zero-gap
-- screen rows with at least one active Modern member. An unchanged mode
-- makes no requests; individual aura settings and native filters are untouched.
local function HasActiveLegacyMember(data)
  for _, child in ipairs(data.controlledChildren or {}) do
    local item = Private.regions[child]
    local native = item and item.region and item.region.blizzardAuraDisplay
    if native and native.active and native.flow then return true end
    for _, clone in pairs(Private.clones and Private.clones[child] or {}) do
      native = clone.blizzardAuraDisplay
      if native and native.active and native.flow then return true end
    end
  end
  return false
end

local function QueueLegacyJoinMode(enabled, rows)
  pendingLegacyJoinMode = nil
  if legacyJoinEnabled == enabled then return end
  legacyJoinEnabled = enabled
  for id, entry in pairs(Private.regions) do
    local data = WeakAuras.GetData(id)
    if entry.region and data and data.regionType == "group" and data.blizzardFlow
      and not Display.FlowGroupOwned(data) and not Display.FlowGrid(data)
      and data.blizzardFlowFrames ~= "UNITFRAME" and data.blizzardFlowFrames ~= "NAMEPLATE"
      and tonumber(data.blizzardFlowSpacing) == 0 then
      local ok, active = pcall(HasActiveLegacyMember, data)
      if not ok or active then rows[data] = true end
    end
  end
end

function Display.SetLegacyJoinMode(enabled)
  local value = enabled and "on" or "off"
  if RestrictedNow() then
    pendingLegacyJoinMode = nil
    if enabled ~= legacyJoinEnabled then pendingLegacyJoinMode = enabled end
    print("FA rowpixels old-layout seam test " .. value .. (pendingLegacyJoinMode ~= nil and " requested for after restrictions" or ""))
    return
  end
  local rows = {}
  QueueLegacyJoinMode(enabled, rows)
  for row in pairs(rows) do
    local ok, result = xpcall(Display.RechainFlow, geterrorhandler(), row)
    if not ok or result == false then afterCombat[row] = true end
  end
  print("FA rowpixels old-layout seam test " .. value)
end

-- Every row laid out during a fight gets one more pass after it. For most of
-- them that pass changes nothing, but it ran for all of them in the frame in
-- which the fight ended, the busiest there is. The frames after it now take
-- them on, for about this many ms, one at least. A row with something left in
-- the wrong place is not among them: it may only be possible to move it
-- between two fights, so it goes at once (combatWatcher).
local AFTER_COMBAT_MS = 0.5
local exitRows = {}
local exitRowsQueued, takeExitRows, exitRowsWaited = false, false, 0
local function LayOutExitRows()
  exitRowsQueued = false
  -- Another fight already: they stay owed until that one ends.
  if InCombatLockdown() then
    for group in pairs(exitRows) do afterCombat[group] = afterCombat[group] or "again" end
    wipe(exitRows)
    return
  end
  -- Once for each time a fight or a restriction ends. What fails below waits
  -- for the next one.
  if takeExitRows then
    takeExitRows = false
    for group, why in pairs(afterCombat) do
      if why == "again" then exitRows[group], afterCombat[group] = true, nil end
    end
  end
  -- ForeverAuras: displays still come and go (Private.pacedLoads). That lays out most
  -- of these rows anyway (FlushQueued), and nothing in them is in the wrong place.
  if next(exitRows) and exitRowsWaited < 60 and Private.pacedLoads and Private.pacedLoads.Busy and Private.pacedLoads.Busy() then
    exitRowsQueued, exitRowsWaited = true, exitRowsWaited + 1
    C_Timer.After(0, LayOutExitRows)
    return
  end
  exitRowsWaited = 0
  local exitFrames
  local started = debugprofilestop()
  Private.BeginWork()
  local group = next(exitRows)
  while group do
    exitRows[group] = nil
    local current = WeakAuras.GetData(group.id)
    if current and current.regionType == "group" and current.blizzardFlow then
      exitRows[current] = nil
      if not exitFrames and current.blizzardFlowFrames == "UNITFRAME"
          and frameFinder and frameFinder.NewLiveRosterLookup then
        exitFrames = frameFinder.NewLiveRosterLookup()
      end
      local ok, result = xpcall(Display.RechainFlow, geterrorhandler(), current, exitFrames)
      -- A held pass belongs to the normal queue; failed work stays owed.
      if not ok or result == false then afterCombat[current] = true end
    end
    group = next(exitRows)
    if group and debugprofilestop() - started >= AFTER_COMBAT_MS then break end
  end
  Private.EndWork()
  if group then
    exitRowsQueued = true
    C_Timer.After(0, LayOutExitRows)
  end
end
-- The row was laid out for another reason since the fight.
function Display.ExitRowDone(group)
  if not RestrictedNow() then exitRows[group] = nil end
end
-- The row that raised an error is off the list already. The rest goes on, or it
-- would wait for the end of the next fight.
LayOutExitRows = Private.Guarded(LayOutExitRows, function()
  exitRowsQueued = false
  if next(exitRows) then
    exitRowsQueued = true
    C_Timer.After(0, LayOutExitRows)
  end
end)

local combatWatcher = CreateFrame("Frame")
combatWatcher:RegisterEvent("PLAYER_REGEN_ENABLED")
combatWatcher:RegisterEvent("ADDON_RESTRICTION_STATE_CHANGED")
combatWatcher:SetScript("OnEvent", function(_, event, _, state)
  if Display.AfterFight and Display.AfterFight("rows", event, state, combatWatcher:GetScript("OnEvent")) then return end
  if InCombatLockdown() or (event == "ADDON_RESTRICTION_STATE_CHANGED" and RestrictedNow()) then return end
  for region in pairs(deferredPreview) do Display.RestorePreviewRegion(region) end
  if pendingLegacyJoinMode ~= nil and not RestrictedNow() then QueueLegacyJoinMode(pendingLegacyJoinMode, afterCombat) end
  if not next(afterCombat) then return end
  local atOnce, exitFrames
  for group, why in pairs(afterCombat) do
    if why == true then atOnce = atOnce or {}; atOnce[group] = true end
  end
  if atOnce then
    Private.BeginWork()
    local attempted = {}
    for group in pairs(atOnce) do afterCombat[group] = nil end
    for group in pairs(atOnce) do
      local current = WeakAuras.GetData(group.id)
      if current and current.regionType == "group" and current.blizzardFlow and not attempted[current] then
        attempted[current] = true
        if not exitFrames and current.blizzardFlowFrames == "UNITFRAME"
            and frameFinder and frameFinder.NewLiveRosterLookup then
          exitFrames = frameFinder.NewLiveRosterLookup()
        end
        local ok, result = xpcall(Display.RechainFlow, geterrorhandler(), current, exitFrames)
        -- A held pass belongs to the normal queue; failed work stays owed.
        if not ok or result == false then afterCombat[current] = true end
      end
    end
    Private.EndWork()
    if not next(afterCombat) then return end
  end
  takeExitRows = true
  if not exitRowsQueued then
    exitRowsQueued = true
    C_Timer.After(0, LayOutExitRows)
  end
end)

-- The time of the frame in which a flush is running. A time and not just a mark, so
-- that an error cannot keep the rows from being laid out in later frames.
local flushing
-- When each group was last chained (GetTime is constant within a frame).
local lastFlush = setmetatable({}, {__mode = "k"})
local flushesAt, flushes = nil, 0
local activatingShadows = false   -- ForeverAuras (dev.83): the shadows' binding asked from the row's pass, never from itself
local function FlushQueued()
  -- ForeverAuras: during a load scan (and the editor's batched pick of a
  -- large group, OptionsFrame) the queue is kept for Display.EndFlowLoad:
  -- the per-frame timer below chained every queued group once a frame
  -- regardless of the hold, which made the hold worthless (issue #136).
  local now = GetTime()
  if flushing == now or loadScan > 0 then return end
  -- ForeverAuras (dev.75 watchdog): more than 200 flushes in one frame is a
  -- loop between a layout pass and what it queues; reported with its stack
  -- rather than a frozen client
  if flushesAt ~= now then flushesAt, flushes = now, 0 end
  flushes = flushes + 1
  if flushes > 200 then flushes = 0; error("ForeverAuras watchdog: the row layout was asked for " .. 200 .. " times in one frame") end
  flushing = now
  local groups = queued
  queued = {}
  for group in pairs(groups) do
    lastFlush[group] = now
    Private.StartProfileSystem("aura (modern) - group layout: rechains")
    -- ForeverAuras: one group's failing layout is reported and the others
    -- still chain; an error here used to leave the flag below set, so no
    -- later rechain (visibility, timers, load batches) did anything.
    local ok = xpcall(Display.RechainFlow, geterrorhandler(), group)
    -- A pass that broke off during a fight left the rest of the row as it was.
    if not ok and InCombatLockdown() then afterCombat[group] = true end
    -- This was the pass it had to get after a fight.
    if ok and Display.ExitRowDone then Display.ExitRowDone(group) end
    Private.StopProfileSystem("aura (modern) - group layout: rechains")
    if WeakAuras.IsOptionsOpen() then xpcall(Display.ArrangeFlowPreview, geterrorhandler(), group) end
  end
  flushing = nil
  -- Work queued by the rechain itself (a member it showed or hidden) waits
  -- for the timer QueueRechain set, so a rechain can never loop on itself.
end

local QueueRechain
Display.QueueRechain = function(region) return QueueRechain(region) end   -- ForeverAuras (dev.74): a shadow chain completed late asks for the row's pass
function QueueRechain(region)
  local native = region.blizzardAuraDisplay
  local normal = region.flowNormal
  local data = native and native.active and native.data or normal and normal.active and normal.data
  local group = data and Display.FlowGroup(data)
  if not group then return end
  if not next(queued) then C_Timer.After(0, FlushQueued) end
  queued[group] = true
  -- The row is chained again at once: a display shown or hidden now would
  -- otherwise draw for one frame where the row last put it, a visible jump
  -- sideways as it came in. During a load scan that happens once, at its end
  -- (Display.EndFlowLoad); the timer above catches a queue made while a
  -- rechain was already running.
  -- In the editor only, once per frame per group: selecting a pack shows
  -- every display in one frame, and a full rechain for each of them grew with
  -- the square of the pack's size and stalled the click; the first one chains
  -- the row at once and the rest wait for the timer, which chains it once more
  -- next frame. Live, every change still chains at once: a deferred chain
  -- could fall into combat, where a row with clickable copies cannot be moved,
  -- and leave a display where the row last put it until combat ends.
  if loadScan == 0 and not (WeakAuras.IsOptionsOpen() and lastFlush[group] == GetTime()) then FlushQueued() end
  return group
end

function Display.BeginFlowLoad()
  loadScan = loadScan + 1
  if loadScan == 1 then scanFrames, scanTokens = {}, {} end
end

function Display.EndFlowLoad()
  loadScan = math.max(0, loadScan - 1)
  if loadScan == 0 and next(queued) then FlushQueued() end
  if loadScan == 0 then scanFrames, scanTokens = nil, nil end
  -- Grid rebuilds that waited for this hold (BlizzardAuraDisplay.lua, DrainPending).
  if loadScan == 0 and Display.ResumeGridDrain then Display.ResumeGridDrain() end
end

-- Whether a flow hold is open (a rechain now would only join its batch).
function Display.FlowLoadHeld()
  return loadScan > 0
end

function Display.WatchFlowVisibility(region)
  if region.flowVisibilityHooked then return end
  region.flowVisibilityHooked = true
  TimedHookScript(region, "OnShow", function(self)
    if self.flowNormal then self.flowNormal.hiddenGroup = nil end
    QueueRechain(self)
  end)
  TimedHookScript(region, "OnHide", function(self)
    -- A parent hide also hides the timer host. Keep its assigned widths
    -- during lockdown, when followers may be unable to change anchors.
    if self.faTimeTailMember and not (self:IsShown() and RestrictedNow()) then
      Display.LeaveTimeTail(self.faTimeTailMember,self)
    end
    local group = QueueRechain(self)
    local normal = self.flowNormal
    if normal and normal.active then normal.hiddenGroup = group and not self:IsShown() and group or nil end
  end)
  TimedHookScript(region, "OnSizeChanged", function(self)
    -- Only a normal display's size moves the row (texts resize as they change).
    local normal = self.flowNormal
    if not (normal and normal.active and normal.flow and normal.flow.growth) then return end
    local width, height = NormalSize(self, normal.data)
    if normal.homeWidth and math.abs(width - normal.homeWidth) < 0.5 and math.abs(height - normal.homeHeight) < 0.5 then return end
    QueueRechain(self)
  end)
end

function Display.FlowNormal(data)
  if not data or data.regionType == "group" or data.regionType == "dynamicgroup" or Display.Enabled(data) then return end
  for _, entry in ipairs(data.triggers or {}) do
    if type(entry) == "table" and type(entry.trigger) == "table" and entry.trigger.type == "secretAura" then return end
  end
  local anchor = data.anchorFrameType
  if anchor == "UNITFRAME" or anchor == "NAMEPLATE" or anchor == "CUSTOM" or anchor == "MOUSE" then return end
  local group = Display.FlowGroup(data)
  if group and group.blizzardFlowFrames == nil and not Display.FlowGrid(group) then return group end
end

local function SizeFlowNormal(region, normal, g, group)
  local flow = normal.flow
  local width, height = NormalSize(region, normal.data)
  local along = g.sign[1] ~= 0
  local spacing = Display.FlowSpacing(group, region, along and width or height)
  local size = (along and width or height) + spacing
  flow.growth, flow.endFrame, flow.endPoint = g, flow.start, g.start
  flow.x, flow.y = g.sign[1] * size, g.sign[2] * size
  -- The home and stand frames are plain frames; only a stand carrying secure
  -- content is off limits in combat. A member that first loads in combat (an
  -- "In Combat" load condition) must be sized now, or its centred shadow is
  -- measured from a 1x1 frame and the row centres wrongly until the next fight.
  if normal.homeWidth ~= width or normal.homeHeight ~= height then
    if not Display.StandLocked(normal) then
      normal.home:SetSize(width, height)
      if normal.stand then flow.start:SetSize(width, height); flow.startSize = {width, height} end
      normal.homeWidth, normal.homeHeight = width, height
    elseif layingOut then
      afterCombat[layingOut] = true
    end
  end
  if g.shadow then
    if not flow.shadowStart then
      flow.shadowStart = CreateFrame("Frame", nil, region, "DisableUntrustedLayoutScriptsTemplate")
      flow.shadowStart:EnableMouse(false)
      flow.shadowStart:SetSize(1, 1)
    end
    SetShown(flow.shadowStart, true)
    flow.shadowKind, flow.shadowList, flow.half = "fixed", nil, Display.FlowHalf(region, size)
  else
    SetShown(flow.shadowStart, false)
    flow.shadowKind = nil
  end
end

local function NormalWarning(normal, message)
  local uid = normal.data and normal.data.uid
  if uid then Private.AuraWarnings.UpdateWarning(uid, "flow_normal", message and "warning" or nil, message) end
end

-- ForeverAuras: originPoint names the point of the origin frame the region's
-- start corner goes on (a group-owned row chains an ordinary display to the
-- previous member's end, which can be any corner); a legacy row uses g.start.
function PlaceNormalRegion(region, normal, origin, x, y, originPoint)
  local g = normal.flow.growth
  if not g then return end
  if Busy(region) then
    if layingOut then afterCombat[layingOut] = true end
    return
  end
  if WeakAuras.IsOptionsOpen() then
    if normal.stand and not Display.StandLocked(normal) then
      SetShown(normal.flow.start, false)
      if region.relativeTo == UIParent then
        region:SetAnchor(g.start, normal.home, g.start)
        region:SetOffset(0, 0)
      end
    end
    return
  end
  if normal.stand and normal.stand.active then
    if not Display.StandLocked(normal) then SetShown(normal.flow.start, true)
    elseif layingOut and not normal.flow.start:IsShown() then afterCombat[layingOut] = true end
    region:SetOffset(0, 0)
    region:SetAnchor("BOTTOMRIGHT", UIParent, "TOPLEFT")
    return
  end
  region:SetOffset(x or 0, y or 0)
  region:SetAnchor(g.start, origin or normal.home, originPoint or g.start)
end

local function HideRetiredFlowPart(frame)
  if not frame then return true end
  if Busy(frame) then return false end
  local shown = frame:IsShown()
  if issecretvalue(shown) then return false end
  if shown then frame:Hide() end
  shown = frame:IsShown()
  return not issecretvalue(shown) and shown == false
end

local function FinishCloneFlowRetirement(region, normal)
  if not Display.FinishDetachedStands(region) then return false end
  local stand = normal.stand
  if stand then
    if Display.StandLocked(normal) or Busy(stand.frame) then return false end
    if not HideRetiredFlowPart(normal.flow.start) then return false end
  end
  if not HideRetiredFlowPart(normal.flow.shadowStart) then return false end
  if stand then
    Display.ReleaseStand(normal)
    if next(stand.secure) or not Display.ClearRetiredStandActions(stand) then return false end
    -- WoW retains created frames. Keep one dormant set of hidden copies with
    -- its source region, so repeated clone retirements can reuse them.
    stand.unread, stand.replays = nil, nil
    normal.parkedStand, normal.stand = stand, nil
  end
  NormalWarning(normal, nil)
  -- The ordinary hide before ReleaseClone has already queued (or completed)
  -- this row with the hidden member excluded. Type changes and deferred
  -- protected hides can reach retirement before that hook.
  if normal.group and (normal.hiddenGroup ~= normal.group or region:IsShown()) then
    Display.RechainFlow(normal.group)
  end
  normal.data, normal.group, normal.hiddenGroup, normal.retiring = nil, nil, nil, nil
  return true
end

function Display.RetireCloneFlow(region)
  local normal = region and region.flowNormal
  if not normal then return true end
  -- A pooled clone may next serve an unrelated display outside this row.
  normal.sizedGroup, normal.sizedGrowth, normal.sizedData = nil, nil, nil
  if not normal.active and not normal.retiring and not normal.stand then
    -- A layout edit can detach a secure stand before the clone retires.
    local ok, done = pcall(Display.FinishDetachedStands, region)
    return ok and done
  end
  normal.retiring = true
  normal.active = false
  if normal.stand then normal.stand.active = false end
  -- Keep the frame out of both clone pools until all privileged parts can
  -- be released. A refused write leaves the same record available to retry.
  local ok, done = pcall(FinishCloneFlowRetirement, region, normal)
  return ok and done
end

function Display.AnchorFlowNormal(data, region, anchorParent, anchorPoint)
  local normal = region.flowNormal
  if normal then normal.sizedGroup, normal.sizedGrowth, normal.sizedData = nil, nil, nil end
  local group = Display.FlowNormal(data)
  if not group then
    if normal and normal.active then
      normal.active = false
      NormalWarning(normal, nil)
      SetShown(normal.flow.shadowStart, false)
      if normal.stand then Display.ReleaseStand(normal); normal.stand = nil; SetShown(normal.flow.start, false) end
      local old = Display.FlowGroup(normal.data) or normal.group
      normal.group = nil
      if old then Display.RechainFlow(old) end
    end
    return false
  end
  if not normal then
    normal = {}
    normal.home = CreateFrame("Frame", nil, UIParent)
    normal.home:EnableMouse(false)
    normal.flow = {start = OnPixels(CreateFrame("Frame", nil, region, "DisableUntrustedLayoutScriptsTemplate")), startSize = {1, 1}}
    normal.flow.start:EnableMouse(false)
    normal.flow.start:SetSize(1, 1)
    region.flowNormal = normal
  end
  normal.data, normal.group, normal.active = data, group, true
  normal.hiddenGroup = nil
  if not InCombatLockdown() then
    local parent = region:GetParent() or UIParent
    if normal.home:GetParent() ~= parent then normal.home:SetParent(parent) end
  end
  PlaceRowPoint(normal.home, data.selfPoint or "CENTER", anchorParent, anchorPoint or "CENTER", data.xOffset or 0, data.yOffset or 0)
  local g = GROWTH[group.blizzardFlowGrowth] or GROWTH.RIGHT
  -- ForeverAuras: group-owned row: the content frame carries the display's
  -- own offset, and a stand's copies draw in it (SecretAuraStand.lua), so it
  -- exists, or is gone, before the stand is linked below.
  if Display.FlowGroupOwned(group) then
    Display.FlowContent(normal.flow, region)
    PlaceContent(normal.flow, OwnOffset(data))
    normal.flow.contentOn = normal.flow.start
  elseif normal.flow.content then
    SetShown(normal.flow.content, false)
    normal.flow.content = nil
  end
  if Display.UsesStand and Display.UsesStand(data) then
    if not xpcall(function() Display.EnsureStand(region, normal) end, geterrorhandler()) then
      Display.ReleaseStand(normal)
      normal.stand = nil
    end
    normal.homeWidth = nil
  elseif normal.stand then
    Display.ReleaseStand(normal)
    normal.stand = nil
  end
  SizeFlowNormal(region, normal, g, group)
  Display.WatchFlowVisibility(region)
  if WeakAuras.IsOptionsOpen() then
    SetShown(normal.flow.start, false)
    region:SetAnchor(g.start, normal.home, g.start)
    region:SetOffset(0, 0)
    Display.ArrangeFlowPreview(group)
  else
    if not normal.flow.start:GetPoint() then
      normal.flow.start:SetPoint(g.start, normal.home, g.start)
      normal.flow.start.faPlace, normal.flow.start.faPoint, normal.flow.start.faStalePoints = nil, g.start, nil
    end
    if not region.relativeTo then PlaceNormalRegion(region, normal) end
  end
  QueueRechain(region)
  return true
end

local staleRebuilds = {}
local function StaleGrowth(group, childID)
  local entry = Private.regions[childID]
  local native = entry and entry.region and entry.region.blizzardAuraDisplay
  return native and native.active and native.flow and native.flow.growth
    and native.flow.growth ~= GROWTH[GrowthKey(group)] or false
end

-- Re-anchors every child of a Modern Aura Group in the group's child order.
local function LocalOutputFailure(region, data, kind, why)
  local native = region.blizzardAuraDisplay
  if not native then return false end
  local flow = native.flow
  local ask = native.chainCommitPending
  local instance = ask and ask.instance or native.instances and native.instances[1]
  if kind == "main" and Display.FlowChain(data) then
    native.chainCommitPending, native.chainCommitResult = nil, false
    Display.NoteChainFailure(region, instance, "end", why, ask and ask.pending)
    Display.SetFlowEnd(region, data, nil)
    if Display.SettleProbeCommit then Display.SettleProbeCommit(region) end
  else
    -- Keep the old measurement graph resolvable until its paced repair.
    -- An ordinary measurement failure is not a failed gated display.
    local shadow = kind == "shadowChain"
    if shadow and flow then flow.shadowChainProblem, flow.localShadowOutputProblem = why, true end
    if data.uid and Private.AuraWarnings and Private.AuraWarnings.UpdateWarning then
      Private.AuraWarnings.UpdateWarning(data.uid, shadow and "blizzard_aura_shadow" or "blizzard_aura_row_measure", "warning", L["Blizzard could not create the Modern Aura Group spacing: %s"]:format(tostring(why)))
    end
    if instance and instance.finishing and Display.NoteSlotFailure then Display.NoteSlotFailure(instance, "local row measurement", why) end
    if Display.RequestReapply then Display.RequestReapply(region, "local row measurement: " .. tostring(why)) end
    if native.probeBuild and Display.SettleProbeCommit then
      native.chainCommitPending, native.chainCommitResult = nil, false
      Display.SettleProbeCommit(region)
    end
  end
  return false
end
-- A native Found list reserves one UI unit even when it is empty. Cancel
-- it on a drawing-free frame before the follower rounds its own offset.
-- The helper lives in the follower's units. Its fixed CENTER anchor is
-- always replaced by the same point when growth or the previous list changes.
local function SetLegacyJoinAnchor(join, owner, previous)
  local frame = join.frame or owner.faLegacyJoinFrame
  if not frame or Locked(frame) then
    frame = CreateFrame("Frame", nil, owner, "DisableUntrustedLayoutScriptsTemplate")
    owner.faLegacyJoinFrame = frame
    join.prepared = nil
  end
  join.frame, join.target = frame, nil
  if not join.prepared then
    frame:EnableMouse(false)
    frame:SetSize(1, 1)
    frame:SetRoundLayoutToNearestPixel(false)
    join.prepared = true
  end
  frame:SetPoint("CENTER", previous.endFrame, previous.endPoint, previous.x, previous.y)
  -- Publish only once the anchor is accepted. The rounded follower keeps
  -- its existing start frame, explicit size and child offset difference.
  join.target, join.point, join.x, join.y = previous.endFrame, previous.endPoint, previous.x, previous.y
end

local function OriginalLegacyJoin(flow, previous, ox, oy, px, py)
  return PlaceRowPoint(flow.start, flow.growth.start, previous.endFrame, previous.endPoint, previous.x + ox - px, previous.y + oy - py)
end

local function PlaceLegacyJoin(flow, previous, ox, oy, px, py, group)
  local point = flow.growth.start
  if not legacyJoinEnabled or not (flow.legacyListEnd and previous.legacyListEnd and previous.legacyListEnd == previous.endFrame)
    or flow.home or previous.home or not flow.start.SetRoundLayoutToNearestPixel or tonumber(group.blizzardFlowSpacing) ~= 0
    or Display.FlowGroupOwned(group) or WeakAuras.IsOptionsOpen() then
    local placed = OriginalLegacyJoin(flow, previous, ox, oy, px, py)
    if not placed and not previous.region then
      local owner = Private.regions[group.id]
      local pool = owner and owner.region and owner.region.faMeasuredTail
      if pool and pool.live and pool.fallback and previous.endFrame == pool.host then
        -- The new final anchor can fail even when registration succeeded.
        -- Both ends use the same horizontal one-unit correction. Restore
        -- the original lists and try their already-wired end exactly once.
        previous.endFrame, previous.endPoint = pool.fallback[1], pool.fallback[2]
        pool.broken = true
        Display.ReleaseShadowPool(pool)
        if not Busy(flow.start) then placed = OriginalLegacyJoin(flow, previous, ox, oy, px, py) end
      end
    end
    -- A rejected join to a paired reminder must revert to its two
    -- original edges. If the refusal came from the next display, its
    -- predecessor's start is also still on the shared edge. Both
    -- reminders have the same offset, so their ordinary join is zero.
    local pair = not placed and previous.rightPair
    if pair and pair.chunk and pair.live and not RestrictedNow() then
      pair.retry=true
    elseif pair and pair.live and not RestrictedNow() then
      local left, right = pair[1].flow, pair[2].flow
      pair.failed = true
      if Display.ReleaseRightPair(pair) then
        if previous == right then
          local ok = OriginalLegacyJoin(right,left,0,0,0,0)
          right.startPlaced, left.followerPlaced = ok, ok
        end
        placed = OriginalLegacyJoin(flow, previous, ox, oy, px, py)
      end
    end
    if not placed and flow.centerMember and not Busy(flow.start) then
      placed = OriginalLegacyJoin(flow, previous, ox, oy, px, py)
    end
    return placed
  end

  local owner = flow.region
  local join = flow.legacyJoin
  local matches = join and join.target == previous.endFrame and join.point == previous.endPoint
    and join.x == previous.x and join.y == previous.y
  if RestrictedNow() then
    -- No new helper frames or points under either kind of restriction. Only
    -- reuse the actual follower placement already accepted out of combat.
    local placed = flow.start.faPlace
    if matches and placed and placed[1] == point and placed[2] == join.frame
      and placed[3] == "CENTER" and placed[4] == ox - px and placed[5] == oy - py then return true end
    afterCombat[group] = true
    return OriginalLegacyJoin(flow, previous, ox, oy, px, py)
  end
  -- Compare ordinary display scales only. Mixed-scale or unavailable values
  -- keep the original join; never query the native list's dimensions.
  local okA, a = pcall(PixelsPerUnit, owner)
  local okB, b = pcall(PixelsPerUnit, previous.region)
  if not okA or not okB or not a or not b or a ~= b then return OriginalLegacyJoin(flow, previous, ox, oy, px, py) end
  if not join then join = {}; flow.legacyJoin = join end
  if not matches then
    local ok = pcall(SetLegacyJoinAnchor, join, owner, previous)
    if not ok then
      afterCombat[group] = true
      return OriginalLegacyJoin(flow, previous, ox, oy, px, py)
    end
  end
  if PlaceRowPoint(flow.start, point, join.frame, "CENTER", ox - px, oy - py) then return true end
  join.target = nil
  -- The native endpoint remains published, giving this pass its original
  -- fallback. A normal rechain, including restriction end, retries it.
  afterCombat[group] = true
  return OriginalLegacyJoin(flow, previous, ox, oy, px, py)
end

local committingChains = false -- ForeverAuras (cell chain): a commit's own re-chain does not commit again
local presenceRetries = setmetatable({}, {__mode = "k"})
-- Two centered player reminders. The full-width presence list already
-- clips its own icon by height. Use the width to move its neighbour while
-- both half-step shadow readers are parked. All decisions below use only
-- the public layout and our own binding records.
local function PairMember(flow)
  if flow.shadowKind ~= "missing" or not flow.shadowStart or flow.home or flow.content or flow.stand or flow.startPrewired then return end
  local native = flow.region.blizzardAuraDisplay
  local instance = native and native.instances[1]
  local m = instance and instance.single and instance.single.missing
  if m and m.centerLayout and m.active and m.presenceActive and m.mainClip == m.presence
      and flow.endFrame == m.presence and m.flowShadow and (m.flowShadowActive or m.centerPeer)
      and not native.instances[2] and not native.screenMemberMode and not native.groupResultOwned
      and not m.erased and not m.slot and m.native and m.native.button then
    return m
  end
end

-- A separate, reusable list keeps its wide layout out of the row chain.
-- Both groups use the same player HELPFUL stream. Blizzard applies the
-- two original candidate sets, each capped at one invisible button.
local function PairButton(button)
  button:SetSize(1, 1)
  button:SetAlpha(0)
  button:EnableMouse(false)
end

local function PairMarker(region)
  local f = CreateFrame("Frame", nil, region, "DisableUntrustedLayoutScriptsTemplate")
  f:EnableMouse(false)
  if f.SetRoundLayoutToNearestPixel then f:SetRoundLayoutToNearestPixel(false) end
  return f
end

local function BindPairGroup(p, key, filters, width, height)
  local old = p[key]
  if not old then
    p.host:AddAuraGroup(key, "HELPFUL", {
      maxFrameCount = 1, candidateFilters = filters, initializeFrame = PairButton,
      layout = {elementWidth = width, elementHeight = height, elementSpacing = 0, groupSpacing = 0},
    })
    p[key] = {filters = filters, width = width, height = height}
  else
    if not SameMeasureSettings(old.filters, filters) then
      old.filters = nil
      p.host:SetAuraGroupCandidateFilters(key, filters)
      old.filters = filters
    end
    if old.width ~= width or old.height ~= height then
      old.width = nil
      p.host:SetAuraGroupLayout(key, {elementWidth = width, elementHeight = height, elementSpacing = 0, groupSpacing = 0})
      old.width, old.height = width, height
    end
  end
end

local function SharePair(left, right, a, b, step, half, px)
  if a.centerFilter ~= "HELPFUL" or b.centerFilter ~= "HELPFUL"
    or not a.flowShadowFilters or not b.flowShadowFilters
    or not (a.presence.faEnabled or a.centerWait) or not (b.presence.faEnabled or b.centerWait)
    or a.presenceBoundUnit ~= "player" or b.presenceBoundUnit ~= "player" then return end
  local width, height = left.startSize[1], left.startSize[2]
  local ma, mb = a.centerMargin, b.centerMargin
  local span = 32 * half
  if span <= step - half + width + 2 * mb + 1 / px then return end
  local region, start = left.region, left.start
  local p = region.faCenterPool
  if not p then
    p = {users = 0, building = true}
    region.faCenterPool = p
    local host, supported = Display.CreateAuraContainer(region, region.blizzardAuraDisplay.data, true, "shared reminders")
    host:SetEnabled(false)
    if not supported or Busy(host) then return end
    p.host = host
    host:SetAuraProcessingPolicy(CustomAuraContainerAuraProcessingPolicy.None)
    host:SetUnit("player")
    for i = 1, 5 do p[i] = PairMarker(region) end
    p.mirror = PairMarker(region)
    -- The ordinary sample button cannot anchor directly to a grouped
    -- native container. Only opted-in frames may touch that edge.
    p.second = PairMarker(region)
    p.second:SetSize(1, 1)
  elseif p.building or p.users ~= 0 or Busy(p.host) then return end
  local host = p.host
  -- Default horizontal layout, no wrap. A closes its own clip by height
  -- and shifts B by step-half. B carries itself past its fixed clip.
  BindPairGroup(p, "FAFirst", a.flowShadowFilters, 1 + step - half, 1 + height + 2 * ma + 2 / px)
  BindPairGroup(p, "FASecond", b.flowShadowFilters, 1 + span, 1)
  if p.building then p.second:SetPoint("TOPLEFT", host, "TOPLEFT") end
  if p.start ~= start or p.step ~= step then
    p.start = nil
    host:SetPoint("TOPRIGHT", start, "TOPLEFT", step + 1, 0)
    -- When A is missing the list's left edge is step or step - 32*half.
    -- Five midpoints and a reflection put A at zero or half respectively.
    -- All anchors run from the fixed start to the artwork, never back.
    local pad = 2 * step
    for i = 1, 5 do
      p[i]:SetPoint("TOPLEFT", i == 1 and host or p[i-1], i == 1 and "TOPLEFT" or "CENTER",
        i == 1 and -pad-step or -pad, i == 1 and 0 or pad)
      p[i]:SetPoint("BOTTOMRIGHT", start, "TOPLEFT", pad, -2 * pad)
    end
    p.mirror:SetPoint("CENTER", start, "TOPLEFT", pad / 2, -pad)
    p.mirror:SetPoint("BOTTOMRIGHT", p[5], "CENTER", pad, -pad)
    p.start, p.step = start, step
  end
  p.building = nil
  -- Publish both owners before changing any live anchor. A refused write
  -- goes through the same two independent restores as a normal separation.
  left.centerMember, right.centerMember = a, b
  a.centerReader, b.centerReader, p.users = p, p, 2
  a.centerAnchor, b.centerAnchor = p.mirror, p.second
  a.native.button:SetPoint("TOPLEFT", p.mirror, "TOPLEFT")
  b.native.button:SetPoint("TOPLEFT", p.second, "TOPLEFT")
  a.clip:SetPoint("TOPLEFT", host, "BOTTOMRIGHT", -1-step-ma, 1+ma)
  a.clip:SetPoint("BOTTOMRIGHT", host, "BOTTOMRIGHT", -1-step+half+width+ma, 1-height-ma)
  b.clip:SetPoint("TOPLEFT", start, "TOPLEFT", half-mb, mb)
  b.clip:SetPoint("BOTTOMRIGHT", start, "TOPLEFT", step+width+mb, -height-mb)
  if a.flowShadow.faEnabled ~= false then a.flowShadow:SetEnabled(false) end
  if b.flowShadow.faEnabled ~= false then b.flowShadow:SetEnabled(false) end
  if a.presence.faEnabled ~= false then a.presence:SetEnabled(false) end
  if b.presence.faEnabled ~= false then b.presence:SetEnabled(false) end
  host:SetEnabled(true)
  host:UpdateAllAuras()
  a.centerWait, b.centerWait = nil, nil
  a.flowShadowActive, b.flowShadowActive = false, false
  a.centerPeer, b.centerPeer, left.centerStep = b.presence, a.presence, step
  p.live = true
  left.region.faCenterSeen, right.region.faCenterSeen = true, true
  return true
end


-- Idle helpers survive a load transition. A refused stop stays owned by
-- the normal hidden-instance retry, even when the artwork is locked.
function Display.ParkCenterReader(p)
  p.live = false
  local host = p.host
  if host.faEnabled ~= false then
    if Busy(host) then return false end
    host:SetEnabled(false)
  end
  return true
end

function WeakAuras.GetCenteredReminderStatus(id)
  local region = WeakAuras.GetRegion(id)
  local native = region and region.blizzardAuraDisplay
  local member = native and native.flow and native.flow.centerMember
  local p = member and member.centerReader
  if p and p.live and p.users == 2 and p.host.faEnabled then return "Shared - 1 reader, 2 filters" end
  if native and native.active and region:IsShown() then return "Separate readers" end
  if region and region.faCenterSeen then return "Inactive - shared earlier this session" end
  return "No sharing recorded"
end

local function RestoreCenter(flow, retiring)
  local m = flow.centerMember
  local button, presence, shadow = m.native.button, m.presence, m.flowShadow
  if m.centerReader and not Display.ParkCenterReader(m.centerReader) then return false end
  if Busy(presence) or Busy(shadow) or Busy(flow.start) then return false end
  local p = m.centerReader
  if p then
    if Busy(m.clip) or Busy(button) then return false end
    local margin = m.centerMargin
    local x, y = m.centerX, m.centerY
    m.clip:SetPoint("TOPLEFT", presence, "BOTTOMRIGHT", -m.centerLayout.elementWidth-margin+x, 1+margin+y)
    m.clip:SetPoint("BOTTOMRIGHT", flow.start, "TOPRIGHT", margin+x, -m.centerHeight-margin+y)
    if not retiring and flow.region:IsShown() and presence:IsShown() then
      if not Display.ResumeCenterPresence(m) then return false end
    end
  end
  if m.centerAnchor then
    if Busy(button) then return false end
    button:SetPoint("TOPLEFT", flow.start, "TOPLEFT")
    m.centerAnchor = nil
  end
  if not p and m.centerLayout then presence:SetAuraGroupLayout("FAPresence", m.centerLayout) end
  -- Never wake a shadow just to unload it on the combat-exit frame.
  if not retiring and presence.faEnabled and m.presenceBoundUnit then
    if not Display.ResumeMissingShadow(m) then return false end
  end
  if m.centerMirror and not Busy(m.centerMirror) then m.centerMirror:ClearAllPoints() end
  if p then
    p.users = p.users - 1
    m.centerReader = nil
  end
  m.flowShadowActive, m.centerPeer, flow.centerMember, flow.centerStep = true, nil, nil, nil
  if m.centerHidden then
    if not retiring and presence.faEnabled then m.clip:Show() end
    m.centerHidden = nil
  end
  return true
end

function Display.ReleaseCenterMember(flow, retiring)
  if not flow or not flow.centerMember then return true end
  local ok, done = pcall(RestoreCenter, flow, retiring)
  -- A rejected write can be transient. Never loop on a protected frame.
  if not ok and flow.centerMember then ok, done = pcall(RestoreCenter, flow, retiring) end
  if ok and done then return true end
  local m = flow.centerMember
  if m and not retiring then
    if not Busy(m.clip) and pcall(m.clip.Hide, m.clip) then m.centerHidden = true end
    Display.NotePendingRelayout(flow.region)
  end
  return false
end

local function PairWritable(flow,m)
  return not Busy(flow.start) and not Busy(flow.shadowStart) and not Busy(m.presence) and not Busy(m.flowShadow)
    and not Busy(m.native.button) and not Busy(m.clip) and not (m.centerMirror and Busy(m.centerMirror))
    and not m.presence.faStalePoints and m.presence.faPending == nil and m.flowShadow.faPending == nil
end

local function StartPair(left, right, a, b, step, half)
  -- A list's free left edge moves back by its width minus one. Give
  -- A the complement of the rounded half, so the stock B start is s
  -- when A is missing and h when A is present. Only a visible A needs
  -- positioning, and then B starts at s. Reflect B's edge (2s or 2s-h)
  -- about s. Padding keeps both axes of the unsized helper positive.
  -- The only cross-member return edge leads to leaf artwork, never to
  -- a start, a clip or a presence container.
  if a.centerWait and not Display.ResumeCenterPresence(a) then return false end
  if b.centerWait and not Display.ResumeCenterPresence(b) then return false end
  local mirror = a.centerMirror
  if not mirror then
    mirror = CreateFrame("Frame", nil, left.region, "DisableUntrustedLayoutScriptsTemplate")
    mirror:EnableMouse(false)
    a.centerMirror = mirror
  end
  left.centerMember, right.centerMember = a, b
  mirror:SetPoint("CENTER", right.start, "TOPLEFT", step / 2, -step)
  mirror:SetPoint("BOTTOMRIGHT", b.presence, "TOPLEFT", step, -2 * step)
  a.presence:SetAuraGroupLayout("FAPresence", {elementWidth = 1 + step - half, elementHeight = a.centerLayout.elementHeight})
  b.presence:SetAuraGroupLayout("FAPresence", {elementWidth = 1 + half, elementHeight = b.centerLayout.elementHeight})
  a.centerAnchor = mirror
  a.native.button:SetPoint("TOPLEFT", mirror, "TOPLEFT")
  if a.flowShadow.faEnabled ~= false then a.flowShadow:SetEnabled(false) end
  if b.flowShadow.faEnabled ~= false then b.flowShadow:SetEnabled(false) end
  a.centerWait, b.centerWait = nil, nil
  a.flowShadowActive, b.flowShadowActive = false, false
  a.centerPeer, b.centerPeer, left.centerStep = b.presence, a.presence, step
  return true
end

local function CenterPair(group, flows, rowFlow)
  local left, right = flows[1], flows[2]
  if not right or flows[3] or rowFlow ~= left or WeakAuras.IsOptionsOpen()
    or group.blizzardFlowUseLimit and Limit(group) < 2 or Display.MergesAcross(group) then return end
  local a, b = PairMember(left), PairMember(right)
  if not a or not b or a == b then return end
  local step = a.centerLayout.elementWidth - 1
  local offsetX, offsetY = RowOffset(right, left)
  local px = PixelsPerUnit(left.region)
  if not px or px ~= PixelsPerUnit(right.region) or step <= 1 or step > 64 or left.half <= 0
    or left.half >= step or offsetX ~= 0 or offsetY ~= 0 or step ~= b.centerLayout.elementWidth - 1
    or left.half ~= right.half or left.startSize[1] ~= right.startSize[1]
    or left.startSize[2] ~= right.startSize[2] then return end
  if left.centerMember == a and right.centerMember == b and left.centerStep == step
    and a.centerAnchor and a.centerPeer == b.presence and b.centerPeer == a.presence
    and (not a.centerReader or (a.centerReader.live and a.centerReader == b.centerReader
      and a.centerReader.host.faEnabled and a.centerReader.start == left.start)) then return true end
  if not Display.ReleaseCenterMember(left) or not Display.ReleaseCenterMember(right)
    or not PairWritable(left,a) or not PairWritable(right,b) then return end
  local ok, shared = pcall(SharePair, left, right, a, b, step, left.half, px)
  if ok and shared then return true end
  if left.centerMember or right.centerMember then
    local restored = Display.ReleaseCenterMember(left)
    if not Display.ReleaseCenterMember(right) or not restored then return end
  end
  local started, done = pcall(StartPair,left,right,a,b,step,left.half)
  return started and done
end

-- A centered list's second, invisible host measures its length backwards.
-- A trailing run on the same stream can publish one end. Each native group
-- keeps its own matching rules, cap and dimensions. With -1 spacing a
-- matching cell advances (half + 1) - 1. Only the final trailing unit is
-- removed, also when there are no matches. The normal forward chain and
-- all artwork remain untouched. No layout size is read from a live host.
local function CanJoinTail(group)
  return group.blizzardFlow and group.blizzardFlowGrowth == "CENTER_HORIZONTAL"
    and not group.blizzardFlowFrames and not group.blizzardFlowUseLimit
    and not Display.FlowGrid(group) and not Display.FlowGroupOwned(group)
    and not Display.MergesAcross(group) and not WeakAuras.IsOptionsOpen()
end

local function TailMember(flow, px)
  if flow.shadowKind ~= "list" or not flow.shadowStart or not flow.shadowList
      or flow.shadowList[2] or flow.home or flow.content or flow.startPrewired
      or not flow.half or flow.half <= 0 then return end
  local native = flow.region.blizzardAuraDisplay
  local slot = native and native.instances[1]
  local data = native and native.data
  if not slot or not data or native.instances[2] or native.probeHeld or native.groupResultOwned
      or native.screenMemberMode or slot.chained or slot.slotMain or slot.independent
      or data.regionType ~= "icon" or not slot.visible or not slot.flowShadowActive
      or not slot.flowShadowFilters or not slot.flowShadowLayout
      or not slot.flowShadow or slot.flowShadow ~= flow.shadowList[1]
      or slot.flowShadow.faPending ~= nil or slot.flowShadow.faStalePoints
      or not slot.container or not (slot.container.faEnabled or slot.popup and slot.popup.live)
      or not (slot.shadowPool or slot.flowShadow.faEnabled)
      or not px or PixelsPerUnit(flow.region) ~= px then return end
  local t = Display.GetTrigger(data)
  if not t or not (t.unit == "player" or t.unit == "target" or t.unit == "focus")
      or Display.UsesUnitEligibility(t) or slot.flowShadowUnit ~= t.unit or slot.boundUnit ~= t.unit
      or Display.ShowOn(t) ~= "showOnActive" or Display.UsesGate(data)
      or Display.IsSingle(t, data) or Display.RemainingRange(t)
      or not (Display.UsesSpellIDs(t) or Display.UsesRankSpellIDs(t)) then return end
  return slot, t.unit, Display.FilterString(t), Display.MaxAuras(data)
end

-- Visible groups may use the same forward list only at the end of a row.
-- Nothing after that suffix can depend on the dormant individual widths.
-- Its start still follows the preceding owner's real native endpoint.
-- The backwards measurement remains independent to avoid an anchor cycle.
function Display.StopPopup(p, retiring)
  p.live = nil
  -- A separate, unpositioned parent can mask the entire list even if
  -- the client refuses a write to a newly restricted aura container.
  if p.gate and not Busy(p.gate) then pcall(p.gate.Hide, p.gate) end
  if p.host then
    local ok, quiet = pcall(Display.QuietAuxiliaryList, p.host, false)
    p.owed = not ok or not quiet
    if p.owed and p.group then afterCombat[p.group] = true end
  end
  for i = 1, #p do
    local cell = p[i]
    local slot = cell.slot
    if slot and slot.popup == p then
      slot.popup = nil
      local native = cell.region and cell.region.blizzardAuraDisplay
      if slot ~= retiring and slot.visible and slot.boundUnit == "player"
          and native and native.active and native.instances[1] == slot then
        local ok, done = pcall(Display.RefreshMeasureContainer, slot, slot.container, "boundUnit", "player", true, false)
        if not ok and not Busy(slot.container) then
          ok, done = pcall(Display.RefreshMeasureContainer, slot, slot.container, "boundUnit", "player", true, false)
        end
        if not ok or done == false then Display.NotePendingRelayout(cell.region) end
      end
    end
    for _, b in ipairs(cell.buttons) do b.region, b.instance = nil, nil end
    cell.slot, cell.region, cell.data = nil, nil, nil
  end
  p.start, p.lastRefresh = nil, nil
  if not p.owed then p.group = nil end
end

local function MakePopupButton(p, cell, button)
  button:SetPoint("TOPLEFT", p.host, "TOPLEFT")
  local b = Display.BuildNativeButton(p.host, button, false, nil, true, nil, true)
  b.region, b.instance = cell.region, cell.slot
  cell.buttons[#cell.buttons + 1] = b
  Display.StyleNative(b, cell.data, cell.region)
end

local function BindPopup(p, index, part)
  local cell, host = p[index], p.host
  local region, slot = part.region, part.slot
  local data = region.blizzardAuraDisplay.data
  local t = Display.GetTrigger(data)
  local method, direction = Display.SortOrder(data, t)
  local width, height = Display.Dimensions(data)
  local step = width + Display.FlowSpacing(p.group, region, width)
  local layout = {layoutIndex=index,elementWidth=step+1,elementHeight=height,elementSpacing=-1}
  local key = "FAPopup"..index
  if not cell then
    cell = {region=region, slot=slot, data=data, buttons={}}
    p[index] = cell
    host:AddAuraGroup(key,p.filter,{
      candidateFilters=part.filters,maxFrameCount=part.cap,sortMethod=method,sortDirection=direction,
      layout=layout,
      initializeFrame=function(button)
        if p.failed or not cell.slot then return end
        if not pcall(MakePopupButton,p,cell,button) then
          p.failed = true
          -- A late batch belongs to a native assignment in progress.
          -- Finish that pass before retiring the list.
          if p.live then C_Timer.After(0,function()
            if p.live and p.failed then Display.StopPopup(p) end
          end) end
        end
      end,
    })
    assert(not p.failed and #cell.buttons >= math.min(part.cap,10))
  else
    cell.region, cell.slot, cell.data = region, slot, data
    host:SetAuraGroupFilterString(key,p.filter)
    host:SetAuraGroupCandidateFilters(key,part.filters)
    host:SetAuraGroupSortMethod(key,method,direction)
    host:SetAuraGroupMaxFrameCount(key,part.cap)
    host:SetAuraGroupLayout(key,layout)
    for _, b in ipairs(cell.buttons) do
      b.region, b.instance = region, slot
      Display.StyleNative(b, data, region)
    end
    if cell.parked then host:SetAuraGroupEnabled(key,true); cell.parked=nil end
  end
end

local function PopupTail(pool, anchor)
  local p = pool.popup
  local count, group = pool.count, pool.group
  if p and p.live then
    local first = pool[count].region.blizzardAuraDisplay
    if p.start == first.flow.start and p.host.faEnabled and not p.failed then return end
    Display.StopPopup(p)
  end
  -- Keep the optional extra artwork bounded on load. Larger runs keep
  -- their shared measurement and individual live lists.
  if pool.unit ~= "player" or count < 2 or count > 4 or p and p.failed
      or group.sharedFrameLevel or (tonumber(group.blizzardFlowSpacing) or 2) < 0
      or RestrictedNow() or WeakAuras.IsOptionsOpen() then return end
  local first = pool[count].region.blizzardAuraDisplay
  local start = first.flow.start
  local px = Display.CarrierPixelScale(anchor)
  if not px or Busy(start) or Busy(anchor) then return end
  for i=1,count do
    local part = pool[i]
    local slot, region = part.slot, part.region
    local native, c = region.blizzardAuraDisplay, slot.container
    local data = native.data
    local flow = native.flow
    if not slot.applied or not slot.visible or not c.faEnabled or c.faPending ~= nil
        or not flow.startPlaced or slot.previewMuted or slot.retainedMuted or slot.popup
        or Busy(c) or not c.faPlace or c.faPlace[1] ~= "TOPLEFT" or c.faPlace[2] ~= flow.start
        or Display.FlashLength(data) > 0 or not Display.PopupPlain(data, first.data)
        or not part.filters.includeSpellIDs or not next(part.filters.includeSpellIDs) then return end
  end
  if not p then
    p = {}
    pool.popup = p
    local gate = CreateFrame("Frame", nil, anchor, "DisableUntrustedLayoutScriptsTemplate")
    p.gate = gate
    gate:Hide()
    gate:EnableMouse(false)
    gate:SetSize(1,1)
    gate:SetPoint("TOPLEFT",anchor,"TOPLEFT")
    local host, supported=Display.CreateAuraContainer(gate,group,true,"shared popup")
    p.host=host
    host:SetEnabled(false)
    assert(supported)
    host:SetAuraProcessingPolicy(CustomAuraContainerAuraProcessingPolicy.None)
    host:SetFlowLayoutAxis(AnchorUtil.FlowLayoutAxis.Horizontal)
    host:SetFlowLayoutAnchorPoint("TOPLEFT")
    host:SetFlowLayoutGrowthDirection(AnchorUtil.FlowDirection.Right,AnchorUtil.FlowDirection.Down)
    host:SetUnit("player")
  end
  local host=p.host
  if Busy(host) or Busy(p.gate) or p.owed or host.faEnabled ~= false then return end
  p.group, p.filter, p.start = group, pool.filter, start
  assert(Repoint(host,"TOPLEFT",start,"TOPLEFT"))
  for i=1,count do BindPopup(p,i,pool[count-i+1]) end
  for i=count+1,#p do
    if not p[i].parked then host:SetAuraGroupEnabled("FAPopup"..i, false); p[i].parked=true end
  end
  host:Show()
  host:SetEnabled(true)
  host:UpdateAllAuras()
  assert(not p.failed)
  -- All groups and artwork are ready. If anything below is refused,
  -- StopPopup restores every original list whose handoff was started.
  for i=1,count do
    local slot=p[i].slot
    slot.popup=p
    slot.container:SetEnabled(false)
    slot.container:Hide()
  end
  p.live = true
  p.gate:Show()
  assert(not p.failed)
end


function Display.ReleaseShadowPool(pool, retiring)
  if pool.popup and pool.popup.live then Display.StopPopup(pool.popup, retiring) end
  pool.live, pool.fallback = nil, nil
  local host = pool.host
  pool.owed = host and (host.faEnabled ~= false or host.faPending ~= nil)
    and (Busy(host) or not pcall(host.SetEnabled, host, false))
  if pool.owed then afterCombat[pool.group] = true else pool.group, pool.start = nil, nil end
  for i = 1, #pool do
    local part = pool[i]
    local slot = part.slot
    part.slot = nil
    if slot then
      slot.shadowPool = nil
      if slot ~= retiring and slot.visible and slot.flowShadowActive and slot.container.faEnabled then
        local ok, done = pcall(Display.RefreshMeasureContainer, slot, slot.flowShadow,
          "flowShadowUnit", slot.boundUnit, true, false)
        if not ok or done == false then Display.NotePendingRelayout(part.region) end
      end
      part.region = nil
    end
  end
end

local function BindTailGroup(pool, index, slot, cap)
  local part, host = pool[index], pool.host
  local filters, layout = slot.flowShadowFilters, slot.flowShadowLayout
  local key = "FAHalf"..index
  if not part then
    host:AddAuraGroup(key, pool.filter, {candidateFilters=filters, layout=layout,
      maxFrameCount=cap, initializeFrame=PairButton})
    pool[index] = {filters=filters, layout=layout, cap=cap}
  else
    if part.filter ~= pool.filter then
      host:SetAuraGroupFilterString(key, pool.filter)
    end
    if not SameMeasureSettings(filters, part.filters) then
      host:SetAuraGroupCandidateFilters(key, filters)
      part.filters = filters
    end
    if not SameMeasureSettings(layout, part.layout) then
      host:SetAuraGroupLayout(key, layout)
      part.layout = layout
    end
    if cap ~= part.cap then host:SetAuraGroupMaxFrameCount(key,cap); part.cap = cap end
    if part.parked then host:SetAuraGroupEnabled(key,true); part.parked = nil end
  end
  pool[index].filter, pool[index].layout, pool[index].filters = pool.filter, layout, filters
end

local function MeasuredTail(anchor, group, flows)
  local pool = anchor.faMeasuredTail
  local px = PixelsPerUnit(anchor)
  local count, unit, filter = 0
  local keep = pool and pool.live and pool.host.faEnabled
  -- AddAuraGroup preallocates ten native frames. Bound initial allocation
  -- to eight such batches even when a long custom row loads in one pass.
  -- Earlier members keep their original chain into the measured suffix.
  for j = #flows, math.max(1, #flows - 7), -1 do
    local slot, token, stream, cap = TailMember(flows[j], px)
    if not slot or unit and (token ~= unit or filter ~= stream) then break end
    unit, filter, count = token, stream, count + 1
    if keep then
      local part = pool[count]
      keep = part and part.slot == slot and part.cap == cap and pool.unit == unit
        and part.filter == filter and part.filters == slot.flowShadowFilters and part.layout == slot.flowShadowLayout
        and not slot.flowShadow.faEnabled
    end
  end
  local first = #flows - count + 1
  local start = count > 0 and flows[first].shadowStart
  if keep and count == pool.count and start == pool.start then return {pool.host, "TOPLEFT", 1, 0} end
  if pool and (pool.live or pool.owed) then Display.ReleaseShadowPool(pool) end
  if count < 2 or pool and (pool.broken or pool.owed) then return end
  if RestrictedNow() then afterCombat[group] = true; return end
  for j=first,#flows do
    local slot = TailMember(flows[j], px)
    if not slot or slot.shadowPool or Busy(slot.flowShadow) then return end
  end
  if not pool then
    pool = {group=group}
    anchor.faMeasuredTail = pool
  end
  -- A refused registration may have partially installed a group.
  -- Don't reuse an uncertain host. Each row has at most one extra host.
  pool.group, pool.broken = group, true
  if not pool.host then
    local host, supported = Display.CreateAuraContainer(anchor, group, true, "shared measure")
    pool.host = host
    host:SetEnabled(false)
    if not supported then return end
    host:SetAuraProcessingPolicy(CustomAuraContainerAuraProcessingPolicy.None)
    host:SetFlowLayoutAxis(AnchorUtil.FlowLayoutAxis.Horizontal)
    host:SetFlowLayoutAnchorPoint("TOPRIGHT")
    host:SetFlowLayoutGrowthDirection(AnchorUtil.FlowDirection.Left,AnchorUtil.FlowDirection.Down)
  end
  local host = pool.host
  if Busy(host) or not Repoint(host, "TOPRIGHT", start, "TOPRIGHT") then return end
  if unit ~= pool.unit then host:SetUnit(unit) end
  pool.unit, pool.filter, pool.start, pool.count = unit, filter, start, count
  for j = 1,count do
    local slot, _, _, cap = TailMember(flows[#flows-j+1], px)
    BindTailGroup(pool, j, slot, cap)
  end
  for j=count+1,#pool do
    if not pool[j].parked then host:SetAuraGroupEnabled("FAHalf"..j,false); pool[j].parked = true end
  end
  host:Show()
  host:SetEnabled(true)
  host:UpdateAllAuras()
  for j=1,count do
    local flow = flows[#flows-j+1]
    local slot = flow.region.blizzardAuraDisplay.instances[1]
    pool[j].slot, pool[j].region, slot.shadowPool = slot, flow.region, pool
    slot.flowShadow:SetEnabled(false)
  end
  pool.live, pool.broken = true, nil
  return {host, "TOPLEFT", 1, 0}
end


-- Adjacent right-growing Missing reminders. Each candidate group still
-- owns one result. Its step is the authored cell width plus spacing.
-- A common trailing pixel, removed between groups, makes the host's left
-- edge the exact end of both cells for all four presence combinations.
-- When B is absent it starts one step before that edge. When B is present
-- its sample must be clipped regardless of A, whose height closes A alone.
do
  -- FinishApply chains a live spell-list edit before binding its player.
  -- Use the existing group queue once after that first binding finishes.
  function Display.QueueRightPair(data)
    local group = Display.FlowGroup(data)
    if not group or queued[group] or WeakAuras.IsOptionsOpen() then return end
    if not next(queued) then C_Timer.After(0, FlushQueued) end
    queued[group] = true
  end

  local function Part(flow)
    if not flow or flow.home or flow.content or flow.startPrewired or flow.growth ~= GROWTH.RIGHT then return end
    local d = flow.region.blizzardAuraDisplay
    local i = d and d.active and d.instances and d.instances[1]
    local m = i and i.single and i.single.missing
    local a = m and m.rightCell
    if a and m.active and m.presenceActive and m.presence and m.mainClip == m.presence
        and not m.presence.faStalePoints and not m.presence.faPending and m.presenceBoundUnit == "player"
        and not d.instances[2] and i.visible and i.applied and not i.previewMuted and not i.retainedMuted
        and i.boundUnit == "player" and not d.screenMemberMode and not d.groupResultOwned
        and a.start == flow.start and a.step > 0 and a.x and not flow.remain and not flow.shadowStart
        and not m.erased and not m.slot and not m.restoreReader then
      return m
    end
  end

  -- Cover B with its own group assignment. Each supplied native button
  -- contributes either an empty string or a wide clip displacement, even
  -- at zero applications. No particular pool index has to win. Nothing
  -- reads the text. No marker determines positions of subsequent cells.
  local function AddMarker(p, button)
    PairButton(button)
    local text = button:CreateFontString(nil, "BACKGROUND")
    assert(text:SetFont(STANDARD_TEXT_FONT, p.fontSize, ""))
    text:SetWordWrap(false)
    text:SetWidth(0)
    text:SetJustifyH("LEFT")
    text:SetAlpha(0)
    text:SetPoint("LEFT", p.last or p.host, p.last and "RIGHT" or "TOPLEFT")
    text:Show()
    button:SetApplicationCount(text, {formatter=p.formatter})
    p.last = text
    p.tip:SetPoint("TOPLEFT", text, "RIGHT")
  end

  local function Bind(p, key, cell, first)
    local host = p.host
    local layout = {elementWidth=cell.step+1, elementHeight=first and cell.tall or 1,
      elementSpacing=-1, groupSpacing=0}
    if p[key] then
      if not SameMeasureSettings(p[key],cell.filters) then
        host:SetAuraGroupCandidateFilters(key, cell.filters)
      end
      host:SetAuraGroupLayout(key,layout)
    else
      host:AddAuraGroup(key, "HELPFUL", {
        maxFrameCount=1, candidateFilters=cell.filters, layout=layout,
        initializeFrame=first and PairButton or function(button)
          if not pcall(AddMarker,p,button) then p.failed = true end
        end,
      })
    end
    p[key] = cell.filters
  end

  local function Unlink(p, side, retiring)
    local flow, m = side.flow, side.m
    local cell = side.cell
    if Busy(m.clip) then return false end
    m.clip:SetPoint("TOPLEFT", m.presence, "BOTTOMRIGHT", -1-cell.step-cell.margin+cell.x, 1+cell.margin+cell.y)
    side.unlinkStarted = true
    m.clip:SetPoint("BOTTOMRIGHT", cell.start, "TOPRIGHT", cell.margin+cell.x, -cell.height-cell.margin+cell.y)
    if m ~= retiring and m.active and flow.region:IsShown() then
      if Busy(m.presence) or not Display.ResumeCenterPresence(m) then return false end
      if side.hidden then m.clip:Show() end
    end
    if flow.endFrame == p.host or p.chunk and flow.endFrame==flow.missingEnd then
      flow.endFrame, flow.x = m.presence, 0
    end
    flow.missingEnd=nil
    flow.rightPair, m.rightPair = nil,nil
    return true
  end

  -- Only the extra, invisible slots belong to the Missing strip. Keep
  -- the countdown, artwork and timer spacing alive across its edits.
  local function clearMarkers(t)
    local host = t.host
    for j=t.markerCount or 0,1,-1 do
      local key = "FAMissing"..j
      -- An add can fail before registration or after creating a frame.
      -- Never inspect assignments or text to distinguish those outcomes.
      local registered=t.markers[j].added or host:GetAuraSlotFrame(key)
      if issecretvalue(registered) or registered==false then error("Uncertain marker registration") end
      if registered then host:SetAuraSlotEnabled(key,false) end
      t.markerCount=j-1
    end
  end
  function Display.ClearTimerMarkers(t)
    if pcall(clearMarkers,t) or pcall(clearMarkers,t) then
      t.owedStrip=nil
      return true
    end
    t.owedStrip=true
    if t.group then afterCombat[t.group]=true end
    return false
  end
  local function detachTimers(p)
    local t = p.timer
    p.host,p.reserve = p.solo,p.soloSlots
    p.solo,p.soloSlots,p.timer,t.borrower = nil,nil,nil,nil
    Display.ClearTimerMarkers(t)
    if not t.live then
      if not pcall(t.host.SetEnabled,t.host,false) then
        if not pcall(t.host.SetEnabled,t.host,false) then t.failed=true end
      end
    end
    return true
  end

  -- If a clip temporarily cannot move, let it keep receiving assignments
  -- until the normal placement retry succeeds. The markers have zero alpha
  -- already. Never reuse a timer host held back by a blocked restoration.
  function Display.DropStripBeforeTimers(t)
    local p=t.borrower
    local driver=p[1] and p[1].flow.region.blizzardAuraDisplay
    if Display.ReleaseRightPair(p) then
      if driver and driver.data and not RestrictedNow() then Display.QueueRightPair(driver.data) end
      return false
    end
    afterCombat[t.group]=true
    return pcall(t.host.SetAlpha,t.host,0) or pcall(t.host.SetAlpha,t.host,0)
  end

  function Display.ReleaseRightPair(p, retiring)
    if not p then return true end
    local wasLive = p.live
    p.live = nil
    local done = true
    for index = 1, p.chunk or 2 do
      local side = p[index]
      if side then
        local ok, freed = pcall(Unlink,p,side,retiring)
        if not ok then ok, freed = pcall(Unlink,p,side,retiring) end
        if ok and freed then
          p[index] = nil
        else
          done = false
          local m = side.m
          -- The first anchor was refused before any clip moved. Keep
          -- the still-valid native markers until the normal retry. A
          -- partially moved clip must take the hidden recovery path.
          if wasLive and index == 1 and not side.unlinkStarted and RestrictedNow()
            and p.host.faEnabled and p.host.faPending == nil then
            p.live = true
            Display.NotePendingRelayout(side.flow.region)
            return false
          end
          if not Busy(m.clip) and pcall(m.clip.Hide,m.clip) then side.hidden = true end
          Display.NotePendingRelayout(side.flow.region)
        end
      end
    end
    if not done then return false end
    if p.timer then return detachTimers(p) end
    if p.host and p.host.faEnabled ~= false and not pcall(p.host.SetEnabled,p.host,false) then
      if not pcall(p.host.SetEnabled,p.host,false) then p.failed = true end
    end
    return true
  end

  local function Join(p,left,right,a,b)
    local x,y = a.rightCell,b.rightCell
    local host = p.host
    if not host then
      local region = left.region
      p.building = true
      local supported
      host, supported = Display.CreateAuraContainer(region,region.blizzardAuraDisplay.data,true,"paired reminders")
      host:SetEnabled(false)
      assert(supported and not Busy(host))
      p.host = host
      host:SetAuraProcessingPolicy(CustomAuraContainerAuraProcessingPolicy.None)
      host:SetUnit("player")
      p.tip = PairMarker(region)
      p.tip:SetSize(1,1)
      local size, fill = Display.GateFill(384,384)
      p.fontSize = size
      p.formatter = assert(Display.GateFormatter(0,nil,fill))
    end
    if Busy(host) then return end
    Bind(p,"FAFirst",x,true)
    Bind(p,"FASecond",y,false)
    assert(not p.failed and p.last)
    local span = 1+x.step+y.step
    host:SetPoint("TOPRIGHT",left.start,"TOPLEFT",span,0)
    p.building = nil
    p[1],p[2] = {flow=left,m=a,cell=x},{flow=right,m=b,cell=y}
    a.rightPair,b.rightPair,left.rightPair,right.rightPair = p,p,p,p
    host:SetEnabled(true)
    assert(host.faEnabled and host.faPending==nil)
    host:UpdateAllAuras()
    a.clip:SetPoint("TOPLEFT",host,"BOTTOMRIGHT",-span-x.margin+x.x,1+x.margin+x.y)
    b.clip:SetPoint("TOPLEFT",p.tip,"TOPLEFT",-y.step-y.margin+y.x,y.margin+y.y)
    b.clip:SetPoint("BOTTOMRIGHT",p.tip,"TOPLEFT",-y.step+y.width+y.margin+y.x,-y.height-y.margin+y.y)
    a.presence:SetEnabled(false)
    b.presence:SetEnabled(false)
    left.endFrame,left.x,right.endFrame,right.x = host,-y.step,host,0
    p.live = true
  end


  -- A strip of Missing helpers. An assigned slot writes one invisible
  -- texture (including at zero stacks). Its left edge backs up one step
  -- and its bottom edge moves the sample clip below the sample. A cleared
  -- slot contributes neither. No addon code reads these assigned labels.
  -- Establish both offsets on a detached, public copy. Refuse uncertain
  -- widths instead of accumulating rounding errors through a long row.
  local test
  local function mark(parent)
    local t=parent:CreateFontString(nil,"BACKGROUND")
    assert(t:SetFont(STANDARD_TEXT_FONT,60,""))
    t:SetWordWrap(false)
    t:SetWidth(0)
    t:SetJustifyH("RIGHT")
    t:SetAlpha(0)
    t:SetPoint("TOPRIGHT",parent,"TOPRIGHT")
    return t
  end

  local function measure(step,tall,px)
    local n=math.floor(step*px*5+.5)
    if n<32 or n>1910 or tall*px>390 then return end
    if not test then
      local h=PairMarker(UIParent)
      h:SetSize(1,1)
      h:SetAlpha(0)
      h:SetPoint("TOPRIGHT",UIParent,"TOPRIGHT")
      local text=mark(h)
      local ruler=PairMarker(h)
      ruler:SetPoint("TOPLEFT",text,"TOPLEFT",-8,8)
      ruler:SetPoint("BOTTOMRIGHT",text,"BOTTOMRIGHT",8,-8)
      test={h=h,t=text,r=ruler}
    end
    local upx=PixelsPerUnit(UIParent)
    local unit=1/5
    test.h:SetScale(unit/upx)
    if math.abs(PixelsPerUnit(test.h)-unit)>.000001 then return end
    local function span(k)
      local fill=k and ("|TInterface\\Buttons\\WHITE8X8:2040:%d|t"):format(k) or ""
      test.t:SetText(fill)
      local w,h=test.r:GetWidth(),test.r:GetHeight()
      assert(not issecretvalue(w) and not issecretvalue(h) and w>=15.999 and h>=15.999 and w<2300 and h<2500)
      return w-16,h-16,fill
    end
    local a,b=span()
    local w=span(n)
    if w-a<=0 or a>30 or b>300 then return end
    local best,residual
    local center=math.floor(n*n/(w-a)+.5)
    for k=math.max(8,center-3),math.min(2030,center+3) do
      local err=math.abs(span(k)-a-5*step*px)
      if not best or err<residual then best,residual=k,err end
    end
    if not best then return end
    -- One bounded correction for font scaling on fractional UI scales.
    -- Validate the *result* below, with independent samples. Never fit
    -- or query an assigned text or an anchor downstream of a reader.
    if residual>.02 then
      local correction=step*px/(span(best)-a)
      if math.abs(correction/unit-1)>.02 then return end
      unit=correction
      test.h:SetScale(unit/upx)
      if math.abs(PixelsPerUnit(test.h)-unit)>.000001 then return end
      a,b=span()
    end
    local prev=span(best-5)
    local full,high,fill=span(best)
    local nextWidth=span(best+5)
    local again,repeatHeight=span(best)
    local zero,blankHeight=span()
    -- The eight positions together may drift by at most .16 pixels.
    if math.abs((full-a)*unit-step*px)>.02 or (high-b)*unit<tall*px+4 or math.abs(full-prev-5)>2 or math.abs(nextWidth-full-5)>2
      or math.abs(again-full)>.01 or math.abs(repeatHeight-high)>.01
      or math.abs(zero-a)>.01 or math.abs(blankHeight-b)>.01 then return end
    return {x=a*unit/px,y=b*unit/px,scale=unit/px,formatter=assert(Display.GateFormatter(0,nil,fill))}
  end

  local function addStripSlot(p,j,side,format)
    local host=p.host
    local slot=p.reserve[j]
    local key="FAMissing"..j
    if not slot then
      slot={}
      p.reserve[j]=slot
      host:AddAuraSlot(key,"HELPFUL",{candidateFilters=side.cell.filters,initializeFrame=function(button)
        PairButton(button)
        local h=PairMarker(button)
        h:SetSize(1,1)
        h:SetAlpha(0)
        slot.text=mark(h)
        button:SetApplicationCount(slot.text,{formatter=format.formatter})
        slot.button,slot.h=button,h
      end})
      assert(slot.h)
      slot.added=true
    else
      host:SetAuraSlotCandidateFilters(key,side.cell.filters)
      slot.button:SetApplicationCount(slot.text,{formatter=format.formatter})
    end
    local cell=side.cell
    slot.h:SetScale(format.scale)
    -- Stage every slot on the common origin. Only bind to individual
    -- starts once all old predecessor links have been replaced, so slot
    -- reuse across a reorder cannot temporarily point back to itself.
    slot.h:SetPoint("TOPRIGHT",host,"TOPRIGHT",0,0)
    side.shift=(cell.step+format.x)/format.scale
    host:SetAuraSlotEnabled(key,true)
    side.slot=slot
  end

  local function linkStrip(p,parent,sides,px,format)
    local host=p.host
    if not host then
      local ok
      host,ok=Display.CreateAuraContainer(parent,sides[1].flow.region.blizzardAuraDisplay.data,true,"missing strip")
      p.host=host
      host:SetEnabled(false)
      assert(ok and not Busy(host))
      host:SetAuraProcessingPolicy(CustomAuraContainerAuraProcessingPolicy.None)
      host:SetUnit("player")
      host:SetPoint("TOPLEFT",parent,"TOPLEFT")
    end
    assert(host.faEnabled==false and not Busy(host) and PixelsPerUnit(host)==px)
    for j,side in ipairs(sides) do addStripSlot(p,j,side,format) end
    for j=#sides+1,#p.reserve do host:SetAuraSlotEnabled("FAMissing"..j,false) end
    p.chunk,p.px,p.retry,p.format=#sides,px,nil,format
    for j,s in ipairs(sides) do
      p[j]=s
      s.flow.rightPair,s.m.rightPair=p,p
    end
    host:SetEnabled(true)
    assert(host.faEnabled and host.faPending==nil)
    for j,s in ipairs(sides) do
      local a,t,m=s.cell,s.slot.text,s.m
      local x,y=a.x-a.step-format.x,a.y+format.y
      m.clip:SetPoint("TOPLEFT",t,"BOTTOMRIGHT",x-a.margin,y+a.margin)
      m.clip:SetPoint("BOTTOMRIGHT",t,"BOTTOMRIGHT",x+a.width+a.margin,y-a.height-a.margin)
      m.presence:SetEnabled(false)
      assert(m.presence.faEnabled==false)
      s.flow.endFrame,s.flow.x,s.flow.missingEnd=t,0,t
    end
    p.live,p.pendingStrip=true,true
  end

  local function strip(group,flows,ok,anchor)
    if not anchor then return end
    local p=anchor.faMissingStrip
    local n=0
    if ok then
      for j=1,math.min(8,#flows) do
        if not Part(flows[j]) then break end
        n=j
      end
    end
    if p and not p.live and p.chunk then
      for j=1,p.chunk do
        if p[j] then
          if RestrictedNow() then afterCombat[group]=true;return end
          if not Display.ReleaseRightPair(p) then return end
          break
        end
      end
    end
    if p and p.live then
      local same=n==p.chunk and p.host.faEnabled and not p.host.faPending
      if same then
        for j=1,n do
          local s=p[j]
          if flows[j]~=s.flow or s.flow.rightPair~=p or s.flow.endFrame~=s.slot.text
            or s.m.rightCell~=s.cell or s.flow.start~=s.cell.start or s.m.presence.faEnabled
            or not RestrictedNow() and (PixelsPerUnit(s.flow.region)~=p.px or PixelsPerUnit(anchor)~=p.px) then
            same=false;break
          end
        end
      end
      if same then return p end
      if not Display.ReleaseRightPair(p) then afterCombat[group]=true;return end
    end
    if n<3 or p and (p.failed or p[1]) then return end
    if RestrictedNow() then afterCombat[group]=true;return end
    local px=PixelsPerUnit(anchor)
    if not px or Busy(anchor) then return end
    local sides={}
    local step,tall=nil,0
    for j=1,n do
      local f=flows[j]
      local m=Part(f)
      local a=m.rightCell
      for key in pairs(a.filters) do if key~="includeSpellIDs" then return end end
      if PixelsPerUnit(f.region)~=px or PixelsPerUnit(f.start)~=px or PixelsPerUnit(m.clip)~=px or Busy(f.start) or Busy(m.clip) or Busy(m.presence)
          or step and a.step~=step or f.rightPair and f.rightPair.chunk then return end
      step,tall=a.step,math.max(tall,a.tall)
      sides[j]={flow=f,m=m,cell=a}
    end
    if not p then p={reserve={}};anchor.faMissingStrip=p end
    if math.abs(step*px-math.floor(step*px+.5))>.001 then return end
    if p.declinedStep==step and p.declinedHeight==tall and p.declinedPx==px then return end
    local success,format=pcall(measure,step,tall,px)
    if not success or not format then
      p.declinedStep,p.declinedHeight,p.declinedPx=step,tall,px
      return
    end
    for j,s in ipairs(sides) do
      if s.flow.rightPair and not Display.ReleaseRightPair(s.flow.rightPair) then return end
      if not s.m.presence.faEnabled or s.flow.endFrame~=s.m.presence then return end
    end
    if not pcall(linkStrip,p,anchor,sides,px,format) then
      p.failed=true
      Display.ReleaseRightPair(p)
      return
    end
    return p
  end

  -- Both sets use independent HELPFUL player slots with the same processing
  -- policy. Move only the transparent markers to the timer host. Its
  -- parent, level, alpha, artwork and all timer filters stay as configured.
  local function combine(p,t,flows,group)
    local host=t.host
    if not p.format or not t.live or t.retired or t.group~=group or t.failed or t.owedStrip or t.borrower
      or p.chunk+#t.liveCells~=#flows or not host.faEnabled or host.faPending~=nil
      or not p.host.faEnabled or p.host.faPending~=nil or Busy(host) or Busy(p.host)
      or PixelsPerUnit(host)~=p.px then return end
    for j=1,p.chunk do
      local s=p[j]
      if s.flow~=flows[j] or s.flow.region:GetParent()~=host:GetParent()
        or Busy(s.flow.start) or Busy(s.m.clip) or Busy(s.m.presence) then return end
    end
    for j,s in ipairs(t.liveCells) do
      if s.flow~=flows[p.chunk+j] or s.parked then return end
    end
    local original=p.host
    original:SetEnabled(false)
    assert(original.faEnabled==false and original.faPending==nil)
    t.markers=t.markers or {}
    p.solo,p.soloSlots,p.timer,t.borrower=original,p.reserve,t,p
    p.host,p.reserve=host,t.markers
    for j=1,p.chunk do
      t.markerCount=j
      addStripSlot(p,j,p[j],p.format)
    end
    -- All reused markers first point to the host. CommitMissingStrip
    -- reconnects them to their starts only after every row join succeeds.
    for j=1,p.chunk do
      local s=p[j]
      local a,m,label=s.cell,s.m,s.slot.text
      local x,y=a.x-a.step-p.format.x,a.y+p.format.y
      m.clip:SetPoint("TOPLEFT",label,"BOTTOMRIGHT",x-a.margin,y+a.margin)
      m.clip:SetPoint("BOTTOMRIGHT",label,"BOTTOMRIGHT",x+a.width+a.margin,y-a.height-a.margin)
      s.flow.endFrame,s.flow.missingEnd=label,label
    end
    p.pendingStrip=true
  end
  function Display.TryCombinedStrip(p,t,flows,group)
    if p.timer or p.comboFailed or RestrictedNow() then return end
    if not pcall(combine,p,t,flows,group) then
      p.comboFailed=true
      local driver=p[1] and p[1].flow.region.blizzardAuraDisplay
      if Display.ReleaseRightPair(p) and driver and driver.data then Display.QueueRightPair(driver.data) end
    end
  end

  function Display.CommitMissingStrip(p)
    if not p.live or RestrictedNow() then return true end
    for j=1,p.chunk do
      local flow=p[j].flow
      if not flow.startPlaced or j<p.chunk and not flow.followerPlaced or p.retry then
        p.failed=true
        Display.ReleaseRightPair(p)
        return false
      end
    end
    if p.pendingStrip then
      p.pendingStrip=nil
      for j=1,p.chunk do
        local s=p[j]
        if not pcall(s.slot.h.SetPoint,s.slot.h,"TOPRIGHT",s.flow.start,"TOPLEFT",s.shift,0) then
          p.failed=true
          Display.ReleaseRightPair(p)
          return false
        end
      end
    end
    return true
  end


  function Display.ArrangeRightPairs(group,flows,anchor)
    local ok = not WeakAuras.IsOptionsOpen() and not (WeakAuras.IsPaused and WeakAuras.IsPaused()) and not Display.FlowGroupOwned(group) and not Display.MergesAcross(group)
    local stripPool=strip(group,flows,ok,anchor)
    for index,flow in ipairs(flows) do
      local p = flow.rightPair
      if p and not p.chunk and (not ok or not p.live or not p.host.faEnabled or p.host.faPending ~= nil
          or flow == p[1].flow and flows[index+1] ~= p[2].flow
          or flow == p[2].flow and flows[index-1] ~= p[1].flow
          or not Part(flow)) then Display.ReleaseRightPair(p) end
    end
    if not ok then return end
    -- Limit initial native allocations. Each pair needs two groups,
    -- each created by the client in batches of ten. Leave excess
    -- reminders fully functional through their individual helpers.
    local room = 8
    for _,flow in ipairs(flows) do
      local p = flow.rightPair
      if p and p.live and p[1].flow == flow then room = room - (p.chunk and 4 or 1) end
    end
    if room <= 0 then return stripPool end
    local restricted = RestrictedNow()
    for index=(stripPool and stripPool.chunk or 0)+1,#flows-1 do
      local left,right = flows[index],flows[index+1]
      if not left.rightPair and not right.rightPair then
        local a,b = Part(left),Part(right)
        if a and b and a ~= b and a.presence.faEnabled and b.presence.faEnabled
          and left.endFrame == a.presence and right.endFrame == b.presence
          and b.rightCell.width+2*b.rightCell.margin <= 360
          and not Busy(left.start) and not Busy(right.start) then
          if restricted then afterCombat[group] = true; return end
          local x,y = RowOffset(right,left)
          local px = PixelsPerUnit(left.region)
          if px and px == PixelsPerUnit(right.region) and x == 0 and y == 0 and not Busy(a.clip)
            and not Busy(b.clip) and not Busy(a.presence) and not Busy(b.presence) then
            local p = left.region.faRightPool or {}
            left.region.faRightPool = p
            if not p.failed and not p.building and not p[1] and not p[2] then
              if not pcall(Join,p,left,right,a,b) then
                p.failed = true
                Display.ReleaseRightPair(p)
              elseif p.live then
                room = room - 1
                if room == 0 then return stripPool end
              end
            end
          end
        end
      end
    end
    return stripPool
  end
end

-- Compatible Remaining Time members use the same filters and native timer
-- bindings as independent displays. Each has a countdown, icon+swipe and
-- forward measurement. Centred rows also need a reverse half-width slot.
-- The ordinary lists remain available for edits, hides and any failed setup.
do
  local cap = 8
  local function part(f,group)
    local r = f and f.region
    local d = r and r.blizzardAuraDisplay
    local i = d and d.active and d.flow == f and d.instances and d.instances[1]
    if not i or d.instances[2] or d.probeBuild or d.groupResultOwned or d.gridMember or d.screenMemberMode
       or f.home or f.startPrewired or f.content or not f.start
       or not f.remain or f.endFrame ~= f.remain
       or i.boundUnit ~= "player" or not i.visible or not i.applied or i.unitGlow or i.slotMain
       or i.chained or i.independent or i.previewMuted or i.retainedMuted or i.styleEarly
       or i.flowMeasureActive or i.flowShadowActive or i.timeTail or not i.single
       or i.single.listDisabled or i.recipientRetry or i.anchoredTo ~= r or not i.anchored
       or not i.container.faEnabled or i.container.faPending ~= nil or i.container.faStalePoints
       or r.faTimeTailMember or r.faFrameReader or r.faFrameBinding or r.secretAuraSamplesActive
       or not r:IsVisible() or Busy(r) or Busy(i.container) or Busy(f.start) then return end
    local stock=i.flowRemainSlots and i.flowRemainSlots[FLOW_REMAIN]
    if not stock or not stock.complete or not stock.enabledApplied or f.remain ~= stock.text then return end
    if f.growth == GROWTH.CENTER_HORIZONTAL then
      local half=i.flowRemainSlots[FLOW_REMAIN_SHADOW]
      if not f.shadowStart or Busy(f.shadowStart) or f.shadowKind ~= "remain"
          or not half or not half.complete or not half.enabledApplied or f.shadowRemain ~= half.text then return end
    elseif f.shadowStart or f.growth ~= GROWTH.RIGHT then return end
    local icon=i.single.slots and i.single.slots.FARemainIcon
    if not icon or not icon.used or not icon.enabledApplied or not icon.button then return end
    for key,v in pairs(i.single.slots) do
      if v.used and key ~= "FARemainIcon" then return end
    end
    local data = d.data
    if not data or data ~= i.data or Display.FlowGroup(data) ~= group or data.regionType ~= "icon"
       or data.triggers[2] or (data.conditions and next(data.conditions)) or data.useTooltip
       or data.frameLevel or data.frameStrata and data.frameStrata ~= 1
       or data.scale and data.scale ~= 1 or data.anchorFrameParent or data.anchorFrameType and data.anchorFrameType ~= "SCREEN"
       or data.load and data.load.use_combat ~= nil or Display.MaxAuras(data) ~= 1 then return end
    local cfg = data.blizzardAuraDisplay
    if not cfg or cfg.glow or cfg.unitGlow or cfg.tooltip
       or not cfg.actionSounds and cfg.soundMode and cfg.soundMode ~= "none"
       or Display.FlashLength(data) > 0 or Display.AuraAnimation(data,"start")~="none" or Display.AuraAnimation(data,"main")~="none" then return end
    for _,anim in pairs(data.animation or {}) do
      if type(anim)=="table" and anim.type and anim.type~="none" then return end
    end
    for _,action in pairs(data.actions or {}) do
      if type(action)=="table" and (action.do_sound or action.do_custom or action.do_message) then return end
    end
    for _,e in ipairs(data.subRegions or {}) do
      if e.secretAuraDetached or Display.IsDetachedElement(data,e) then return end
      if e.type=="subtext" then
        if e.text_visible ~= false and e.text_text ~= "%p" and e.text_text ~= "%l" then return end
      elseif e.type ~= "subbackground" and e.type ~= "subborder" then return end
    end
    local t = Display.GetTrigger(data)
    if not t or t.unit ~= "player" or t.debuffType ~= "HELPFUL" or Display.FilterString(t) ~= "HELPFUL"
       or Display.ShowOn(t) ~= "showOnActive" or not Display.RemainingWindow(t)
       or Display.StackFilter(t) or Display.TotalFilter(t) or t.ignoreDead or t.ignoreDisconnected or t.ignoreInvisible or t.ignoreSelf or t.unitExists
       or t.useUnitNames or t.useUnitRoles or t.useUnitClass or t.useHostility or Display.IncludesPets(t)
       or t.secretTracking or t.secretGained or t.auraTracking and t.auraTracking~="native" then return end
    local candidates = Display.CandidateFilters(data)
    local ids = candidates and candidates.includeSpellIDs
    if not ids or not next(ids) then return end
    -- An unlimited maximum only leaves out auras without a timer (RawCandidateFilters).
    for k, v in pairs(candidates) do if k ~= "includeSpellIDs" and not (k == "maxDuration" and v == math.huge) then return end end
    return i,t,candidates
  end

  -- During the pooled icon initializer only. A static probe measures plain
  -- texture markup. Never read the assigned label or its resulting width.
  function Display.TimerGateWidth(slot,button,region,data,t,width,margin,px)
    local f=region.blizzardAuraDisplay.flow
    if not px or px~=PixelsPerUnit(region) or RestrictedNow() or not f
        or f.start~=Display.ContentAnchor(region) or margin*px<16 then return end
    local _,gap=Display.FlowGrowth(data)
    local length=width+gap
    if gap<0 or 4*length < width+1.5*margin+10/px then return end
    for _,e in ipairs(data.subRegions or {}) do
      if e.type=="subborder" and e.border_visible~=false then
        local reach=math.abs(tonumber(e.border_offset) or 0)+(tonumber(e.border_size) or 2)
        if reach*(e.border_ppscale and 1 or px)>margin*px/2-4 then return end
      end
    end
    -- The duration slot owns this label. Never reuse a bound label if
    -- its button is replaced or add a second native slot for this key.
    local saved=slot.flowRemainSlots.gateWidth
    if saved and saved.button~=button then return end
    slot.flowRemainSlots.gateWidth=saved or {button=button,inlineGate=true}
    local m,fill=MeasureText(region,slot,"gateWidth",data,t,GROWTH.RIGHT,f.start,length)
    if not m or m.back~=f.remainBack then return end
    local h=m.helper or CreateFrame("Frame",nil,button,"DisableUntrustedLayoutScriptsTemplate")
    m.helper=h
    h:EnableMouse(false)
    -- The helper and clip are unsized. Their centres double the edge
    -- twice. Padding keeps both axes positive even with empty text.
    local pad=2*(width+margin)
    h:SetPoint("TOPLEFT",m.text,"TOPLEFT",-pad,pad)
    h:SetPoint("CENTER",m.text,"TOPRIGHT",0,0)
    m.pad,m.offset=pad,-pad-0.75*margin-2/px
    return m,fill
  end

  -- The gate button and the timer slot have identical filter and sort.
  -- For a plain %p, use the gate swipe's own formatter.  Leave the gate
  -- label, including its independent open/closed and width rules, alone.
  -- This runs only while styling a pooled slot on a disabled container.
  function Display.TimerDigits(me,region,data,op,x,width,height,margin,px)
    if not me.inlineWidth or not px or op~="<" or not x or x<1 or x>3600 or x%1~=0
        or not data.cooldown or OmniCC or ElvUI or RestrictedNow() then return end
    -- Only one plain, opaque timer with room inside this gate.
    local e,index
    for i,t in ipairs(data.subRegions) do
      if t.type=="subtext" and t.text_visible~=false and t.text_text=="%p" then
        if e then return end
        e,index=t,i
      end
    end
    if not e or e.text_text_format_p_time_format~=0 or e.text_text_format_p_time_dynamic_threshold~=0
        or e.text_text_format_p_time_mod_rate==false or not e.text_fontSize
        or e.text_selfPoint~="AUTO" or e.text_automaticWidth~="Auto" or e.rotateText~="NONE"
        or (e.anchor_point~="CENTER" and e.anchor_point~="OUTER_BOTTOM")
        or (e.text_anchorXOffset or e.anchorXOffset or 0)~=0
        or math.abs(e.text_anchorYOffset or e.anchorYOffset or 0)>1
        or math.abs(e.text_shadowXOffset or 0)>1 or math.abs(e.text_shadowYOffset or 0)>1
        or (e.text_alpha or 1)~=1 or e.text_color and (e.text_color[4] or 1)~=1
        or width<2.5*e.text_fontSize or margin<height*0.05+1.5*e.text_fontSize+3/px then return end
    local function same(v,want)
      return not issecretvalue(v) and v==want
    end
    local c=me.cooldown
    if not (c.GetCountdownFontString and c.SetCountdownFormatter and c.GetCountdownFormatter
        and c.GetHideCountdownNumbers and c.GetMinimumCountdownDuration and c.GetUseAuraDisplayTime) then return end
    local fmt=assert(Private.GetDurationTextFormatter(e.text_text_format_p_time_legacy_floor and 0 or 99,
      0,e.text_text_format_p_time_precision or 1,false,0,
      {key="pooled-less-"..x,baseVisible=false,conds={{0,x,nil,true}}}))
    local numbers=c:GetCountdownFontString()
    if issecretvalue(numbers) or not numbers then return end
    local h=me.digitLayer
    if not h then
      h=CreateFrame("Frame",nil,me.clip,"DisableUntrustedLayoutScriptsTemplate")
      me.digitLayer=h
      h:EnableMouse(false)
      h:Hide()
      numbers:SetParent(h)
    end
    assert(same(numbers:GetParent(),h))
    numbers:SetDrawLayer("OVERLAY",0)
    -- Follow the original text's nominal box and layer, independently
    -- of the pixel-rounded icon. Its parent still clips it on a clear.
    h:ClearAllPoints()
    h:SetPoint("TOPLEFT",Display.ContentAnchor(region),"TOPLEFT")
    h:SetSize(width,height)
    if e.anchor_point=="OUTER_BOTTOM" then
      if not me.digitOuter then
        me.digitOuter=CreateFrame("Frame",nil,h,"DisableUntrustedLayoutScriptsTemplate")
        me.digitOuter:EnableMouse(false)
        me.digitOuter:SetPoint("CENTER",h,"CENTER")
      end
      me.digitOuter:SetSize(width*1.1,height*1.1)
    end
    me.digitAttempt=true
    c:SetUseAuraDisplayTime(true)
    c:SetMinimumCountdownDuration(0)
    c:SetCountdownFormatter(fmt)
    c:SetHideCountdownNumbers(false)
    assert(same(c:GetHideCountdownNumbers(),false) and same(c:GetMinimumCountdownDuration(),0)
      and same(c:GetUseAuraDisplayTime(),true) and same(c:GetCountdownFormatter(),fmt))
    Display.StyleText(numbers,{button=h,outer=me.digitOuter},Display.TextSettings(e),"text",18,"CENTER",0,0,data)
    numbers:SetAlpha(1)
    Display.TextLayout(numbers,e.text_automaticWidth,e.text_fixedWidth,e.text_wordWrap)
    return index
  end

  local function prepare(p,slot,f,i,t,candidates)
    local host,region,data=p.host,f.region,i.data
    local n=slot.number
    local key="FATimer"..n
    local method,direction=Display.SortOrder(data,t)
    local width,height=Display.Dimensions(data)
    local _,gap=Display.FlowGrowth(data)
    slot.container,slot.data=host,data
    if not slot.button then
      host:AddAuraSlot(key,"HELPFUL",{
        sortMethod=method, sortDirection=direction, candidateFilters=candidates,
        initializeFrame=function(button)
          slot.button=Display.BuildNativeButton(host,button,false,nil,true)
        end})
      assert(slot.button)
    else
      host:SetAuraSlotCandidateFilters(key,candidates)
      host:SetAuraSlotSortMethod(key,method,direction)
    end
    local native=slot.button
    native.instance,native.region,native.record=slot,region,1
    native.button:SetSize(width,height)
    -- A child of the ordinary reader is two levels above its region.
    -- Use that public level even if the native buttons are inaccessible.
    local level=region:GetFrameLevel()
    assert(not issecretvalue(level))
    native.button:SetFrameLevel(level+2)
    native.button:SetPoint("TOPLEFT",f.start,"TOPLEFT",0,0)
    Display.StyleNative(native,data,region)
    local op,x=Display.RemainingWindow(t)
    slot.styleEarly,slot.lateFailed=true,0
    assert(Display.ConfigureTimeIcon(slot.single,slot,region,data,t,op,x))
    local button=slot.single.slots[slot.timeIconKey].button
    button:SetFrameLevel(level+2)
    local icon=slot.single.slots[slot.timeIconKey]
    if icon.inlineDigits then
      local frame=assert(native.elementFrames["shared"..icon.inlineDigits])
      local depth=frame:GetFrameLevel()
      assert(not issecretvalue(depth) and type(depth)=="number")
      icon.digitLayer:SetFrameLevel(depth)
      icon.digitLayer:Show()
    end
    assert(host:SetAuraSlotEnabled(key,not icon.inlineDigits)~=false)
    if icon.inlineDigits and host.IsAuraSlotEnabled then
      local active=host:IsAuraSlotEnabled(key)
      assert(not issecretvalue(active) and active==false)
    end
    local lower,upper=Display.RemainingRange(t)
    local m=icon.inlineWidth
    if m then
      if slot.flowRemainSlots["FAWidth"..n] then host:SetAuraSlotEnabled("FAWidth"..n,false) end
    else
      m=MeasureText(region,slot,"FAWidth"..n,data,t,GROWTH.RIGHT,f.start,width+gap,lower,upper)
      assert(m and m.complete)
    end
    assert(m.back==f.remainBack and slot.lateFailed==0)
    local side={slot=slot,inst=i,flow=f,start=f.start,measure=m.text,original=f.remain}
    if data.load and data.load.use_alive ~= nil then
      side.aliveData,side.epoch,side.filters=data,region.blizzardAuraDisplay.settingsEpoch,candidates
      side.op,side.limit=op,x
    end
    -- A centred prefix needs the same independent reverse half-step as
    -- each individual list. The client drives both from the same filter.
    local key="FAHalfWidth"..n
    if f.growth == GROWTH.CENTER_HORIZONTAL then
      local sh=MeasureText(region,slot,key,data,t,f.growth.shadow,f.shadowStart,
        Display.FlowHalf(region,width+gap),lower,upper)
      assert(sh and sh.complete and sh.back==f.shadowRemainBack and slot.lateFailed==0)
      side.half,side.originalHalf,side.shadowStart=sh.text,f.shadowRemain,f.shadowStart
    elseif slot.flowRemainSlots[key] then
      host:SetAuraSlotEnabled(key,false)
    end
    slot.styleEarly=nil
    return side
  end

  -- Keep the allocated artwork for reuse, without retaining the last
  -- display definition or its region through a parked timer slot.
  local function unbind(slot)
    local icon=slot.single.slots and slot.single.slots[slot.timeIconKey]
    if icon then icon.gateSerial=nil end
    slot.data=nil
    if slot.button then slot.button.region,slot.button.instance=nil,nil end
  end

  local function resume(side,skip,region)
    unbind(side.slot)
    local i,f=side.inst,side.flow
    local r=f.region
    if f.endFrame==side.measure then f.endFrame=side.original end
    if side.half and f.shadowRemain==side.half then f.shadowRemain=side.originalHalf end
    i.timeTail,r.faTimeTailMember=nil,nil
    if i~=skip and r~=region and i.visible and i.container.faEnabled~=true then
      local h=i.container
      if Busy(h) or not pcall(h.SetEnabled,h,true) and not pcall(h.SetEnabled,h,true) then
        Display.NotePendingRelayout(r)
      end
    end
  end

  local function stop(p,skip,region)
    if not p.live then return end
    local keep = p.borrower and Display.DropStripBeforeTimers(p)
    p.live,p.pendingCommit,p.retired,p.count,p.asleep=nil,nil,nil,nil,nil
    local host=p.host
    if host and not keep then
      if not pcall(host.SetEnabled,host,false) and not pcall(host.SetEnabled,host,false) then
        p.failed=true
        if not Busy(host) then pcall(host.Hide,host) end
      end
    end
    local row=p.group
    for _,side in ipairs(p.liveCells) do if not side.parked then resume(side,skip,region) end end
    p.liveCells,p.group=nil,nil
    if row and RestrictedNow() then afterCombat[row]=true end
  end

  -- During lockdown keep siblings on their current native slots. Their
  -- ordinary lists may hang from an earlier member's restricted width and
  -- be unavailable until the client allows layout changes again.
  local function park(p,n)
    local host=p.host
    if p.liveCells[n].half then host:SetAuraSlotEnabled("FAHalfWidth"..n,false) end
    if p.reserve[n].flowRemainSlots["FAWidth"..n] then host:SetAuraSlotEnabled("FAWidth"..n,false) end
    for _,prefix in ipairs({"FATimer","FAGate"}) do
      host:SetAuraSlotEnabled(prefix..n,false)
    end
  end
  function Display.LeaveTimeTail(p,r,i,reapply)
    if p.live and RestrictedNow() and not p.pendingCommit then
      for n,side in ipairs(p.liveCells) do
        if not side.parked and side.flow.region==r and not Busy(p.host) then
          if pcall(park,p,n) then
            side.parked=true
            p.retired=true
            afterCombat[p.group]=true
            resume(side,i,not reapply and r or nil)
            p.count=p.count-1
            if p.count==0 then
              -- An identical Alive row can return before the combat ends.
              -- All its slots are off. Keep the wiring until the exit pass.
              if side.aliveData and not p.borrower and not reapply and pcall(p.host.SetEnabled,p.host,false)
                and p.host.faEnabled==false and p.host.faPending==nil then
                p.asleep=true
              elseif not (side.aliveData and p.borrower and not reapply) then stop(p) end
            end
            return
          end
          p.failed=true
          break
        end
      end
    end
    stop(p,i,not reapply and r or nil)
  end

  function Display.KeepTimeTail(i,r,unit,force,editor,worldRefresh)
    local p=i.timeTail
    if p.live and p.host.faEnabled and p.host.faPending==nil and unit=="player"
       and not editor and r:IsShown() and i.visible and i.container.faEnabled==false then
      -- Entering the world asks each display to refresh. This token
      -- never rebinds. One accepted request per frame covers them all.
      -- The client continues to process UNIT_AURA for every change.
      if force then
        local now=GetTime()
        -- Missing and timer regions can arrive in either order.
        local link=worldRefresh and p.borrower and p.borrower.live and p.borrower[1]
        if link and worldRefresh[p.host]==link then return true end
        if link or p.lastRefresh~=now then
          local accepted=Display.RequestBoundAuraRefresh(p.host,"player","player",true,true)
          if link and accepted==0 then
            accepted=Display.RequestBoundAuraRefresh(p.host,"player","player",true,true)
          end
          if accepted>0 then
            if link then worldRefresh[p.host]=link end
            p.lastRefresh=now
          else
            -- A refused refresh must still reach the normal retry path.
            stop(p)
            return
          end
        end
      end
      return true
    end
    stop(p)
  end

  local function build(p,group,flows,first,last)
    local leader=flows[first].region
    local px=PixelsPerUnit(leader)
    if not px then return end
    local parent=leader:GetParent()
    if not parent or Busy(parent) or PixelsPerUnit(parent)~=px then return end
    local alpha=leader:GetAlpha()
    if issecretvalue(alpha) or type(alpha)~="number" then return end
    local list={}
    for j=first,last do
      local f=flows[j]
      local i,t,c=part(f,group)
      if not i or PixelsPerUnit(f.region)~=px or f.region:GetParent()~=parent
          or f.region:GetFrameStrata()~=leader:GetFrameStrata()
          or (i.data.alpha or 1)~=(flows[first].region.blizzardAuraDisplay.data.alpha or 1) then return end
      local a=f.region:GetAlpha()
      if issecretvalue(a) or a~=alpha then return end
      list[#list+1]={f,i,t,c}
    end
    local host=p.host
    if not host then
      local ok
      host,ok=Display.CreateAuraContainer(parent,group,true,"remaining timers")
      p.host=host
      host:SetEnabled(false)
      assert(ok and not Busy(host))
      host:SetAuraProcessingPolicy(CustomAuraContainerAuraProcessingPolicy.None)
      host:SetUnit("player")
    end
    assert(host.faEnabled==false and not Busy(host))
    if host:GetParent()~=parent then host:SetParent(parent) end
    host:SetFrameStrata(leader:GetFrameStrata())
    host:SetAlpha(alpha)
    host:SetPoint("TOPLEFT",parent,"TOPLEFT")
    local level=leader:GetFrameLevel()
    assert(not issecretvalue(level))
    host:SetFrameLevel(level+1)
    local cells={}
    for n,args in ipairs(list) do
      local s=p.reserve[n]
      if not s then
        s={number=n,single={},flowRemainSlots={},timeIconKey="FAGate"..n}
        p.reserve[n]=s
      end
      cells[n]=prepare(p,s,args[1],args[2],args[3],args[4])
    end
    for n=#list+1,#p.reserve do
      host:SetAuraSlotEnabled("FATimer"..n,false)
      host:SetAuraSlotEnabled("FAGate"..n,false)
      if p.reserve[n].flowRemainSlots["FAWidth"..n] then host:SetAuraSlotEnabled("FAWidth"..n,false) end
      if p.reserve[n].flowRemainSlots["FAHalfWidth"..n] then host:SetAuraSlotEnabled("FAHalfWidth"..n,false) end
    end
    host:Show()
    p.lastRefresh=nil
    p.group,p.liveCells,p.live,p.count=group,cells,true,#cells
    host:SetEnabled(true)
    assert(host.faEnabled and not host.faPending)

    for _,side in ipairs(cells) do
      side.inst.timeTail,side.flow.region.faTimeTailMember=p,p
      side.flow.endFrame=side.measure
      if side.half then side.flow.shadowRemain=side.half end
    end
    p.pendingCommit=true
    return p
  end

  local function arm(p,anchor)
    local group=p.waiting
    p.waiting=nil
    if group and not p.live and not p.failed and WeakAuras.GetData(group.id)==group
      and Private.regions[group.id] and Private.regions[group.id].region==anchor then
      p.arming=true
      local ok,err=pcall(Display.RechainFlow,group)
      p.arming=nil
      if not ok then
        p.failed=true
        stop(p)
        error(err,0)
      end
    end
  end

  -- A pure reorder moves links but leaves filters and slot numbers alone.
  -- Parking a member must still address its original slot in the host.
  local function prefixIndex(flows,count,side,slot)
    if flows[slot]==side.flow then return slot end
    for pos=1,count do if flows[pos]==side.flow then return pos end end
  end

  -- On resurrection, a follower can still be anchored to a retired
  -- timer's measurement. Resume the exact slot driving that measurement
  -- without moving the follower or rebuilding native artwork in combat.
  local function wake(p,flows,last,centred)
    local first=centred and 0 or last-#p.liveCells
    if first<0 or Busy(p.host) or p.host.faPending~=nil then return end
    for j,s in ipairs(p.liveCells) do
      if flows[first+j]~=s.flow or s.flow.start~=s.start or (s.half~=nil)~=centred then return end
      if s.parked then
        local r=s.flow.region
        local i,t,c=part(s.flow,p.group)
        if not i or i~=s.inst or not s.aliveData or i.data~=s.aliveData or s.epoch~=r.blizzardAuraDisplay.settingsEpoch
          or s.flow.endFrame~=s.original or s.flow.shadowStart~=s.shadowStart or s.flow.shadowRemain~=s.originalHalf
          or r:GetParent()~=p.host:GetParent() or not SameMeasureSettings(s.filters,c) then return end
        local op,x=Display.RemainingWindow(t)
        if op~=s.op or x~=s.limit then return end
      end
    end
    for j,s in ipairs(p.liveCells) do
      if s.parked then
        local slot,r=s.slot,s.flow.region
        s.parked=nil
        s.inst.timeTail,r.faTimeTailMember=p,p
        s.flow.endFrame=s.measure
        if s.half then s.flow.shadowRemain=s.half end
        slot.data,slot.button.region,slot.button.instance=s.inst.data,r,slot
        local icon=slot.single.slots[slot.timeIconKey]
        if s.half then assert(p.host:SetAuraSlotEnabled("FAHalfWidth"..j,true)~=false) end
        if not icon.inlineWidth then assert(p.host:SetAuraSlotEnabled("FAWidth"..j,true)~=false) end
        if not icon.inlineDigits then assert(p.host:SetAuraSlotEnabled("FATimer"..j,true)~=false) end
        assert(p.host:SetAuraSlotEnabled("FAGate"..j,true)~=false)
        s.inst.container:SetEnabled(false)
        assert(s.inst.container.faEnabled==false and s.inst.container.faPending==nil)
        p.count=p.count+1
      end
    end
    if p.asleep then p.host:SetEnabled(true) end
    assert(p.host.faEnabled and p.host.faPending==nil)
    p.asleep,p.retired=nil,nil
  end

  function Display.PrepareTimeTail(anchor,group,flows,g)
    -- Keep the authored order. Only a leading run can share on centred
    -- rows, with at most four extra reverse measurements per anchor.
    local centred=g==GROWTH.CENTER_HORIZONTAL
    local last=#flows
    if centred then
      last=0
      while last<4 and flows[last+1] and flows[last+1].remain do last=last+1 end
    end
    local p=anchor.faTimeTail
    if p and p.borrower and not p.live then afterCombat[group]=true;return end
    if p and p.owedStrip and not RestrictedNow() and not Display.ClearTimerMarkers(p) then
      p.failed=true
      stop(p)
    end
    local permitted=(g==GROWTH.RIGHT or centred and CanJoinTail(group))
      and Display.CanShareTimerArtwork() and not Display.FlowGroupOwned(group)
      and not Display.MergesAcross(group) and not WeakAuras.IsOptionsOpen()
      and not (WeakAuras.IsPaused and WeakAuras.IsPaused())
    if p and p.live then
      if permitted and group==p.group and RestrictedNow() and (p.host.faEnabled or p.asleep) then
        afterCombat[group]=true
        if p.retired and last>=#p.liveCells and not pcall(wake,p,flows,last,centred) then
          stop(p)
          return
        end
        if p.asleep then return end
        return p
      end
      local first=last-#p.liveCells
      if permitted and group==p.group and p.host.faEnabled and not p.retired
          and (centred and first==0 or not centred and (#p.liveCells==cap or first<1 or not flows[first].remain)) then
        local same=true
        for j,s in ipairs(p.liveCells) do
          if (flows[first+j]~=s.flow and not (centred and prefixIndex(flows,last,s,j)))
              or s.flow.start~=s.start or s.inst.timeTail~=p
              or s.flow.remain~=s.original or s.flow.endFrame~=s.measure
              or centred and (not s.half or s.shadowStart~=s.flow.shadowStart or s.half~=s.flow.shadowRemain
                or Busy(s.shadowStart) or Busy(s.start))
              or not centred and s.half then same=false;break end
        end
        if same then return p end
      end
      stop(p)
    end
    if not permitted or p and p.failed or last<2 then return end
    local first=last
    if not flows[first].remain then return end
    local lead=flows[first].region.blizzardAuraDisplay
    local instance=lead and lead.instances and lead.instances[1]
    local slots=instance and instance.single and instance.single.slots
    if not slots or not slots.FARemainIcon or not slots.FARemainIcon.used then return end
    while first>1 and first>last-cap+1 and flows[first-1].remain do first=first-1 end
    if first==last then return end
    if RestrictedNow() then afterCombat[group]=true;return end
    if not p then p={reserve={}};anchor.faTimeTail=p end
    if p.arming then
      local ok,result=pcall(build,p,group,flows,first,last)
      if ok then return result end
      p.failed=true
      stop(p)
      if p.host then pcall(p.host.SetEnabled,p.host,false) end
      for _,slot in ipairs(p.reserve) do unbind(slot) end
    elseif not p.waiting then
      p.waiting=group
      C_Timer.After(0,function() arm(p,anchor) end)
    end
  end

  local function commit(p,flows,pending)
    for j,s in ipairs(p.liveCells)do
      local pos=s.half and assert(prefixIndex(flows,#p.liveCells,s,j)) or j
      assert(s.flow.start==s.start and s.flow.startPlaced and (pos==#p.liveCells or s.flow.followerPlaced))
      if s.half then
        assert(s.flow.shadowStart==s.shadowStart and s.flow.shadowRemain==s.half and s.shadowStart.faPlace)
        local nextFlow=flows[pos+1]
        local nextStart=nextFlow and nextFlow.shadowStart or flows[1].start
        assert((not nextFlow or s.flow.followerPlaced) and nextStart.faPlace and nextStart.faPlace[2]==s.half)
      end
      if pending then s.inst.container:SetEnabled(false) end
      assert(s.inst.container.faEnabled==false)
    end
  end

  function Display.CommitTimeTail(p,flows)
    local pending=p.pendingCommit
    -- A live prefix also has two joins to the following display. On an
    -- unrestricted rechain, refuse either broken edge before keeping it.
    if not pending and (not p.live or not p.liveCells[1].half or RestrictedNow()) then return true end
    p.pendingCommit=nil
    if pcall(commit,p,flows,pending) then return true end
    p.failed=true
    stop(p)
    return false
  end
end

function Display.RechainFlow(group, exitFrames)
  if not group then return end
  if loadScan > 0 then queued[group] = true; return end
  local owner = Private.regions[group.id]
  local anchor = owner and owner.region
  local pool = anchor and anchor.faMeasuredTail
  if pool and pool.popup and pool.popup.owed and not RestrictedNow() then Display.StopPopup(pool.popup) end
  if pool and (pool.live or pool.owed) and not CanJoinTail(group) then Display.ReleaseShadowPool(pool) end
  -- Profiling breakdown of a rechain (no cost unless profiling runs).
  Private.StartProfileSystem("aura (modern) - group layout: merge")
  Display.RefreshFlowMerge(group)
  Private.StopProfileSystem("aura (modern) - group layout: merge")
  Private.StartProfileSystem("aura (modern) - group layout: grid")
  Display.RebuildGrid(group)
  Private.StopProfileSystem("aura (modern) - group layout: grid")
  if Display.FlowGrid(group) then Display.UpdateFlowClip(group) return end
  if group.blizzardFlowFrames == "UNITFRAME" or group.blizzardFlowFrames == "NAMEPLATE" then
    Display.UpdateFlowClip(group)
    local combat, needsRetry = InCombatLockdown(), false
    for _, childID in ipairs(group.controlledChildren or {}) do
      local entry = Private.regions[childID]
      local native = entry and entry.region and entry.region.blizzardAuraDisplay
      if native and native.active and native.soloUnitFrame ~= nil
        and (group.blizzardFlowFrames == "UNITFRAME" or native.soloUnitFrame)
        and not Display.SyncUnitGroupPresence(entry.region, group) then
        needsRetry = true
      end
      if not combat and StaleGrowth(group, childID) and not staleRebuilds[childID] then
        staleRebuilds[childID] = true
        C_Timer.After(0, function()
          staleRebuilds[childID] = nil
          local child = WeakAuras.GetData(childID)
          if child and not InCombatLockdown() and StaleGrowth(group, childID) then WeakAuras.Add(child) end
        end)
      end
    end
    if needsRetry then
      afterCombat[group] = true
      -- An unrestricted frame can refuse once, too. Allow one next-frame
      -- retry, then wait for a real edit, layout, or restriction change.
      if not RestrictedNow() and not presenceRetries[group] then
        presenceRetries[group] = true
        C_Timer.After(0, function()
          if presenceRetries[group] and WeakAuras.GetData(group.id) == group then Display.RechainFlow(group) end
        end)
      end
    else
      presenceRetries[group] = nil
    end
    Display.RelinkFlowUnits(group, nil, exitFrames)
    return
  end
  local combat = InCombatLockdown()
  layingOut = combat and group or nil
  if combat then afterCombat[group] = afterCombat[group] or "again" end
  local flows, modernFlows = {}, {}
  local rightPairs
  local g = GROWTH[group.blizzardFlowGrowth] or GROWTH.RIGHT
  -- ForeverAuras: a group-owned row (FlowGroupOwned) starts at the group's
  -- own anchor and chains every member in the group's order; ordinary
  -- displays join the chain like the rest (also with Centered growth), and
  -- the chain reads no member's own offset (their content frames carry it).
  local owned = Display.FlowGroupOwned(group)
  local originFrame, originPoint
  if owned then originFrame, originPoint = RowOrigin(group) end
  if owned and not originFrame then owned = false end
  -- Each child's own region, then its clones (multi-state triggers) in a stable order.
  -- ForeverAuras: in the row's order (Display.FlowOrder: gated members last).
  local members = {}
  -- ForeverAuras: each member's place in the group's own order, to find the
  -- row's reference display (rowFlow below) after the gated members moved.
  local groupPosition, memberPosition = {}, {}
  for index, childID in ipairs(group.controlledChildren or {}) do groupPosition[childID] = index end
  for _, childID in ipairs(Display.FlowOrder(group)) do
    local entry = Private.regions[childID]
    if entry and entry.region then members[#members + 1] = entry.region; memberPosition[entry.region] = groupPosition[childID] end
    local clones = Private.clones and Private.clones[childID]
    if clones and next(clones) ~= nil then
      local cloneIDs = {}
      for cloneId in pairs(clones) do cloneIDs[#cloneIDs + 1] = cloneId end
      table.sort(cloneIDs, function(a, b) return tostring(a) < tostring(b) end)
      for _, cloneId in ipairs(cloneIDs) do
        local clone = clones[cloneId]
        members[#members + 1] = clone
        memberPosition[clone] = groupPosition[childID]
      end
    end
  end
  for _, region in ipairs(members) do
    local native = region.blizzardAuraDisplay
    local normal = region and region.flowNormal
    local flow = native and native.active and native.flow
    if flow and flow.centerMember and (flow.growth ~= g or not region:IsShown()) then
      Display.ReleaseCenterMember(flow)
    end
    if not flow and normal and normal.active then
      -- A hidden display takes no part in the row. It is only sized ahead of time, and
      -- that is done already if nothing about it has changed. Most rows are full of them.
      local ready = not region:IsShown() and normal.sizedGroup == group and normal.sizedGrowth == g and normal.sizedData == normal.data
      if ready then
        local width, height = NormalSize(region, normal.data)
        ready = width == normal.homeWidth and height == normal.homeHeight
      end
      if not ready and Display.FlowNormal(normal.data) == group then
        SizeFlowNormal(region, normal, g, group)
        flow = normal.flow
        flow.home = normal.home
        normal.sizedGroup, normal.sizedGrowth, normal.sizedData = group, g, normal.data
      end
    end
    -- A display not yet rebuilt for the group's current growth joins the
    -- chain when its own rebuild runs.
    if flow and flow.endFrame and flow.growth == g and region:IsShown() then
      flow.region = region
      flow.stand = flow.home and normal.stand and normal.stand.active or nil
      if flow.stand then flow.normal = normal end
      -- Both row modes: ordinary displays that cannot be copied lead the row
      -- (see FlowGroupOwned), then every other member in the group's order.
      -- A Centered row starts a secret distance back (the shadows), where no
      -- ordinary display can be placed: such a display keeps its own position.
      if not flow.home or flow.stand then
        modernFlows[#modernFlows + 1] = flow
        if g == GROWTH.RIGHT and native and native.instances then
          local inst = native.instances[1]
          local m = inst and inst.single and inst.single.missing
          if m and (m.rightCell or m.rightPair) then rightPairs = true end
        end
        if flow.stand then
          NormalWarning(normal, nil)
          if Display.SyncStandSecure(region, normal) then afterCombat[group] = true end
          PlaceNormalRegion(region, normal)
        end
      elseif g.shadow then
        NormalWarning(normal, L["With Centered growth this display keeps its own position: only icons and texts join a centred row (with the old row layout off, also textures, bars and progress textures)."])
        PlaceNormalRegion(region, normal)
      else
        NormalWarning(normal, nil)
        flow.normal = normal
        flows[#flows + 1] = flow
      end
    elseif not region:IsShown() and native and native.flow then
      -- A display that left the row still hangs on the icon of the one before
      -- it. A fight closes everything that hangs on an icon, so one that comes
      -- back during a fight could not be placed and stayed away to the end.
      local left = native.flow
      local place = left.start and not left.home and not left.content and not left.startPrewired and left.start.faPlace
      if place and place[2] ~= region and not RestrictedNow() and not Busy(left.start) then
        PlaceRowPoint(left.start, place[1], region, place[1], 0, 0)
      end
    end
  end
  -- ForeverAuras: the old row layout starts the row at its first display's
  -- own frame, and measures every member's own offset from that display's.
  -- That display stays the group's first member even when the row's order
  -- moved it behind the others (Display.FlowOrder: a gated first member), so
  -- the row keeps its place on the screen; the leading ordinary displays, if
  -- any, come before it as before. Carried on the chain for the clip.
  local rowFlow = flows[1]
  if not rowFlow then
    for _, flow in ipairs(modernFlows) do
      if not rowFlow or (memberPosition[flow.region] or math.huge) < (memberPosition[rowFlow.region] or math.huge) then rowFlow = flow end
    end
  end
  for _, flow in ipairs(modernFlows) do flows[#flows + 1] = flow end
  flows.origin = rowFlow
  local stripPool
  if rightPairs or anchor and anchor.faMissingStrip and (anchor.faMissingStrip.live or anchor.faMissingStrip.timer) then stripPool=Display.ArrangeRightPairs(group,flows,anchor) end
  local timeTail
  if anchor and (anchor.faTimeTail or g == GROWTH.RIGHT and flows[2] and flows[#flows].remain
      or g == GROWTH.CENTER_HORIZONTAL and flows[2] and flows[1].remain and flows[2].remain) then
    timeTail = Display.PrepareTimeTail(anchor,group,flows,g)
  end
  if stripPool and stripPool.live and timeTail and g == GROWTH.RIGHT then
    Display.TryCombinedStrip(stripPool,timeTail,flows,group)
  end
  if g == GROWTH.CENTER_HORIZONTAL and (owned or not CenterPair(group, flows, rowFlow)) then
    for _, flow in ipairs(flows) do
      if flow.centerMember and not Display.ReleaseCenterMember(flow) then afterCombat[group] = true end
    end
  end
  -- Centred: the shadows run backwards from the first display's centre point,
  -- and the visible row starts where they end, half a spacing on.
  local previous, shadowEnd
  -- The row's centre (Centered growth) or start corner: the group's anchor
  -- for a group-owned row, else the reference display's own frame.
  local rowFrame = owned and originFrame or rowFlow and (rowFlow.home or rowFlow.region)
  local rowPoint = owned and originPoint or (g.shadow and g.centerPoint or g.start)
  local snapX, snapY = SnapOffset(rowFrame, rowPoint)
  -- ForeverAuras: a group-owned row lines up across the row with the group's
  -- anchor point like a Dynamic Group's children: the row's cross size (its
  -- first display's, RowStep) is centred on a CENTER/LEFT/RIGHT point, hangs
  -- from a TOP point and stands on a BOTTOM one (CrossOffset; the same
  -- rule as rows on unit frames). Before, the row's top-left corner sat on
  -- the point whatever it was, so a centred row hung below its anchor.
  if owned and flows[1] then
    local _, _, rowWidth, rowHeight = RowStep(group, g, flows)
    local crossX, crossY = CrossOffset(group, g, g.sign[1] ~= 0 and rowHeight or rowWidth)
    snapX, snapY = snapX + crossX, snapY + crossY
  end
  if pool and (pool.live or pool.owed) and not flows[1] then Display.ReleaseShadowPool(pool) end
  if g.shadow and flows[1] then
    local firstRegion = flows[1].region
    local spacing = Display.FlowSpacing(group, firstRegion, 0) - 0
    local halfSpacing = Display.FlowHalf(firstRegion, spacing)
    -- ForeverAuras (1.4.8-dev.13, Dan's test rows on dev.12): a Centered row
    -- starts half its length back from the centre. An icon is often an odd
    -- number of pixels wide (29 units is 35 pixels at 1.2 a unit), so an odd
    -- number of icons puts the row's start on a half pixel. Every edge in
    -- the row is then a rounding tie and they do not all go the same way:
    -- measured, Centered rows with three icons showing drew the first two a
    -- pixel narrow with a one pixel gap between them, and rows with two or
    -- four were clean, at scale 1 and at 1.2 alike. The shadows are started
    -- a quarter pixel along the row, on their own start frame, which is not
    -- rounded (an offset on a rounded frame would be rounded away). The
    -- row's start is then a quarter or three quarters of a pixel past a
    -- whole one, never a half, whatever the count, and every edge rounds
    -- alike. The row sits a quarter pixel off true centre.
    local shadowX, shadowY = snapX, snapY
    do
      local px = PixelsPerUnit(firstRegion)
      if px and px > 0 then
        shadowX, shadowY = snapX + g.sign[1] * 0.25 / px, snapY + g.sign[2] * 0.25 / px
      end
    end
    for _, flow in ipairs(flows) do
      if flow.shadowStart and flow.shadowKind then
        if not combat then FreshFrame(flow, "shadowStart", "shadowSize", flow.region) end
        local start = flow.shadowStart
        if combat or flow.centerMember then
          local placed
          if shadowEnd then placed = Repoint(start, g.shadow.start, shadowEnd[1], shadowEnd[2], shadowEnd[3], shadowEnd[4])
          else placed = Repoint(start, g.shadow.start, rowFrame, rowPoint, shadowX, shadowY) end
          -- ForeverAuras (dev.82, Astra's dev.81 review): a refused shadow placement is said (with
          -- "/fa cells debug on") instead of passing in silence; the row comes right when
          -- restrictions end (afterCombat), as every refused placement does
          if not placed and flow.centerMember and not Busy(start) then
            if shadowEnd then placed = Repoint(start, g.shadow.start, shadowEnd[1], shadowEnd[2], shadowEnd[3], shadowEnd[4])
            else placed = Repoint(start, g.shadow.start, rowFrame, rowPoint, shadowX, shadowY) end
          end
          if not placed and Display.BuildReport then
            Display.BuildReport(("%s's shadow could not be placed on the shadows before it: %s"):format(tostring(FlowData(flow) and FlowData(flow).id), tostring(start.faPlaceError)))
          end
          local ok, chained = pcall(ChainShadows, flow)
          if ok then shadowEnd = chained end
        else
          -- (1.2.9) the start's one point is replaced through Place, never cleared first (Astra's
          -- 1.2.7 review: a clear followed by a record-satisfied Place left the live layout anchorless)
          if not (shadowEnd and Repoint(start, g.shadow.start, shadowEnd[1], shadowEnd[2], shadowEnd[3], shadowEnd[4])) then
            local placed = Repoint(start, g.shadow.start, rowFrame, rowPoint, shadowX, shadowY)
            -- A refused origin may still point to the old predecessor.
            -- Return the row to its original readers before moving followers.
            if not placed and timeTail and timeTail.live and not RestrictedNow() then
              timeTail.failed = true
              Display.LeaveTimeTail(timeTail)
              return Display.RechainFlow(group,exitFrames)
            end
            if not placed and Display.BuildReport then
              Display.BuildReport(("%s's shadow start could not be placed: %s"):format(tostring(FlowData(flow) and FlowData(flow).id), tostring(start.faPlaceError)))
            end
          end
          local ok, chained = pcall(ChainShadows, flow)
          if ok then shadowEnd = chained end
        end
      end
    end
    if anchor and shadowEnd and CanJoinTail(group) and flows[#flows].shadowKind == "list"
        and flows[#flows].shadowList and shadowEnd[1] == flows[#flows].shadowList[1] then
      local ok, ending = pcall(MeasuredTail, anchor, group, flows)
      if not ok and anchor.faMeasuredTail then
        Display.ReleaseShadowPool(anchor.faMeasuredTail)
      elseif ending then
        anchor.faMeasuredTail.fallback = shadowEnd
        shadowEnd = ending
      end
    elseif pool and (pool.live or pool.owed) then
      Display.ReleaseShadowPool(pool)
    end
    if shadowEnd then
      -- Whole units only (see the shadow sizes): the row starts a whole number
      -- of units after the shadows, so every icon lands on the pixel grid.
      previous = {endFrame = shadowEnd[1], endPoint = shadowEnd[2],
        x = shadowEnd[3] + g.sign[1] * halfSpacing, y = shadowEnd[4] + g.sign[2] * halfSpacing}
      previous = CapRowStart(group, g, flows, previous, combat, snapX, snapY, owned and originFrame or nil, owned and originPoint or nil)
    end
  end
  -- ForeverAuras (independent carriers, dev.32): the padding M of a member's
  -- translation comes from the group's membership (CarrierPadding), and a
  -- member imported with its group is built while the group's child list is
  -- still empty: its end and boxes were translated with the empty-membership
  -- padding (64), which does not cover a list growing left or up from the
  -- pin, and the client collapses a helper whose anchors cross (seen in
  -- game: the Left row's end 62 px from the pin whatever the list held,
  -- boxes 3+ astray; the row healed on a reload, which builds the member
  -- with the list already saved). The group's own modify re-chains the row
  -- once the list is saved: a member whose recorded padding differs from the
  -- current one has its end (and, through the placement records, its boxes)
  -- translated again here, before the chain hangs the next member from it.
  -- Out of combat only, like the rest of this pass; a refused translation
  -- falls back and reports as in SetFlowEnd.
  -- Refresh boxes when a measurement owns the end too.
  if owned and not combat and Display.FlowIndependentGroup(group) then
    local padding = Display.CarrierPadding(group)
    for _, flow in ipairs(flows) do
      if flow.carrierM ~= padding then
        local data = FlowData(flow)
        if data and Display.FlowIndependent(data) then Display.SetFlowEnd(flow.region, data, nil) end
      end
    end
  end
  local origin, lead = nil, 0
  -- ForeverAuras (cell chain, dev.44 review): whether the member hanging from
  -- each flow's end could be placed there in this chain (nil: no follower
  -- hangs from it); a completion outside an apply reads it (CompleteChain).
  for _, flow in ipairs(flows) do flow.followerPlaced, flow.startPlaced = nil, nil; if not combat then flow.startPrewired = nil end end   -- dev.70: out of restrictions every start is placed by this pass
  for _, flow in ipairs(flows) do
    local region = flow.region
    if not combat then
      local before = flow.start
      FreshFrame(flow, "start", "startSize", region)
      -- ForeverAuras: group-owned row: the content frame follows the start
      -- frame (replaced with it, or replaced itself when locked) and carries
      -- the member's own offset; a replaced one is noted so what hung from
      -- the old frame is made again below, like a replaced start frame.
      if owned and flow.content then
        local contentBefore = flow.content
        FreshFrame(flow, "content", "startSize", region)
        if flow.content ~= contentBefore or flow.start ~= flow.contentOn then
          PlaceContent(flow, OwnOffset(FlowData(flow)))
          flow.contentOn = flow.start
          if flow.content ~= contentBefore then flow.contentReplaced = true end
        end
      end
      -- ForeverAuras: a stand's copies are children of the chain frame; with
      -- the frame replaced they stayed on the abandoned one while the row
      -- placed the new, empty frame. The stand is rebuilt on the new frame.
      if (flow.start ~= before or flow.contentReplaced) and flow.stand and flow.normal and Display.RefreshStand then
        flow.contentReplaced = nil
        Display.RefreshStand(region)
      elseif (flow.start ~= before or flow.contentReplaced) and not flow.home then
        flow.contentReplaced = nil
        -- ForeverAuras: a Modern display's containers, Missing look and
        -- samples hang from its start frame, and its anchor record names the
        -- region, not the frame, so a replaced frame was never noticed: the
        -- content stayed on the abandoned frame while the row placed the new,
        -- empty one. The display is built again on the new frame, next frame
        -- (not inside this chain), out of combat (the replacement only runs
        -- then).
        local native = region.blizzardAuraDisplay
        if native and native.active and native.data and Display.Apply and not native.rebuildQueued then
          native.rebuildQueued = true
          C_Timer.After(0, function()
            native.rebuildQueued = nil
            -- Combat begun since: Apply itself defers a display that already
            -- has instances until restrictions end (its pending set), so the
            -- rebuild is kept rather than dropped; the frame stays replaced
            -- and no later chain would ask again.
            if native.active and region.blizzardAuraDisplay == native then
              Display.Apply(region, native.data)
            end
          end)
        end
      end
    end
    -- Refresh local outputs after any start/content replacement and before
    -- placing this member or its follower. The refresh keeps unchanged
    -- placements intact, and also repairs import-time translation padding.
    local native = region.blizzardAuraDisplay
    if native and native.data and Display.RefreshLocalChainOutputs then
      local ok, refreshed, why, kind = pcall(Display.RefreshLocalChainOutputs, region, native.data)
      if not ok then why, refreshed = refreshed, false end
      if refreshed == false then
        if combat then afterCombat[group] = true end
        return LocalOutputFailure(region, native.data, kind or (Display.FlowChain(native.data) and "main" or "measureChain"), why)
      else
        ClearMeasureOutputWarning(native.data)
        if flow.localShadowOutputProblem then
          flow.localShadowOutputProblem, flow.shadowChainProblem = nil, nil
          if native.data.uid and Private.AuraWarnings and Private.AuraWarnings.UpdateWarning then Private.AuraWarnings.UpdateWarning(native.data.uid, "blizzard_aura_shadow", nil, nil) end
        end
      end
    end
    if owned then
      -- ForeverAuras: group-owned row. A leading ordinary display's start
      -- frame and region go on the group's anchor, a running lead along;
      -- every other member's start frame goes on the previous member's end.
      -- No member offset moves the chain: an ordinary display's offset is on
      -- its region only, and a Modern display's or stand's on its content
      -- frame (PlaceContent), whose offset is taken back off when the next
      -- member hangs from an end that lives in that content (the last aura
      -- container, SetFlowEnd; not the Missing presence or the Remaining
      -- Time text, which are measured from the start frame).
      local locked = combat and flow.stand and Display.StandLocked(flow.normal)
      if flow.home and not flow.stand then
        local x, y = g.sign[1] * lead, g.sign[2] * lead
        PlaceRowPoint(flow.start, g.start, originFrame, originPoint, x + snapX, y + snapY)
        local ox, oy = OwnOffset(flow.normal.data)
        PlaceNormalRegion(region, flow.normal, originFrame, x + snapX + ox, y + snapY + oy, originPoint)
        lead = lead + math.abs(flow.x) + math.abs(flow.y)
        previous = flow
      elseif not locked then
        local px, py = 0, 0
        if previous and previous.region and previous.content and previous.endInContent then
          px, py = OwnOffset(FlowData(previous))
        end
        local chained = previous and PlaceRowPoint(flow.start, g.start, previous.endFrame, previous.endPoint, previous.x - px, previous.y - py)
        if previous then previous.followerPlaced = chained and true or false end
        if not chained then
          -- (dev.80) said in chat with "/fa cells debug on"
          if previous and Display.BuildReport then Display.BuildReport(("%s could not be placed on %s's end: %s"):format(tostring(FlowData(flow) and FlowData(flow).id), tostring(previous.region and FlowData(previous) and FlowData(previous).id), tostring(flow.start.faPlaceError))) end
          -- The first member sits on the row's origin; a refused member too,
          -- which is then the wrong place (startPlaced = false).
          local onOrigin = PlaceRowPoint(flow.start, g.start, originFrame, originPoint, snapX, snapY)
          flow.startPlaced = (previous == nil and onOrigin) and true or false
        else
          flow.startPlaced = true
        end
        previous = flow
      else
        afterCombat[group] = true
        -- A locked stand keeps its place: the member before it cannot know
        -- its follower sits on its end, nor the stand its own.
        if previous then previous.followerPlaced = false end
        flow.startPlaced = false
        previous = flow
      end
    elseif flow.home and not flow.stand then
      origin = origin or flow.home
      local x, y = g.sign[1] * lead, g.sign[2] * lead
      PlaceRowPoint(flow.start, g.start, origin, g.start, x + snapX, y + snapY)
      PlaceNormalRegion(region, flow.normal, origin, x + snapX, y + snapY)
      lead = lead + math.abs(flow.x) + math.abs(flow.y)
      previous = flow
    elseif combat and flow.stand and Display.StandLocked(flow.normal) then
      afterCombat[group] = true
      previous = flow
    elseif combat then
      -- The display's own offset (OwnOffset) moves only this display; the
      -- previous one's is taken back off its end anchor. The first display's
      -- offset is already in its region's place, where the row starts.
      local ox, oy = RowOffset(flow, rowFlow)
      local px, py = RowOffset(previous, rowFlow)
      if previous then
        PlaceLegacyJoin(flow, previous, ox, oy, px, py, group)
      else
        -- ForeverAuras: at the reference display's frame (rowFlow), not
        -- necessarily this display's own.
        PlaceRowPoint(flow.start, flow.growth.start, rowFrame, flow.growth.start, snapX + ox, snapY + oy)
      end
      previous = flow
    else
      -- A matching helper may already be bound after combat drops while
      -- aura restrictions are still active; let the join preserve it.
      -- As in combat above: this display's own offset on, the previous one's off.
      local ox, oy = RowOffset(flow, rowFlow)
      local px, py = RowOffset(previous, rowFlow)
      local chained = previous and PlaceLegacyJoin(flow, previous, ox, oy, px, py, group)
      if previous then previous.followerPlaced = chained and true or false end
      if not chained then
        -- First display: start at the reference display's frame (rowFlow,
        -- not necessarily this display's own); Blizzard refused the anchor:
        -- start at the display's own region.
        local onOrigin = PlaceRowPoint(flow.start, flow.growth.start, previous and (flow.home or region) or rowFrame, flow.growth.start, snapX + ox, snapY + oy)
        flow.startPlaced = previous == nil and onOrigin or false
      else
        flow.startPlaced = true
      end
      previous = flow
    end
  end
  if stripPool and not Display.CommitMissingStrip(stripPool) then
    return Display.RechainFlow(group,exitFrames)
  end
  if timeTail and not Display.CommitTimeTail(timeTail,flows) then
    return Display.RechainFlow(group,exitFrames)
  end
  if anchor and anchor.faMeasuredTail and anchor.faMeasuredTail.live then
    local shared = anchor.faMeasuredTail
    local ok = pcall(PopupTail, shared, anchor)
    if not ok and shared.popup then
      shared.popup.failed = true
      Display.StopPopup(shared.popup)
    end
  end
  Display.UpdateFlowClip(group, flows, g)
  -- ForeverAuras (cell chain, dev.46 review): the members that asked this
  -- pass to take their prepared end are committed now, with this pass's
  -- placements (CommitChain); a refused one published its fallback, so the
  -- pass runs once more for the followers (not again from that pass).
  if Display.CommitChain and not committingChains then
    local again = false
    committingChains = true
    for _, flow in ipairs(flows) do
      local native = flow.region.blizzardAuraDisplay
      local ask = native and native.chainCommitPending
      if ask then
        native.chainCommitPending = nil
        -- An error in one member must not leave committingChains set for the session.
        local ok, kept = xpcall(Display.CommitChain, geterrorhandler(), flow.region, ask.instance, ask.pending)
        if ok and kept == false then again = true end
      end
    end
    committingChains = false
    if again then Display.RechainFlow(group) end
  end
  if not combat and Display.RefreshSpareCells then Display.RefreshSpareCells(members) end
  -- ForeverAuras (dev.82 -> dev.83, Dan's dev.82 combat reload): the shadows
  -- of a Centered row are bound once THIS pass has put everything in place.
  -- FinishApply asks too, but its own pass is deferred to the load batch
  -- during a reload (loadScan above), so at that moment nothing was placed
  -- yet ("T's shadow is not on the shadows before it") and no later build
  -- asked again; the batch's pass is where the placements happen, so it asks
  -- here. The activated members' new containers take the unit (RefreshUnits).
  if combat and Display.ActivateShadows and not activatingShadows then
    activatingShadows = true
    local okA, activated = pcall(Display.ActivateShadows, group)
    activatingShadows = false
    if okA and type(activated) == "table" and Display.RefreshUnits then
      for _, r in ipairs(activated) do Display.RefreshUnits(r) end
    end
  end
  return true -- the chain ran (nil: deferred to the batch, CompleteChain)
end

Display.RechainFlow = Private.Profiled("aura (modern) - group layout", Display.RechainFlow)

-- ForeverAuras 1.2.4 (Dan's session-long growth): the file's own tables are memory scan roots (/fa memscan), resolved to the CURRENT table only when the scan runs (Astra's dev.1 review: a saved reference would pin a table a reset has replaced)
Private.memoryRootAccessors = Private.memoryRootAccessors or {}
Private.memoryRootAccessors["SecretAuraFlow: appearanceKeys"] = function() return appearanceKeys end
Private.memoryRootAccessors["SecretAuraFlow: merged"] = function() return merged end
Private.memoryRootAccessors["SecretAuraFlow: barOf"] = function() return barOf end
Private.memoryRootAccessors["SecretAuraFlow: previewOrigins"] = function() return previewOrigins end
Private.memoryRootAccessors["SecretAuraFlow: stretchRules"] = function() return stretchRules end
Private.memoryRootAccessors["SecretAuraFlow: lastFlush"] = function() return lastFlush end
Private.memoryRootAccessors["SecretAuraFlow: staleRebuilds"] = function() return staleRebuilds end
