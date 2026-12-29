-- Copyright (C) 2026 ForeverAuras. Licensed under the GNU GPL v2.
-- Readable group facts supplement Blizzard's independently bound aura buttons.
if not WeakAuras.IsLibsOK() then return end
local _, Private = ...
local Display = Private.BlizzardAuraDisplay
local CreateFrame, _, _, C_Timer = Private.TimedAPI("SecretAuraGroupDetails")
local operators = {
  ["=="] = function(a,b) return a == b end, ["~="] = function(a,b) return a ~= b end,
  ["<"] = function(a,b) return a < b end, [">"] = function(a,b) return a > b end,
  ["<="] = function(a,b) return a <= b end, [">="] = function(a,b) return a >= b end,
}

function Display.GroupResultThreshold(value)
  if type(value) ~= "string" and type(value) ~= "number" then return end
  local number, kind = Private.ParseNumber(tostring(value):match("^%s*(.-)%s*$"))
  if number and number == number and math.abs(number) < math.huge then return number, kind ~= "whole" end
end

-- Legacy uses >0 for an incomplete Unit Count expression and ignores an
-- incomplete Match Count expression (uncombined clones default to >=1).
local function UnitRule(t)
  if not t.useGroup_count then return end
  local number, relative = Display.GroupResultThreshold(t.group_count)
  if number and operators[t.group_countOperator] then return t.group_countOperator, number, relative end
  return ">", 0, false
end

local function MatchRule(t)
  local n = tonumber(t.match_count)
  if t.useMatch_count and n and operators[t.match_countOperator] then return t.match_countOperator, n end
  if t.showClones and not t.combinePerUnit then return ">=", 1 end
end

local function PerUnitPasses(t, count)
  if not (t.showClones and t.combinePerUnit and t.perUnitMode ~= "unaffected" and t.useMatchPerUnit_count) then return true end
  local compare, n = operators[t.matchPerUnit_countOperator], tonumber(t.matchPerUnit_count)
  return not compare or not n or compare(count, n)
end

function Display.GroupCountsPass(t, holders, matches, total)
  local op, n, relative = UnitRule(t)
  if op and (relative and total == 0 or not operators[op](relative and holders/total or holders, n)) then return false end
  op, n = MatchRule(t)
  return not op or operators[op](matches, n)
end

function Display.GroupResultZeroAllowed(t, total)
  return Display.GroupCountsPass(t, 0, 0, total or 1)
end

local function Disposition(op, n, first, last)
  if not op then return true end
  local compare = operators[op]
  local a, b = compare(first,n), compare(last,n)
  if a ~= b then return nil end
  if (op == "==" or op == "~=") and first < n and n < last then return nil end
  return a
end

-- Returns only what can be established for every nonzero native assignment.
-- More than one aura can match on one unit, so matches have no roster bound.
function Display.GroupPositiveDisposition(t, total, complete)
  local op, n, relative = UnitRule(t)
  local max = complete and total or 40
  if not complete and t.useIncludePets and t.includePets ~= "PetsOnly" then max = 80 end
  if max == 0 then return false end
  local units = Disposition(op,n,relative and 1/max or 1,relative and 1 or max)
  op, n = MatchRule(t)
  local matches = Disposition(op,n,1,math.huge)
  if units == false or matches == false then return false end
  if units == true and matches == true then return true end
end

-- Match/Unit Count have fallback expressions in the original trigger.
function Display.GroupResultCountProblem() return nil end

local function CanEnumerate(ids)
  if not (C_Secrets and C_Secrets.ShouldAurasBeSecret and C_Secrets.ShouldSpellAuraBeSecret
    and C_UnitAuras and C_UnitAuras.GetAuraDataByIndex and next(ids)) then return false end
  local blocked = C_Secrets.ShouldAurasBeSecret()
  if issecretvalue(blocked) or blocked ~= false then return false end
  for id in pairs(ids) do
    local hidden = C_Secrets.ShouldSpellAuraBeSecret(id)
    if issecretvalue(hidden) or hidden ~= false then return false end
  end
  return true
