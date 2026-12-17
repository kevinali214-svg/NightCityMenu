# Night City Menu — development notes

```
src/loader/init.lua   the loader: the only file CET loads. Rarely changes.
src/app/              the menu itself. Everything here hot-reloads in the running game.
tools/test.ps1        compile with LuaJIT + runs in a mock CET: 9 environment profiles (see below)
tools/deploy.ps1      test, then copy into the game (only if tests pass)
tools/watch.ps1       deploy automatically on every save in src/
tools/mockcet.lua     the mock CET environment used by test.ps1
tools/package.ps1     test, then build dist/NightCityMenu-<version>.zip for release (no config, no logs, release flag set)
```

## Live workflow
1. `powershell -ExecutionPolicy Bypass -File tools\watch.ps1` (leave it running)
2. Start the game, load a save, open the CET overlay (`~`).
3. Edit anything under `src/app/`. On save: tests run → deploy → the menu swaps to the new build
   about a second later, with your enabled toggles restored. A toast says "Hot reloaded build N".

If tests fail, nothing is deployed and the game keeps the last good build. If a build somehow fails
to load in the game, the loader keeps the previous build running and shows the error.

## Rules for app code
- Use the injected `require`, `registerForEvent`, `registerHotkey`, `Observe*`, `Override`: they are
  proxies from the loader. Never call CET's originals directly from app code.
- Register Observe/Override in `onInit` (Features `init` hooks). Hotkeys at load time.
- A hotkey ID that did not exist when the game started needs CET "Reload All Mods" once.
- Changes to `src/loader/` also need "Reload All Mods" once (deploy.ps1 tells you).
- Every feature's `disable` must fully undo its `enable`: hot reload relies on it.
- App code has no `_G` in the game (the mock has one). Read an optional global inside `pcall(function() return name end)`.

## Working on the menu
- Edit only `src/`. After changes run `tools\deploy.ps1` (or rely on a running `watch.ps1`).
- Other mods are read for game API names only; no code is copied from them.

## Stability rules (added with the spawner / NPC control / Lua console)
- Draw through `local ImGui = require("modules/gui")`, never the global `ImGui`. The guarded layer
  remembers every open scope (windows, children, tables, IDs, colours, style vars). `UI.Guard(label, fn)`
  runs a draw function protected and closes whatever it left open, so a Lua error in one page cannot
  leave ImGui unbalanced. The whole `onDraw` is wrapped the same way.
- Entities are remembered by ID, never by handle (`modules/entities.lua`). Look the handle up again
  with `E.Resolve(id)` every time; a despawned or streamed-out entity is then simply nil.
- Anything that changes the world from a button runs through `Core.Defer` (next game update), not
  while the overlay is being drawn.
- Spawns go through `E.Request`: queued, one per 0.3 s, capped (settings + hard caps), paused while
  the frame rate is very low, deleted again if they never appear. Spawns are not persisted in saves.
