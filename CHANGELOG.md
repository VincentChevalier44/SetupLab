# Changelog

## 1.0.0-beta.2.0.7.2 — 2026-12-28 — beta 2.0.7.2: "invalid value" fixed for many mod cars

Why this update: two players reported "Cannot propose: invalid value" with some cars, while others worked well. The cause was a check added in beta 2.0.7.1, which was too strict for many mods. From 1.5.4, click **Update** in the SetupLab window.

- **Default values that do not fit the car's own steps or range are accepted again.** Example: a toe of -13 when the car declares steps of 5 from -180. AC accepts such values and moves step by step from them; SetupLab now does the same. A proposal keeps them as they are.
- **Very long setups are read in full again**, up to 4,096 settings. SetupLab keeps the settings it knows first, wherever they are in the list, and copies the others unchanged.
- **Setup copy given empty by CSP:** SetupLab now asks for it a second time without its extra information, which works on a car where the first request stays empty. This may also help with issue #3.
- Some cars change one of their own script settings right after a load. This no longer counts as a failed load.
- **When the simulated lap makes no sense, SetupLab now says so and proposes nothing.** This happens with cars that use CSP's extended physics in a way SetupLab cannot simulate yet.
- A setting that CSP leaves out of its own copy of the setup, or gives twice, or writes with another value, no longer blocks a proposal or a load: CSP's copy is kept.
- Free text in a shared setup (author, description) can no longer make it unreadable.
- Your setups, settings and track memory are kept.

Checks: 764 tests on the bench, 13 of them new. Tried in game in the pits: computing, saving and loading a setup with a value off the car's own steps, the same with a common mod GT car, and reading, saving and loading a setup of more than 2,300 settings. Recorded laps, race setups and online sessions are still checked on the bench only.

## 1.0.0-beta.2.0.7.1 — 2026-12-27 — beta 2.0.7.1: setups load again, safer setup files, gears in order

Why this update: two players could no longer load a setup, with the message "Cannot load: settings missing for this car: COMPOUND, INTERNAL_GEAR_1…". The cause was in SetupLab, since beta 2.0.6.1. This version fixes it, and brings the corrections of a second full code review. From 1.5.4, click **Update** in the SetupLab window.

Loading a setup:

- **Setups load again.** CSP and the setup file do not use the same names for some settings: the tyre compound is COMPOUND for CSP and TYRES in the file, and with AC in English first gear is INTERNAL_GEAR_1 for CSP and INTERNAL_GEAR_2 in the file. SetupLab compared these names as they were and refused the load. It now matches them, in every AC language.
- If CSP's copy of the setup contradicts these names, nothing is saved or loaded.
- Before a load is confirmed, SetupLab checks the values in the car, driver aids, tyre compound and fuel included, and that the setup is legal.
- The J0 report shows the name given by CSP next to SetupLab's own name.

Your setup files:

- A SetupLab file only goes to the Recycle Bin when a byte-identical copy is kept and has been read back. With CSP older than 0.3.0, which has no Recycle Bin for apps, nothing is removed any more.
- Files are followed per car and per track layout. Your own files are never moved or renamed.
- Saving pauses, and says so, when SetupLab's memory has been changed outside the app.

Proposed setups:

- **Gears stay in order.** When all gears share the same list of ratios, a second or third gear as short as first gear could be proposed. Each gear is now longer than the previous one, by at least half of the smallest step of the gearbox fitted at the start.
- When you refuse some of the proposed settings, SetupLab simulates the exact combination you keep before a trial, a save or a validation. Settings the proposal cannot do without stay selected.
- A fuel change alone now counts as a proposal.

Race:

- Changing the race distance or the rules discards the previous result: compute again before trying or saving it.
- Laps, fuel and stops are counted without rounding errors, and a plan that cannot be completed is refused with its reason.
- For the pit-stop preset, each pressure and the compound are read back; a refused or changed setting is reported as incomplete.

Your laps:

- Neutralised laps, laps on a changing track and laps with an ABS change are left out of the comparisons. AC's own lap time stays displayed.
- Averages of the current session are separate from AC's times and from the track memory.
- **The car model has changed: SetupLab measures its calibration and the track roughness again on your next laps.** Your setups, settings and track memory are kept. Only for a few mods whose folder name contains an apostrophe, a quotation mark or a semicolon, the reference may have to be chosen again.

Update, display and cost:

- The in-game update reads back its backup copies and the installed files, and says when the previous version could not be fully restored.
- Settings and Help sections, dashboard counters and status texts are shared by the two layouts. Long labels wrap instead of being cut, and the qualifying tyre name no longer covers the panel title in French, Spanish and Italian.
- The Debug window shows the time spent in SetupLab per frame (P95 and P99 over the last 600 frames).
- A single long interruption no longer slows down the following frames.

Checks: 751 tests on the bench. Tried in game in the pits: computing, saving and loading a qualifying setup, dry and wet, with AC in English and in French. Recorded laps, race setups and online sessions of this version are checked on the bench only.

## 1.0.0-beta.2.0.7 — 2026-12-23 — beta 2.0.7: Spanish, Italian and German, laps in the rain count again

Why this update: a player asked for SetupLab in Spanish, and another reported that laps no longer counted in the rain. This version adds three languages and fixes the rain laps. From 1.5.4, click **Update** in the SetupLab window.

Languages:

- **Spanish, Italian and German** join English (still the default) and French. Click the language badge in the header to open the list; the choice is also in the SETTINGS tab.
- Everything follows the language: menus, buttons, messages, setting explanations, hover help, overlay and Debug window.
- New setup files are named in the chosen language, without accents: `SetupLab_Clasif_v1.ini`, `SetupLab_Carrera_Lluvia_v3.ini` in Spanish, `SetupLab_Qualifica_v1.ini`, `SetupLab_Gara_Pioggia_v3.ini` in Italian, `SetupLab_Quali_v1.ini`, `SetupLab_Rennen_Regen_v3.ini` in German. Files written in another language are still recognised.
- These three translations are made by AI and have not been reviewed by native speakers yet. Spotted a mistake? Please [open an issue](https://github.com/VincentChevalier44/SetupLab/issues): corrections are welcome.

Rain:

- **Laps on a steadily wet track count again.** Since 2.0.6.1, puddles or a drying line were enough for a lap to be set aside as "changing weather", so in steady rain almost no lap calibrated the model or led to a new version. A lap is now set aside only when the track switches between dry and wet during the lap, or when the wetness or water of the whole track changes by a quarter of its scale or more.
- With a wet setup, the result now shows what it is based on: the compound, the track's wetness and water, the water under the tyres, and what the rain rule did to traction control and ABS.

Display:

- Labels no longer overflow or get cut: balance gauge, track state, race card, Kept / Refused switch and cancel button follow their text.
- A few words left in French in the DIAGNOSTICS tab are now translated.

Your settings, calibration, track memory and setup files are kept.

Offline test bench: 623 tests (14 new). The three languages have been tried in game; the rain fix is checked on the bench only so far.

## 1.0.0-beta.2.0.6.1 — 2026-12-21 — beta 2.0.6.1: fixes from a full code audit, new official logo

Why this update: a complete audit of SetupLab (files, game states, model, interface, performance) found cases where a setup could be judged on the wrong laps, a fuel figure could be stale, or a small overlay could draw text over buttons. This version fixes them. Your memory and your setup files stay readable by 2.0.6. From 1.5.4, click **Update** in the SetupLab window.

Setups and files:

- Two setups are "the same" only when every setting matches exactly; a file changed on disk is rewritten before a load, and the Recycle Bin only receives files whose content SetupLab still recognises.
- Files are now published in one step (written aside, checked, then moved into place): a file changed by another program at the same moment is left as it is.
- A pending tidy-up is dropped if you change car or track before it runs. Nothing is written, tidied or loaded during a replay, checked again at the last moment.
- A setup memory written by a newer version is kept untouched and nothing is saved over it; a button in SETTINGS lets you start from an empty memory instead.

Refinement and results:

- Validating only some of the settings of a trial now builds the version from the kept settings; the predicted gain of the full trial is shown separately and marked "*".
- When the computation finds nothing to change, your current setup is kept and the app says so.
- A setting that is only there to keep the setup legal (minimum ride height…) is marked "required" instead of showing a lap-time gain; each setting's gain is now the lap time lost without it.
- A lap where the track dried or got wet during the lap, or where you changed the ABS, is no longer used to calibrate the model.
- The result says when the qualifying fuel target is above a full tank, and when a race stint cannot be completed or the reserve is reduced.
- The fuel use and fuel level are read again when a computation starts.
- When the left and right tyre pressures of an axle differ, the result says the model works with their average and that the difference is kept in the file.
- The car model now also tracks changes to the car's curves and gear ratios: cars are calibrated again once (model 5).

Overlay and windows:

- Very small overlays switch to a compact one-column view (gain, best lap, before); the bar shrinks to fit, and no overlay text is drawn below 10 pixels. Checked on 2,250 sizes, scales and states in both languages.
- The overlay window is never asked to go below its minimum size, and a size the game refuses is not requested again every frame.
- In English, the overlay's lap time before the change reads "Before" (it read "Front"), and composed messages are fully translated.
- Background work stays within its frame budget: the memory is read in small steps and a waiting computation starts on its own.

Companion apps: the "ready" state follows the latest version only, the shared name is cut without breaking a character, and SetupLab reports itself idle when it pauses.

New official SetupLab logo: window icons, header, overlay bar and HELP tab.

Offline test bench: 609 tests (83 new, including the audit's 72 scenarios); the endurance run (1,000 discoveries, 24 laps, 56 computations) now goes to the end. Checked on the bench only so far: not yet tried in game.

## 1.0.0-beta.2.0.6 — 2026-12-17 — beta 2.0.6: sharp, fully resizable windows

Why this update: even made smaller, the SetupLab windows stayed very large on a 1080p screen, and their text was not always sharp when resized. The window now works like a sharp zoom, the same way in all the free WHK Racing apps. From 1.5.4, click **Update** in the SetupLab window.

Windows:

- Make the SetupLab window narrower and everything shrinks in proportion, with the full two-column layout kept, down to 390 × 390 pixels. A wider window widens the page without making the text larger than the chosen size. The Debug window works the same way.
- Text and frames are drawn on whole pixels at every size, so the text stays sharp while you resize.
- The windows open smaller the first time: 663 × 646 for SetupLab, 646 × 476 for Debug, 357 × 196 for the overlay. Windows you have already sized keep their size.

New settings (SETTINGS tab, new Display panel):

- **Window text size**, from 0.5 to 1.5, 0.85 by default: the largest size of the SetupLab and Debug windows' content.
- **Overlay size**, from 0.5 to 1.5, 0.85 by default: the whole overlay follows (bar, texts, frames), and so does its window, including the size kept by the padlock.
- The race laps slider, the setup name field and the setting sliders keep their normal size at every scale, with room made for them.

Triple screens:

- On a new install, on a screen wider than 2.5 times its height, the overlay opens once on the middle screen. An overlay you have already placed never moves.

Offline test bench: 526 tests (4 new). Tried in game.

## 1.0.0-beta.2.0.5 — 2026-12-06 — beta 2.0.5: WHK Racing section in the HELP tab

Why this update: SetupLab is one of the free WHK Racing apps for Assetto Corsa. The HELP tab now ends with a short WHK Racing section, the same in each of these apps, to support their development and find the other apps. From 1.5.4, click **Update** in the SetupLab window.

- At the bottom of the HELP tab: the WHK Racing logo, a short note, **Support WHK Racing on Patreon** and **Join for free · Follow development** (both open the WHK Racing Patreon page), then tiles for AdvancedIA, SetupLab and SpotterEngineer: AdvancedIA and SpotterEngineer open their Overtake page, SetupLab is marked "this app".
- Nothing opens by itself, and nothing appears while driving or in the overlay. A link opens your browser only on a click, car stopped, and only for these addresses. If the browser cannot be opened, the link is copied instead.
- SetupLab is free and will stay free.

Offline test bench: 522 tests (6 new). Not yet tried in game.

## 1.0.0-beta.2.0.4 — 2026-12-05 — beta 2.0.4: setup rebuilt when CSP's copy is empty, race weekend kept

Why this update: on some CSP versions, CSP returns an empty copy of the current setup for the whole session, so loads, backup copies and saves were refused with "current setup unreadable" (GitHub issue #3). In a race weekend, moving from practice to qualifying also restarted SetupLab from zero. From 1.5.4, click **Update** in the SetupLab window.

Current setup unreadable (issue #3, further reports):

- On some CSP versions, CSP returns an empty copy of the current setup from the start, not only at the moment of a click. SetupLab then writes the setup file itself from the car's settings, read at that moment: an AC setup file holds one value per setting, plus the car and the fitted tyres, so this file is the car's exact setup. The backup copy before a load, the load, "Save a copy of the current setup" and saving a proposed setup work again.
- When CSP gives a setting its translated label instead of its name (gears shown as "1st gear" in your language), SetupLab finds the name in AC's own language files. A setting it cannot name for certain is never guessed: nothing is loaded and the setting is named.
- When CSP's copy is readable, the DIAGNOSTICS tab compares it with the file SetupLab would rebuild, section by section.

Race weekend (practice, then qualifying, then race):

- When practice ends and qualifying starts, SetupLab no longer starts again from zero. The setup in the car stays recognised, the starting point you chose is kept, and the fast-lap refinement carries on with its versions (a version on trial stays on trial, the numbering continues). A version validated during qualifying becomes your qualifying reference.
- The race session still starts its own race refinement from the setup in the car, as before.
- Your best lap of the session still starts again with each session, like AC's own timing.

Suite:

- Groundwork for an upcoming app of the same suite: SetupLab answers its hello on the suite channel. Nothing changes on screen.

Offline test bench: 516 tests (6 new). Not yet tried in game.

## 1.0.0-beta.2.0.3 — 2026-11-30 — beta 2.0.3: your reference saved again from AC's menu

Why this update: a reference setup saved again from AC's setup menu was silently dropped from "Resume my reference", so step 1 offered nothing to load for it and the MEMORY tab called the file missing. A player also reported (GitHub issue #3) a load cancelled because CSP returned an empty copy of the current setup at the moment of the click. From 1.5.4, click **Update** in the SetupLab window.

- From now on, a reference saved again from AC's menu with the same settings (only the file's header changed) stays your reference, with nothing to do.
- Saved again with other settings: step 1 says the reference has changed since it was validated and offers **Resume my reference as it is now**. One click keeps it as the reference with its current settings, loads it in the pits, then refines it. Without that click, SetupLab does not use it.
- The MEMORY tab shows "Validated · file changed" for such a file instead of calling it missing.

Empty copy of the current setup (issue #3):

- When CSP returns an empty copy of the current setup at the moment of a click, SetupLab uses the copy it read at discovery, but only if every setting of the car and its tyre compound are still exactly the same; the backup copy before a load, the load itself and "Save a copy of the current setup" then go ahead, and the log says so once. If anything has changed, nothing is loaded and the cause is said, as before.

Offline test bench: 510 tests (2 new).

## 1.0.0-beta.2.0.2 — 2026-11-17 — beta 2.0.2: your faster changes kept, top speed in the last gear

Why this update: drivers often fine-tune a SetupLab setup by hand in AC's setup menu, and those faster changes were lost at the next load. In game, a computed gearbox could also reach top speed before the last gear. A full review of the code then found several smaller defects. From 1.5.4, click **Update** in the SetupLab window.

Your changes kept:

- A SetupLab setup from the track memory, then changed by you in AC's setup menu and faster on your own laps (qualifying: your best lap counted by AC; race: the mean of at least 3 race laps), is saved as the next version once the car is stopped. It becomes the memory reference and the setup to load; the previous version stays in the memory. Fuel and brake bias stay those of the reference file.
- Never during a refinement (its versions still wait for "Validate"), never for a locked setup, and never when the car's setup has changed again since; each case is said once in the log.
- When you set the original tyre compound back, your compound change is released as for the other settings.

Gearbox:

- Each computed setup is judged on its own top speed (ERS, DRS and the rev limiter included): the top speed is reached in the last gear, without wasting it. This penalty is left out of the per-setting gains shown, which stay lap time only (since 2.0.6.1, a setting needed only to keep the setup valid is marked "required" instead of showing a gain).

Laps and companion apps:

- Cars that move their brake bias by themselves during the lap (the bias goes back and forth) no longer have every lap rejected for "brake bias changed while driving"; changing the bias on the wheel still sets the lap aside outside a race session.
- A lap neutralised by AdvancedIA in one session is no longer applied to the same lap number of the next session.
- When SetupLab is turned off, SpotterEngineer receives an idle state instead of the last published one.

Robustness:

- A setup file found truncated after writing (disk full) goes to the Recycle Bin.
- The in-game update accepts a version number with trailing spaces.
- An error while recording a lap no longer stops the computations; the lap in progress is dropped and the error logged once.
- Saving the track memory waits before retrying after a failure; the Debug report no longer copies car file values.

Offline test bench: 508 tests (11 new).

## 1.0.0-beta.2.0.1 — 2026-11-16 — beta 2.0.1: race fuel, your race times, gearbox files

Why this update: in game, a race setup planned too little fuel, the track memory showed a simulated time instead of the driver's own race laps, and a full review found that gear settings were written under the wrong section names in setup files. From 1.5.4, click **Update** in the SetupLab window.

Race fuel and stint:

- Race fuel now uses the same basis as the other apps by the same author: (race laps + 1 reserve lap) × consumption + 2 L of safety fuel; the fuel margin setting (3 % by default) is added to the starting fuel only. Consumption is the mean of your last 5 race-pace laps (dry and wet apart), never below CSP's figure; pit laps, refuelling and laps neutralised by AdvancedIA are left out. Before, the plan used laps × the consumption of your best lap + 3 %, which could run dry.
- Timed race: the lap count uses your real lap time when you are faster than the simulation, plus one lap, as for a race set by duration.
- AdvancedIA rules: the stop count is never below the mandatory stops and never above laps − 1; the maximum stint length is converted with the slower lap time, so the rule is never broken; the panel says whether the stops come from the rule or the tank.

Your times:

- Race memory and "your average lap": laps AC counts that were left out of the analysis for traffic or a driving incident now count for the race, also when the race setup is refined in a practice or qualifying session. During a race refinement, these laps count for the steps and the minimum too, as in a race session; a lap invalidated by AC (track cut) outside a race session is still left out.
- Changing the brake bias on the wheel no longer voids the lap: it counts in AC's times, and for the race; it is never a clean lap for qualifying.
- The first race lap after a setup change on the grid is reported as a standing start, not as "setup changed during the lap".
- "Your best · current setup" follows the setup actually in the car after a change in AC's menu.
- Qualifying lap counts use clean laps only; race texts say race laps, never "clean laps".

Gearbox:

- Setup files name gears INTERNAL_GEAR_2..7 for GEAR_1..6 of setup.ini. SetupLab used the same number on both sides: a change to a gear would have been written into the gear below it, and a first gear change refused the file. Fixed in writing, reading back, the setup comparison (gearbox no longer "to confirm") and the free CSP 0.2.11 mode.

Offline test bench: 497 tests (10 new).

## 1.0.0-beta.2.0.0 — 2026-11-14 — beta 2.0.0: works with AdvancedIA and SpotterEnginer

Why this update: SetupLab now works hand in hand with two companion apps by the same author, AdvancedIA (AI race director) and SpotterEnginer (spotter and race engineer). SetupLab stays fully independent: without them, nothing changes and nothing new is shown. From 1.5.4, click **Update** in the SetupLab window.

With AdvancedIA 2.0.0 or newer installed and running (checked on the offline bench; not yet tried in game):

- Laps driven under safety car, VSC, FCY, red flag, formation lap, yellow flag, a delta to respect or a penalty (slow-down, drive-through, black flag) count in AC's times only: they are left out of the calibration, race pace, fuel consumption and tyre wear. AdvancedIA judges each lap; SetupLab waits up to 1.5 s after the line for its verdict.
- Race rules: mandatory stops and a maximum stint length cap the stint (and so the starting fuel); DRS disabled by the rules is not counted in the computations; with a mandatory tyre change, the pit stop preset gets the best allowed compound other than the fitted one.
- Cars stopped, off the track or retired (according to AdvancedIA) no longer count as traffic.
- When AdvancedIA costs more than 1.5 ms per frame, SetupLab's computing slice shrinks by the difference.
- When AdvancedIA sees the same track state, the dry/wet switch happens at once instead of after the usual delay.
- A setting "Use AdvancedIA's data" appears in the SETTINGS tab only when AdvancedIA is installed. A "Rules" line appears in the stint panel only when a rule applies.
- SetupLab only reads AdvancedIA's shared data (shared structure and session key); it never writes into it. With the free CSP 0.2.11 (no shared structures), SetupLab works as before.

For SpotterEnginer: SetupLab publishes a short read-only key (setup in the car, planned fuel and consumption, target hot pressures, refinement state, trial-lap verdicts), so the race engineer can announce a new version ready, whether a trial is better or worse, and start from SetupLab's fuel figure. Rewritten only when a value changes, never in replays or online pauses.

Saving a setup: when CSP returns an empty copy of the current setup (the "Setup not saved: current setup unreadable" message reported on Overtake), the message now says what to do (click again in the pits with the setup menu open; otherwise send the J0 report with your CSP version), and the log records what CSP returned. Reproduced on the bench: it happens only when CSP returns an empty copy everywhere, not only during the discovery.

Track geometry (fixed, found in the game log): since 1.5.11, the track's AI line was no longer read during the discovery (the log showed "ac.hasTrackSpline: wrong number of arguments"), so the track model waited for a recorded lap instead. CSP is now called with the exact number of arguments, and the AI line is read again at once.

ERS map (hybrid cars): the QUALIFYING and RACE tabs now show the track map with SetupLab's deployment plan in colours (where to deploy, where the car's own program deploys, where to recover), the start and the direction of travel, and the recommended starting deployment program (MGU-K). The plan relies on the car's ERS files; cars whose ERS is run by their own script are not covered. Checked on the offline bench; not yet tried in game.

Setup settings: a scan of the setup names of the installed cars found names SetupLab did not know. Car-specific names (such as ARB_F, SPRING_LF, DAMPER_BUMP_LF, BUMPSTOP_LF), third-element bump stops, MGU-K/MGU-H start settings, turbo, engine braking, steering assist and gear sets are now recognised: they are kept as they are, each with its reason, instead of "not recognised". They are never changed until their link to the physics is confirmed in game. Script-defined settings (CUSTOM_SCRIPT_ITEM) stay kept, as before.

Workflow review (fixed):

- Setup files whose gear sections are written as INTERNAL_GEAR_n / FINAL_RATIO (as CSP sometimes does) are now read back under the setting names: your hand changes to a gear ratio after a load are kept, and "Resume my reference" or the qualifying a race starts from are recognised correctly when only the gears differ.
- When a computation is impossible for good with a car (car data unreadable, car model incomplete, no setting SetupLab can change), the step card now says so with the reason and one action (read the car again), instead of "Drive" and a new attempt every 10 s.
- During a race, the version in the car can no longer be discarded (nothing is loaded during a race, and the whole race was then lost for the analysis): judge it at the finish.
- A setup name you choose that already ends with the type in another case ("spa_quali") or is the type alone ("Quali") is written in the expected form, so its versions are recognised.
- "Car's default setup" is only offered when CSP gives the default values (not with the free CSP 0.2.11, where it could only fail).

Offline test bench: 487 tests (21 new).

## 1.0.0-beta.1.5.11 — 2026-11-12 — beta 1.5.11: physics model corrected, CSP 0.2.11 car data, smoother computing

Why this update: a third complete review of the code. Several parts of the physics model did not follow Assetto Corsa closely enough (camber, ABS braking, drivetrain, rolling resistance, hybrids); with the free CSP 0.2.11 the car data could still not be read ([issue #2](https://github.com/VincentChevalier44/SetupLab/issues/2)); and a few smaller defects were found in the interface, the saved data and the lap recorder. From 1.5.4, click **Update** in the SetupLab window; from 1.5.2 or older, delete the old `SetupLab` folder first, then extract the archive (see the README).

Physics model (your saved calibrations are redone with your next clean laps, as the model changed). These model changes are checked on the offline bench; they have not been tried in game yet:

- **Camber**: negative camber now gives grip up to the tyre's best angle, then loses it, and camber on the wrong side loses grip. Before, any camber was counted as a loss, so SetupLab tended to propose less negative camber at every refinement.
- **Braking with ABS**: the model now holds each axle at its own grip limit, so the brake bias matters much less. Before, moving the bias rearwards looked like a gain. Without ABS, the bias is now converted to a share of braking force (torque divided by each wheel radius).
- **Drivetrain**: the model applies the torque curve at the wheels without a fixed 10 % loss, and slows acceleration in low gears with the inertia of the wheels, engine and gearbox, read from the car files.
- **Rolling resistance** follows the load on the tyres (about 1 % of the weight for a typical tyre), downforce included; the tyre coefficients were read as forces before, which gave a much lower value.
- **Lift**: a body that lifts an axle at speed now takes load off it (road cars were too grippy in fast corners).
- **Hybrids**: with the ERS deploying, the car can go past the top speed of the combustion engine alone, up to the rev limiter in top gear.
- **Packer range** is counted from full droop minus the suspension travel read in the pits.
- A tyre compound with another ideal pressure is compared as if its pressure were set for it.
- A setting outside its grid is simulated at the value in the car; when the fuel is not in the setup, the fuel on board is used; a spring rate a thousand times off (wrong unit in a mod's setup.ini) is left out, with the reason.
- Tight hairpins (karting) down to a 4 m radius; downforce and ride height converge without oscillating; the ERS plan no longer creates garbage during computing.

CSP 0.2.11 ([issue #2](https://github.com/VincentChevalier44/SetupLab/issues/2)):

- The car files, setup settings, AI line and track files are now read outside the computing coroutine, like the reads made when the app starts. With CSP 0.2.11 these reads returned a number or nothing during the discovery, which left the car model empty. Checked on the offline bench, which reproduces it; not yet tried in game with CSP 0.2.11.
- The J0 report shows what CSP returns for these reads at the start of the discovery, and the exact value when CSP returns a number.
- When a car's data cannot be read at all, the computation now says so and tells you what to do (measurement-only mode, J0 report).
- Long folder paths are no longer cut.

Computing and frame rate:

- The car data and the AI line are read once per launch of AC (successful reads only); "Run discovery again" reads everything again.
- The computing slice is reduced only when your frame rate drops below its usual value. A chosen cap (VR at 45 fps, a limiter at 58) no longer makes every computation four times slower.
- The frame guard no longer counts the computing slice itself (it skipped every other slice while a window was open).
- In a replay or an online pause, the computation is paused and resumes when you are back, instead of being cancelled.
- Values that change at every frame (cost per frame, progress, recorded points) are refreshed a few times per second.

Saved data and lap recording:

- Numbers are saved shorter (about 30 % less space). When the storage is full, what can be recomputed goes first (roughness, calibrations), then last setups, and the track memory last; each removed entry is written to the log.
- A mod folder with an apostrophe can no longer cut the saved data.
- Setup file names can be 80 characters long (the best lap in a long wet name was cut).
- A lap whose line crossing took a long frame is no longer rejected by the official time check.
- After a session restart, the lap recorder and the log keep working at once.
- After a failed update whose files were all put back, **Update** can be tried again without restarting AC.

Interface:

- The overlay follows the settings of a version being prepared, computation after computation.
- The calibration gauges go from each factor's own bounds, with a mark at 1.00.
- Start cards grow with their text; the MEASURE actions wrap on a narrow window; the header dot matches "STANDBY"; the track panel says when the line comes from a recorded lap.
- The load check of a setup also runs with the windows closed.
- Privacy: your Windows user name is masked in the copied J0 report.
- Three unused font files removed (about 160 KB less).

Offline test bench: 466 tests, 11 counter-checks (each fix undone in turn must fail a test).

## 1.0.0-beta.1.5.10 — 2026-11-09 — beta 1.5.10: full review, exact lap times, model checks

Why this update: a second complete review of the code. A few lap times could still differ from AC's own timing, the saved data of some mod cars and tracks was lost at every launch, and some calculations were checked again and corrected. From 1.5.4, click **Update** in the SetupLab window; from 1.5.2 or older, delete the old `SetupLab` folder first, then extract the archive (see the README).

Your lap times:

- When AC publishes a lap time a few frames late, a lap no longer takes the previous lap's time (two laps within 0.1 s of each other could both get the first one), also when AC resets its lap timer late as well.
- A lap invalidated by AC just before the line no longer makes the next lap invalid.
- After a session restart, the first lap is kept as your best of the new session.
- When the session clock goes back (session restarted), track state, rain and session changes keep being read.
- Your times per setup keep the starting setup of your versions and the setups you drove most recently (the first setup driven was dropped first, even when it was the starting setup).
- Time spent in traffic is counted at its real length below 30 fps.
- Lap times are rounded to the millisecond before being shown (an average could show "1:60.000").

Saved data:

- Cars and tracks whose folder name has spaces, accents, parentheses or "+" (some mods) now keep their calibration, track memory and race laps from one launch to the next (they were dropped when read back). Saved entries are read back only in the form SetupLab writes them.
- Calibrations saved by an earlier version are not reused (the model changed: top speed, locked settings); your next clean laps calibrate it again.

Calculations (each one checked by a test):

- Top speed: computed gear by gear, up to the rev limiter. It could come out up to 7 km/h below the limiter speed.
- A setting locked by a series or on a hidden tab is now simulated at the value in the car, not at the car's default value.
- One calculation of the hot tyre pressure for the model and the optimiser (same temperature everywhere); one air density.
- The optimiser no longer stops with more than 36 settings to search, and the current setup no longer costs extra evaluations.

CSP 0.2.11 ([issue #2](https://github.com/VincentChevalier44/SetupLab/issues/2)):

- Every list read from CSP (setup tabs, pit-stop menu, setups folder, app windows) and the driving aids are accepted as objects as well as Lua tables, like the car files and setup settings in 1.5.9 (setup tabs, pit-stop menu and driving aids checked on the bench).
- The track grip in the J0 report is shown in percent once, as used by the computation (a grip read in percent showed "9800 %").

Interface:

- Gains have the same sign everywhere (negative: faster), the table of settings included.
- Step card titles show warnings in amber (to do) and red (refused) again in the Racing 26 theme; the others stay white.
- Two texts were still in French in the English interface (version line of the DIAGNOSTICS tab, setup names of the MEASURE tab); the English bench now checks every text drawn on screen.
- Translations that change the order of words are filled in the right order.

Clean-up:

- Unused code, settings and translations removed; shared functions for reading CSP values, the hot pressure and the setup file signatures; values moved to the configuration (text lengths, list sizes, tolerances); comments put back next to their functions.
- Offline test bench: 450 tests, 53 counter-checks (each fix undone in turn must fail a test).

## 1.0.0-beta.1.5.9 — 2026-11-09 — beta 1.5.9: load on the grid, AC's lap times, qualifying tyres, CSP 0.2.11 car data

Why this update: in a race you could not load your race setup on the grid ("car not in the pits"); the times shown did not match AC's information tab, and the track memory showed a simulated time as your best; a qualifying setup could keep hard tyres; with the free CSP 0.2.11 some cars gave "Computation unavailable, car model incomplete" ([issue #2](https://github.com/VincentChevalier44/SetupLab/issues/2)). From 1.5.4, click **Update** in the SetupLab window; from 1.5.2 or older, delete the old `SetupLab` folder first, then extract the archive (see the README).

Loading on the grid:

- **In a race session, before the start, a setup loads on the grid** as in the pits (car stopped, setup menu open): "Resume my race vN", "Start from qualifying vN", "Try" the race v1. The pit state next to "Load" says "on the grid", and the header shows "ON THE GRID". Once the race has started, nothing is loaded before the finish, as before.
- A version computed on the grid before the start is announced as ready (it can be tried there).
- Each refused load writes the state read (pits, pit lane, setup menu, session started, speed) to the log.

Your lap times, the same as AC's:

- **"Your best" is your best lap of the session with that setup, as AC's timing counts it**: a lap SetupLab leaves out of its analysis (traffic, wheel lock-up, slide, small impact, brake bias touched while driving) still counts, as in AC's information tab. When the clean lap used by the analysis differs, it is shown next to it ("clean 1:27.305"). A new session starts from zero, like AC's timing. The calibration and the clean-lap minimum still use clean laps only.
- A lap through the pit lane, reset to the track, with a coverage gap or with a setup change during the lap never counts, even after a first reason such as traffic.
- **Track memory shows your real times**: the best lap (or the average lap for the race) with each validated setup, over all sessions, updated lap after lap. Before your first lap with it, the simulated time is shown in grey as "simulated time · no lap measured" (it was shown as "your best"). A setup validated before 1.5.9 takes the time already in its file name.
- The best lap added to a qualifying file name is the same AC time.
- The MEASURE page shows the same best lap of the session.
- The log compares every new AC best lap with SetupLab's times and warns when one is not counted, with the reason.
- The last lap left out of the analysis but counted by AC says so ("left out of the analysis (traffic) · counted by AC timing").

Qualifying tyres:

- **On a dry track, a qualifying setup uses the softest compound of the mounted range**: hypersoft, ultrasoft, supersoft, then soft, recognised by name (English or French, e.g. "Super tendre") or short name (HS, US, SS, S), within the same range (for example "Grip Formule 3 - …"). A compound refused with "Modify…" or imposed in the settings comes first. The result says "qualifying rule: the softest"; when no soft compound is recognised, the log lists the compounds.
- A refused compound is kept at the compound you chose to keep, not at the one in the car.

Rain:

- **The track switches between dry and wet only after the new state has lasted 20 seconds** (CSP's water reading could jump from 19 % to 39 % and back to nothing within 90 seconds, flipping the setups four times). At launch, and on a new car or track, the state read is taken at once.

Free CSP 0.2.11 ([issue #2](https://github.com/VincentChevalier44/SetupLab/issues/2)):

- When CSP gives empty car files, SetupLab reads their raw text (packed `data.acd` included).
- When it gives no setup settings, SetupLab deduces them from the car's `setup.ini` and the current setup, in AC's setup-file encoding. The J0 report says so, and the settings/file consistency is shown as "not verifiable" (settings locked by a series and the car's default setup are not known in that mode).
- Lists returned by CSP in another form than a Lua table are accepted, and the report gives the type received otherwise.

Review and clean-up:

- Race computation: tyre compounds are now compared at the measured tyre temperature, as in qualifying (the race comparison used the curve plateau).
- Car model: ballast was counted twice when the car mass came from CSP; the top speed uses the same force curve for its bracket and its bisection; one brake bias range for the file and the setup.
- Setup steps: gear ratio lists read from the step minimum.
- ERS: the optimised race plan is evaluated in steady state, like the car's own strategies; ERS profiles are read in a fixed order.
- Optimiser: the robustness reserve is sized for the whole group, and the current setup no longer spends evaluations on a loss that is zero by definition. Unused gear-shift counting removed from the lap simulation (faster evaluations).
- The "Performance / Stability" help text now matches the computation (towards 1: fastest; towards 0: more stable).
- English interface: the "Your times" line and the qualifying tyre rule are translated again; gains have the same sign everywhere (negative: faster).
- Track grip read from CSP is normalised in one place; one gravity constant; lap-time tolerance, tyre vocabulary, brake bias range and other values moved to the configuration.
- The list of CSP functions in the J0 report matches the functions SetupLab really calls. The issue template asks for the CSP version.
- The archive now contains the `LICENSE` file.
- Offline test bench: 430 tests, 30 counter-checks (each fix undone in turn must fail a test).

## 1.0.0-beta.1.5.8 — 2026-11-05 — beta 1.5.8: repository renamed SetupLab

Why this update: the GitHub repository is now named **SetupLab** (it was ACSetupLab). SetupLab now uses the new addresses directly, without going through GitHub's redirects. Nothing else changes. From 1.5.4, click **Update** in the SetupLab window; from 1.5.2 or older, delete the old `SetupLab` folder first, then extract the archive (see the README).

- In-game update: SetupLab reads the latest version at `github.com/VincentChevalier44/SetupLab` and downloads from there. The version file (`update.txt`) keeps a line with the old address for the versions 1.5.4 to 1.5.7 already installed, so they still find this update.
- Links in the app (HELP tab), the README and the user guide point to `github.com/VincentChevalier44/SetupLab`. The online user guide is now at `vincentchevalier44.github.io/SetupLab/notice.html` (the old address no longer works).
- Offline test bench: 422 tests.

## 1.0.0-beta.1.5.7 — 2026-11-05 — beta 1.5.7: online mode, race setup refined during the race

Why this update: SetupLab paused online; and in a race you start on the grid, without the setup menu, so SetupLab could not be used there, and the RACE tab needed a validated SetupLab qualifying setup first. Now SetupLab works online exactly as offline, and the race itself is analysed lap after lap: SetupLab offers a race setup at the finish, for your next race. From 1.5.4, click **Update** in the SetupLab window; from 1.5.2 or older, delete the old `SetupLab` folder first, then extract the archive (see the README).

Online mode:

- **SetupLab works online exactly as offline**, in every session, race included: same steps, versions, files, announcements and loads. Nothing is sent to the server. A setup imposed by the server is not loaded, as offline.
- New setting **Active online** (SETTINGS tab), ticked by default. Untick it if a league's rules forbid apps: SetupLab then pauses online. While it is paused for that reason, an **Enable SetupLab online** button appears under the pause banner, on every tab.
- **Traffic filter, online and offline (AI cars included)**: outside a race session, a lap with another car less than 40 m ahead or 8 m behind for more than 2 s in total is not counted (slipstream, blocking): it no longer skews the calibration or the clean-lap count. The J0 report shows the online state and the number of laps rejected for traffic.

Race setup refined during the race:

- **New window "SetupLab Track"**, opened from the CSP app bar while driving: the same interface as the setup-menu window. When the setup-menu window is shown, it gives way and shows a single line, so a click is never handled twice.
- **RACE tab, in a race session: "Refine during the race"** (or SetupLab Active) starts from the setup in the car, without a SetupLab qualifying setup. The lap count is read from the session (estimated from the duration and the simulated lap time for a timed race); a count you set during the race is kept until the next session. Outside a race session, the race still starts from a validated qualifying setup.
- **Race laps in traffic count for the race**: in a race session, a lap driven close to another car is kept and marked "in traffic". It counts for the race refinement (pace, fuel use, wear, tyres) and in the lap counts shown ("12 race laps analysed (9 in traffic)"), never for the calibration, the qualifying lap or the best lap of a setup. Outside a race session, such a lap is still rejected. The lap after the chequered flag does not count.
- **Nothing is loaded once the race has started**, pit stop included: no "Try", no "Load", "Start over" does not put a setup back, and "Validate" only saves the file, for your next race (it becomes the race reference on this track). Before the start, nothing changes: you can still start from the qualifying version of your choice and try the race v1 in the pits.
- **Laps with a driving incident count for the race too**: in a race session, a lap with an off-track, a cut, a spin, a big slide, a wheel lock-up, an impact or invalidated by AC is kept and marked (it counts for the race refinement, never for the calibration or the qualifying lap). A lap through the pit lane, or after the car was reset to the track, is still rejected. Outside a race session, nothing changes.
- **The race setup is computed once, at the finish**: during the race session SetupLab only analyses your laps (no computation slowing the game down); a few seconds after your own chequered flag (not the leader's), once your last lap is recorded, it computes the setup from the whole race and announces it once: "race setup vN for your next race", with the laps analysed. Exceptions: the "Compute the race setup" button, and, before the start, starting from a SetupLab qualifying version (its race v1 is computed at once so you can try it in the pits). The overlay says the same. The start and the finish of the race are written to the log.
- **The setup you load counts**: in a race session, a setup loaded or changed in AC's setup menu (car stopped) is read again on its own after about 1.5 s and becomes the base of the race refinement, whatever it is. Fuel and brake bias do not count. Outside a race session, nothing changes.
- **After your flag, the computation runs at full speed**: below 60 frames per second SetupLab normally keeps a quarter of its share of each frame, which made the race computation take 5 to 10 minutes; after your finish it uses its full share (about 1 to 2 minutes; the cool-down lap may be slightly less smooth meanwhile). The step card shows "Race finished · computing the race setup" with its progress, and the bottom panel says "Refinement computation" instead of "Manual computation".
- **Choosing a race start turns SetupLab on**: "Refine during the race", "Start from qualifying vN" and "Resume my race vN" switch the Active toggle on, like choosing a qualifying start.
- In-app help and user guide: new "During a race" section.
- Offline test bench: 421 tests. Tried in game: the online mode, and a full race refined from the grid (setup loaded from AC's menu, laps in traffic and with incidents counted, race setup computed at the finish, validated and loaded after the race).
- DIAGNOSTICS tab: the pit strategy line is translated into English again after a race setup is loaded.

## 1.0.0-beta.1.5.6 — 2026-11-03 — beta 1.5.6: no longer inactive with the free CSP 0.2.11

Why this update: with Custom Shaders Patch 0.2.11 (the free version installed by Content Manager), SetupLab stayed inactive and showed "Context unreadable: flag unreadable: isAltOnlineRace" ([issue #1](https://github.com/VincentChevalier44/SetupLab/issues/1)). This CSP does not have that flag at all. From 1.5.4, click **Update** in the SetupLab window; from 1.5.2 or older, delete the old `SetupLab` folder first, then extract the archive (see the README).

- CSP 0.2.11: the alt-online flag (`isAltOnlineRace`: a fake online race driven by a New Modes script) does not exist in this CSP, so SetupLab now reads it as "not an alt-online race" instead of staying inactive. Such a race needs a newer CSP, which has the flag. The three other safety flags (online race, replay, replay-only mode) exist in 0.2.11 and still make SetupLab inactive when they cannot be read.
- Offline test bench: the simulated CSP 0.2.11 now lacks this flag, like the real one (checked against the 0.2.11 SDK), and the full cycle runs on it: discovery, computation, Validate, load in the pits.

## 1.0.0-beta.1.5.5 — 2026-11-03 — beta 1.5.5: overlay bar (lock, reduce, close), version announced from your own setup, local time in file names

Why this update: CSP's title bar cut the top of the overlay, which could not be locked in place; starting from your own setup or the default one, the overlay did not say when v1 was ready; saved file names were in UTC with CSP 0.3.1 and newer; a race refinement waiting for its number of laps had nowhere to enter it; the overlay showed during replays. From 1.5.4, click **Update** in the SetupLab window; from 1.5.2 or older, delete the old `SetupLab` folder first, then extract the archive (see the README).

- RACE tab: the number of race laps can be set under the step card while the race refinement runs (it was only in the start card, so a race refinement waiting for its laps had nowhere to enter them).
- SETTINGS tab: the "Setup settings" table folds, closed by default (click its header).
- In-game overlay: nothing is shown during a replay.
- In-game overlay: new SetupLab bar instead of CSP's title bar, which cut the top of the overlay. It shows the setup on track (or SetupLab's state) and three buttons: a padlock that locks the overlay in place (position and size), reduce (the bar alone, with the gap on your laps) and close (the CSP app bar opens it again). Drag the bar to move the overlay. The padlock and the reduced state are kept from one session to the next. AC must be restarted once for the window to lose CSP's title bar.
- In-game overlay: a proposed version is announced ("v1 ready", predicted gain, "back to the pits: Try v1") even when the car still has your own setup or the default one. Before it, the overlay shows what is left to do (for example the clean laps still needed).
- Saved file names use your local time again with CSP 0.3.1 and newer: CSP now blocks the Windows call SetupLab used, so the local time is read through Lua's `os.date` (read only). They were in UTC.
- Debug window: only the visible log lines are drawn, the others only count for the height.
- Without the "Racing 26" theme (fallback display): coloured buttons keep readable text when pressed (contrast of at least 5:1), with the theme's colours.

## 1.0.0-beta.1.5.4 — 2026-11-03 — beta 1.5.4: new interface, one click everywhere, a guided flow, race start of your choice, in-game update

Why this update: loading took two clicks, trial files piled up in the setups folder, and the race could not resume after an AC restart. Now each step is one click, only the versions you validate stay, the race starts from the qualifying version you choose, and SetupLab can update itself.

- **Loading in one click**: "Load" puts the setup in the car at once, in the pits; the "Confirm" step is gone. A backup copy of the current setup is still saved just before, when it is useful (not when the car holds a setup SetupLab put in it, unchanged). A double click does not load twice.
- **Choosing your start loads it**: "Resume my reference" or "Car's default setup" puts that setup in the car in the same click.
- **"Try" puts the version in the car**: "Try vN" loads the proposed setup at once, in the pits. Its trial file goes to the Recycle Bin as soon as the load is checked, so only the versions you validate stay in your setups folder.
- **"Start over" puts your previous setup back**: refusing the version that is in the car loads the setup you had before (your reference, or the backup copy made before the trial).
- **"Validate" always puts the kept version in the car**: after the trial with some settings refused, or validated without a trial ("Validate without trying · puts it in the car"). The refinement carries on from it and your laps judge it. If the car is not ready (setup menu closed), the version is still validated and the reason is shown under "Load".
- **After each validation, SetupLab asks**: "Carry on refining" (a new version with your next laps) or "Lock vN". Nothing new is computed until you answer; restarting the refinement counts as carrying on.
- **Race start of your choice**: the RACE tab lists your validated qualifying versions on this track (v1, v2, v3...), including those validated during an earlier AC launch. "Start from qualifying vN" puts it in the car and starts the race refinement in one click. Other SetupLab qualifying files are still recognised when you load them from AC's setup menu.
- **"Resume my race vN"**: a race setup validated earlier goes back into the car and its refinement carries on from it (numbering continues).
- **A SetupLab setup loaded from AC's menu becomes the reference**: when the car holds exactly one of your kept SetupLab files (memory reference or validated version), its differences with the previous setup are no longer taken as your own tweaks. Setting a tweaked value back by hand releases it too, and so does a SetupLab load that changes that setting.
- **Refused aid levels are remembered (wet track)**: an ABS or traction control level you refuse in "Modify…" is no longer proposed by the next versions (until "Release your changes"), and "Validate" puts the kept levels back in the car.
- **In-game update**: once per AC launch, SetupLab reads the latest version number on GitHub (setting "Check for updates at launch", ticked by default). If it is newer, an "Update" button appears at the top of the window, to click in the pits with the car stopped; nothing is downloaded without your click. SetupLab then downloads the release archive, checks its size, SHA-256 fingerprint and content, and replaces the app's files in one go (the previous ones are put back if anything fails). Files of the old version that no longer exist go to the Recycle Bin. CSP then reloads the app, which comes back on standby. No game or personal data is sent; GitHub only sees your IP address, as for any web page. To go from 1.5.2 to 1.5.4, install by hand one last time.
- **Laps with an incident no longer count**: a spin, a big slide of the rear, a wheel lock-up under braking (ABS not working), an impact (damage), a car reset or a track cut now rejects the recorded lap, with its reason shown. Such a lap no longer counts as a clean lap and no longer skews the calibration. The computation engine itself is unchanged.
- **New interface, "Racing 26"**: every page has a new layout.
  - Header with the logo, car and track, session and conditions, pits / track / standby state, language and the Active switch; tabs with counters.
  - Step card: big title, 4 labelled steps, your times, target and predicted delta, one main button, and Start over and Lock as icon buttons (their name shows on hover).
  - Panels: proposed settings (Kept | Refused under "Modify…"), balance by corner speed, hot tyres, simulated speed, versions; start choice cards with the track and conditions; race start card, stint and pit strategy; memory grid; measurement; settings with switches and steppers (no more clipped labels); diagnostics; help; overlay and debug windows.
  - Two columns from 640 px wide, everything stacked below.
  - Near-black background, cut-corner panels, cyan action colour, racing colours (green gain, amber to confirm, red loss). Fonts shipped with the app: Barlow, Barlow Condensed and JetBrains Mono (SIL Open Font License 1.1, in `fonts/`); without them, the app keeps Segoe UI.
- New app logo.

## 1.0.0-beta.1.5.2 — 2026-11-02 — beta 1.5.2: race setup from your qualifying setup, pit strategy, window back

Why this update: some players closed the SetupLab window with its X and could not get it back, even after reinstalling. After loading a qualifying setup, the race setup waited for a new qualifying version or more laps instead of starting from the setup in the car, and the pit stop menu kept its own tyre pressures. **To update, delete the old `SetupLab` folder first**, then extract the new archive (see the README).

- **Race setup from any of your numbered SetupLab qualifying setups**: v1, v2, v3..., trials and best-lap names included, from an earlier session too (AC restarted). The one in the car is recognised by its values, even after AC re-saved it from its menu; otherwise the RACE tab lists them and asks to load one from AC's setup menu.
- **First race version straight away**: with SetupLab active in a race session, the first race version is computed as soon as a SetupLab qualifying setup is in the car, without extra laps (your laps with it were driven in qualifying); the next race versions wait for the minimum of clean laps. A setup loaded from AC's menu after the discovery is recognised at once (the car's setup is re-read in the pits).
- **Race computed from the qualifying setup in the car, even during a qualifying refinement**: "Compute the race setup" while qualifying is being refined makes the race the active refinement; it starts at once from the qualifying setup in the car (v1, v2...), without waiting for a next qualifying version. The step card and the overlay follow the race and name the setup it starts from. Qualifying keeps its versions and can be resumed from the QUALIFYING tab. A qualifying computation in progress (for example with "first setup right away" ticked) is interrupted instead of running first, and redone when qualifying is resumed.
- **Pit strategy**: when SetupLab loads a race setup (two clicks in the pits), the selected quick pit preset gets its tyre pressures and tyres, so a tyre change is planned at the stop; it is also done when that race setup was already in the car. Fuel and repairs are left as you set them. A compound missing from the pit menu is not set, and anything the game refuses is reported (RACE tab and J0 report, with the values read back from the menu). A setup loaded from AC's menu does not change the pit menu.
- **Main window back on the setup screen**: its close button is removed, and its internal name changes so CSP shows it again for players who had closed it (it was saved as closed outside the app folder, so reinstalling did not help). Its position and size reset once.
- Overlay: says where the "SetupLab active" checkbox is (SetupLab window, setup screen).
- New app icon.
- **Your tweaks are measured from the last setup SetupLab loaded**: loading the race setup after a qualifying setup no longer turns every difference between the two into a "tweak" kept by the next qualifying versions.
- **Step card in its own tab**: the step card (Start, Drive, Try, Validate) only shows in the tab it is about (QUALIFYING or RACE), no longer in the other tabs; in a race session the window opens on the RACE tab.
- **Buttons easier to see**: buttons without a colour (Lock, Start over, Validate vN, Validate without trying, Modify...) now have a lighter fill and a thin blue outline, so they no longer look like plain text inside the cards.
- **Journal in CSP's log**: each line of SetupLab's journal is also written to CSP's log (`Documents\Assetto Corsa\logs\custom_shaders_patch.log`, lines `[Lua: App: SetupLab]`), on one line and at the same rate, so a session can still be checked after AC is closed (CSP replaces that file when AC starts again). The lines are in French, like the J0 report.
- Tried in game on CSP 0.3.2-preview2: qualifying versions, race setup from the qualifying setup in the car, pit strategy. 349 offline tests.

## 1.0.0-beta.1.5.1 — 2026-10-29 — beta 1.5.1: clear feedback after each lap, CSP 0.3.1 compatibility

Why this update: in game, after a clean lap, SetupLab looked as if it had not seen the lap. It had counted it and was computing, but said nothing while computing, and nothing at all when the current setup was already the best it could find. Custom Shaders Patch 0.3.1-preview2 also changed two things SetupLab relied on.

- **Clear feedback after each lap**: the overlay, the step card and the window now say "clean lap counted", then "computing the setup; I keep analysing your laps" (in blue) until the version is announced. When your setup is already the best found (possible gain under 0.05 s), it is said, with one on-screen announcement. A lap that is not counted while SetupLab waits for its minimum is announced on screen with its reason (off track, lap invalidated by AC, brake bias changed while driving, pit lane...).
- **CSP 0.3.1-preview2: precise clock**: this CSP blocks the Windows clock SetupLab used to time its computation, which fell back to a fixed amount of work per frame (slower computations, possible small stutters, frame cost shown as 0 ms). SetupLab now uses CSP's own precise clock (`os.preciseClock`) instead; the DIAGNOSTICS tab and the J0 report say which clock is in use.
- **CSP 0.3.1-preview2: wing heights in millimetres**: CSP now reports wing ground heights in millimetres, so the ride-height reference was refused and ride height was never optimised. They are now read correctly, and ride height is optimised again (reduced search).
- With CSP 0.3.1-preview2, local time is not available to apps: saved file names use UTC time (`..._13h31m42sUTC.ini`).
- Tried in game on CSP 0.3.1-preview2. Over 320 offline tests.

## 1.0.0-beta.1.5 — 2026-10-26 — beta 1.5: guided flow, settings one by one, race after qualifying, new interface, English

- **Guided flow in 4 steps**: Start, Drive, Try, Validate, with the same names everywhere, and one main button at a time.
- **Starting point (step 1)**: "My current setup" (the one in the car: yours or the default one), "Car's default setup" (each setting at its default value, written to `SetupLab_Default.ini` and loaded in the pits; fuel, compound and car-script settings kept) or "Resume my reference" (unlocking it if locked). Choosing activates SetupLab and clears the kept hand changes; nothing is proposed before the starting setup is in the car. "Change the starting point" chooses again.
- **Validate in one click, or modify**: everything is kept by default; "Modify…" lists the changed settings one by one under their family, each kept or refused with one click (for example, refuse the rear wing only).
- **RACE tab locked** until a qualifying version is validated, with a button to the QUALIFYING tab.
- **What SetupLab takes into account**, in the SETTINGS tab: weather and track (air and track temperature, grip, wet), track profile from the simulated lap (slow, medium and fast corners, chicanes, longest straight, share of full throttle, braking, fast and slow corners), settings optimised and kept.

- **When SetupLab proposes a setup**, at the top of the SETTINGS tab: "First setup right away, from the car and the track" (unticked by default; the next versions wait for the minimum), clean laps before a proposal (slider 0 to 10, 2 by default, 0 = right away) and driving minutes (0 by default) with the setup currently in the car; laps and minutes must both be reached, and they are counted again after each load. Progress is shown in the step card and the overlay.
- **Race setup from the qualifying setup**: the race computation now waits for a validated qualifying setup on the track (otherwise the practice one), loaded in the car, and for the race lap count. The RACE tab shows the three conditions, a button to load the qualifying setup and a lap slider; the lap count is kept per car and track.
- **Trial before validation**: "Try vN" writes the proposed setup into a trial file to load in the pits; after driving, "Validate vN" saves the kept settings. Refused settings keep their old value in the next computations ("Release your changes" frees them). Everything kept: the trial file is renamed into the version; otherwise the trial file goes to the Recycle Bin. No new proposal while a trial is waiting.
- **Mod cars and tracks**: folder and file names with spaces, accents or brackets are accepted (car data, memory, saving); karting tracks from 200 m and long tracks up to 75 km (Nordschleife Endurance, Isle of Man); kart tyres; `AWD2` drivetrains; track curvature much less sensitive to a noisy AI line; road surface recognised under common names (ASP, ASPH, TARMAC), pit lane and low-grip surfaces ignored; track grip read from CSP checked (percent scale, out-of-range values ignored and shown); open layouts sampled up to just before the finish; springs and dampers kept when the tyres have no load sensitivity (old `tyres.ini` format).
- **Flow fixes from an adversarial review**: a refinement started by hand from a tab keeps its kind (race in practice, qualifying in a race session); stopping and restarting resumes the same versions; a new starting point sends abandoned trial files to the Recycle Bin; the step card covers a locked setup ("Unlock"), a version not kept still in the car, and a partial validation with the full trial still in the car; "Lock" refuses a version with no kept setting; one primary button at a time; version numbers never reuse a number kept in the track memory.
- **New interface**: SETUPLAB header with version, EN/FR badge and "SetupLab active"; uppercase tabs (QUALIFYING, RACE, MEMORY, MEASURE, SETTINGS, DIAGNOSTICS, HELP) with the active tab underlined in blue; a "Step N/4" card always at the top with the button for the next step; more compact content; a HELP tab.
- **English and French**: English by default, French with one click. Everything is translated: menus, buttons, messages, on-screen announcements, hover help, overlay and debug window. Help on hover for every app setting. Setting explanations are written in both languages.
- **File names follow the language**: `SetupLab_Quali_v1.ini`, `_Race`, `_Wet`, `_trial`, `SetupLab_Before_load_…` in English; the French names are unchanged. Version numbers continue across both languages; existing files are still recognised.
- **Documentation**: user guide in English (`docs/notice.html`) and French (`docs/notice.fr.html`), both in the archive; README and changelog in English.
- **Tried in game.**
- **Tests**: over 320, including the full flow replayed in English with every tooltip open (no French text may remain), the cost of the English interface, the effect buttons, the race panel, the language badge and the English file names.

## 1.0.0-beta.1.4 — 2026-10-22 — beta 1.4: analysis until you return to the pits

- On track, a proposed version stays provisional: one announcement per version, "vN in preparation" ("I have the minimum information; I keep analysing your laps"), then each clean lap updates it without a new announcement.
- In the pits, it is announced as ready, with the number of clean laps analysed.

## 1.0.0-beta.1.3 — 2026-10-22 — beta 1.3: in-game overlay

- New "SetupLab Overlay" window: whether the setup on track is better or worse than the previous one on your laps, your last lap, the settings that changed most with their predicted gain, and the next version when ready.

## 1.0.0-beta.1.2 — 2026-10-22 — beta 1.2: works with the free CSP (0.2.11)

- Runs on Custom Shaders Patch 0.2.11 (the free version installed by Content Manager), not only on the paid previews.
- Installation fixed: extract the archive into `apps/lua/`.
- Tidy files: clear names (`SetupLab_Qualif_v1.ini`, `SetupLab_Course_Pluie_v3.ini`), version numbers continuous on the track, your best real lap added to the name of a kept qualifying version, unkept versions and redundant backup copies sent to the Recycle Bin.

## 1.0.0-beta.1 — 2026-10-22 — first public beta

- Qualifying and race setups computed and explained setting by setting, model calibrated on your laps.
- Refinement while you drive ("SetupLab active"), versions announced on screen, validation before any file is written, loading in the pits in two clicks, "Start over", "Lock".
- Your times (best lap, average, estimated target, real gain) and your own changes in the pits kept.
- Track memory per session and track state; rain (CSP, Pure); custom setup names.
- User guide in HTML.

The detailed development history before the public beta (internal versions 0.1.0 to 1.7.0) is kept outside this repository.