end

local function Accessible(t)
  return not issecretvalue(t) and (not canaccesstable or canaccesstable(t))
end

-- The four Legacy preferences compare the expiration timestamp or spell ID.
-- Zero is the recorded expiration timestamp for an untimed normal aura.
local function Better(mode, current, candidate)
  if not current then return true end
  if mode == "showHighestSpellId" then return candidate.spellId > current.spellId end
  if mode == "showLowestSpellId" then return candidate.spellId < current.spellId end
  if not current.expirationTime or not candidate.expirationTime then return false end
  if mode == "showHighest" then return candidate.expirationTime > current.expirationTime end
  return candidate.expirationTime < current.expirationTime
end

local function ReadUnit(frame, unit, member, now)
  member.count, member.nextExpiry, member.winner, member.uncertain = 0, nil, nil, false
  member.visit = (member.visit or 0) + 1
  local index = 1
  while true do
    local aura = C_UnitAuras.GetAuraDataByIndex(unit,index,frame.filter)
    if issecretvalue(aura) then return false end
    if not aura then break end
    if not Accessible(aura) or issecretvalue(aura.spellId) or not aura.spellId then return false end
    if frame.ids[aura.spellId] then
      local expires, duration, rate = aura.expirationTime,aura.duration,aura.timeMod
      local known = not hasanysecretvalues(expires,duration,rate) and type(expires)=="number" and type(duration)=="number"
      if not known or expires == 0 or expires > now then
        local id = aura.auraInstanceID
        if issecretvalue(id) or not id then return false end
        local item = member.matches[id]
        if not item then item={}; member.matches[id]=item end
        item.visit, item.unit, item.auraInstanceID, item.spellId = member.visit,unit,id,aura.spellId
        item.icon = not issecretvalue(aura.icon) and aura.icon or nil
        item.name = not issecretvalue(aura.name) and aura.name or nil
        item.stacks = not issecretvalue(aura.applications) and aura.applications or nil
        item.expirationTime = known and expires or nil
        item.expires = known and expires > 0 and duration > 0 and expires or nil
        item.duration = known and duration or nil
        item.modRate = known and (rate or 1) or nil
        member.count = member.count + 1
        if not known and frame.sortTime then member.uncertain=true end
        if Better(frame.preference,member.winner,item) then member.winner=item end
        if item.expires and (not member.nextExpiry or item.expires < member.nextExpiry) then member.nextExpiry=item.expires end
      end
    end
    index = index+1
  end
  local winner = not member.uncertain and member.winner or nil
  member.spellId, member.expires, member.duration = winner and winner.spellId, winner and winner.expires, winner and winner.duration
  member.stacks, member.icon = winner and winner.stacks, winner and winner.icon
  member.qualifies = PerUnitPasses(frame.trigger,member.count)
  return true
end

local function UpdateUnit(frame, unit, now)
  local member=frame.members[unit]
  local ok, known = pcall(ReadUnit,frame,unit,member,now)
  member.known = ok and known
  -- An incomplete read can still have seen fresh instance IDs. Retire the
  -- previous visit's entries even when the next aura was unreadable.
  for id, item in pairs(member.matches) do
    if item.visit ~= member.visit then member.matches[id] = nil end
  end
end

local function CouldChange(frame, member, info)
  if not member.known or not Accessible(info) or not info then return true end
  if issecretvalue(info.isFullUpdate) or info.isFullUpdate then return true end
  local adds, removes, edits = info.addedAuras,info.removedAuraInstanceIDs,info.updatedAuraInstanceIDs
  if hasanysecretvalues(adds,removes,edits) or edits and (not Accessible(edits) or next(edits)) then return true end
  if adds then
    if not Accessible(adds) then return true end
    for _,a in ipairs(adds) do
      if not Accessible(a) or issecretvalue(a.spellId) or not a.spellId or frame.ids[a.spellId] then return true end
    end
  end
  if removes then
    if not Accessible(removes) then return true end
    for _,id in ipairs(removes) do if issecretvalue(id) or member.matches[id] then return true end end
  end
  return false
