-- Copyright (C) 2026 ForeverAuras. Part of ForeverAuras, licensed under the GNU GPL v2 (see LICENSE).
-- The client assigns one fixed aura slot per member. All slots paint into the
-- same private framebuffer. Nothing in this file inspects an assignment.
if not WeakAuras.IsLibsOK() then return end
local _, Private = ...
local CreateFrame = Private.TimedAPI("SecretAuraGroupResult")
local Display = Private.BlizzardAuraDisplay
local emptyStyles = {}

local function ClearDetails(region)
  if Display.GroupResultDetails then Display.GroupResultDetails(region, nil, nil, nil) end
end

local function Park(entry)
  -- A paused container may still hold its last assignment until the next
  -- native dirty-phase pass. A departed unit must stop painting immediately.
  if entry.active or not entry.parked then entry.host:Hide() end
  if entry.host.faEnabled ~= false then entry.host:SetEnabled(false) end
  entry.active, entry.parked = false, true
end

local function HideStage(stage)
  stage:Hide()
end

local function Hide(region)
  local result = region.faGroupResult
  if not result then ClearDetails(region); return true end
  -- A permanently bounded stage owns every DISABLE-blend texture for its
  -- lifetime. No eraser is reparented onto the UI or another display.
  local ok = not result.stage or pcall(HideStage, result.stage)
  result.shown = false
  if not pcall(ClearDetails, region) then ok = false end
  for _,entry in pairs(result.entries) do
    if not pcall(Park, entry) then ok = false end
  end
  return ok
end

function Display.HideGroupResult(region)
  local ok, accepted = pcall(Hide, region)
  if region.faGroupClones then
    local stopped,clean=pcall(Display.HideGroupClones,region)
    if not stopped or clean==false then return false end
  end
  return ok and accepted or false
end

local function Layer(parent)
  local f = CreateFrame("Frame", nil, parent, "DisableUntrustedLayoutScriptsTemplate")
  f:EnableMouse(false)
  return f
end

-- A clipped ancestor can squeeze the private framebuffer when only part of its
-- padded surface intersects the row. Apply that same rectangular cut as the
-- last draw inside the framebuffer. The four bands fill the viewport outside
-- the row's window and follow its actual anchors as the row moves or resizes.
-- Nothing samples positions, roster assignments or native buttons here.
local outerCorners = {"TOPLEFT", "BOTTOMLEFT", "BOTTOMRIGHT", "TOPRIGHT"}
local innerCorners = {"BOTTOMLEFT", "BOTTOMRIGHT", "TOPRIGHT", "TOPLEFT"}
local opposite = {"BOTTOMRIGHT", "TOPRIGHT", "TOPLEFT", "BOTTOMLEFT"}
local function SetRowCrop(result, window)
  if not window then
    result.cropWindow = nil
    if result.rowCrop then
      result.rowCrop:Hide()
      for _, band in ipairs(result.rowCropBands) do band:ClearAllPoints() end
    end
    return
  end
  if not result.rowCrop then
    result.rowCropBands = {}
    result.rowCrop = Layer(result.stage)
  end
  if result.cropWindow ~= window then
    -- Any refused write must leave the old window ineligible for reuse.
    result.cropWindow = nil
    result.rowCrop:Hide()
    result.rowCrop:SetAllPoints(result.stage)
    for i = 1, 4 do
      local band = result.rowCropBands[i]
      if not band then
        band = result.rowCrop:CreateTexture(nil, "OVERLAY")
        result.rowCropBands[i] = band
      end
      band:SetColorTexture(0, 0, 0, 0)
      band:SetBlendMode("DISABLE")
      band:ClearAllPoints()
      band:SetPoint(outerCorners[i], UIParent, outerCorners[i])
      band:SetPoint(opposite[i], window, innerCorners[i])
    end
  end
  -- The public detail labels draw above the swipe, itself above details.
  result.rowCrop:SetFrameLevel(result.details:GetFrameLevel() + 5)
  result.rowCrop:Show()
  result.cropWindow = window
