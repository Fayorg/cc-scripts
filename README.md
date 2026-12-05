# cc-scripts

ComputerCraft (CC: Tweaked) programs for our ATM9 server, organised as packages that any
in-game computer can install and update from this repo.

## In-game

On a new computer (advanced, normal, turtle or pocket), paste this with Ctrl+V:

```
wget run https://raw.githubusercontent.com/Fayorg/cc-scripts/main/install.lua
```

Add package names at the end to install them in the same step. Then:

```
ccpkg list                    what's in the repo (* = installed)
ccpkg install <pkg...>        install, with dependencies
ccpkg update [--force]        update everything installed (ccpkg included)
ccpkg remove <pkg...>         uninstall (unused dependencies go too)
ccpkg status                  what's installed here
ccpkg role <command> [args]   run a command on boot, restart it if it crashes
ccpkg role none               stop running anything on boot
ccpkg autoupdate on|off       check for updates on boot (default: on)
ccpkg branch <name>           follow another branch, e.g. to test changes
```

So the usual loop is: push to GitHub, then reboot the computer (or run `ccpkg update`).
Hold Ctrl+T to stop a running role and get a shell.

What gets written on the computer:

```
/packages/<name>/       installed packages (same layout as this repo, minus emu/)
/packages/.state        installed packages and the commit they came from
/bin/<command>.lua      launchers for each package command (on the shell path)
/startup/ccpkg.lua      boot: path, update check, role
/.settings              per-computer settings, never touched by updates
```

Updates use one GitHub API call when nothing changed and two when something did.
GitHub allows 60 per hour for the whole server, which a boot-time check on a handful of
computers won't reach. Files are fetched from the exact commit, so a push is picked up
immediately (no 5-minute cache).

## Repo layout

```
install.lua                first-time setup (fetched with wget run)
packages/
  ccpkg/                   the package manager
  comb-sorter/             Productive Bees combs: rates per hour, centrifuge or straight to output
  crypto-board/            live crypto prices on a monitor, tap a coin for its live page
  lib-ui/                  shared drawing helpers (a library)
  demo-dashboard/          example app: ME storage on a monitor
    manifest.lua
    main.lua
    emu/                   emulator scenarios (never installed in-game)
export.lua                 sends a computer's files out of the game (see below)
tools/emu/                 emulator harness and renderer
tools/import.mjs           unpacks those exports on the Mac
emu                        emulator command
```

### Bringing scripts in from the game

On each computer whose scripts should move into the repo, paste:

```
wget run https://raw.githubusercontent.com/Fayorg/cc-scripts/main/export.lua
```

It changes nothing on the computer. It uploads its files (except `rom`, floppy disks and
anything ccpkg installed) plus a list of what's attached, such as monitor sizes,
peripheral types and methods, and what's in each inventory, as an unlisted paste that is
deleted after a week. Then it prints a code. On the Mac:

```sh
node tools/import.mjs <code> [more codes...]
```

Each computer lands in `imports/<id>-<label>/` (git-ignored) with its `files/`, a
`computer.json`, and a draft emulator `scenario.lua` with the monitors already sized.

CC only shows an item's NBT as a hash, so data such as the stats of bees in Productive
Bees cages isn't in the inventory listing. To include it, attach an Advanced Peripherals
**Block Reader** whose front touches the container. It places facing you, like a
furnace. The export then carries the full NBT of the block it faces, items included.

### Adding a package

Create `packages/<name>/manifest.lua`, a single Lua table:

```lua
{
  description = "What it does, in one line",
  type = "app",                                  -- or "lib" for shared code
  depends = { "lib-ui" },                        -- libraries it uses
  commands = { ["my-app"] = "main.lua" },        -- command name -> file
  settings = { ["my-app.side"] = "top" },        -- per-computer settings and defaults
}
```

- Read settings with `settings.get("my-app.side")`. Change them in-game with
  `set my-app.side left`. Keep anything that differs between computers in settings,
  not in the code. To give them descriptions that `set` shows, define them in the
  program with `settings.define` instead, as `crypto-board` does.
- `require("ui")` loads `ui.lua` from any library listed in `depends`. A package can
  also require its own files, e.g. `require("render")` for `render.lua` next to `main.lua`.
- Commands must be unique across packages.

## Emulator

Run any package on your Mac in [CraftOS-PC](https://www.craftos-pc.cc), with emulated
monitors and mocked peripherals, in a window or headless as a PNG snapshot.

```sh
./emu setup                           # once: installs CraftOS-PC + downloads CC's font
./emu list                            # packages and their scenarios
./emu run demo-dashboard              # window: click monitors, type; hold Ctrl+T to stop, R reruns
./emu snap demo-dashboard touched     # headless → .emu/out/demo-dashboard/touched/snapshot.png
./emu snap --all                      # every scenario; non-zero exit if a program crashed
./emu computer                        # blank computer with internet, to try install.lua
```

`snap` options: `-t SECONDS` (how long to run before capturing), `--scale N` (pixel size).
Each snapshot writes `snapshot.png` (all screens, real CC font and colours) and
`screens.txt` (plain text, handy for diffs).

The repo is mounted read-only at `/repo`, so in `run` mode you can edit a file, stop the
program (Ctrl+T), and press **R** to rerun with your changes. Programs are loaded by the
same code as the in-game launchers (`packages/ccpkg/run.lua`).

### Scenarios

A scenario describes what the computer is connected to. It lives in
`packages/<name>/emu/<scenario>.lua`; `default` is used when none is given.

```lua
return {
  computer = "advanced",   -- advanced | pocket | turtle | { width = 51, height = 19 }
  duration = 3,            -- seconds before a snapshot is taken
  run = "main.lua",        -- optional; defaults to the manifest's command, then main.lua
  args = {},               -- program arguments
  settings = { ["my-app.side"] = "left" },  -- settings.set() before start

  peripherals = {
    -- Emulated monitor, sized exactly like in-game (max 8x6 blocks).
    top = { type = "monitor", blocks = { 4, 3 } },        -- color = false for a basic monitor

    -- Anything else is a mock: functions or plain values.
    back = {
      type = "meBridge",                                  -- or a list: { "meBridge", "inventory" }
      methods = {
        listItems = function() return { { displayName = "Cobblestone", amount = 64 } } end,
        getTotalItemStorage = 1048576,
      },
    },
  },

  -- Events queued at a time in seconds: touches, redstone, rednet, keys...
  events = {
    { at = 1, "monitor_touch", "top", 10, 5 },
  },

  -- Fake web APIs: Lua pattern -> body (a table is sent as JSON), or a function
  -- returning body, status. With `http` set, any other URL fails (no real network).
  http = {
    ["api%.example%.com/prices"] = { btc = 97250 },
    ["api%.example%.com/limited"] = function(url) return "slow down", 429 end,
  },
  websockets = false,      -- hide http.websocket, e.g. to test a polling fallback

  setup = function() end,  -- optional: runs before the program (e.g. write files)
}
```

Leave `http` out to use the real internet (CraftOS-PC has HTTP on, like the server).

A scenario can build on another: `local s = EMU.load("default") s.events = {...} return s`.

Notes:
- Mocked peripherals return copies of tables, like real peripherals do.
- CraftOS-PC 2.8.3 bundles CC: Tweaked 1.112. ATM9 may run a slightly newer version.
- Advanced Peripherals blocks aren't emulated; mock the methods you use. Check method names
  and return shapes against the Advanced Peripherals docs for the version in ATM9.
- In `run` mode a basic (`color = false`) monitor still shows colour; snapshots render it in grey.
- CC's font is downloaded to `.emu/` rather than committed, because its licence isn't open.
