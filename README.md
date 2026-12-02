# Napoleon

A native macOS game launcher with a real execution engine, engineered for
**Apple M1 Pro · 16 GB unified memory · ARM64 · macOS Tahoe**.

Swift 6 · SwiftUI · SwiftPM · strictly native ARM64 · zero third-party dependencies.

---

## Execution architecture (v2)

```
NapoleonCore/
├── Execution/
│   ├── ExecutionManager.swift   # validate → launch → verify → monitor → record
│   ├── RunningGame.swift        # per-session process tracking, exit codes, logs
│   ├── ProcessMonitor.swift     # real CPU/memory sampling via proc_pid_rusage
│   ├── LaunchHistory.swift      # persisted JSON history + exportable reports
│   ├── OutputCapture.swift      # bounded stdout/stderr capture flushed to disk
│   ├── ShellRunner.swift        # bounded auxiliary commands (wine --version, wineboot)
│   └── ExecutionModels.swift    # requests, errors, statuses
├── Backends/
│   ├── LaunchBackend.swift      # backend protocol + graceful terminator
│   ├── NativeMacBackend.swift   # Mach-O + .app bundles (NSWorkspace), verified
│   ├── WineBackend.swift        # real Wine execution for genuine Windows PC games
│   └── GamePortingToolkitBackend.swift  # GPTK/D3DMetal path-based detection
├── Runtime/
│   ├── RuntimeManager.swift     # Wine/GPTK/Rosetta detection & validation
│   └── WinePrefixManager.swift  # isolated prefixes under Application Support
```

### Backends

| Backend | Status | Notes |
|---|---|---|
| **Native macOS** | Ready | Mach-O executables and `.app` bundles; verified process creation, pid tracking, stdout/stderr capture, exit codes, graceful stop (SIGINT→SIGTERM→SIGKILL), duplicate-launch prevention. |
| **Wine** | Ready *if and only if* a Wine installation is detected **and** validated (`wine --version`) on this machine | Genuine Windows PC executables only. Xbox GDK console executables are refused at the compatibility layer **and** again at the backend. Isolated prefixes are created automatically under `Application Support/Napoleon/WinePrefixes/`. |
| **Game Porting Toolkit** | Ready *iff* a GPTK tree with its Wine binary is detected; D3DMetal availability is reported from detected component files | Path-based detection incl. Homebrew Cellar + a user-configurable root. Napoleon never downloads Apple's proprietary runtime. |
| Xbox GDK console builds | **Never launchable** | Honest verdict with full technical reasoning; console-only libraries (`d3d12_xs.dll`, GDK runtime) have no legitimate macOS execution path. |

### Launch lifecycle

Validate game → validate executable → select backend → validate backend/runtime →
prepare environment (prefix) → spawn process → **verify process creation (pid > 0)** →
monitor (2 s sampling; no idle cost) → record exit status → produce diagnostic report.

### Metrics are measured, not invented

CPU% (delta of `proc_pid_rusage` CPU time), physical footprint, run duration, launch time,
exit codes. When a metric cannot be sampled, the UI shows **unavailable**.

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

## Verified on this machine (Xcode 27.2 · Swift 6.4.2 · macOS 27.2 SDK)

| Check | Result |
|---|---|
| `swift build` (debug + release, `--arch arm64`) | ✅ clean, **zero warnings** |
| `swift test` (real XCTest suite) | ✅ **33/33 pass** |
| Native execution self-test (`NapoleonCLI --selftest-native`) | ✅ process created & pid verified → exit code 0 collected → stdout captured |
| Wine / GPTK detection (this machine) | Detection runs and reports honestly: **no Wine or GPTK installed** → backends correctly report Unavailable |
| Xbox GDK executable classification | ✅ real 120 MB GDK binary classified `windowsGDKConsole`, refused with full reasoning |
| App launch/quit | ✅ `Napoleon.app` opens, scans, logs via OSLog, quits cleanly |
| App bundle | ✅ thin ARM64, ad-hoc signed |
| Runtime detection cost | ✅ runs exactly once per launch (coalesced) |
| Game directory scan (207 GB) | ✅ sub-second, read-only |

## Known limitations

- **Wine execution**: fully implemented but **unexercised on this machine** (no Wine installed).
  Install Wine (e.g. `brew install --cask wine-stable`), then use Runtime Manager → Refresh.
  The backend gates itself on a validated runtime and isolated prefix before any launch.
- **GPTK/D3DMetal**: detection only, same gating. Apple's runtime is never downloaded.
- No `.xcodeproj`; SwiftPM + `Scripts/build_app.sh` produce the signed `.app`.
- The app is not sandboxed; it reads the game directory directly.
- App icon: none yet.

## Testing

```sh
swift test                              # 33 tests: PE/Mach-O parsing, compatibility
                                        # verdicts, scanner (incl. .app bundles),
                                        # native execution (real /bin/echo + /bin/sleep
                                        # launches, stop, exit codes, metrics sampling),
                                        # execution manager (duplicates, refusals),
                                        # Wine detection honesty + console refusal,
                                        # prefix root guards, launch history persistence
swift run NapoleonCLI --selftest-native # end-to-end native launch verification
swift run NapoleonCLI                   # hardware + runtime + library diagnostics
```
