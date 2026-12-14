-- Copyright (C) 2026 ForeverAuras. Licensed under the GNU GPL v2.
-- Each unit owns a native list. Counting and visual layout use independent
-- inputs: the positions below never read the list dimensions or assignments.
if not WeakAuras.IsLibsOK() then return end
local _, Private = ...
local D = Private.BlizzardAuraDisplay
local CreateFrame = Private.TimedAPI("Modern group clones")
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

local function RefreshEntryLabels(result, entry, kind, changed, reads)
  local demand, unit = result.rosterDemand, entry.unit
  if not demand then return end
  local identity, role, mark
  if demand.name and (not kind or kind=="name") then
    identity=LabelIdentity(result,unit,demand.class,reads)
  end
  if demand.role and (not kind or kind=="role") then
    local ok, value = pcall(UnitGroupRolesAssigned,unit)
    if ok and not issecretvalue(value) and type(value)=="string" then role=value end
  end
  if demand.mark and (not kind or kind=="mark") then
    local ok, value = pcall(GetRaidTargetIndex,unit)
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
  if not changed then return end
  -- Setting text can run a hook. Subsequent labels get fresh public data.
  if reads then reads.generation=reads.generation+1 end
  for _,native in ipairs(entry.buttons) do PaintRosterText(result,native,entry) end
  if entry.sample then PaintRosterText(result,entry.sample,entry) end
  if entry.zeroSample then PaintRosterText(result,entry.zeroSample,result.perUnit and entry or nil) end
end

function D.RefreshGroupCloneLabels(region,unit,kind,reads)
  local result=region.faGroupClones
  if not result or not result.units or not result.rosterDemand or kind and not result.rosterDemand[kind] then return end
  if unit then
    local entry=result.entries[unit]
    if entry and entry.active then RefreshEntryLabels(result,entry,kind,nil,reads) end
  else
    for _,token in ipairs(result.units) do RefreshEntryLabels(result,result.entries[token],kind,nil,reads) end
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
  if not entry.group then
    host:AddAuraGroup("Matches", result.filter, {
      maxFrameCount=cap, layout=layout, candidateFilters=result.candidates,
      sortMethod=result.sortMethod, sortDirection=result.sortDirection,
      initializeFrame=function(button)
        local native = D.BuildNativeButton(host,button,false,nil,true)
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
  return entry
end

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
  result.generation = result.generation+1
  return true
end

function D.HideGroupClones(region)
  local result = region.faGroupClones
  if not result then return true end
  result.shown, result.units, result.facts = false, nil, nil
  result.root:Hide()
  if result.origin then Point(result.edge,"TOPLEFT",result.origin,"TOPLEFT",0,0) end
  if result.shadowStart then Point(result.shadowEdge,"TOPLEFT",result.shadowStart,"TOPLEFT",0,0) end
  if D.GroupCloneFacts then D.GroupCloneFacts(region,nil) end
  local ok = true
  for _,entry in pairs(result.entries) do if not pcall(Park,entry) then ok=false end end
  return ok
end

function D.RefreshGroupClones(region, data, units, shown, info, force)
  local result = region.faGroupClones
  if not result or result.data~=data then D.ConfigureGroupClones(region,data); result=region.faGroupClones end
  result.root:Show()
  Alpha(result.root,0)
  result.shown, result.complete = shown, info and info.complete==true
  local maxUnitCount = result.complete and #units or nil
  local newSize = result.maxUnitCount ~= maxUnitCount
  result.maxUnitCount = maxUnitCount
  if newSize and result.soloSample then PaintRosterText(result,result.soloSample) end
  result.visit = (result.visit or 0)+1
  for _,unit in ipairs(units) do
    local entry = Prepare(result,unit)
    local replace = force==true or type(force)=="table" and force[unit]
    if result.rosterDemand then
      local restyled=entry.labelGeneration~=result.generation
      if not entry.active or replace or restyled then
        entry.labelGeneration=result.generation
        RefreshEntryLabels(result,entry,nil,restyled or newSize and result.rosterDemand.size)
      elseif newSize and result.rosterDemand.size then RefreshEntryLabels(result,entry,"size",true) end
    end
    entry.active, entry.visit = true,result.visit
    Bind(entry.host,true,replace)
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
  return true
end

function D.CountGroupClones(region)
  local result=region.faGroupClones
  local allocated,enabled=0,0
  if result then
    for _,entry in pairs(result.entries) do
      if entry.host then allocated=allocated+1; if entry.host.faEnabled then enabled=enabled+1 end end
      if entry.erase then allocated=allocated+1; if entry.erase.faEnabled then enabled=enabled+1 end end
      if entry.zeroErase then allocated=allocated+1; if entry.zeroErase.faEnabled then enabled=enabled+1 end end
      if entry.measure then allocated=allocated+1; if entry.measure.faEnabled then enabled=enabled+1 end end
    end
  end
  return allocated,enabled
end
