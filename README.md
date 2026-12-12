# Night City Menu — dev workspace

```
src/loader/init.lua   the loader: the only file CET loads. Rarely changes.
src/app/              the menu itself. Everything here hot-reloads in the running game.
tools/test.ps1        compile with LuaJIT + full run in a mock CET (incl. hot-reload tests)
tools/deploy.ps1      test, then copy into the game (only if tests pass)
tools/watch.ps1       deploy automatically on every save in src/
tools/mockcet.lua     the mock CET environment used by test.ps1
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
