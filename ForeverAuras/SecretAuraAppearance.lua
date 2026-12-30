-- Copyright (C) 2026 ForeverAuras. Part of ForeverAuras, licensed under the GNU GPL v2 (see LICENSE).
-- Shared Display settings rendered by Blizzard's native aura widgets.
if not WeakAuras.IsLibsOK() then return end
local L = WeakAuras.L
local _, Private = ...
-- Frames and hooks from this file are timed by the profiler (see Private.TimedAPI).
local CreateFrame, hooksecurefunc, TimedHookScript, C_Timer = Private.TimedAPI("SecretAuraAppearance")
local Display = Private.BlizzardAuraDisplay
local Media = LibStub("LibSharedMedia-3.0")

local function ArtworkDimensions(native, data)
  if native and native.rowIconWidth then return native.rowIconWidth, native.rowIconHeight end
  return Display.Dimensions(data)
end

-- Match ordinary icon zoom/offset/aspect calculations using the artwork size.
-- No geometry or aura data is read from protected children. The same helper is
-- used by preview, native initialization and supported zoom condition changes.
-- Returns left, right, top, bottom so inline icon markup can reuse the crop.
function Display.IconTexCoords(data, zoom, native)
  zoom = zoom or data.zoom or 0
  if data.regionType ~= "icon" then
    -- Aura bar icons retain their existing crop behavior.
    local crop = math.min(0.45, math.max(0, zoom / 2))
    return crop, 1 - crop, crop, 1 - crop
  end
  local width, height = ArtworkDimensions(native, data)
  local aspect = data.keepAspectRatio and width > 0 and height > 0 and width / height or 1
  local span = 1 - 0.5 * zoom
  local xSpan = span * (aspect < 1 and aspect or 1)
  local ySpan = span * (aspect > 1 and 1 / aspect or 1)
  local x, y = data.texXOffset or 0, data.texYOffset or 0
  return 0.5 - xSpan / 2 - x, 0.5 + xSpan / 2 - x, 0.5 - ySpan / 2 + y, 0.5 + ySpan / 2 + y
end

function Display.StyleIconTexCoords(native, data, zoom, texture)
  local skin = not texture and data.regionType == "icon" and native.masqueCoords
  texture = texture or native.icon
  if not skin then
    texture:SetTexCoord(Display.IconTexCoords(data, zoom, native))
    return
  end
  -- A Masque skin sets its own crop; zoom, aspect and offsets apply on top of
  -- it, as on ordinary Icons.
  local left, right, top, bottom = Display.IconTexCoords(data, zoom, native)
  local xSpan, ySpan, xMid, yMid = right - left, bottom - top, (left + right) / 2, (top + bottom) / 2
  texture:SetTexCoord(
    (skin[1] - 0.5) * xSpan + xMid, (skin[2] - 0.5) * ySpan + yMid,
    (skin[3] - 0.5) * xSpan + xMid, (skin[4] - 0.5) * ySpan + yMid,
    (skin[5] - 0.5) * xSpan + xMid, (skin[6] - 0.5) * ySpan + yMid,
    (skin[7] - 0.5) * xSpan + xMid, (skin[8] - 0.5) * ySpan + yMid)
end

---------------------------------------------------------------------------- masque
-- Masque skins an Icon's shared base frame, which holds the icon and swipe like
-- a button does. It lives inside the Total Duration clip, so the skin's border
-- follows the gate. Buttons join the same Masque group as the display's own
-- Icon region; the skin's swipe colour replaces Swipe Color while it is on.
local MSQ = LibStub("Masque", true)
local masqueMembers = setmetatable({}, {__mode = "k"})

-- Re-reads the skin's crop and applies the display's own on top.
local function ApplyMasqueCrop(native, group)
  local base = native.elementFrames.sharedBase
  if group.db and not group.db.Disabled then
    native.masqueCoords = native.masqueCoords or {}
    local c = native.masqueCoords
    c[1], c[2], c[3], c[4], c[5], c[6], c[7], c[8] = native.icon:GetTexCoord()
    -- A crop that cannot be read is not combined with the display's own.
    for index = 1, 8 do
      if issecretvalue(c[index]) then native.masqueCoords = nil; break end
    end
  else
    -- A disabled group leaves the icon as the display draws it.
    native.masqueCoords = nil
    native.icon:ClearAllPoints(); native.icon:SetAllPoints(base)
  end
  Display.StyleIconTexCoords(native, native.masqueData)
end

-- Masque changes (skin, enable, disable) re-apply the crop once it has reskinned.
local function MasqueChanged(group)
  C_Timer.After(0, function()
    for native in pairs(masqueMembers[group] or {}) do
      -- Like the restyle, a failure leaves the icon as it is.
      if native.masqueGroup == group then pcall(ApplyMasqueCrop, native, group) end
    end
  end)
end

local function ReleaseMasque(native)
  local group = native.masqueGroup
  if not group then return end
  group:RemoveButton(native.elementFrames.sharedBase)
  if masqueMembers[group] then masqueMembers[group][native] = nil end
  native.masqueGroup, native.masqueCoords, native.masqueData = nil, nil, nil
end

local function SkinWithMasque(native, data, base)
  local group = MSQ:Group("ForeverAuras", data.id:lower():gsub(" ", "_"), data.uid)
  if native.masqueGroup ~= group then
    ReleaseMasque(native)
    group:SetName(data.id)
    group:AddButton(base, {Icon = native.icon, Cooldown = native.cooldown}, "WA_Aura", true)
    native.masqueGroup = group
    if not masqueMembers[group] then
      masqueMembers[group] = setmetatable({}, {__mode = "k"})
      group:RegisterCallback(MasqueChanged)
    end
    masqueMembers[group][native] = true
  end
  native.masqueData = data
  -- Use the known artwork size. Blizzard's container can hide frame dimensions.
  local width, height = ArtworkDimensions(native, data)
  if group.SetFrameSize then group:SetFrameSize(width, height, base) end
  group:ReSkin(base)
  ApplyMasqueCrop(native, group)
end

-- Called after an Icon is styled. Only buttons that show an icon are skinned;
-- Remaining Time list buttons, bars and texts keep no skin. A Masque error
-- leaves the button unskinned rather than interrupting the restyle.
function Display.StyleMasque(native, data)
  if not MSQ then return end
  local base = native.elementFrames and native.elementFrames.sharedBase
  -- Whether the icon is drawn comes from the settings: the shown state of a
  -- texture on a Blizzard aura button can be secret and cannot be tested.
  local drawsIcon = data.regionType == "icon" and not native.remainingHidesIcon
  if base and drawsIcon and pcall(SkinWithMasque, native, data, base) then return end
  if base then
    pcall(ReleaseMasque, native)
    native.masqueGroup, native.masqueCoords, native.masqueData = nil, nil, nil
    Display.StyleIconTexCoords(native, data)
  end
end

Display.supportedElements = {subbackground = true, subforeground = true, subtext = true, subborder = true, subglow = true, subtexture = true, subcdmdispel = true, subcdmdispelborder = true}

function Display.IsDetachedElement(data, element)
  return Display.Enabled(data) and element and element.secretAuraDetached == true
    and (element.type == "subtext" or element.type == "subtexture")
end

function Display.IsDetachedProperty(data, property)
  local index = property:match("^sub%.(%d+)%.")
  return index and Display.IsDetachedElement(data, data.subRegions and data.subRegions[tonumber(index)]) or false
end

function Display.CanAddElement(data, kind)
  if kind == "subcdmdispel" or kind == "subcdmdispelborder" then return Display.Enabled(data) or Private.CDMAuraProgress.IsConfigured(data) end
  if not Display.Enabled(data) then return true end
  if not Display.supportedElements[kind] then return false end
  -- Any number of Border elements: each draws its own frame (StyleBorder), so
  -- an outer and an inner border, or two colours, can be stacked.
  return true
end

local function TextDefault(regionType)
  local definition = Private.subRegionTypes.subtext.default
  local result = type(definition) == "function" and definition(regionType) or CopyTable(definition)
  result.type = "subtext"
  return result
end