end

local function ScheduleExpiry(frame, expires)
  if frame.nextExpiry == expires then return end
  if frame.expiryTimer then
    frame.expiryTimer:Cancel()
    frame.expiryTimer=nil
  end
  frame.nextExpiry=expires
  if expires then
    frame.expiryTimer=C_Timer.NewTimer(math.max(0,expires-GetTime()),frame.checkExpiry)
  end
end

local function Unknown(frame)
  ScheduleExpiry(frame,nil)
  frame.callback(frame.region,nil)
end

local UpdateFacts
local function Expire(frame)
  local expires=frame.nextExpiry
  frame.expiryTimer,frame.nextExpiry=nil,nil
  if not expires then return end
  local now=GetTime()
  if now < expires then ScheduleExpiry(frame,expires); return end
  local ok, allowed=pcall(CanEnumerate,frame.ids)
  if not ok or not allowed then
    frame.readable=false
    frame:UnregisterEvent("UNIT_AURA")
    Unknown(frame)
    return
  end
  for unit,member in pairs(frame.members) do
    if member.nextExpiry and member.nextExpiry <= now then UpdateUnit(frame,unit,now) end
  end
  UpdateFacts(frame)
end

UpdateFacts = function(frame)
  local facts=frame.facts
  facts.holders,facts.matches,facts.winner,facts.total = 0,0,nil,#frame.units
  frame.incomplete=false
  local nextExpiry
  local uncertain=false
  for _,unit in ipairs(frame.units) do
    local member=frame.members[unit]
    if not member.known then frame.incomplete=true; Unknown(frame); return end
    if member.nextExpiry and (not nextExpiry or member.nextExpiry < nextExpiry) then nextExpiry=member.nextExpiry end
    if member.qualifies and member.count > 0 then
      facts.holders,facts.matches=facts.holders+1,facts.matches+member.count
      uncertain=uncertain or member.uncertain
      if Better(frame.preference,facts.winner,member.winner) then facts.winner=member.winner end
    end
  end
  if uncertain then facts.winner=nil end
  frame.callback(frame.region,facts)
  ScheduleExpiry(frame,nextExpiry)
end

local function RefreshAll(frame, force)
  local ok, allowed=pcall(CanEnumerate,frame.ids)
  local readable=ok and allowed==true
  if not force and frame.readable==readable and not (readable and frame.incomplete) then return end
  frame.readable=readable
  if not readable then frame:UnregisterEvent("UNIT_AURA"); Unknown(frame); return end
  local now=GetTime()
  for unit in pairs(frame.members) do UpdateUnit(frame,unit,now) end
  frame:RegisterEvent("UNIT_AURA")
  UpdateFacts(frame)
end

local function OnEvent(frame,event,unit,info)
  if event ~= "UNIT_AURA" then RefreshAll(frame); return end
  if issecretvalue(unit) then return end
  if unit=="player" and frame.playerSlot then unit=frame.playerSlot end
  local member=frame.members[unit]
  if not member then return end
  -- The restriction event normally arrives first. Do not attempt a public
  -- enumeration in the intervening interval if the general policy changed.
  local ok,blocked=pcall(C_Secrets.ShouldAurasBeSecret)
  if not ok or issecretvalue(blocked) or blocked~=false then RefreshAll(frame); return end
  local ok,changed=pcall(CouldChange,frame,member,info)
  if ok and not changed then return end
  UpdateUnit(frame,unit,GetTime())
  UpdateFacts(frame)
end

