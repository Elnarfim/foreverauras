# Changelog
## VERSIONS
## 1.4.85
Performance:
- Spread the work at the end of a fight across frames instead of doing it all at once
- Do less work in the frame a fight starts, especially when you pull with a cast
- Combine repeated global cooldown icon updates in the same frame
- Use less memory in small groups by preparing icons for the group you are in
- Make countdown texts and range checks cheaper

Aura (Modern):
- Combine Total Duration with Stack Count and Remaining Time
- Enter several lengths ("10 20") or a span ("10-20") for Total Duration
- Use several Remaining Time glows on one icon

Fixes:
- Fix cooldown icons staying on cooldown when the spell became ready just as combat ended
- Fix false Ready alerts for spells you never cast, when their aura loaded during a fight
- Fix Missing reminders with Ignore Dead showing on dead group members
- Fix Total Duration filters missing some group members in the first fight
- Fix glows that should turn off at a set Remaining Time staying lit
- Fix an error in one display holding up the displays after it
- Fix missing FojjiCore dungeon map pictures in the icon picker

Notes:
- When more than five people join during a fight, their icons can take a moment longer to show

## 1.4.81
- Fix "Aura list pacing stopped" and icons that got stuck when a new fight starts right after the last one
- Fix Show On Missing icons staying hidden for a whole fight when it starts right after a loading screen or a layer change

## 1.4.79
Performance:
- Do much less work in a single frame when entering and leaving combat
- Share aura checks between Smart Group icons on raid frames, including icons that only load in combat
- Prepare combat-only raid frame icons before the fight starts
- Spread updates across frames when the raid roster changes
- Make custom code and load condition checks cheaper

Aura (Modern):
- Show icons right after logging in or reloading instead of a few seconds later
- Attach icons to their unit frame or nameplate when Maximum auras is set to 1

Notes:
- After editing a Smart Group on raid frames, reload once to get the full performance gain

## 1.4.78
- Fix the options window not opening on the first click after logging in
- Fix displays freezing when the options window failed to open

## 1.4.77
Performance
- Spread aura updates across frames when entering and leaving combat
- Share more aura checks across player, target and focus rows
- Reduce repeated raid frame and glow updates after combat
- Stop retrying updates for departed group members and removed nameplates
- Avoid repeated friend list scans during bursts of Battle.net updates

Aura (Modern):
- Keep centered rows aligned when Remaining Time icons are hidden
- Keep reminder timers aligned after hiding and restoring the UI in combat
- Restore matching reminder timers after a battle resurrection
- Keep other Missing icons visible when a reminder unloads in combat

Fixes
- Fix a login error when another class's aura is used as an anchor
- Fix a blank Trigger tab on displays with glow conditions
- Prevent Pixel Glow and AutoCast Glow errors when frame sizes are restricted
- Fix preview animation errors when displays unload in combat

## 1.4.75
Aura (Modern):
- Keep compatible player rows sharing scans after spell ID edits and pack updates
- Preserve shared scans when resizing the window or changing UI scale
- Keep icons updating during a combat resize and realign rows after combat

Imports:
- Restore missing Modern icons when combat interrupts a pack update
- Prevent late clicks from changing submitted import choices
- Stop older imports from overwriting a newer preview

Clones:
- Hide old clones when rebuilding an aura
- Clear stale custom text when reusing a clone

Performance:
- Reduce setup work for Smart Group and nameplate auras
- Skip redundant updates for unchanged single-trigger clones
- Reduce temporary memory use for timers, Dynamic Groups and roster updates
- Release unused import and history data sooner

## 1.4.74
Aura (Modern):
- Share aura scans across more Smart Group trackers with 2 to 8 spells
- Share scans across compatible player rows with different caster filters
- Share scans across raid-frame icons with matching class filters
- Show icons and glows in Dynamic Groups using Group by Frame on unit frames
- Fix reverse sorting in shared buff grids

Options:
- Fix missing icons when combat interrupts a spell ID edit
- Restore aura previews when reopening the editor
- Fix blocked actions when a previewed icon loads in combat

Performance:
- Reduce setup work for Smart Group icons
- Skip unnecessary condition and trigger updates when auras load or unload
- Free expired clone data and unused spell cooldown data sooner

## 1.4.73
- Share buff scans across more Smart Group trackers, including rows with rectangular icons
- Keep sharing when compatible icons use different text sizes or omit the caster name
- Fix shared tracking falling back to separate scans when icon size or UI scale changes during setup

## 1.4.71
Aura (Modern):
- Improve shared buff tracking after reloading inside an instance
- Restore shared Buff Tracker scans when the group reforms
- Share buff scans between compatible Smart Group icons and raid-frame reminders

Performance:
- Spread Smart Group setup across frames when entering a raid
- Skip unnecessary buff refreshes when repositioning raid-frame reminders after combat

## 1.4.69
Aura (Modern):
- Restore buff sharing for eligible rows with outdated group class settings
- Fix delayed icons after a display change when text measurement fails

Performance:
- Avoid redundant raid frame aura refreshes when leaving combat
- Reduce work when finding unit frames in large UIs
- Reuse group member names and class colours when changing zones

## 1.4.68
Aura (Modern):
- Fix a freeze when logging in or entering an instance with a group spell tracker

## 1.4.67
Spell Cooldowns:
- Enable cooldown pings by default on supported spell icons

Aura (Modern):
- Fix missing debuff icons when nameplates are reused in combat
- Stop tracking departed enemies while the editor is open

Performance:
- Create fewer frames when loading nameplate icons
- Skip unnecessary layout updates when nameplates disappear
- Reduce repeated target checks in Unit Characteristics triggers

## 1.4.66
Aura (Modern):
- Fix missing Total Duration = 0 bars at some UI scales
- Update permanent aura lists after UI scale or resolution changes
- Fix row clipping when alerts appear above a capped list
- Improve setup warnings and recovery for permanent aura lists

Performance:
- Create fewer frames when loading named group bars
- Skip redundant raid roster lookups on player health updates

## 1.4.65
Performance:
- Share buff checks per player in compatible Smart Group rows while keeping spell priority
- Skip duplicate buff checks for some Show Always reminders

Aura (Modern):
- Hide icons when the game refuses a Total Duration or Remaining Time filter

## 1.4.64
Highlights
- Player names in text can be shown as first name, surname or full name, with class colour
- Glows, borders and "Any of" conditions on Aura (Modern) displays behave as configured
- Less work when combat ends and when the options are closed

Names:
- Add Name Format (Default, First Name, Surname, Full Name) and class colour for player names in text
- Apply it to cast source and target, Aura (Legacy) caster and unit, Health, Power, Unit Characteristics, Threat and player GUIDs
- Fix an Aura (Legacy) caster name staying on the previous group member
- Fix Smart Group name filters missing players whose surname is returned separately
- Give a newly typed %unit the same class colour default as %1.unit

Aura (Modern):
- Keep Unit Count and Match Count rules removable after another filter is enabled
- Keep hover explanations when bars and icons are selected together
- Fix a Remaining Time glow showing without its icon
- Fix "Any of" becoming always true when only Aura Active is left
- Fix a condition being unable to show a border that starts hidden
- A glow condition on Remaining Time with an unsupported comparison no longer stays on permanently

Performance:
- Stop creating highlight frames for displays that have no conditions
- Skip repeated permission checks while condition changes wait for combat to end
- Reuse unavailable-member checks within one combat-exit pass
- Keep shared grid readers when the options are closed before the list has finished loading
- Let a shared grid lay out once and recheck before falling back to separate readers
- Keep a shared target grid across leaving and re-entering an instance
- Use the faster raid-frame lookup when restrictions lift as well as at the end of combat

## 1.4.63
Aura (Modern)
- Bars: list group members by name
- Total Duration: 0 selects permanent buffs and debuffs
- Group buff bars: add Unit Count == 0
- Bars: more anchor choices, including Icon Left

Text
- Cast: target name formats and class colour

Options
- Icon picker: find raid spells by name
- Encounter ID and Zone ID: list Forever raid IDs on hover
- Grey out options that can't combine, with the reason on hover
- Fix Modern bar previews and editor recovery

Performance
- Less work entering and leaving combat
- Fewer aura reads for player and pet buff rows

## 1.4.62
- Tooltip on Mouseover now also works for icons inside a Modern Aura Group row, and can be ticked on the group or on a single icon.
- A Modern icon can now use Stack Count and Remaining Time together (single unit, Aura(s) Found).
- Fixed a cooldown icon that could stay grey after a reload although the spell was ready.

## 1.4.60
- Updated Korean translation (thanks to Elnarfim)
- Updated French translation (thanks to Firnael)

## 1.4.59
- Reduced stutter when entering combat
- Faster login: auras for other classes are no longer set up until you open the options
- Rows of personal buff icons that grow to the left now use far less work and memory
- Missing-debuff reminders on your target use less work
- Opening the options for the first time does less work
- Reduced memory use for group buff auras

## 1.4.58
- Reduced memory use when checking specialization load conditions
- Reduced memory use when looking up spell information

## 1.4.57
- Fixed the target debuff tracker quietly going back to one reader per icon after a loading screen. It now returns to a single shared reader once the game's restrictions clear.
- Fixed a Lua error when a target debuff icon unloaded in combat, which could leave the remaining icons half switched over.
- Fixed a whole-group reminder icon keeping a partly attached clipping window if the game refused a step during setup.

## 1.4.56
- Shifting forms is lighter: less repeated work in the bar layout, form checks, spellbook checks and Cooldown Manager lookups.

## 1.4.55
- Fixed the Druid UI dropping to caster bars after a power shift. The game reports "no form" after recasting the form you are in; Bear and Cat are now recognized from the rage or energy bar

## 1.4.54
- Target debuff icons are much lighter: one shared reader for the whole row instead of one per icon
- Fixed errors from the grey "not on target" icon inside instances
- Fewer name lookups for group displays when the roster changes
- Removed the warning triangle and info badges that appeared on Modern Aura rows and Dynamic Groups
- Removed the "Cooldown Manager marks these entries as unknown" text from the Trigger tab

## 1.4.53
- Fixed displays not loading on a Druid with no specialization when Feral Bear or Feral Cat was set to "never load"

## 1.4.51
- Entering and leaving combat is smoother when you use Aura (Modern) buff displays. Rows and grids of your own buff icons now read your buffs once, where each icon used to read them separately.
- Opening and closing the options window no longer undoes that until the next reload.
- "Aura(s) Missing" reminders in a centered Modern row do less work while they are showing.
- Fixed a cooldown "ready" alert that could fire twice after a spell changed rank or was replaced by another spell.
- Fixed old cooldown checks being left running after such a change.

