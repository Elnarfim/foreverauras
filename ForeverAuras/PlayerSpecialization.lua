-- Copyright (C) 2026 ForeverAuras. Part of ForeverAuras, licensed under the GNU GPL v2 (see LICENSE).
-- Player-only load conditions inferred from learned final-tier talent spells.
-- Catalog: Forever beta data from talentsforever.com and Wowhead talent records.
-- See SpecializationData-LICENSE.txt for sources and attribution.
if not WeakAuras.IsLibsOK() then return end
local _, Private = ...
-- Keys describe talent trees, not retail specialization IDs. Include every known
-- rank so learning a higher rank cannot stop an existing aura from loading.
local specializations = {
  {"WARRIOR_ARMS", "WARRIOR", "Arms", "ability_rogue_eviscerate", {12294, 21551, 21552, 21553}}, -- Mortal Strike
  {"WARRIOR_FURY", "WARRIOR", "Fury", "ability_warrior_innerrage", {23881, 23892, 23893, 23894}}, -- Bloodthirst
  {"WARRIOR_PROTECTION", "WARRIOR", "Protection", "ability_warrior_defensivestance", {23922, 23923, 23924, 23925}}, -- Shield Slam
  {"PALADIN_HOLY", "PALADIN", "Holy", "spell_holy_holybolt", {1310911, 1311590, 1311595}}, -- Light's Vigil
  {"PALADIN_PROTECTION", "PALADIN", "Protection", "spell_holy_devotionaura", {20925, 20927, 20928}}, -- Holy Shield
  {"PALADIN_RETRIBUTION", "PALADIN", "Retribution", "spell_holy_auraoflight", {1310735}}, -- Twist of Light
  {"HUNTER_BEAST_MASTERY", "HUNTER", "Beast Mastery", "ability_hunter_beasttaming", {19574}}, -- Bestial Wrath
  {"HUNTER_MARKSMANSHIP", "HUNTER", "Marksmanship", "ability_marksmanship", {1310687, 1310785, 1310786}}, -- Sniper Shot
  {"HUNTER_SURVIVAL", "HUNTER", "Survival", "ability_hunter_swiftstrike", {1310533}}, -- Lacerating Strikes
  {"ROGUE_ASSASSINATION", "ROGUE", "Assassination", "ability_rogue_eviscerate", {1310703}}, -- Venom
  {"ROGUE_COMBAT", "ROGUE", "Combat", "ability_backstab", {13750}}, -- Adrenaline Rush
  {"ROGUE_SUBTLETY", "ROGUE", "Subtlety", "ability_stealth", {1310721}}, -- Thousand Cuts
  {"PRIEST_DISCIPLINE", "PRIEST", "Discipline", "spell_holy_wordfortitude", {10060}}, -- Power Infusion
  {"PRIEST_HOLY", "PRIEST", "Holy", "spell_holy_holybolt", {401859, 1240826, 1240827}}, -- Prayer of Mending
  {"PRIEST_SHADOW", "PRIEST", "Shadow", "spell_shadow_shadowwordpain", {15473}}, -- Shadowform
  {"SHAMAN_ELEMENTAL", "SHAMAN", "Elemental", "spell_nature_lightning", {408490, 1238299, 1238300}}, -- Lava Burst
  {"SHAMAN_ENHANCEMENT", "SHAMAN", "Enhancement", "spell_nature_lightningshield", {425336}}, -- Rage of the Farseer
  {"SHAMAN_RESTORATION", "SHAMAN", "Restoration", "spell_nature_magicimmunity", {408521, 1239242, 1239243}}, -- Riptide
  {"MAGE_ARCANE", "MAGE", "Arcane", "spell_holy_magicalsentry", {12042}}, -- Arcane Power
  {"MAGE_FIRE", "MAGE", "Fire", "spell_fire_firebolt02", {11129}}, -- Combustion
  {"MAGE_FROST", "MAGE", "Frost", "spell_frost_frostbolt02", {11426, 13031, 13032, 13033}}, -- Ice Barrier
  {"WARLOCK_AFFLICTION", "WARLOCK", "Affliction", "spell_shadow_deathcoil", {1316697}}, -- Wrack
  {"WARLOCK_DEMONOLOGY", "WARLOCK", "Demonology", "spell_shadow_metamorphosis", {425464}}, -- Demonic Pact
  {"WARLOCK_DESTRUCTION", "WARLOCK", "Destruction", "spell_shadow_rainoffire", {412758, 1293812, 1293813}}, -- Incinerate
  {"DRUID_BALANCE", "DRUID", "Balance", "spell_nature_starfall", {24858}}, -- Moonkin Form
  {"DRUID_FERAL_COMBAT", "DRUID", "Feral Combat", "ability_racial_bearform", {417141}}, -- Berserk
  {"DRUID_RESTORATION", "DRUID", "Restoration", "spell_nature_healingtouch", {408120, 1238214, 1238215}}, -- Wild Growth
}