end

function Display.SetGroupResultRowWindow(region, window)
  local result = region.faGroupResult
  if region.faGroupRowWindow == window and (not window or not result or not result.rowCrop
      or result.cropWindow == window) then return true end
  if result and (result.ready or not window and result.rowCrop) and not pcall(SetRowCrop, result, window) then
    result.ready, result.shown = false, false
    -- A partially installed window can already own band anchors. Remember
    -- it until retirement can clear them, including a failed first install.
    region.faGroupRowWindow = region.faGroupRowWindow or window
    Display.HideGroupResult(region)
    return false
  end
  region.faGroupRowWindow = window
  return true
end

-- The icon path pads both axes by twice the largest dimension.
-- A long narrow bar with ordinary one-line text needs that allowance
-- horizontally only. Keep the existing surface for richer artwork.
local function BarVerticalPadding(data, margin)
  local y = 8
  for _, sub in ipairs(data.subRegions or {}) do
    if sub.type == "subtext" then
      if sub.text_visible ~= false then
        if (sub.rotateText and sub.rotateText ~= "NONE") or sub.text_automaticWidth == "Fixed"
          or (sub.text_text ~= "%n" and sub.text_text ~= "%p") then return margin end
        y = math.max(y, math.abs(sub.text_anchorYOffset or 0) + math.abs(sub.anchorYOffset or 0)
          + math.abs(sub.text_shadowYOffset or 0) + 2 * (tonumber(sub.text_fontSize) or 18) + 8)
      end
    elseif sub.type ~= "subbackground" and sub.type ~= "subforeground" then
      return margin
    end
  end
  return math.min(margin, y)
end

