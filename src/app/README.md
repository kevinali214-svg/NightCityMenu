# Night City Menu 2.0

A trainer / mod menu for Cyberpunk 2077 built on Cyber Engine Tweaks. Single-player only.
It opens together with the CET overlay (the `~` key by default).

## Requirements
- Cyberpunk 2077 (developed and tested on patch 2.51)
- Cyber Engine Tweaks for your game patch
- Optional: **Codeware**, only for the Spawner page (spawning NPCs and vehicles). Everything else works without it.

## Install
Unpack the archive into your Cyberpunk 2077 folder (or install it with a mod manager). The files belong in
`bin\x64\plugins\cyber_engine_tweaks\mods\NightCityMenu\`.

To uninstall, switch your toggles off first (Settings -> Disable all features, or the PANIC hotkey), then delete
that folder.

## Pages
- **Home**: status tiles, quick actions, your pinned favourites, what is switched on, and a tile for every page
- **Player**: invulnerability, auto heal, last stand (slow motion at low health), status immunity, fast health regeneration, custom field of view, zoom, infinite stamina / oxygen / RAM / charges, super jump, double jump, charged jump,
  air dash, run speed, noclip, bonus health / armor / RAM, no cooldowns, invisibility, never wanted, wanted level,
  self buffs, quick save
- **Combat**: infinite ammo, no recoil, fire rate, extra projectiles, bigger magazine, fast reload, bullet effects,
  always critical, headshot damage, one-hit kills, damage multiplier, kill and freeze auras, aim powers, weapon builds
- **Aim & ESP**: aimbot (head or chest, circle size, range, smoothing), ESP overlay (boxes, skeletons, names,
  distance, health, snaplines, off-screen arrows), chams, radar, custom crosshair, world ESP (loot containers,
  dropped items, vehicles), target info, threat counter, compass (tracked quest, map pin, saved locations), location markers, hit marker, damage numbers,
  combat statistics, kill feed, vitals bars with a low-health warning; every overlay can be moved
- **Progression**: level, street cred, attribute / perk / relic points, skills, eddies, XP multiplier, shop discount, free crafting and upgrades,
  quest facts
- **Inventory**: give any item in the game: search, categories, favourites, recently given, kits (a set of items in one click),
  give by TweakDB ID
- **Loot**: loot spawner (random gear by kind, rarity and tier, dropped or given) and loot editor
  (tier of a weapon or piece of clothing; install, replace or remove its mods and attachments)
- **Vehicles**: speedometer, repair, flip, doors, windows, lights, horn, radio, invulnerable vehicles, drive or blow up any
  vehicle, garage
- **World**: time of day, freeze time, time lapse, slow motion, bullet time while aiming, stop time, weather, random weather, autosave timer, break reminder, chaos actions
- **Teleport**: map pin, tracked quest objective, where you look, a temporary beacon, saved locations (sortable, shareable as text, next / previous hotkeys), back-history, blink, coordinates
- **Scenes** (adult content): play the game's own two-person intimate scenes on two NPCs you pick. Needs
  Appearance Menu Mod. Adult NPCs only.
- **Spawner** and **NPC Control**: spawn NPCs and vehicles, squads; command, befriend, freeze or remove NPCs
- **Graphics**: FPS counter, live graphics settings, presets
- **Lua Console**: run your own Lua against the game
- **Settings**: themes, text size, window opacity, effects, toasts, HUD, profiles (the whole setup under a name, shareable as text), diagnostics

## Hotkeys
Every toggle and most quick actions can be bound in the CET overlay -> Bindings, under Night City Menu.
The PANIC hotkey switches every feature off at once. Restore brings those toggles back.
Clean screen hides everything the menu draws over the game without switching anything off.
Zoom, noclip, slow motion, stop time and the aimbot can also be bound as keys to hold (listed as "Hold: ...").

## Good to know
- Right-click a toggle's name to pin it to Favourites on the Home page.
- Quick save before using Quest facts, Chaos, or anything else you might want to undo.
- Spawned NPCs and vehicles are not stored in your save.
- Errors never crash the game: they show as red toasts and in Settings -> Diagnostics.

## Files
`config.json` (created automatically) stores your settings, enabled toggles, saved locations and favourites.
`config.bak.json` is the copy from before your last change; the menu falls back to it if `config.json` cannot be read.
`live.log` is the menu's own log; attach it when you report a problem.
