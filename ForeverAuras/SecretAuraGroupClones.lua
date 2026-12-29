-- Copyright (C) 2026 ForeverAuras. Licensed under the GNU GPL v2.
-- Each unit owns a native list. Counting and visual layout use independent
-- inputs: the positions below never read the list dimensions or assignments.
if not WeakAuras.IsLibsOK() then return end
local _, Private = ...
local D = Private.BlizzardAuraDisplay
local CreateFrame, _, _, C_Timer = Private.TimedAPI("Modern group clones")
local directions = {
  RIGHT = {"TOPLEFT", "TOPRIGHT", 1, 0}, LEFT = {"TOPRIGHT", "TOPLEFT", -1, 0},
  UP = {"BOTTOMLEFT", "TOPLEFT", 0, 1}, DOWN = {"TOPLEFT", "BOTTOMLEFT", 0, -1},
}

local function Layer(parent)
  local frame = CreateFrame("Frame", nil, parent, "DisableUntrustedLayoutScriptsTemplate")
  frame:EnableMouse(false)
  frame:SetSize(1, 1)
  return frame
end

local function Point(frame, point, other, edge, x, y)
  if frame.faAttachTo == other and frame.faAttachPoint == point and frame.faAttachEdge == edge
    and frame.faAttachX == x and frame.faAttachY == y then return end
  frame.faAttachTo = nil
  frame:ClearAllPoints()
  frame:SetPoint(point, other, edge, x, y)
  frame.faAttachPoint, frame.faAttachTo, frame.faAttachEdge, frame.faAttachX, frame.faAttachY = point, other, edge, x, y
end

local function Alpha(frame, value)
  if frame and frame.faCloneAlpha ~= value then frame:SetAlpha(value); frame.faCloneAlpha = value end
end

local function Bind(host, enabled, force)
  if not host then return end
  if enabled ~= host.faEnabled then host:SetEnabled(enabled)
  elseif enabled and force then host:UpdateAllAuras() end
end

local function Result(region)
  if not region.faGroupClones then
    local root = Layer(region)
    root:SetAllPoints(region)
    root:Hide()
    region.faGroupClones = {root = root, edge = Layer(region), entries = {}, generation = 0, region = region}
  end
  return region.faGroupClones
end

function D.GroupCloneFlowEnd(region)
  return Result(region).edge
end

function D.GroupCloneShadowEnd(region, start, point)
  local r=Result(region)
  if not r.shadowStart then return start, point end
  Point(r.shadowStart,"TOPLEFT",start,point,0,0)
  return r.shadowEdge, "TOPLEFT"
end

local function Host(parent, data, unit)
  local host = D.CreateAuraContainer(parent, data, true, "group clones")
  host:SetEnabled(false)
  host:SetAuraProcessingPolicy(CustomAuraContainerAuraProcessingPolicy.None)
  host:SetUnit(unit)
  return host
end

local function Sample(region, parent, data, point, anchor, edge, x, y)
  local sample = D.CreateSampleNative(parent)
  D.StyleNative(sample, data, region)
  local id = D.GetSpellIDs(D.GetTrigger(data), false)[1]
  local info = id and C_Spell.GetSpellInfo(id)
  D.FillSampleBindings(sample.button, D.SingleIcon(data), info and info.name or "", data, false)
  D.StyleMissingIcon(sample, data, region.secretAuraGates)
  Point(sample.button, point, anchor, edge, x, y)
  sample.button:Show()
  return sample
end

-- These labels describe the roster token permanently bound to this list.
-- A button's assigned aura, visibility and dimensions play no part.
local roleIcons = {
  TANK = "|A:roleicon-tiny-tank:0:0|a", HEALER = "|A:roleicon-tiny-healer:0:0|a",
  DAMAGER = "|A:roleicon-tiny-dps:0:0|a",
}

local function PaintRosterText(result, native, entry, restyled)
  if not result.rosterFields or not native.sharedElements then return end
  for index,field in pairs(result.rosterFields) do
    local element = native.sharedElements[index]
    if element and element.text then
      local value
      if field.kind=="size" then value=result.maxUnitCount
      elseif field.kind=="slot" then value=entry and entry.unit
      elseif entry and entry.labelGeneration==result.generation and entry.labels then value=entry.labels[index] end
      value=value or ""
      if restyled or element.faRosterText ~= value then
        element.text:SetText(value)
        element.faRosterText = value
      end
    end
  end
end

-- Consecutive rows often label the same members. Lend each roster event a
-- separate workspace so a nested event cannot replace its caller's reads.
local spareLabelReads, spareSingleLabelRead
function D.AcquireGroupLabelReads(single)
  if single then
    local reads = spareSingleLabelRead or {member={}, generation=0}
    spareSingleLabelRead = nil
    return reads
  end
  local reads=spareLabelReads or {members={}, generation=0}
  spareLabelReads=nil
  return reads
end

function D.ReleaseGroupLabelReads(reads)
  if reads.member then
    wipe(reads.member)
    spareSingleLabelRead = reads
    return
  end
  for _,identity in pairs(reads.members) do wipe(identity) end
  spareLabelReads=reads
end

local function LabelIdentity(result, unit, needsClass, reads)
  if not reads then return D.ReadRosterIdentity(unit,result.nameScratch,needsClass) end
  local identity = reads.member
  if identity then
    if identity.unit ~= unit then
      identity.unit, identity.generation = unit, nil
    end
  else
    identity = reads.members[unit]
    if not identity then identity={}; reads.members[unit]=identity end
  end
  if identity.generation==reads.generation and (not needsClass or identity.class or identity.isPet) then return identity end
  identity.generation, identity.label = nil, nil
  local public=D.ReadRosterIdentity(unit,identity,needsClass)
  if public and not public.surnameWithheld and not public.realmWithheld
    and (not needsClass or public.class and public.class~="" or public.isPet) then
    identity.generation=reads.generation
  end
  return public
end

local function MemberLabel(result, index, field, unit, identity, reads)
  local sub = result.data.subRegions[index]
  -- Share only a Unit format determined by the current member and colour.
  -- Realm "always" can query the client again. A text hook can edit another
  -- row's settings, so read the current values even on a cache hit.
  if not (reads and field.partKey and identity and identity.generation == reads.generation)
    or sub[field.abbreviateKey] or sub[field.padKey] or sub[field.realmKey] == "always" then
    return D.GroupRosterUnitName(unit,sub,field.token,identity,field.format,field.prefix)
  end
  local part, realm = sub[field.partKey], sub[field.realmKey]
  local color
  if sub[field.colorKey] == "class" and identity.class then
    local colors = CUSTOM_CLASS_COLORS or RAID_CLASS_COLORS
    local entry = colors and colors[identity.class]
    color = entry and entry.colorStr
  end
  if not identity.label or identity.labelPart ~= part or identity.labelRealm ~= realm or identity.labelColor ~= color then
    identity.label = D.GroupRosterUnitName(unit,sub,field.token,identity,field.format,field.prefix)
    identity.labelPart, identity.labelRealm, identity.labelColor = part, realm, color
  end
  return identity.label
end

local Readers = {}
-- The native provider may lock a button and its descendants before the
-- following button is initialized, even on a disabled, hidden container.
local function SecretButtons()
  return not C_Secrets or not C_Secrets.ShouldAurasBeSecret or C_Secrets.ShouldAurasBeSecret()
end
local function RefreshEntryLabels(result, entry, kind, changed, reads)
  local demand, unit = result.rosterDemand, entry.unit
  if not demand then return end
  local identity, role, mark
  -- Whether the client told everything these labels ask for. If it did, a
  -- fight starting or ending has nothing to add (RefreshLabels, edge).
  local told = not kind or entry.labelsTold == result.generation
  if demand.name and (not kind or kind=="name") then
    identity=LabelIdentity(result,unit,demand.class,reads)
    told = told and identity and not identity.surnameWithheld and not identity.realmWithheld
      and (not demand.class or identity.class and identity.class~="" or identity.isPet) and true or false
  end
  if demand.role and (not kind or kind=="role") then
    local ok, value = pcall(UnitGroupRolesAssigned,unit)
    if ok and not issecretvalue(value) and type(value)=="string" then role=value else told=false end
  end
  if demand.mark and (not kind or kind=="mark") then
    local ok, value = pcall(GetRaidTargetIndex,unit)
    if not ok or issecretvalue(value) then told=false end
    if ok and not issecretvalue(value) and type(value)=="number" and value>=1 and value<=8 then
      mark="|TInterface\\TargetingFrame\\UI-RaidTargetingIcon_"..value..":0|t"
    end
  end
  if demand.name or demand.role or demand.mark or demand.slotText then entry.labels = entry.labels or {} end
  for index,field in pairs(result.rosterFields) do
    if not kind or field.kind==kind then
      local value
      if field.kind=="name" or field.kind=="slotText" then
        value=MemberLabel(result,index,field,unit,identity,reads)
      elseif field.kind=="role" then
        if field.token=="%roleIcon" then value=role and roleIcons[role]
        else value=role end
      elseif field.kind=="mark" then value=mark end
      if entry.labels and entry.labels[index]~=value then
        entry.labels[index]=value
        changed=true
      end
    end
  end
  entry.labelsTold = told and result.generation or nil
  if not told then result.labelsSettled = nil end
  if not changed and not entry.labelPending then return end
  if result.preparing and not result.shared then result.preparing=result.preparing+1 end
  -- The cached string can outlive a refused write. Only mark it painted
  -- once every button has received its label, including after a fallback.
  entry.labelPending=true
  result.labelsSettled=nil
  -- A replacement can arrive on the same public token during a pull.
  -- Never paint a new occupant on an already restricted button or show
  -- the old occupant's name. The existing restriction event retries it.
  if result.memberCandidate and entry.buttons[1] and D.Locked(entry.buttons[1].button) then
    if not entry.labelPaused then
      entry.host:SetAuraGroupEnabled(entry.key or "Matches",false)
      entry.labelPaused=true
    end
    return
  end
  -- Setting text can run a hook. Subsequent labels get fresh public data.
  if reads then reads.generation=reads.generation+1 end
  for _,native in ipairs(entry.buttons) do PaintRosterText(result,native,entry) end
  if entry.sample then PaintRosterText(result,entry.sample,entry) end
  if entry.zeroSample then PaintRosterText(result,entry.zeroSample,result.perUnit and entry or nil) end
  if entry.labelPaused then
    if not entry.bucket or entry.enabled then
      entry.host:SetAuraGroupEnabled(entry.key or "Matches",true)
    end
    entry.labelPaused=nil
  end
  entry.labelPending=nil
end

local function RefreshLabels(region,unit,kind,reads,edge)
  local result=region.faGroupClones
  if not result or not result.units or not result.rosterDemand or kind and not result.rosterDemand[kind] then return end
  if unit then
    local entry=result.entries[unit]
    if entry and entry.active then RefreshEntryLabels(result,entry,kind,nil,reads) end
  elseif edge and result.labelsSettled == result.units and result.settledGeneration == result.generation then
    -- Nothing was open the last time, and every label since then was complete.
    return
  else
    local open
    -- One pure Unit name, already formatted in this roster event. Reuse
    -- only an identical public rendering on a healthy shared entry. On the
    -- first miss, take the full path for the rest of the row because a text
    -- write can edit settings or change another occupant before we get there.
    local prior, part, realm, colors, index
    if result.shared and reads and reads.members and not kind and result.rosterDemand.name then
      local key, field = next(result.rosterFields)
      if field and field.partKey and not next(result.rosterFields, key) then
        local sub = result.data.subRegions[key]
        if not sub[field.abbreviateKey] and not sub[field.padKey] and sub[field.realmKey] ~= "always" then
          prior, index = reads.members, key
          part, realm = sub[field.partKey], sub[field.realmKey]
          if sub[field.colorKey] == "class" then colors = CUSTOM_CLASS_COLORS or RAID_CLASS_COLORS end
        end
      end
    end
    for _,token in ipairs(result.units) do
      local entry=result.entries[token]
      -- A fight started or ended. A label that was complete and is painted
      -- stays: a new name, role, mark or member has an event of its own.
      local settled = edge and entry and entry.labelsTold == result.generation and entry.labelGeneration == result.generation
        and entry.unit == token and entry.active and not entry.labelPending and not entry.labelPaused
      if not settled then open = true end
      if entry and not settled then
        local same
        local identity = prior and prior[token]
        if identity and identity.generation == reads.generation and identity.label
          and identity.labelPart == part and identity.labelRealm == realm
          and (not result.rosterDemand.class or identity.class or identity.isPet)
          and entry.unit == token and entry.active and entry.labelGeneration == result.generation
          and not entry.labelPending and not entry.labelPaused and entry.labels and entry.labels[index] == identity.label then
          local c = colors and identity.class and colors[identity.class]
          same = identity.labelColor == (c and c.colorStr)
        end
        if not same then
          prior = nil
          RefreshEntryLabels(result,entry,kind,nil,reads)
        end
      end
    end
    if edge then result.labelsSettled, result.settledGeneration = not open and result.units or nil, result.generation end
  end