local function Configure(region, data)
  local result = region.faGroupResult
  if not result then
    result = {entries = {}, generation = 0}
    region.faGroupResult = result
  end
  -- Group count is a public-value predicate. Keep its alpha separate from
  -- the framebuffer's roster-settling alpha so a refresh cannot overwrite it.
  if not result.countGate then result.countGate = Layer(region) end
  result.countGate:SetAlpha(0)
  result.countGate:SetAllPoints(region)
  local stage = result.stage
  if not stage then
    stage = Layer(result.countGate)
    result.stage = stage
  end
  stage:Hide()
  result.shown, result.ready = false, false
  ClearDetails(region)
  stage:SetAlpha(1)
  stage:SetFlattensRenderLayers(true)
  stage:SetIsFrameBuffer(true)
  local trigger = Display.GetTrigger(data)
  local missing = Display.GroupResultZeroAllowed(trigger)
  result.sizeStyles, result.rosterSize = nil, nil
  for index, sub in ipairs(data.subRegions or {}) do
    if sub.type == "subtext" and sub.text_visible ~= false and not sub.secretAuraDetached
      and Display.GroupRosterTextToken(sub.text_text, data) == "%maxUnitCount" then
      result.sizeStyles = result.sizeStyles or {}
      result.sizeStyles[index] = Display.TextSettings(sub)
    end
  end
  result.positiveSize = result.sizeStyles and Display.GroupPositiveDisposition(trigger, 40, false) ~= false
  local anchor = Display.ContentAnchor(region)
  local width, height = Display.Dimensions(data)
  if not result.art then result.art = Layer(stage) end
  local art = result.art
  art:SetSize(width,height)
  art:ClearAllPoints()
  art:SetPoint("TOPLEFT", anchor, "TOPLEFT")
  -- Keep the entire Missing sample in the private surface, including its
  -- configured border, glow and subtext offsets. Every eraser covers the
  -- entire surface, independent of the scale or position of a native slot.
  local margin = 0
  if missing then
    local size = math.max(width,height)
    margin = size * 2 + 64
    for _,sub in ipairs(data.subRegions or {}) do
      local offset = math.max(math.abs(sub.text_anchorXOffset or 0), math.abs(sub.text_anchorYOffset or 0),
        math.abs(sub.anchorXOffset or 0), math.abs(sub.anchorYOffset or 0),
        math.abs(sub.glowXOffset or 0), math.abs(sub.glowYOffset or 0))
      margin = math.max(margin, size * math.max(1, tonumber(sub.glowScale) or 1) + offset + 64)
    end
  else
    for _,sub in ipairs(data.subRegions or {}) do
      if sub.type == "subborder" and sub.border_visible ~= false then
        margin = math.max(margin, math.max(0, tonumber(sub.border_offset) or 0) + 2)
      end
    end
    for index,style in pairs(result.sizeStyles or emptyStyles) do
      local fontSize = style.textSize or 18
      local sub = data.subRegions[index]
      local labelWidth = sub.text_automaticWidth == "Fixed" and (sub.text_fixedWidth or 200) or 2 * fontSize
      local x = math.abs(style.textX or 0) + math.abs(style.textShadowX or 1)
      local y = math.abs(style.textY or 0) + math.abs(style.textShadowY or 1)
      if (not style.textAnchor or style.textAnchor == "CENTER")
        and (not style.textSelfPoint or style.textSelfPoint == "CENTER" or style.textSelfPoint == "AUTO") then
        x = x + (labelWidth - width) / 2
        y = y + fontSize - height / 2
      else
        x, y = x + labelWidth, y + 2 * fontSize
      end
      margin = math.max(margin,x,y)
    end
  end
  local marginY = missing and data.regionType == "aurabar" and BarVerticalPadding(data, margin) or margin
  stage:ClearAllPoints()
  stage:SetPoint("TOPLEFT", anchor, "TOPLEFT", -margin, marginY)
  -- Modern row start frames may be just one pixel wide. The icon's own
  -- configured dimensions, not that frame's bottom-right, size the surface.
  stage:SetSize(width + margin * 2, height + marginY * 2)
  local level = stage:GetFrameLevel()
  art:SetFrameLevel(level + 1)
  if result.sizeStyles then result.sizeAnchor = {button=art, inner=art, outer=art} end
  if missing then
    if not result.sample then result.sample = Display.CreateSampleNative(art) end
    local sample = result.sample
    Display.StyleNative(sample, data, region)
    sample.button:ClearAllPoints()
    sample.button:SetPoint("TOPLEFT", art, "TOPLEFT")
    local id = Display.GetSpellIDs(trigger, false)[1]
    local info = id and C_Spell.GetSpellInfo(id)
    Display.FillSampleBindings(sample.button, Display.SingleIcon(data), info and info.name or "", data, false, data.regionType == "aurabar")
    for index,sub in ipairs(data.subRegions or {}) do
      local entry=sample.sharedElements and sample.sharedElements[index]
      if entry and entry.text and Display.GroupCountToken(sub.text_text, data) then entry.text:SetText("0") end
    end
    Display.StyleMissingIcon(sample, data, region.secretAuraGates)
    sample.button:Show()
  elseif result.sample then
    result.sample.button:Hide()
  end
  if not result.details then result.details = Layer(stage) end
  result.details:SetAllPoints(art)
  result.details:Show()
  result.detailError = nil
  result.paintLevel = level + 10 + 3 * #(data.subRegions or {})
  result.details:SetFrameLevel(result.paintLevel + 4)
  result.missing = missing
  result.positive = false
  result.data = data
  result.filter = Display.FilterString(trigger)
  result.candidates = Display.CandidateFilters(data)
  result.icon = Display.SingleIcon(data)
  result.needsPreferredIcon = false
  if data.regionType ~= "aurabar" and not (data.iconSource==0 and data.displayIcon and data.displayIcon~="") then
    for id in pairs(result.candidates.includeSpellIDs or {}) do
      local texture = C_Spell.GetSpellTexture(id)
      if issecretvalue(texture) or texture~=result.icon then result.needsPreferredIcon=true; break end
    end
  end
  if region.faGroupRowWindow or result.rowCrop then SetRowCrop(result, region.faGroupRowWindow) end
  result.generation = result.generation + 1
  result.ready = true
