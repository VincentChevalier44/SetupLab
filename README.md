<p align="center"><img src="assets/banner-animated.gif" alt="SetupLab, race engineering for Assetto Corsa" width="100%"></p>

# SetupLab — setup generator for Assetto Corsa

**Version 1.0 — beta 2.0.7.1** (`1.0.0-beta.2.0.7.1`) · Lua app for Custom Shaders Patch (free version 0.2.11 or newer) · MIT licence

SetupLab computes, for every car and track, a **qualifying** setup (practice, track day, hotlap, time attack, qualifying) and a **race** setup (full stint). It explains every setting, fits its model to your own laps, and refines the setup while you drive: it proposes a version, you try it in the pits in one click, keep or refuse each of its settings, and validate it.

The app is in **English by default**, with a full **French** translation, and **Spanish, Italian and German** translations made by AI (click the language badge in the header to pick a language). Spotted a translation mistake? [Report it in an issue](https://github.com/VincentChevalier44/SetupLab/issues).

📖 **Interactive user guide: [vincentchevalier44.github.io/SetupLab](https://vincentchevalier44.github.io/SetupLab/)** (updated with each version; [French version](https://vincentchevalier44.github.io/SetupLab/?lang=fr)). The guide is also in the app archive: `docs/notice.html`, French `docs/notice.fr.html`.

❤️ **Support the project: [Patreon WHK Racing](https://www.patreon.com/cw/WHKRacing)**. SetupLab is free and will stay free for everyone. I build it in my spare time; if you enjoy it and want to give a little help, you can support it from 1 € a month (cancel at any time).

<p align="center"><a href="https://www.patreon.com/cw/WHKRacing" target="_blank"><img src="assets/WHK-SetupLab-Patreon-support.gif" alt="Support WHK Setup Lab on Patreon" width="70%"></a></p>

---

## Contents

- [Features](#features)
- [Installation](#installation)
- [Quick start](#quick-start)
- [What SetupLab never does](#what-setuplab-never-does)
- [Beta status and known limitations](#beta-status-and-known-limitations)
- [Development](#development)
- [Project structure](#project-structure)
- [Support](#support)
- [Licence](#licence)

## Features

- **Qualifying and race setups** computed from the car's data files (tyres, aero, engine, gearbox, brakes, suspension, differential, DRS, ERS) and the track's AI line (curvature, slope, camber, DRS zones).
- **Every setting explained**: one sentence per proposed setting, its gain, the balance per corner; every untouched setting with its reason. Help on hover for every button and every app setting.
- **Start from the setup you want**: your current setup (your own, loaded from AC's menu, or the default one), the car's default setup, or your validated reference on the track; SetupLab evolves it version after version.
- **Review a proposal.** Use “Try” in the pits and “Modify…” to keep individual settings. SetupLab recalculates the combination before saving, trying or validating it. Required changes stay selected. The gain shown for a partial selection applies to the whole selection.
- **A guided flow**: a "Step N/4" card always at the top (Start, Drive, Try, Validate) with one main button for the next step.
- **Everything it takes into account, shown**: weather, air and track temperature, track grip, wet track, slow/medium/fast corners, chicanes, longest straight, share of full throttle and braking (SETTINGS tab); every setup setting is optimised or kept with its reason.
- **Compare your laps.** AC's official result is shown separately from the times used to evaluate a version. Neutralised laps, changes in track conditions and ABS changes are excluded from comparisons. Race pace uses the current session. Track memory keeps historical results. Calibration uses clean laps.
- **Refinement while you drive**: tick **SetupLab active** and drive. A proposal only comes after a minimum of clean laps and minutes with the current setup (both adjustable). On track, SetupLab says once that it has the minimum information and keeps analysing; the version is ready when you return to the pits.
- **Plan a race.** The RACE tab lists verified qualifying versions for the car, layout and track state. You can resume a race reference. Changing the race distance invalidates pending calculations and trials. Your entry takes priority for the current session. Check the lap count when the race restarts. Fuel requirements can produce a proposal on their own. If consumption exceeds the simulation range, the fuel plan still uses the full figure.
- **In-game update**: once per AC launch, SetupLab checks on GitHub whether a newer version is published; "Update" installs it in one click, after checking the archive's SHA-256 fingerprint (setting can be unticked).
- **In-game overlay**: while driving, whether the setup on track is better or worse than the previous one on your laps, the settings that changed most with their predicted gain, and what is left before the next proposal.
- **Track memory.** SetupLab records validated and locked setups per car, layout, session type and dry or wet track. A storage warning tells you when changes are pending or available only in the current session.
- **Rain** (CSP weather, Pure included): compound choice (slicks, intermediates, wets), pressures, wing, stricter driving aids; separate wet calibration. After the first reading, a change between dry and wet normally takes 20 seconds. AdvancedIA can confirm a change sooner if enabled.
- **Qualifying tyres**: on a dry track, a qualifying setup uses the softest compound of the mounted range (hypersoft, ultrasoft, supersoft, then soft), recognised by its name in English or French; a compound you refused, or one imposed in the settings, comes first.
- **Clear file names in the chosen language**: `SetupLab_Quali_v1.ini`, `SetupLab_Race_Wet_v3.ini`… (`SetupLab_Qualif_v1.ini`, `SetupLab_Course_Pluie_v3.ini` in French; `Clasif`/`Carrera`/`Lluvia`, `Qualifica`/`Gara`/`Pioggia`, `Quali`/`Rennen`/`Regen` in Spanish, Italian and German), numbered in sequence on the track; a comparable best lap can be added to a qualifying file name. Locked references keep their names. Automatic tidying depends on CSP’s Recycle Bin support and the checks described below.

## Installation

Requirements: Assetto Corsa with **Custom Shaders Patch 0.2.11** (the free version installed by Content Manager) or newer, previews included; offline or online.

1. Download the latest `SetupLab-….zip` from the [Releases](https://github.com/VincentChevalier44/SetupLab/releases).
2. **Close Assetto Corsa.** Follow the manual update instructions below if SetupLab is already installed. Extract the archive into `assettocorsa/apps/lua/`. The resulting `SetupLab/` folder should contain `SetupLab.lua` and `manifest.ini` directly.
3. In game, open **SetupLab** from the app bar or the setup screen. Three more windows exist: **SetupLab Track** (the same interface, opened from the app bar while driving: in a race you start on the grid), **SetupLab Overlay** (on track) and **SetupLab Debug** (diagnostics).

### Updating

Click **Update** while stationary in the pits to install a newer public release. The app checks the archive size, SHA-256 digest, manifest and file list. It verifies copies in staging, backs up affected files and reads the installed files back before requesting a restart. If a copy fails, it attempts to restore the previous files. If recovery is incomplete, close the game and reinstall manually.

The per-file index `files.sha256` protects locally edited files from replacement on indexed installations. A retired file goes to the Recycle Bin only when the old index confirms its contents. An older installation with only a list of names cannot establish that proof.

For a **manual update**, close Assetto Corsa and move the entire existing `SetupLab` folder to a backup location outside `apps/lua/`. Keep any local work, including `Notice-SetupLab`, tests and custom documentation. Extract the new archive into `assettocorsa/apps/lua/`. Keep the backup until you have checked the new install. Your setups, settings and track memory live outside the app folder and are kept. Since beta 2.0.7.1 the car model has changed: SetupLab measures its calibration and the track roughness again on your next laps.

## Quick start

1. Start a session, offline or online (practice, track day, qualifying or race). Open SetupLab **with the car in the pits** and wait for "Discovery finished". In a race session, see "During a race" in the user guide: from the grid, **SetupLab Track**, RACE tab, **Refine during the race**; the race setup is computed at the finish, for your next race.
2. Step 1, **Start**: choose **My current setup**, **Car's default setup** or **Resume my reference**. This activates SetupLab. Drive clean laps.
3. When a version is ready, it is announced at the top of the screen. In the pits, **Try v1** requests a load. Wait for confirmation. **Start over** can restore the previous setup if the verified file is still available.
4. Drive with it, then click **Validate v1** (or **Modify…** to refuse a particular setting first). SetupLab then asks: **Carry on refining** (a new version with your next laps, starting from it) or **Lock v1**.
5. On the RACE tab, choose **Start from qualifying vN** or **Resume my race vN** and enter the race lap count. SetupLab waits for confirmation of the selected setup. You can adjust the lap count while it checks the car. If the game fails to apply the setup, SetupLab cancels that start and goes into standby.

Every button, tab and setting is described in the [interactive user guide](https://vincentchevalier44.github.io/SetupLab/).

## What SetupLab never does

- Each save creates a **new setup file** in the car and track setups folder. The app preserves existing setup contents and leaves the game's physics untouched.
- It only writes **on your click**: "Car's default setup" (step 1), "Try", "Save", "Validate", "Lock", plus a backup copy of the current setup just before a load, when useful. One exception, announced on screen: when you change a SetupLab setup yourself in the setup menu and your real laps are faster with it, your version is saved as a new file, car stopped (a locked reference is never replaced).
- SetupLab checks file ownership and content before moving or renaming files. While stationary, it may recycle verified trial files, rejected versions and backup copies that exactly match a kept file in the same context. With CSP below 0.3.0 or an unknown version, these files stay in place. A locked reference keeps its name and contents.
- To load a setup, stop in the pits or on the grid before the race and open the setup menu. SetupLab checks for a recoverable copy of the current setup, requests the load and waits for CSP to confirm legality and values. For a race setup it also checks each requested pressure and the tyre compound in the selected pit preset. Moving, leaving the pit box or changing the preset suspends the remaining adjustments. Fuel and repairs stay unchanged. Keep the same preset selected until confirmation. A session change cancels verification.
- SetupLab checks for updates on GitHub once per launch if enabled and downloads an update only on request. GitHub receives ordinary connection information, including your IP address. The update requests do not include lap profiles or setup files. WHK Racing links in Help open only on a click while stationary.
- AdvancedIA integration reads local race data when enabled. SetupLab also publishes local status in `SetupLab.state` for SpotterEngineer, independently of that setting.
- Online it works exactly as offline (setting **Active online**, ticked by default: untick it if a league's rules forbid apps). Nothing is sent to the server. In replays it writes, tidies and loads nothing: every file operation checks the replay state again at the last moment.
- When storage changes outside the app, saving pauses. Check the message in the app before leaving the session. A pending change has no guarantee of surviving a restart.

## Beta status and known limitations

This beta is built and checked on an **offline test bench** (751 tests: models, optimiser, interface, translation, loading, persistence, fuzzing). It has been tried in game, but many cars and tracks have not been seen in game yet. To be confirmed in game:

- how closely the simulated lap matches AC (target: lap time within 2 %); until calibration reaches its thresholds, gains are indicative and the app says so;
- beta 2.0.7.1: computing, saving and loading a qualifying setup were tried in game in the pits, on a dry and a wet track, with AC in English and in French. Its changes to recorded laps, the race setup and stint plan, the pit-stop preset, online sessions and hybrids are checked on the bench only;
- the rain model, which relies on assumptions: your wet laps calibrate it;
- the free CSP 0.2.11: checked against its SDK and on the bench (simulated 0.2.11); a player confirmed that SetupLab starts normally with it since 1.5.6. Since 1.5.9, when this CSP gives empty car files or no setup settings (issue #2), SetupLab reads the car files' raw text and deduces the settings from the car's `setup.ini`; the J0 report then says so, and settings locked by a series are not known in that mode;
- loading a setup on the grid before a race start (1.5.9), checked on the bench only;
- the 1.5.11 model changes (camber, braking with ABS, rotating inertia instead of a fixed drivetrain loss, rolling resistance following the tyre load, packer range, hybrids past the combustion top speed), checked on the bench only; the 1.5.11 CSP 0.2.11 car-data fix (issue #2), checked on the bench, which reproduces the report;
- the 2.0.0 link with AdvancedIA and SpotterEngineer (optional companion apps by the same author): laps under safety car, VSC, red flag, yellow or with a penalty counted in AC's times only, race rules, the key read by SpotterEngineer; checked on the bench only;
- the 2.0.4 changes: the setup file rebuilt from the car's settings when CSP's copy is empty (issue #3), and the practice-to-qualifying carry-over in a race weekend; checked on the bench only;
- the 2.0.5 WHK Racing section at the bottom of the HELP tab (links open your browser on a click, car stopped), checked on the bench only;
- the 2.0.6.1 fixes from a full code audit (same-setup check, partial validation, fuel and weather checks, compact overlay, window sizes), checked on the bench only;
- the 2.0.7 rain fix (laps on a steadily wet track count again), checked on the bench only; the Spanish, Italian and German interfaces have been tried in game, but they are AI translations that no native speaker has reviewed yet;
- the 1.5.5 race laps entry during the race refinement, the folding setup settings table and the overlay hidden in replays, checked on the bench only. The page layouts, the overlay bar, the local time in file names, the in-game update (from 1.5.3 to 1.5.4 and from 1.5.5 to 1.5.6), the online mode and the race refinement during a race have been tried in game;
- with cars whose data is packed (`data.acd`): gear ratio files are read through CSP (see the J0 report, DIAGNOSTICS tab); with layout tracks: the layout's own `data` folder (surfaces, DRS zones).

Some settings are deliberately kept, with their reason shown: toe, coast and preload differential (transient effects outside the model), packers and bump stops (reference to confirm), springs and dampers until a valid dry lap has measured the track roughness, ride height until a load in the pits has verified the height reference, settings defined by a car's script (unknown effect).

The J0 report and the copied lap (DIAGNOSTICS and MEASURE tabs), meant for development, are in French. The source code comments are in French.

Feedback is welcome in the [Issues](https://github.com/VincentChevalier44/SetupLab/issues). For a problem, attach the report from the **DIAGNOSTICS** tab ("Copy the J0 report"). If AC is already closed, SetupLab's journal is also in CSP's log, `Documents\Assetto Corsa\logs\custom_shaders_patch.log` (lines `[Lua: App: SetupLab]`), until AC is started again.

## Development

### Offline test bench

The optional `--wait-cpu 50` flag waits for two consecutive 250 ms samples at or below 50% total CPU usage before each test. After 120 seconds it starts the test anyway and records the timeout. Each test runs exactly once with its usual thresholds. The report in `tests/results.json` separates waiting, elapsed time and process CPU time. The default command starts each test immediately.

The bench loads `SetupLab.lua` **as is** into LuaJIT 2.1 (CSP's engine) through `lupa`, with a simulated CSP host (`tests/fakehost.lua`). State objects raise an error on an unknown field, like a CSP FFI structure; any undeclared global is an error.

Requirements: Python 3, preferably in a virtual environment (commands use `python -I`, which ignores user-installed packages):

```
python -m venv .venv
.venv\Scripts\activate
python -m pip install -r tests/requirements.txt
```

Data sets: the tests use cars and tracks from the game (Kunos and mod data files). **They are not published in this repository**: generate them from your own installation (with the repository placed in `assettocorsa/apps/lua/SetupLab/`):

```
python -I tests/tools/make_fixtures.py [assettocorsa_root]
```

| Type | Sets |
|---|---|
| Cars | `formula_k` (Kunos SDK), `lamborghini_huracan_gt3_evo2`, `urd_px1_aura` (URD mod, ERS), `whk_dtm_2026` (WHK mod, DRS) |
| Tracks (AI line `fast_lane.ai`) | Spa, Monza, Red Bull Ring GP, Nordschleife |

A missing car or track is skipped; the tests that use it fail.

```
python -I tests/run_tests.py              # linter and its self-tests, then every suite
python -I tests/run_tests.py --filter AU  # only the tests whose name contains "AU"
python -I tests/run_tests.py --soak       # + endurance: 1,000 chained discoveries
python -I tests/run_tests.py --wait-cpu 50 --soak  # record host load and wait before each test on busy machines
python -I tests/lint.py                   # linter only
sh tests/calm_bench.sh [filter]           # wait for a calm machine, then run the bench (timing tests fail under load)
python -I tests/run_tests.py --filter AX  # regression cases of beta 2.0.7.1
python -I tests/run_tests.py --filter MX  # four cars and four tracks, qualifying and race, dry and wet
python -I tests/run_tests.py --filter UP  # updater, including truncation and rollback
python -I tests/tools/ui_render.py ui-check --all-languages --no-png  # layout and font coverage in five languages
python -I tests/tools/ui_render.py ui-fallback --all-languages --no-png --game-fonts  # Segoe UI fallback on Windows
python -I tests/package.py                # distribution archive dist/SetupLab-<version>.zip
python -I tests/check_package.py dist/SetupLab-<version>.zip --rebuild  # byte comparison and rollback
```

Results are written to `tests/results.json`. Timing tests measure elapsed time and can fail on a busy machine. Use a fresh working copy for packaging. The packager refuses to overwrite an existing ZIP for the same version. `dist/update.txt` is the version file read by the in-game update. With the same compression library, `--rebuild` verifies a second ZIP against the first, byte for byte.

### Translation

The source texts are French; the English interface comes from a dictionary in `tests/tools/lang/*.py`, generated into `src/lang_en.lua`. The Spanish, Italian and German dictionaries (AI translations) are in `tests/tools/lang_es/`, `lang_it/` and `lang_de/`, generated into `src/lang_es.lua`, `src/lang_it.lua` and `src/lang_de.lua`; each has exactly the keys of the English one, and a language's dictionary is loaded only when that language is chosen:

```
python -I tests/tools/gen_lang.py         # regenerate src/lang_*.lua (the bench fails if one is out of date)
python -I tests/tools/extract_keys.py --missing   # candidate keys with no entry (noisy: the J0 report stays French on purpose)
```

`tests/test_i18n.lua` replays the main flows in English, Spanish, Italian and German, with every tooltip and section open, and fails on any French text left, whether it went through the dictionary or was drawn on screen directly. `tests/test_responsive.lua` checks every page for overflowing text in all five languages.

### Rules enforced by the linter

- only the glue (`SetupLab.lua`) reads CSP globals; modules receive the host as a parameter;
- the pure core only depends on the pure core;
- `os` (except `os.preciseClock`, `os.date` and `os.openURL`, read by the glue only), `load`, `loadstring` and `dofile` are forbidden; the `web` global is read by the glue only and passed to `src/updater.lua` (the packager only allows `web.get` and `web.timeouts` there);
- `ac.setSetupSpinnerValue` and `ac.saveCurrentSetup` are forbidden everywhere, `ac.loadSetup` everywhere except in `src/exporter.lua`;
- no unused local variable, no TODO, lines of at most 140 characters.

## Project structure

```
SetupLab.lua         CSP glue: injected host, callbacks, safeguards, background tasks, persistence, refinement
manifest.ini         CSP app manifest
logo.png             SetupLab logo (windows, header, overlay, HELP tab)
whk_racing.png       WHK Racing logo (HELP tab)
src/util.lua         pure core: maths, LUTs, INI, RNG, log, scheduler, dates, file names
src/config.lua       single schema of the settings, their help, internal constants
src/i18n.lua         interface language: translation of displayed texts
src/lang_en.lua      English dictionary (generated)
src/lang_es.lua      Spanish, Italian, German dictionaries (generated, loaded on demand)
src/lang_it.lua
src/lang_de.lua
src/caps.lua         CSP capabilities, precise clock, local time, J0 report
src/datasource.lua   car / track / session / setup reading -> pure tables
src/baseline.lua     initial car configuration and lap simulation
src/conditions.lua   wet track, sample age and calibration validity
src/track_memory.lua session statistics and comparable laps
src/race_strategy.lua  stint limits, fuel and reserves
src/setup_identity.lua strict setup parsing, aliases and identities
src/setup_files.lua  session ownership, backups and qualifying provenance
src/setup_loader.lua comparison of live values and CSP legality
src/refinement.lua   proposal identity and selected changes
src/selection.lua    simulation of the exact selected setup
src/companion.lua    local communication with companion apps
src/bridge_layout.lua shared data layout
src/ers_map.lua      energy recovery and deployment maps
src/track_model.lua  track model
src/car_model.lua    car model: tyres (dry and wet), aero, engine, brakes, suspension
src/laptime_sim.lua  quasi-static lap simulation
src/ers.lua          ERS: reading, battery, dynamic programming
src/ers_plan.lua     ERS: zones, options, steady state
src/setup_space.lua  setup steps <-> physical values, file rendering
src/optimizer.lua    optimiser, qualifying and race, compound choice
src/stint_sim.lua    stint simulation: fuel, wear, traffic
src/explain.lua      setting explanations (every language), balance per corner
src/recorder.lua     lap recorder, your times per setup, export
src/calibration.lua  calibration, "measure only" mode
src/exporter.lua     writing new files, loading into the car
src/store.lua        validated persistence (settings, calibrations, track memory)
src/updater.lua      in-game update: version check, download, checks, file replacement
src/ui.lua           windows (read-only view of the state)
src/skin.lua         "Racing 26" theme: colours, fonts, slanted buttons and tabs, cut-corner panels
src/window.lua       overlay window bar: lock, reduce, close, drag
src/dash.lua         "Racing 26" page layouts (header, tabs, every page, overlay and debug windows)
fonts/               Barlow, Barlow Condensed, JetBrains Mono (SIL Open Font License 1.1, licence next to each family)
docs/                user guide (English and French)
tests/               offline bench, linter, dictionary, data set generator (never distributed)
assets/              banner of the README and the releases, 512 px logo (Overtake page)
update.txt           latest published version, read by the in-game update
.github/             issue template
dist/                archive, `files.txt` and `files.sha256` inside it, and version file (generated, not in the repository)
```

## Support

SetupLab is free and will stay free for everyone. It is built in my spare time, with a lot of testing on many cars and tracks. If it helps you on track and you want to support its development, you can do so on [Patreon WHK Racing](https://www.patreon.com/cw/WHKRacing), from 1 € a month, cancel at any time. Thank you!

## Licence

[MIT](LICENSE) © 2026 VincentChevalier44 (Vincent Chevalier).

Fonts in `fonts/`: Barlow and Barlow Condensed © 2017 The Barlow Project Authors, JetBrains Mono © 2020 The JetBrains Mono Project Authors, both under the [SIL Open Font License 1.1](fonts/barlow/OFL.txt).

Assetto Corsa is a trademark of Kunos Simulazioni. SetupLab is an independent project, not affiliated with Kunos Simulazioni or the authors of Custom Shaders Patch.
