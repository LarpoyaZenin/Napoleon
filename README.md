# Napoleon

A native macOS game launcher, engineered for **Apple M1 Pro · 16 GB unified memory · ARM64 · macOS Tahoe**.

Swift 6 · SwiftUI · SwiftPM · strictly native ARM64 · zero third-party dependencies.

---

## What Napoleon does

- **Game directory discovery** — scans a configurable game directory (default `~/Documents/Data/`), strictly read-only.
- **Executable identification** — parses real binary headers: PE32/PE32+ (x86, x86-64, ARM64) including import tables, Mach-O (ARM64/x86-64/universal), Xbox `.xvd` images. Extension-less native binaries are recognized by magic bytes.
- **Honest compatibility verdicts** — file recognition is never conflated with compatibility. Each title gets a per-executable technical report with the reasoning, not just a status.
- **Modular execution backends** — native Mach-O execution is ready; Windows compatibility layers and Xbox console execution are reported honestly as unavailable, with the technical reason.
- **Hardware diagnostics** — real measurements from sysctl/Mach/Metal (no fabricated numbers), OSLog-structured logging, in-app log viewer, per-app memory footprint.
- **Persistent settings** — game directory, accent color, scan-on-launch, verbose logging (UserDefaults; validated before use).

## Current game compatibility status

The configured `~/Documents/Data/` directory contains an **Xbox Series X|S GDK console build**
(`game_scarlett_master.exe`, `gameos.xvd`, GDK/Xbox Live imports). Napoleon's verdict:

> **Xbox Series X|S console build — cannot run on macOS.**

Reasoning (verified at binary level):
1. It is a Windows PE32+ x86-64 image built against the **Microsoft GDK for Xbox console**.
2. It imports **console-only system libraries** (`d3d12_xs.dll`, GDK/Xbox Live runtime) that exist
   only inside the Xbox console OS shipped alongside the title (`gameos.xvd`).
3. Wine/CrossOver/Whisky implement the *Windows* API, not the Xbox console OS — they cannot run this binary.
4. Rosetta translates Intel *macOS* binaries, not Windows PEs.
5. There is no legitimate, documented way to execute Xbox GDK console titles on Apple Silicon.

Napoleon catalogs the title, displays the full reasoning, and **refuses to launch it**. It does not
modify, decrypt, or circumvent game files. Native (Mach-O ARM64/universal) and Rosetta-capable
(Intel Mach-O) games placed in the directory **will** be launchable through the native backend.

## Build & run

Requirements: macOS with **Command Line Tools** (full Xcode not required) on Apple Silicon.

```sh
cd ~/Documents/Sanketh/Napoleon
swift build -c release --arch arm64   # compile
zsh Scripts/build_app.sh              # build + assemble + sign build/Napoleon.app
open build/Napoleon.app               # run the app
```

### Other targets

```sh
swift run NapoleonCLI                 # headless diagnostics (hardware + full scan report)
swift run NapoleonTests               # test suite (16 tests)
swift build                           # debug build
```

### Why SwiftPM instead of an .xcodeproj

Xcode.app is not installed on this machine (`xcodebuild` is unavailable; only Command Line Tools).
SwiftPM is Apple's native build system and produces the same native ARM64 binaries; the
`Scripts/build_app.sh` script assembles a standard `Napoleon.app` bundle with `Info.plist` and
ad-hoc code signature. If Xcode is later installed, a project can be generated from the same sources.

## Architecture

```
Sources/
├── NapoleonCore/            # UI-free core logic (also used by CLI + tests)
│   ├── Models.swift         #   All domain types
│   ├── PEAnalyzer.swift     #   PE header + import-table parsing, Mach-O magic, marker scan
│   ├── CompatibilityService.swift  # Verdict engine (the honesty layer)
│   ├── GameScanner.swift    #   Actor-based read-only directory scanner
│   ├── LaunchService.swift  #   Backend registry: native / Windows-compat / Xbox console
│   ├── HardwareService.swift#   sysctl + Mach + Metal measurements
│   └── Log.swift            #   OSLog + in-memory ring buffer
├── Napoleon/                # SwiftUI application
│   ├── App/                 #   Entry point, AppState (@MainActor @Observable)
│   └── UI/                  #   RootView, Dashboard, Library, Details, Diagnostics, Settings
└── NapoleonCLI/             # Headless diagnostics runner (build/CI smoke tests)
Tests/NapoleonTests/         # Test runner executable
```

Design principles:
- **Strict Swift 6 concurrency** — scanner is an actor; UI state is one `@MainActor` observable.
- **Bounded I/O** — scanning reads metadata plus small header regions only; a 207 GB directory
  scans in well under a second. Game archives are never opened.
- **No idle polling** — memory sampling runs only while a view displays it.
- **Measured, not invented** — see Performance below for actual numbers on this machine.

## Performance (measured on this M1 Pro)

| Metric | Value |
|---|---|
| App binary size | 1.3 MB |
| CLI cold start + full scan of 207 GB directory | ~0.58 s |
| Warm scan (same directory) | ~0.07–0.08 s |
| Peak RSS during active scan | ~55 MB (transient; drops after completion) |
| Idle CPU usage | zero (no polling loops; sampling only while visible) |

## Known limitations

- No `.xcodeproj` (Xcode not installed). Sources build identically with SwiftPM.
- Settings window is the standard SwiftUI Settings scene.
- App icon: none yet (works fine with the default).
- The app is not sandboxed; it reads the game directory directly. If sandboxing is ever added,
  security-scoped bookmarks must be introduced for directory access.