end

-- Each native button owns its own positive artwork and the zero sample owns
-- its own label. Their existing gates control visibility, even in combat.
-- Only the public roster provides this number. Never read a slot assignment.
local function StyleRosterSize(result, entry)
  local labels = entry.sizeLabels
  if labels then
    for index,label in pairs(labels) do
      if not result.positiveSize or not result.sizeStyles[index] then label:Hide() end
    end
  end
  if not result.positiveSize then return end
  if not labels then labels = {}; entry.sizeLabels = labels end
  for index,settings in pairs(result.sizeStyles) do
    local label = labels[index]
    if not label then
      label = entry.ink:CreateFontString(nil,"OVERLAY","GameFontNormal")
      labels[index] = label
    end
    local sub = result.data.subRegions[index]
    Display.StyleText(label,result.sizeAnchor,settings,"text",18,"CENTER",0,0)
    label:SetAlpha(sub.text_alpha or 1)
    Display.TextLayout(label,sub.text_automaticWidth,sub.text_fixedWidth,sub.text_wordWrap)
    label:SetText(result.rosterSize or "")
    label:Show()
  end
  entry.sizeTextValue = result.rosterSize
end

function Display.ConfigureGroupResult(region, data)
  if Display.GroupMatchMode(data,Display.GetTrigger(data)) ~= "aggregate" then
    if region.faGroupResult and not Display.HideGroupResult(region) then return false end
    local ok,accepted=pcall(Display.ConfigureGroupClones,region,data)
    if not ok or not accepted then Display.HideGroupResult(region); return false end
    return true
  end
  if region.faGroupClones and not Display.HideGroupResult(region) then return false end
  local ok = pcall(Configure, region, data)
  if not ok then Display.HideGroupResult(region) end
  return ok
end

local function Paint(result, entry, button)
  local texture = entry.texture
  if result.missing then
    if not entry.eraser then entry.eraser=button:CreateTexture(nil,"BACKGROUND") end
    entry.eraser:SetAllPoints(result.stage)
    entry.eraser:SetColorTexture(0,0,0,0)
    entry.eraser:SetBlendMode("DISABLE")
    entry.eraser:Show()
  elseif entry.eraser then
    entry.eraser:Hide()
  end
  local data = result.data
  if data.regionType == "aurabar" then
    -- This slot only erases the static bar. It has no affirmative image.
    if entry.ink then entry.ink:Hide() end
    return
  end
  texture:ClearAllPoints()
  texture:SetAllPoints(result.art)
  texture:SetTexture(result.icon)
  texture:SetTexCoord(Display.IconTexCoords(data))
  local color = data.color or {}
  texture:SetVertexColor(color[1] or 1,color[2] or 1,color[3] or 1,color[4] or 1)
  texture:SetDesaturated(data.desaturate==true)
  -- With no zero sample the whole result has a single gate above the native
  -- buttons. Prepare each image here, before Blizzard restricts the slot.
  if not result.missing or result.positive then entry.ink:Show() else entry.ink:Hide() end
  -- Overlapping positive images replace the same pixels, so two matches
  -- have the same brightness as one. Negative images erase the one sample.
  texture:SetBlendMode("DISABLE")
  if result.positiveSize or entry.sizeLabels then StyleRosterSize(result,entry) end
  -- The supported solid border is opaque. Its pieces only draw on a
  -- matched button, and can overlap other copies without changing colour.
  -- StyleBorderFrame also implements the normal pixel-perfect scaling.
    for index,sub in ipairs(data.subRegions or {}) do
      if sub.type == "subborder" and sub.border_visible ~= false then
        entry.borders = entry.borders or {}
        local border = entry.borders[index] or {}
        entry.borders[index] = border
        local width, height = Display.Dimensions(data)
        Display.StyleBorderFrame(border, entry.ink, result.art, width, height, sub, Display.FlowGroup(data) ~= nil)
        border.generation = result.generation
      end
    end
  if entry.borders then
    for _,border in pairs(entry.borders) do
      if border.generation ~= result.generation and border.border then border.border:Hide() end
    end
  end
