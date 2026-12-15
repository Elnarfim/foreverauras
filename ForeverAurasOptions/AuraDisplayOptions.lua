-- Copyright (C) 2026 ForeverAuras. Part of ForeverAuras, licensed under the GNU GPL v2 (see LICENSE).
-- Native aura layout and events; appearance is configured by the shared Display editor.
if not WeakAuras.IsLibsOK() then return end
local L = WeakAuras.L
local _, OptionsPrivate = ...

local pendingRefresh

function OptionsPrivate.QueueOptionsRefresh(id)
  if not pendingRefresh then
    pendingRefresh = {}
    -- AceConfig still owns the clicked widget until its setter returns.
    C_Timer.After(0, function()
      local requests = pendingRefresh
      pendingRefresh = nil
      for auraId in pairs(requests) do
        WeakAuras.ClearAndUpdateOptions(auraId)
      end
      -- Registering new options does not redraw the panel after AceConfig's
      -- click handler has finished. Refill once, keeping the selected tab.
      WeakAuras.FillOptions()
    end)
  end
  pendingRefresh[id] = true
end

-- Both editor controls write the same cap. Remember the previous list size
-- while at one so turning Auto-Clone back on restores the user's choice.
function OptionsPrivate.SetModernAuraMaximum(data, limit)
  data.blizzardAuraDisplay = data.blizzardAuraDisplay or {}
  local settings = data.blizzardAuraDisplay
  if limit == 1 and (settings.maxIcons or 10) > 1 then
    settings.previousMaxIcons = settings.maxIcons
  elseif limit > 1 then
    settings.previousMaxIcons = nil
  end
  settings.maxIcons = limit
end

function OptionsPrivate.ModernAuraLimitNotice(data, maximum)
  local display = OptionsPrivate.Private.BlizzardAuraDisplay
  local trigger = display.GetTrigger(data)
  local showOn = display.RawShowOn(trigger)
  if showOn == "showOnMissing" then
    if maximum then return L["Aura(s) Missing limits this to 1. Choose Aura(s) Found to change it."] end
    return L["Auto-Clone is off for Aura(s) Missing. Choose Aura(s) Found to use it."]
  elseif showOn == "showAlways" then
    if not display.IsSingleUnit(trigger) or display.UnitPlacedMissing(data, trigger) then
      return L["Always shows one icon per unit in this layout."]
    elseif display.StackFilter(trigger) or display.TotalFilter(trigger) == "=" or display.TotalFilter(trigger) == ">=" then
      return L["Always shows one icon with this stack or duration filter."]
    elseif not display.CanCloneAlways(data, trigger) then
      return L["Always shows one icon in this group layout."]
    elseif display.FlowLimit(data) == 1 then
      return L["The group's maximum is one icon."]
    elseif display.IsSingle(trigger, data) then
      return L["Turn on Auto-Clone on the Trigger tab to show more matches."]
    end
    return ""
  elseif display.StackGate(data, trigger) then
    if maximum then return L["Locked at 1. Untick Stack Count to change it."] end
    return L["Auto-Clone is off. Untick Stack Count to use it."]
  elseif display.DurationGate(data, trigger) then
    if maximum then return L["Locked at 1. Untick Total Duration to change it."] end
    return L["Auto-Clone is off. Untick Total Duration to use it."]
  else
    if maximum then return L["Locked at 1. Untick Remaining Time to change it."] end
    return L["Auto-Clone is off. Untick Remaining Time to use it."]
  end
end