local function Watch(region, key, data, units, onChange)
  local frame=region[key]
  if not data then
    if frame and frame.data then
      frame:UnregisterAllEvents()
      Unknown(frame)
      frame:Hide()
      frame.data,frame.units,frame.ids,frame.trigger,frame.playerSlot,frame.callback=nil,nil,nil,nil,nil,nil
      wipe(frame.members)
      frame.facts.winner=nil
    end
    return
  end
  if frame and frame.data==data and frame.units==units and frame.callback==onChange then return end
  if not frame then
    frame=CreateFrame("Frame",nil,region)
    frame:EnableMouse(false)
    frame.members={}
    frame.facts={members=frame.members}
    frame.region=region
    frame.checkExpiry=function() Expire(frame) end
    frame:SetScript("OnEvent",OnEvent)
    region[key]=frame
  end
  local t=Display.GetTrigger(data)
  frame.data,frame.units,frame.trigger,frame.filter=data,units,t,Display.FilterString(t)
  frame.ids=Display.RawCandidateFilters(data).includeSpellIDs or {}
  frame.preference=t.combineMode or "showLowest"
  frame.sortTime=frame.preference~="showLowestSpellId" and frame.preference~="showHighestSpellId"
  frame.callback=onChange
  wipe(frame.members)
  for _,unit in ipairs(units) do frame.members[unit]={matches={}} end
  frame.playerSlot=nil
  if not frame.members.player and UnitInRaid then
    local ok,index=pcall(UnitInRaid,"player")
    if ok and not issecretvalue(index) and type(index)=="number" and frame.members["raid"..index] then frame.playerSlot="raid"..index end
  end
  frame:Show()
  frame:RegisterEvent("ADDON_RESTRICTION_STATE_CHANGED")
  frame:RegisterEvent("PLAYER_REGEN_DISABLED")
  frame:RegisterEvent("PLAYER_REGEN_ENABLED")
  RefreshAll(frame,true)
end

function Display.GroupCloneFacts(region,data,units,onChange)
  Watch(region,"faGroupCloneFacts",data,units,onChange)
end

local clocks={}
local clockTicker
local function UpdateTime(d,now)
  local value=Display.GroupResultTimeText((d.expires-now)/d.rate,d.timeStyle)
  if value==d.lastTimeText then return end
  d.timeText:SetText(value)
  d.lastTimeText=value
end

local function TickText()
  local now=GetTime()
  for d in pairs(clocks) do
    -- One that raises an error stops counting. It would do so ten times a second
    -- and keep the ones after it from counting.
    if not xpcall(UpdateTime,geterrorhandler(),d,now) then clocks[d]=nil end
  end
end

-- The native swipe runs on its own. Only a selected, readable %p label
-- shares the text clock, at the same tenth-second precision as before.
local function ShowClock(d,active)
  if active then
    if not clocks[d] then
      clocks[d]=true
      if not clockTicker then clockTicker=C_Timer.NewTicker(0.1,TickText) end
    end
    UpdateTime(d,GetTime())
  else
    d.lastTimeText=nil
    if not clocks[d] then return end
    clocks[d]=nil
    if not next(clocks) then clockTicker:Cancel(); clockTicker=nil end
  end
end

local textFields={
  ["%matchCount"]="countText", ["%matchCountPerUnit"]="perUnitText",
  ["%unitCount"]="unitText", ["%s"]="stackText", ["%p"]="timeText",
}

local function Render(region,facts)
  local result,d=region.faGroupResult,region.faGroupPublicDetails
  if not d then return end
  d.lastHolders=facts and facts.holders
  local pass=facts and Display.GroupCountsPass(d.trigger,facts.holders,facts.matches,facts.total)
  if pass and result.needsPreferredIcon then
    local winner=facts.winner
    local icon=winner and (winner.icon or C_Spell.GetSpellTexture(winner.spellId))
    pass=not issecretvalue(icon) and icon~=nil
    if pass then Display.SetGroupResultIcon(region,icon) end
  end
  if result.needsCount then Display.SetGroupResultPositive(region,pass == true and facts.matches > 0) end
  if not facts or not pass or facts.matches==0 then
    ShowClock(d,false)
    d:Hide()
    d.swipe:Clear()
    d.expires,d.duration,d.rate=nil,nil,nil
    for _,field in pairs(textFields) do
      if d[field] then d[field]:SetText("") end
    end
    return
  end
  d:Show()
  if d.wantCount then d.countText:SetText(facts.matches) end
  if d.wantPerUnit then d.perUnitText:SetText(facts.matches) end
  if d.wantUnits then d.unitText:SetText(facts.holders) end
  local winner=facts.winner
  if d.wantStacks then d.stackText:SetText(winner and winner.stacks and winner.stacks>1 and winner.stacks or "") end
  if winner and winner.expires and winner.modRate and winner.modRate>0 then
    if d.expires~=winner.expires or d.duration~=winner.duration or d.rate~=winner.modRate then
      if d.swipeEnabled then d.swipe:SetCooldown(winner.expires-winner.duration,winner.duration,winner.modRate) end
      d.expires,d.duration,d.rate=winner.expires,winner.duration,winner.modRate
    end
    ShowClock(d,d.timeStyle)
  else
    ShowClock(d,false)
    d.expires=nil
    d.swipe:Clear()
    if d.timeStyle then d.timeText:SetText("") end
  end