end

function D.RefreshGroupCloneLabels(region,unit,kind,reads,edge)
  local row=region.faGroupClones
  local shared=row and row.shared
  if shared then
    if not pcall(RefreshLabels,region,unit,kind,reads,edge) then Readers.Abort(shared,nil,"updating labels",true) end
  elseif region.faGroupClones and region.faGroupClones.memberCandidate then
    if not pcall(RefreshLabels,region,unit,kind,reads,edge) then
      local state=region.faGroupRosterState
      if state then state.ready,state.info=false,nil end
      D.HideGroupResult(region)
    end
  else
    RefreshLabels(region,unit,kind,reads,edge)
  end
end

local function SetSample(result, holder, field, parent, origin, dx, dy)
  local sample = holder[field]
  local restyled = not sample or sample.faGeneration ~= result.generation
  if not sample then
    sample = Sample(result.region,parent,result.data,result.corner,origin,"TOPLEFT",dx,dy)
    holder[field] = sample
  elseif sample.faGeneration ~= result.generation then
    D.StyleNative(sample,result.data,result.region)
    local ids = D.GetSpellIDs(result.trigger,false)
    local info = ids[1] and C_Spell.GetSpellInfo(ids[1])
    D.FillSampleBindings(sample.button,D.SingleIcon(result.data),info and info.name or "",result.data,false)
    D.StyleMissingIcon(sample,result.data,result.region.secretAuraGates)
  end
  sample.faGeneration = result.generation
  if restyled then
    PaintRosterText(result,sample,(field=="sample" or field=="zeroSample" and result.perUnit) and holder or nil,true)
  end
  Point(sample.button,result.corner,origin,"TOPLEFT",dx,dy)
  return sample
end

local function Buffered(parent)
  local f = Layer(parent)
  f:SetFlattensRenderLayers(true)
  f:SetIsFrameBuffer(true)
  return f
end