-- Populate the usual single/multiple selection control without replacing Player
-- Class, changing imported class/spec IDs, or altering assigned-role detection.
Private.forever_spec_types = {}
Private.forever_specs_sorted = {}
local byKey = {}
local choicesByClass = {}
local FERAL, BEAR, CAT = "DRUID_FERAL_COMBAT", "DRUID_FERAL_BEAR", "DRUID_FERAL_CAT"
local function AddChoice(entry)
  local key, class, name, icon = entry[1], entry[2], entry[3], entry[4]
  byKey[key] = entry
  local className = LOCALIZED_CLASS_NAMES_MALE and LOCALIZED_CLASS_NAMES_MALE[class] or class
  Private.forever_spec_types[key] = "|TInterface\\Icons\\" .. icon .. ":0|t " .. className .. " - " .. name
  Private.forever_specs_sorted[#Private.forever_specs_sorted + 1] = key
  choicesByClass[class] = choicesByClass[class] or {}
  table.insert(choicesByClass[class], entry)
end
for _, entry in ipairs(specializations) do
  AddChoice(entry)
  if entry[1] == FERAL then
    AddChoice({BEAR, "DRUID", "Feral Bear", "ability_racial_bearform"})
    AddChoice({CAT, "DRUID", "Feral Cat", "ability_druid_catform"})
  end
end

local function KnownByPlayer(spellID)
  -- Query player spell knowledge, including passives; do not inspect pet spells,
  -- buffs or CDM frames. Unavailable/restricted results do not match.
  local api = C_SpellBook and C_SpellBook.IsSpellKnown or IsPlayerSpell or IsSpellKnown
  if not api then return false end
  local ok, known = pcall(api, spellID)
  if not ok or (issecretvalue and issecretvalue(known)) then return false end
  return known == true
end

-- The trees of a class, in talent tab order (the catalog lists them that way).
local treesByClass = {}
for _, entry in ipairs(specializations) do
  treesByClass[entry[2]] = treesByClass[entry[2]] or {}
  table.insert(treesByClass[entry[2]], entry)
end

local function Readable(value)
  return value ~= nil and not (issecretvalue and issecretvalue(value))
end

-- Forever 1.60 draws its talent trees with the Traits system: one trait tree
-- per class holding every talent as a node, with no tabs, names or sub trees.
-- The three classic trees are the three bands of node columns (posX), left
-- to right in the catalog's tab order; a band's points are the purchased
-- ranks of its nodes. Returns the bands as tabs, or nil when the data is
-- not there (no config yet, secret values, or not three bands).
local function TraitPoints(trace)
  if not (C_ClassTalents and C_ClassTalents.GetActiveConfigID and C_Traits and C_Traits.GetConfigInfo
    and C_Traits.GetTreeNodes and C_Traits.GetNodeInfo) then return nil end
  local ok, configID = pcall(C_ClassTalents.GetActiveConfigID)
  if not ok or not Readable(configID) or type(configID) ~= "number" then return nil end
  local okInfo, info = pcall(C_Traits.GetConfigInfo, configID)
  local treeID = okInfo and type(info) == "table" and type(info.treeIDs) == "table" and info.treeIDs[1]
  if not Readable(treeID) or type(treeID) ~= "number" then return nil end
  local okNodes, nodes = pcall(C_Traits.GetTreeNodes, treeID)
  if not okNodes or type(nodes) ~= "table" or #nodes == 0 then return nil end
  local columns, xs = {}, {}
  for index, nodeID in ipairs(nodes) do
    if trace then trace.nodes = index end
    local okNode, node = pcall(C_Traits.GetNodeInfo, configID, nodeID)
    if okNode and type(node) == "table" and Readable(node.posX) and type(node.posX) == "number" then
      local ranks = Readable(node.ranksPurchased) and tonumber(node.ranksPurchased) or 0
      if not columns[node.posX] then columns[node.posX] = 0; xs[#xs + 1] = node.posX end
      columns[node.posX] = columns[node.posX] + ranks
    end
  end
  if #xs < 3 then return nil end
  table.sort(xs)
  -- Columns of one tree sit one step apart; a gap of more than two steps
  -- starts the next tree.
  local step
  for i = 2, #xs do
    local gap = xs[i] - xs[i - 1]
    if gap > 0 and (not step or gap < step) then step = gap end
  end
  if not step then return nil end
  local tabs = {{spent = columns[xs[1]]}}
  for i = 2, #xs do
    if xs[i] - xs[i - 1] > step * 2 then tabs[#tabs + 1] = {spent = 0} end
    tabs[#tabs].spent = tabs[#tabs].spent + columns[xs[i]]
  end
  if #tabs ~= 3 then return nil end
  return tabs
end

-- Points spent per talent tab, or nil when the client cannot say (no talent
-- API, or secret values). Modern clients answer through C_SpecializationInfo;
-- the classic global returns the points as its fifth value; Forever 1.60
-- through its trait tree (TraitPoints).
local function TalentPoints(trace)
  local count = C_SpecializationInfo and C_SpecializationInfo.GetNumTalentTabs and C_SpecializationInfo.GetNumTalentTabs()
    or GetNumTalentTabs and GetNumTalentTabs()
  if not Readable(count) or type(count) ~= "number" or count == 0 then return TraitPoints(trace) end
  local points = {}
  for tab = 1, count do
    local spent, name
    if C_SpecializationInfo and C_SpecializationInfo.GetTalentTabInfo then
      local ok, info = pcall(C_SpecializationInfo.GetTalentTabInfo, tab)
      if ok and type(info) == "table" then spent, name = info.pointsSpent, info.name end
    elseif GetTalentTabInfo then
      local ok, a, b, c, d, e = pcall(GetTalentTabInfo, tab)
      if ok then
        if type(a) == "string" then spent, name = c, a else spent, name = e, b end
      end
    end
    if not Readable(spent) or type(spent) ~= "number" then return nil end
    points[tab] = {spent = spent, name = Readable(name) and name or nil}
  end
  -- ForeverAuras (1.3.9): Forever 1.60 still answers the classic API with one
  -- tab named after the class and no points (seen: "tab 1: Rogue, 0 points"
  -- on a 8/35/0 rogue); the talents live in the trait tree, which is read
  -- instead. Without a readable trait tree the single tab is of no use either.
  local total = 0
  for _, info in ipairs(points) do total = total + info.spent end
  if #points < 2 or total == 0 then return TraitPoints(trace) end
  return points
end

local function SpecializationPoints()
  if not (Private.HitchCounting and Private.HitchCounting() and Private.StartProfileSystem
    and Private.StopProfileSystem and Private.HitchCount) then return TalentPoints() end
  local trace = {nodes=0}
  Private.StartProfileSystem("specialization talent points")
  local ok, points = pcall(TalentPoints,trace)
  Private.StopProfileSystem("specialization talent points")
  -- Pinned with the shift diagnostics even on crowded frames. The event
  -- which invalidated the specialization cache can also be unrelated to form.
  Private.HitchCount("shapeshift: specialization trait node reads (all causes)",trace.nodes)
  if not ok then error(points,0) end
  return points
end

-- The chosen specialization: the tree with 21 or more points, and the most
-- points when several qualify (ties go to the earlier tab). Without readable
-- talent data, the tree whose final talent is known (any rank) stands in.
-- Reading the trait tree allocates a table per node, and every load scan
-- asks for the specialization twice per aura with a Specialization load
-- condition (UNIT_FLAGS scans run throughout combat: 46 ms and 17 MB per
-- scan on a full UI). The answer is kept until talents can have changed.
local specCache = {valid = false, value = nil}

local function PublicUnitResult(query, ...)
  local ok, value = pcall(query, ...)
  if ok and not (issecretvalue and issecretvalue(value)) and type(value) == "boolean" then
    return value
  end
end

-- A raid slot can be the player. A missing slot or a restricted comparison
-- leaves the event ambiguous, so player-only handlers still refresh.
function Private.SpecializationEventUnit(unit)
  if (issecretvalue and issecretvalue(unit)) or type(unit) ~= "string" then return "unknown" end
  if unit == "player" then return "player" end
  local same = PublicUnitResult(UnitIsUnit, unit, "player")
  if same then return "player" end
  if same == false and PublicUnitResult(UnitExists, unit) and PublicUnitResult(UnitExists, "player") then
    return "other"
  end
  return "unknown"
end

local specEvents = CreateFrame("Frame")
for _, event in ipairs({"SPELLS_CHANGED", "PLAYER_TALENT_UPDATE", "CHARACTER_POINTS_CHANGED", "PLAYER_ENTERING_WORLD",
  "TRAIT_CONFIG_UPDATED", "TRAIT_CONFIG_CREATED", "ACTIVE_TALENT_GROUP_CHANGED", "PLAYER_LOGIN",
  "ACTIVE_COMBAT_CONFIG_CHANGED", "PLAYER_SPECIALIZATION_CHANGED", "PLAYER_REGEN_ENABLED"}) do
  pcall(specEvents.RegisterEvent, specEvents, event)
end
specEvents:SetScript("OnEvent", function(_, event, unit)
  if event == "PLAYER_SPECIALIZATION_CHANGED" and Private.SpecializationEventUnit(unit) == "other" then return end
  specCache.valid = false
end)

local function ComputeSpecialization()
  local _, class = UnitClass("player")
  if not Readable(class) then return nil end
  local trees = treesByClass[class]
  if not trees then return nil end
  local points = SpecializationPoints()
  if points then
    local best, bestPoints
    for tab, info in ipairs(points) do
      local entry = trees[tab]
      -- A tab named like a tree takes that tree, whatever its index.
      if info.name then
        for _, candidate in ipairs(trees) do
          if candidate[3] == info.name then entry = candidate end
        end
      end
      if entry and info.spent >= 21 and (not bestPoints or info.spent > bestPoints) then
        best, bestPoints = entry[1], info.spent
      end
    end
    -- ForeverAuras (1.3.9): no tree at 21 points (or points the client could
    -- not attribute): the known final talent decides, as without talent data.
    if best then return best end
  end
  for _, entry in ipairs(trees) do
    for _, spellID in ipairs(entry[5]) do
      if KnownByPlayer(spellID) then return entry[1] end
    end
  end
  return nil
end

function Private.ExecEnv.ForeverSpecialization()
  if not specCache.valid then
    specCache.value = ComputeSpecialization()
    specCache.valid = true
  end
  return specCache.value
end

local feralBuild
-- The active trait scan has already resolved the rank. An unavailable node
-- leaves the build unknown. Zero purchased points is a positive Cat result.
function Private.UpdateFeralBuild(hasThickHide)
  local build
  if hasThickHide ~= nil then build = hasThickHide and BEAR or CAT end
  if feralBuild ~= build then
    feralBuild = build
    specCache.valid = false
    Private.ScanForLoads(nil, "FA_FERAL_BUILD_UPDATE")
  end
end

function WeakAuras.GetPlayerFeralBuild()
  if Private.ExecEnv.ForeverSpecialization() == FERAL then return feralBuild end
end

-- These selections belong to the aura test only. Real talent detection and
-- spellbook queries keep working if the character learns something mid-test.
local testSpec
local manualSpells

local function ApplySpecTest(key, knowAll, manual)
  local env = Private.ExecEnv
  if key == testSpec and knowAll == (env.testSpecTalents ~= nil) and manual == manualSpells then return true end
  local refreshKnowledge = env.testSpecSpells or knowAll or manual
  local spells, talents
  if knowAll then
    spells, talents = Private.GetSpecTestKnowledge((key == BEAR or key == CAT) and FERAL or key)
    if not spells or not talents then return false end
    if key == CAT then spells[16929], talents[129602] = nil, nil end
    if manual then
      for id in pairs(manual) do spells[id] = true end
    end
  else
    spells = manual
  end
  testSpec, manualSpells = key, manual
  env.testSpecSpells, env.testSpecTalents = spells, talents
  if refreshKnowledge then
    Private.ScanForLoads(nil, "FA_TEST_SPELL_KNOWLEDGE")
    Private.ScanEvents("FA_TEST_SPELL_KNOWLEDGE")
  else
    Private.ScanForLoads(nil, "FA_TEST_SPECIALIZATION")
  end
  return true
end

function Private.SetTestSpecialization(name)
  local print = WeakAuras.prettyPrint or print
  if not WeakAuras.IsLoginFinished() then
    print("Try again once your auras have finished loading.")
    return
  end
  if name == "off" then
    ApplySpecTest(nil, false)
    if Private.ClearTestSpellCooldown and Private.ClearTestSpellCooldown() then
      print("Spec, spell and cooldown tests off.")
    else
      print("Spec and spell tests off. Auras use your real specialization and spells.")
    end
    return
  end
  if name == "knowall off" then
    ApplySpecTest(testSpec, false, manualSpells)
    print("Class spell and talent test off." .. (manualSpells and " Your /fa know spells are still set." or ""))
    return
  end
  if name == "knowall" then
    local key = testSpec or Private.ExecEnv.ForeverSpecialization()
    if not key then
      print("Choose a tree first with /fa spec <name>, then use /fa spec knowall.")
    elseif ApplySpecTest(key, true, manualSpells) then
      print(("Testing %s with regular class spells and this tree's talents. Use /fa spec off or /reload to end the test."):format(byKey[key][3]))
    else
      print("There is no spell list for that tree.")
    end
    return
  end

  local _, class = UnitClass("player")
  local trees = Readable(class) and choicesByClass[class]
  if not trees then
    print("Could not read your class. Try /fa spec again in a moment.")
    return
  end
  local choices = {}
  for _, entry in ipairs(trees) do
    if name == entry[3]:lower() then
      local knowAll = Private.ExecEnv.testSpecTalents ~= nil
      if not ApplySpecTest(entry[1], knowAll, manualSpells) then
        print("There is no spell list for that tree. Use /fa spec knowall off first.")
      elseif knowAll then
        print(("Testing %s with regular class spells and this tree's talents until /fa spec off or /reload."):format(entry[3]))
      else
        print(("Testing %s for aura loading until /fa spec off or /reload."):format(entry[3]))
      end
      return
    end
    choices[#choices + 1] = entry[3]
  end
  print(("Use /fa spec <name>. Your choices are %s."):format(table.concat(choices, ", ")))
end

function Private.TestKnownSpell(input)
  local print = WeakAuras.prettyPrint or print
  if input == "" then
    local ids = {}
    if manualSpells then
      for id in pairs(manualSpells) do ids[#ids + 1] = id end
      table.sort(ids)
    end
    print("Spell IDs added for testing: " .. (#ids > 0 and table.concat(ids, ", ") or "none"))
    print("Use /fa know <spell ID> to add one. /fa know off clears this list.")
    return
  end
  if not WeakAuras.IsLoginFinished() then
    print("Try again once your auras have finished loading.")
    return
  end
  local knowAll = Private.ExecEnv.testSpecTalents ~= nil
  if input == "off" then
    ApplySpecTest(testSpec, knowAll, nil)
    print("Cleared the spells added with /fa know." .. (knowAll and " The class spell and talent test is still on." or ""))
    return
  end
  local id = input:match("^%d+$") and tonumber(input)
  if not id or id < 1 or id >= 2^31 or not C_Spell.DoesSpellExist(id) then
    print("Enter a spell ID that exists in this game, for example /fa know 2061.")
    return
  end
  if not (manualSpells and manualSpells[id]) then
    local updated = {}
    if manualSpells then
      for previous in pairs(manualSpells) do updated[previous] = true end
    end
    updated[id] = true
    ApplySpecTest(testSpec, knowAll, updated)
  end
  print(("Testing spell %d as learned until /fa know off or /reload."):format(id))
end

-- "/fa spec": what the client reports per talent tab, and the tree chosen,
-- for reports of a specialization not being recognised.
function Private.PrintSpecialization()
  local print = WeakAuras.prettyPrint or print
  local _, class = UnitClass("player")
  print(("Class: %s"):format(tostring(class)))
  local modernCount = C_SpecializationInfo and C_SpecializationInfo.GetNumTalentTabs and C_SpecializationInfo.GetNumTalentTabs()
  local classicCount = GetNumTalentTabs and GetNumTalentTabs()
  print(("Talent tabs: C_SpecializationInfo=%s, GetNumTalentTabs=%s, active group=%s"):format(tostring(modernCount), tostring(classicCount),
    tostring(GetActiveTalentGroup and GetActiveTalentGroup() or C_SpecializationInfo and C_SpecializationInfo.GetActiveSpecGroup and C_SpecializationInfo.GetActiveSpecGroup())))
  local count = tonumber(modernCount) or tonumber(classicCount) or 0
  for tab = 1, count do
    if C_SpecializationInfo and C_SpecializationInfo.GetTalentTabInfo then
      local ok, info = pcall(C_SpecializationInfo.GetTalentTabInfo, tab)
      if ok and type(info) == "table" then
        print(("  tab %d (C_SpecializationInfo): name=%s pointsSpent=%s id=%s"):format(tab, tostring(info.name), tostring(info.pointsSpent), tostring(info.id)))
      else
        print(("  tab %d (C_SpecializationInfo): %s"):format(tab, ok and type(info) or ("error " .. tostring(info))))
      end
    end
    if GetTalentTabInfo then
      local ok, a, b, c, d, e = pcall(GetTalentTabInfo, tab)
      print(("  tab %d (GetTalentTabInfo): %s, %s, %s, %s, %s"):format(tab, tostring(a), tostring(b), tostring(c), tostring(d), tostring(e)))
    end
  end
  local okC, configID = pcall(function() return C_ClassTalents and C_ClassTalents.GetActiveConfigID and C_ClassTalents.GetActiveConfigID() end)
  print(("Trait config: %s"):format(okC and tostring(configID) or ("error " .. tostring(configID))))
  local points = TalentPoints()
  if points then
    for tab, info in ipairs(points) do print(("  read: tab %d %s = %d points"):format(tab, tostring(info.name), info.spent)) end
  else
    print("  points unreadable: falling back to known final talents")
  end
  print(("Specialization: %s"):format(tostring(Private.ExecEnv.ForeverSpecialization())))
  if testSpec then
    print(("Aura loading is testing %s until /fa spec off or /reload."):format(byKey[testSpec][3]))
    if Private.ExecEnv.testSpecTalents then
      print("Spell and talent checks are also in test mode. Use /fa spec knowall off to test the tree alone.")
    else
      print("Use /fa spec knowall to include regular class spells and this tree's talents.")
    end
  else
    print("To test a different specialization for aura loading, use /fa spec <name>.")
  end
  if manualSpells then print("Individual spell IDs are also being tested. Use /fa know to list them.") end
end

local function CurrentLoadTree()
  if testSpec == BEAR or testSpec == CAT then return FERAL, testSpec end
  local tree = testSpec or Private.ExecEnv.ForeverSpecialization()
  if tree == FERAL then
    if testSpec then
      if Private.ExecEnv.testSpecTalents then return FERAL, BEAR end
      return FERAL, WeakAuras.GetPlayerFeralBuild()
    end
    return FERAL, feralBuild
  end
  return tree
end

function Private.ExecEnv.IsForeverSpecialization(key)
  if not byKey[key] then return false end
  local tree, build = CurrentLoadTree()
  return tree == key or build == key
end

-- Multi selection: green (true) trees load the aura, red (false) trees keep
-- it from loading. With only red trees, every other tree loads.
function Private.ExecEnv.ForeverSpecLoad(positive, negative)
  local current, build = CurrentLoadTree()
  if negative[current] or negative[build] then return false end
  -- ForeverAuras (1.4.53): only a Feral Druid whose build cannot be read is
  -- held back. A character with no tree yet is not Feral, so a red Bear or
  -- Cat no longer keeps its displays from loading (1.4.52 unloaded them).
  if not build and current == FERAL and (negative[BEAR] or negative[CAT]) then return false end
  if next(positive) then return positive[current] == true or positive[build] == true end
  return next(negative) ~= nil
end