end

local function PrepareDetails(region, layer)
  local d=region.faGroupPublicDetails
  if not d then
    d=CreateFrame("Frame",nil,layer)
    region.faGroupPublicDetails=d
  end
  if d.widgetsReady then return d end
  -- Keep partially created frames so a refused operation can be retried.
  d:EnableMouse(false)
  d:SetAllPoints(layer)
  d.swipe=d.swipe or CreateFrame("Cooldown",nil,d,"CooldownFrameTemplate")
  d.swipe:SetAllPoints(d)
  d.swipe:SetHideCountdownNumbers(true)
  d.swipe:EnableMouse(false)
  -- Count text still belongs on an untimed buff or when the swipe is hidden.
  d.labels=d.labels or CreateFrame("Frame",nil,d)
  d.labels:EnableMouse(false)
  d.labels:SetAllPoints(d)
  d.labels:SetFrameLevel(d.swipe:GetFrameLevel()+1)
  d.widgetsReady=true
  return d
end

function Display.GroupResultDetails(region,data,layer,units)
  local d=region.faGroupPublicDetails
  if not data then
    Watch(region,"faGroupDetailsWatcher",nil)
    if d then d:Hide(); d.data,d.units,d.lastHolders=nil,nil,nil end
    return
  end
  if d and d.data==data and d.units==units then return end
  local styles={}
  for _,element in ipairs(data.subRegions or {}) do
    if element.type=="subtext" and element.text_visible~=false and not element.secretAuraDetached then
      local key = Display.GroupCountToken(element.text_text, data) or element.text_text or ""
      styles[key] = element
    end
  end
  if not styles["%matchCount"] and not styles["%matchCountPerUnit"] and not styles["%unitCount"] and not styles["%p"] and not styles["%s"]
    and data.cooldown==false and not region.faGroupResult.needsCount then Display.GroupResultDetails(region,nil); return end
  d=PrepareDetails(region,layer)
  d.trigger=Display.GetTrigger(data)
  d.wantCount,d.wantUnits,d.wantStacks=styles["%matchCount"]~=nil,styles["%unitCount"]~=nil,styles["%s"]~=nil
  d.wantPerUnit=styles["%matchCountPerUnit"]~=nil
  d.timeStyle,d.swipeEnabled=styles["%p"],data.cooldown~=false
  d.swipe:SetDrawSwipe(data.cooldownSwipe~=false)
  d.swipe:SetDrawEdge(data.cooldownEdge==true)
  d.swipe:SetReverse(Private.IconEffectiveReverse(data.inverse==true,false))
  local target={button=layer,inner=layer,outer=layer}
  for token,field in pairs(textFields) do
    local widget,style=d[field],styles[token]
    if style then
      if not widget then
        widget=d.labels:CreateFontString(nil,"OVERLAY","GameFontNormal")
        d[field]=widget
      end
      Display.StyleText(widget,target,Display.TextSettings(style),"text",12,"CENTER",0,0)
      widget:Show()
    elseif widget then
      widget:Hide()
    end
  end
  Watch(region,"faGroupDetailsWatcher",data,units,Render)
  d.data,d.units=data,units
end