function OptionsPrivate.GetSecretAuraSettings(data)
  local Display = OptionsPrivate.Private.BlizzardAuraDisplay
  local function Settings() return data.blizzardAuraDisplay or {} end
  -- quiet: a slider value, which changes no other option's visibility; the
  -- panel is not rebuilt while it is dragged.
  local function Save(key, value, quiet)
    data.blizzardAuraDisplay = data.blizzardAuraDisplay or {}
    data.blizzardAuraDisplay[key] = value
    WeakAuras.Add(data)
    if not quiet then OptionsPrivate.QueueOptionsRefresh(data.id) end
  end
  local function Disabled() return not Display.Enabled(data) end
  local args = {__title = L["Aura (Modern) Settings"], __order = 8, __collapsed = true}
  local function GroupResult()
    local trigger = Display.GetSavedTrigger(data)
    return Display.GroupMatchControls(data, trigger)
  end
  args.sortMethod = {
    type = "select", name = L["Sort by"], disabled = Disabled, hidden = GroupResult, values = Display.sortMethods,
    sorting = {"Default", "ExpirationOnly", "Expiration", "NameOnly", "Name", "ImportantOnly", "BigDefensive", "UnitFrameDebuff", "AuraInstanceIDOnly"},
    -- The saved trigger: GetTrigger returns a copy when a Blizzard
    -- classification is set, and a choice written there was lost.
    get = function() local trigger = Display.GetSavedTrigger(data); return trigger and trigger.sortMethod or "Default" end,
    set = function(_, value)
      local trigger = Display.GetSavedTrigger(data)
      if not trigger then return end
      if value == "UnitFrameDebuff" and trigger.processedAuraType ~= "Debuff" and trigger.processedAuraType ~= "Dispel" then
        trigger.processedAuraType = "Debuff"
      end
      trigger.sortMethod = value
      WeakAuras.Add(data)
      OptionsPrivate.QueueOptionsRefresh(data.id)
    end,
  }
  args.sortReverse = {
    type = "toggle", name = L["Reverse Sort"], disabled = Disabled, hidden = GroupResult,
    desc = L["Reverse the selected order. For Remaining time, later expirations and permanent auras come first."],
    get = function() local trigger = Display.GetSavedTrigger(data); return trigger and trigger.sortReverse or false end,
    set = function(_, value)
      local trigger = Display.GetSavedTrigger(data)
      if not trigger then return end
      trigger.sortReverse = value
      WeakAuras.Add(data)
      OptionsPrivate.QueueOptionsRefresh(data.id)
    end,
  }
  -- Shown only while Blizzard debuff order is selected, in place of a tooltip.
  args.sortNotice = {type = "description", width = "full", fontSize = "small",
    name = L["Blizzard debuff order turns on debuff classification, which can hide auras not classified as debuffs."],
    hidden = function() local trigger = Display.GetSavedTrigger(data); return not trigger or trigger.sortMethod ~= "UnitFrameDebuff" end}
  args.growth = {
    type = "select", name = L["Icon growth direction"], order = 3.1, disabled = Disabled,
    values = {RIGHT = L["Right"], LEFT = L["Left"], UP = L["Up"], DOWN = L["Down"], CENTER_HORIZONTAL = L["Centered Horizontal"], CENTER_VERTICAL = L["Centered Vertical"]},
    get = function()
      if data.regionType == "aurabar" and Display.MemberBarLayout and Display.MemberBarLayout(data) then return Display.Growth(data) end
      return Settings().growth or "RIGHT"
    end,
    set = function(_, value) Save("growth", value) end,
  }
  args.spacing = {
    type = "range", name = L["Icon spacing"], order = 3.2, min = 0, max = 40, step = 1, disabled = Disabled,
    get = function() return Settings().spacing or 6 end,
    set = function(_, value) Save("spacing", value, true) end,
  }
  args.perRow = {
    type = "range", name = L["Icons per row"], min = 0, softMax = 20, step = 1, disabled = Disabled,
    desc = L["Start a new row after this many auras. 0 keeps one row. Not used for several units on the screen."],
    get = function() return Settings().perRow or 0 end,
    set = function(_, value) Save("perRow", value > 0 and value or nil) end,
  }
  args.rowGrowth = {
    type = "select", name = L["New rows"], disabled = Disabled,
    values = function()
      local growth = Settings().growth or "RIGHT"
      if growth == "UP" or growth == "DOWN" or growth == "CENTER_VERTICAL" then return {LEFT = L["Left"], RIGHT = L["Right"]} end
      return {UP = L["Up"], DOWN = L["Down"]}
    end,
    hidden = function() return not Settings().perRow end,
    get = function()
      local growth, rows = Settings().growth or "RIGHT", Settings().rowGrowth
      if growth == "UP" or growth == "DOWN" or growth == "CENTER_VERTICAL" then return rows == "LEFT" and "LEFT" or "RIGHT" end
      return rows == "UP" and "UP" or "DOWN"
    end,
    set = function(_, value) Save("rowGrowth", value) end,
  }
  args.maxIcons = {
    type = "range", name = L["Maximum icons"], order = 3.3, min = 1, softMax = 40, step = 1, disabled = Disabled,
    desc = L["Maximum auras per unit. Drag up to 40, or type a larger number."],
    get = function()
      if Display.PreviewUsesOnePosition(data) then return 1 end
      if Display.RawShowOn(Display.GetSavedTrigger(data)) == "showAlways" then return data.alwaysMax or Settings().maxIcons or 10 end
      return Settings().maxIcons or 10
    end,
    set = function(_, value)
      if Display.RawShowOn(Display.GetSavedTrigger(data)) == "showAlways" then
        data.alwaysMax = value
      else
        OptionsPrivate.SetModernAuraMaximum(data, value)
      end
      WeakAuras.Add(data)
    end,
  }

  -- Show On Missing/Always and Remaining Time draw one aura: the list
  -- settings stay visible but greyed out.
  local function Single() return Display.PreviewUsesOnePosition(data) end
  if data.regionType == "aurabar" and Display.MemberBarLayout and Display.MemberBarLayout(data) then
    if Display.MemberBarParent(data) then
      args.growth.hidden, args.spacing.hidden = true, true
    else
      args.growth.values.CENTER_HORIZONTAL, args.growth.values.CENTER_VERTICAL = nil, nil
    end
    args.perRow.hidden, args.rowGrowth.hidden = true, true
    if Display.UsesGate(data) then args.maxIcons.hidden = true end
  end
  for _, key in ipairs({"growth", "spacing", "maxIcons", "perRow", "rowGrowth"}) do
    local disabled = args[key].disabled
    args[key].disabled = function()
      if Single() then
        if key ~= "growth" or Display.DrawsOne(data) or Display.IsSingleUnit(Display.GetTrigger(data)) then return true end
      end
      if type(disabled) == "function" then return disabled() end
      return disabled
    end
  end
  args.maxIconsNotice = {type = "description", width = "full", fontSize = "small",
    name = function() return OptionsPrivate.ModernAuraLimitNotice(data, true) end,
    hidden = function() return not Single() end}
  args.growth.name = L["Aura growth direction"]
  args.spacing.name = L["Aura spacing"]
  args.maxIcons.name = L["Maximum auras"]
  -- (dev.23) A Group Auras display has the Aura (Modern) settings as they are; only the section's name differs.
  if OptionsPrivate.Private.CDMGroupAuras.IsTrigger(Display.GetSavedTrigger(data)) then
    args.__title = L["Group Auras Settings"]
  end
  args.textHeight = {type = "range", name = L["Text Area Height"], min = 4, softMax = 300, step = 1,
    hidden = function() return data.regionType ~= "text" end,
    desc = L["Space reserved for each aura's text. Set its width in Font Flags."],
    get = function() return Settings().textHeight or (data.fontSize or 18) * 1.2 end,
    set = function(_, value) Save("textHeight", value, true) end}
  args.status = {type = "description", width = "full", name = function() return Display.Validate(data) or "" end,
    hidden = function() return Display.Validate(data) == nil end}
  local order = {"status", "growth", "spacing", "perRow", "rowGrowth", "maxIcons", "maxIconsNotice", "sortMethod", "sortReverse", "sortNotice", "textHeight"}
  for index, key in ipairs(order) do
    args[key].order = index
    args[key].width = args[key].width or WeakAuras.normalWidth
  end
  return args