## 1.4.50
- Auras set to load by raid size now load in Forever's new raids, including the 10 player Barrow Deeps.

## 1.4.49
- Auras set to load in a 20 Man Raid now load inside Mount Hyjal

## 1.4.48
- Party and raid aura rows do less work when entering or leaving combat
- Raid-frame buff reminders use less temporary memory when the roster or assigned roles change
- Spell-known load checks now reuse lookups for player and pet spells

## 1.4.46
- UNIT_FLAGS no longer causes multiple refreshes on smart group triggers

## 1.4.45
- Less work when you change target, when a group member goes out of range or disconnects, and when you leave combat, most noticeable with many auras loaded
- Member name text on group icons has new options: name format, realm, shortening and class colour
- Caster name text can be class coloured and can show the realm
- The unit text (%unit) now works on group debuff icons, next to the member name
- Selecting a group icon display in the options shows its preview again

## 1.4.44
- Group Debuff rows on the screen no longer show slots for pets that don't exist

## 1.4.43
- Aura (Modern) buff icons can now watch your whole Smart Group, Party or Raid
- Group buff icons follow the Ignore Self, class and name filters, and can include pets
- Auto-Clone group icons can show who cast the buff
- Group debuff rows on the screen can now use Aura(s) Missing and Always, with one slot per member
- Debuff icons for group members can show the member's name with %unitName

## 1.4.41
- Fixed an Always display with Auto-Clone ticked showing only one icon because of an unused filter on a neighboring display
- Fixed copying, pasting or updating an aura changing its Auto-Clone setting

## 1.4.40
- Auto-Clone now works with Show On: Always. Tick it to show every match, with a placeholder when there are none. It is off by default, so existing displays are unchanged.
- Auto-Clone can be turned off for a single display inside a Modern Aura Group, so it shows one aura.
- Debuff and buff lists with no spells selected now preview up to three icons with Auto-Clone on, and one with it off.
- The Auto-Clone box is hidden when Show On is set to Aura(s) Missing.

## 1.4.38
- Group icons in the ForeverAuras list now always show the same way, instead of some being covered by a border.

## 1.4.37
- Optimizations

## 1.4.36
- Nameplate buff and debuff displays use less memory

## 1.4.35
- Further addon-wide optimizations.

## 1.4.34
- Fixed a stray icon appearing where another icon used to be after using the editor.
- Fixed an icon that was hidden during combat sometimes being handed to another display while still on screen.
- Spell icons that grey out when you lack mana, energy or rage do less work on each update.
- Displays use less memory each time they update.

## 1.4.33
- Found original WeakAuras memory leaks, and improved them
- Wand users: spell cooldown icons no longer redo their timers on nearly every update
- Buff displays that ignore dead, offline or out-of-range players no longer make every other display react to health changes
- Item count displays only look up their icon and name when they have something to show
- Spell cooldown tracking makes fewer checks during the global cooldown
- Custom events sent between auras use less memory

## 1.4.31
- Smoother gameplay in battlegrounds and large groups
- Less stutter when players join or leave your group
- Less stutter when leaving combat

## 1.4.28
- The background search for unit frames does less work between frames.

## 1.4.27
- Raid-frame auras do less repeated work on roster, role and name updates, and still follow players who change position
- Textures that use a game atlas now draw correctly on Aura (Modern) displays

## 1.4.26
- Compatibility fix for EllesmereUI

## 1.4.25
- Slightly less work when combat ends: combat-only auras are no longer asked to switch off more than once

## 1.4.24
- Faster login and reload: fewer repeated checks while your auras load.
- Fixed auras sometimes showing the wrong state when combat starts just as login or a reload finishes.
- Party and raid buff displays do less work when enemy nameplates appear.
- Fixed memory slowly building up over long sessions from auras that create many short-lived copies.

## 1.4.23
- Icons that show a spell's cooldown and glow from a Cooldown Manager buff now keep the spell's own picture and timer while the buff is up
- That glow can now be set to turn off while the spell itself is on cooldown

## 1.4.22
- Fixed target debuff icons from the Cooldown Manager sometimes showing no countdown, including in dungeons and raids
- Fixed those icons sometimes showing the previous enemy's remaining time after switching targets
- Fixed low-time glows and colour changes on those icons sometimes firing early after switching target
- Auras that track a debuff by spell name now update correctly when you switch target quickly.

## 1.4.21
- Fixed CDM Buff/Debuffs rarely not displaying the duration correctly.

## 1.4.20
- Selecting a master group in the options window now previews the unloaded auras inside its subgroups, the same as selecting each subgroup directly.
- Auto-Clone now works on Aura (Modern) displays: off shows one matching aura, on shows several up to your Maximum auras.
- An aura using Cooldown Manager entries with Auto-Clone off now shows one icon that follows the active buff or debuff, instead of sometimes showing an extra one.
- Fixed icons in a centered Modern Aura Group with a limit sometimes not appearing in the next fight.
- An Aura (Modern) display with a Stack Count filter now previews as a single display instead of one copy per spell ID.
- When Auto-Clone or Maximum auras is locked, the options now say why and how to unlock it.
- Changing Progress Source on the Display tab now updates the available settings straight away, without a reload.
- Many warnings and help texts in the options have been rewritten in plain, shorter language.

## 1.4.19
- Selecting an aura or group that isn't loaded on your current character now shows its preview in the options window.
- Selecting a member of a centered Modern Aura Group in the options window no longer shifts the previewed row sideways.

## 1.4.18
- Fixed a Modern Aura Group sometimes losing its position between pulls while the game continued to restrict aura information.
- Bar ticks have a new "Force pixel perfect scale" option, so a tick can stay exactly one pixel wide on a scaled bar.
- Fixed Spell Usable icons sometimes showing that a spell could be cast when only a lower rank was affordable. Usability now follows the selected rank and spell override settings.

## 1.4.16
- Spell cooldown icons set to Show Always now keep their picture when the game withholds cooldown timing
- Fixed Modern icons, bars, texts and group members sometimes staying blank when combat started right after closing the options window
- Fixed a Modern Show Always icon sometimes losing its "missing" picture when restrictions began just as the options window closed
- Fixed a half-transparent Modern Show Always icon drawing its live icon fainter than its "missing" picture
- Fixed leftover frames after changing a Modern icon from Always to Aura(s) Found in the options
- Cooldown Ready alerts are more accurate
- Action icons update more reliably when the game reports a spell's cooldown twice in the same moment
- Removing a trinket or other equipped item no longer makes equipment cooldown displays refresh over and over
- Small efficiency improvements

## 1.4.15
- Fixed the game slowly getting heavier during a session after browsing aura groups in the options window
- Reduced the work done when many enemy nameplates appear at once, and spread the remaining setup over a few frames to soften the stutter on big pulls
- Fixed "weapon enchant missing" icons sometimes showing wrongly after a loading screen, resurrection or reload while the enchant was still active. (Thanks to yusufdanis for the report and fix)
- Small efficiency improvements for buff, debuff and personal resource auras

## 1.4.14
- Modern Aura Groups that show your own buffs can now share their buff tracking between the icons in a row.
- Significant performance optimization

## 1.4.13
- Fixed combo point displays showing the previous target's points after switching or clearing your target. Combo points now follow your current target. (Thanks protella)
- Fixed an error that could appear in combat when an aura with a glow showed. (Thanks Michael)

## 1.4.12
- ForeverAuras now uses official LibSpecialization

## 1.4.10
- Spell cooldown tracking now does less repeated work behind the scenes, including during combat

## 1.4.9
- Fixed icons in Modern Aura Groups sometimes missing their border the first time a buff appeared after a reload.
- Fixed icons in centered Modern Aura Groups missing their border when you reloaded with the buff already active. They now sort themselves out a few seconds after loading. If you reload in the middle of a fight, this happens when the fight ends.
- Fixed a small gap between icons in scaled groups that grow to the right.
- Shaman: totem icons now show in combat, including all four totems placed by Call of the Elements.
- Less stutter when entering and leaving combat, and when many enemy nameplates disappear at once.

## 1.4.8
- Modern Aura Groups: this version is mostly fixes for how icons line up in a row.
- Fixed a wide empty space appearing in a row right after importing a group. Before, it stayed until you reloaded.
- Fixed the icon picture sticking out one pixel past its border on scaled groups.
- Fixed centered rows with spacing 0 showing a small gap, or one squashed icon, with some numbers of icons.
- Fixed groups on the old layout with spacing 0 showing a one pixel gap between icons when the group is scaled.
- Reloading in the middle of a fight: groups on the new layout now show their icons straight away instead of staying empty.
- Reloading in the middle of a fight: anything that could not be put back during the fight now comes back by itself a few seconds later. You no longer need a second reload.
- Fixed icons with a Stack Count filter refusing to show on large or scaled screens (the "fill renders off its length" message).

## 1.4.7
- New trigger: Blizzard Cooldown Manager > Group Auras. It shows your class's group buffs on party and raid members. You tick the buffs you want from the list the game gives; with nothing ticked it follows everything under Group Frame Buffs in the Cooldown Manager.
- Group Auras works like Aura (Modern): Smart Group, Party or Raid, the usual unit and aura filters, Show On Found / Gained / Missing / Always, and the normal Display tab. It can be an icon, a bar or a progress texture.
- Set Up CDM now works when another addon runs your Cooldown Manager bars (EllesmereUI). It only brings back entries that are under Not Displayed and leaves your Edit Mode layout alone.
- Set Up CDM: the prompts are much shorter.
- Icons: Inverse now means the same thing on every trigger type. Before, Aura (Modern) icons turned the swipe the other way round. Existing icons are converted once so they keep looking the way they did.
- Aura(s) Missing icons on party and raid frames: fixed the icon being drawn behind the unit frame.
- Trigger headers for Cooldown Manager triggers now read "CDM: Cooldown", "CDM: Buff/Debuff", "CDM: Item", "CDM: Group Auras".
- The note on Cooldown Manager triggers is now just "Note: Trigger Always Active."
- The "Allow External Display Changes" tooltip is shorter and plainer.
- Safety: imported aura code can no longer delete macros, abandon skills, abandon or rename pets, abandon quests, or delete or return mail.