function Display.MigrateAppearance(data, legacy)
  local settings = data.blizzardAuraDisplay
  if data.regionType == "text" then data.automaticWidth = "Fixed" end
  if settings.sharedDisplay then return end
  if legacy then
    local elements = {{type = "subbackground"}}
    for _, key in ipairs(Display.Elements(legacy)) do
      local element
      if key == "duration" or key == "stack" or key == "label" or key:match("^text%d+$") then
        element = TextDefault(data.regionType)
        element.text_text = key == "duration" and "%p" or key == "stack" and "%s" or legacy[key] or ""
        if key ~= "duration" and key ~= "stack" then element.text_text = element.text_text:gsub("%%", "%%%%") end
        element.text_visible = (key ~= "duration" or legacy.duration ~= false) and (key ~= "stack" or legacy.stacks ~= false) and legacy[key .. "Visible"] ~= false
        local fields = {Font = "text_font", Size = "text_fontSize", Color = "text_color", Outline = "text_fontType", Justify = "text_justify",
          ShadowColor = "text_shadowColor", ShadowX = "text_shadowXOffset", ShadowY = "text_shadowYOffset", SelfPoint = "text_selfPoint",
          Anchor = "anchor_point", X = "anchorXOffset", Y = "anchorYOffset"}
        for suffix, field in pairs(fields) do
          local value = legacy[key .. suffix]
          if value ~= nil then element[field] = type(value) == "table" and CopyTable(value) or value end
        end
        local anchor = key == "stack" and "BOTTOMRIGHT" or key == "label" and "BOTTOM" or "CENTER"
        element.anchor_point = legacy[key .. "Anchor"] or anchor
        element.text_selfPoint = legacy[key .. "SelfPoint"] or anchor
        element.anchorXOffset = legacy[key .. "X"] or (key == "stack" and -3 or 0)
        element.anchorYOffset = legacy[key .. "Y"] or ((key == "stack" or key == "label") and 3 or 0)
        element.text_fontSize = legacy[key .. "Size"] or (key == "stack" and 14 or legacy.fontSize or 18)
        element.text_shadowColor = CopyTable(legacy[key .. "ShadowColor"] or {0, 0, 0, 0})
        if key == "duration" then
          element.text_text_format_p_format = "timed"
          element.text_text_format_p_time_format = legacy.durationFormat == "clock" and 0 or legacy.durationFormat == "seconds" and -2 or -1
          element.text_text_format_p_time_precision = legacy.durationPrecision or 1
          element.text_text_format_p_time_dynamic_threshold = legacy.durationDecimalThreshold or 3
          element.text_text_format_p_time_legacy_floor = legacy.durationRoundUp == false
        end
      elseif key == "glow" then
        element = {type = "subglow", glow = legacy.glow == true, glowType = legacy.glowType == "pulse" and "buttonOverlay" or "Proc",
          glowColor = CopyTable(legacy.glowColor or {1, 0.82, 0, 1}), useGlowColor = legacy.useGlowColor ~= false,
          glowScale = legacy.glowScale or 1, glowDuration = legacy.glowDuration or 1, glowXOffset = legacy.glowX or 0, glowYOffset = legacy.glowY or 0}
      elseif key == "background" then
        element = {type = "subtexture", textureVisible = true, textureTexture = "Interface\\Buttons\\WHITE8X8",
          textureColor = CopyTable(legacy.backgroundColor or {0, 0, 0, 0.5}), textureBlendMode = "BLEND", anchor_mode = "area", anchor_area = "ALL"}
      end
      if element then elements[#elements + 1] = element end
    end
    data.subRegions = elements
    -- ForeverAuras (1.4.7-dev.5): an icon's Inverse now means what it means on every other icon, so
    -- the usual aura swipe (a legacy display's reverse, on unless switched off) is Inverse off. Other
    -- display types keep what they had.
    if data.regionType == "icon" then data.inverse = legacy.reverse == false else data.inverse = legacy.reverse ~= false end
  end
  -- ForeverAuras (1.4.7-dev.7, Astra's review, Inverse 2): an icon that becomes an Aura (Modern)
  -- display keeps the Inverse setting it has. Before dev.5 it was forced on here (the old opposite
  -- reading needed that for the usual swipe) and dev.5 forced it off; either way a choice the player
  -- had made was thrown away. Unset or off now draws the usual aura swipe by itself.
  settings.sharedDisplay = true
end

function Display.Dimensions(data)
  if data.regionType == "text" then
    return math.max(4, data.fixedWidth or 200), math.max(4, data.blizzardAuraDisplay.textHeight or (data.fontSize or 18) * 1.2)
  end
  return math.max(4, data.width or 64), math.max(4, data.height or 64)
end

-- Native bindings each own one text field. Never inspect their resulting text.
local rosterSamples = {
  unit = "party1", unitName = L["Player"], maxUnitCount = "5", role = "HEALER",
  roleIcon = "|A:roleicon-tiny-healer:0:0|a", raidMark = "|TInterface\\TargetingFrame\\UI-RaidTargetingIcon_1:0|t",
}
local sampleMember = {name = L["Player"], surname = L["Surname"], class = "MAGE"}

-- Each native button owns one binding of each kind. Only the game fills the
-- live FontString, including when a pooled button changes to a different aura.
local matchTextBindings = {
  casterName = {set = "SetCasterName", clear = "ClearCasterName"},
  debuffClass = {set = "SetDispelTypeText", clear = "ClearDispelTypeText",
    options = {showWhenHelpful = true, showWhenHarmful = true, customDispelTextMap = Display.dispelTypes}},
}

-- A button keeps its options until it is rebound. Share only immutable
-- combinations so restyling one display cannot change another one's labels.
local casterStyles = {
  [false] = {
    [false] = {useClassColors = false, showRealmName = false},
    [true] = {useClassColors = false, showRealmName = true},
  },
  [true] = {
    [false] = {useClassColors = true, showRealmName = false},
    [true] = {useClassColors = true, showRealmName = true},
  },
}

-- Unit format settings belong to the symbol exactly as inserted by the picker.
-- The renderer supplies an already checked roster snapshot; formatting it uses
-- no aura APIs and never looks up an assigned aura's owner.
function Display.GroupRosterNameFormat(element)
  local symbol = element.text_text:match("^%%{(.+)}$") or element.text_text:sub(2)
  local prefix = "text_text_format_" .. symbol
  local default = symbol:match("unitName$") and "none" or "Unit"
  return element[prefix .. "_format"] or default, prefix
end

local surnameSeparator = Constants and Constants.CharacterNameSeparatorConsts
  and Constants.CharacterNameSeparatorConsts.CHARACTERNAME_SURNAME_SEPARATOR or " "
local memberNameParts = {first = true, last = true, full = true}

local function FormattedRealmName(name, identity, realmMode)
  local realm = identity.realm
  if realmMode == "always" and (not realm or realm == "") and not identity.realmWithheld
      and identity ~= sampleMember and GetNormalizedRealmName then
    local ok, ownRealm = pcall(GetNormalizedRealmName)
    if ok and not issecretvalue(ownRealm) and type(ownRealm) == "string" then realm = ownRealm end
  end
  if realm and realm ~= "" then
    if realmMode == "star" then name = name .. "*"
    elseif realmMode == "always" or realmMode == "differentServer" then name = name .. "-" .. realm end
  end
  return name
end

-- UnitName's second return is a surname on regional-name clients and a realm
-- on other clients. Both roster renderers share the same public identity.
function Display.ReadRosterIdentity(unit, identity, needsClass)
  local ok, name, second = pcall(UnitName, unit)
  if not ok or issecretvalue(name) or type(name) ~= "string" or name == "" then return end
  identity = identity or {}
  identity.name, identity.surname, identity.realm, identity.class = name, nil, nil, nil
  local withheld = issecretvalue(second)
  local regional = RegionalUniqueNamesEnabled and RegionalUniqueNamesEnabled()
  identity.regional, identity.isPet = regional, unit:find("pet", 1, true) ~= nil
  identity.surnameWithheld = regional and withheld
  identity.realmWithheld = not regional and withheld
  if not withheld and type(second) == "string" and second ~= "" then
    if regional then identity.surname = second else identity.realm = second end
  end
  if needsClass and not identity.isPet then
    local classOK, _, class = pcall(UnitClass, unit)
    if classOK and not issecretvalue(class) and type(class) == "string" then identity.class = class end
  end
  return identity
end

-- Regional UnitName returns either a pair or one joined player name.
-- Only pass public strings. Cast text also uses this without a roster table.
function Private.ForeverNamePart(name, surname, part, surnameWithheld)
  if surname then
    if part == "last" then return surname end
    -- If the given name is already complete, avoid adding the surname twice.
    if #name > #surname and name:find(surname, #name - #surname + 1, true) then
      local given = name:sub(1, #name - #surname)
      if given:sub(-#surnameSeparator) == surnameSeparator then
        return part == "first" and given:sub(1, -#surnameSeparator - 1) or name
      elseif given:find("%s$") then
        return part == "first" and given:match("^(.-)%s+$") or name
      end
    end
    return part == "first" and name or name .. surnameSeparator .. surname
  end
  if part == "full" then return name end
  if part == "last" and surnameWithheld then return "" end
  -- The player can arrive with both parts already joined in the first return.
  local from, to = name:find(surnameSeparator, 1, true)
  if not from then from, to = name:find("%s+") end
  if from and from > 1 and to < #name then
    return part == "first" and name:sub(1, from - 1) or name:sub(to + 1)
  end
  return part == "first" and name or ""
end

function Display.GroupRosterUnitName(unit, element, token, identity, format, prefix)
  if not unit then return "" end
  if not format then format, prefix = Display.GroupRosterNameFormat(element) end
  local name
  if token == "%unit" and format ~= "Unit" then
    name = unit
  else
    if not identity or not identity.name then return "" end
    local part = identity.regional and not identity.isPet and element[prefix .. "_name_part"]
    if not memberNameParts[part] then part = nil end
    name = part and Private.ForeverNamePart(identity.name, identity.surname, part, identity.surnameWithheld) or identity.name
    if name == "" then return "" end
    if format == "Unit" then
      name = FormattedRealmName(name, identity, element[prefix .. "_realm_name"])
    elseif not part and (identity.realm and identity.realm ~= "" or identity.surname and identity ~= sampleMember) and GetUnitName then
      -- Preserve the client's ordinary Unit Name label for existing displays.
      local ok, label = pcall(GetUnitName, unit, false)
      if ok and not issecretvalue(label) and type(label) == "string" then name = label end
    end
  end
  if format ~= "Unit" and format ~= "string" then return name end
  if element[prefix .. "_abbreviate"] then
    name = WeakAuras.WA_Utf8Sub(name, element[prefix .. "_abbreviate_max"] or 8)
  end
  if element[prefix .. "_pad"] then
    name = WeakAuras.PadString(name, element[prefix .. "_pad_mode"] or "left", element[prefix .. "_pad_max"] or 8)
  end
  if format == "Unit" and element[prefix .. "_color"] == "class" and identity.class then
    local colors = CUSTOM_CLASS_COLORS or RAID_CLASS_COLORS
    local color = colors and colors[identity.class]
    if color and color.colorStr then name = WrapTextInColorCode(name, color.colorStr) end
  end
  return name
end

-- As with Modern icons, a Dynamic Group positions the child once.
-- The native list owns the individual matches inside that child.
function Display.MemberBarParent(data)
  if data.regionType ~= "aurabar" then return end
  local parent = data.parent and WeakAuras.GetData(data.parent)
  if parent and parent.regionType == "dynamicgroup" then return parent end
end

-- The text picker and validation share this check. Group ordering and
-- sorting affect placement, never whether a member name is available.
local function MemberBarProblem(data, trigger)
  if not trigger or trigger.type ~= "secretAura" or trigger ~= Display.GetSavedTrigger(data) then
    return L["Set Dynamic Information to this trigger."]
  end
  if trigger.unit ~= "party" and trigger.unit ~= "raid" and trigger.unit ~= "group" then
    return L["For member names on bars, choose Smart Group, Party or Raid."]
  end
  if trigger.secretGained or Display.ShowOn(trigger) ~= "showOnActive" then
    return L["For member names on bars, choose Aura(s) Found."]
  end
  if trigger.useGroup_count or trigger.useMatch_count or trigger.useMatchPerUnit_count then
    return L["A saved count filter prevents member names on this bar."]
  end
  if Display.FlowGroup(data) then
    return L["Move this bar out of the Modern Aura Group to show member names."]
  end
  if data.anchorFrameType == "NAMEPLATE" or data.anchorFrameType == "UNITFRAME" then
    return L["Move this bar off the nameplate or unit frame to show member names."]
  end
end

-- A fixed-height window is an optional enhancement for the last bar of
-- a simple vertical list. Other layouts keep the child's own stack, like
-- icons. Check siblings only when setting up a capped window.
function Display.MemberBarCanClip(data, parent, height)
  local order = parent.controlledChildren
  if not order or order[#order] ~= data.id or parent.useAnchorPerUnit
    or (parent.stagger or 0) ~= 0 or (parent.space or 0) < 0
    or (parent.align and parent.align ~= "CENTER")
    or (parent.selfPoint and parent.selfPoint ~= (parent.grow == "UP" and "BOTTOM" or "TOP")) then return false end
  local sort = parent.sort
  if sort and sort ~= "none" and (#order ~= 1 or #data.triggers ~= 1
    or (sort ~= "ascending" and sort ~= "descending" and sort ~= "hybrid")) then return false end
  for _, id in ipairs(order) do
    if id ~= data.id then
      local other = WeakAuras.GetData(id)
      if not other or other.regionType ~= "aurabar" or other.height ~= height then return false end
      if other.conditions then
        for _, condition in ipairs(other.conditions) do
          for _, change in ipairs(condition.changes or {}) do
            if change.property == "height" then return false end
          end
        end
      end
    end
  end
  return true
end

-- A per-member bar or icon already belongs to one roster token. Its recipient label
-- follows that public token while the native button or Missing clip draws it.
function Display.SupportsDebuffRecipientText(data, trigger)
  if data and data.regionType == "aurabar" then return not MemberBarProblem(data, trigger) end
  if not trigger or trigger.type ~= "secretAura" or not data
    or data.regionType ~= "icon" or trigger.debuffType ~= "HARMFUL"
    or (trigger.unit ~= "party" and trigger.unit ~= "raid" and trigger.unit ~= "group")
    or trigger.secretGained
    or trigger.useGroup_count or trigger.useMatch_count or trigger.useMatchPerUnit_count
    or trigger ~= Display.GetSavedTrigger(data) then return false end
  local group = Display.FlowGroup(data)
  if group and (Display.FlowGrid(group) or Display.MergesAcross(group)) then return false end
  if Display.ShowOn(trigger) == "showOnActive" then return not Display.IsSingle(trigger, data) end
  return Display.FrameAnchorType(data) == "UNITFRAME" or Display.ScreenMemberMissing(data, trigger)
end

-- Only opt into the new geometry when a previously unsupported name/token
-- is actually visible. No saved options or ordinary bar defaults change.
function Display.HasMemberBarLabel(data)
  if data.regionType ~= "aurabar" then return end
  for _, sub in ipairs(data.subRegions or {}) do
    if sub.type == "subtext" and sub.text_visible ~= false and not Display.IsDetachedElement(data, sub) then
      local token = Display.GroupRosterTextToken(sub.text_text, data)
      if token == "%unit" or token == "%unitName" then return true end
    end
  end
end

function Display.MemberBarLayout(data)
  if data.regionType ~= "aurabar" or not Display.SupportsDebuffRecipientText(data, Display.GetSavedTrigger(data))
    or not Display.HasMemberBarLabel(data) then return end
  local parent = Display.MemberBarParent(data)
  if parent and (parent.grow == "UP" or parent.grow == "DOWN") then
    local space = parent.space or 0
    if space < 0 then
      local _, height = Display.Dimensions(data)
      space = math.max(space, 1 - height)
    end
    return parent.grow, space, parent
  end
  local settings = data.blizzardAuraDisplay
  local growth = settings and settings.growth
  if growth == "CENTER_VERTICAL" or growth == "CENTER_HORIZONTAL" then growth = nil end
  return growth or "DOWN", settings and settings.spacing or 6
end

function Display.ConfigureDebuffRecipientText(region, data)
  local fields
  local trigger = Display.GetSavedTrigger(data)
  if trigger and (trigger.debuffType == "HARMFUL" or data.regionType == "aurabar") then
    for index, sub in ipairs(data.subRegions or {}) do
      local token = sub.type == "subtext" and sub.text_visible ~= false and not Display.IsDetachedElement(data, sub)
        and Display.GroupRosterTextToken(sub.text_text, data)
      if token == "%unitName" or token == "%unit" then
        if not fields and not Display.SupportsDebuffRecipientText(data, trigger) then break end
        fields = fields or {bar = data.regionType == "aurabar" or nil}
        local format, prefix = Display.GroupRosterNameFormat(sub)
        fields[#fields + 1] = {index = index, element = sub, token = token, format = format, prefix = prefix}
        if token == "%unitName" or format == "Unit" then fields.needsName = true end
        if format == "Unit" and sub[prefix .. "_color"] == "class" then fields.needsClass = true end
      end
    end
  end
  local display = region.blizzardAuraDisplay
  if display.recipientTextFields and not fields then
    for _, instance in ipairs(display.instances) do
      instance.recipientUnit, instance.recipientFormatFields = nil, nil
      instance.recipientRetry, instance.recipientIncomplete = nil, nil
      instance.recipientLabels, instance.recipientIdentity, instance.recipientAhead = nil, nil, nil
      local missing = instance.single and instance.single.missing
      if missing and missing.native then
        missing.native.recipientInstance, missing.native.recipientDisplay = nil, nil
      end
    end
  end
  display.recipientTextFields = fields
  if not fields and Display.recipientNameDisplays then Display.StopDebuffRecipientNames(region) end
  Display.WatchHiddenNames(region, fields)
end

function Display.StopDebuffRecipientNames(region)
  local displays = Display.recipientNameDisplays
  displays[region] = nil
  if not next(displays) then Display.recipientNameDisplays = nil end
end

local function WriteRecipientLabel(native, index, label)
  local field = native.sharedElements and native.sharedElements[index]
  if field and field.recipientText and field.recipientValue ~= label then
    field.recipientText:SetText(label)
    field.recipientValue = label
  end
end

-- The member whose name a list carries: the coming one if it was labelled
-- ahead (LabelAhead), else the one it is bound to.
local function Recipient(instance)
  return instance.recipientAhead or instance.boundUnit or instance.initialRecipient
end

local function RecipientLabel(instance, unit, fields, index)
  -- The two native containers can accept a unit change at different times.
  if not fields or not unit or unit ~= Recipient(instance) then return "" end
  -- A refused slot may be restyled before the normal roster pass reaches it.
  -- Resolve its current settings once, including for a button created on retry.
  if instance.recipientFormatFields ~= fields or instance.recipientUnit ~= unit then
    Display.RefreshDebuffRecipient(instance, fields, nil, instance.recipientAhead)
  end
  return instance.recipientLabels[index] or ""
end

function Display.RefreshMissingRecipient(instance)
  local missing = instance.single and instance.single.missing
  local native = missing and missing.native
  local fields = native and native.recipientDisplay and native.recipientDisplay.recipientTextFields
  if not native or native.recipientInstance ~= instance or not fields then return end
  for _, field in ipairs(fields) do
    WriteRecipientLabel(native, field.index, RecipientLabel(instance, missing.boundUnit, fields, field.index))
  end
end

-- ahead: the member this list will be bound to once it is shown, false for
-- nobody (LabelAhead).
function Display.RefreshDebuffRecipient(instance, fields, force, ahead)
  local unit = ahead or nil
  if ahead == nil then unit = instance.boundUnit or instance.initialRecipient end
  instance.recipientAhead = ahead or nil
  local configured = instance.recipientFormatFields == fields
  if configured and instance.recipientUnit == unit and not instance.recipientRetry
    and (not force or not fields.needsName) then return end
  instance.recipientRetry = nil
  local changed = not configured or instance.recipientUnit ~= unit
  local labels = instance.recipientLabels or {}
  if not configured then wipe(labels) end
  instance.recipientLabels, instance.recipientFormatFields, instance.recipientUnit = labels, fields, unit
  local identity
  if unit and fields.needsName then
    identity = Display.ReadRosterIdentity(unit, instance.recipientIdentity, fields.needsClass)
    if identity then
      instance.recipientIdentity = identity
    end
  end
  if fields.bar then
    instance.recipientIncomplete = fields.needsName and (not identity or identity.realmWithheld
      or identity.surnameWithheld or fields.needsClass and not identity.class) or nil
  end
  for _, field in ipairs(fields) do
    local label = Display.GroupRosterUnitName(unit, field.element, field.token, identity, field.format, field.prefix)
    if labels[field.index] ~= label then
      changed = true
      labels[field.index] = label
      for _, native in ipairs(instance.buttons) do
        if fields.bar then
          -- A forbidden text must not interrupt the remaining members. Keep
          -- the failed field dirty for the existing restriction-end pass.
          if not pcall(WriteRecipientLabel, native, field.index, label) then
            labels[field.index] = nil
            Display.MuteMemberBar(native.region, instance)
            Display.NoteHiddenNames("GROUP_ROSTER_UPDATE")
            break
          end
        elseif not pcall(WriteRecipientLabel, native, field.index, label) then
          -- Raising here left everybody after this member without an icon.
          -- An icon on the member's own frame stays: the frame says whose it
          -- is, and the name is written when the restrictions end
          -- (RefreshDebuffRecipientEvent). Anywhere else the name is all that
          -- says so, and the old one is somebody else's: as for a bar.
          labels[field.index] = nil
          if Display.FrameAnchorType(native.region.blizzardAuraDisplay.data) ~= "UNITFRAME" then
            Display.MuteMemberBar(native.region, instance)
            Display.NoteHiddenNames("GROUP_ROSTER_UPDATE")
          end
          break
        end
      end
    end
  end
  if identity then identity.name, identity.surname, identity.class, identity.realm = nil, nil, nil, nil end
  if changed and instance.single then Display.RefreshMissingRecipient(instance) end
end

function Display.RefreshDebuffRecipientEvent(event, unit)
  local targeted = event == "UNIT_NAME_UPDATE" or event == "UNIT_PET"
  if targeted then
    if issecretvalue(unit) or type(unit) ~= "string" or
      (unit ~= "player" and unit ~= "pet" and not unit:match("^raid") and not unit:match("^party")) then return end
    if event == "UNIT_PET" then
      unit = WeakAuras.unitToPetUnit and WeakAuras.unitToPetUnit[unit]
      if not unit then return end
    end
  elseif event ~= "GROUP_ROSTER_UPDATE" and event ~= "PLAYER_ENTERING_WORLD"
    and event ~= "PLAYER_REGEN_ENABLED" and event ~= "ADDON_RESTRICTION_STATE_CHANGED" then return end
  for region in pairs(Display.recipientNameDisplays) do
    local display = region.blizzardAuraDisplay
    if display.active and not display.groupResultOwned and region:IsShown() then
      for _, instance in ipairs(display.instances) do
        -- A combat transition alone does not change public member names.
        -- Retry only withheld or refused bar labels. Actual roster/name events
        -- still invalidate successful labels even if the token stayed put.
        if instance.boundUnit and (not targeted or instance.boundUnit == unit)
          and not instance.recipientRetry
          and (not display.recipientTextFields.bar or instance.recipientIncomplete
            or (event ~= "PLAYER_REGEN_ENABLED" and event ~= "ADDON_RESTRICTION_STATE_CHANGED")) then
          Display.RefreshDebuffRecipient(instance, display.recipientTextFields, true)
        end
      end
    end
  end
end

-- The labels hang from the client's aura buttons, which refuse every write
-- during a fight. A list that is hidden (not loaded, prepared for a boss, or
-- waiting for its other trigger) does no unit work on events and was labelled
-- when it was shown. In a fight that is too late: a member whose name was new
-- there got no row until the fight was over (MuteMemberBar), and after somebody
-- had left the raid that was everybody behind them. Names are public, so hidden
-- lists are labelled soon after the group has changed, while it is allowed.
-- Nothing is bound, shown or enabled here. RefreshUnits does that as before and
-- then finds the right label, so it writes none.
do
  -- One change of the group arrives as several events, and the frames around the
  -- end of a fight have enough to do.
  local DELAY = 0.5
  local groupEvents = {GROUP_ROSTER_UPDATE = true, PLAYER_ROLES_ASSIGNED = true, PLAYER_ENTERING_WORLD = true}
  local lists = setmetatable({}, {__mode = "k"})
  local queue, owed, Wait

  local function Restricted()
    return InCombatLockdown() or (C_Secrets and C_Secrets.ShouldAurasBeSecret())
  end

  local function LabelAhead(region)
    local native = region.blizzardAuraDisplay
    local fields = native and native.recipientTextFields
    -- A list on the screen follows the events itself. One that is being built
    -- is labelled by its build.
    if not fields or native.groupResultOwned or native.applying or (native.active and region:IsShown()) then return end
    local units = Display.UnitSlots(region)
    for index, instance in ipairs(native.instances) do
      local missing = instance.single and instance.single.missing
      -- A Missing look carries the name of its own binding.
      if (units[index] or instance.recipientUnit) and not (missing and missing.active) then
        Display.RefreshDebuffRecipient(instance, fields, true, units[index] or false)
      end
    end
  end

  -- One list per frame.
  local function Next()
    if Restricted() then
      -- The next fight has begun: the rest follows when it is over.
      queue, owed = nil, true
      return
    end
    local region = table.remove(queue)
    if region then xpcall(LabelAhead, geterrorhandler(), region) end
    if queue[1] then C_Timer.After(0, Next); return end
    queue = nil
    -- The group changed again after some lists had been done.
    if owed then Wait() end
  end

  local function Start()
    queue, owed = {}, nil
    for region in pairs(lists) do queue[#queue + 1] = region end
    Next()
  end

  function Wait()
    queue = {}
    C_Timer.After(DELAY, Start)
  end

  function Display.WatchHiddenNames(region, fields)
    lists[region] = fields and true or nil
  end

  function Display.NoteHiddenNames(event, unit)
    if groupEvents[event] then owed = true
    elseif event == "UNIT_NAME_UPDATE" or event == "UNIT_PET" then
      -- Names of nameplates and strangers arrive all the time.
      if issecretvalue(unit) or type(unit) ~= "string" or not (unit:match("^raid") or unit:match("^party") or unit == "player") then return end
      owed = true
    elseif not owed or (event ~= "PLAYER_REGEN_ENABLED" and event ~= "ADDON_RESTRICTION_STATE_CHANGED") then return end
    if queue or not next(lists) or Restricted() then return end
    Wait()
  end
end

function Display.TextKind(value, data)
  if value == "%p" then return "duration" end
  if value == "%s" then return "stack" end
  if value == "%n" then return "name" end
  if value == "%l" then return "label" end
  local count = data and Display.GroupCountToken and Display.GroupCountToken(value, data)
  if count then
    local trigger = Display.GetSavedTrigger(data)
    if Display.GroupMatchControls and Display.GroupMatchControls(data, trigger) then
      return count:sub(2)
    end
  end
  local roster = data and Display.GroupRosterTextToken and (Display.GroupRosterTextToken(value, data)
    or Display.GroupMatchedAuraTextToken and Display.GroupMatchedAuraTextToken(value, data))
  if roster then
    if (roster == "%unitName" or roster == "%unit") and Display.SupportsDebuffRecipientText(data, Display.GetSavedTrigger(data)) then return roster:sub(2) end
    local mode = Display.GroupMatchMode(data, Display.GetSavedTrigger(data))
    if mode == "clones" or mode == "perUnit" or mode == "aggregate" and roster == "%maxUnitCount" then return roster:sub(2) end
  end
  if not (value or ""):gsub("%%%%", ""):find("%%") then return "literal" end
end

function Display.ValidateAppearance(data)
  if data.regionType == "aurabar" and Display.HasMemberBarLabel(data) then
    local reason = MemberBarProblem(data, Display.GetSavedTrigger(data))
    if reason then return reason end
  end
  local used = {}
  local function CheckText(value, visible)
    if visible == false then return end
    local kind = Display.TextKind(value, data)
    if not kind then
      if Display.GroupRosterTextToken and Display.GroupRosterTextToken(value, data)
        or Display.GroupMatchedAuraTextToken and Display.GroupMatchedAuraTextToken(value, data) then
        return Display.UnsupportedGroupCountReason(data, value) or
          L["This text requires a Smart Group, Party or Raid buff icon with Auto-Clone enabled."]
      end
      if Display.GroupCountToken and Display.GroupCountToken(value, data) then
        local reason = Display.UnsupportedGroupCountReason(data, value)
        if reason then return reason end
      end
      return L["You can only use %p, %s, %n, %l or hardcoded text. Put each code in its own text element. Custom text (%c) is not supported."]
    end
    if used[kind] and matchTextBindings[kind] then
      return L["Only one visible text element can use %s."]:format("%"..kind)
    end
    if kind ~= "literal" and used[kind] and not rosterSamples[kind] then return L["Secret auras support one text element for each of %p, %s and %n. Remove the duplicate or turn off Show Text."] end
    used[kind] = true
  end
  if data.regionType == "text" then
    local problem = CheckText(data.displayText)
    if problem then return problem end
  end
  for _, element in ipairs(data.subRegions or {}) do
    if element.type ~= "subborder" and not Display.supportedElements[element.type] then return L["This sub element is not supported by Secret Auras. Use Text, Texture or Glow."] end
    if Display.IsDetachedElement(data, element) then
      if element.type == "subtext" and Display.TextKind(element.text_text) ~= "literal" then
        return L["Detached Text uses hardcoded text. Use other triggers and Conditions to control when it appears."]
      end
    elseif element.type == "subtext" then
      local problem = CheckText(element.text_text, element.text_visible)
      if problem then return problem end
    elseif element.type == "subglow" and element.glow and not ({Proc = true, buttonOverlay = true, Pixel = true, ACShine = true})[element.glowType or "Proc"] then
      return L["Choose Action Button Glow, Pixel Glow, Autocast Shine or Proc Glow."]
    end
  end
end

local function TextSettings(element)
  return {textFont = element.text_font, textSize = element.text_fontSize, textColor = element.text_color, textOutline = element.text_fontType,
    textJustify = element.text_justify, textShadowColor = element.text_shadowColor, textShadowX = element.text_shadowXOffset,
    textShadowY = element.text_shadowYOffset, textSelfPoint = element.text_selfPoint, textAnchor = element.anchor_point,
    textX = element.text_anchorXOffset or element.anchorXOffset, textY = element.text_anchorYOffset or element.anchorYOffset}
end

-- window (optional) is the trigger's Remaining Time filter; it hides the
-- countdown outside that time range through the same native colour curve.
local function BindText(button, text, value, config, prefix, data, baseColor, property, window, preview, kind)
  kind = kind or Display.TextKind(value, data)
  -- The trigger's Remaining Time limits every countdown of the display.
  -- Icons only: other display types use the Remaining Time gate.
  if not window and kind == "duration" and data.regionType == "icon" and Display.RemainingWindow then
    local op, x = Display.RemainingWindow(Display.GetTrigger(data))
    if op then window = {op, x} end
  end
  if kind == "duration" then
    local format = config[prefix .. "p_time_format"]
    -- The options window's sample (SecretAuraPreview) formats its countdown
    -- with the element's own Time Format settings, through the same
    -- formatter a %p uses, so the preview shows what the live text shows.
    if button.bindings and Private.format_types and Private.format_types.timed then
      local okF, formatter = pcall(Private.format_types.timed.CreateFormatter, "p", function(key, default)
        local setting = config[prefix .. key]
        if setting == nil then return default end
        return setting
      end, true, data)
      if okF and type(formatter) == "function" then
        local sample = {progressType = "timed"}
        text.faPreviewFormat = function(remaining)
          local okT, result = pcall(formatter, remaining, sample, nil)
          return okT and type(result) == "string" and result or tostring(math.ceil(remaining))
        end
      end
    end
    local options
    if format ~= nil and format ~= -1 then
      options = {textFormatter = Private.GetDurationTextFormatter(config[prefix .. "p_time_legacy_floor"] and 0 or 99,
        config[prefix .. "p_time_dynamic_threshold"] or 3, config[prefix .. "p_time_precision"] or 1, format == -2, format)}
    end
    local color = Display.DurationColorCondition(data, baseColor, property, window)
    local refused
    if color then
      options = options or {}
      options.textColor = color
      -- An older client may expose the enums before accepting the binding option.
      -- Preserve the countdown if it rejects color registration.
      local ok, err = pcall(button.SetDurationText, button, text, options)
      if ok then
        -- Cleared by a live button only: the editor's sample binds too, and
        -- must not clear a live refusal (rc.19 review).
        if window and not preview then Private.AuraWarnings.UpdateWarning(data.uid, "blizzard_aura_countdown", nil) end
        if not preview then Private.AuraWarnings.UpdateWarning(data.uid, "blizzard_aura_text_condition", nil) end
        return
      end
      refused = err
      options.textColor = nil
      -- ForeverAuras 1.2.1 (Astra's editor review): a text whose Remaining Time conditions the client
      -- refused to bind is rebound without them below; that was silent, so a condition looked accepted
      -- and did nothing. Said in the editor, with the client's reason.
      if not window and not preview then
        Private.AuraWarnings.UpdateWarning(data.uid, "blizzard_aura_text_condition", "warning",
          L["Blizzard refused this text's Remaining Time conditions: %s. The text is shown without them."]:format(tostring(refused)))
      end
    end
    -- A time-limited countdown without its curve would show outside the range:
    -- left unbound (empty). A binding the client refused is also reported:
    -- in a build under restrictions it is raised, so the build counts it
    -- (Style runs under pcall there, rc.17 review) instead of a blank
    -- countdown passing as "0 failed"; an ordinary build keeps running with
    -- the blank text and a warning on the aura (rc.18 review). A client
    -- without the curve at all keeps the quiet blank.
    if window then
      text:SetText("")
      if refused and not preview then
        local message = "the client refused the Remaining Time countdown binding: " .. tostring(refused)
        if InCombatLockdown() or C_Secrets.ShouldAurasBeSecret() then error(message) end
        Private.AuraWarnings.UpdateWarning(data.uid, "blizzard_aura_countdown", "warning", L["Blizzard refused the Remaining Time countdown: %s"]:format(tostring(refused)))
      end
      return
    end
    button:SetDurationText(text, options)
  elseif kind == "stack" then
    local formatter = Display.StackTextCondition(data, property)
    if formatter and pcall(button.SetApplicationCount, button, text, {formatter = formatter}) then return end
    button:SetApplicationCount(text)
  elseif kind == "matchCount" or kind == "unitCount" or kind == "matchCountPerUnit" then
    text:SetText(preview and (kind == "matchCount" and "3" or "2") or "")
  elseif rosterSamples[kind] then
    local sample = rosterSamples[kind]
    if preview and (kind == "unit" or kind == "unitName") then
      sampleMember.regional = RegionalUniqueNamesEnabled and RegionalUniqueNamesEnabled()
      sample = Display.GroupRosterUnitName("party1", config, "%" .. kind, sampleMember)
    end
    text:SetText(preview and sample or "")
  elseif kind == "name" then button:SetSpellName(text)
  elseif kind == "label" then
    local list = Display.SpellList(Display.GetTrigger(data))
    text:SetText(list and list.label or "")
  else
    local literal = (value or ""):gsub("%%%%", "%%")
    text:SetText(literal)
  end
end

Display.TextSettings = TextSettings

local function BindMatchedAuraText(native, kind, text, element)
  local button = native.button
  local binding = matchTextBindings[kind]
  -- The game marks Text and Shown secret. This widget will only ever serve a
  -- native match binding; a future ordinary label has its own FontString.
  text:Hide()
  if not native.preview and (not button[binding.set] or not button[binding.clear]) then return end
  native.matchText = native.matchText or {}
  native.matchText[kind] = text
  local options = binding.options
  if kind == "casterName" then
    local _, prefix = Display.GroupRosterNameFormat(element)
    options = casterStyles[element[prefix .. "_caster_color"] == "class"][element[prefix .. "_caster_realm"] == "always"]
    if native.preview then button.faSampleCasterOptions = options end
  end
  if native.preview then
    button.faSampleMatchText = native.matchText
  else
    button[binding.set](button, text, options)
  end
end

local function TextLayout(text, mode, width, wrap)
  text:SetWidth(mode == "Fixed" and (width or 200) or 0)
  text:SetWordWrap(wrap ~= "Elide")
  text:SetNonSpaceWrap(wrap ~= "Elide")
end
Display.TextLayout = TextLayout

-- As in AuraBar.AnchorSubRegion and SubText, point names refer to the
-- track or icon. A bar's automatic text point follows that same edge.
-- The hidden-icon case uses the full-width track instead of a stale icon.
function Display.SetBarPoint(widget, native, data, selfPoint, point, x, y)
  local target = native.bar
  if type(point) ~= "string" then point = "CENTER" end
  if point:sub(1, 5) == "ICON_" then
    if data.icon then target = native.icon end
    point = point:sub(6)
  elseif point:sub(1, 6) == "INNER_" then
    point = point:sub(7)
    if point:find("LEFT", 1, true) then x = x + 2
    elseif point:find("RIGHT", 1, true) then x = x - 2 end
    if point:find("TOP", 1, true) then y = y - 2
    elseif point:find("BOTTOM", 1, true) then y = y + 2 end
  elseif point:sub(1, 6) == "OUTER_" then
    -- Conversion and mixed edits can retain an Icon's outer edge.
    point, target = point:sub(7), native.outer
    if not selfPoint or selfPoint == "AUTO" then selfPoint = Private.inverse_point_types[point] end
  end
  -- Imported points can refer to an unsupported Spark or sub-region.
  local points = Private.point_types or Private.inverse_point_types
  if not points[point] then point = "CENTER" end
  if not selfPoint or selfPoint == "AUTO" then selfPoint = point end
  if not points[selfPoint] then selfPoint = "CENTER" end
  widget:SetPoint(selfPoint, target, point, x, y)
end

-- Converted displays can keep bar-only points, including ICON_LEFT and
-- SPARK. Match the centre fallback used for unknown points in SecretAuraChain.
function Display.SafeElementPoints(selfPoint, point)
  local points = Private.point_types or Private.inverse_point_types
  return points[selfPoint] and selfPoint or "CENTER", points[point] and point or "CENTER"
end

local function SetArtworkPoint(widget, native, data, element, default)
  local point, selfPoint = element.anchor_point or default, element.self_point or default
  local x, y = element.xOffset or 0, element.yOffset or 0
  if data.regionType == "aurabar" then
    return Display.SetBarPoint(widget, native, data, selfPoint, point, x, y)
  end
  local target = Display.Box(native)
  local area = type(point) == "string" and point:sub(1, 6)
  if area == "INNER_" then target = native.inner; point = point:sub(7)
  elseif area == "OUTER_" then target = native.outer; point = point:sub(7) end
  selfPoint, point = Display.SafeElementPoints(selfPoint, point)
  widget:SetPoint(selfPoint, target, point, x, y)
end

local function Area(native, data, name)
  if data.regionType == "aurabar" and name == "bar" then return native.bar, native.barWidth, native.barHeight end
  if data.regionType == "aurabar" and data.icon and name == "icon" then return native.icon, native.iconSize, native.iconSize end
  local width, height = ArtworkDimensions(native, data)
  return Display.Box(native), width, height
end

-- BackdropTemplate installs resize scripts and reads frame geometry. Native aura
-- children instead use fixed texture slices sized from the public Display settings.
-- In a Modern Aura Group every part of the row snaps to whole pixels the same
-- way, so icons and borders line up and stay sharp wherever the row starts.
local defaultBias
function Display.SnapTexture(texture, snap)
  if not defaultBias then
    defaultBias = UIParent:CreateTexture():GetTexelSnappingBias()
  end
  texture:SetSnapToPixelGrid(snap)
  texture:SetTexelSnappingBias(snap and defaultBias or 0)
end

local function StyleBorder(entry, parent, target, width, height, element, snapRow)
  if not entry.borderPiecesReady then
    if not entry.border then
      entry.border = CreateFrame("Frame", nil, parent)
      entry.borderPieces = {}
    end
    -- A refused texture or bias read may leave a partially built frame.
    -- Keep each allocation and complete that same set on the next style.
    for _, name in ipairs({"TOPLEFT", "TOPRIGHT", "BOTTOMLEFT", "BOTTOMRIGHT", "LEFT", "RIGHT", "TOP", "BOTTOM"}) do
      local piece = entry.borderPieces[name]
      if not piece then
        piece = entry.border:CreateTexture(nil, "ARTWORK")
        entry.borderPieces[name] = piece
      end
      if piece.originalSnappingBias == nil then
        piece.originalSnappingBias = piece:GetTexelSnappingBias()
      end
    end
    entry.borderPiecesReady = true
  end
  local frame, pieces = entry.border, entry.borderPieces
  local offset = element.border_offset or 0
  width, height = math.max(1, width + offset * 2), math.max(1, height + offset * 2)
  local size = math.min(math.max(0.1, element.border_size or 2), width / 2, height / 2)
  -- Anchor to native geometry without reading it. Ignoring inherited scale makes
  -- each border unit a physical pixel, including on scaled groups/unit frames.
  local pixelPerfect = element.border_ppscale == true
  frame:SetIgnoreParentScale(pixelPerfect)
  frame:SetScale(pixelPerfect and PixelUtil.GetPixelToUIUnitFactor() or 1)
  -- Rounded in the engine also in a Modern Aura Group: the start frames there
  -- are rounded the same way, so the border meets the icon on whole pixels.
  if frame.SetRoundLayoutToNearestPixel then frame:SetRoundLayoutToNearestPixel(pixelPerfect) end
  frame:ClearAllPoints()
  if pixelPerfect then
    size = math.max(1, math.floor((element.border_size or 2) + 0.5))
    offset = math.floor(offset + 0.5)
    frame:SetPoint("TOPLEFT", target, "TOPLEFT", -offset, offset)
    frame:SetPoint("BOTTOMRIGHT", target, "BOTTOMRIGHT", offset, -offset)
  else
    frame:SetPoint("CENTER", target, "CENTER")
    frame:SetSize(width, height)
  end
  local file = Media:Fetch("border", element.border_edge or "Square Full White")
  for _, texture in pairs(pieces) do
    texture:ClearAllPoints()
    texture:SetTexture(file, "REPEAT", "REPEAT")
    texture:SetVertexColor(unpack(element.border_color or {1, 1, 1, 1}))
    -- Engine-side rounding follows protected anchor movement without Lua geometry reads.
    if snapRow and not pixelPerfect then
      Display.SnapTexture(texture, true)
      if texture.SetRoundLayoutToNearestPixel then texture:SetRoundLayoutToNearestPixel(false) end
    else
      texture:SetSnapToPixelGrid(not pixelPerfect)
      texture:SetTexelSnappingBias(pixelPerfect and 0 or texture.originalSnappingBias or 0)
      if texture.SetRoundLayoutToNearestPixel then texture:SetRoundLayoutToNearestPixel(pixelPerfect) end
    end
  end
  for index, point in ipairs({"TOPLEFT", "TOPRIGHT", "BOTTOMLEFT", "BOTTOMRIGHT"}) do
    local texture = pieces[point]
    texture:SetPoint(point, frame, point)
    texture:SetSize(size, size)
    local left = 0.5078125 + (index - 1) * 0.125
    texture:SetTexCoord(left, left + 0.109375, 0.0625, 0.9375)
  end
  local repeatX = math.max(0, width / size - 2 - 0.0625)
  local repeatY = math.max(0, height / size - 2 - 0.0625)
  for _, side in ipairs({"LEFT", "RIGHT"}) do
    local texture = pieces[side]
    texture:SetWidth(size)
    texture:SetPoint("TOP" .. side, pieces["TOP" .. side], "BOTTOM" .. side)
    texture:SetPoint("BOTTOM" .. side, pieces["BOTTOM" .. side], "TOP" .. side)
    local left = side == "LEFT" and 0.0078125 or 0.1328125
    texture:SetTexCoord(left, left + 0.109375, 0.0625, repeatY)
  end
  for _, side in ipairs({"TOP", "BOTTOM"}) do
    local texture = pieces[side]
    texture:SetHeight(size)
    texture:SetPoint(side .. "LEFT", pieces[side .. "LEFT"], side .. "RIGHT")
    texture:SetPoint(side .. "RIGHT", pieces[side .. "RIGHT"], side .. "LEFT")
    local left = side == "TOP" and 0.2578125 or 0.3828125
    texture:SetTexCoord(left, repeatX, left + 0.109375, repeatX, left, 0.0625, left + 0.109375, 0.0625)
  end
  frame:SetAlpha(element.border_alpha or 1)
  frame:Show()
end
-- Shared with the Remaining Time display (SecretAuraSingle.lua), so its
-- border is drawn exactly as a native button's.
Display.StyleBorderFrame = StyleBorder

local GetElementAtlasInfo = C_Texture and C_Texture.GetAtlasInfo or GetAtlasInfo
function Display.ElementAtlasInfo(asset)
  return type(asset) == "string" and GetElementAtlasInfo and GetElementAtlasInfo(asset)
end

local function SetElementTexture(texture, asset, mirror)
  if Display.ElementAtlasInfo(asset) then
    -- Restore the atlas's own coordinates on every restyle, including after a flip.
    texture:SetAtlas(asset, false, nil, true)
    if mirror then
      local ulX, ulY, llX, llY, urX, urY, lrX, lrY = texture:GetTexCoord()
      texture:SetTexCoord(urX, urY, lrX, lrY, ulX, ulY, llX, llY)
    end
  else
    texture:SetTexture(asset)
    texture:SetTexCoord(mirror and 1 or 0, mirror and 0 or 1, 0, 1)
  end
end

-- The actual CustomAuraButton has intrinsic enter/leave scripts. Only
-- enable motion where that button is also the visible aura's rectangle.
-- No hover scripts, aura identifiers or focus queries enter the addon.
function Display.AuraTooltipSupported(data)
  local trigger = Display.GetSavedTrigger(data)
  if not trigger or trigger.secretGained or Display.ShowOn(trigger) == "showOnMissing" then return false end
  local total = Display.TotalFilter(trigger)
  if total == "=" or total == ">=" or Display.StackFilter(trigger) or Display.RemainingWindow(trigger) then return false end
  -- Opacity is painted on the artwork, not the native button. Never
  -- attach an invisible hover area for zero-alpha display conditions.
  if data.alpha == 0 then return false end
  if data.conditions then
    for _, rule in ipairs(data.conditions) do
      if rule.changes then
        for _, change in ipairs(rule.changes) do
          if change.property == "alpha" and change.value == 0 then return false end
        end
      end
    end
  end
  local mode = Display.GroupMatchMode(data, trigger)
  if mode then
    -- A summary has no single owner. Inverse and count-filtered hosts can
    -- still have assignments when they are being used for measurement only.
    if mode == "aggregate" or Display.GroupPositiveDisposition(trigger, 40, false) ~= true then return false end
    if mode == "perUnit" and (trigger.perUnitMode == "unaffected" or trigger.useMatchPerUnit_count
      or trigger.combineMode == "showLowestSpellId" or trigger.combineMode == "showHighestSpellId") then return false end
  end
  local group = Display.FlowGroup(data)
  if group and Display.FlowGrid(group) and Display.FlowGroupOwned(group)
    and ((tonumber(data.xOffset) or 0) ~= 0 or (tonumber(data.yOffset) or 0) ~= 0) then return false end
  -- A shared row may resume with individual lists after an editor change.
  -- Offer motion only if its ordinary layout can keep the button aligned too.
  if group and Display.FlowGroupOwned(group) and Display.IsSingleUnit(trigger)
    and Display.FlowIndependent(data) and not Display.CanAlignRowTooltip(group, data, trigger) then return false end
  -- The target grid moves the art only. Even after an edit falls
  -- back to ordinary readers, keep the same rule as at login. Test
  -- the layout directly, without rebuilding a plan for every button.
  if not group and data.parent and trigger.unit == "target" and trigger.debuffType == "HARMFUL"
    and data.regionType == "icon" and data.triggers[2] then
    local follow = data.triggers[2].trigger
    local parent = WeakAuras.GetData(data.parent)
    if follow and follow.event == "Unit Characteristics" and follow.unit == "target"
      and parent and parent.parent and parent.regionType == "dynamicgroup"
      and parent.grow == "GRID" and parent.gridType == "LU" then return false end
  end
  return true
end

local function SetAuraMotion(button, enabled)
  -- BuildNativeButton starts with mouse input disabled. Leave clicks off
  -- even when the mouse is over a cancellable buff.
  if enabled then button:SetMouseClickEnabled(false) end
  button:SetMouseMotionEnabled(enabled)
end

local function UpdateAuraMotion(native, enabled)
  if (native.tooltipMotion == true) == enabled then return true end
  -- The game can refuse a late change. Do not lose the display or
  -- record a successful change if the native button is locked.
  if pcall(SetAuraMotion, native.button, enabled) then
    native.tooltipMotion = enabled or nil
    return true
  end
  -- Use the existing restriction-end repair, never a timer or flag poll.
  local instance = native.instance
  if instance then
    instance.tooltipDirty = true
    Display.SetStatusAlphaPending(instance, true)
  end
end

-- Alpha-only editor parking and unit masking must also release motion.
function Display.MuteAuraTooltips(instance)
  local muted = (instance.statusHidden or instance.previewMuted or instance.retainedMuted) and true or nil
  if instance.tooltipMuted == muted and not instance.tooltipDirty then return end
  instance.tooltipMuted, instance.tooltipDirty = muted, nil
  for _, native in ipairs(instance.buttons) do
    if native.tooltipWanted or native.tooltipMotion then
      UpdateAuraMotion(native, native.tooltipWanted == true and not muted)
    end
  end
end

function Display.StyleAuraTooltip(native, data)
  if native.preview then return end
  local settings = data.blizzardAuraDisplay
  local allowed = settings and settings.tooltip == true and Display.AuraTooltipSupported(data)
  if allowed and native.box then
    -- Only a successfully aligned box or an unshifted Modern Grid.
    -- A saved tick alone must never enable a translated button.
    local group = Display.FlowGroup(data)
    local placed = native.carrierPlaced
    allowed = group and (Display.FlowGrid(group) or (placed and placed.complete and placed.pin == native.button
      and placed.box == native.box and native.instance and native.instance.independent))
  end
  local instance = native.instance
  allowed = allowed and true or nil
  if instance and native.tooltipWanted ~= allowed then
    local count = (instance.tooltipCount or 0) + (allowed and 1 or -1)
    instance.tooltipCount = count > 0 and count or nil
  end
  native.tooltipWanted = allowed
  if instance and allowed then
    instance.tooltipMuted = (instance.statusHidden or instance.previewMuted or instance.retainedMuted) and true or nil
  end
  UpdateAuraMotion(native, not not (allowed and not (instance and instance.tooltipMuted)))
end

function Display.StyleAppearance(native, data, ElementFrame, StyleText, StyleGlow)
  -- Stop the private writer before clearing or changing its target elements.
  -- Refusal leaves the current construction intact for the normal apply retry.
  if native.glowBinding and Display.DisableGlowBinding then
    local ok, err = Display.DisableGlowBinding(native)
    if not ok then error("Could not disable the Remaining Time glow before restyling: " .. Display.DescribeSecretError(err)) end
  end
  local button = native.button
  -- Artwork hangs from the box (Display.Box): the button, or a Grid member's offset box.
  local box = Display.Box(native)
  local width, height = Display.Dimensions(data)
  local buttonWidth, buttonHeight = width, height
  -- The native button keeps its configured list geometry. Its separate drawn box
  -- and an editor sample (which is its own artwork box) occupy the row cell.
  local rowOwner = data.regionType == "icon" and (native.previewRowOwner or (native.instance and native.instance.independent and native.region))
  local placed = native.carrierPlaced
  if placed and placed.box ~= native.box then placed = nil end
  if rowOwner and Display.CarrierIconDimensions then
    width, height = Display.CarrierIconDimensions(rowOwner, width, height)
    if native.previewRowOwner then buttonWidth, buttonHeight = width, height end
  end
  -- Whole pixels for the box only in a Modern Aura Group (see BuildButton in
  -- BlizzardAuraDisplay.lua); a display of its own, or one in a Dynamic
  -- Group, keeps the exact size its neighbours have.
  if button.SetRoundLayoutToNearestPixel then pcall(button.SetRoundLayoutToNearestPixel, button, Display.FlowGroup(data) ~= nil) end
  button:SetSize(buttonWidth, buttonHeight)
  -- ForeverAuras (independent carriers): the box is placed on the row, not
  -- over the button, so it carries the display's size itself.
  if native.carrier and native.box then
    if rowOwner and placed then
      if placed.width ~= width or placed.height ~= height then
        -- The anchors remain valid. Record only a successful size write, so
        -- placement never mistakes an earlier size for the one in use.
        local complete = placed.complete
        placed.width, placed.height, placed.complete = nil, nil, false
        native.box:SetSize(width, height)
        placed.width, placed.height, placed.complete = width, height, complete
      end
    else
      native.box:SetSize(width, height)
    end
  end
  native.rowIconWidth, native.rowIconHeight = rowOwner and width or nil, rowOwner and height or nil
  if native.inner then native.inner:SetSize(width * 0.8, height * 0.8) end
  if native.outer then native.outer:SetSize(width * 1.1, height * 1.1) end
  button:ClearDurationText()
  button:ClearApplicationCount()
  button:ClearSpellName()
  if native.matchText then
    for kind, text in pairs(native.matchText) do
      if not native.preview then button[matchTextBindings[kind].clear](button) end
      text:Hide()
      native.matchText[kind] = nil
    end
  end
  -- ForeverAuras: clearing a binding leaves the text's last string (and its
  -- last colour) in the font string. A restyle that binds it differently, or
  -- leaves it unbound, would otherwise show a stale countdown.
  for _, entry in pairs(native.sharedElements or {}) do
    if entry.text then entry.text:SetText("") end
    if entry.countdownNumbers then entry.countdownNumbers = nil end
  end
  native.mainCountdownNumbers = nil
  if native.mainText then native.mainText:SetText("") end
  button:ClearDurationBar()
  button:ClearDurationCooldown()
  -- ForeverAuras: the cooldown's own countdown numbers keep their last value
  -- as well once its binding is cleared, and the numbers mode set by
  -- HandOffCountdown (SecretAuraSingle.lua) stays on the frame. The live
  -- button's cooldown is reset here so a restyle that no longer hands the
  -- countdown to it leaves no stale number; what still applies is set again
  -- below. Samples keep their swipe (their OnUpdate renews it).
  if native.countdownTextHolder then native.countdownTextHolder:Hide(); native.countdownDefaultNumbers = nil end
  if not native.preview then
    local cooldown = native.cooldown
    cooldown:Clear()
    cooldown:SetHideCountdownNumbers(true)
    if cooldown.SetUseAuraDisplayTime then cooldown:SetUseAuraDisplayTime(false) end
    if cooldown.SetMinimumCountdownDuration then cooldown:SetMinimumCountdownDuration(0) end
    if cooldown.SetCountdownFormatter then cooldown:SetCountdownFormatter(nil) end
    local numbers = cooldown.GetCountdownFontString and cooldown:GetCountdownFontString()
    if numbers then numbers:SetText(""); numbers:SetAlpha(1) end
  end
  button:ClearIcon()
  -- Rebuild native dispel bindings with the other appearance bindings. Re-registering
  -- an existing texture otherwise aborts Apply and can interrupt region initialization.
  if not native.preview then button:ClearDispelTypeTextures() end
  for _, frame in pairs(native.elementFrames or {}) do frame:Hide() end
  native.icon:Hide(); native.cooldown:Hide()
  -- A Total Duration or Remaining Time gate may have moved the numbers' cooldown.
  native.cooldown:ClearAllPoints(); native.cooldown:SetAllPoints(native.icon)
  if native.bar then native.bar:Hide() end
  if native.progressBackground then native.progressBackground:Hide() end
  if native.plainTexture then native.plainTexture.texture:Hide() end
  if native.mainText then native.mainText:Hide() end
  for index, entry in pairs(native.sharedElements or {}) do
    if entry.glow then StyleGlow(entry, {blizzardAuraDisplay = {glow = false}}) end
    -- Preserve unchanged native animation registrations. Removed or replaced
    -- elements are retired now; remaining glows compare their full build key below.
    local element = data.subRegions and data.subRegions[index]
    if not element or element.type ~= "subglow" then Display.ClearElementGlow(entry) end
  end
  -- The timed glow's clip and its gate text binding are rebuilt below when still configured.
  if native.lateGlow then Display.ResetTimedGlows(native) end
  -- Pandemic glows are registered again below when still configured.
  Display.ResetPandemicGlows(native)
  native.sharedElements = native.sharedElements or {}
  local base = ElementFrame(native, "sharedBase")
  -- Masque measures the frame it skins whenever it can read its size.
  base:SetSize(width, height)
  base:SetFrameLevel(button:GetFrameLevel() + 1); base:Show()
  native.icon:ClearAllPoints(); native.icon:SetAllPoints(box)
  native.icon:SetDesaturated(data.desaturate == true)
  Display.StyleIconTexCoords(native, data)
  native.icon:SetVertexColor(unpack(data.regionType == "aurabar" and data.icon_color or data.color or {1, 1, 1, 1}))
  -- The timed picture owns the only live icon binding for a paired filter.
  -- Reuse the same trigger and cutoff when the remaining widgets are styled.
  local trigger = not native.preview and data.regionType == "icon" and Display.StyleRemainingList and Display.GetTrigger(data) or false
  local pairedTime = trigger and trigger.secretUseStacks and Display.BothFilters(trigger)
  if not pairedTime and (data.regionType == "icon" or (data.regionType == "aurabar" and data.icon)) then
    if data.iconSource == 0 and data.displayIcon and data.displayIcon ~= "" then native.icon:SetTexture(data.displayIcon) else button:SetIcon(native.icon) end
    -- Keep icon rasterization consistent with ordinary icons; bar icons keep their existing policy.
    Display.SnapTexture(native.icon, data.regionType ~= "icon" and Display.FlowGroup(data) ~= nil)
    native.icon:Show()
  end
  -- A paired live picture owns its timer. Its swipe and text bindings would be cleared again below.
  if not pairedTime and data.regionType == "icon" and data.cooldown ~= false then
    native.cooldown:SetFrameLevel(base:GetFrameLevel() + 1)
    native.cooldown:SetDrawSwipe(data.cooldownSwipe ~= false)
    native.cooldown:SetDrawEdge(data.cooldownEdge == true)
    native.cooldown:SetReverse(Private.IconEffectiveReverse(data.inverse == true, false)) -- ForeverAuras (1.4.7-dev.5/7): the Icon display's rule, for an aura
    native.cooldown:SetHideCountdownNumbers(data.cooldownTextDisabled ~= false)
    native.cooldown:SetSwipeColor(unpack(data.blizzardAuraDisplay.swipeColor or {0, 0, 0, 0.8}))
    button:SetDurationCooldown(native.cooldown)
  elseif data.regionType == "progresstexture" then
    Private.ProgressTextureNative.StyleAura(native, data, base)
  elseif data.regionType == "texture" then
    -- ForeverAuras: a Texture display is its texture, drawn by the same
    -- wrapper the display itself uses (TextureBase: rotation, mirroring,
    -- wrap mode), over the whole button; Blizzard shows and hides the button
    -- with the aura. Its colour follows the colour conditions (ApplyProperty).
    if not native.plainTexture then native.plainTexture = Private.TextureBase.create(base) end
    local plain = native.plainTexture
    plain.texture:ClearAllPoints()
    plain.texture:SetAllPoints(box)
    Private.TextureBase.modify(plain, {
      canRotate = data.rotate,
      desaturate = data.desaturate == true,
      blendMode = data.blendMode or "BLEND",
      mirror = data.mirror == true,
      rotation = data.rotation or 0,
      textureWrapMode = data.textureWrapMode or "CLAMPTOBLACKADDITIVE",
    })
    plain:SetTexture(data.texture)
    plain.texture:SetVertexColor(unpack(data.color or {1, 1, 1, 1}))
    plain.texture:Show()
  elseif data.regionType == "aurabar" then
    if not native.bar or (native.progressTexture and native.bar == native.progressTexture.bar) then native.bar = CreateFrame("StatusBar", nil, base) end
    local bar = native.bar
    bar:ClearAllPoints(); bar:SetAllPoints(box)
    bar:SetStatusBarTexture(data.textureSource == "LSM" and Media:Fetch("statusbar", data.texture or "Blizzard") or data.textureInput or "Interface\\Buttons\\WHITE8X8")
    bar:SetStatusBarColor(unpack(data.barColor or {1, 0, 0, 1}))
    local vertical = (data.orientation or "HORIZONTAL"):find("VERTICAL", 1, true) ~= nil
    native.barWidth = math.max(4, width - (data.icon and not vertical and height or 0))
    native.barHeight = math.max(4, height - (data.icon and vertical and width or 0))
    native.iconSize = vertical and width or height
    bar:SetOrientation(vertical and "VERTICAL" or "HORIZONTAL")
    bar:SetReverseFill((data.orientation or ""):find("INVERSE", 1, true) ~= nil)
    if not native.barBackground then native.barBackground = base:CreateTexture(nil, "BACKGROUND") end
    native.barBackground:SetAllPoints(bar)
    native.barBackground:SetColorTexture(unpack(data.backgroundColor or {0, 0, 0, 0.5}))
    native.barBackground:Show()
    if data.icon then
      local first = data.icon_side == "LEFT"
      local side = vertical and (first and "BOTTOM" or "TOP") or (first and "LEFT" or "RIGHT")
      local size = vertical and width or height
      native.icon:ClearAllPoints(); native.icon:SetSize(size, size); native.icon:SetPoint(side, box, side)
      bar:ClearAllPoints(); bar:SetPoint("TOPLEFT", box, "TOPLEFT", side == "LEFT" and size or 0, side == "TOP" and -size or 0)
      bar:SetPoint("BOTTOMRIGHT", box, "BOTTOMRIGHT", side == "RIGHT" and -size or 0, side == "BOTTOM" and size or 0)
    end
    button:SetDurationBar(bar, {direction = data.inverse and Enum.StatusBarTimerDirection.ElapsedTime or Enum.StatusBarTimerDirection.RemainingTime})
    bar:Show()
  end
  if data.regionType ~= "aurabar" and native.barBackground then native.barBackground:Hide() end
  if data.regionType == "text" then
    native.mainText = native.mainText or base:CreateFontString(nil, "OVERLAY")
    StyleText(native.mainText, native, {textFont = data.font, textSize = data.fontSize, textColor = data.color, textOutline = data.outline,
      textJustify = data.justify, textShadowColor = data.shadowColor, textShadowX = data.shadowXOffset, textShadowY = data.shadowYOffset}, "text", 18, "CENTER", 0, 0)
    native.mainText:Show()
    TextLayout(native.mainText, data.automaticWidth, data.fixedWidth, data.wordWrap)
    BindText(button, native.mainText, data.displayText, data, "displayText_format_", data, data.color, "color", nil, native.preview)
  end
  for index, element in ipairs(data.subRegions or {}) do
    -- Match Icon's lazy inner/outer anchors. Use only the configured
    -- dimensions, during native initialization or an explicit restyle.
    if native.compactIcon and type(element.anchor_point) == "string" then
      local prefix = element.anchor_point:sub(1, 6)
      local area = prefix == "INNER_" and "inner" or prefix == "OUTER_" and "outer"
      if area and not native[area] then
        local scale = area == "inner" and 0.8 or 1.1
        local anchor = CreateFrame("Frame", nil, button)
        anchor:SetPoint("CENTER", box, "CENTER")
        anchor:EnableMouse(false)
        anchor:SetSize(width * scale, height * scale)
        native[area] = anchor
      end
    end
    -- A named bar already owns both draw surfaces. Its background and
    -- foreground markers only set their levels. An index previously used for
    -- real artwork still takes the normal path to retire that artwork.
    if (element.type == "subbackground" or element.type == "subforeground")
      and data.regionType == "aurabar" and native.bar and not native.sharedElements[index]
      and native.region and native.region.blizzardAuraDisplay and native.region.blizzardAuraDisplay.memberBarDirection
      and not Display.IsDetachedElement(data, element) then
      local level = button:GetFrameLevel() + index * 3 + 3
      if element.type == "subbackground" then
        base:SetFrameLevel(level)
        native.bar:SetFrameLevel(base:GetFrameLevel() + 1)
        native.cooldown:SetFrameLevel(base:GetFrameLevel() + 1)
      else
        native.bar:SetFrameLevel(level)
      end
    elseif element.type == "subbackground" and (native.memberMarkHolder or (data.regionType == "icon"
      and (native.compactIcon or trigger and trigger.unit == "nameplate") and not native.bar and not native.sharedElements[index])) then
      -- The icon already has a base frame. Keep the draw order without
      -- another empty frame. A reused artwork index still needs cleanup.
      base:SetFrameLevel(button:GetFrameLevel() + index * 3 + 3)
      native.cooldown:SetFrameLevel(base:GetFrameLevel() + 1)
    elseif not Display.IsDetachedElement(data, element) then
      local frame = ElementFrame(native, "shared" .. index)
      frame:SetFrameLevel(button:GetFrameLevel() + index * 3 + 3); frame:SetAlpha(1); frame:Show()
      local entry = native.sharedElements[index]
      if not entry then entry = {button = button, elementFrames = {glow = frame}}; native.sharedElements[index] = entry end
      if entry.recipientText then entry.recipientText, entry.recipientValue = nil, nil end
      if entry.text then entry.text:Hide() end
      if entry.border then entry.border:Hide() end
      if entry.texture then entry.texture:Hide() end
      if entry.dispelBorder then entry.dispelBorder:Hide() end
      if entry.dispelEdges then Private.DispelTypeDisplay.Hide(entry.dispelEdges) end
      if element.type == "subbackground" then
        base:SetFrameLevel(frame:GetFrameLevel())
        if native.bar then native.bar:SetFrameLevel(base:GetFrameLevel() + 1) end
        native.cooldown:SetFrameLevel(base:GetFrameLevel() + 1)
      elseif element.type == "subforeground" and native.bar then
        native.bar:SetFrameLevel(frame:GetFrameLevel())
      elseif element.type == "subtext" and not pairedTime and element.text_visible ~= false then
        local kind = Display.TextKind(element.text_text, data)
        local field = matchTextBindings[kind] and "matchedText" or "text"
        local text = entry[field] or frame:CreateFontString(nil, "OVERLAY")
        entry[field] = text
        StyleText(text, native, TextSettings(element), "text", 18, "CENTER", 0, 0, data)
        text:SetAlpha(element.text_alpha or 1)
        TextLayout(text, element.text_automaticWidth, element.text_fixedWidth, element.text_wordWrap)
        if field == "matchedText" then
          BindMatchedAuraText(native, kind, text, element)
        else
          text:Show()
          if (kind == "unitName" or kind == "unit") and native.recipientInstance then
            -- A live Missing icon uses the sample renderer inside its native clip.
            -- The editor's samples have no bound recipient.
            local instance = native.recipientInstance
            entry.recipientText = text
            entry.recipientValue = RecipientLabel(instance, instance.single.missing.boundUnit,
              native.recipientDisplay.recipientTextFields, index)
            text:SetText(entry.recipientValue)
          elseif (kind == "unitName" or kind == "unit") and not native.preview and native.instance and native.region
            and native.region.blizzardAuraDisplay and native.region.blizzardAuraDisplay.recipientTextFields then
            entry.recipientText = text
            entry.recipientValue = RecipientLabel(native.instance, Recipient(native.instance),
              native.region.blizzardAuraDisplay.recipientTextFields, index)
            text:SetText(entry.recipientValue)
          else
            BindText(button, text, element.text_text, element, "text_text_format_", data, element.text_color, "sub." .. index .. ".text_color", nil, native.preview, kind)
          end
        end
      elseif element.type == "subborder" then
        -- Every Border element is drawn (one frame per element), not only the first.
        local visible = element.border_visible ~= false
        local prepare = visible
        if not prepare and data.conditions then
          -- A hidden border can be enabled by a condition. Prepare its own
          -- geometry and colours before the live button becomes restricted.
          local property = "sub." .. index .. ".border_visible"
          for _, rule in ipairs(data.conditions) do
            for _, change in ipairs(rule.changes or {}) do
              if change.property == property and change.value == true then prepare = true; break end
            end
            if prepare then break end
          end
        end
        if prepare then
          local target, borderWidth, borderHeight = Area(native, data, element.anchor_area)
          -- Shared tracker buttons have one permanent border layer. Its eight
          -- slices already anchor to the artwork box. Reuse the border layer
          -- at the former child's draw level, including on a style retry.
          if native.memberMarkHolder and index == 2 and visible then
            if not entry.border then entry.border, entry.borderPieces = frame, {} end
            frame:SetFrameLevel(button:GetFrameLevel() + index * 3 + 4)
          end
          StyleBorder(entry, frame, target, borderWidth, borderHeight, element, Display.FlowGroup(data) ~= nil)
          if not visible then entry.border:Hide() end
        end
      elseif element.type == "subglow" then
        entry.glowAnchor, entry.glowWidth, entry.glowHeight = Area(native, data, element.anchor_area)
        -- All four glow types, played by Blizzard (SecretAuraGlow.lua).
        -- A glow tied to remaining time lives in a clip that Blizzard's timer
        -- opens (SecretAuraSingle.lua); false means its duration is not known yet.
        local holder = Display.TimedGlowHolder(native, data, index, frame)
        -- A glow an "In Pandemic Window" condition turns on lives in a frame
        -- Blizzard shows during the window (SecretAuraConditions.lua).
        if holder == nil then holder = Display.PandemicGlowHolder(native, data, index, frame) end
        if holder == nil then
          Display.StyleElementGlow(entry, button, frame, entry.glowAnchor, element, entry.glowWidth, entry.glowHeight, not native.preview)
        elseif holder then
          Display.StyleElementGlow(entry, button, holder, entry.glowAnchor,
            setmetatable({glow = true}, {__index = element}), entry.glowWidth, entry.glowHeight, not native.preview)
        else
          Display.ClearElementGlow(entry)
        end
      elseif element.type == "subcdmdispelborder" and element.dispelVisible ~= false then
        -- Geometry follows a normal frame; Blizzard owns the four textures' type tint.
        entry.dispelAnchor = entry.dispelAnchor or CreateFrame("Frame", nil, frame)
        local anchor = entry.dispelAnchor
        anchor:ClearAllPoints(); anchor:Show()
        if element.anchor_mode == "point" then
          anchor:SetSize(element.width or 32, element.height or 32)
          SetArtworkPoint(anchor, native, data, element, "CENTER")
        else
          local target = Area(native, data, element.anchor_area)
          anchor:SetPoint("TOPLEFT", target, "TOPLEFT", -(element.xOffset or 0) / 2, (element.yOffset or 0) / 2)
          anchor:SetPoint("BOTTOMRIGHT", target, "BOTTOMRIGHT", (element.xOffset or 0) / 2, -(element.yOffset or 0) / 2)
        end
        entry.dispelEdges = entry.dispelEdges or Private.DispelTypeDisplay.CreateEdges(frame)
        Private.DispelTypeDisplay.Layout(entry.dispelEdges, anchor, element)
        Private.DispelTypeDisplay.Bind(button, entry.dispelEdges)
      elseif element.type == "subcdmdispel" and element.dispelVisible ~= false then
        -- The dispel icon has its own point/area geometry and native artwork.
        do
          entry.texture = entry.texture or frame:CreateTexture(nil, "OVERLAY", nil, 1)
          local texture = entry.texture
          texture:ClearAllPoints()
          if element.anchor_mode == "area" then
            local target = Area(native, data, element.anchor_area)
            texture:SetPoint("TOPLEFT", target, "TOPLEFT", -(element.xOffset or 0) / 2, (element.yOffset or 0) / 2)
            texture:SetPoint("BOTTOMRIGHT", target, "BOTTOMRIGHT", (element.xOffset or 0) / 2, -(element.yOffset or 0) / 2)
          else
            texture:SetSize(element.width or 16, element.height or 16)
            SetArtworkPoint(texture, native, data, element, "TOPLEFT")
          end
          button:AddDispelTypeTexture(texture, {showWhenHelpful = true, showWhenHarmful = true,
            style = Enum.CustomAuraButtonDispelTypeTextureStyle.Icon})
        end
      elseif element.type == "subtexture" and element.textureVisible ~= false then
        entry.texture = entry.texture or frame:CreateTexture(nil, "ARTWORK")
        local texture = entry.texture
        texture:ClearAllPoints()
        if element.anchor_mode == "point" then
          texture:SetSize(element.width or 32, element.height or 32)
          SetArtworkPoint(texture, native, data, element, "CENTER")
        else
          local target = Area(native, data, element.anchor_area)
          texture:SetPoint("TOPLEFT", target, "TOPLEFT", -(element.xOffset or 0) / 2, (element.yOffset or 0) / 2)
          texture:SetPoint("BOTTOMRIGHT", target, "BOTTOMRIGHT", (element.xOffset or 0) / 2, -(element.yOffset or 0) / 2)
        end
        SetElementTexture(texture, element.textureTexture, element.textureMirror)
        texture:SetVertexColor(unpack(element.textureColor or {1, 1, 1, 1}))
        texture:SetDesaturated(element.textureDesaturate == true)
        texture:SetBlendMode(element.textureBlendMode or "BLEND")
        texture:SetRotation(math.rad(element.textureRotation or 0))
        texture:SetAlpha(element.texture_alpha or 1)
        texture:Show()
      end
    end
  end
  if native.countdownTextHolder then
    -- Default cooldown numbers keep their ordinary layer. A duration-gate
    -- handoff below replaces it with the selected text element's layer.
    native.countdownTextHolder:SetFrameLevel(native.cooldown:GetFrameLevel())
    native.countdownDefaultNumbers = data.regionType == "icon" and data.cooldown ~= false or nil
    if native.countdownDefaultNumbers and data.cooldownTextDisabled == false then native.countdownTextHolder:Show() end
  end
  -- Preview frames evaluate public samples; live frames register native rules.
  Display.StyleNativeConditionIndicators(native, data)
  -- Remaining Time keeps only the countdown and glows on live list buttons.
  if Display.StyleRemainingList then Display.StyleRemainingList(native, data, trigger, pairedTime) end
  -- Masque, once the icon's final visibility is known.
  Display.StyleMasque(native, data)
  -- Total Duration gate (SecretAuraSingle.lua).
  if Display.StyleDurationGate then Display.StyleDurationGate(native, data) end
end

-- ForeverAuras 1.2.4 (Dan's session-long growth): the file's own tables are memory scan roots (/fa memscan), resolved to the CURRENT table only when the scan runs (Astra's dev.1 review: a saved reference would pin a table a reset has replaced)
Private.memoryRootAccessors = Private.memoryRootAccessors or {}
Private.memoryRootAccessors["SecretAuraAppearance: masqueMembers"] = function() return masqueMembers end