end

-- Changing this public setting controls only the affirmative artwork.
-- Matched native slots still erase the zero-state sample independently.
function Display.SetGroupResultPositive(region,pass)
  local result=region.faGroupResult
  if result.positive==pass then return end
  result.positive=pass
  if not result.missing then
    result.countGate:SetAlpha(pass and 1 or 0)
    return
  end
  for _,entry in pairs(result.entries) do
    if entry.ink then if pass then entry.ink:Show() else entry.ink:Hide() end end
  end
end

function Display.SetGroupResultIcon(region,icon)
  local result=region.faGroupResult
  if not icon or icon==result.icon then return end
  result.icon=icon
  for _,entry in pairs(result.entries) do
    if entry.texture then entry.texture:SetTexture(icon) end
  end
end

local function Prepare(entry,slot,data)
  slot:EnableMouse(false)
  slot:SetAllPoints(entry.host)
  if data.regionType == "aurabar" then return end
  if not entry.ink then entry.ink=Layer(slot) end
  entry.ink:SetAllPoints(slot)
  if not entry.texture then entry.texture=entry.ink:CreateTexture(nil,"ARTWORK") end
end

local function Bind(result, unit)
  local entry = result.entries[unit]
  if not entry then
    local host = Display.CreateAuraContainer(result.stage, result.data, true, "group result")
    entry = {host = host}
    result.entries[unit] = entry
  end
  local host = entry.host
  if not entry.slot then
    host:SetEnabled(false)
    host:SetAuraProcessingPolicy(CustomAuraContainerAuraProcessingPolicy.None)
    host:SetAllPoints(result.art)
    host:SetFrameLevel(result.paintLevel)
    host:SetUnit(unit)
    -- A slot creates one button. A one-item group creates a batch of ten.
    local slot = host:GetAuraSlotFrame("GroupResult")
    if not slot then
      slot = host:AddAuraSlot("GroupResult", result.filter, {
        candidateFilters = result.candidates,
        initializeFrame = function(button)
          -- A refused early style must not abort Blizzard's slot registration
          -- and leave an orphan which every repair attempts to allocate again.
          entry.prepared = pcall(function()
            Prepare(entry,button,result.data)
            Paint(result, entry, button)
          end)
        end,
      })
    end
    entry.slot = assert(slot)
    if entry.prepared then entry.generation = result.generation end
  end
  if entry.generation ~= result.generation then
    if not entry.prepared or (not entry.ink and result.data.regionType ~= "aurabar") then
      Prepare(entry,entry.slot,result.data)
    end
    host:SetFrameLevel(result.paintLevel)
    host:SetAuraSlotFilterString("GroupResult",result.filter)
    host:SetAuraSlotCandidateFilters("GroupResult",result.candidates)
    Paint(result, entry, entry.slot)
    entry.prepared = true
    entry.generation = result.generation
  end
  return entry
end