end

-- Only a member-bound label has a recipient whose name can be formatted.
function OptionsPrivate.MemberLabelFormat(data, element)
  local display = OptionsPrivate.Private.BlizzardAuraDisplay
  if not element or element.type ~= "subtext" or not display.Enabled(data)
      or display.IsDetachedElement(data, element) then return end
  local token = display.GroupRosterTextToken(element.text_text, data)
  if (token == "%unit" or token == "%unitName") and display.TextKind(element.text_text, data) then
    return display.GroupRosterNameFormat(element)
  end
end

local memberFormatDefaults = {
  color = "none", realm_name = "never", abbreviate = false, abbreviate_max = 8,
  pad = false, pad_mode = "left", pad_max = 8,
}

-- Keep the standard editor and its getters/setters; restrict only unsupported native features.
function OptionsPrivate.PrepareSecretDisplayOptions(data, groups)
  local Display = OptionsPrivate.Private.BlizzardAuraDisplay
  if not Display.Enabled(data) then return end
  -- In a Modern Aura Group, layout, sort and limit come from the group.
  groups.secretAura = not Display.FlowGroup(data) and OptionsPrivate.GetSecretAuraSettings(data) or nil
  -- The ordinary tooltip covers the framework region. A Modern list can
  -- put its actual buttons on several different units. Keep the saved
  -- Legacy preference separate when converting or switching triggers.
  local primary = groups[data.regionType]
  if primary then
    local order = primary.useTooltip and primary.useTooltip.order or 39.5
    primary.useTooltip, primary.toolTipArea = nil, nil
    primary.modernAuraTooltip = {
      type = "toggle", name = L["Tooltip on Mouseover"], order = order, width = WeakAuras.normalWidth,
      hidden = function()
        local settings = data.blizzardAuraDisplay
        return not (settings and settings.tooltip) and not Display.AuraTooltipSupported(data)
      end,
      get = function() return data.blizzardAuraDisplay and data.blizzardAuraDisplay.tooltip == true or false end,
      set = function(_, value)
        data.blizzardAuraDisplay = data.blizzardAuraDisplay or {}
        data.blizzardAuraDisplay.tooltip = value or nil
        WeakAuras.Add(data)
      end,
    }
  end
  -- The native swipe's colour, last among the swipe settings.
  if groups.icon and data.regionType == "icon" then
    groups.icon.secretSwipeColor = {type = "color", name = L["Swipe Color"], hasAlpha = true, order = 11.9, width = WeakAuras.normalWidth,
      hidden = function() return not data.cooldown end,
      get = function() return unpack((data.blizzardAuraDisplay or {}).swipeColor or {0, 0, 0, 0.8}) end,
      set = function(_, red, green, blue, alpha)
        data.blizzardAuraDisplay = data.blizzardAuraDisplay or {}
        data.blizzardAuraDisplay.swipeColor = {red, green, blue, alpha}
        WeakAuras.Add(data)
      end}
  end
  -- ForeverAuras: a Progress Texture may draw full for the aura's whole
  -- duration instead of following its time (a static shape while active).
  if groups.progresstexture and data.regionType == "progresstexture" then
    -- Last in the group: placed among the angle settings it broke their rows.
    groups.progresstexture.secretStaticProgress = {type = "toggle", name = L["Static (always full)"], order = 200, width = WeakAuras.doubleWidth,
      desc = L["Draw the whole texture while the aura is active instead of filling it by the aura's remaining time."],
      get = function() return (data.blizzardAuraDisplay or {}).staticProgress == true end,
      set = function(_, value)
        data.blizzardAuraDisplay = data.blizzardAuraDisplay or {}
        data.blizzardAuraDisplay.staticProgress = value or nil
        WeakAuras.Add(data)
      end}
  end
  groups.progressOptions = nil
  local unsupported = {
    -- Native icons now implement the standard aspect ratio and texture offsets.
    useTooltip = true, toolTipArea = true, useCooldownModRate = true, iconInset = true,
    useMasque = true, smoothProgress = true, enableGradient = true, gradientOrientation = true, barColor2 = true,
    spark = true, sparkTexture = true, sparkChooseTexture = true, sparkDesaturate = true, sparkColor = true, sparkBlendMode = true,
    sparkWidth = true, sparkHeight = true, sparkOffsetX = true, sparkOffsetY = true, sparkRotationMode = true, sparkRotation = true,
    sparkMirror = true, sparkHidden = true, customTextUpdate = true, text_customTextUpdate = true, text_customTextUpdateThrottle = true,
    text_smoothScaling = true, smoothScaling = true, rotateText = true, glowStartAnim = true,
    slanted = true, slant = true, slantFirst = true, slantMode = true,
  }
  local timeFields = {p_format = true, p_time_format = true, p_time_precision = true, p_time_dynamic_threshold = true, p_time_legacy_floor = true}
  for groupKey, group in pairs(groups) do
    local index = tonumber(groupKey:match("^sub%.(%d+)%."))
    local element = index and data.subRegions and data.subRegions[index]
    local detached = index and Display.IsDetachedElement(data, element)
    local memberFormat, memberPrefix = OptionsPrivate.MemberLabelFormat(data, element)
    if memberPrefix then memberPrefix = memberPrefix .. "_" end
    if detached then
      group.__title = "Detached " .. group.__title
      if group.text_text then group.text_text.desc = L["Hardcoded text. Use Conditions from other triggers to show, hide or change this message."] end
      if group.text_text_pChoose then group.text_text_pChoose.disabled = true end
    end
    -- Borders can be duplicated like any other element (several are drawn).
    if not detached and groupKey ~= "secretAura" and groupKey ~= "position" then
      for key, option in pairs(group) do
        if type(option) == "table" and option.type then
          if groupKey:match("%.subborder$") and key == "border_ppscale" then
            -- Native borders now use physical-pixel sizing without inspecting aura geometry.
            option.disabled = false
            option.desc = L["Keep border thickness and offset in screen pixels, regardless of UI or parent scale. Use a size of 1 for a one-pixel border."]
          elseif unsupported[key] then
            option.disabled = true
            option.desc = L["Not supported by Blizzard's native aura display."]
          elseif key == "iconSource" then
            option.values = {[-1] = "Automatic", [0] = "Manual"}
          elseif key == "automaticWidth" then
            option.values = {Fixed = L["Fixed"]}
            option.desc = L["Native aura layout uses a fixed text area."]
          elseif key == "glowType" then
            -- All four types are native animations (SecretAuraGlow.lua).
            option.values = {buttonOverlay = L["Action Button Glow"], Pixel = L["Pixel Glow"], ACShine = L["Autocast Shine"], Proc = L["Proc Glow"]}
          elseif key == "anchor_area" then
            -- Named as on a normal bar: the whole display, the bar's track
            -- (without the icon) and the icon. The filled part (Foreground)
            -- has a secret width in combat, so nothing can be sized to it.
            option.values = data.regionType == "aurabar" and {ALL = L["Full Bar"], bar = L["Background"], icon = L["Icon"]} or {ALL = L["Whole Area"]}
          elseif key == "anchor_point" and type(option.values) == "table" then
            local points = {}
            for point, title in pairs(option.values) do
              if not point:find("%.") and (point:match("^[A-Z_]+$")) then points[point] = title end
            end
            option.values = points
          elseif key == "text_text" or key == "displayText" then
            local trigger = Display.GetSavedTrigger(data)
            if data.regionType == "aurabar" and Display.SupportsDebuffRecipientText(data, trigger) then
              option.desc = L["Use %unitName for the member's name, %unit for the unit, %p for duration, %s for stacks or %n for the aura name. Use one code per text element."]
            elseif not Display.GroupMatchControls(data, trigger) then
              option.desc = L["Use %p for duration, %s for stacks or %n for the aura name. Each code needs its own text element. Literal text is also supported."]
            end
          end
          local formatKey = key:match("^text_text_format_(.+)$") or key:match("^displayText_format_(.+)$")
          local memberField = memberPrefix and key:sub(1, #memberPrefix) == memberPrefix and key:sub(#memberPrefix + 1)
          if memberField == "format" then
            local formats = OptionsPrivate.Private.format_types_display
            option.values = {none = formats.none, Unit = formats.Unit, string = formats.string}
            option.get = function() return element[key] or memberFormat end
            -- A mixed selection can also contain ordinary text with other formatters.
            local save, supported = option.set, option.values
            option.set = function(info, value)
              if supported[value] then save(info, value) end
            end
          elseif memberFormatDefaults[memberField] ~= nil and (memberFormat == "Unit" or memberFormat == "string") then
            option.get = function()
              local value = element[key]
              if value ~= nil then return value end
              return memberFormatDefaults[memberField]
            end
          elseif formatKey and memberField ~= "name_part" and not timeFields[formatKey] and not formatKey:match("^footer")
              and not formatKey:match("_caster_color$") and not formatKey:match("_caster_realm$") then
            if option.type ~= "execute" and option.type ~= "description" then option.disabled = true; option.desc = L["Not supported by native aura text."] end
          elseif formatKey == "p_format" then
            option.values = {timed = L["Time Format"]}
          elseif formatKey == "p_time_format" then
            option.values = {[-1] = L["Blizzard Default"], [-3] = L["Old Blizzard (2h | 3m | 10s)"], [-4] = L["Modern Blizzard (1h 3m | 3m 7s | 10s)"], [0] = L["Minutes and seconds"], [-2] = L["Seconds"]}
          end
        end
      end
    end
  end
end

function OptionsPrivate.PrepareSecretActionOptions(data, action)
  local Display = OptionsPrivate.Private.BlizzardAuraDisplay
  if data.controlledChildren then
    -- Several auras selected: each aura's own options apply the change; the
    -- shared list only needs the Aura (Modern) keys and glow choices.
    for child in OptionsPrivate.Private.TraverseLeafs(data) do
      if Display.Enabled(child) then
        action.args.start_glow_type.values = {Proc = L["Proc Glow"], buttonOverlay = L["Pulse Glow"]}
        action.args.start_glow_padding = action.args.start_glow_padding or {
          type = "range", control = "WeakAurasSpinBox", name = L["Padding"], order = 10.865,
          min = 0, max = 40, step = 1, width = WeakAuras.normalWidth,
        }
        break
      end
    end
    return
  end
  if not Display.Enabled(data) then return end
  local supported = {header = true, do_sound = true, sound = true, sound_channel = true, sound_path = true, sound_fojji = true, hide_all_glows = true}
  for key, option in pairs(action.args) do
    local when, field = key:match("^(%a+)_(.+)$")
    if (when == "start" or when == "finish") and option.type ~= "header" then
      if field == "do_message" or field:match("^message") then
        option.disabled = true
        option.desc = L["Blizzard controls aura visibility. Use a condition from another trigger to send chat messages."]
      elseif field == "stop_sound" or field == "do_sound_fade" or field:match("^stop_sound_fade") then
        option.hidden = true
      elseif not supported[field] then
        -- Leave active toggles usable so imported settings can be switched off.
        option.disabled = function() return option.type ~= "toggle" or not (data.actions[when] or {})[field] end
        option.desc = L["Not available for secret aura On Show/On Hide. Sound files are supported; live TTS and custom callbacks are not."]
      elseif field == "sound" then
        local values = {}
        for value, title in pairs(OptionsPrivate.Private.sound_types) do
          if value ~= " KitID" then values[value] = title end
        end
        values[" Fojji"] = "FojjiCore recorded voice"
        option.values = values
        option.sorting = OptionsPrivate.Private.SortOrderForValues(values)
      end
    end
  end
  -- On Show / On Hide follow the display: with Show On: Aura(s) Missing the
  -- display appears when the aura is removed, so the sounds swap over
  -- (BlizzardAuraDisplay.lua, RegisterSounds); the tooltip says which.
  for _, when in ipairs({"start", "finish"}) do
    action.args[when .. "_do_sound"].desc = function()
      local trigger = Display.GetSavedTrigger(data)
      local missing = trigger and Display.RawShowOn(trigger) == "showOnMissing"
      local added = (when == "start") ~= (missing == true)
      return L["Play when one of the trigger's exact spell IDs is %s. Works even if Blizzard cannot display the aura. Uses the selected unit and exact spell IDs, excluding ignored IDs; other display filters do not affect sounds."]:format(added and L["added"] or L["removed"])
    end
  end
  -- ForeverAuras (1.3.9): On Stack Gain, a third sound slot (data.actions.stack)
  -- registered with Blizzard's ApplicationsIncreased trigger. The Actions tab's
  -- own get/set split keys at the first underscore, so "stack_sound" reads and
  -- writes data.actions.stack.sound like the On Show / On Hide fields.
  local soundValues = action.args.start_sound.values
  local function stackOn() return (data.actions.stack or {}).do_sound end
  action.args.stack_header = {type = "header", name = L["On Stack Gain"], order = 40.5}
  action.args.stack_do_sound = {
    type = "toggle", width = WeakAuras.normalWidth, name = L["Play Sound"], order = 41,
    desc = L["Play each time one of the trigger's exact spell IDs gains a stack on the selected unit. Blizzard plays it on every stack gained; it cannot wait for a Stack Count filter."],
  }
  action.args.stack_sound = {
    type = "select", width = WeakAuras.normalWidth, name = L["Sound"], order = 41.4,
    itemControl = "WeakAurasMediaSound", values = soundValues,
    sorting = OptionsPrivate.Private.SortOrderForValues(soundValues),
    disabled = function() return not stackOn() end,
  }
  action.args.stack_sound_channel = {
    type = "select", width = WeakAuras.normalWidth, name = L["Sound Channel"], order = 41.5,
    values = OptionsPrivate.Private.sound_channel_types,
    disabled = function() return not stackOn() end,
    get = function() return (data.actions.stack or {}).sound_channel or "Master" end,
  }
  action.args.stack_sound_path = {
    type = "input", width = WeakAuras.doubleWidth, name = L["Sound File Path"], order = 42,
    hidden = function() return (data.actions.stack or {}).sound ~= " custom" end,
    disabled = function() return not stackOn() end,
  }
  action.args.stack_sound_fojji = {
    type = "input", name = "Recorded phrase", width = "full", order = 41.41,
    hidden = function() return (data.actions.stack or {}).sound ~= " Fojji" end,
    disabled = function() return not stackOn() end,
    desc = L["Type a phrase from your FojjiCore voice pack. Only recorded phrases can play."],
  }
  -- Reuse the native unit-glow settings, never the Lua On Show glow action.
  local settings = data.blizzardAuraDisplay
  local function SaveGlow(key, value)
    settings[key] = value
    WeakAuras.Add(data)
    OptionsPrivate.QueueOptionsRefresh(data.id)
  end
  for key, option in pairs(action.args) do
    if key:match("^start_glow_") or key == "start_choose_glow_frame" or key == "start_use_glow_color" then
      option.hidden = true
    end
  end
  local showGlow = action.args.start_do_glow
  showGlow.name = L["Glow Anchored Unit Frame"]
  showGlow.desc = L["Use Unit Frames anchoring in Display. The frame glows while any aura matches your filters and stops automatically. Exact Spell IDs are not required."]
  showGlow.disabled = function() return data.anchorFrameType ~= "UNITFRAME" and not data.actions.start.do_glow end
  showGlow.get = function() return settings.unitGlow or data.actions.start.do_glow or false end
  showGlow.set = function(_, value)
    data.actions.start.do_glow = nil
    SaveGlow("unitGlow", value)
  end
  local fields = {
    glow_type = {"unitGlowType", "proc"}, use_glow_color = {"unitUseGlowColor", true},
    glow_color = {"unitGlowColor", {1, 0.82, 0, 1}}, glow_duration = {"unitGlowDuration", 1},
    glow_XOffset = {"unitGlowX", 0}, glow_YOffset = {"unitGlowY", 0},
  }
  for field, mapping in pairs(fields) do
    local option = action.args["start_" .. field]
    local key, default = mapping[1], mapping[2]
    option.hidden = function() return data.anchorFrameType ~= "UNITFRAME" or not settings.unitGlow end
    option.disabled = function() return not settings.unitGlow or (field == "glow_color" and settings.unitUseGlowColor == false) end
    option.desc = L["Style the glow on the anchored unit frame."]
    option.get = function()
      local value = settings[key]
      if value == nil then value = default end
      if field == "glow_color" then return unpack(value) end
      if field == "glow_type" then return value == "pulse" and "buttonOverlay" or "Proc" end
      return value
    end
    option.set = function(_, value, green, blue, alpha)
      if field == "glow_color" then value = {value, green, blue, alpha}
      elseif field == "glow_type" then value = value == "buttonOverlay" and "pulse" or "proc" end
      SaveGlow(key, value)
    end
  end
  action.args.start_glow_type.values = {Proc = L["Proc Glow"], buttonOverlay = L["Pulse Glow"]}
  action.args.start_glow_duration.name = L["Animation Duration"]
  action.args.start_glow_padding = {
    type = "range", control = "WeakAurasSpinBox", name = L["Padding"], order = 10.865,
    min = 0, max = 40, step = 1, width = WeakAuras.normalWidth,
    desc = L["Extra space around the unit frame. Zero follows its edges."],
    hidden = function() return data.anchorFrameType ~= "UNITFRAME" or not settings.unitGlow end,
    disabled = function() return not settings.unitGlow end,
    get = function() return settings.unitGlowPadding or 0 end,
    set = function(_, value) SaveGlow("unitGlowPadding", value) end,
  }
  action.args.secretSoundNotice = {type = "description", order = 0, width = "full",
    name = L["|cffff2020Blizzard-controlled aura display: only supported actions are available.|r"]}
end