## 1.4.6
- Wand: icons set to "show on cooldown" no longer pop up on every wand shot. They stay hidden while you only wand and show straight away when the spell really goes on cooldown
- Rings: Texture rings now properly fill for all combinations
- Bars: the spark on a health or mana bar now hides at full and at empty when set to, also in combat
- Buff countdowns: an icon that switches between a spell cooldown and a Cooldown Manager buff now shows the buff's countdown. Before, the number could stay invisible until the buff ended.
- Crowd Controlled trigger: no more Lua error when you get stunned, feared or rooted in combat
- Crowd Controlled trigger: "Specific Type" cannot work in combat because the game hides which kind of control it is. The options now show an orange warning about this. With "Specific Type" off, the trigger shows for any crowd control
- Totems: totem triggers now show summons like the Hunter's Hawks, where the game reports the totem but hides its timer
- Shadowform and similar: fixed a "forbidden object" Lua error from Cooldown Manager buff displays
- Battlegrounds: fixed a "forbidden object" Lua error from Modern Aura Groups that limit their row
- Custom text: WA_ClassColorName no longer errors when the game hides a unit's class. It shows the name without colour instead
- Party and raid frames: the addon no longer searches the whole screen every time the game hands a frame to another player. It waits a second and searches once. An aura can take about a second to move to the right frame after the group changes. This is more in-line with original WeakAuras unit scanning post-combat.
- Modern aura lists: if the game refuses to switch a list on or off during combat, the addon now remembers and tries again
- Shapeshifting: Cooldown Manager triggers do less repeated work when you change form
Note: a wand-hidden icon is invisible, not removed. In a dynamic group it keeps its slot for the length of the shot, and custom code still sees the shot as a short cooldown.

## 1.4.3
- Aura links in chat work again. Shift-click an aura in the list to post a link in party, raid or guild chat; anyone with ForeverAuras 1.4.3 can click it and get the import window, like in original WeakAuras
- Less memory churn from Aura (Modern) displays during combat, especially with many nameplates on screen

## 1.4.2
- Fixed stale icons from Aura Container driven controllers on zoning/combat-related instances.

## 1.4.1
- Shapeshifting feels much smoother. Every time you changed form, the addon re-read all your Cooldown Manager data from the game, even though nothing had changed. It now remembers what it already read and only re-reads when the game says something is different. Druids with big Cooldown Manager setups will notice this most.

## 1.4.0
- Smoother with lots of nameplates. When a bunch of nameplates show up at once (walking into a pack), the addon now handles them in one go instead of one at a time, so there's less of a stutter.
- Less lag when shapeshifting or learning spells. The addon no longer throws away and rebuilds its Cooldown Manager info every time the game says "spells changed". It checks what actually changed and keeps the rest.
- Aura (Modern), "Aura(s) Gained": the "Shown for (seconds)" box now explains that the icon shows for up to that long but hides sooner if the aura ends. If the trigger is on your target or a nameplate, a note warns that changing targets or a nameplate popping back can make an old aura look newly gained.

## 1.3.9
- Fixed: your specialization was not recognized on some clients (talents shown as one empty "class" tab), so class packs fell back to their default bars. The talent tree is now read properly, and the final talent you know is used as a backup.
- New: "On Stack Gain" sound for Aura (Modern) auras, on the Actions tab. Plays each time the tracked aura gains a stack.
- New: if an Aura (Modern) aura has a Stack Count, Total Duration or Remaining Time filter and plays a sound, the trigger now tells you that sounds play on any stack, not when the filter is met.

## 1.3.8
- Much less memory churn from nameplate auras: when a nameplate appears or disappears, only that nameplate’s icons are re-anchored (before, every nameplate event re-did all 40 nameplates for every aura in the group).
- Fixed: a Lua error from the "Crowd Controlled" trigger in combat
- Smoother end of combat: auras set to load out of combat now appear a few at a time over a couple of frames instead of all at once.
- Less memory churn when cooldowns change in combat.
- Opening the editor with many auras no longer runs the preview refresh inside the same click (fewer "script ran too long" errors).

## 1.3.6
- Fixed: "Aura Missing" reminders vanished after you released spirit and only came back after a reload. They now come back by themselves.
- Fixed: auras could stay faded or stuck after dying and resurrecting.
- Smoother end of combat when using nameplate auras.
- Slightly less work when cooldowns change in combat.
- Fixed: icons, timers or numbers from one aura could appear on top of another aura's icon. This happened when an icon frame was reused by another aura while the old aura's overlay was still attached. Overlays are now removed when the frame is released.
- If the game blocks that clean-up during combat, it is finished as soon as combat ends, and the frame is not given to another aura until then.
- Cooldown Manager triggers set up by spell name or spell ID now track cooldowns the same way the normal Cooldown Progress (Spell) trigger does: charges, range and "remaining time" conditions all work, and the spell no longer has to be visible in Blizzard's Cooldown Manager. Triggers set up by picking an entry, and item cooldowns, keep working as they did.
- Cooldown updates keep coming after a spell is replaced or a new rank is learned, a spell you learn during the session is picked up by its name, and "remaining time" filters now update at the moment they should.
- Several Buff/Debuff fixes: the armor "Aura Missing" reminders work, buffs on yourself no longer wrongly need a target, and alternatives that live on the same unit share one Missing reminder (buffs and debuffs on different units stay separate).
- The Buff/Debuff options are simpler. Type the name shown in Blizzard's Cooldown Manager, for example Arcane Concentration for Clearcasting.
- When Blizzard's Cooldown Manager data is not available, the addon no longer keeps rebuilding its list a few times a second; it tries a limited number of times and picks up again when the data appears.
- Range conditions no longer match when you have no target, two entries that turn out to be the same spell draw one icon instead of two, and a paused cooldown no longer shows a stale "ready" look.
- In the editor, the guide markers no longer jump to the corner when a countdown preview runs out.

## 1.3.2
- Leaving combat is smoother. Out-of-combat reminders used to all load in the frame the fight ended; now they load a few per frame, and nothing else running at that moment pulls the waiting ones in early.
- Auras loaded this way still get every update that happened while they waited, exactly once. Re-entering combat or opening the options window mid-way cancels cleanly.
- Icons on party and raid frames in a scaled Modern Aura Group now sit exactly where the preview shows them.

## 1.3.0
- Fixed memory leak

## 1.2.9
- Fixed all auras breaking when the editor closed because combat started while editing a Modern aura in a packed group.
- Fixed a Missing icon with a countdown (such as a weapon enchant reminder) erroring repeatedly while the game had its text locked; it now pauses and resumes when the lock lifts, and a stopped countdown does no further work.
- Fixed a Centered row's measurement frames keeping an old anchor after changing the row's direction in the editor.
- CurseForge app: the addon is now marked Forever-only with its project ID.
- Less stuttering with big aura collections: auras that can't load on your current character (other classes, other races, the other faction, or set to Never) are no longer loaded into memory at login. They stay in your list as normal. Opening the editor loads them for that session; a reload after editing brings the saving back.