local function Refresh(region, data, units, shown, publicInfo, force)
  local result = region.faGroupResult
  if not result or not result.ready or result.data ~= data then
    if not Display.ConfigureGroupResult(region, data) then return false end
    result = region.faGroupResult
  end
  -- Reattach after a preview interrupted by combat. Reparenting on
  -- rechain is then unavailable, and the surface can be reused as-is.
  if not result.shown and data.regionType == "aurabar" and data.parent and not region.faGroupRowWindow then
    local window = Display.GroupBarWindow(data)
    if window and not Display.SetGroupResultRowWindow(region, window) then return false end
  end
  if not shown then
    -- Keep member containers running while the roster settles. The private
    -- surface is shown but transparent. An alpha-only gate is safe here
    -- because destructive blend operations never leave this framebuffer.
    result.stage:SetAlpha(0)
    ClearDetails(region)
  end
  result.stage:Show()
  if result.sizeStyles then
    local size = shown and publicInfo and publicInfo.complete == true and #units or nil
    if result.rosterSize ~= size or result.sizeSampleGeneration ~= result.generation then
      result.rosterSize = size
      result.sizeSampleGeneration = result.generation
      if result.missing and result.sample then
        for index in pairs(result.sizeStyles) do
          local part = result.sample.sharedElements and result.sample.sharedElements[index]
          if part and part.text then part.text:SetText(size or "") end
        end
      end
    end
  end
  result.visit = (result.visit or 0) + 1
  for _,unit in ipairs(units) do
    local entry = Bind(result, unit)
    if result.positiveSize and entry.sizeTextValue ~= result.rosterSize then
      for index in pairs(result.sizeStyles) do
        entry.sizeLabels[index]:SetText(result.rosterSize or "")
      end
      entry.sizeTextValue = result.rosterSize
    end
    entry.visit = result.visit
    if not entry.active or entry.host.faEnabled ~= true then
      if entry.parked then entry.host:Show() end
      entry.host:SetEnabled(true)
      entry.active, entry.parked = true, false
    elseif force == true or (type(force) == "table" and force[unit]) then
      entry.host:UpdateAllAuras()
    end
  end
  for _,entry in pairs(result.entries) do
    if entry.visit ~= result.visit and (entry.active or entry.host.faEnabled ~= false) then Park(entry) end
  end
  if shown then
    local complete = publicInfo and publicInfo.complete == true
    local trigger=Display.GetTrigger(data)
    local positive=Display.GroupPositiveDisposition(trigger,#units,complete)
    if result.sample then
      if result.missing and complete and Display.GroupResultZeroAllowed(trigger,#units) then result.sample.button:Show()
      else result.sample.button:Hide() end
    end
    result.needsCount=positive==nil or (positive~=false and result.needsPreferredIcon)
    local wantsDetails = positive~=false and complete and #units>0
    if not wantsDetails then ClearDetails(region) end
    if not (result.needsCount and wantsDetails and region.faGroupPublicDetails
      and region.faGroupPublicDetails.data==data and region.faGroupPublicDetails.units==units) then
      Display.SetGroupResultPositive(region,positive==true and not result.needsPreferredIcon)
    end
    -- Mixed zero/positive results keep the zero sample visible behind the
    -- native erasers. A positive-only result was gated above the buttons.
    if result.missing then result.countGate:SetAlpha(1) end
    result.stage:SetAlpha(1)
    if wantsDetails then
      local ok, err = pcall(Display.GroupResultDetails, region, data, result.details, publicInfo.units)
      if ok then
        if result.detailError then result.details:Show(); result.detailError = nil end
      else
        -- The native slots can establish presence independently of the
        -- optional Lua count and timer. Keep only the proven output.
        result.detailError = tostring(err)
        pcall(ClearDetails, region)
        result.details:Hide()
        if result.needsCount then Display.SetGroupResultPositive(region,false) end
      end
    end
    result.shown = true
  else
    result.stage:SetAlpha(0)
    result.shown = false
    ClearDetails(region)
  end
  return true
end

function Display.RefreshGroupResult(region, data, units, shown, publicInfo, force, worldReads, ids)
  if Display.GroupMatchMode(data,Display.GetTrigger(data)) ~= "aggregate" then
    local ok,accepted=pcall(Display.RefreshGroupClones,region,data,units,shown,publicInfo,force,worldReads,ids)
    if not ok or not accepted then Display.HideGroupResult(region); return false end
    return true
  end
  local ok, accepted = pcall(Refresh, region, data, units, shown, publicInfo, force)
  if not ok or not accepted then
    Display.HideGroupResult(region)
    return false
  end
  return true
end