- `W.BeginDisabled(cond)` / `W.EndDisabled()` keep their own stack; never pass the condition twice.
- Things measured in the running game that the mock cannot show:
  - `ImGui.SameLine(0, spacing)` does not keep items on one row in this CET. Use `W.SameLine(spacing)`.
  - `TweakDB:GetRecords("gamedataItem_Record")` returns plain items only. The item list reads every item class
    (`RECORD_CLASSES` in `pages/inventory.lua`); weapons and clothing are classes of their own.
  - A record's stat multipliers belong to the game's per-level formulas. Show the additive "...Base" stats of a record,
    and the finished stats only for an item the player owns (`modules/itemdata.lua`).
  - The HUD layer's virtual window is laid out in screen pixels.
  - `GetDesiredSize` of an ink image returns the size it was given, not the picture's own. Only a widget that
    sizes itself (`SetFitToContent(true)`) and is drawn at an opacity above zero reports the real size; the
    picture module keeps a 1% copy for that.
  - Aimbot (`pages/visuals.lua`), all traced frame by frame in game:
    - Turning the camera (`SetLocalOrientation` on the FPP camera component) shows at once and leaves walking alone.
      The weapon and arms stay with the body, so the gun's `GetWorldForward()` is off the view by the camera's turn;
      shots still go to the middle of the view. The body is brought round once the camera is just over a degree off it.
    - A body turn (`adjustTransform`, rotation 0.01 s) is about 0.92 done on the next update and 0.98 on the one after,
      and takes over walking while it runs. On the picture after it is asked for the game holds the view level
      whatever `pitchMin/pitchMax` say; a tilt on the camera's local orientation adds to the view and covers that.
    - `pitchMin = pitchMax` pins the up/down angle exactly, one frame later.
    - While aiming down sights the picture is zoomed but the reported field of view is not; the zoom is measured from
      the game's own projection.
    - `TargetingSystem:LookAt` cannot be called from Lua (its request is an out-parameter), so the mod's script file
      (`src/redscript/NightCityMenu.reds`, installed to `r6\scripts\NightCityMenu`, read only when the game starts)
      hands a request built in Lua to it. It turns body, arms and weapon together and leaves walking alone. The request
      needs `maxDuration` set or it ends at once. Asked for on every frame it holds a still target exactly; a target
      crossing the view is trailed by about the request's duration, so the point asked for is put ahead by that much.
      Without the script file the camera turn below is used.
  - The game has no script API for a quest's trigger areas. Quest teleports stop short of the marker instead
    (`Teleport.ToQuest`) and check for walkable ground with the navigation system
    (`GetNearestNavmeshPointBelowOnlyHumanNavmesh`, wrapped by `Entities.GroundAt`).
  - `IsPausedState` cached in `Core.cache` is only refreshed while the game runs; overlays ask `Core.Paused()`.
  - What a mod or quickhack does is text on its `OnAttach()` / `OnEquip()` packages (`UIData()`), with `{int_N}`,
    `{float_N}` and `{stat_N}` placeholders (`D.Effects` in `modules/itemdata.lua`).
  - Iconic perk fusion (`modules/fusion.lua`): `TweakDB:CloneRecord`, then `SetFlat` of the `OnAttach` / `OnEquip`
    lists as a Lua table of TweakDBIDs, works. The copy survives save + full restart (rebuilt in
    `onInit` before the save loads) and is rebuilt again harmlessly on hot reload. Perks fire on another weapon
    unless they belong to a mechanic it lacks (Tech charge perks do nothing on a Power revolver).
- The Armory page (`pages/armory.lua`) owns everything about items: its Quick give and Loot roll tabs draw parts of
  `pages/inventory.lua` and `pages/loot.lua`, which are no longer pages of their own.
- Game pictures (`modules/picture.lua`) are widgets on the game's HUD layer, reached through Codeware. Pages only call
  `Picture.Request(icon, title, caption)` while drawing; the widget itself is created, moved and hidden from `onUpdate`.
  Item and vehicle details (`modules/itemdata.lua`) are read in a deferred action, never while drawing.
- The Lua console only runs text typed into it or snippets saved from it. Do not add file loading,
  auto-run or any channel that lets something other than the person at the keyboard supply code.

## Test profiles (`tools\test.ps1`, `-Only <name>` for one)
| profile | what it simulates |
|---|---|
| full | every page, button, toggle and hotkey; spawner, NPC control and console scenarios; hot reload of good and broken builds |
| bare | no Codeware, older ImGui without draw lists / BeginDisabled / multiline input, no debug library |
| narrow | 150 px of content width, 1280x720 screen |
| chaos (5 seeds) | 12% of all game API calls throw at random: nothing may reach the loader, ImGui must end every frame balanced |
| stress | 20,000 items, 6,000 characters, 1,500 vehicles; 1,440 frames clicking everything with spawn spam; frame time and memory checked |
| release | the full run on a build stamped as a packaged release, as the zip is: nothing reloads by itself, a requested reload still works |

API reference for NPC / vehicle calls: the installed Appearance Menu Mod (read for which game
functions exist and how they are called on this patch; no code copied).