## 1.2.2
Major Features
- Rows of Modern Aura Groups close up on their own: a buff list takes exactly as many spots as it has auras, a Missing icon takes one or none, and the next display starts where the previous one ends. No gaps during a fight, any growth direction, Centered rows too, and it survives reloads in combat. Nothing to switch on.
- Reloading in combat is reliable: Modern displays appear right away, conditions apply, and anything the game refuses mid-fight is finished when the fight ends.
- Editor changes apply at once, no reload needed: moving a display in or out of a group, changing conditions, reordering sub-elements.
- Opening and closing the editor no longer reshuffles the icons of a live buff list.
- Smoother idle performance: hidden texts stop updating, text-only displays update at text rate instead of every frame, countdowns only reformat when they can change, and spell changes no longer run the cooldown sweep twice.
- Add French translations - thanks [Firnael](https://github.com/Firnael)!

Conditions and Looks
- Remaining Time conditions on a countdown text work, in packed rows too: hide it or colour it below or above a number of seconds.
- Countdown numbers follow the text's place in the sub-element order; the swipe stays under everything.
- A display with a Total Duration filter and a "Remaining Time < X" glow stays packed and its glow follows the aura's remaining time.
- Editing or reordering a glow no longer stops its animation; Action Button Glow speed on Modern displays adjusted.
- A condition that turns the cooldown numbers on now shows them.
- The editor says so when the game refuses a text's conditions instead of silently ignoring them.

Targets
- A Show Always display on your target follows target changes in combat: no aura on the new target shows the static icon, swapping back shows the countdown, clearing the target keeps the static icon with "Show If Unit Does Not Exist" ticked.
Trigger and Editor
- The spell field is "Name(s)": names or spell IDs, a spell ID matching every rank and same-name spell. "Exact Spell ID(s)" is exact.
- Clearer warnings when a row can't be laid out reliably in combat, when a Remaining Time icon has no spell, or when the game refuses a countdown.
- FA_OPTIONS_OPENED is sent when the editor opens.
- Bug report tools: /fa pstart, /fa pprint, /fa pfocus <aura name>, /fa phitch, /fa loadmem, /fa cells debug on.

Fixes
- Errors on restricted aura frames ("IsVisible on forbidden object", "EnableMouse on bad self").
- "Cannot be indexed with secret keys" when re-enabling a Load: Never group or opening the editor with packed rows.
- A black square over a standalone Show Always icon while the editor was open.
- Row previews not matching the live row after moving a display.
- An always-shown icon going missing after a combat reload until the editor was opened.
- A freeze during rapid combat re-entry after a reload.
- /fa modern throwing on protected geometry; a false "count is not zero" profiler warning.

## 1.1.0
- Modern Aura Groups now behave like Dynamic Groups. The row starts where you place the group, and each display's X/Y Offset moves only that display. Groups you made before 1.1.0 keep their old layout automatically (a single "Use old row layout" checkbox in the group settings), so nothing you have changes.
- Bars, progress textures and textures can now sit anywhere in a Modern Aura Group row, after a Modern list, and move with it, including in combat. Bars keep their overlays, ticks and texts; progress textures work in both their straight and circular forms.
- The options preview now lays rows out the same way the live row does, including the display limit's cut-off.
- Fixed member offsets in Modern Aura Groups being measured from the wrong display, which pushed rows and neighboring icons sideways.
- Fixed Centered growth rows not centering correctly, and ordinary displays landing in the wrong place in mixed rows.
- Fixed the Grid preview showing members that the live grid leaves out, and the Lua error when switching a row group to Grid with the editor open.
- Fixed an error after reloading during combat ("Auras cannot be accessed when secret").
- Cooldown Manager: entries are found more reliably, including on login and when Blizzard's viewers load late, and no longer loop on failed lookups.
- Spell Known triggers wait for spell data when it isn't loaded yet instead of reporting the spell as unknown.
- Many option tooltips and warnings rewritten to say exactly what the addon does; confusing or outdated ones removed.
- Known limit: after a reload during combat, Modern displays appear when the fight ends.

## 1.0.2
- The spell-data request behind non-exact ‘Spell Known' now survives a result that arrives during login, stops after a failed load, and doesn't get stuck if the request itself fails.

## 1.0.1
- A non-exact 'Spell Known' load condition naming a rank you don't have no longer fails at login while the client is still loading that spell's data; the aura loads as soon as it arrives.

## 1.0.0
- Two gaps in the loading-screen settle closed: a reminder unloaded by the editor during the second after a loading screen stays unloaded, and one reloading during that second no longer sees the empty aura list as settled.
- Dynamic groups can no longer be left stuck by an error in another aura, the editor, or a groups own layout: every group is resumed, and errors keep their traceback.
- A failed display update is reported with its traceback and retried on the next update, rather than treated as done.
- The editor's mass delete and button layout jobs release the groups they paused if they fail midway.
- Aura (Modern) Aura(s) Missingdisplays no longer flash for a moment after a loading screen while the client's aura data settles.
- Aura (Legacy) Aura(s) Missing triggers no longer flash after a loading screen: the players momentarily empty aura list is ignored and the player is rescanned a second after entering the world, including for reminders that load during that second.
- Note: during that second the players last known auras are kept for every trigger type, so a buff that genuinely vanished in the zone can read as present for up to a second.
- The Cast triggers note now says that another unit's spell is secret on this server in and out of combat.
- A capture for Aura(s) Missing icons that show after a zone: /run ForeverAuras.debugMissing = true.
- Spell Known load conditions go back to the plain check from .121; the rank-family handling added in .123 is removed as a precaution.
- Unloading or hiding a Modern display now switches off everything it owns, including the group shadow and a unit frame glow that combat had locked; those are retried after the fight.
- Stand-in copies in Modern Aura Groups stop their positioning and glow work while hidden, and pick it up again when shown.
- Pulsing Border and Pulsing Glow highlights only run while an aura is shown.
- Closing the editor during a fight no longer re-runs the preview teardown every frame.
- A Modern aura whose load conditions first become true in combat is built and shown right away instead of after the fight.
- Fixed an error when a Modern display had 'Icons per row' set and Max Icons was 1.
- Went back to the nameplate handling from .126, at 40 plates, which keeps the anchor fix and drops the pool.
- Removed the region warm-up. It built every unloaded aura after login, and the Modern ones stayed live in the client; that was the heavy feel after logging in.
- Editing, importing or updating a pack no longer leaves live displays behind for auras that aren't loaded.
- Unloading or hiding a Modern display now switches off everything it owns, including the group shadow and a unit frame glow locked by combat, which is retried after the fight.
- Stand-in copies in Modern Aura Groups stop their positioning and glow work while hidden, and resume when shown.
- Pulsing Border and Pulsing Glow highlights only run while an aura is shown.
- Closing the editor during a fight no longer re-runs the preview teardown every frame.
- A Modern aura whose load conditions first become true in combat is now built and shown right away, instead of waiting for the fight to end.
- Fixed an error when a Modern display had 'Icons per row' set and Max Icons was 1.
- Performance optimizations
- Fix lua error for Max Icons under Aura Display
- Displays prepared in the background while you're idle no longer keep watching unit and nameplate events until they first load. They're put to rest once their preparation finishes, so a combat-only aura doesn't end up with missing icons when it loads in combat.
- Renaming an aura right after logging in no longer risks it being switched off by the background preparation.
- Performance optimizations on PLAYER_REGEN_DISABLED
- Aura (Modern) displays on nameplates now line up with the plate's health bar on the game's own nameplates. They used to sit off to the side because the plate frame is wider than the bar you see.
- Aura (Modern) nameplate displays now watch up to 60 nameplates instead of 40. Friendly plates use up nameplate slots too, so enemies could end up past 40 and be missed.

## 0.92.125
- Aura (Modern) displays on nameplates now sit against the visible health bar the same way Dynamic Groups do. They were anchored to the wider nameplate frame behind it, so they could float some way off to the side.

## 0.92.123
- 'Spell Known' load conditions now work for classes that forget old ranks, like Warriors and Rogues. Entering any rank of a spell counts as known if you know that rank or a higher one. 'Exact Spell ID' still means that one rank only.
- Added the Forever ranks of Charge so they're recognized too.
- Conditions on an Aura (Modern) display that come from other triggers now show a note explaining they can't change the live icon during combat. This is a game restriction, not a bug.
- The fallback option now tells you when it can't apply, such as inside an Aura (Modern) group or on unit frames and nameplates.

## 0.92.120
- Changing a glow's colour no longer builds a new set of animations every time. Pieces are reused in the same order, so repeated edits don't pile up.
- Cooldown Manager retries no longer stop early when something else rebuilt the list a moment before. They keep going until the viewer is ready or the limit is reached.
- Picking an Aura (Modern) trigger for Dynamic Information now sticks. It used to jump back to the first Modern trigger if your progress source pointed elsewhere.
- The "When Aura (Modern) Filters Are Not Met" option now tells you when it can't apply, such as inside an Aura (Modern) group or on unit frames and nameplates.

## 0.92.119
- Old condition changes are no longer applied after a display is rebuilt or turned back on.
- Cooldown Manager text follows the Number format you pick, including 'seconds only' and decimals.
- The editor is much smoother with big packs. Clicking a group with hundreds of children loads them in small batches instead of freezing the game.
- Group layouts are no longer redone over and over while a pack loads or you change settings.
- The editor no longer leaves animations running on hidden samples.
- Glows no longer animate twice when shown through a stand-in copy.
- Pixel glows are capped at 60 updates a second.
- Glows on normal and Cooldown Manager icons show again in the editor.
- The 'limit' option on groups no longer hangs the game with a big pack open.
- Cooldown Manager auras no longer stay empty after logging in or a loading screen. ForeverAuras retries a few times if the viewer wasn't ready.
- Autocast Shine no longer causes taint when you change its colour or toggle it from a condition.
- The 'Dynamic Information' dropdown only offers values that actually work with Aura (Modern) triggers.
- `/fa cdm` shows more detail to help look into bars that don't show up.

## 0.92.97
- You can now use gold, silver and copper from the Money trigger in conditions, like 'gold >= 2'.
- Groups that grow by frame no longer show the move and resize handles in the editor. They didn't do anything there and could throw an error.
- 'Aura Active' conditions that change opacity now work on live icons. The aura's fade animation used to set it back to full.
- Partial arc progress textures now fill in the direction you chose. Clockwise and anticlockwise were swapped.
- 'Aura Active' conditions that turn a glow on or hide a text now actually show, both out of combat and after a fight.
- When a normal condition stops applying, the look it changed goes back to how the display is set up, including anything an 'Aura Active' condition sets. A condition that's still active keeps control.
- Conditions that stop during combat are now put back properly after combat for every property, not just glows and texts. If the condition comes back before the fight ends, it wins.
- The 'Missing' sample updates right away when a condition stops during combat.
- Leftover condition changes from an old setup are no longer applied after a display is rebuilt or turned back on.
- `/fa cdm` shows a bit more detail now, to help look into stack count filters in combat.

## 0.92.89
- Auras set to load "Not in combat" now actually disappear the moment combat starts, even if they have click buttons or sit in a Modern Aura Group. The game does the hiding itself, so protected frames are no longer a problem
- Aura (Modern) triggers have a new "Affected Unit Filters and Info" section, like Aura (Legacy): Class, Group Role, Player Names, Include Pets, Ignore Self, Ignore Dead, Ignore Disconnected, Ignore out of checking range and Filter by Hostility. Each option only appears for units it makes sense for, and Class works on Target, Focus, Mouseover and nameplates too. Sounds, glows, grids and linked countdown texts follow the same filters
- Modern Aura Group > Group by Frame > Centered: a single "Show On: Missing" display now sits where the preview shows it, and switching to Group by Frame no longer throws an error
- A displays own X / Y Offset now works inside a Modern Aura Group and only moves that display, not the rest of the row
- Sorted Modern Aura Groups no longer merge two displays that watch different units
- Dynamic Groups set to Group by Frame no longer show a stray selection box in the middle of the screen
- The Grow dropdown no longer has an empty row
- Selecting a large pack in the options is much faster

## 0.92.71
- Texture is now an Aura (Modern) display type. Any texture can show while a buff or debuff is up, with the normal Texture settings.
- Progress Textures with an Aura (Modern) trigger can be set to Static (always full), for a shape that stays whole for the aura's duration instead of sweeping.
- Circular Progress Textures now fill from the top like they always should have, in the right direction.
- Remaining Time icons: hardcoded text labels show properly, the countdown no longer freezes or gets stuck when you edit the trigger, and color, desaturate and glow conditions now reach the icon.
- CDM Buff/Debuff triggers hold up through combat. A buff you apply or refresh mid-fight no longer drops to its missing look when combat ends.
- Modern Aura Groups: a row that holds clickable icons no longer complains about secure clones, icons keep their set opacity, and the preview matches where the live row sits.
- Grids: each child shows its own Specific Unit, and Ignore Dead / Disconnected works.
- Pet Target displays update when your pet switches targets.
- New debug commands: `/fa modern <aura>` and `/fa cdm <aura>` print what a display is doing, for bug reports.

## 0.92.38
- Force Modern Auras to rebuild on combat end to avoid stales
- Leave CDM configuration when called if EllesmereUI is in control of the CDM.

## 0.92.35
- Fix LUA error on CDM Auras going into Combat
- Speed up process of mass editing URL / descriptions

## 0.92.33
**Modern Aura Groups**
- Fixed members flickering or sliding in from the side when the group re-laid out
- Fixed a display removed from a group still snapping back to its old group position
- Centered growth now places members correctly, including displays that load on conditions
- Members keep their size when the row is re-laid out during combat
- Glow elements on ordinary Icons inside a Modern Aura Group now follow the sub element
  order (a Glow listed above a Border draws beneath it), as in the preview
- Fixed an error when a group members mirrored glow was measured while its size was secret

**CDM setup**
- Setup now makes sure the cooldown viewers are visible and turns on "Hide Blizzard CDM"
  automatically, and no longer prompts when the viewers are already set up correctly

**Performance**
- Modern display builds no longer style their buttons twice, and background work after
  login is spread over more frames

**Options window**
- The "Aura (Modern) in a Dynamic Group" notice is now informational instead of a warning
- The "Secure frame detected" note stays on the clickable aura itself instead of marking the
  groups above it. Combat lockdown errors still climb to the group
- Fixed a crash when opening options caused by Boolean locale entries

## 0.92.16
- CDM fixes
- LUA error fixes
- Frame:Hide fixes

## 0.92.12
- Fix for Ace error in options preview
- Added new backend APIs
- Fix for Frame:Hidden errors
- Paste Display onto Aura (Modern): pasting Display settings from an ordinary aura onto an Aura (Modern) icon, progress bar, progress texture or text now copies the whole display; even if it breaks the Auras functionality.

## 0.92.6
### Cooldown Manager Triggers
**Spell Cooldown trigger**
- Remaining Time now works on secret cooldowns in combat (the display follows the cooldown's own timer, same semantics as readable ones)

**Buff/Debuff trigger**
- The trigger now works on its own, in and out of combat, with no fallback trigger needed. Visibility, swipe, countdown text and stack count are drawn by the games own aura slots when the aura is secret, so a target debuff keeps updating through a fight and survives a reload in combat. Show On: Aura(s) Found hides correctly when there is no target, and in combat the display is drawn through its slot so the game decides when it appears.
- The options are laid out like the Aura (Modern) trigger: Spell Selection Filters, then Aura Filters (Remaining Time, Elapsed Time, Stack Count), then Show On, Show If Unit Does Not Exist, Auto-Clone and Preferred Match. Total Duration was removed (your own auras only vary by rank). The filters work natively in combat too - Remaining Time, Elapsed Time and Stack Count each gate the display through the slot while the values are secret.
- Conditions: Aura Active, Remaining Time, Elapsed Time and Stack Count. Remaining Time, Elapsed Time and Stack Count > Glow work in combat natively; Aura Active conditions on colour, desaturation and element visibility are drawn by the slot while the aura is secret. The odd bookkeeping conditions (Displayed in CDM, CDM Category, Item ID) were dropped from the Buff/Debuff trigger
- Entries Blizzard's Cooldown Manager marks as unknown (Bane of Agony is one, despite the spell being known) get a note in the trigger options: their aura cant be read in combat, so Aura(s) Missing can't be told with a target until Blizzard fixes the entry

**Cooldown trigger**
- Laid out and conditioned like the spell Cooldown/Charges/Count trigger: Extra Options (Track Cooldowns, Show Global Cooldown, Show Global Cooldown Text, Disable Spell Known Check), Remaining Time, Charges and Spell Count filters, and Show: On Cooldown / Not on Cooldown / Always. Remaining Time disappears with Not on Cooldown, as on the spell trigger. Conditions: On Cooldown, Is Ready, Recharging, Charges, Spell Count, Remaining Time, Spell Usable, Insufficient Resources, Spell In Range, Spell ID, Spell Name

**Modern Aura Groups and dynamic groups**
- CDM displays now draw correctly inside a Modern Aura Group (swipe, countdown and glow follow the group's stand-in) and target swaps no longer flicker the group. Dynamic groups hold a displays space during a secret filter window in combat - the game cant tell the group when the window opens - so those filters suit standalone displays or Modern Aura Groups best.

### Other fixes
- Warning cleanup
- Native swipe direction matches the display's Inverse setting. `%s` stack texts show in combat. Icon Inset works (Masque).
- Option previews - CDM and Modern - format countdowns with the text's own Time Format settings.
- The CDM load hitch from spec detection is gone.
- New option strings are translatable, and a "Set Up CDM" button sits next to Hide Blizzard's CDM.
- Magnetic align is now off by default

## 0.90.67
- Fix memory issue causing combat hitch via load condition bug

## 0.90.63
**NEW**
- An API for custom code: `ForeverAuras.AuraOverlay(frame, {spellIDs = {...}, ...})` draws a native aura slot over any frame. Blizzard shows it while one of the spell IDs is on the unit - in combat and instances too - and drives its swipe and countdown from the aura's own timer. Options for icon, swipe, countdown styling, border and unit; methods `SetSpellIDs`, `SetUnit`, `SetEnabled`, `SetBorderColor`, `Release.` Nothing reads aura data, so it works where `GetPlayerAuraBySpellID` returns nothing

**Range Check works in instances**
- The Range Check trigger and the Range condition now work inside dungeons and raids, in and out of combat, for hostile targets and party members alike
- Cause: LibRangeCheck caches results by unit GUID, which is secret in instances on Forever; the library only guarded against that on Midnight, so every range check in an instance errored out and read as "unknown". The guard now applies on every client, and FAs copy of the library is marked 39 so it takes priority over an unfixed copy loaded by another addon
- Precision in instances is the same as outside: it depends on which ranged spells your class knows (in combat, the friendly list is shorter)

**Remaining Time glow conditions - exact, everywhere**
- A "Remaining Time < X > Glow" condition now fires at exactly X seconds, driven by Blizzard's own timer, no longer by an estimated duration. One aura with all rank IDs glows correctly whichever rank lands, with no duration to set or learn first.
- Works on icons, bars, progress textures and texts, with all glow types and anchor areas.
- Combines freely with Total Duration = / <= / >= and Remaining Time filters on the same trigger - the previous icon-only and no-filter restrictions are gone.
- A %p text on the display is shown as countdown numbers, as wit the Total Duration gate.

**Options**
- Weapon Enchant kind now reads "Imbue (Firestones, Mage Scrolls, Shaman Imbues)"
- Modern bar glow/border anchor areas renamed to match normal bars: Full Bar / Background / Icon (labels only; existing auras unchanged)

**Fixes**
- `ForeverAuras.AuraOverlay` can draw a fixed texture (`texture`, `textureCoords`, `overlay:SetTexture()`) under its swipe and countdown, so an overlay can cover what the frame below draws while the aura is up
- `ForeverAuras.AuraOverlay` accepts `debuffSpellIDs` and `overlay:SetSpellIDs(buffs, debuffs)`: a second slot with the HARMFUL filter, drawn with the same look, for self-debuffs such as a trinket's stun. The overlay container no longer takes mouse clicks
- Fixed a Modern (Aura) display in a Dynamic Group or on its own drawing a pixel shorter than the plain icons beside it: its button box is rounded to whole screen pixels only inside a Modern Aura Group
- Stand-in copies of a display's icon take their pixel snapping from the region's own icon instead of always snapping
- Gates on large displays (Total Duration, Remaining Time, Stack Count "=") could clip the display or its glow to a thin strip. Cause found in-game (font size cap, line breaks dropped); all gates now size their clip from the display, so there is no size limit any more.
- Proc glow no longer draws its whole sprite sheet when used by a condition glow
- Conditions on a CDM Buff trigger's variables (Active, Aura Active, On Cooldown, Remaining Time…) now work when that trigger isn't the display's active one. A single-spell or single-entry CDM trigger kept its state under an internal key the display couldn't see, so such conditions always read "inactive"
- "Trigger N: Active is false > Desaturate" on a CDM target-debuff trigger now stays correct when the debuff's presence is secret: the base icon is kept grey and a native slot draws a saturated copy only while your debuff is on the target
- Normal displays inside a Modern Aura Group: text and border elements anchored to the icon's Inner/Outer areas now sit where the preview shows them. The row's stand-in copy had no Inner/Outer frames, so an Outer-anchored text landed ~2 px too high. (0.90.57)
- Specialization load option draws its tri-state (green/red) boxes again when another addon ships the same AceConfigDialog version - FA's patched copy now takes priority
- Forever's new talent UI stores talents as a single trait tree per class; the classic per-tab talent functions FA used to read points from no longer exist, so specialization was only recognised for characters who had taken a tree's final talent
- FA now reads the active trait config directly

## 0.90.40
**Aura (Modern)**
- Nameplate unit: "Filter by Hostility" (Hostile / Friendly), re-checked when a plate's faction changes
- Show On: Gained no longer re-flashes a unit's existing auras when its nameplate returns or the container is re-read
- Remaining Time icons draw their Glow elements inside the exact-seconds window; "Remaining Time < X" glow conditions now work (they were never recognized) and are exact on Remaining Time icons
- Approximate Match removed. Debuffs on friendly units are filtered explicitly by Total Duration =, dispel type and the aura flags - the properties it used to guess. The status line says so where spell IDs can't be used
- Total Duration: tooltip notes that "=" also pins the duration assumed for glows.
- "Target of Pet" renamed "Pet Target"
- Aura (Modern) Settings: the Sort by tooltip is replaced by a note shown only while Blizzard debuff order is selected

**Animations (Modern)**
- Zoom / Spin / Bounce In hide the display's borders, texts and glows while the icon animates; they reappear when it ends. Start animations play after a reload or target change

**Glows**
- Pixel Glow and Autocast Shine: one animation group per glow (or per edge) instead of one per sparkle, and the editor animates only the first sample of each display. Fixes multi-second freezes when selecting large groups
- Autocast Shine sparkles are drawn additively again, matching the library's look

**Modern Aura Group**
- Texture sub elements of normal displays are drawn in the row (they stayed on the parked original)

**CDM Buff trigger**
- An Aura Bar for a buff applied in combat now animates (it only followed buffs already up before combat)

## 0.90.25
- Fixed auras anchored to a display inside a Modern Aura Group landing off-screen. A non-Modern display in such a group is drawn by a stand-in and its own region is parked away; anchors to it now follow the stand-in where it is drawn, and are refreshed whenever the stand-in appears or goes
- Added `ForeverAurasAPI` so WagoUI UI Packs can list, export and import ForeverAuras auras. Imports always go through the import window, where the player confirms them
- Exports can leave out chosen auras and everything inside them
- The import window now answers its caller exactly once: closing the options declines, hiding for combat doesn't, and a new import replaces the previous one

## 0.90.23
- Fix %p showing on weapon enchant scrolls
- A tweak to previews flickering on options hiding.

## 0.90.21
- Modern auras: a standalone Icon set to Show On: Always no longer draws one pixel away from its preview when the display sits between pixels (for example an odd-sized icon centered on the screen). Its frame-buffer stage is now placed on whole pixels.
- Fix lua error
- Fix Specialization and Class loading

## 0.90.0
Modern Aura Groups
- Spacing is now exact at every group scale: each gap is a whole number of screen pixels, so icons and pixel-perfect borders line up like a Dynamic Group
- Show On Missing and Remaining Time displays no longer take one unit too much or too little space in the row
- Centered rows and the Limit option start on the same pixel live as in the options preview; the preview no longer shifts when the editor closes
- The Limit cut ends at the last icon's edge, so the next icon's border no longer peeks through in the preview
- Mixed groups (normal icons alongside Modern auras) keep the same spacing rules

Modern auras
- Multiple Border elements can be added to a Modern aura
- Sounds for Show On Missing play on the right event (aura lost / aura regained)
- Progress Texture: the native background texture follows the foreground's shape and rotation

Load
- Specialization now follows your talent points: the tree with 21 or more points (and the most points) counts as your specialization. Each spec can be ticked green (load) or red (do not load) in the same control

Other
- Loads on the retail 12.x client for testing; Forever remains the supported game

## 0.87.6
New
- Weapon Enchant trigger: an Enchant Type option (Any / Imbue / Oil, Stone or Poison). Forever lets a weapon carry an imbue and an oil at the same time, and the trigger now tracks both, each with its own timer, charges, icon and name. Any keeps the old behaviour, and a typed enchant name is now found on either enchant
- Weapon Enchant trigger: `%charges` is available in texts alongside `%s`
- Aura (Modern): more than one Border sub element can be added

Changes
- Spell Cast Succeeded: the Caster Unit is Player or Pet. Other units cast events are hidden by the client on Forever, so those options could never fire
- Hardened the custom code sandbox against a few more game functions that pasted auras should never call

Fixes
- Weapon Enchant: the enchant name no longer carries a trailing space on unranked enchants, so exact name matching works
- Progress Texture with an Aura (Modern) trigger: the background now follows Mirror, Crop and Texture Rotation like the fill does. It was styled before it was shown, so those settings never reached it.
- Aura (Modern) with Show On Missing: the On Show sound now plays when the aura is lost and the On Hide sound when it is gained, in combat too. They were the other way round.

## 0.85.1
New
- Load Flag, a new load condition. A display loads while an aura has set the named flag with ForeverAuras.SetLoadFlag(name, true) (or several with SetLoadFlags). Flags are session state, set again on each login by the aura that owns them; a change rescans only the displays that use a flag, once per frame
- Spell Lists for Aura (Modern) triggers. A trigger whose saved data names a list (secretSpellList) takes its spell IDs, name, icon, %l label text and Remaining Time seconds from a list another aura publishes with ForeverAuras.SetAuraSpellList(key, {spellIDs, name, icon, label, remaining})
- Same-name spell IDs for Aura (Modern) triggers. Selected spell IDs now also match every other ID with the same name, taken from the client's own spell data
Frame names accept ForeverAuras:`<id>` as well as WeakAuras:`<id>` for anchoring to another aura, glow frames, the frame chooser, renames and import

Fixed
- Ammo: the equipped ammo's count is no longer doubled
- Autocast Shine on Aura (Modern) icons is drawn like LibCustomGlow again

Notes
- New API is defined as ForeverAuras.; WeakAuras. remains the same table, so both names work everywhere, inside auras included

## 0.84.9
### Aura (Modern) conditions
New
- **All of / Any of with Aura Active:** an Aura Active check can now sit inside an All of or Any of group together with ordinary checks, once per condition (0.83.0). The ordinary part is evaluated by Lua and gates the Aura Active look: with All of, the look is painted only while the other checks pass; with Any of, the look is painted while they fail and the Lua result takes over while they pass. The Missing icon repaints at once; live aura buttons repaint when access allows, after combat. Nested groups, Else If and a second Aura Active in the same group remain unsupported, with a message in the condition.

### Modern Aura Groups
Fixed
- **Glow on normal displays:** a Glow element on an Icon or Text display inside a Modern Aura Group is now drawn on the icon where the group shows it (0.84.1, 0.84.2). Such a display is shown by copies inside the row, and the glow was not among the copied pieces, so it played at the display's parked position off screen. The glow is built in place from the element's settings, follows Show Glow, conditions, setting changes and resizes, and is cleared when the display leaves the group. All four glow types.

### Aura (Modern) glows
Changed
- **Glow colours match the regular Glow element:** Action Button Glow, Pixel Glow, Autocast Shine and Proc Glow on Aura (Modern) icons were drawn with additive blending, which washed the ants and border out to near white (0.84.3). They now use plain blending, as the Glow element does elsewhere.

Fixed
- **Remaining Time textures and icon colour**: Texture elements and the icon drawn during a Remaining Time window ignored their colour, kept their file extension (which the inline markup cannot load) and were layered above the icon regardless of element order (0.83.1). Colour is applied, the extension is stripped, and a texture placed below the icon in the element list stays below it.

### Item triggers
New
- **Ammo trigger counts the equipped ammo:** with Item IDs left blank, the trigger reads the ammo slot and shows that item's icon and name, counting the loaded stack plus every stack of the same ammo in your bags (0.84.0). A new "Count" setting offers "Equipped ammo" (default) and "All carried ammo" for the old total of every projectile carried; it is greyed out once Item IDs are set. The loaded stack is now included when IDs are listed too. Swapping ammo updates the display immediately.

### Load conditions
Fixed
- **Talents with one point:** a multi-rank talent now counts as known from its first point (0.84.5). The check reads every rank field the client reports and uses the highest, where before a partly filled talent could read as not taken.

### Interface
Changed
- **Minimap icon:** redrawn from the logo master for the size the minimap button actually uses: the FA letters on the logo's blue disc, no gold ring, soft edge, 32 px texture so it filters cleanly instead of aliasing (0.84.9).
- **Options portrait centered:** the logo in the classic-style options window sat two pixels low because Blizzard's portrait mask is inset at the bottom; the portrait texture is now laid out to match that mask (0.84.5)

## 0.82.3
- Fix Glow Elements OOC leading to Game Crashes

## 0.82.2
### Aura (Modern) trigger
Changed
- **Dynamic Information set explicitly:** saving a display with an Aura (Modern) trigger now points Dynamic Information at that trigger's number instead of trusting "first active trigger", which resolved to another trigger whenever the aura trigger was not active and made the display ineligible (0.79.1).

### Aura (Modern) conditions
New
- **Aura Active (true / false):** Aura Present and Aura Missing are one check, "Aura Active", with a True or False value, like Legacy's "Trigger active". It is offered on every Show On. Saved Aura Present / Aura Missing conditions migrate to Aura Active = True / False with their changes intact (0.80.0).
- **True styles the live aura:** Aura Active = True now offers the same look properties as False — Alpha, Color, Desaturate, Zoom, Border, Texts and the highlights — painted when the aura's button is set up, in or out of combat. Icon stays False-only, since a live button's icon is bound to the aura. Useful on Show On: Always to give the live aura and the missing icon different looks (0.81.0).

Changed
- **No clearing, no auto-changes:** conditions are never emptied and trigger settings are never changed to suit a condition. A check whose state is not drawn (for example Aura Active = False on Show On: Found without a fallback trigger) simply has nothing to paint (0.80.0).
- **Aura Missing on Found with a fallback:** with "When Aura (Modern) Filters Are Not Met, Use" set, the display draws while the aura is missing, so an Aura Active = False condition styles that look (0.79.2).
- **Status line:** the only remaining condition problem (a property an Aura (Modern) condition cannot apply, possible from imports only) shows as a red "Incompatible condition." (0.79.2).

### New trigger
- **Spell → Spell in Range (Action Bar):** range of a spell that is on an action bar, against the current target, from the client's own range-change event (`ACTION_RANGE_CHECK_UPDATE`); no per-frame polling and readable in combat. Enter the spell by name or ID (any rank on the bars counts unless Exact Spell ID is ticked); Show On: In Range, Out of Range or No Target. Spells inside macros are not seen. The existing Spell in Range and Range Check triggers are unchanged (0.82.0–0.82.2).

## 0.74.8
- LibSerialize update
- Default icon selection to "All Icons"

## 0.74.6
- SetPoint LUA error fix
- Re-fix broken spell cooldown from 0.74.4
Note: Heavy optimizations has caused a few previous updates to break Spell Cooldown; but now it's working, with the optimizations

## 0.74.4
- Global Cooldown trigger: a display that went active on the GCD stayed active after it ended; the trigger now ends itself (one scheduled check with readable timing, a brief public-flag poll in combat).
- Further performance improvements
- Modern Auras draw by slot instead of by group
- The Missing look of a Show On Always/Missing display is refreshed on unit changes again (regression from 0.74.0: icon vanishing after de-target, flicker on re-target).
- Re-fix certain Modern Aura trigger combinations after the large optimizations.

## 0.74.0
Performance
- Entering and leaving combat: the spell cooldown re-check that a restriction change triggers is now spread over several frames and starts the frame after the change, instead of refreshing every cooldown icon in the frame the client is already busy with. Spells with their own event (a cast) are still checked immediately.
- Cooldown data is read once per frame per spell and shared between the trigger, the swipe, the text and conditions (the cooldown APIs are slow on this client); the cache is invalidated by cooldown and wand events so a fresh cooldown shows immediately.
- Spell name and icon lookups are cached and refreshed when spells change.
- Talent data is cached instead of re-read from the trait tree on every query. This fixes the multi-second freeze when opening the Load tab of a large group.
- Display updates that only changed a load state or a unit now batch their dynamic-group re-sorting instead of re-sorting once per child.
- Aura data copies, condition templates and the loaded-events table are cached; duplicate client events in one frame (unit flags, usability, action bar updates) are handled once.
- Modern (native) aura displays redraw less: containers are only enabled, shown or re-parented when that actually changes, and the appearance refresh only touches displays whose state changed.
- Frame-anchored displays no longer re-parent, re-strata and re-level themselves on every update when nothing changed.
- Fewer per-frame refreshes from global cooldown updates out of combat.

Fixes
- GCD and wand Shoot text no longer appears on cooldown icons while wanding; GCD-length timers are classified by total duration with a haste- and wand-speed-aware threshold.
- A cooldown that starts during the global cooldown (Fire Blast after a cast) now updates immediately instead of after the GCD ends.
- Cooldown-ready events no longer fire for spells that merely came off the global cooldown, which stopped false "ready" pulses in combat.
- Login errors from an event registration that does not exist on this client.
- Minimap button icon fits its border.

## 0.72.4
- Fixed the Talent load option's picker piling icons together in rare situations: talents now sit on a tidy grid, separate trees side by side, with a dark background
- Add Humanoid Form
- Stance/Form/Aura has a new Form option that lists every class's forms. You can build form triggers without knowing the forms yourself, and they work on any character.
- In that Form list, entries are grouped by class, and Bear Form also matches Dire Bear Form.
- The old option is now "Form (Bar Position)". Imported auras no longer show an empty dropdown.
- Removed copies of FojjiCore icons from ForeverAuras, so the download is smaller.
- ForeverAuras now keeps loading when another addon ships a stricter shared library (e.g. the latest BugSack).
- If ForeverAuras can't finish loading, it now says so once and leaves your auras untouched.
- Updated LibSharedMedia-3.0 to the latest release.
- Removed a sound that was listed but never included.

## 0.70.38
- Fix for Lib-SharedMedia update
- Removed a sound that was listed but never included

## 0.70.35
- Fixed clones of a display stacking on top of each other in Modern Aura Groups.

## 0.70.34
- Fixed auras in Modern Aura Groups drawing above other windows regardless of their strata setting.
- Fixed spell cooldown timer text sometimes showing blank with "Show GCD text" off.
- Fixed `%p` not showing on Aura (Modern) bars, progress textures and texts that use Total Duration or Remaining Time.
- Sorting Wording on Aura (Modern) Group
- Fixed timer text missing on buffs in Modern Aura Groups that sort across displays.
- Only auras that look identical are now drawn together when sorting across displays.

## 0.70.29
- Fixed spell cooldown timer text sometimes showing blank.
- Timer text now uses ForeverAuras' own formatting whenever the time is readable, which is always the case out of combat.
- A failed Blizzard text format now shows an empty text instead of erroring.
- Saved wand-shot timers are now cleared when entering or leaving combat.

## 0.70.28
- Fixed: in a centered Modern Aura Group, Aura (Modern) icons could sit 1 pixel off from other icons at some group positions.
- Fixed: in the options preview, Aura (Modern) icons in a centered Modern Aura Group could sit 1 pixel off with odd icon sizes.
- Fixed: a display removed from a sorted Modern Aura Group could keep the group's merged filters until /reload.
- Fixed: Modern Aura Groups anchored to unit frames could try to move protected frames in combat.
- Fixed: a spell could be treated as still on cooldown after it was briefly unavailable.
- Fixed: border copies could follow the wrong border after elements were reordered.
- Fixed: a hidden helper frame could be recreated repeatedly when the game refused it.
- Fixed: turning off Limit in combat could hide the row until combat ended.

## 0.70.26
- Fixed: in a centered Modern Aura Group, Aura (Modern) icons could sit 1 pixel off from the other icons at some group positions.
- Fixed: Show On Cooldown spell displays could disappear when entering combat during a global cooldown.
- Fixed: Thrown was missing from the weapon item types in triggers and Load options.
- Fixed: Alpha and Color set by an already-true condition were reset to default after combat when the aura also had a Health or Power condition.
- Fixed: in a Modern Aura Group, displays with a Stack Count or Total Duration filter kept their place in the row even when hidden, which could push other icons past the Limit.
- Fixed: Aura (Modern) icons and normal icons in a Modern Aura Group could sit 1 pixel apart or look blurry, depending on the group's position and how many icons were shown.
- Fixed: Show On Missing, Remaining Time, Total Duration and Stack Count icons could look blurry at some positions, including with Limit on.
- Fixed: pixel-perfect borders on normal icons in a Modern Aura Group are now drawn exactly like the icon's own border.
- Removed: the "Secure frame detected" warning on displays in a Modern Aura Group that contains clickable displays.
- Improved: lower CPU use for spell cooldown displays in combat, cooldown event handling, Aura (Modern) unit events, and unit frame scanning.

## 0.70.12
- Possible Masque fix

## 0.70.11
- Performance Improvements
- Fix Offsets Appearing on Modern Groups
- Backend fixes

## 0.70.3
- Fix remaining time text condition coloring

## 0.70.1
- Normal auras (icons and texts) in Modern Aura Groups now line up anywhere in the row, in and out of combat, including with Centered growth.
- Clickable auras in Modern Aura Groups keep working.
- Limit now cuts off the whole row after that many icons, normal auras included, with every growth, in combat and in the options preview.
- Out-of-combat auras leaving as combat starts no longer push a centered row off-centre.
- Remaining Time conditions on cooldowns and casts can change Alpha and Color in combat.
- Timer texts can be coloured in several steps, and hidden or shown by Remaining Time, in combat too.
- Old and Modern Blizzard time formats now work on restricted timers.
- "Secret detected" is no longer shown for conditions that work in combat.
- Fixed duplicate text and "Aura is Off Screen" in Modern Aura Group previews.
- Fixed texts copied into a row being cut short with "...".
- Fixed several Lua errors and blocked actions in combat in Modern Aura Groups with Remaining Time or clickable auras.
- Less work when texts in a Modern Aura Group change size.

## 0.64.5
- Small fix for Previews in the Modern (Aura) Group

## 0.64.4
- Added Old Blizzard (2h | 3m | 10s) and Modern Blizzard (1h 3m | 3m 7s | 10s) time formats for %p on Aura (Modern) displays
- Round Up now applies to the Old Blizzard format
- Remaining Time Aura (Modern) icons now show their swipe

## 0.64.1
Modern Aura Group
- Displays hidden by other triggers no longer break the row. The row closes the gap, in and out of combat.
- Normal (non-Modern) auras can now be in a Modern Aura Group. They lead the row, followed by the Aura (Modern) displays.
- New Sort dropdown, like a Dynamic Group's: None, Ascending, Descending, plus Blizzard's own sort options. Any sort except None puts Aura(s) Found displays with the same unit and filters into one sorted row.
- Clearer warnings when an aura can't join the row.
- Remaining Time now works in a Modern Aura Group (except Grid): an icon only takes space in the row while its time-left condition is met, in and out of combat.

Power and Health
- Power and Health filters that can never work in combat are removed from the trigger, but they can still be used in Conditions.
- Conditions on Power and Health values can change Alpha and Color, in and out of combat.
- Max Health and Max Power filters work for the player.
- Combo Points filters work in combat.
- Power types now match WoW Forever classes only.
- Absorb, heal absorb and incoming heal overlays no longer draw wrong values.

Fixes
- Character Stats triggers now update in combat.
- Cooldown icons re-saturate when a cooldown ends in combat.
- Fixed a "script ran too long" error when opening options with many auras.
- Fixed the class icon showing twice in load conditions.
- Fixed Pixel Glow running counter-clockwise.
- A newly added Alpha condition change now has a default value.

## 0.60.2
- Character Stats trigger is now properly functional throughout
- Fixed Pixel Glow growing in the incorrect direction

## 0.59.1
- Fixed spells sharing cooldown updating slow
- Aura (Modern) now has Ignore Dead and Ignore Disconnected
- Health trigger has all its options back: Health, Health (%), Deficit, Max Health, Absorbs, Incoming Heal and the unit filters
- Health and Power triggers now show color-coded text for what you've selected: green works in combat, orange only out of combat (use a Condition), red never works on the trigger
- Health, Health (%) and Health Deficit can be used in Conditions to change Alpha and Color in combat

## 0.57.0
- Power and Health (%) can now be used in Conditions in combat, to change Alpha and Color.

**Note**: The game hides power and health values from addons in combat, so the trigger itself can't react to them but conditions can, and they keep the aura working the way you'd expect. Power filters on the trigger only work out of combat. For in-combat checks, use a Condition instead.

## 0.56.6
- Power and Health triggers now work in combat: filters fade the aura out instead of hiding it
- Power and Health conditions can now change Alpha and Color in combat
- Health trigger has Health (%) again
- Power and Health triggers show what works and doesn't work in combat, based on your settings
- Aura (Modern) extra textures now show with Remaining Time
- Modern Aura Groups now accept Progress Bars, Progress Textures and Texts
- Aura(s) Missing and Always now work on Smart Group, Party, Raid and nameplates when anchored to unit frames or nameplates
- Missing icons on unit frames now draw above the frame
- Aura (Modern) now has Include Pets (Players and Pets / Pets only)
- Fix Pixel Glow stuttering and reversing
- Faster login and /reload: Aura (Modern) displays now build right after the loading screen
- New /fa loadtime command shows what slowed down your login
- Fix spell cooldowns being checked constantly after combat
- Fix a possible error with Stagger in combat
- General fixes and performance improvements for logging in or reloading during combat
- Minor style changes

## 0.50.3
- Add Weapon Charges for Show Always Weapon Enchant Trigger
- Importing auras from other game versions kept talent data loaded in the backend. This will now retro-fix talent data stored with Auras, and properly clear them when importing from other versions.
- Fix Fire Totems not being picked up by the Totem Trigger
- You can now use a Modern Aura as a secondary trigger, and use its %s and %p text to display to another trigger
- Aura (Legacy) picks up name again
- You can now use Grid as an option in Modern Aura Groups.
- Adding **NON** Modern Aura trigger sources to Modern Aura Groups will now display a warning. It is only intended for purely Modern Aura driven triggers to be placed in Modern Aura groups.
- Icon changes

## 0.44.2
- Added Pixel Perfect Border option to Group Borders
- Pixel Perfect Borders is default on for New Auras
- When entering lots of spell IDs into a single Aura, we only display 20, with a "Show All" button. This improves performance throughout the addon window.

## 0.44.0
- Fix Health values being displayed as Text
- Totem Trigger is functional again, and works in Combat
- Backend tweaks

## 0.43.19
- Yet more wand fixes affecting other events
- Saturation wand fixes
- Multi-frame processing on combat drop for performance
- Allow ForeverAuras.SetSpellCooldownState
- Fix "Own Only" for Aura (Modern).
- Own Only: Include Vehicle -> Renamed to Own Only
- Previous Own Only -> Renamed to Cast by a Player

## 0.43.11
- Many backend optimizations
- Wand handling optimizations
- SPELL_COOLDOWN_READY fixes

## 0.43.7
- Fixed spell cooldown ready

## 0.43.5-BETA
- Add warnings to Player/Unit Info -> Cast triggers
- Fix Spell Cooldown Ready Event trigger. Now works in combat

## 0.43.0-BETA
- Add specific unit to Aura (Modern)

## 0.42.11
- Fixed centered horizontal anchoring for Auras that are not the same size
- Added Layout / Font settings to the top right, allowing you to change
- Linking Auras in Chat now reads the Information tab, takes the URL, and creates a shareable HREF with it. If no URL is present in Information, sharing is not possible.

## 0.41.11
- Performance optimizations for CDM / Modern Aura triggers

## 0.41.8
- Model fix for Tooltip
- Model fixes
- Nameplate edit optimizations
- Small wording improvements
- Added the ability to fallback to other Triggers for display and dynamic information purposes, when the filters for your Modern Aura are not met. This is big and re-enables many WeakAuras magic!
- Lots of fixes to Progress Bars, Textures
- Fix Stack Count Leak
- Enable Aura (Modern) on Text & Textures
- Fix Blizzard CDM Text _sometimes_ appearing at a strange anchored point.
- Fix Multi Rank Support for CDM
- Aura (Modern) fixes

## 0.35.1
- Added Stack Count, Remaining Time to Aura (Modern) for available triggers
- Lua Error fixes
- Condition improvements
- Add "Show if Unit Doesnt Exist" for Aura (Modern) for Target/Focus/Target of Target/Target of Focus
- Add new condition for Aura Missing for Aura (Modern) - Allows for desaturating
- Added warning when trying to use any other text other than hardcoded, %p, %s and %n on an Aura (Modern)
- Fix anchoring of Smart Group / Party / Raid for Modern Aura
- Fix Player/Unit Info Target Trigger firing when Secret

## 0.28.1
- Fix LUA error involving secretive text

## 0.28.0
- Add Spell - Spell in Range trigger

## 0.27.1
- Re-added range features

## 0.26.6
New: Modern Aura Group
- New group type for Aura (Modern) displays. Use this group when using Aura (Modern)
- Missing and Always displays keep their place in the flow
- Aura (Blizzard) renamed to Aura (Modern)
- Can be placed in Dynamic Groups again, with a warning that growth may be limited
- Swipe Color moved to the end of the Icon settings
- Aura (Modern) Settings are hidden inside a Modern Aura Group, which handles layout instead
- Aura (Modern) Settings and Swipe Color now apply to all selected displays
- Glow type and padding options now work when several displays are selected
- Paste Display now copies Aura (Modern) settings and sort
- Smoother combat end: queued updates are spread across frames
- Fewer unit refreshes on combat and restriction changes
- Modern Aura Group re-anchors once per event
- Sounds only re-register when changed
- Fewer rebuilds during combat
- Sliders no longer rebuild the whole options panel
- Fixed an error when anchoring Missing displays inside a group
- Fixed the group preview box appearing in the wrong spot
- Fixed off-centre layout in centered growth
- Fixed the anchor selector not being clickable

## 0.22.1
New
- **Show On:** Aura(s) Found, Aura(s) Missing or Always, laid out like Aura (Legacy). Missing and Always work on Icon displays for Player, Target, Focus, Pet, Target of Target and Target of Focus.
- **Remaining Time filter:** show the aura only while its time left is in a range (for example, less than 5 seconds). Icon displays only.
- **Total Duration filter** (=, <= or >=): filter auras by their full duration.
  - <= works on every display type and replaces the old Maximum Duration option. Existing settings carry over.
  - = and >= work on Icon displays only.
- **Approximate Match** for Debuffs on Player, Pet, Smart Group, Party and Raid, which Blizzard hides from spell ID filters in combat. Enable this to attempt to display filtered spell ID debuffs on the aforementioned units.
- **Dynamic Groups:** Aura (Blizzard) displays can now be placed in Dynamic Groups when they watch one unit. You still cannot place Smart Group, Party, Raid etc into dynamic groups, but you can Anchor to Unit Frames, Nameplates, and control their Growth direction under the Display tab.
- **Glow elements:** Action Button Glow, Pixel Glow, Autocast Shine and Proc Glow all animate on Aura (Blizzard) displays, in and out of combat.
- **Glow in the last seconds:** turn a Glow on with a "Remaining Time < X" condition, or with the Remaining Time filter.
- **Status line:** the trigger shows whether your selection works in combat.
  - Green: it works.
  - Orange: it works with a limit.
  - Red: it won't work, with the reason.
- **Desaturate while missing:** a new display option for the Missing icon.

Changed
- **Preview notice:** the "won't display in combat" notice only appears for selections Blizzard always refuses. It no longer appears for spells Blizzard never hides, or when Approximate Match is on.
- **Sounds note:** when spell ID filtering won't work, the status line says that sounds set in Actions still play.
- **Time inputs:** Remaining Time, Total Duration and Aura Duration accept a decimal comma (for example 1,5).

Known limitations
- With Total Duration = or >=, or Approximate Match on an Icon, the countdown text shows as the swipe's own countdown numbers. It keeps your text's font, colour, position and format.
- With Total Duration = or >=, auras that match are drawn on top of each other in one spot.
- Approximate Match can also match a different Debuff with the same duration and dispel type.

Fixes
- **Dynamic Group error:** fixed a Lua error when a Dynamic Group positioned an Aura (Blizzard) display.
- **Spanish (Mexico) error:** fixed a Lua error when opening a Stop Motion element's options on esMX clients.
- **Translations:** fixed Simplified Chinese, Traditional Chinese and Russian texts that left out a name they should show.

## 0.13.5
- Fixed Spell Cooldown conditions checking the wrong spell rank. Range, usability and insufficient-resource checks now follow the rank being tracked, even if you entered a higher rank you haven't learned yet. Exact Spell ID settings are still respected.

## 0.13.4
- Combined Blizzard CDM Essential and Utility into one **Cooldown** trigger. Spells are detected in either category, and existing triggers convert automatically while preserving their settings.
- Fixed delayed GCD refreshes on **Spell → Cooldown/Charges/Count**.
- Fixed **Spell → Global Cooldown** trigger
- Added optional **class-pack CDM setup** function: ForeverAuras.SetupClassPackCDM
- When called, it enables CDM, populates Tracked Buffs, sets viewer visibility to Always, and enables ForeverAuras' **Hide Blizzard's CDM** option.
- Extended setup to restore hidden spell cooldowns to Essential or Utility while preserving already-displayed spell placements and excluding item entries from this step.
- Setup waits until out of combat, preserves unrelated settings, backs up the original configuration, and prompts for a reload when required.
- Added **Item → Ammo** trigger type.
- Supports count conditions and optional comma-separated item IDs. Leaving the filter blank counts all carried ammo; bank storage is excluded.
- Added restriction warnings for supported trigger checks and Legacy Aura spell IDs.
- Standardised the warning to one red line: **"Secret detected. Some features may be restricted in combat."**
- Removed the old Health explanation and extra warning headings.
- Added progress texture support for restricted health, power and Blizzard Aura timers.
- Simplified spell ID tooltips and missing-rank messages.
- Fixed stale CDM state keeping removed or expired debuffs visible.
- Buff observers now attach when triggers are configured, before their first activation.
- Fixed valid spell cooldowns being skipped in "Not Displayed" because they contained buff-slot metadata.

## 0.8.6
- Fixed wand cooldown text and unwanted icon desaturation for Spell and CDM cooldown triggers. Enabled automatically.
- Improved temporary weapon-enchant and imbue detection, icons, equipment updates and expiry handling.
- Preserved observed weapon-enchant swipe duration through zoning.
- Added pulsing border and glow styles for supported Blizzard Aura highlight conditions.
- Added anchoring support for Ellesmere nameplate health bars.
- Fixed automatic text placement when text dimensions are restricted.
- Fixed restricted GUID handling in unit-name coloring.

## 0.7.1
Thanks [Anouhschka](https://github.com/Anouhschka)!
- Fixed errors when selecting invalid or forbidden frames as anchors.
- Fixed the frame picker confirming a previously hovered frame.
- Prevented the frame picker from selecting the ForeverAuras options window.
- Preserved texture and font-string anchoring when "Set Parent" is disabled.

## 0.7.0
- Dispel Type Indicator sub-element is now "Dispel Type Icon" and "Dispel Type Border", and the visuals on the border have been corrected.

## 0.6.21
- Performance Fixes
- Conditioning Aura Highlight fixes for Blizzard Aura
- Aspect Ratio / Zoom fixes for Blizzard Aura

## 0.6.12
- Fix GCD text issues once and for all, including in combat
- Fix Spell Cooldown "On Cooldown" conditioning
- Fix Debuffs via CDM on Target Swipe / Text showing "0"

## 0.6.0
- Fix Shadow Text Offsets
- Fix Dispel Indicator display for Blizzard Aura Trigger
- Add Spell -> Queued Action Trigger
- Add Condition for Spell Usable (when readable) to CDM Trigger
- Add Specialization Load condition for Forever - Note this is only activated when the last talent for each Specialization is known.

## 0.3.3
- Fix Spell ID Integration from iterating and causing crashes

## 0.2.1
- Fix previews of Blizzard CDM / Blizzard Aura Trigger
- Using the Blizzard Aura trigger, you can now add spell IDs using just one spell ID to match all names, similar to Aura (Legacy) logic
- Blizzard Aura Triggers "Force Perfect Pixel Border" is now usable
- Remove warning about being unable to save auras

## 0.1.217
- Added remaining time to CDM Buff/Debuff

## 0.1.212
- Fix Name multi matching Buff/Debuff CDM Trigger

## 0.1.210
- Fix CDM Trigger Combat handler
- Add Spell in Range condition

## 0.1.203
- Substantial performance fix for Blizzard CDM Trigger
- Fixed fonts not displaying on first click
- Fix multi select conditioning
- Fix group select -> conditions

## 0.1.196
Improved the functionality of the Aura (Blizzard) trigger
- Added Name(s) and Exact Spell ID filter options
- Added allowed conditions for Blizzard Auras
- Improved wording

Improved the functionality of the Blizzard Cooldown Manager Trigger
- GCD Features now properly work
- By default, adding a spell into CDM will not display if you do not know the spell
- Added "Disable Spell Known Check"
- Added Name(s) and Exact Spell ID filter options

Misc fixes
- Fix several backend APIs
- Fix text being blank on Client Notice

## 0.1.180
- Improved Blizzard Aura integration

## 0.1.168
- Minor fixes for CDM

## 0.1.165
- Minor fixes for CDM Previews
- Rename CDM Trigger Dropdowns

## 0.1.161
- Fix spell cost overlay ignoring borders

## 0.1.160
- Blizzard Cooldown Manager trigger fixes.
- No longer use AuraContainer at all.

## 0.1.148
- Added new Trigger type "Blizzard Cooldown Manager"
- Added option to Hide Blizzards CDM.
- Note, the Blizzard CDM needs to be enabled for the trigger to work. If using these triggers in your Aura, the intended design is to enable the Hide Blizzard CDM option.

## 0.1.114
First released version to Curseforge for WoW Forever Beta
- Change anchor prefix from `WeakAuras:` to `ForeverAuras:`
- Fix EnchantIDs for Weapons
- Add Client save warning
- Add ItemStatus.lua
- Spelling fixes

## 0.1.103
- Add function to check if a SpellID is secret
- Change addon icon
- Remove CC warnings for other addons

## 0.1.101
- Remove "Secret Aura" type and move Blizzard controlled auras under the regular auras section on the trigger tab

## 0.1.94
- Add Private Auras warnings for Blizzard controlled auras

## 0.1.90
- Initial Repo commit after fork and adjustment of [WeakAuras2](https://github.com/WeakAuras/WeakAuras2/releases/tag/5.22.0)