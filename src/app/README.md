# Night City Menu

A themed trainer / mod menu for Cyberpunk 2077, built on Cyber Engine Tweaks (Lua only, no other dependencies).
Opens together with the CET overlay.

## Pages
- **Player**: invulnerability, infinite stamina / oxygen / RAM / charges, max cyberware capacity, carry capacity, never wanted, wanted-level control, heal / refill
- **Combat**: infinite ammo (no reload), no spread/recoil, damage multiplier (x2–x100), ammo top-up
- **Progression**: level, street cred, attribute / perk / relic points, the five skills, eddies (give/take)
- **Inventory**: crafting & quickhack component presets, give-by-TweakDB-ID with validation, a full item browser (search, category filter, quality colours, favourites, paging)
- **Vehicles**: repair, flip upright, lift, invulnerable vehicles, auto-repair, garage (unlock/remove any player vehicle, unlock all)
- **World**: time presets and slider, freeze time, slow motion with speed slider, weather presets, lock weather
- **Teleport**: saved locations (rename, reorder, delete, distance), back-history, blink forward, nudge up/down, coordinates
- **Settings**: 4 colour themes, text size, toasts, HUD overlay (corner), remember toggles, panic button, diagnostics log

## Hotkeys
Every toggle plus: heal, refill, clear wanted, ammo, blink, teleport back, save location, repair, flip,
HUD on/off and PANIC. Bind them in CET overlay -> Bindings.

## Files
`config.json` (created automatically) stores settings, enabled toggles, saved locations and favourites.
Errors never crash the game: they show as red toasts and in Settings -> Diagnostics, and in
`NightCityMenu.log` next to this file.