-- The eraser and its sample never leave this one framebuffer. A real match
-- turns on the native button and erases the sample's pixels automatically.
local function Eraser(result, entry, key, layer, unit)
  local host = entry[key]
  if not host then host = Host(layer,result.data,unit); entry[key] = host end
  if host.faGeneration == result.generation then return host end
  host:SetAllPoints(layer)
  host:SetFrameLevel(layer:GetFrameLevel() + 30 + 3 * #(result.data.subRegions or {}))
  if not host:HasAuraSlot("Erase") then
    host:AddAuraSlot("Erase", result.filter, {candidateFilters=result.candidates, initializeFrame=function(button)
      button:EnableMouse(false)
      button:SetAllPoints(layer)
      local erase = button:CreateTexture(nil, "OVERLAY")
      erase:SetAllPoints(layer)
      erase:SetColorTexture(0,0,0,0)
      erase:SetBlendMode("DISABLE")
    end})
  else
    host:SetAuraSlotFilterString("Erase",result.filter)
    host:SetAuraSlotCandidateFilters("Erase",result.candidates)
  end
  host.faGeneration = result.generation
  return host
end

local function Counts(result, native, facts, member)
  local fields = result.countFields
  for index, key in pairs(fields) do
    local element = native.sharedElements and native.sharedElements[index]
    if element and element.text then
      local n
      if facts then
        if key == "%unitCount" then n = facts.holders
        elseif key == "%matchCount" then n = facts.matches
        else n = member and member.count end
      end
      local value = n or ""
      if element.faGroupText ~= value then element.text:SetText(value); element.faGroupText = value end
    end
  end
end

local function Style(result, entry, native)
  D.StyleNative(native, result.data, result.region)
  for i in pairs(result.countFields) do
    if native.sharedElements and native.sharedElements[i] then native.sharedElements[i].faGroupText = nil end
  end
  Counts(result,native,result.facts,result.facts and result.facts.members[entry.unit])
  PaintRosterText(result,native,entry,true)
end

local Layout = {}
do
  -- Detached from every aura, even before the first button is made. A holder
  -- with physical pixel units is shared by the sample and its measuring frame.
  local probe = {}
  local function MarkFont(text)
    if text:SetFont(STANDARD_TEXT_FONT, 12, "") == false then error("marker font") end
    text:SetWidth(0)
    text:SetWordWrap(false)
    text:SetJustifyH("RIGHT")
  end

  local function Fill(n)
    return ("|TInterface\\Buttons\\WHITE8X8:1:%d|t"):format(n)
  end

  local function Extent(value)
    probe.text:SetText(value)
    local width = probe.ruler:GetWidth()
    if issecretvalue(width) or type(width) ~= "number" or not (width >= 0 and width < math.huge) then
      error("marker calibration unavailable")
    end
    if width < 15.999 then error("invalid marker span") end
    return math.max(0, width - 16)
  end

  local function Measure(pixels, block, factor)
    local px = D.CarrierPixelScale(UIParent)
    if not px or not (px > 0 and px < math.huge) then return end
    if not probe.holder then probe.holder = Layer(UIParent) end
    local holder = probe.holder
    holder:SetAlpha(0)
    holder:SetScale(factor / px)
    Point(holder, "TOPRIGHT", UIParent, "TOPRIGHT", 0, 0)
    if not probe.text then probe.text = holder:CreateFontString(nil, "BACKGROUND") end
    if not probe.ruler then probe.ruler = CreateFrame("Frame", nil, holder) end
    local text, ruler = probe.text, probe.ruler
    MarkFont(text)
    text:ClearAllPoints()
    text:SetPoint("TOPRIGHT", holder, "TOPRIGHT", 0, 0)
    ruler:EnableMouse(false)
    ruler:SetHeight(1)
    ruler:ClearAllPoints()
    -- Keep a blank sample clear of minimum frame width rounding.
    ruler:SetPoint("LEFT", text, "LEFT", -8, 0)
    ruler:SetPoint("RIGHT", text, "RIGHT", 8, 0)
    local blank = Extent("")
    -- A markup unit need not render as exactly one pixel. Estimate its
    -- scale on the detached ruler, then compare nearby integer lengths.
    local n, filled = pixels, Extent(Fill(pixels))
    local span = filled - blank
    if span <= 0 then return nil, "no measured width" end
    local residual = math.abs(span - pixels)
    if residual > 0.0001 then
      local center = math.floor(pixels * pixels / span + 0.5)
      for candidate = math.max(5, center - 3), math.min(2044, center + 3) do
        local extent = Extent(Fill(candidate))
        local err = math.abs(extent - blank - pixels)
        if err < residual then n, filled, residual = candidate, extent, err end
      end
    end
    -- Only occupied buttons contribute this error. The prefix and art
    -- divide it by 2*block, and at most seven icons precede visible icon
    -- eight. Stay below 7/32 pixel there, keeping clearance on short steps.
    if residual * factor > math.min(block / 16, pixels * factor / (20 * block)) then return nil, "width out of range" end
    local shorter = Extent(Fill(n - 4))
    local longer = Extent(Fill(n + 4))
    local repeatWidth = Extent(Fill(n))
    local empty = Extent("")
    -- A clipped or constant ruler cannot establish the marker length.
    -- Keep the empty baseline strict because every idle button uses it.
    if math.abs(empty - blank) > 0.0001 or math.abs(repeatWidth - filled) > 0.0001
      or math.abs(filled - shorter - 4) > 2 or math.abs(longer - filled - 4) > 2 then return nil, "unstable or clipped ruler" end
    return blank, D.GateFormatter(0, nil, Fill(n))
  end

  function Layout.Calibrate(s, region, pitch, retain)
    local scale = D.CarrierPixelScale(region)
    if not scale or not (scale > 0 and scale < math.huge) then return nil, "row scale" end
    local step = pitch * scale
    if not (step >= 2 and step < 255) or math.abs(step - math.floor(step + 0.5)) > 0.0001 then
      return nil, "row pitch"
    end
    -- Each lane covers at most five roster slots. Only raw marker
    -- chains contribute to the prefix, even after party / raid changes.
    local pixels, block, factor = math.floor(step + 0.5), retain or 8, 1
    if block ~= 8 and block ~= 64 then return nil, "unsupported lane count" end
    while factor < block and 2 * block * pixels > 2040 * factor do factor = factor * 2 end
    local ok, blank, formatter = pcall(Measure, 2 * block * pixels / factor, block, factor)
    if not ok then return nil, "ruler or formatter refused" end
    if not blank or not formatter then return nil, formatter or "marker calibration" end
    s.pitch, s.scale, s.block = pitch, scale, block
    s.blank, s.formatter, s.factor = blank * factor, formatter, factor
    return true
  end

  function Layout.Options(s, index)
    return {elementWidth=s.pitch*2+1,elementHeight=0,elementSpacing=-1,
      layoutIndex=index,forceNewLine=true,groupLineSpacing=0}
  end

  function Layout.Origin(s, group, region, height)
    local frame, point, x, y = D.SharedRowOrigin(group, region, height)
    if not frame or D.CarrierPixelScale(s.start) ~= s.scale or D.CarrierPixelScale(region) ~= s.scale then
      return nil, "row origin or scale"
    end
    Point(s.start, "TOPRIGHT", frame, point, x, y)
    return true
  end

  -- Only the art follows the prefix. The markers use their own origin.
  function Layout.Mark(result, entry, native, index)
    local s = result.shared
    local holder, text = native.memberMarkHolder, native.gateText
    holder:SetScale(s.factor / s.scale)
    holder:SetSize(1, 1)
    holder:SetAlpha(0)
    if not entry.base then entry.base = Layer(s.start) end
    -- Only the first text in a cell follows the previous cell. Its
    -- siblings and their parents must never also follow that endpoint.
    Point(holder, "TOPRIGHT", s.start, "TOPRIGHT", 0, 0)
    MarkFont(text)
    text:ClearAllPoints()
    if index == 1 then
      text:SetPoint("TOPRIGHT", entry.base, "TOPRIGHT", 0, 0)
    else
      text:SetPoint("TOPRIGHT", entry.buttons[index-1].gateText, "TOPLEFT", s.blank / s.factor, 0)
    end
    text:Show()
    native.button:SetApplicationCount(text, {formatter = s.formatter})

    -- Native local motion is doubled. Average it with the doubled prefix.
    local mid, box = native.gateClip, native.box
    mid:SetClipsChildren(false)
    mid:ClearAllPoints()
    mid:SetHeight(1)
    mid:SetPoint("TOPLEFT", entry.origin, "TOPRIGHT", -11 * s.pitch, 0)
    mid:SetPoint("TOPRIGHT", native.button, "TOPRIGHT", 11 * s.pitch, 0)
    box:ClearAllPoints()
    if box.SetRoundLayoutToNearestPixel then box:SetRoundLayoutToNearestPixel(true) end
    box:SetSize(result.width, result.height)
    box:SetPoint("TOPRIGHT", mid, "TOP", 0, 0)
  end

  function Layout.Finish(s, entry)
    assert(#entry.buttons == 10, "unexpected button count")
    local spans = entry.spans or {[1] = entry.buttons[10].gateText}
    if spans[s.block] == entry.finish then return end
    local n = 2
    while n < s.block do
      if not spans[n] or spans[n] == entry.finish then spans[n] = Layer(s.start) end
      n = n * 2
    end
    spans[s.block] = entry.finish
    entry.spans = spans
  end

  -- Each raw lane contains at most 5 members x 8 matches.
  -- Average the independent endpoints to obtain twice the occupied
  -- width. Only the art consumes that average. The safety margin accounts
  -- for calibration error even when every hidden overflow slot is filled.
  local function Pad(s)
    return (s.block * 5 * 8 + 1) * s.pitch + 20 / s.scale
  end

  -- Verify a public, empty ruler once, before allocating any live readers.
  -- If the client clamps a large span, use the ordinary layout instead.
  function Layout.CheckSpan(s)
    local ruler, text = probe.ruler, probe.text
    -- Cover both local frame units and physical pixels, even at low scale.
    local extent = 2 * Pad(s) * math.max(1, s.scale / s.factor)
    ruler:ClearAllPoints()
    ruler:SetPoint("LEFT", text, "LEFT", -extent, 0)
    ruler:SetPoint("RIGHT", text, "RIGHT", extent, 0)
    local width = ruler:GetWidth()
    ruler:ClearAllPoints()
    return not issecretvalue(width) and type(width) == "number"
      and math.abs(width - (extent * 2 + s.blank / s.factor)) <= 1 / s.factor
  end

  local function Average(s, frame, a, side, x, b, edge)
    if frame.faLeftSource == a and frame.faRightSource == b and frame.faLayout == s.layout then return end
    frame.faLayout = s.layout
    frame.faLeftSource = nil
    frame:ClearAllPoints()
    frame:SetHeight(1)
    local pad = b == s.start and s.pitch or s.pad
    frame:SetPoint("TOPLEFT", a, side, x - pad, 0)
    frame:SetPoint("TOPRIGHT", b, edge, pad, 0)
    frame.faLeftSource, frame.faRightSource = a, b
  end

  local function Allocate(s)
    local lanes = s.block
    local raw, totals = {}, {}
    s.pad = Pad(s)
    s.raw, s.totals = raw, totals
    for k = 1, lanes do
      raw[k] = Layer(s.start)
      Point(raw[k], "TOPRIGHT", s.start, "TOPRIGHT", 0, 0)
    end
    totals[1] = raw
    local n, edge = 1, "TOPRIGHT"
    while n * 2 < lanes do
      local level, prev = {}, totals[n]
      totals[n*2] = level
      for j = 2*n, lanes-1, 2*n do
        level[j] = Layer(s.start)
        Average(s, level[j], prev[j], edge, 0, prev[j-n], edge)
      end
      n, edge = n * 2, "TOP"
    end
  end

  function Layout.ResetSpans(s)
    s.layout = (s.layout or 0)+1
    if not s.raw then return end
    s.pad = Pad(s)
    local n, edge = 1, "TOPRIGHT"
    while n * 2 < s.block do
      local prev = s.totals[n]
      for j = 2*n, s.block-1, 2*n do
        Average(s,s.totals[n*2][j],prev[j],edge,0,prev[j-n],edge)
      end
      n, edge = n * 2, "TOP"
    end
  end

  local function WireSpans(s, entry, lane)
    local n, side, dx = 1, "TOPLEFT", s.blank / s.scale
    while n < s.block do
      local prior = math.floor((lane - 1) / n)
      local b, otherSide = s.start, "TOPRIGHT"
      if prior % 2 == 1 then
        b = s.totals[n][prior * n]
        if n > 1 then otherSide = "TOP" end
      end
      Average(s, entry.spans[n*2], entry.spans[n], side, dx, b, otherSide)
      n, side, dx = n * 2, "TOP", 0
    end
  end

  -- New cells can prepare their private spans within the existing frame
  -- budget. The slot is only a hint. Place checks the actual lane again,
  -- and Average reuses only the same endpoints at the same layout revision.
  -- Leave the live chain, the lane totals and all row ends untouched here.
  function Layout.Prime(s, row, entry, slot)
    if not slot or not s.raw or s.cancelled or row.shared ~= s or s.rows[row.selector] ~= row
      or entry.enabled or entry.active or entry.layout ~= s.layout then return end
    local chunks = s.block / 8
    if slot >= 1 and slot <= chunks * 5 then
      WireSpans(s, entry, (row.selector - 1) * chunks + math.floor((slot - 1) / 5) + 1)
    end
  end

  function Layout.Place(result, s, i)
    if not s.raw then Allocate(s) end
    local last, edge = s.ends[i-1], "TOPRIGHT"
    local prev, side, dx, count = s.start, "TOPRIGHT", 0, 0
    local chunks = s.block / 8
    local lane = (i - 1) * chunks + 1
    local limit = i * chunks
    if result and result.shown then
      for _, unit in ipairs(result.units) do
        local entry = result.entries[unit]
        if entry and entry.active then
          -- Start a fresh marker chain every five members. A summary
          -- never feeds another chain. The limit is 64 leaves in a raid.
          if count == 5 then
            if lane == limit then error("unexpected roster size") end
            Point(s.raw[lane], "TOPRIGHT", prev, side, dx, 0)
            prev, side, dx, count = s.start, "TOPRIGHT", 0, 0
            lane = lane + 1
          end
          count = count + 1
          Point(entry.origin, "TOPRIGHT", last, edge, 0, 0)
          Point(entry.base, "TOPRIGHT", prev, side, dx, 0)
          WireSpans(s, entry, lane)
          last, edge = entry.finish, "TOP"
          prev, side, dx = entry.spans[1], "TOPLEFT", s.blank / s.scale
        end
      end
    end
    Point(s.raw[lane], "TOPRIGHT", prev, side, dx, 0)
    for j = lane + 1, limit do Point(s.raw[j], "TOPRIGHT", s.start, "TOPRIGHT", 0, 0) end
    Point(s.ends[i], "TOPRIGHT", last, edge, 0, 0)
  end
end

-- A compatible Smart Group row needs one native list per unit, with an
-- independent filter group per selector. The unit still owns its native
-- buttons and the normal roster path still supplies member names.
do
  local active,pending = {},{}
  local party = {player=true,party1=true,party2=true,party3=true,party4=true}
  local function Restricted()
    return not InCombatLockdown or InCombatLockdown() or not C_Secrets
      or not C_Secrets.ShouldAurasBeSecret or C_Secrets.ShouldAurasBeSecret()
  end

  local raid = {}
  for i=1,40 do raid["raid"..i]=i end

  -- Accept only public roster tokens from the expected roster type.
  -- A change to raid size expands the prefix tree once, out of combat.
  local function RosterLanes(units)
    if not IsInRaid then return end
    if IsInRaid() then
      if #units>40 then return end
      local prev=0
      for i=1,#units do
        local unit=units[i]
        if issecretvalue(unit) or type(unit)~="string" then return end
        local index=raid[unit]
        if not index or index<=prev then return end
        prev=index
      end
      return 64
    end
    if #units>5 then return end
    for i=1,#units do
      local unit=units[i]
      if issecretvalue(unit) or type(unit)~="string" or not party[unit] then return end
      for j=1,i-1 do if unit==units[j] then return end end
    end
    return 8
  end
  -- Used only after SharedCloneLayout validates the entire dense child list.
  -- Its optional ninth child is a non-rendering aggregate. The lane geometry
  -- remains fixed even when fewer selectors need to participate.
  local function SelectorCount(group)
    return math.min(8,#group.controlledChildren)
  end

  -- A snapshot of the addon's own tracking state. No native aura, text
  -- or layout reads and no request to register, enable or refresh a list.
  function WeakAuras.GetSharedTrackerStatus(id)
    local group=WeakAuras.GetData(id)
    if not group then return "Group not found" end
    local parent=WeakAuras.GetRegion(id)
    local s=parent and parent.faMemberReaders
    if s and s.blocked then
      return "Sharing stopped - "..(s.reason or "reader setup or refresh")
    end
    if WeakAuras.IsOptionsOpen() then return "Editor open - check again after closing" end
    if not IsInRaid then return "Using separate readers - party check unavailable" end
    if parent and parent.faMemberStopped then return "Using separate readers - staged recovery declined" end
    if not s then
      if pending[id] and parent and parent.faMemberPool and parent.faMemberPool.s then
        return "Using separate readers - shared replacement pending"
      end
      local ok,eligible,why,i=pcall(D.SharedCloneLayout,group)
      if not ok then return "Layout check unavailable" end
      if not eligible then
        return "Using separate readers - "..(why or "layout")..(i and (" #"..i) or "")
      end
      if not parent or not parent.toShow then return "Tracker not active" end
      -- The parent can be shown just for prewarming in an excluded zone.
      local loaded, ordinary = 0, 0
      local count=SelectorCount(group)
      for index=1,count do
        local child=group.controlledChildren[index]
        if WeakAuras.IsAuraLoaded(child) then loaded=loaded+1 end
        local region=WeakAuras.GetRegion(child)
        local row=region and region.faGroupClones
        if row and row.shown and not row.shared then ordinary=ordinary+1 end
      end
      if ordinary>0 then return ("Using separate readers - %d active filters"):format(ordinary) end
      if loaded==0 then return "Tracker inactive - no spell filters loaded (check Load settings)" end
      return ("Waiting for readers - %d of %d spell filters loaded"):format(loaded,count)
    end
    for i=1,#s.members do
      if not s.rows[i] and WeakAuras.IsAuraLoaded(s.members[i]) then
        local region=WeakAuras.GetRegion(s.members[i])
        if region and region.faGroupClones and region.faGroupClones.memberPending then
          return "Sharing active - new member filter waiting for access"
        end
      end
    end
    if not next(s.rows) then return "Shared readers parked" end
    if s.collecting then return "Preparing shared readers" end
    if s.retiringOrdinary then return "Shared - retiring ordinary readers" end
    for _,r in pairs(s.rows) do
      if r.batchHeld then return "Preparing new group members" end
      if r.memberPending then return "Sharing active - new member filter waiting for access" end
    end
    local hosts,filters=0,0
    for _,b in pairs(s.buckets) do
      if b.host.faPending~=nil then return "Reader update pending" end
      if b.host.faEnabled and b.n>0 then
        hosts,filters=hosts+1,filters+b.n
      end
    end
    if hosts==0 then return "No active shared readers" end
    -- Count actual roster tokens only when asked. Filters can be isolated
    -- on a restricted join, or when an entire selector arrives late.
    local seen={}
    for _,r in pairs(s.rows) do
      for unit,e in pairs(r.entries) do
        if e.active and e.host.faEnabled then
          if e.labelPaused then return "Sharing active - name change waiting for access" end
          if seen[unit] and seen[unit]~=e.bucket then
            local mode=hosts==filters and "Separate" or "Partly shared"
            return ("%s - %d readers, %d filters"):format(mode,hosts,filters)
          end
          seen[unit]=e.bucket
        end
      end
    end
    if hosts==1 then return ("Shared - 1 reader, %d filters"):format(filters) end
    return ("Shared - %d readers, %d filters"):format(hosts,filters)
  end

  local function Retire(s)
    if s.retiring then return end
    s.retiring=true
    local clean = pcall(s.start.Hide, s.start)
    local masked = clean or pcall(Alpha,s.start,0)
    local waiting
    for _, b in pairs(s.buckets) do
      if b.unit and D.FrameReminderReader then D.FrameReminderReader(b,false) end
      local off=pcall(Bind,b.host,false) and b.host.faPending==nil and b.host.faEnabled==false
      if not off then clean=false end
      -- A successful SetEnabled(false) can still leave assignments visible
      -- until the native update. Require a hidden surface before handover.
      if not masked or not off then
        local hidden=pcall(b.host.Hide,b.host)
        if not masked and not hidden and not pcall(Alpha,b.host,0) then waiting=true end
      end
    end
    s.retiring,s.waiting=nil,waiting
    if clean and s.retry then
      s.retry:UnregisterAllEvents()
      s.retry:SetScript("OnEvent",nil)
      s.retry=nil
    elseif not clean and not s.retry then
      s.retry=CreateFrame("Frame")
      s.retry:SetScript("OnEvent",function() Retire(s) end)
      s.retry:RegisterEvent("PLAYER_REGEN_ENABLED")
      s.retry:RegisterEvent("ADDON_RESTRICTION_STATE_CHANGED")
      s.retry:RegisterEvent("PLAYER_ENTERING_WORLD")
    end
  end

  local function Detach(r)
    r.entries,r.ordinaryEntries,r.placed=r.ordinaryEntries,nil,nil
    r.labelsSettled=nil
    if r.shared.blocked then r.batchHeld=nil end
    r.shared,r.selector,r.memberPending=nil,nil,nil
    if r.edge then r.edge.faAttachTo=nil end
  end

  -- Never position a shared suffix after an ordinary selector. If a write
  -- fails, stop the entire lane and rebuild live siblings from their public
  -- rosters. The failing caller performs its own normal refresh or hide.
  function Readers.Abort(s, caller, reason, newRoster, recovering)
    if s.blocked then Retire(s); return end
    s.reason=s.reason or reason or "reader setup or refresh"
    s.blocked,s.cancelled=true,true
    active[s.id]=nil
    Retire(s)
    local rows=s.rows
    s.rows={}
    if s.waiting and caller then caller.waitingOn=s end
    for _,r in pairs(rows) do
      Detach(r)
      if s.waiting then r.waitingOn=s end
    end
    for _,r in pairs(rows) do
      if r~=caller and (newRoster or s.waiting) then
        -- Discard the old selection on raid conversion or while there is
        -- no way to mask the old artwork. Existing roster events rebind.
        if recovering then
          -- Ordinary hosts can still be enabled on a partial retirement.
          -- Mask each root. The roster will reconcile those hosts one
          -- selector at a time instead of disabling and reloading a raid.
          if not pcall(r.root.Hide,r.root) then pcall(Alpha,r.root,0) end
          r.shown,r.units=false,nil
          if r.origin then pcall(Point,r.edge,"TOPLEFT",r.origin,"TOPLEFT",0,0) end
          for _,entry in pairs(r.entries) do
            if entry.active then entry.labelPending=true end
          end
          r.labelsSettled=nil
        else
          pcall(D.HideGroupClones,r.region)
        end
        local state=r.region.faGroupRosterState
        if state then state.ready=false; state.info=nil end
      elseif r~=caller and r.shown and r.units then
        local measured,growth,spacing=pcall(D.FlowGrowth,r.data)
        if measured and growth=="LEFT" and spacing then
          r.spacing=spacing
          r.step=math.max(1,r.width+spacing)
          r.generation=r.generation+1
        end
        local ok, restored=pcall(Readers.Ordinary,r.region,r.data,r.units,true,{complete=r.complete},true)
        if not ok or not restored then
          pcall(D.HideGroupClones,r.region)
          local state=r.region.faGroupRosterState
          if state then state.ready=false; state.info=nil end
        end
      end
    end
  end

  local function SameSize(s,width,height,group)
    return s.width==width and s.height==height and s.spacing==group.blizzardFlowSpacing
  end

  local function SameMembers(s,group)
    if #s.members~=SelectorCount(group) then return false end
    for i=1,#s.members do
      if s.members[i]~=group.controlledChildren[i] then return false end
    end
    return true
  end

  local function Compatible(s,group)
    if not group then return false end
    local ok,width,height=D.SharedCloneLayout(group)
    return ok and SameSize(s,width,height,group) and SameMembers(s,group)
  end

  -- A live edit can change a sibling to another trigger type entirely.
  -- Check this before the normal display dispatcher chooses a renderer.
  function D.CheckMemberReaders(data)
    local s=active[data.id] or active[data.parent]
    if s then
      local ok,compatible=pcall(Compatible,s,WeakAuras.GetData(s.id))
      if not ok or not compatible then Readers.Abort(s,nil,"layout or settings changed") end
    end
  end

  local function ResizeCell(s,r,e)
    Layout.Finish(s,e)
    e.host:SetAuraGroupLayout(e.key,Layout.Options(s,r.selector))
    for k,n in ipairs(e.buttons) do Layout.Mark(r,e,n,k) end
    e.layout=s.layout
  end

  local function Resize(s,group,r,expand)
    if s.busy or s.cancelled or not group then return false end
    local same=SameSize(s,r.width,r.height,group)
    -- Refit only a fully parked row. Never combine old and new artwork
    -- during a staggered edit, even if the rounded pixel step is unchanged.
    if not same and next(s.rows) then return false end
    local growth,gap=D.FlowGrowth(r.data)
    if growth~="LEFT" or not gap then return false end
    local pitch=r.width+gap
    if same and not expand and s.pitch==pitch and D.CarrierPixelScale(r.region)==s.scale then
      return Layout.Origin(s,group,r.region,r.height)
    end
    if Restricted() then return false end
    local probe={}
    if not Layout.Calibrate(probe,r.region,pitch,expand or s.block)
      or not Layout.CheckSpan(probe) then return false end
    s.busy=true
    s.width,s.height,s.spacing=r.width,r.height,group.blizzardFlowSpacing
    s.pitch,s.scale,s.blank,s.formatter,s.factor=probe.pitch,probe.scale,probe.blank,probe.formatter,probe.factor
    if expand then
      s.block,s.raw,s.totals=expand,nil,nil
    end
    Layout.ResetSpans(s)
    if not Layout.Origin(s,group,r.region,r.height) then return false end
    r.spacing,r.step=gap,pitch
    for i=1,#s.members do
      local row=s.rows[i]
      if row then
        if D.CarrierPixelScale(row.region)~=s.scale then return false end
        row.spacing,row.step=gap,pitch
        for _,e in pairs(row.entries) do
          if e.active then ResizeCell(s,row,e) end
        end
        Layout.Place(row,s,i)
        row.placed=row.units
      end
    end
    s.busy=nil
    return not s.cancelled
  end

  function D.MemberReaderScaleChanged()
    -- Restart only hidden preparations. Already published readers finish
    -- retiring their predecessors, and active rows use the normal resize.
    for _,job in pairs(pending) do
      if job.pool and not job.retire then job.index=nil end
    end
    for id,s in pairs(active) do
      local _,r=next(s.rows)
      local ok,valid=pcall(Resize,s,WeakAuras.GetData(id),r)
      if not ok or not valid then s.busy=nil; Readers.Abort(s,nil,"row scale or position") end
    end
  end

  local function BindBucket(b,refresh)
    if b.n==0 and b.unit and D.FrameReminderReader then D.FrameReminderReader(b,false) end
    Bind(b.host,b.n>0,refresh)
    if b.host.faPending~=nil or b.host.faEnabled~=(b.n>0) then error("reader change refused") end
    if b.owner.cancelled then error("reader retired") end
    if b.unit and b.n==#b.owner.members and D.FrameReminderReader then D.FrameReminderReader(b,true) end
  end

  -- During a restricted first load, collect the selectors on NEW, hidden,
  -- disabled hosts. Close the batch before the first enable. An initial
  -- restricted build can span several passes of the normal paced loader.
  local function Publish(s)
    s.collecting,s.finish,s.newSelector,s.deadline=nil,nil,nil,nil
    for _,b in pairs(s.buckets) do BindBucket(b,false) end
    s.start:Show()
    if s.cancelled then error("retired during setup") end
  end

  local function FinishFirstLoad(s)
    if not s.collecting or s.cancelled then return end
    -- The whole row left before publication. Nothing has been enabled.
    -- Reuse these dormant buckets on the next actual load.
    if not next(s.rows) then s.finish=nil; return end
    if active[s.id]~=s or s.busy then Readers.Abort(s,nil,"interrupted first load"); return end
    -- Other displays can take many passes of the shared build budget.
    -- Wait only for this row's queued work, with one tick of grace after
    -- progress. Update publishes immediately on the last selector.
    local left=s.deadline-GetTime()
    if left>0 then
      local delay=s.newSelector and 0
      s.newSelector=nil
      for i=1,#s.members do
        if not s.rows[i] then
          local id=s.members[i]
          local entry=Private.regions[id]
          if (entry and entry.region and D.IsBuildPending(entry.region))
            or (Private.pacedLoads and Private.pacedLoads.queued[id]) then
            delay=math.min(left,0.05)
            break
          end
        end
      end
      if delay then
        C_Timer.After(delay,s.finish)
        return
      end
    end
    s.busy=true
    local ok=pcall(Publish,s)
    s.busy=nil
    if not ok then Readers.Abort(s,nil,"initial reader enable") end
  end

  local function State(r,units,lanes,pool)
    local group=D.FlowGroup(r.data)
    local parent=group and WeakAuras.GetRegion(group.id)
    if not parent then return end
    local s=pool and pool.s or parent.faMemberReaders
    if s and s.blocked then return end
    local locked=Restricted()
    if not s and (not InCombatLockdown or SecretButtons()) then return end
    local eligible=r.dx==-1 and r.width==r.data.width and r.height==r.data.height and not r.needFacts
      and not r.perUnit and not r.centered and r.filter=="HELPFUL"
      and r.candidates and r.candidates.includeSpellIDs and next(r.candidates.includeSpellIDs)
      -- An editor change can mutate the same group table. Recheck its
      -- dense child list before using the selector count, even on recovery.
      and D.SharedCloneLayout(group)
    local i,count
    if eligible then
      count=SelectorCount(group)
      if s and not SameMembers(s,group) then error("member order changed") end
      for k=1,count do if group.controlledChildren[k]==r.data.id then i=k; break end end
    end
    if not i then
      if s and next(s.rows) then Readers.Abort(s,r) end
      return
    end
    -- Group edits can precede the last child's reconfiguration. Snap the
    -- current width and gap exactly as the ordinary row does, on attach only.
    local growth,gap=D.FlowGrowth(r.data)
    if growth~="LEFT" or not gap then error("missing row spacing") end
    r.spacing,r.step=gap,math.max(1,r.width+gap)
    -- A parked selector must still have the same style and calibration.
    -- Never rewrite an existing cell's style or layout while restricted.
    if locked and s then
      local fresh=s.coldStart and not next(s.cells[i])
      if (not fresh and not r.sharedStyle) or s.pitch~=r.step or s.scale~=D.CarrierPixelScale(r.region) then
        error("row changed while restricted")
      end
      for _,unit in ipairs(units) do
        local e=s.cells[i][unit]
        if e and (e.style~=r.sharedStyle or e.layout~=s.layout) then
          error("changed filter while restricted")
        end
      end
    end
    -- During a partial import a sibling may already own ordinary lists.
    -- Keep the whole row ordinary until all those entries have parked.
    if not pool then
      for k=1,count do
        local peer=WeakAuras.GetRegion(group.controlledChildren[k])
        local other=peer and peer.faGroupClones
        if other and not other.shared and (other.shown or not (s and s.converted) and other.entries and next(other.entries)) then
          if s and next(s.rows) then Readers.Abort(s,r,"ordinary readers already present") end
          return
        end
      end
    end
    local clip=D.FlowClipParent(r.data,r.region)
    if not clip then error("missing group clip") end
    if not s then
      s={start=Layer(clip),clip=clip,id=group.id,members={},ends={},rows={},cells={},buckets={}}
      s.width,s.height,s.spacing=r.width,r.height,group.blizzardFlowSpacing
      if pool then pool.s,s.collecting=s,true else parent.faMemberReaders=s end
      s.reason="row frame setup"
      s.start:Hide()
      if locked then s.coldStart,s.collecting=true,true end
      if s.start.SetRoundLayoutToNearestPixel then s.start:SetRoundLayoutToNearestPixel(true) end
      s.reason="ruler setup"
      local measured,why=Layout.Calibrate(s,r.region,r.step,lanes)
      if not measured then s.reason=why; error("layout unavailable") end
      s.reason="unsupported tracker span"
      if not Layout.CheckSpan(s) then error("unsupported tracker span") end
      s.reason="row anchors"
      s.ends[0]=s.start
      for k=1,count do
        s.members[k]=group.controlledChildren[k]
        s.cells[k]={}
        s.ends[k]=Layer(s.start)
        Point(s.ends[k],"TOPRIGHT",s.ends[k-1],"TOPRIGHT",0,0)
      end
    end
    if s.clip~=clip or s.rows[i] or s.blocked or s.busy then error("row changed") end
    if not SameSize(s,r.width,r.height,group) or D.CarrierPixelScale(r.region)~=s.scale then
      if not Resize(s,group,r) then error("parked geometry") end
    end
    if s.pitch~=r.step then error("pitch changed") end
    -- A cold selector can run before the flow batch attaches its empty
    -- region, and combat can defer that reparent. All shared art is under
    -- start, never the empty region. Require the actual group-owned clip.
    if s.start:GetParent()~=clip or (r.region:GetParent()~=clip and
      (not (s.collecting or s.coldStart and locked) or clip:GetParent()~=parent or D.Busy(clip)))
      or not Layout.Origin(s,group,r.region,r.height) then
      error("row origin unavailable")
    end
    if s.members[i]~=r.data.id then error("member order changed") end
    s.reason=nil
    if not pool and active[s.id]~=s then active[s.id]=s end
    r.ordinaryEntries,r.entries=r.entries,s.cells[i]
    r.labelsSettled=nil
    r.shared,r.selector=s,i
    r.sharedStyle=r.sharedStyle or {}
    s.rows[i]=r
    if s.collecting and not pool then
      s.newSelector=true
      if not s.finish then
        -- A stalled build must never hold the ready filters indefinitely.
        s.deadline=GetTime()+2
        s.finish=function() FinishFirstLoad(s) end
        C_Timer.After(0,s.finish)
      end
    end
    return s
  end

  -- Attach a parked or cold raid row before counting the work it still
  -- needs. No button or filter is created by State. Let the usual update
  -- own the fallback if validation fails or the layout is unavailable.
  function D.BeginCloneBatch(r,units)
    if Restricted() or r.shared or r.shown or next(r.entries) and not r.converted then return end
    local lanes=RosterLanes(units)
    if not lanes or lanes~=64 then return end
    local ok,s=pcall(State,r,units,lanes)
    if ok and s then return s end
  end

  -- Native initialization can swallow an error. Verify every completed
  -- button and drop the callback's references to display and roster data.
  local function Initializer(token)
    return function(button)
      local e=token.entry
      if not e then return end
      local k=#e.buttons+1
      -- A provider can report an initializer error independently of
      -- AddAuraGroup. Stop this batch before using an inaccessible sibling.
      if token.stopped or token.done~=k-1 or (k>1 and D.Locked(e.buttons[k-1].gateText)) then
        token.stopped=true
        return
      end
      local native=D.BuildNativeButton(e.host,button,true,nil,true,true)
      e.buttons[k]=native
      Style(token.result,e,native)
      -- The provider has its own error boundary around each callback.
      -- A refusal after validation must stop the batch here, so the
      -- group can be retired cleanly without a second anchor attempt.
      if not pcall(Layout.Mark,token.result,e,native,k) then
        token.stopped=true
        return
      end
      token.done=token.done+1
    end
  end

  local function Bucket(r,s,unit,key)
    local host,opted=D.CreateAuraContainer(s.start,D.FlowGroup(r.data),true,"shared group clones")
    local b={host=host,n=0,owner=s,unit=key==unit and unit or nil}
    s.buckets[key]=b
    host:SetEnabled(false)
    if not opted then error("no layout template") end
    host:SetAuraProcessingPolicy(CustomAuraContainerAuraProcessingPolicy.None)
    host:SetUnit(unit)
    Point(host,"TOPRIGHT",s.start,"TOPRIGHT",0,0)
    host:SetFlowLayoutAxis(AnchorUtil.FlowLayoutAxis.Horizontal)
    host:SetFlowLayoutAnchorPoint("TOPRIGHT")
    host:SetFlowLayoutGrowthDirection(AnchorUtil.FlowDirection.Left,AnchorUtil.FlowDirection.Down)
    return b
  end

  local function PrepareCell(r,unit,staging)
    local s,i=r.shared,r.selector
    local e=r.entries[unit]
    local primed
    if not e then
      -- A new roster token can appear mid-fight. In that case build
      -- only its fresh, independent list for this selector. Do not
      -- register a group on a live restricted host or rebuild the rest
      -- of the raid. The isolated list is reused on subsequent visits.
      if SecretButtons() then return end
      local isolated=Restricted() and not s.collecting
      local b
      if r.refusedUnits and r.refusedUnits[unit] then
        if isolated then return end
        r.refusedUnits[unit]=nil
      end
      if isolated then b=Bucket(r,s,unit,{})
      else b=s.buckets[unit] or Bucket(r,s,unit,unit) end
      if s.collecting and (b.host.faEnabled~=false or b.host.faPending~=nil) then
        error("initial reader already enabled")
      end
      e={unit=unit,host=b.host,bucket=b,origin=Layer(s.start),finish=Layer(s.start),buttons={},key="g"..i}
      r.entries[unit]=e
      if s.collecting or isolated or staging then
        -- On a restricted start or join a button may lock as soon as the
        -- initializer returns. Paint each label inside that initializer.
        e.labelGeneration,e.labelStyle=r.generation,r.sharedStyle
        RefreshEntryLabels(r,e,nil,true)
        primed=true
      end
      local token={result=r,entry=e,done=0}
      local spec={
        -- The whole row clips after at most eight. The native pool initializes
        -- ten buttons. Only eight per group can ever enter the visible row.
        maxFrameCount=8,candidateFilters=r.candidates,sortMethod=r.sortMethod,sortDirection=r.sortDirection,
        layout=Layout.Options(s,i),
        initializeFrame=Initializer(token)
      }
      local ok=pcall(e.host.AddAuraGroup,e.host,e.key,r.filter,spec)
      token.entry,token.result=nil,nil
      -- This isolated host has never been enabled or used for placement.
      -- Keep all other filters live. The roster retries just this cell on
      -- unlock without recreating a raid of ordinary readers mid-fight.
      if isolated and not s.cancelled and (not ok or token.done~=10 or #e.buttons~=10) then
        b.host:Hide()
        r.entries[unit]=nil
        r.refusedUnits=r.refusedUnits or {}
        r.refusedUnits[unit]=true
        return
      end
      -- Isolate an incomplete filter only after the game confirms it is
      -- absent or disabled. Never let a broken group participate in layout.
      if (not ok or token.done~=10 or #e.buttons~=10) and b.n>0 and not s.cancelled
        and not token.stopped and not SecretButtons() and (s.collecting or not Restricted()) then
        local registered=e.host:HasAuraGroup(e.key)
        if issecretvalue(registered) then error("filter registration unavailable") end
        if registered==true then
          e.host:SetAuraGroupEnabled(e.key,false)
          registered=e.host:IsAuraGroupEnabled(e.key)
          if issecretvalue(registered) then error("filter state unavailable") end
        end
        if registered==false then
          b=Bucket(r,s,unit,e)
          e.host,e.bucket,e.buttons,e.base=b.host,b,{},nil
          token={result=r,entry=e,done=0}
          spec.initializeFrame=Initializer(token)
          ok=pcall(e.host.AddAuraGroup,e.host,e.key,r.filter,spec)
        end
      end
      token.entry,token.result=nil,nil
      if not ok or s.cancelled or token.done~=10 or #e.buttons~=10
        or D.Locked(e.buttons[10].gateText) then error("incomplete shared buttons") end
      if isolated then e.split=true end
      Layout.Finish(s,e)
      e.enabled,e.fresh,e.layout=true,true,s.layout
      b.n=b.n+1
    else
      if (e.style~=r.sharedStyle or e.layout~=s.layout) and Restricted() then
        error("filter change while restricted")
      end
      if e.style~=r.sharedStyle then
        e.host:SetAuraGroupCandidateFilters(e.key,r.candidates)
        for k,n in ipairs(e.buttons) do Style(r,e,n) end
      end
      if e.layout~=s.layout then
        ResizeCell(s,r,e)
      elseif e.style~=r.sharedStyle then
        for k,n in ipairs(e.buttons) do Layout.Mark(r,e,n,k) end
      end
    end
    if e.split then s.split=true end
    e.generation,e.style=r.generation,r.sharedStyle
    return e,primed
  end

  local function Enable(e,on,refresh)
    local b=e.bucket
    if e.enabled~=on then
      e.host:SetAuraGroupEnabled(e.key,on and not e.labelPaused)
      e.enabled=on
      b.n=b.n+(on and 1 or -1)
      refresh=false
    end
    if b.owner.cancelled then error("reader retired") end
    if not b.owner.collecting then BindBucket(b,refresh and not e.fresh) end
    e.fresh=nil
    e.active=on
  end

  -- The roster queue builds new filters out of combat, without exposing
  -- them to the live layout. Publication uses the regular ordered update.
  local function StageCell(r,unit,slot)
    local s=r.shared
    local e=PrepareCell(r,unit,true)
    if e then
      Enable(e,false)
      Layout.Prime(s,r,e,slot)
    end
    return e
  end
  function D.StageSharedClone(r,unit,slot)
    local s=r.shared
    if not s or s.busy or s.cancelled or s.collecting or Restricted() or r.entries[unit] then return end
    s.busy=true
    local ok,e=pcall(StageCell,r,unit,slot)
    s.busy=nil
    if not ok then
      local rows=s.rows
      Readers.Abort(s,nil,"preparing roster",true)
      if not s.waiting then D.RetrySeparateRoster(rows) end
      return
    end
    if not s.cancelled then return e end
  end

  local function ParkRow(r)
    local s,i=r.shared,r.selector
    for _,e in pairs(r.entries) do if e.active or e.enabled then Enable(e,false) end end
    Layout.Place(nil,s,i)
    s.rows[i]=nil
    Detach(r)
    if not next(s.rows) then active[s.id]=nil; s.start:Hide() end
  end

  function Readers.Release(r)
    local s=r.shared
    if not s then return end
    if s.busy then Readers.Abort(s,r,"nested release"); return end
    s.busy=true
    local ok=pcall(ParkRow,r)
    s.busy=nil
    if not ok or s.cancelled then Readers.Abort(s,r,"parking readers") end
  end

  local function AttachEnd(r,s)
    -- Return to normal row coordinates for the flow manager.
    local mid=r.memberMid
    if not mid or mid.faMemberEnd~=s.ends[r.selector] then
      mid=Layer(s.start)
      mid:SetHeight(1)
      mid:SetPoint("TOPLEFT",s.ends[r.selector],"TOPRIGHT",-20,0)
      mid:SetPoint("TOPRIGHT",s.start,"TOPRIGHT",20,0)
      mid.faMemberEnd=s.ends[r.selector]
      r.memberMid=mid
    end
    Point(r.edge,"TOPLEFT",mid,"TOP",0,0)
  end

  -- A restricted first load leaves the ordinary readers live. Prepare a
  -- replacement privately under the same roster budget as a late raid join.
  -- Keep at most one dormant pool per owner across interrupted attempts.
  local posted,Drain
  local function Schedule()
    if not posted and not Restricted() and not WeakAuras.IsOptionsOpen() then
      posted=GetTime()
      C_Timer.After(0,Drain)
    end
  end
  -- As Display.MembersWarming, for rows that get their shared lists back.
  function D.ReadersWaiting()
    return posted and next(pending) ~= nil and GetTime()-posted <= 1
  end

  function D.ResumeMemberReaders()
    if next(pending) then Schedule() end
  end

  function Readers.Request(r)
    local id=r.data.parent
    if not id then return end
    if not pending[id] then
      local parent=WeakAuras.GetRegion(id)
      if not parent or parent.faMemberStopped then return end
      if not parent.faMemberReaders then
        local group=D.FlowGroup(r.data)
        if not group or not D.SharedCloneLayout(group) then return end
      elseif not parent.faMemberReaders.split then return end
      pending[id]={parent=parent,id=id}
    end
    Schedule()
  end

  -- Cold recovery is deliberately independent of the active selector
  -- registry. During a rebuild existing names, timers and spell order
  -- are still supplied by the ordinary renderer.
  local function Start(job)
    local group=WeakAuras.GetData(job.id)
    local parent=job.parent
    if parent~=WeakAuras.GetRegion(job.id) or not parent.toShow or not group then return end
    local s=parent.faMemberReaders
    if s then
      if s.cancelled or s.collecting or not s.split or active[job.id]~=s or not Compatible(s,group) then return end
      job.split,job.index,job.slot=s,1,1
      return true
    end
    local eligible,width,height=D.SharedCloneLayout(group)
    if not eligible then return end
    local pool=parent.faMemberPool or {}
    parent.faMemberPool=pool
    local cold=pool.s
    -- A staged pool has never been shown. Keep its selector identities
    -- but let it refit after an editor interruption, before publication.
    if cold and not SameMembers(cold,group) then return end
    local rows,lanes={}
    for i=1,SelectorCount(group) do
      local id=group.controlledChildren[i]
      local region=WeakAuras.GetRegion(id)
      local r=region and region.faGroupClones
      if r and r.shown then
        local state=region.faGroupRosterState
        if r.width~=width or r.height~=height or not state or not state.ready
          or not r.units or not r.units[1] or not r.memberCandidate
          or r.shared or r.batchHeld or r.waitingOn or not region:IsShown() then return end
        lanes=RosterLanes(r.units)
        if not lanes then return end
        rows[i]=r
      elseif WeakAuras.IsAuraLoaded(id) then return end
    end
    if not next(rows) then return end
    if job.pool and job.rows then
      for _,r in pairs(job.rows) do r.preparing=nil end
    end
    job.pool,job.rows,job.index,job.slot,job.reset=pool,rows,1,1,nil
    if cold then
      -- An interrupted pass may have had a different roster. These
      -- hosts have never been enabled, and are still hidden.
      local keep={}
      for i,cells in ipairs(cold.cells) do
        if rows[i] then
          for _,unit in ipairs(rows[i].units) do keep[unit]=i end
        end
        for unit,e in pairs(cells) do
          if e.enabled and keep[unit]~=i then
            local reset=job.reset or {}
            job.reset=reset
            reset[#reset+1]=e
          end
        end
      end
      if cold.raw then
        for i in pairs(cold.rows) do if not rows[i] then Layout.Place(nil,cold,i) end end
      end
      wipe(cold.rows)
      local _,member=next(rows)
      local expand=lanes>cold.block and lanes or nil
      if (expand or not SameSize(cold,width,height,group) or D.CarrierPixelScale(member.region)~=cold.scale)
        and not Resize(cold,group,member,expand) then
        error("invalid staged layout")
      end
    end
    for i,r in pairs(rows) do
      local view={}
      r.preparing=0
      for k,v in pairs(r) do view[k]=v end
      view.entries,view.nameScratch,view.preparing={},nil,nil
      if not State(view,r.units,lanes,pool) then error("unavailable reader pool") end
      -- ConfigureGroupClones clears this token on every real edit.
      -- Reuse it when only the preparation was interrupted.
      r.sharedStyle=view.sharedStyle
    end
    return true
  end

  local function Current(job,verify)
    local s=job.pool.s
    if job.parent.faMemberReaders or job.parent~=WeakAuras.GetRegion(job.id) or not job.parent.toShow then return end
    for i=1,#s.members do
      local r=job.rows[i]
      local view=s.rows[i]
      if r then
        if not r.shown or r.shared or r.region.faGroupClones~=r or r.generation~=view.generation or r.data~=view.data
          or r.preparing~=0 or r.units~=view.units or r.visit~=view.visit or r.batchHeld or not r.region:IsShown()
          or not r.region.faGroupRosterState or not r.region.faGroupRosterState.ready then return end
        if verify and (WeakAuras.GetRegion(s.members[i])~=r.region or D.FlowClipParent(r.data,r.region)~=s.clip
          or D.CarrierPixelScale(r.region)~=s.scale) then return end
      elseif WeakAuras.IsAuraLoaded(s.members[i]) then return end
    end
    return not verify or Compatible(s,WeakAuras.GetData(job.id))
  end

  local function Commit(job)
    local s=job.pool.s
    if not Current(job,true) or Restricted() then return end
    -- All selectors have been placed. Do not reveal a partial first
    -- eight or mix the two sets of endpoints across frames.
    for _,b in pairs(s.buckets) do BindBucket(b,false) end
    if not Current(job,true) or Restricted() then error("roster changed while binding") end
    for i,r in pairs(job.rows) do
      local v=s.rows[i]
      r.spacing,r.step=v.spacing,v.step
      r.shared,r.selector,r.sharedStyle,r.memberPending=s,i,v.sharedStyle,nil
      r.ordinaryEntries,r.entries,r.placed=r.entries,v.entries,r.units
      r.converted,r.preparing=true,nil
      -- Other entries now: their labels have not been looked at yet.
      r.labelsSettled=nil
      s.rows[i]=r
    end
    job.parent.faMemberPool,job.parent.faMemberReaders=nil,s
    active[job.id]=s
    s.collecting,s.converted=nil,true
    -- Park every old chain before connecting any shared endpoint.
    -- Otherwise the inactive ordinary buttons still depend on the
    -- preceding shared totals. Repaint restores these links on fallback.
    for i=1,#s.members do
      local region=WeakAuras.GetRegion(s.members[i])
      local row=region and region.faGroupClones
      if row then
        if row.shared==s then row.root:Hide() end
        for _,e in pairs(row.ordinaryEntries or row.entries) do
          if e.origin.faAttachTo==row.origin then
            Point(e.origin,"TOPLEFT",s.start,"TOPRIGHT",0,0)
          end
        end
      end
    end
    for _,r in pairs(job.rows) do AttachEnd(r,s) end
    s.start:Show()
    -- Ordinary artwork was hidden as one operation per selector. Retire
    -- the old native registrations separately so a raid handover does
    -- not also perform 320 SetEnabled calls on the same frame.
    s.retiringOrdinary=true
    job.retire,job.index,job.slot=s,1,nil
    return true
  end

  local function RetireStep(job,left)
    local s=job.retire
    local start,count=debugprofilestop(),0
    while job.index<=#s.members do
      local r=job.rows[job.index]
      local unit,e
      if r and r.shared==s and r.ordinaryEntries then unit,e=next(r.ordinaryEntries,job.slot) end
      if unit then
        job.slot=unit
        if e.active then
          Bind(e.host,false)
          if e.host.faEnabled or e.host.faPending~=nil then error("ordinary host still enabled") end
          e.active=false
          count=count+1
          if count>=16 or debugprofilestop()-start>=left then return true end
        end
      else job.index,job.slot=job.index+1,nil end
    end
    s.retiringOrdinary=nil
  end

  local function ColdStep(job)
    local reset=job.reset
    if reset and #reset>0 then
      Enable(reset[#reset],false)
      reset[#reset]=nil
      return true
    end
    local s=job.pool.s
    while job.index<=#s.members do
      local r=s.rows[job.index]
      if r then
        local unit=r.units[job.slot]
        if unit then
          local e,primed=PrepareCell(r,unit,true)
          if not e then error("unavailable reader") end
          if not primed then
            e.labelGeneration,e.labelStyle=r.generation,r.sharedStyle
            RefreshEntryLabels(r,e,nil,true)
          end
          if e.labelPaused or e.labelPending then error("inaccessible label") end
          e.visit=r.visit
          Enable(e,true)
          job.slot=job.slot+1
          return true
        end
        Layout.Place(r,s,job.index)
        job.index,job.slot=job.index+1,1
        return true
      else
        job.index=job.index+1
      end
    end
    return Commit(job)
  end

  -- A selector arriving after publication in lockdown uses an isolated
  -- host. Replace only that cell after unlock. No other group is parked,
  -- and a refused registration must not cause repeated allocations.
  local function Join(r,unit,old)
    local s=r.shared
    r.entries[unit]=nil
    local e=PrepareCell(r,unit,true)
    if not e or e.labelPending then error("isolated registration") end
    -- PrepareCell has already isolated an incomplete registration. Keep
    -- the original working host, park the spare and do not repeat it.
    if e.bucket.unit~=unit then
      Enable(e,false)
      r.entries[unit]=old
      old.split=nil
      return
    end
    e.visit=r.visit
    Enable(e,true)
    Enable(old,false)
    Layout.Place(r,s,r.selector)
  end

  local function SplitStep(job)
    local s=job.split
    if s.cancelled or s.busy or active[job.id]~=s then return end
    while job.index<=#s.members do
      local r=s.rows[job.index]
      local unit=r and r.shown and r.units and r.units[job.slot]
      if unit then
        local e=r.entries[unit]
        job.slot=job.slot+1
        if e and e.split and e.active then
          s.busy=true
          local ok=pcall(Join,r,unit,e)
          s.busy=nil
          if not ok then
            Readers.Abort(s,nil,"joining delayed selector",true)
            if not s.waiting then D.RetrySeparateRoster(job.rows) end
            return
          end
          return true
        end
      else job.index,job.slot=job.index+1,1 end
    end
    s.split=nil
  end

  local function Step(job,left)
    if job.retire then
      if RetireStep(job,left) then return true end
      if job.retire.split then
        job.pool,job.rows,job.retire,job.index=nil,nil,nil,nil
        return true
      end
      return
    end
    local start=debugprofilestop()
    if not job.index then
      if not Start(job) then return end
      if job.split then job.rows=job.split.rows end
    elseif job.pool and not Current(job) then
      job.index=nil
      return true
    end
    for i=1,8 do
      if debugprofilestop()-start>=left then break end
      if Restricted() or WeakAuras.IsOptionsOpen() then job.index=nil; return true end
      if job.pool then
        if not ColdStep(job) then return end
        if job.retire then return true end
      elseif not SplitStep(job) then return end
    end
    return true
  end

  local atRow -- the tracker that Drain is working on
  Drain=function()
    posted=nil
    local id,job=next(pending)
    if not id then return end
    atRow=id
    if D.MemberReadersLeaving and D.MemberReadersLeaving() or Restricted() or WeakAuras.IsOptionsOpen() then
      if not job.retire then job.index=nil end
      return
    end
    -- Displays that are still to be built go first. This tracker shows everything already.
    local left=D.SpareBudgetLeft and D.SpareBudgetLeft(true) or D.FrameBudgetLeft()
    if left>0 then
      local start=debugprofilestop()
      local ok,more=pcall(Step,job,left)
      if not ok then
        local s=job.pool and job.pool.s
        if s and job.parent.faMemberReaders==s then
          local rows=s.rows
          Readers.Abort(s,nil,"returning from ordinary readers",true,true)
          if not s.waiting then D.RetrySeparateRoster(rows,true) end
        elseif s then
          Retire(s)
          job.parent.faMemberStopped=true
        end
      end
      if not ok or not more then
        if job.pool and job.rows then
          for _,r in pairs(job.rows) do r.preparing=nil end
        end
        pending[id]=nil
      end
      D.FrameBudgetSpend(debugprofilestop()-start)
    end
    if next(pending) then Schedule() end
  end
  -- After an error that tracker keeps the separate readers it has, and the others
  -- go on. The same job would fail in every frame.
  Drain=Private.Guarded(Drain,function()
    posted=nil
    if atRow then pending[atRow]=nil end
    if next(pending) then Schedule() end
  end)

  local function Update(r,units,shown,info,force,worldReads,ids)
    local lanes=RosterLanes(units)
    if not lanes then
      local s=r.shared or active[r.data.parent]
      if s then Readers.Abort(s,r,"unsupported roster",true) end
      return false
    end
    if not r.shared then
      if #units==0 then return false end
      if next(r.entries) then
        local parent=WeakAuras.GetRegion(r.data.parent)
        local s=parent and parent.faMemberReaders
        if not s or not s.converted then return false end
      end
    end
    -- A late selector cannot attach to an already restricted row. Keep
    -- the existing selectors intact until the roster's normal unlock retry.
    if not r.shared and SecretButtons() then
      local parent=WeakAuras.GetRegion(r.data.parent)
      local current=parent and parent.faMemberReaders
      if current and not current.blocked then
        r.memberPending=true
        return true
      end
      return false
    end
    local s=r.shared or State(r,units,lanes)
    if not s then return false end
    if s.busy then s.cancelled=true; error("nested member update") end
    if lanes>s.block and not Resize(s,D.FlowGroup(r.data),r,lanes) then
      s.busy=nil
      Readers.Abort(s,r,"raid layout unavailable",true)
      return false
    end
    s.busy=true
    -- Disabling a native group releases its assigned buttons and clears
    -- their text. An absent member therefore occupies zero width. Keep
    -- the existing anchors for any ordered subset, including reappearances.
    local placed,index=r.placed,1
    local change=not placed or r.shown~=shown
    r.memberPending=nil
    r.shown,r.complete=shown,info and info.complete==true
    r.maxUnitCount=r.complete and #units or nil
    r.visit=(r.visit or 0)+1
    for _,unit in ipairs(units) do
      local e,primed=PrepareCell(r,unit)
      if not e then
        r.memberPending=true
      else
        local replace=force==true or type(force)=="table" and force[unit]
        local restyled=e.labelStyle~=r.sharedStyle
        if primed then
          if worldReads then worldReads.generation=worldReads.generation+1 end
        elseif not e.active or replace or restyled then
          e.labelGeneration=r.generation
          local reads
          if worldReads and not worldReads.worldPass.interrupted then
            local guid=ids and ids[unit]
            if guid and guid~="" and not restyled and not e.active and e.host.faPending==nil then
              local identity=worldReads.members[unit]
              if not identity then identity={}; worldReads.members[unit]=identity end
              if identity.guid~=guid then identity.guid,identity.generation=guid,nil end
              reads=worldReads
            else
              worldReads.generation=worldReads.generation+1
            end
          end
          RefreshEntryLabels(r,e,nil,restyled,reads)
          e.labelStyle=r.sharedStyle
        end
        if not change then
          while index<=#placed and placed[index]~=unit do index=index+1 end
          change=index>#placed
          index=index+1
        end
        e.visit=r.visit
        -- A full refresh schedules a read of every selector on this host.
        -- Keep each selector's name and enable work, including retries.
        -- Record only successful requests on an already active reader.
        local pass = replace and force ~= true and force.rosterPass
        local id = pass and force.rosterIDs[unit]
        local b = e.bucket
        if id and id ~= "" and shown and e.active and e.enabled and not e.fresh and not e.labelPaused
          and b.unit == unit and not b.owner.collecting and b.host.faEnabled and b.host.faPending == nil
          and not restyled and pass == D.CurrentRosterPass() then
          Enable(e,shown,force.requests[b] ~= id)
          force.requests[b] = id
        else
          Enable(e,shown,replace)
        end
      end
      if s.cancelled then error("roster changed while binding") end
    end
    for _,e in pairs(r.entries) do if e.active and e.visit~=r.visit then Enable(e,false) end end
    r.units=units
    if change then
      Layout.Place(r,s,r.selector)
      AttachEnd(r,s)
      -- Unprepared roster slots must cause placement on their first
      -- successful retry. Never link to the old button chain on refusal.
      if r.memberPending then r.placed=nil else r.placed=units end
    end
    if s.cancelled then error("retired during setup") end
    if s.collecting then
      local complete=true
      for i=1,#s.members do if not s.rows[i] then complete=false; break end end
      if complete then Publish(s) end
    else
      s.start:Show()
    end
    s.busy=nil
    if s.cancelled then error("roster changed during setup") end
    if s.split then Readers.Request(r)
    elseif s.retiringOrdinary then D.ResumeMemberReaders() end
    return true
  end

  function Readers.Refresh(r,units,shown,info,force,worldReads,ids)
    local state=r.region.faGroupRosterState
    local epoch=state and state.epoch
    -- Only a total refusal defers ordinary readers. The roster's existing
    -- retry can run before our cleanup frame on the same unlock event.
    -- Nil means still pending, false selects the normal renderer.
    local previous=r.waitingOn
    if previous then
      if previous.waiting then Retire(previous) end
      if previous.waiting then return nil end
      r.waitingOn=nil
    end
    local ok,handled=pcall(Update,r,units,shown,info,force,worldReads,ids)
    if ok then
      if r.waitingOn and r.waitingOn.waiting then return nil end
      return handled
    end
    local group=D.FlowGroup(r.data)
    local parent=group and WeakAuras.GetRegion(group.id)
    local s=r.shared or parent and parent.faMemberReaders
    if s then
      s.busy=nil
      local why=not next(s.buckets) and "row origin or container" or "reader setup or refresh"
      Readers.Abort(s,r,why)
    end
    if r.waitingOn and r.waitingOn.waiting then return nil end
    if state and (state.epoch~=epoch or state~=r.region.faGroupRosterState or not r.region:IsShown()) then
      return true
    end
    return false
  end
end

local function Prepare(result, unit)
  local entry = result.entries[unit]
  if not entry then
    local origin = Layer(result.root)
    entry = {unit=unit, origin=origin, finish=Layer(result.root), buttons={}}
    result.entries[unit] = entry
  end
  if entry.generation == result.generation then return entry end
  local host = entry.host
  if not host then host = Host(result.root,result.data,unit); entry.host = host end
  local cap = result.perUnit and 1 or math.huge
  local layout = {elementWidth=result.width+math.abs(result.dx)*(result.spacing+1),
    elementHeight=result.height+math.abs(result.dy)*(result.spacing+1), elementSpacing=-1}
  local primed
  if not entry.group then
    if result.memberCandidate and result.rosterDemand and not entry.buttons[1] then
      -- Style paints the public name while the button is still writable.
      entry.labelGeneration=result.generation
      RefreshEntryLabels(result,entry,nil,true)
      primed=true
    end
    host:AddAuraGroup("Matches", result.filter, {
      maxFrameCount=cap, layout=layout, candidateFilters=result.candidates,
      sortMethod=result.sortMethod, sortDirection=result.sortDirection,
      initializeFrame=function(button)
        local native = D.BuildNativeButton(host,button,false,nil,true,nil,true)
        entry.buttons[#entry.buttons+1] = native
        Style(result,entry,native)
      end,
    })
    entry.group = true
  else
    host:SetAuraGroupMaxFrameCount("Matches",cap)
    host:SetAuraGroupFilterString("Matches",result.filter)
    host:SetAuraGroupCandidateFilters("Matches",result.candidates)
    host:SetAuraGroupLayout("Matches",layout)
    host:SetAuraGroupSortMethod("Matches",result.sortMethod,result.sortDirection)
    for _, native in ipairs(entry.buttons) do Style(result,entry,native) end
  end
  entry.bestID,entry.timedOnly,entry.order = nil,false,result.sortDirection
  host:SetFlowLayoutAxis(result.dx == 0 and AnchorUtil.FlowLayoutAxis.Vertical or AnchorUtil.FlowLayoutAxis.Horizontal)
  host:SetFlowLayoutAnchorPoint(result.corner)
  host:SetFlowLayoutGrowthDirection(result.dx < 0 and AnchorUtil.FlowDirection.Left or AnchorUtil.FlowDirection.Right,
    result.dy > 0 and AnchorUtil.FlowDirection.Up or AnchorUtil.FlowDirection.Down)
  if result.showEmptyUnits then
    local layer = entry.empty
    if not layer then layer = Buffered(result.root); entry.empty = layer end
    local m = result.margin
    layer:SetSize(result.width+2*m,result.height+2*m)
    local mx = result.corner == "TOPRIGHT" and m or -m
    local my = result.corner == "BOTTOMLEFT" and -m or m
    Point(layer,result.corner,entry.origin,"TOPLEFT",mx,my)
    SetSample(result,entry,"sample",layer,entry.origin,0,0)
    Eraser(result,entry,"erase",layer,unit)
  end
  entry.generation = result.generation
  return entry,primed
end

D.PrepareGroupCloneEntry=Prepare

local function MemberRule(trigger)
  if not trigger.useMatchPerUnit_count or trigger.perUnitMode == "unaffected" then return true end
  local op, n = trigger.matchPerUnit_countOperator, tonumber(trigger.matchPerUnit_count)
  if not n or not op then return true end
  if op == ">=" and n <= 1 or op == ">" and n < 1 or op == "~=" and (n < 1 or n ~= math.floor(n)) then return true end
  if op == "<=" and n < 1 or op == "<" and n <= 1 or op == "==" and (n < 1 or n ~= math.floor(n)) then return false end
  return nil
end

local function Park(entry)
  Bind(entry.host,false); Bind(entry.erase,false); Bind(entry.zeroErase,false); Bind(entry.measure,false)
  Alpha(entry.host,0); Alpha(entry.empty,0)
  if entry.zeroSample then entry.zeroSample.button:Hide() end
  entry.active = false
end

local function DisableMeasureInput(button)
  button:EnableMouse(false)
end

-- A centered row's backwards measurement is independent of the visible
-- chain, so measuring from the group's center cannot form an anchor cycle.
-- Only unreadable variable-length rows need another native list per unit.
local function Measure(result, entry)
  local host=entry.measure
  if not host then host=Host(result.root,result.data,entry.unit); host:SetAlpha(0); entry.measure=host end
  if host.faGeneration~=result.generation then
    local horizontal=result.dx~=0
    local layout={elementWidth=horizontal and result.half+1 or result.width,
      elementHeight=horizontal and result.height or result.half+1,elementSpacing=-1}
    local cap=result.perUnit and 1 or math.huge
    if not host:HasAuraGroup("Span") then
      host:AddAuraGroup("Span",result.filter,{candidateFilters=result.candidates,maxFrameCount=cap,layout=layout,initializeFrame=DisableMeasureInput})
    else
      host:SetAuraGroupFilterString("Span",result.filter)
      host:SetAuraGroupCandidateFilters("Span",result.candidates)
      host:SetAuraGroupMaxFrameCount("Span",cap)
      host:SetAuraGroupLayout("Span",layout)
    end
    host:SetFlowLayoutAxis(horizontal and AnchorUtil.FlowLayoutAxis.Horizontal or AnchorUtil.FlowLayoutAxis.Vertical)
    host:SetFlowLayoutAnchorPoint(result.far)
    host:SetFlowLayoutGrowthDirection(horizontal and AnchorUtil.FlowDirection.Left or AnchorUtil.FlowDirection.Right,
      horizontal and AnchorUtil.FlowDirection.Down or AnchorUtil.FlowDirection.Up)
    host.faGeneration=result.generation
  end
  Bind(host,true)
  return host
end

local function Repaint(region, facts)
  local result = region.faGroupClones
  if not result or not result.units then return end
  result.facts = facts
  local units, t = result.units, result.trigger
  local zero = result.complete and D.GroupResultZeroAllowed(t,#units)
  local positive = D.GroupPositiveDisposition(t,#units,result.complete)
  local global = facts and D.GroupCountsPass(t,facts.holders,facts.matches,facts.total)
  local neutral = result.perUnit and MemberRule(t)
  -- For an unreadable group a qualifying holder proves "at least one" by
  -- itself. A non-holder cannot prove how many other units have the buff.
  local nativeEmpty = result.complete and zero and positive == true and neutral == true
  local prev, rect, dx, dy = result.origin, result.step, result.dx, result.dy
  local shadow=result.centered and result.shadowStart
  local allUnqualified = not facts and neutral == false and zero
  local visuallyEmpty = zero and not facts
    and (not result.perUnit or result.showEmptyUnits and not nativeEmpty and neutral == true)
  local publicFallback = facts and global and facts.matches == 0 and not result.perUnit
  local useFallback = visuallyEmpty or publicFallback
  if useFallback or result.zero then
    if not result.zero then result.zero = Buffered(result.root) end
    local m = result.margin
    local count = result.perUnit and #units or 1
    local span = rect * math.max(0,count-1)
    result.zero:SetSize(result.width+math.abs(dx)*span+2*m,result.height+math.abs(dy)*span+2*m)
    Point(result.zero,result.corner,result.origin,"TOPLEFT",result.corner=="TOPRIGHT" and m or -m,
      result.corner=="BOTTOMLEFT" and -m or m)
    Alpha(result.zero, useFallback and 1 or 0)
    if #units==0 and useFallback and not result.perUnit then
      SetSample(result,result,"soloSample",result.zero,result.origin,0,0).button:Show()
      Counts(result,result.soloSample,facts)
    elseif result.soloSample then result.soloSample.button:Hide() end
  end
  for i,unit in ipairs(units) do
    local e = result.entries[unit]
    local m = facts and facts.members[unit]
    local combined = result.perUnit
    local eligible = m and m.qualifies ~= false and m.count > 0
    local needPos = not combined or t.perUnitMode ~= "unaffected"
    local pos = needPos and (facts and global and (not combined or eligible)
      or not facts and positive == true and (not combined or neutral == true) and not result.sortByID)
    local neg = result.showEmptyUnits and (facts and global and not eligible or nativeEmpty and not facts or allUnqualified)
    local best = result.sortByID and m and eligible and m.spellId or nil
    -- Blizzard puts permanent buffs last. Legacy compares their timestamp
    -- (zero) directly. Where time is public, preserve that preference even
    -- when permanent and timed instances share the same spell ID.
    local timedOnly = result.timePreference and t.combineMode=="showHighest" and m and m.expires~=nil or false
    local order=result.sortDirection
    if result.timePreference and m and m.winner and not m.uncertain and m.winner.expirationTime==0 then
      order=AuraContainerSortDirection.Reverse
    end
    if order~=e.order then e.host:SetAuraGroupSortMethod("Matches",result.sortMethod,order); e.order=order end
    if best ~= e.bestID or timedOnly ~= e.timedOnly then
      local candidates=result.candidates
      if best then candidates={includeSpellIDs={[best]=true}}
      elseif timedOnly then candidates=result.timedCandidates end
      e.host:SetAuraGroupCandidateFilters("Matches", candidates)
      e.bestID,e.timedOnly = best,timedOnly
    end
    Point(e.origin,"TOPLEFT",prev,"TOPLEFT",0,0)
    if not facts and nativeEmpty and t.perUnitMode=="unaffected" then
      Point(e.host,result.far,e.origin,"TOPLEFT",dx*(rect+1),dy*(rect+1))
    else
      Point(e.host,result.corner,e.origin,"TOPLEFT",0,0)
    end
    Alpha(e.host,pos and 1 or 0)
    Alpha(e.empty,neg and 1 or 0)
    if e.erase then Bind(e.erase,neg and not facts and not allUnqualified or false) end
    if result.hasCountText then for _, native in ipairs(e.buttons) do Counts(result,native,facts,m) end end
    if result.showEmptyUnits and e.sample then Counts(result,e.sample,facts,m) end
    if useFallback then
      if not result.perUnit and i==1 or result.perUnit then
        local offset = result.perUnit and (i-1)*rect or 0
        local sample = SetSample(result,e,"zeroSample",result.zero,result.origin,dx*offset,dy*offset)
        sample.button:Show()
        Counts(result,sample,facts,m)
      elseif e.zeroSample then e.zeroSample.button:Hide() end
      if visuallyEmpty then Eraser(result,e,"zeroErase",result.zero,unit) end
    elseif e.zeroSample then e.zeroSample.button:Hide() end
    Bind(e.zeroErase,visuallyEmpty == true)
    local places
    local inverse=not facts and nativeEmpty and t.perUnitMode=="unaffected"
    if facts then places = global and (not combined and m.count or pos and 1 or neg and 1 or 0) or 0
    elseif nativeEmpty and t.perUnitMode=="all" or allUnqualified and result.showEmptyUnits then places=1
    elseif not inverse and not pos then places=0 end
    if places then
      Point(e.finish,"TOPLEFT",e.origin,"TOPLEFT",dx*rect*places,dy*rect*places)
    elseif inverse then
      -- Empty: a one-pixel list advances one icon. Occupied: its extra
      -- icon width cancels the advance. Both are native anchor relations.
      Point(e.finish,"TOPLEFT",e.host,result.corner,0,0)
    elseif pos then
      Point(e.finish,"TOPLEFT",e.host,result.far,-dx,-dy)
    else
      Point(e.finish,"TOPLEFT",e.origin,"TOPLEFT",0,0)
    end
    prev=e.finish
    if shadow then
      e.shadowEnd=e.shadowEnd or Layer(result.root)
      if places then
        Bind(e.measure,false)
        Point(e.shadowEnd,"TOPLEFT",shadow,"TOPLEFT",-dx*result.half*places,-dy*result.half*places)
      else
        local span=Measure(result,e)
        if inverse then
          Point(span,result.corner,shadow,"TOPLEFT",-dx*(result.half+1),-dy*(result.half+1))
          Point(e.shadowEnd,"TOPLEFT",span,result.far,0,0)
        else
          Point(span,result.far,shadow,"TOPLEFT",0,0)
          Point(e.shadowEnd,"TOPLEFT",span,result.corner,dx,dy)
        end
      end
      shadow=e.shadowEnd
    else Bind(e.measure,false) end
  end
  if publicFallback or visuallyEmpty and positive~=true then
    local places = result.perUnit and #units or 1
    Point(result.edge,"TOPLEFT",result.origin,"TOPLEFT",dx*rect*places,dy*rect*places)
    if shadow then Point(result.shadowEdge,"TOPLEFT",result.shadowStart,"TOPLEFT",-dx*result.half*places,-dy*result.half*places) end
  else
    local extra=visuallyEmpty and not result.perUnit and 1 or 0
    Point(result.edge,"TOPLEFT",prev,"TOPLEFT",dx*rect*extra,dy*rect*extra)
    if shadow then Point(result.shadowEdge,"TOPLEFT",shadow,"TOPLEFT",-dx*result.half*extra,-dy*result.half*extra) end
  end
end

function D.ConfigureGroupClones(region, data)
  local result = Result(region)
  Readers.Release(result)
  D.CheckMemberReaders(data)
  result.root:Hide()
  result.shown, result.units, result.facts = false, nil, nil
  if D.GroupCloneFacts then D.GroupCloneFacts(region,nil) end
  result.data, result.trigger = data, D.GetTrigger(data)
  local t = result.trigger
  result.perUnit = D.GroupMatchMode(data,t) == "perUnit"
  result.showEmptyUnits = result.perUnit and (t.perUnitMode=="unaffected" or t.perUnitMode=="all")
  result.sortMethod = result.perUnit and AuraContainerSortMethod.ExpirationOnly or AuraContainerSortMethod.AuraInstanceIDOnly
  result.sortDirection = result.perUnit and t.combineMode=="showHighest" and AuraContainerSortDirection.Reverse or AuraContainerSortDirection.Normal
  result.filter, result.candidates = D.FilterString(t), D.RawCandidateFilters(data)
  local ids = result.candidates and result.candidates.includeSpellIDs
  result.sortByID = result.perUnit and (t.combineMode=="showLowestSpellId" or t.combineMode=="showHighestSpellId")
    and (not ids or next(ids,next(ids))~=nil)
  result.timePreference = result.perUnit and t.perUnitMode~="unaffected" and
    t.combineMode~="showLowestSpellId" and t.combineMode~="showHighestSpellId"
  result.timedCandidates = {includeSpellIDs=ids,maxDuration=math.huge}
  result.width,result.height = D.Dimensions(data)
  local growth, spacing = D.FlowGrowth(data)
  local direction = growth or (data.blizzardAuraDisplay and data.blizzardAuraDisplay.growth) or "RIGHT"
  result.centered = direction=="CENTER_HORIZONTAL" or direction=="CENTER_VERTICAL"
  local dir = directions[D.VisibleGrowth(direction)] or directions.RIGHT
  result.corner,result.far,result.dx,result.dy = unpack(dir)
  result.spacing = spacing or (data.blizzardAuraDisplay and data.blizzardAuraDisplay.spacing) or 6
  result.step = math.max(1,(result.dx == 0 and result.height or result.width) + result.spacing)
  result.margin = math.max(result.width,result.height) * 2+64
  result.origin = result.origin or Layer(result.root)
  if result.centered then
    result.shadowStart=result.shadowStart or Layer(result.root)
    result.shadowEdge=result.shadowEdge or Layer(result.root)
    result.half=D.FlowHalf(region,result.step)
    if not growth then
      Point(result.shadowStart,"TOPLEFT",D.ContentAnchor(region),result.dx~=0 and "TOP" or "LEFT",0,0)
      local gap=D.FlowHalf(region,result.spacing)
      Point(result.origin,"TOPLEFT",result.shadowEdge,"TOPLEFT",result.dx*gap,result.dy*gap)
    else
      Point(result.origin,"TOPLEFT",D.ContentAnchor(region),result.corner,0,0)
    end
  else
    Point(result.origin,"TOPLEFT",D.ContentAnchor(region),result.corner,0,0)
  end
  Point(result.edge,"TOPLEFT",result.origin,"TOPLEFT",0,0)
  result.countFields = {}
  result.rosterFields,result.rosterDemand = nil,nil
  for i,sub in ipairs(data.subRegions or {}) do
    if sub.type=="subtext" and sub.text_visible~=false then
      result.countFields[i] = D.GroupCountToken(sub.text_text, data)
      local token=D.GroupRosterTextToken and D.GroupRosterTextToken(sub.text_text,data)
      if token then
        local kind
        if token=="%unit" or token=="%unitName" then kind="name"
        elseif token=="%role" or token=="%roleIcon" then kind="role"
        elseif token=="%raidMark" then kind="mark"
        else kind="size" end
        result.rosterFields=result.rosterFields or {}
        result.rosterDemand=result.rosterDemand or {}
        local format,prefix
        if kind=="name" then
          format,prefix=D.GroupRosterNameFormat(sub)
          if token=="%unit" and format~="Unit" then
            kind=format=="string" and (sub[prefix.."_abbreviate"] or sub[prefix.."_pad"]) and "slotText" or "slot"
          elseif format=="Unit" and sub[prefix.."_color"]=="class" then
            result.rosterDemand.class=true
          end
        end
        local field={token=token,kind=kind,format=format,prefix=prefix}
        if kind=="name" and format=="Unit" then
          field.partKey, field.realmKey = prefix.."_name_part", prefix.."_realm_name"
          field.colorKey, field.padKey, field.abbreviateKey = prefix.."_color", prefix.."_pad", prefix.."_abbreviate"
        end
        result.rosterFields[i]=field
        result.rosterDemand[kind]=true
      end
    end
  end
  result.nameScratch=result.rosterDemand and result.rosterDemand.name and {} or nil
  result.hasCountText = next(result.countFields)~=nil
  result.needFacts = t.useGroup_count or t.useMatch_count or t.useMatchPerUnit_count or result.sortByID or result.hasCountText or result.timePreference
  result.sharedStyle = nil
  result.memberCandidate = not result.needFacts and not result.perUnit and result.dx==-1
    and t.unit=="group" and t.debuffType=="HELPFUL" and D.FlowGroup(data)~=nil
  result.generation = result.generation+1
  return true
end

function D.HideGroupClones(region)
  local result = region.faGroupClones
  if not result then return true end
  Readers.Release(result)
  result.shown, result.units, result.facts = false, nil, nil
  result.root:Hide()
  if result.origin then Point(result.edge,"TOPLEFT",result.origin,"TOPLEFT",0,0) end
  if result.shadowStart then Point(result.shadowEdge,"TOPLEFT",result.shadowStart,"TOPLEFT",0,0) end
  if D.GroupCloneFacts then D.GroupCloneFacts(region,nil) end
  local ok = true
  for _,entry in pairs(result.entries) do if not pcall(Park,entry) then ok=false end end
  return ok
end

function D.RefreshGroupClones(region, data, units, shown, info, force, worldReads, ids)
  local result = region.faGroupClones
  if not result or result.data~=data then D.ConfigureGroupClones(region,data); result=region.faGroupClones end
  if result.memberCandidate or result.shared or result.waitingOn then
    local served=Readers.Refresh(result,units,shown,info,force,worldReads,ids)
    if served~=false then return served end
  end
  return Readers.Ordinary(region,data,units,shown,info,force,worldReads,ids)
end

function Readers.Ordinary(region,data,units,shown,info,force,worldReads,ids)
  local result=region.faGroupClones
  result.root:Show()
  Alpha(result.root,0)
  result.memberPending=nil
  result.shown, result.complete = shown, info and info.complete==true
  local maxUnitCount = result.complete and #units or nil
  local newSize = result.maxUnitCount ~= maxUnitCount
  result.maxUnitCount = maxUnitCount
  if newSize and result.soloSample then PaintRosterText(result,result.soloSample) end
  result.visit = (result.visit or 0)+1
  for _,unit in ipairs(units) do
    local entry,primed = Prepare(result,unit)
    local replace = force==true or type(force)=="table" and force[unit]
    if primed then
      if worldReads then worldReads.generation=worldReads.generation+1 end
    elseif result.rosterDemand then
      local restyled=entry.labelPending or entry.labelGeneration~=result.generation
      if not entry.active or replace or restyled then
        entry.labelGeneration=result.generation
        local reads
        if worldReads and not worldReads.worldPass.interrupted then
          local guid = ids[unit]
          if guid and guid ~= "" and not restyled and not entry.active and entry.host.faPending == nil then
            local identity = worldReads.members[unit]
            if not identity then identity = {}; worldReads.members[unit] = identity end
            if identity.guid ~= guid then identity.guid, identity.generation = guid, nil end
            reads = worldReads
          else
            worldReads.generation = worldReads.generation + 1
          end
        end
        RefreshEntryLabels(result,entry,nil,restyled or newSize and result.rosterDemand.size,reads)
      elseif newSize and result.rosterDemand.size then RefreshEntryLabels(result,entry,"size",true) end
    end
    entry.active, entry.visit = true,result.visit
    if result.converted and entry.host.faPending~=nil then entry.host:SetEnabled(true)
    else Bind(entry.host,true,replace) end
  end
  for _,entry in pairs(result.entries) do if entry.active and entry.visit~=result.visit then Park(entry) end end
  result.units=units
  if not (shown and result.complete and result.needFacts) then
    D.GroupCloneFacts(region,nil)
    result.facts = nil
  else
    D.GroupCloneFacts(region,data,units,Repaint)
  end
  Repaint(region,result.facts)
  Alpha(result.root,shown and 1 or 0)
  if shown and result.memberCandidate then Readers.Request(result) end
  return true
end

function D.CountGroupClones(region)
  local result=region.faGroupClones
  local allocated,enabled=0,0
  if result then
    local shared=result.shared
    if shared then
      for i=1,result.selector do
        if shared.rows[i] then
          if i==result.selector then
            for _,b in pairs(shared.buckets) do
              allocated=allocated+1
              if b.host.faEnabled then enabled=enabled+1 end
            end
          end
          break
        end
      end
    end
    for _,entry in pairs(result.ordinaryEntries or result.entries) do
      if entry.host then allocated=allocated+1; if entry.host.faEnabled then enabled=enabled+1 end end
      if entry.erase then allocated=allocated+1; if entry.erase.faEnabled then enabled=enabled+1 end end
      if entry.zeroErase then allocated=allocated+1; if entry.zeroErase.faEnabled then enabled=enabled+1 end end
      if entry.measure then allocated=allocated+1; if entry.measure.faEnabled then enabled=enabled+1 end end
    end
  end
  return allocated,enabled
end
