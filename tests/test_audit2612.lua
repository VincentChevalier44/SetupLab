-- Régressions du 26/12/2026. Aucune API du jeu ou du disque n'est utilisée pour les setups.
local T, Fake = require('t'), require('fakehost')
local U, K = require('src/util'), require('src/config').K
local Id, Files = require('src/setup_identity'), require('src/setup_files')
local Loader, Exporter = require('src/setup_loader'), require('src/exporter')
local Memory, Recorder = require('src/track_memory'), require('src/recorder')
local Store, Conditions = require('src/store'), require('src/conditions')
local Space, Strategy = require('src/setup_space'), require('src/race_strategy')
local Refine, Ui = require('src/refinement'), require('src/ui')
local tests = {}

local function wait(h, test, limit)
  for _ = 1, limit or 24000 do
    h.sim.time = h.sim.time + 1000 / 60
    script.SETUPLAB__UPDATE(1 / 60)
    if test() then return end
  end
  error('délai de contrôle dépassé')
end

local function ready(opts)
  opts = opts or {}
  opts.car = opts.car or require('fixtures/cars/lamborghini_huracan_gt3_evo2')
  opts.track = opts.track or require('fixtures/tracks/monza')
  local h = Fake.new(opts)
  if opts.beforeDiscovery then opts.beforeDiscovery(h) end
  h.sim.raceSessionType = opts.session or 1
  h.car.isInPit, h.car.isInPitlane, h.car.speedMs = true, true, 0
  Fake.install(h)
  assert(loadfile(PY.appDir .. '/SetupLab.lua'))()
  local app = rawget(_G, 'SETUPLAB').app
  app.settings.optBudgetEvalsQ, app.settings.optBudgetEvalsC = 80, 20
  wait(h, function() return app.discoveryState == 'done' and app.report ~= nil end)
  T.eq(app.perf.errors, 0)
  app.settings.compoundChoice = app.discovery.compoundIndex
  return h, app
end

local function version(opts)
  local h, app = ready(opts)
  app.handleIntents({ start = { kind = 'quali', mode = 'mine' } })
  local r = assert(app.refine)
  wait(h, function() return r.version >= 1 and r.phase == 'tours' end)
  for i = #r.history, 1, -1 do
    if r.history[i].version then return h, app, r, r.history[i] end
  end
  error('version de qualification absente')
end

local function judge(app, e, verdict)
  app.handleIntents({ refineJudge = { version = e.version, verdict = verdict } })
end

local function toggle(app, e, key, keep)
  app.handleIntents({ effect = { version = e.version, key = key, keep = keep } })
end

local function optional(e)
  for _, g in ipairs(e.groups) do
    for _, item in ipairs(g.items) do
      if not item.required and item.change and item.key ~= 'fuel' then return item.key end
    end
  end
  error('modification facultative absente')
end

local function spinner(h, name)
  for _, sp in ipairs(h.spinners) do if sp.name == name then return sp end end
  error('cran absent ' .. name)
end

local function change(text, name, value)
  local out, n = text:gsub('(%[' .. name .. '%]%s*VALUE=)[^;\r\n]*', function(header)
    return header .. tostring(value)
  end)
  T.eq(n, 1, name)
  return out
end

local function folder(h) return assert(Exporter.targetFolder(h)) end

local function asBackup(h, app, text, n)
  local name = 'avant-' .. tostring(n) .. '.ini'
  local path = folder(h) .. '/' .. name
  h.written[path] = text
  local rec = Files.backup(app, { name = name, text = text, path = path })
  app.written[name] = rec.hash
  return rec
end

local function drain(h, app)
  wait(h, function() return #app.fileOps == 0 and not app.loadCheck end)
  T.eq(app.perf.errors, 0)
end

tests['AX01 P0-01 validation puis rangement, carburant, freins et aides distincts survivent'] = function()
  local h, app, _, e = version()
  local cases = {}
  for _, key in ipairs({ 'FUEL', 'FRONT_BIAS', 'ABS', 'TRACTION_CONTROL' }) do
    local n = assert(Id.values(e.text)[key], key)
    cases[#cases + 1] = asBackup(h, app, change(e.text, key, n + 1), key)
  end
  cases[#cases + 1] = asBackup(h, app, e.text .. '\n[FUEL]\nVALUE=30\n', 'ambigu')
  cases[#cases + 1] = asBackup(h, app, e.text .. '\n;note personnelle\n', 'note')
  local identical = asBackup(h, app, e.text, 'identique')
  judge(app, e, 'valider')
  T.eq(e.status, 'validée', app.ui.message)
  drain(h, app)
  for _, copy in ipairs(cases) do T.eq(h.written[copy.path], copy.text, copy.name) end
  T.eq(h.written[identical.path], nil, 'seul le doublon strict part')
  T.eq(h.written[e.path], e.text)
end

tests['AX02 P0-01 dernier fichier disparu et changement entre la mise en file et le rangement'] = function()
  local h, app = ready()
  local live = app.currentSetupText()
  local other = 'autre.ini'
  local backup = asBackup(h, app, live, 1)
  local rec = { file = other, name = other, text = live, hash = U.hashString(live), group = 'qualif', bucket = 'sec' }
  app.memory['qualif|sec'], app.written[other] = rec, rec.hash
  app.lastLoadKind, app.loaded.quali = 'quali', rec
  local path = folder(h) .. '/' .. other
  for _, phase in ipairs({ 'absent', 'modifié', 'copie modifiée' }) do
    h.written[path], h.written[backup.path] = live, live
    Files.queueDuplicates(app, folder(h), { rec }, app.queueFileOp)
    T.eq(#app.fileOps, 1)
    if phase == 'absent' then
      h.written[path] = nil
      T.no(Files.recoverable(app, live, { rec }, function() return nil end), 'aucune copie sur disque')
    elseif phase == 'modifié' then h.written[path] = live .. ';autre\n'
    else h.written[backup.path] = live .. ';autre\n' end
    drain(h, app)
    T.ok(h.written[backup.path])
    T.eq(#h.recycled, 0)
  end
end

tests['AX03 P0-02 homonyme sur un autre tracé, ancien contexte et file abandonnés'] = function()
  local h, app = ready()
  local copy = asBackup(h, app, app.currentSetupText(), 1)
  local newFolder = folder(h):gsub('/monza$', '/spa')
  local twin = newFolder .. '/' .. copy.name
  h.written[twin] = copy.text
  app.queueFileOp({ op = 'corbeille', name = copy.name, hash = copy.hash, dupOf = 'V1.ini' })
  T.eq(#app.fileOps, 1)
  local before = app.contextKey
  h.ac.getTrackID = function() return 'spa' end
  h.ac.getTrackFullID = function() return 'spa' end
  app.nextContextAt = 0
  wait(h, function() return app.contextKey ~= before end, 300)
  T.eq(#app.backups, 0)
  T.eq(app.written[copy.name], nil)
  T.eq(#app.fileOps, 0)
  T.eq(h.written[twin], copy.text)
  T.eq(h.written[copy.path], copy.text)
  T.no(Files.isBackup(app, newFolder, copy.name, copy.hash))
  local host = { ac = h.ac, io = h.io, requireSession = true, setupContext = app.contextKey }
  h.ac.getTrackFullID = function() return 'spa/autre' end
  T.no(Exporter.writeNew(host, 'copie', copy.text).ok, 'même dossier, tracé différent')
  T.eq(#h.recycled, 0)
end

tests['AX04 P0-01 aucune suppression définitive sur ancien CSP ou version inconnue'] = function()
  local h, app = ready()
  local b = asBackup(h, app, app.currentSetupText(), 1)
  for _, versionName in ipairs({ '0.2.11', 'inconnu', false }) do
    h.ac.getPatchVersion = function() return versionName or nil end
    app.queueFileOp({ op = 'corbeille', name = b.name, hash = b.hash })
    T.eq(#app.fileOps, 0)
    T.no(Exporter.recycleOwn(h, b.name, b.hash, b.text).ok)
    T.eq(h.written[b.path], b.text)
  end
  T.eq(#h.recycled, 0)
  T.ok(U.hasRecycleBin('0.3.2-preview2'))
end

tests['AX05 P1-01 une évolution du seul carburant a sa ligne même sans gain'] = function()
  local _, app = ready()
  local e = { disc = app.discovery, deltas = { fuel = 1 }, timeCurrent = 65, timeProposed = 65 }
  T.ok(app.proposalChanges(e))
  e.groups = Refine.groups(e)
  T.eq(Refine.count(e), 1)
  T.eq(e.groups[1].items[1].key, 'fuel')
  Refine.toggle(e, 'fuel', false)
  T.eq(Refine.count(e), 0)
  e.fuelRequired = true
  e.groups = Refine.groups(e, e.groups)
  Refine.toggle(e, '*', false)
  T.eq(Refine.count(e), 1, 'hausse indispensable')
  e.deltas.fuel = 0
  T.no(app.proposalChanges(e))
end

tests['AX06 P1-02 six puis quarante-deux tours pendant et après calcul, exporter exige un nouveau résultat'] = function()
  local h, app = ready()
  h.car.fuelPerLap = 2.2
  Fake.raceReady(h, app, 6)
  local function compute()
    app.handleIntents({ raceStart = true })
    T.eq(app.race.state, 'running', app.ui.message)
    wait(h, function() return app.race.state ~= 'running' end)
    T.eq(app.race.state, 'done', app.race.error)
    return app.race.result.race
  end
  local old = compute()
  T.eq(old.laps, 6)
  T.eq(old.fuelStart, 18)
  local before = h.writeCalls
  app.handleIntents({ raceLaps = 42, raceSave = true })
  T.eq(h.writeCalls, before)
  T.no(Ui.resultFor(app.race))
  T.no(app.race.saveStatus.ok)
  local updated = compute()
  T.eq(updated.laps, 42)
  T.eq(updated.fuelStart, 100)
  app.handleIntents({ raceSave = true })
  T.ok(app.race.saveStatus.ok, app.ui.message)
  T.eq(Id.values(app.saved.race.text).FUEL, 100)
  app.handleIntents({ raceStart = true })
  T.eq(app.race.state, 'running')
  app.handleIntents({ raceLaps = 6 })
  T.no(app.saved.race)
  T.ok(app.race.expired)
  wait(h, function() return app.race.state ~= 'running' end)
  T.no(Ui.resultFor(app.race))
  T.eq(app.perf.errors, 0)
end

tests['AX07 P1-02 changements de règles et de distance invalident aussi une version en essai'] = function()
  local h, app = ready()
  Fake.raceReady(h, app, 6)
  h.car.fuelPerLap = 2.2
  app.handleIntents({ refineStart = 'race' })
  local r = assert(app.refine, app.ui.message)
  wait(h, function() return r.version >= 1 and r.phase == 'tours' end)
  local e = assert(app.race.decision)
  judge(app, e, 'essayer')
  drain(h, app)
  T.eq(e.status, 'essai', app.ui.message)
  local lr = #h.loadCalls
  app.handleIntents({ raceLaps = 42 })
  T.ok(e.expired)
  T.no(e.ready)
  judge(app, e, 'valider')
  T.eq(e.status, 'périmée')
  T.eq(#h.loadCalls, lr)
  T.no(app.memory['course|sec'])
  T.ok(Refine.drift(Refine.inputs('race', app.settings, 42, { stops = 1 }), Refine.inputs('race', app.settings, 42)))
end

tests['AX08 P1-03 jamais de redirection silencieuse du verrou pour le même châssis'] = function()
  local h, app, _, e = version()
  local original = change(e.text, 'FUEL', 30)
  local name, key = 'base-figee.ini', e.group .. '|' .. e.bucket
  local path = folder(h) .. '/' .. name
  h.written[path] = original
  local k = app.storeKey('mem', app.discovery, e.group, e.bucket)
  T.ok(Store.put(app.store, k, { file = name, hash = U.hashString(original), version = 1, locked = true }))
  app.memoryFiles = {}
  app.refreshMemory()
  T.ok(app.memory[key].locked)
  T.no(Id.sameValues(e.text, original), 'la version change uniquement le carburant')
  local before = h.writeCalls
  judge(app, e, 'valider')
  T.eq(h.writeCalls, before)
  T.eq(app.memory[key].file, name)
  T.eq(h.written[path], original)
  T.no(e.status == 'validée')
  app.handleIntents({ memoryLock = { key = key, locked = false } })
  judge(app, e, 'valider')
  T.eq(e.status, 'validée', app.ui.message)
  T.eq(app.memory[key].file, e.file)
  T.eq(h.written[path], original)
end

tests['AX09 P1-04 valider à 45 L impose le chargement du carburant demandé'] = function()
  local h, app, _, e = version()
  local target = Id.values(e.text)
  for _, sp in ipairs(h.spinners) do sp.value = target[Id.key(sp.name)] or sp.value end
  spinner(h, 'FUEL').value = 45
  h.car.absMode, h.car.tractionControlMode = target.ABS, target.TRACTION_CONTROL
  h.car.compoundIndex = target.TYRES
  T.no(Loader.ready(h, app.currentSetupText(), e.text))
  judge(app, e, 'valider')
  T.eq(#h.loadCalls, 1, app.ui.message)
  T.ok(app.loadCheck)
  drain(h, app)
  T.ok(app.loadTest.ok, app.ui.message)
  T.eq(spinner(h, 'FUEL').value, target.FUEL)
  T.eq(Id.values(app.backups[1].text).FUEL, 45)
end

tests['AX10 P1-04 attente de légalité, refus de CSP et aide non appliquée'] = function()
  for _, mode in ipairs({ 'validating', 'illegal', 'aid', 'unknown' }) do
    local h, app, _, e = version()
    judge(app, e, 'essayer')
    T.ok(app.loadCheck, app.ui.message)
    local target = app.loadCheck.target
    if mode == 'aid' then h.car.absMode = assert(target.ABS) + 1
    elseif mode == 'unknown' then h.ac.getSetupSpinners = function() return {} end
    else h.ac.getCarSetupState = function() return mode, 'test' end end
    if mode == 'validating' then
      wait(h, function() return app.loadCheck and app.loadCheck.state == 'validating' end, 10)
      T.no(app.loaded.quali)
      T.no(app.loadVerified)
      h.ac.getCarSetupState = function() return 'legal' end
    end
    drain(h, app)
    if mode == 'validating' then
      T.ok(app.loadTest.ok, app.ui.message)
    else
      T.no(app.loadTest.ok)
      T.eq(app.loadTest.state, mode, app.ui.message)
      T.no(app.loaded.quali)
      T.no(app.loadVerified)
    end
  end
end

tests['AX11 P1-05 choix partiel, fichier manuel puis validation identiques au dernier calcul'] = function()
  local h, app, _, e = version()
  local key, full, before = optional(e), e.text, h.writeCalls
  toggle(app, e, key, false)
  T.ok(e.preview)
  T.no(Ui.resultFor(app.quali))
  app.handleIntents({ qualiSave = true })
  T.eq(h.writeCalls, before)
  T.no(app.quali.saveStatus.ok)
  wait(h, function() return e.preview.result or e.preview.failed end)
  local result = assert(Ui.resultFor(app.quali), e.selectionNote)
  T.ok(result.partial and result ~= app.quali.result)
  T.eq(result.deltas[key], nil)
  T.near(e.gain, result.timeCurrent - result.timeProposed, 1e-8)
  local selected = assert(Refine.selection(e))
  T.no(selected.text == full)
  T.eq(e.preview.text, selected.text)
  T.ok(selected.refused[key])
  app.handleIntents({ qualiSave = true })
  T.ok(app.quali.saveStatus.ok, app.ui.message)
  T.eq(h.written[app.saved.quali.path], selected.text)
  judge(app, e, 'valider')
  T.eq(e.status, 'validée', app.ui.message)
  T.eq(h.written[e.path], selected.text)
  T.near(app.memory[e.group .. '|' .. e.bucket].time, result.timeProposed, 1e-8)
  drain(h, app)
end

tests['AX12 P1-05 aucune écriture pour une sélection impossible ou une intention retirée'] = function()
  local h, app, _, e = version()
  local key, before = optional(e), h.writeCalls
  local snapshot = e.snapshot
  e.snapshot = nil
  toggle(app, e, key, false)
  judge(app, e, 'valider')
  wait(h, function() return e.preview and e.preview.failed end)
  T.no(Ui.resultFor(app.quali))
  T.eq(h.writeCalls, before)
  T.no(e.status)
  e.snapshot = snapshot
  toggle(app, e, key, true)
  T.eq(Ui.resultFor(app.quali), app.quali.result)
  toggle(app, e, key, false)
  judge(app, e, 'valider')
  T.ok(e.preview.intent)
  app.handleIntents({ refineStop = true })
  T.no(e.preview and e.preview.intent)
  local frames = 0
  wait(h, function() frames = frames + 1; return frames > 100 end)
  T.eq(h.writeCalls, before)
  T.no(e.status)
  T.eq(app.perf.errors, 0)
end

tests['AX13 P1-05 une modification requise résiste aux trois commandes et au refus forcé'] = function()
  local _, _, _, e = version()
  local item = assert(e.groups[1].items[1])
  item.required = true
  for _, key in ipairs({ item.key, e.groups[1].key, '*' }) do
    Refine.toggle(e, key, false)
    T.ok(item.keep)
  end
  item.keep = false
  T.no(Refine.selection(e))
end

local function sp(name, value, lo, hi)
  return { name = name, label = name, value = value, min = lo, max = hi, step = 1 }
end

tests['AX14 P1-06 écart A12, cran masqué et onglet caché restent fixes jusque dans le fichier'] = function()
  local list = { sp('WING_0', 2, 0, 9), sp('WING_1', 2, 0, 9), sp('WING_2', 2, 0, 9) }
  list[2].visible = false
  local text = '[WING_0]\nVALUE=8\n[WING_1]\nVALUE=2\n[WING_2]\nVALUE=2\n'
  local diff = require('src/datasource').compareSetup(list, U.parseIni(text))
  T.eq(diff.mismatched[1].name, 'WING_0')
  local space = Space.build({ spinners = list, setupIni = U.parseIni('[WING_2]\nTAB=AERO\n'),
    hiddenTabs = { AERO = true }, blocked = { WING_0 = true } })
  T.eq(#space.vars, 0)
  T.eq(#space.fixed, 3)
  local d = { setup = { spinners = list }, space = space }
  T.no(Space.verifyFile(d, text, {}), 'le modèle ne doit jamais adopter 2 au lieu de 8')
  local coherent = change(text, 'WING_0', 2)
  T.ok(Space.verifyFile(d, coherent, {}))
  for _, s in ipairs(list) do
    T.ok(space.locked[s.name])
    T.no(Space.verifyFile(d, change(coherent, s.name, 3), { [s.name] = 3 }))
  end
  local _, app = ready({ setupMismatch = 'FUEL' })
  T.ok(app.discovery.space.locked.FUEL)
  T.no(app.discovery.space.byKey.fuel)
end

tests['AX15 P1-07 modèle, grille, type fini, doublons et taille de texte contrôlés'] = function()
  local d = { car = { id = 'voiture' }, setup = { spinners = { sp('WING_0', 2, 0, 9) } } }
  local good = '\239\187\191[CAR]\r\nMODEL=voiture\r\n[WING_0] ; essai\r\nVALUE=2 ; note\r\n'
  T.no(Id.check(good, d))
  local out = assert(Space.render(good, { WING_0 = 5 }))
  T.contains(out, '5 ; note')
  T.eq(Id.values(out).WING_0, 5)
  for _, raw in ipairs({ 'abc', 'nan', '1e999', '12', '-1', '1.5', '2L', '', '0x2', '2,0', '2 3', '2\0x' }) do
    T.ok(Id.check('[WING_0]\nVALUE=' .. raw .. '\n', d), raw)
  end
  for _, extra in ipairs({ 'VALUE=2', '[wing_0]\nVALUE=2', '[WING_0]\nVALUE=2', '[CAR]\nMODEL=voiture',
    '[ABS]\nVALUE=nan', '[TYRES]\nVALUE=-1', '[FUEL]\nVALUE=1\n[FUEL]\nVALUE=2', string.rep('a', 4097) }) do
    T.ok(Id.check(good .. extra, d))
  end
  T.ok(Id.check(good:gsub('voiture', 'autre'), d))
  T.ok(Id.check('[CAR]\nMODEL=voiture\n[FUEL]\nVALUE=2\n', d))
  -- grille : depuis le minimum, ou depuis la valeur montée (28/12/2026, valeurs d'origine de mods hors grille)
  d.setup.spinners[1].step = 3
  T.no(Id.check(good, d), 'valeur montée')
  for value, ok in pairs({ [3] = true, [5] = true, [8] = true, [4] = false, [7] = false }) do
    T.eq(Id.check('[WING_0]\nVALUE=' .. value .. '\n', d) == nil, ok, 'cran ' .. value)
  end
  T.no(Id.parse('[GEAR_1]\nVALUE=2\n[INTERNAL_GEAR_2]\nVALUE=2'))
end

tests['AX16 P1-08 seuil du simulateur distinct de la consommation réelle et de la réserve'] = function()
  local space = Space.build({ spinners = { sp('FUEL', 115, 1, 120) } })
  local settings = { raceLaps = 2, raceMinutes = 0, fuelMarginPct = 5, drsTrafficPct = 0 }
  local args = { settings = settings, space = space, track = { length = 20000 } }
  local p = { args = args, setup = { fuel = 115 }, race = { fuelPerLapMeasured = 50 } }
  local _, info = Strategy.plan(p, 400)
  T.eq(info.fuelPerLap, 50)
  T.eq(info.simulatedFuelPerLap, 30)
  T.ok(info.fuelStart >= 115)
  T.eq(info.stintLaps, 1)
  T.eq(info.fuelSource, 'mesure')
  T.contains(info.fuelNote, 'hors du domaine')
  p.race = {}
  _, info = Strategy.plan(p, 400, 50)
  T.eq(info.fuelSource, 'modèle')
  T.near(info.margin, 0.05 + K.raceFuelMarginModel, 1e-9)
  T.ok(info.fuelStart >= 115)
  _, info = Strategy.plan(p, 400, 125)
  T.eq(info.fuelState, 'impossible')
  T.ok(Strategy.blocker({ race = info }))
  settings.ruleMaxStintMin = 1
  _, info = Strategy.plan(p, 400, 8)
  T.ok(Strategy.blocker({ race = info }))
end

tests['AX17 P1-09 rejet indépendant des drapeaux et du premier motif, chrono officiel distinct'] = function()
  local _, app = ready()
  local f = {}
  Memory.reset(f)
  for _, reason in ipairs({ Recorder.TRAFFIC_REASON, 'sortie de piste', 'incident' }) do
    for _, flag in ipairs({ 'transition', 'neutral', 'absChanged' }) do
      local lap = { valid = false, acValid = true, time = 60, family = 'autre', signature = 'tour', bucket = 'pluie',
        fuelStart = 25, fuelEnd = 23, reason = reason, [flag] = true }
      T.no(Recorder.raceLap(lap), flag)
      T.no(Memory.comparable(lap))
      app.fuelSample(lap)
      Memory.credit(f, lap, true, true)
      app.retouchCheck(lap)
      T.no(app.retouchPending)
    end
  end
  T.eq(app.fuelSampleMean('pluie'), nil)
  T.eq(f.acBest, 60)
  T.eq(Memory.best(f), nil)
  T.eq(Memory.pace(f), 0)
  local good = { time = 61, acValid = true, valid = true, bucket = 'pluie', fuelStart = 25, fuelEnd = 22 }
  app.fuelSample(good)
  T.eq(app.fuelSampleMean('pluie'), 3)
  Memory.credit(f, good, true, true)
  T.eq(f.acBest, 60, 'chrono AC conservé')
  T.eq(Memory.best(f), 61)
  T.eq(Memory.sessionTime(f, 'race'), 61)
end

tests['AX18 P2-01 neuf combinaisons de libellés, rapports internes et sections de setup'] = function()
  local D = require('src/datasource')
  local locale = { ['Premier rapport'] = 'GEAR_1', ['Pont final'] = 'FINAL_GEAR_RATIO', ['Gomme'] = 'TYRES' }
  for _, names in ipairs({ { 'GEAR_1', 'FINAL_GEAR_RATIO', 'TYRES' }, { 'INTERNAL_GEAR_2', 'FINAL_RATIO', 'COMPOUND' },
    { 'Premier rapport', 'Pont final', 'Gomme' } }) do
    local tabs = { sp(names[1], 3, 0, 9), sp(names[2], 2, 0, 9), sp(names[3], 0, 0, 2) }
    local rebuilt = assert(Space.sectionValues(tabs, locale, 0))
    T.eq(rebuilt.INTERNAL_GEAR_2, 3)
    T.eq(rebuilt.FINAL_RATIO, 2)
    T.eq(rebuilt.TYRES, 0)
    local canonical = {}
    for i, t in ipairs(tabs) do canonical[i] = sp(Id.key(t.name, locale), t.value, t.min, t.max) end
    for _, variants in ipairs({ { 'GEAR_1', 'FINAL_GEAR_RATIO', 'TYRES' }, { 'INTERNAL_GEAR_2', 'FINAL_RATIO', 'TYRES' },
      { 'INTERNAL_GEAR_2', 'INTERNAL_FINAL_RATIO', 'COMPOUND' } }) do
      local text = string.format('[%s]\nVALUE=3\n[%s]\nVALUE=2\n[%s]\nVALUE=0\n', unpack(variants))
      local file = U.parseIni(text)
      local r = Space.rebuildCheck(tabs, file, locale, 0)
      T.eq(r.matched, 3, text)
      T.eq(#r.fileOnly, 0)
      T.ok(D.compareSetup(canonical, file).consistent)
      local values = { GEAR_1 = 2, FINAL_GEAR_RATIO = 3, TYRES = 1 }
      local rendered = assert(Space.render(text, values))
      T.ok(Space.verifyFile({ setup = { spinners = canonical } }, rendered, values, 1))
    end
  end
end

tests['AX19 P2-02 même contrôle de validité sur la calibration active et en mémoire'] = function()
  local _, app = ready()
  local d = app.discovery
  local basis = { model = K.modelVersion, data = d.fingerprint, roadTemp = 20 }
  T.no(Conditions.calibrationReason(basis, d, 20))
  local function active()
    local c = { result = { usable = true, basis = basis }, state = 'done' }
    app.calibration, app.calibrations = c, { sec = c }
  end
  active()
  app.checkCalibrations(d, 20)
  T.ok(app.calibration)
  app.checkCalibrations(d, 45)
  T.no(app.calibration or next(app.calibrations))
  active()
  app.checkCalibrations({ fingerprint = 'autre' }, 20)
  T.no(app.calibration or next(app.calibrations))
  active()
  basis.model = K.modelVersion - 1
  app.checkCalibrations(d, 20)
  T.no(app.calibration or next(app.calibrations))
  T.ok(Conditions.calibrationReason(nil, d, 20))
end

tests['AX20 P2-03 humidité nulle, eau globale et mesure locale datée'] = function()
  local c = { rainWater = 0.5, rainWetness = 0, roadTemp = 20 }
  local ref = Conditions.snapshot({}, c, 'pluie', nil, 100)
  T.near(Conditions.depth(ref), 1.5, 1e-8)
  T.eq(Conditions.wetness(ref), 0)
  local lap = { valid = true, bucket = 'pluie', waterMm = 0.7, conditions = ref, observedAt = 90 }
  local fresh = Conditions.snapshot({}, c, 'pluie', lap, 100)
  T.eq(Conditions.depth(fresh), 0.7)
  T.no(Conditions.drift(fresh, c, 'pluie', 100))
  for _, now in ipairs({ 80, 91 + K.waterSampleMaxAge }) do
    T.ok(Conditions.drift(fresh, c, 'pluie', now))
    T.near(Conditions.depth(Conditions.snapshot({}, c, 'pluie', lap, now)), 1.5, 1e-8)
  end
  c.rainWetness = 0.5
  T.ok(Conditions.drift(fresh, c, 'pluie', 100))
  T.near(Conditions.depth(Conditions.snapshot({}, c, 'pluie', lap, 100)), 1.5, 1e-8)
  c.rainWetness, lap.transition = 0, true
  T.eq(Conditions.snapshot({}, c, 'pluie', lap, 100).waterMm, nil)
  T.eq(Conditions.depth(Conditions.snapshot({}, c, 'sec', lap, 100)), 0)
end

tests['AX21 P2-04 deux séances et deux états de piste ne cumulent pas les minimums'] = function()
  local _, app = ready()
  local f = { count = 4, sum = 240, raceCount = 4, raceSum = 240 }
  app.recorder.laps.family.test = f
  Recorder.newSession(app.recorder)
  T.eq(Memory.pace(f), 0)
  Memory.credit(f, { time = 65, valid = true, acValid = true }, true, true)
  T.eq(Memory.sessionTime(f, 'race'), 65)
  T.eq(f.raceSum, 240)
  T.eq(f.sessionCount, 1)
  local r = { active = true, phase = 'tours', kind = 'quali', history = {}, laps = 0 }
  app.refine = r
  app.settings.refineInstantFirst, app.settings.refineMinLaps, app.settings.refineMinMinutes = false, 2, 0
  local function lap(bucket)
    app.handleLap({ time = 60, valid = true, acValid = true, bucket = bucket, family = 'test', signature = 'test' })
  end
  lap('sec')
  lap('pluie')
  T.eq(r.minLaps, 1)
  T.no(app.refineMinReached(r))
  lap('pluie')
  T.ok(app.refineMinReached(r))
  Memory.resetMinimum(r, 'sec')
  T.no(app.refineMinReached(r))
  T.eq(r.minTime, 0)
end

tests['AX22 P2-05 noms évocateurs, essais et référence de pluie exclus de la base sèche'] = function()
  local h, app = ready()
  local text = app.currentSetupText()
  local words = require('src/config').fileWords
  h.written[folder(h) .. '/Perso_Qualif_v8.ini'] = text
  app.raceLaps = 6
  T.ok(app.raceBlocker(true))
  for _, word in pairs(words) do
    local trial = 'SetupLab_Qualif_v3_' .. word.trial
    for _, suffix in ipairs({ '.ini', '-2.ini' }) do
      T.ok(Files.isTrial(trial .. suffix, words))
      Fake.validated(h, app, trial .. suffix, text, 3)
      T.eq(#app.qualiFiles(), 0)
      T.ok(app.raceBlocker(true))
    end
  end
  Fake.validated(h, app, 'Pluie_v4.ini', text, 4, true)
  T.ok(app.raceBlocker(true))
  Fake.validated(h, app, 'Personnel_v5.ini', text, 5)
  T.no(app.raceBlocker(true))
  h.written[folder(h) .. '/Personnel_v5.ini'] = text .. '\n; modifié'
  T.ok(app.raceBlocker(true), 'relecture avant lancement malgré le cache')
end

tests['AX23 P2-06 arrêt partiel, limite, roue absente, composé verrouillé et non application silencieuse'] = function()
  local h = ready()
  local get = h.ac.getPitstopSpinners
  h.pitstop.FUEL = 32
  h.pitMax = { PRESSURE_LF = 30 }
  h.ac.getPitstopSpinners = function()
    local list = get()
    list[2].readOnly = true
    table.remove(list, 4)
    return list
  end
  local target = { PRESSURE_LF = 36, PRESSURE_RF = 28, PRESSURE_LR = 27, PRESSURE_RR = 26, TYRES = 0, FUEL = 1 }
  local result = assert(Exporter.applyPitStrategy(h, target))
  T.no(result.ok)
  local by = {}
  for _, entry in ipairs(result.entries) do by[entry.key] = entry end
  T.eq(#result.entries, 5)
  T.eq(h.pitstop.FUEL, 32)
  T.eq(by.PRESSURE_LF.read, 30)
  T.ok(by.PRESSURE_LF.clamped)
  T.no(by.PRESSURE_LF.checked)
  T.ok(by.PRESSURE_RF.missing and by.TYRES.locked)
  T.ok(by.PRESSURE_LR.checked and by.PRESSURE_RR.checked)
  h.ac.getPitstopSpinners = get
  h.ac.setPitstopSpinnerValue = function() return true end
  result = assert(Exporter.applyPitStrategy(h, { TYRES = 0 }))
  T.no(result.ok)
  T.no(result.entries[1].checked)
  T.eq(h.pitstop.FUEL, 32)
end

tests['AX24 P2-07 moyenne de pression avec zéro, une ou deux roues fixes'] = function()
  local O = require('src/optimizer')
  for n = 0, 2 do
    local list = { sp('PRESSURE_LF', 22, 16, 40), sp('PRESSURE_RF', 30, 16, 40) }
    list[1].readOnly, list[2].readOnly = n == 2, n >= 1
    local space = Space.build({ spinners = list })
    local current = Space.apply(space, {}, {})
    T.eq(current.pressureF, 26)
    local deltas = { pressureF = 2 }
    T.eq(Space.apply(space, {}, deltas).pressureF, 28 - n)
    local split = assert(O.pressureSplit(space, deltas))[1]
    T.eq(split.mean, 28 - n)
    local values, errors = Space.values(space, deltas)
    T.eq(#errors, 0)
    T.eq(values.PRESSURE_LF, n < 2 and 24 or nil)
    T.eq(values.PRESSURE_RF, n == 0 and 32 or nil)
  end
end

tests['AX25 P2-08 P3-01 la course seule affiche sa calibration et la dérive ERS'] = function()
  local app = { race = { state = 'done', result = { calibrated = true } } }
  T.eq(Ui.modelState(app), 'calibré')
  local current = { socStart = 3796.909, summary = { socEnd = 3928.878, converged = false, lapsReplayed = 6 } }
  local proposed = { socStart = 1000, summary = { socEnd = 1000, converged = true, lapsReplayed = 1 } }
  local report = require('src/optimizer').ersReport(current, proposed)
  T.near(report.current.drift, 131.969, 1e-6)
  T.eq(report.current.lapsReplayed, 6)
  T.ok(report.uncertain)
  app.race.result.ers = report
  T.eq(Ui.modelState(app), 'ERS incertain')
  app.race.expired = 'périmé'
  T.eq(Ui.modelState(app), 'non calibré')
end

tests['AX26 P2-09 seule la convention de volet WHK documentée désactive tous les gains'] = function()
  local C = require('src/car_model')
  local car = { id = 'whk_dtm_2026', ini = { ['drs.ini'] = U.parseIni('[WING_4]\nEFFECT=-4\n') } }
  local wing = { index = 4, angle = 4, clGain = 1, cdGain = 1, cl = {}, cd = {}, name = 'DRS' }
  local drs = C.readDrs(car, { wing })
  T.ok(drs.scripted and drs.usable)
  T.eq(drs.rawEffect, -4)
  T.eq(drs.effect, 1)
  wing.angle = 3
  T.no(C.readDrs(car, { wing }).usable)
  car.id, wing.angle = 'autre', 4
  T.no(C.readDrs(car, { wing }).usable)
  car.ini['drs.ini'] = U.parseIni('[WING_4]\nEFFECT=0.5\n')
  T.eq(C.readDrs(car, { wing }).effect, 0.5)
end

tests['AX27 P2-10 stockage plus récent préservé et choix limité à la séance'] = function()
  local data = 'setuplab-store 99|settings#refineMinLaps=10'
  for _, skin in ipairs({ false, true }) do
    local h, app = ready({ stored = { [Store.KEY] = data }, skin = skin, session = 3 })
    app.handleIntents({ raceLaps = 42 })
    T.eq(app.raceLaps, 42)
    T.eq(h.stored[Store.KEY], data)
    T.contains(app.ui.message, 'pour cette séance')
    T.contains(app.ui.message, 'Mémoire indisponible')
    T.eq(app.store.status, 'incompatible')
    T.no(app.raceLapsStored())
    h.width, h.tab, h.hover, app.ui.tab, app.settings.language = 1800, 'Course', true, 'Course', 'fr'
    local drawn = {}
    for _, key in ipairs({ 'text', 'textColored', 'textWrapped' }) do
      local raw = h.ui[key]
      h.ui[key] = function(text, ...)
        drawn[#drawn + 1] = tostring(text)
        return raw(text, ...)
      end
    end
    app.ui.message = nil
    script.SETUPLAB__MAIN(1 / 60)
    T.eq(app.perf.errors, 0)
    local text = table.concat(drawn, '|')
    T.contains(text, 'pour cette séance.')
    T.no(text:find('gardé pour ce circuit', 1, true))
    T.no(text:find('gardé pour cette voiture sur ce circuit', 1, true))
    T.eq(h.stored[Store.KEY], data)
  end
end

tests['AX28 P2-10 stockage tronqué malgré succès, refus explicite et nouvelle tentative vérifiée'] = function()
  local h, app = ready()
  local original = app.store.value
  for _, variant in ipairs({ 'tronqué', 'refus', 'exception' }) do
    local bytes = original:get()
    app.store.value = { set = function(_, text)
      if variant == 'exception' then error('stockage indisponible') end
      bytes = text:sub(1, -3)
      return variant ~= 'refus'
    end, get = function() return bytes end }
    app.handleIntents({ raceLaps = 42 })
    T.ok(app.store.dirty and app.store.failed)
    T.contains(app.ui.message, 'pour cette séance')
    T.contains(Store.notice(app.store), 'Échec')
    T.no(app.ui.message:find('gardés pour ce circuit', 1, true))
    T.eq(app.store.entries[app.storeKey('rlaps', app.discovery)].laps, 42)
    T.no(app.raceLapsStored())
    if variant == 'exception' then app.ui.message = 'suite' end
    app.store.value = original
    T.ok(app.storeFlush(true))
    T.no(Store.notice(app.store))
    T.ok(app.raceLapsStored())
    if variant == 'exception' then T.eq(app.ui.message, 'suite') else T.contains(app.ui.message, 'gardés pour ce circuit') end
    T.eq(Store.parse(h.stored[Store.KEY])[app.storeKey('rlaps', app.discovery)].laps, 42)
    app.handleIntents({ raceLaps = 12 })
    T.contains(app.ui.message, 'gardés pour ce circuit')
    T.ok(app.raceLapsStored())
  end
end

tests['AX29 P2-11 les drapeaux changent avant le relevé suivant, aucun effet sur disque ou dans la voiture'] = function()
  local h, app, _, e = version()
  local source = app.currentSetupText()
  local writes, stored = h.writeCalls, h.stored[Store.KEY]
  h.sim.isReplayActive, h.sim.isReplayOnlyMode = nil, nil
  T.ok(Exporter.replayBlocker(h))
  app.handleIntents({ saveCopy = true, qualiSave = true, raceLaps = 7 })
  judge(app, e, 'essayer')
  T.no(Exporter.writeNew(h, 'test', source).ok)
  T.no(Exporter.applyPitStrategy(h, { TYRES = 1 }))
  T.no(app.storeFlush(true))
  T.eq(h.stored[Store.KEY], stored)
  T.eq(h.writeCalls, writes)
  T.eq(#h.loadCalls, 0)
  T.eq(h.pitCalls, 0)
  T.eq(#h.recycled, 0)
  T.eq(app.currentSetupText(), source)
end

tests['AX30 P3-02 fragments traduits, signes et données numériques conservés'] = function()
  local L = require('src/i18n')
  for _, lang in ipairs({ 'en', 'es', 'it', 'de' }) do
    local text = L.to(lang, '150 points, pas 3.0 m ; largeurs manquantes : 17')
    for _, n in ipairs({ '150', '3.0', '17' }) do T.contains(text, n, lang) end
    T.no(text:find('largeurs manquantes', 1, true), text)
    local ers = L.to(lang, 'ERS instable après 6 tours. Écart de charge de +131.969 kJ. Gain incertain.')
    T.contains(ers, '+131.969', lang)
    T.no(ers:find('Écart de charge', 1, true), ers)
    local race = L.to(lang, 'Course : 42 tours pour cette séance.')
    T.contains(race, '42', lang)
    T.no(race:find('cette séance', 1, true), race)
    local aid = L.to(lang, 'Chargement non confirmé. aide non confirmée (ABS) (avant.ini).')
    T.contains(aid, 'avant.ini')
    T.contains(aid, 'ABS')
    T.no(aid:find('confirmé', 1, true), aid)
  end
end

tests['AX31 P3-04 réutilisation de la géométrie, indépendance des segments et nouvelle ligne IA'] = function()
  local _, app = ready()
  local M, d = require('src/track_model'), app.discovery
  local original, raw = d.trackModel, {}
  for k, v in pairs(d.track) do raw[k] = v end
  raw.x = {}
  for i = 1, raw.n do raw.x[i] = d.track.x[i] end
  local copy = assert(M.build(raw, d.trackFiles, original.dsRequested, nil, d))
  T.ok(copy ~= original and copy.kappa == original.kappa)
  T.ok(copy.segments[1] ~= original.segments[1])
  copy.segments[1].vApex = -1
  T.no(original.segments[1].vApex == -1)
  raw.x[15] = raw.x[15] + 0.3
  local changed = assert(M.build(raw, d.trackFiles, original.dsRequested, nil, d))
  T.no(changed.kappa == original.kappa)
  raw.x[15] = d.track.x[15]
  local other = assert(M.build(raw, { fullId = 'autre' }, original.dsRequested, nil, d))
  T.no(other.kappa == original.kappa)
end

tests['AX32 P3-05 sortie de contexte pendant la vérification partielle, aucun fichier publié'] = function()
  local h, app, _, e = version()
  local before = h.writeCalls
  toggle(app, e, optional(e), false)
  judge(app, e, 'valider')
  T.ok(e.preview.intent)
  h.ac.getTrackFullID = function() return 'monza/autre' end
  app.nextContextAt = 0
  local old = app.contextKey
  wait(h, function() return old ~= app.contextKey end, 300)
  T.eq(h.writeCalls, before)
  T.eq(#h.loadCalls, 0)
  T.eq(#app.fileOps, 0)
  T.eq(app.perf.errors, 0)
end

tests['AX33 P2-02 modèle révisé et ABS désactivé distinct de l’état inconnu'] = function()
  local B = require('src/baseline')
  T.eq(B.conditions({}, false).absActive, false)
  T.eq(B.conditions({}, true).absActive, true)
  T.eq(B.conditions({}, nil).absActive, nil)
  T.eq(K.modelVersion, 6)
end

tests['AX34 P3-04 les deux tableaux actualisent les mêmes crans après la mesure'] = function()
  local space = Space.build({ spinners = { sp('SPRING_RATE_LF', 3, 0, 9) } })
  local initial = Space.summary(space)
  T.eq(initial, Space.summary(space))
  T.eq(initial.optimized, 0)
  Space.release(space, 'spring', Space.REDUCED, 'mesure')
  local after = Space.summary(space)
  T.no(after == initial)
  T.eq(after.optimized, 1)
  T.eq(after.kept + after.later, 0)
end

tests['AX35 P1-02 distance modifiée pendant la validation CSP, arrêt et essai suspendus'] = function()
  local h, app = ready()
  h.car.fuelPerLap = 2.2
  Fake.raceReady(h, app, 6)
  app.handleIntents({ refineStart = 'race' })
  local r = assert(app.refine)
  wait(h, function() return r.version >= 1 and r.phase == 'tours' end)
  local e = assert(app.race.decision)
  judge(app, e, 'essayer')
  T.ok(app.loadCheck)
  h.ac.getCarSetupState = function() return 'validating' end
  app.handleIntents({})
  T.ok(app.loadCheck)
  local path = app.loadCheck.path
  app.handleIntents({ raceLaps = 42 })
  T.no(app.loadCheck)
  T.no(app.loadTest.ok)
  T.contains(app.loadTest.reason, 'Distance')
  T.no(app.loaded.race)
  T.no(r.driven)
  T.eq(h.pitCalls, 0)
  T.eq(e.status, 'périmée')
  T.ok(h.written[path])
end

tests['AX36 P1-04 fichier modifié pendant la confirmation, pas de retrait ou d’annonce de succès'] = function()
  local h, app, _, e = version()
  judge(app, e, 'essayer')
  local path = assert(app.loadCheck).path
  h.written[path] = h.written[path] .. ';modifié'
  drain(h, app)
  T.no(app.loadTest.ok)
  T.no(app.loaded.quali)
  T.eq(#h.recycled, 0)
  T.contains(h.written[path], ';modifié')
end

tests['AX37 P0-02 racine des dossiers modifiée avec les mêmes identifiants'] = function()
  local h, app = ready()
  local text = assert(app.currentSetupText())
  local host = { ac = h.ac, io = h.io, requireSession = true, setupContext = app.contextKey }
  local path = assert(Exporter.targetFolder(host))
  local get = h.ac.getFolder
  h.ac.getFolder = function(id)
    if id == h.ac.FolderID.UserSetups then return 'D:/autres' end
    return get(id)
  end
  local twin = folder(h) .. '/V1.ini'
  h.written[twin] = text
  T.no(Exporter.targetFolder(host))
  T.no(Exporter.recycleOwn(host, 'V1.ini', U.hashString(text), text).ok)
  T.eq(h.written[twin], text)
  T.eq(#h.recycled, 0)
  h.ac.getFolder = get
  T.eq(Exporter.targetFolder(host), path)
end

tests['AX38 P1-03 aucune référence figée sur un fichier remplacé hors de SetupLab'] = function()
  local h, app, r, e = version()
  judge(app, e, 'valider')
  drain(h, app)
  local m = assert(app.memory[e.group .. '|' .. e.bucket])
  h.written[m.path] = m.text .. ';modifié'
  app.handleIntents({ refineChoice = { version = e.version, lock = true } })
  T.no(m.locked)
  T.eq(r.choice, e.version)
  T.contains(app.ui.message, 'Fichier modifié')
  app.handleIntents({ memoryLock = { key = e.group .. '|' .. e.bucket, locked = true } })
  T.no(m.locked)
end

tests['AX39 P0-01 la Corbeille doit aussi confirmer la disparition du fichier'] = function()
  local h, app = ready()
  local copy = asBackup(h, app, app.currentSetupText(), 1)
  h.io.recycle = function() return true end
  T.no(Exporter.recycleOwn(h, copy.name, copy.hash, copy.text).ok)
  T.eq(h.written[copy.path], copy.text)
end

tests['AX40 P2-11 enregistrement refusé sans fuite de choix vers la prochaine séance'] = function()
  local h, app, _, e = version()
  local laps, old = app.raceLaps, h.stored[Store.KEY]
  h.sim.isReplayActive, h.sim.isReplayOnlyMode = nil, nil
  app.handleIntents({ raceLaps = 42 })
  T.eq(app.raceLaps, laps)
  app.handleIntents({ qualiSave = true })
  T.eq(h.clipboard, nil)
  T.eq(h.stored[Store.KEY], old)
  T.eq(h.writeCalls, 0)
  h.sim.isReplayActive, h.sim.isReplayOnlyMode = false, false
  h.opts.saveFails = true
  app.handleIntents({ qualiSave = true })
  T.no(app.quali.saveStatus.ok)
  T.no(app.saved.quali)
  T.eq(h.clipboard, e.text, 'repli manuel encore disponible hors replay')
end

tests['AX41 P2-11 ni préférence de fenêtre ni état partagé quand le replay devient illisible'] = function()
  local h, app = ready()
  local stores = 0
  h.ac.store = function() stores = stores + 1 end
  local overlay, calls = Ui.overlay, 0
  local locked = app.settings.overlayLocked
  Ui.overlay = function(_, _, intents)
    calls = calls + 1
    intents.overlayPref = { key = 'overlayLocked', value = not locked }
  end
  h.sim.isReplayActive, h.sim.isReplayOnlyMode = nil, false
  app.companionStateAt, app.lastLoadKind = 0, 'race'
  app.companion.published, app.companion.publishedText = nil, nil
  app.companionTick(h.sim)
  script.SETUPLAB__OVERLAY(1 / 60)
  Ui.overlay = overlay
  T.eq(calls, 0)
  T.eq(stores, 0)
  T.eq(app.settings.overlayLocked, locked)
  h.sim.isReplayActive = false
  app.companionStateAt = 0
  app.companionTick(h.sim)
  T.eq(stores, 1)
  T.eq(app.perf.errors, 0)
end

tests['AX42 P3-04 journal partagé actualisé après changement de langue et rotation'] = function()
  local L = require('src/i18n')
  local old = L.lang
  L.set('fr')
  local app = { ui = {}, log = U.logNew(2, 0, 100) }
  U.logAdd(app.log, 1, 'INFO', 'a', 'Carburant')
  local before = Ui.debugEntries(app)
  T.eq(before, Ui.debugEntries(app))
  L.set('en')
  local after = Ui.debugEntries(app)
  L.set(old)
  T.ok(before ~= after)
  T.eq(after[1].message, 'Fuel')
  U.logAdd(app.log, 2, 'INFO', 'b', '2')
  U.logAdd(app.log, 3, 'INFO', 'c', '3')
  local rows = Ui.debugEntries(app)
  T.eq(#rows, 2)
  T.eq(rows[1].code, 'b')
  T.eq(rows[2].code, 'c')
end

tests['AX43 P1-01 course avec carburant seul et gain nul, jusqu’à la voiture et à la référence'] = function()
  local h, app = ready({ beforeDiscovery = function(host)
    spinner(host, 'FUEL').value = 30
    host.car.fuel, host.car.fuelPerLap = 30, 11
  end })
  local initial = Id.values(app.currentSetupText())
  for _, var in ipairs(app.discovery.space.vars) do
    if var.key ~= 'fuel' then
      for _, m in ipairs(var.members) do app.pins.race[m.name] = { value = m.current, refused = true } end
    end
  end
  Fake.raceReady(h, app, 6)
  app.handleIntents({ refineStart = 'race' })
  local r = assert(app.refine)
  wait(h, function() return app.race and app.race.state == 'done' and r.phase == 'tours' end)
  local e = assert(app.race.decision, app.ui.message)
  T.eq(#e.changeList, 0)
  T.eq(Refine.count(e), 1)
  T.near(e.gain, 0, 1e-7)
  T.ok(e.fuelRequired)
  local needed = app.race.result.race.fuelStart
  T.ok(needed >= 66 and needed > initial.FUEL)
  toggle(app, e, '*', false)
  T.eq(Refine.count(e), 1)
  judge(app, e, 'valider')
  drain(h, app)
  T.eq(e.status, 'validée', app.ui.message)
  T.ok(app.loadTest.ok, app.ui.message)
  local ref = assert(app.memory['course|sec'])
  T.eq(h.written[ref.path], e.text)
  T.eq(Id.values(e.text).FUEL, needed)
  T.eq(spinner(h, 'FUEL').value, needed)
  -- La qualification déjà vérifiée est la copie de sécurité. Elle doit rester relisible à 30 L.
  local saved = assert(app.memory['qualif|sec'])
  T.eq(h.written[saved.path], saved.text)
  T.eq(Id.values(saved.text).FUEL, 30)
  T.ok(Id.equal(initial, Id.values(saved.text)))
  T.eq(#app.backups, 0)
  initial.FUEL = needed
  T.ok(Id.equal(initial, Id.values(app.currentSetupText())))
end

tests['AX44 P1-05 course, refus de la baisse de carburant, masses de simulation et fichier concordants'] = function()
  local h, app = ready()
  h.car.fuelPerLap = 2.2
  Fake.raceReady(h, app, 6)
  app.handleIntents({ refineStart = 'race' })
  local r = assert(app.refine)
  wait(h, function() return r.version >= 1 and r.phase == 'tours' end)
  local e = assert(app.race.decision)
  local fuel = spinner(h, 'FUEL').value
  T.ok(e.deltas.fuel < 0 and not e.fuelRequired)
  T.ok(Refine.count(e) > 1)
  toggle(app, e, 'fuel', false)
  wait(h, function() return e.preview.result or e.preview.failed end)
  local view = assert(Ui.resultFor(app.race), e.selectionNote)
  T.ok(view.partial)
  T.eq(view.deltas.fuel, nil)
  T.eq(view.race.fuelStart, fuel)
  T.eq(view.stintCurrent.fuelStart, fuel)
  T.eq(view.stintProposed.fuelStart, fuel)
  T.near(view.stintProposed.fuelEnd, fuel - 6 * 2.2, 1e-7)
  app.handleIntents({ raceSave = true })
  T.ok(app.race.saveStatus.ok, app.ui.message)
  T.eq(Id.values(h.written[app.saved.race.path]).FUEL, fuel)
end

tests['AX45 P1-08 consommation réelle au départ et à la fin du relais, même au-delà du domaine'] = function()
  local h, app = ready({ beforeDiscovery = function(host)
    spinner(host, 'FUEL').value = 115
    host.car.fuel, host.car.fuelPerLap = 115, 50
  end })
  Fake.raceReady(h, app, 2)
  app.handleIntents({ raceStart = true })
  wait(h, function() return app.race.state ~= 'running' end)
  local view = assert(Ui.resultFor(app.race), app.race.error)
  T.eq(view.race.stintLaps, 1)
  T.eq(view.race.simulatedFuelPerLap, 30)
  T.ok(view.race.fuelStart >= 115)
  T.eq(view.stintCurrent.fuelEnd, view.race.fuelStart - 50)
  T.eq(view.stintProposed.fuelEnd, view.race.fuelStart - 50)
end

tests['AX46 P0-01 fichier temporaire partiel préservé et nouvelle tentative sous un nom distinct'] = function()
  local h, app = ready()
  local text = app.currentSetupText()
  local save = h.io.save
  local stage
  h.io.save = function(path, data, ensure)
    stage = path
    return save(path, data:sub(1, #data - 1), ensure)
  end
  local first = Exporter.writeNew(h, 'Copie', text)
  T.no(first.ok)
  T.eq(first.temporary, stage)
  T.eq(h.written[stage], text:sub(1, #text - 1))
  T.no(h.written[first.path])
  h.io.save = save
  local second = Exporter.writeNew(h, 'Copie', text)
  T.ok(second.ok, second.reason)
  T.eq(h.written[second.path], text)
  T.eq(h.written[stage], text:sub(1, #text - 1))
  T.eq(#h.recycled, 0)
end

tests['AX47 P0-01 sans déplacement, seule la publication sans remplacement est admise'] = function()
  local h, app = ready()
  local text = app.currentSetupText()
  local other = folder(h) .. '/Copie.ini'
  h.io.move, h.io.copyFile = nil, nil
  T.no(Exporter.writeNew(h, 'Copie', text).ok)
  T.eq(h.writeCalls, 0)
  h.io.copyFile = function(source, target, exclusive)
    assert(exclusive)
    h.written[other] = 'enregistrement extérieur'
    if h.written[target] then return false end
    h.written[target] = h.written[source]
    return true
  end
  local r = Exporter.writeNew(h, 'Copie', text)
  T.ok(r.ok, r.reason)
  T.eq(h.written[other], 'enregistrement extérieur')
  T.eq(r.name, 'Copie-2.ini')
  T.eq(h.written[r.path], text)
end

tests['AX48 P0-01 nouvelle lecture après le rafraîchissement du menu et preuve complète au rangement'] = function()
  local h, app = ready()
  local text, path = app.currentSetupText(), folder(h) .. '/Copie.ini'
  h.ac.refreshSetups = function() h.written[path] = 'modification' end
  local r = Exporter.writeNew(h, 'Copie', text)
  T.no(r.ok)
  T.eq(h.written[path], 'modification')
  local copy = asBackup(h, app, text, 1)
  T.no(Exporter.recycleOwn(h, copy.name, copy.hash).ok)
  T.no(Exporter.renameOwn(h, copy.name, copy.hash, 'nouveau', 'autre').ok)
  h.written[path] = text
  local read, n = h.io.load, 0
  h.io.load = function(p)
    if p == copy.path then
      n = n + 1
      if n == 2 then h.written[path] = 'autre' end
    end
    return read(p)
  end
  T.no(Exporter.recycleOwn(h, copy.name, copy.hash, text, 'Copie.ini').ok)
  T.eq(h.written[copy.path], text)
  T.eq(h.written[path], 'autre')
  T.eq(#h.recycled, 0)
end

tests['AX49 P0-02 refus de noms ambigus à la relecture du stockage et dans le dossier'] = function()
  local h, app = ready()
  for _, name in ipairs({ 'nul.ini', 'Aux.v1.ini', 'prn.ini', 'LPT1.ini', 'a:flux.ini', 'x.ini.ini/jeu.ini', 'v1.tmp' }) do
    T.no(U.isSetupFile(name), name)
    T.no(Exporter.ownFile(h, name, 5))
  end
  T.ok(U.isSetupFile('SetupLab_v1_1-34.567.ini'))
  T.no(Exporter.writeNew(h, 'nul', app.currentSetupText()).ok)
  T.eq(h.writeCalls, 0)
end

tests['AX50 P3-02 chaque format utilisé passe réellement dans les cinq langues'] = function()
  local L = require('src/i18n')
  local old, cases = L.lang, { PY.formatCases() }
  T.ok(#cases >= 71, 'vérifier les appels à L.f et leurs variantes')
  for _, lang in ipairs({ 'fr', 'en', 'es', 'it', 'de' }) do
    L.set(lang)
    local dict = lang ~= 'fr' and require('src/lang_' .. lang) or nil
    for _, fmt in ipairs(cases) do
      if dict then T.ok(dict[fmt], lang .. ' : ' .. fmt) end
      local args = {}
      for _ in fmt:gmatch('%%s') do args[#args + 1] = 'SL<' .. (#args + 1) .. '>' end
      local rendered = L.f(fmt, unpack(args))
      for _, value in ipairs(args) do T.contains(rendered, value, lang .. ' : ' .. fmt) end
    end
  end
  L.set(old)
  PY.note('AX50', #cases .. ' formats × 5 langues')
end

tests['AX51 P0-02 une sauvegarde manuelle ne vaut pas validation dans un autre dossier'] = function()
  local h, app, r, e = version()
  app.handleIntents({ qualiSave = true })
  T.ok(app.quali.saveStatus.ok, app.ui.message)
  T.eq(h.written[e.path], e.text)
  local get = h.ac.getFolder
  h.ac.getFolder = function(id)
    if id == h.ac.FolderID.UserSetups then return 'D:/autres' end
    return get(id)
  end
  local n = h.writeCalls
  judge(app, e, 'valider')
  T.no(e.status, app.ui.message)
  T.no(r.choice)
  T.no(app.memory[e.group .. '|' .. e.bucket])
  T.eq(#h.loadCalls, 0)
  T.eq(h.writeCalls, n)
  T.eq(h.written[e.path], e.text)
end

tests['AX52 P1-04 reprendre une référence exige son fichier même si le setup est déjà monté'] = function()
  local h, app = ready({ session = K.sessionTypeQuali })
  Fake.raceReady(h, app, 6)
  local m = assert(app.memory['qualif|sec'])
  T.ok(Loader.ready(h, app.currentSetupText(), m.text))
  h.written[m.path] = m.text .. ';édition externe'
  app.handleIntents({ start = { kind = 'quali', mode = 'reference' } })
  T.no(app.start.quali, app.ui.message)
  T.no(app.refine)
  T.contains(app.ui.message, 'Fichier modifié')
  T.eq(#h.loadCalls, 0)
end

tests['AX53 P2-05 reprise de l’essai course vérifié et rangé, sans faire d’un homonyme une nouvelle preuve'] = function()
  local h, app = ready()
  h.car.fuelPerLap = 2.2
  Fake.raceReady(h, app, 6)
  app.handleIntents({ refineStart = 'race' })
  local r = assert(app.refine)
  wait(h, function() return r.version >= 1 and r.phase == 'tours' end)
  local e = assert(app.race.decision)
  judge(app, e, 'essayer')
  drain(h, app)
  local trial = assert(e.trial)
  T.ok(app.loadTest.ok, app.ui.message)
  T.eq(r.driven, e.version)
  T.no(h.written[trial.path])
  T.ok(app.raceStarted(true), 'essai courant toujours monté')
  T.no(app.raceBlocker(true))
  h.written[trial.path] = trial.text .. ';autre fichier'
  T.no(app.raceStarted(true), 'homonyme')
  h.written[trial.path] = nil
  spinner(h, 'FUEL').value = 45
  T.no(app.raceStarted(true), 'setup retouché')
  T.eq(app.perf.errors, 0)
end

tests['AX54 P1-04 essai non chargé et modifié sur disque, nouvelle demande avec fichier préservé'] = function()
  local h, app, _, e = version()
  h.car.isInPit, h.car.isInPitlane, h.car.speedMs = false, false, 40
  judge(app, e, 'essayer')
  local trial = assert(e.trial, app.ui.message)
  T.eq(#h.loadCalls, 0)
  local other = trial.text .. ';modifié'
  h.written[trial.path] = other
  h.car.isInPit, h.car.isInPitlane, h.car.speedMs = true, true, 0
  judge(app, e, 'essayer')
  T.ok(e.trial.path ~= trial.path, app.ui.message)
  drain(h, app)
  T.eq(h.written[trial.path], other)
  T.ok(app.loadTest.ok, app.ui.message)
  T.eq(#h.loadCalls, 1)
end

tests['AX55 P0-01 un essai en attente de rangement ne peut remplacer la copie de sécurité'] = function()
  local h, app, r, e = version()
  local initial = app.currentSetupText()
  judge(app, e, 'essayer')
  T.ok(app.loadCheck, app.ui.message)
  app.loadTick()
  local trial = assert(e.trial)
  T.eq(r.driven, e.version, app.ui.message)
  T.ok(#app.fileOps > 0)
  local live = app.currentSetupText()
  T.eq(h.written[trial.path], live)
  T.no(initial == live)
  judge(app, e, 'écarter')
  T.ok(app.loadCheck, app.ui.message)
  drain(h, app)
  T.eq(app.currentSetupText(), initial)
  T.no(h.written[trial.path])
  for _, copy in ipairs(app.backups) do if h.written[copy.path] == live then return end end
  error('le setup remplacé doit rester récupérable après le rangement de l’essai')
end

tests['AX56 P2-05 refuser une qualification retire sa validation même si le fichier reste'] = function()
  for _, manual in ipairs({ false, true }) do
    local h, app, _, e = version({ session = K.sessionTypeQuali })
    if manual then app.handleIntents({ qualiSave = true }) end
    h.ac.getPatchVersion = function() return '0.2.11' end
    judge(app, e, 'valider')
    drain(h, app)
    local path, text = e.path, e.text
    T.eq(#app.qualiFiles(), 1)
    T.ok(app.qualiInCar(true))
    judge(app, e, 'écarter')
    T.eq(e.status, 'écartée')
    T.eq(#app.qualiFiles(), 0, 'plus de version validée')
    app.qualiScan = nil
    app.refreshMemory()
    T.eq(#app.qualiFiles(), 0, 'la relecture du registre ne rétablit pas un refus')
    drain(h, app)
    T.eq(h.written[path], text)
    T.eq(#h.recycled, 0)
  end
end

tests['AX57 P0-02 une reprise avec déverrouillage exige la racine d’origine'] = function()
  local h, app = ready({ session = K.sessionTypeQuali })
  Fake.raceReady(h, app, 6)
  local original = assert(app.memory['qualif|sec'])
  app.handleIntents({ memoryLock = { key = 'qualif|sec', locked = true } })
  T.ok(original.locked, app.ui.message)
  h.written[original.path] = change(original.text, 'FUEL', 59)
  app.memoryFiles = {}
  app.refreshMemory()
  local m = assert(app.memory['qualif|sec'])
  T.ok(m.modified)
  local get = h.ac.getFolder
  h.ac.getFolder = function(id)
    if id == h.ac.FolderID.UserSetups then return 'D:/autres' end
    return get(id)
  end
  app.handleIntents({ start = { kind = 'quali', mode = 'reference', adopt = true },
    memoryLock = { key = 'qualif|sec', locked = false } })
  T.ok(m.locked, app.ui.message)
  T.eq(m.hash, original.hash)
  T.no(app.start.quali)
  T.eq(#h.loadCalls, 0)
end

tests['AX58 P1-03 renommage avec meilleur tour pendant l’affinage de l’autre catégorie'] = function()
  local h, app, r, e = version({ session = K.sessionTypeQuali })
  judge(app, e, 'valider')
  drain(h, app)
  local previous = e.file
  T.ok(previous)
  r.active, app.refine = false, { active = false, kind = 'race', history = {} }
  app.refines.race = app.refine
  app.queueFileOp({ op = 'nom', name = previous, hash = e.hash, time = 72.3, expected = e.text })
  app.perf.skipNext = false
  app.fileOpsTick()
  local m = assert(app.memory['qualif|sec'])
  T.no(m.file == previous, app.filesNote)
  T.eq(e.file, m.file, 'la version en pause conserve le même emplacement que la référence')
  T.eq(e.path, m.path)
  T.eq(h.written[e.path], e.text)
end

tests['AX59 P0-02 deux mods ou deux tracés à ponctuation proche gardent leurs propres mémoires'] = function()
  local examples = { "auto'22", 'auto_22', 'auto;22', 'auto%2722', 'auto~2722', "a" .. ("'"):rep(127) }
  local s, used = { entries = {} }, {}
  for i, car in ipairs(examples) do
    for j, layout in ipairs(examples) do
      local key = assert(Store.entryKey('rlaps', car, 'monza', layout))
      T.no(used[key], key)
      T.no(key:find("['\";#|=]"))
      used[key] = i * 10 + j
      T.ok(Store.put(s, key, { laps = used[key] }))
    end
  end
  local parsed, why = Store.parse(Store.serialize(s.entries))
  T.no(why)
  for key, laps in pairs(used) do T.eq(parsed[key].laps, laps, key) end
  T.eq(Store.entryKey('mem', 'auto_22', 'piste'), 'mem:auto_22:piste')
  T.no(Store.entryKey('mem', 'auto?2722', 'piste'))
  T.no(Store.entryKey('mem', 'car', nil, 'layout'))
  T.no(Store.put(s, "rlaps:auto'22:piste", { laps = 4 }))
  local read = Store.parse("setuplab-store 1|rlaps:auto'22:piste#laps=5|rlaps:auto?00:piste#laps=6")
  T.no(next(read))
end

local function storageCase(start)
  local disk = { text = start, writes = 0 }
  function disk:get() return self.text end
  function disk:set(text)
    self.writes = self.writes + 1
    self.text = self.filter and self.filter(text, self.writes) or text
    return true
  end
  local s = Store.open({ ac = { storage = function() return disk end } })
  T.ok(Store.put(s, 'settings', { refineMinLaps = 5 }))
  return s, disk
end

tests['AX60 P2-10 aucune écriture si le stockage change depuis son ouverture ou devient illisible'] = function()
  local original = 'setuplab-store 1|settings#refineMinLaps=2'
  for _, changed in ipairs({ 'setuplab-store 99|futur#x=1', 'setuplab-store 1|settings#refineMinLaps=9', false }) do
    local s, disk = storageCase(original)
    disk.text = changed
    T.no(Store.flush(s, true))
    T.eq(disk.writes, 0)
    T.eq(disk.text, changed)
    T.ok(s.failed and s.dirty)
    disk.text = original
    T.ok(Store.flush(s, true))
    T.contains(disk.text, 'refineMinLaps=5')
  end
  local bad, disk = storageCase(nil)
  T.eq(bad.status, 'illisible')
  T.no(Store.flush(bad, true))
  T.eq(disk.writes, 0)
  for _, data in ipairs({ 'setuplab-store 1.5', 'setuplab-store 1x|other', 'setuplab-store 1\r\n' }) do
    local s, value = storageCase(data)
    T.eq(s.status, 'incompatible')
    T.no(Store.flush(s, true))
    T.eq(value.text, data)
  end
end

tests['AX61 P2-10 troncature constatée, restauration du contenu précédent et tentative suivante'] = function()
  local original = 'setuplab-store 1|settings#refineMinLaps=3'
  local s, disk = storageCase(original)
  disk.filter = function(text, n) return n == 1 and text:sub(1, -6) or text end
  T.no(Store.flush(s, true))
  T.ok(s.dirty and s.failed)
  T.eq(disk.text, original)
  T.eq(disk.writes, 2)
  T.ok(Store.flush(s, true))
  T.no(s.dirty)
  T.contains(disk.text, 'refineMinLaps=5')
  disk.filter = function() return 'setuplab-store 99|futur#x=1' end
  T.ok(Store.put(s, 'settings', { refineMinLaps = 7 }))
  T.no(Store.flush(s, true))
  T.no(Store.flush(s, true))
  T.eq(disk.writes, 4)
  T.contains(disk.text, 'futur')
end

tests['AX62 P1-02 les règles de changement de gomme suivent la proposition sans partager la table du mod'] = function()
  local rules = { stops = 1, compoundChange = true, allowed = { [3] = true, [0] = true } }
  local function snapshot() return Refine.inputs('race', {}, 11, rules) end
  local initial = snapshot()
  rules.allowed = { [0] = true, [3] = true }
  T.no(Refine.drift(initial, snapshot()), 'ordre sans effet')
  rules.allowed[3] = nil
  T.ok(Refine.drift(initial, snapshot()), 'gomme retirée')
  rules.allowed[3] = true
  rules.compoundChange = false
  T.ok(Refine.drift(initial, snapshot()), 'changement de gomme levé')
end

tests['AX63 P1-08 trois arrêts sur deux tours ou zéro litre non réglable bloquent la proposition'] = function()
  local settings = { raceLaps = 2, raceMinutes = 0, ruleStops = 3, fuelMarginPct = 5, drsTrafficPct = 0 }
  local args = { settings = settings, space = { byKey = {} }, track = { length = 20000 } }
  local p = { args = args, setup = { fuel = 50 }, race = { fuelPerLapCsp = 2.2 } }
  local _, info = Strategy.plan(p, 100)
  T.eq(info.stops, 1)
  T.ok(Strategy.blocker({ race = info }))
  T.ok(info.rules.impossible)
  settings.ruleStops = 1
  _, info = Strategy.plan(p, 100)
  T.no(Strategy.blocker({ race = info }))
  p.setup.fuel = 0
  _, info = Strategy.plan(p, 100)
  T.eq(info.fuelState, 'impossible')
  T.ok(Strategy.blocker({ race = info }))
  -- Consommation encore inconnue, aucun faux diagnostic de panne.
  p.race = {}
  _, info = Strategy.plan(p, 100)
  T.eq(info.fuelState, 'indéterminé')
  T.no(Strategy.blocker({ race = info }))
end

tests['AX64 P2-11 changement de mode avant écriture ou pendant la restauration de la mémoire'] = function()
  local original = 'setuplab-store 1|settings#refineMinLaps=2'
  local s, disk = storageCase(original)
  T.no(Store.flush(s, true, function() return false end))
  T.eq(disk.writes, 0)
  disk.filter = function(text, n) return n == 1 and text:sub(1, -6) or text end
  T.no(Store.flush(s, true, function() return disk.writes == 0 end))
  T.eq(disk.writes, 1, 'pas de restauration quand l’état a changé')
  T.ok(s.failed and s.dirty)
  T.ok(Store.flush(s, true, function() return true end))
  T.eq(disk.writes, 2)
  T.contains(disk.text, 'refineMinLaps=5')
end

tests['AX65 P3-04 coût par image, percentiles glissants et remise à zéro sur changement de contexte'] = function()
  local p = {}
  T.no(U.framePercentiles(p, 0))
  for i = 1, 99 do U.noteFrame(p, i, 'A', '1|0', false) end
  U.noteFrame(p, -1, 'A', '1|0', false)
  U.noteFrame(p, 0/0, 'A', '1|0', false)
  T.no(U.framePercentiles(p, 1))
  U.noteFrame(p, 100, 'A', '1|0', false)
  local x, y = U.framePercentiles(p, 2)
  T.eq(x, 95)
  T.eq(y, 99)
  for i = 1, 600 do U.noteFrame(p, 2 * (601 - i), 'A', '1|0', false) end
  T.eq(U.framePercentiles(p, 2.5), 95)
  x, y = U.framePercentiles(p, 3)
  T.eq(x, 1140)
  T.eq(y, 1188)
  T.eq(#p.window.times, 600)
  U.noteFrame(p, 1, 'A', '1|0', true)
  T.no(U.framePercentiles(p, 3.1))
  for _ = 1, 99 do U.noteFrame(p, 2, 'A', '1|0', true) end
  T.eq(U.framePercentiles(p, 3.2), 2)
  U.noteFrame(p, 1, 'A', '2|0', true)
  T.eq(p.window.count, 1)
  U.noteFrame(p, 1, 'B', '2|0', true)
  T.eq(p.window.count, 1)
end

tests['AX66 P3-04 fenêtre Debug, coût de l’application mesuré et repli sans horloge'] = function()
  local h, app = ready()
  wait(h, function() return app.perf.window and app.perf.window.count >= 100 end)
  local x, y = U.framePercentiles(app.perf, app.now)
  T.ok(U.isFinite(x) and U.isFinite(y) and x <= y)
  T.contains(Ui.frameStats(app), 'ms')
  script.SETUPLAB__DEBUG(1/60)
  app.clock = nil
  T.eq(Ui.frameStats(app), '—')
  T.eq(app.perf.errors, 0)

  h, app = ready({ skin = true })
  h.width, app.settings.language, app.settings.textScale = 900, 'fr', 0.85
  local function rows()
    script.SETUPLAB__DEBUG(1 / 60)
    T.eq(app.perf.errors, 0)
    return assert(app.ui.debugLayout)
  end
  local initial = rows()
  local panels = assert(app.ui.debugPanels)
  local original = panels[1][3][1].label
  app.settings.frameGuardMs = 7
  app.perf.guardSkips = 12345
  T.eq(initial, rows())
  T.eq(panels, app.ui.debugPanels)
  T.contains(panels[1][2], '7')
  T.eq(panels[3][3][3][2], '12345')
  h.width = 760
  local smaller = rows()
  T.no(smaller == initial)
  app.settings.textScale = 0.75
  local scaled = rows()
  T.no(scaled == smaller)
  app.settings.language = 'it'
  local italian = rows()
  T.no(italian == scaled)
  T.eq(panels, app.ui.debugPanels)
  T.no(panels[1][3][1].label == original)
  U.logAdd(app.log, app.now, 'WARN', 'nouveau', 'Carburant')
  local latest = rows()
  T.no(latest == italian)
  T.eq(latest[#latest].code, 'NOUVEAU')
  T.eq(latest, rows())
end

tests['AX67 P2-11 copie du rapport et des liens suspendue quand l’état du replay est incertain'] = function()
  local h, app = ready()
  app.updater.info = { page = 'https://github.com/VincentChevalier44/SetupLab' }
  h.clipboard = 'actuel'
  for _, flag in ipairs({ true, 'inconnu' }) do
    h.sim.isReplayActive, h.sim.isReplayOnlyMode = flag, flag
    app.handleIntents({ copyReport = true })
    T.eq(h.clipboard, 'actuel')
    app.handleIntents({ updateCopyLink = true })
    T.eq(h.clipboard, 'actuel')
    app.handleIntents({ openURL = require('src/config').whk.patreon })
    T.eq(h.clipboard, 'actuel')
  end
  h.sim.isReplayActive, h.sim.isReplayOnlyMode = false, false
  app.handleIntents({ copyReport = true })
  T.eq(h.clipboard, app.report)
  h.ac.setClipboardText = function() return false end
  app.handleIntents({ updateCopyLink = true })
  T.contains(app.ui.message, 'impossible')
end

tests['AX68 P2-05 suspendre les départs depuis une liste en cours de relecture'] = function()
  local h, app = ready()
  Fake.raceReady(h, app, 12)
  app.qualiScan = nil
  local choice = assert(app.raceChoices()[1], 'qualification attendue')
  T.ok(choice.loadable)
  local function displayed()
    h.tab = 'Course'
    script.SETUPLAB__MAIN(1 / 60)
    for id in pairs(h.ids) do
      if id:find('race_from_', 1, true) or id:find('race_resume', 1, true) then return true end
    end
    return false
  end
  T.ok(displayed(), 'départ disponible avant la relecture')
  app.handleIntents({ rediscover = true })
  T.eq(app.discoveryState, 'running')
  T.eq(#app.raceChoices(), 0, 'la liste précédente ne doit plus être cliquable')
  T.no(displayed())
  local loads = #h.loadCalls
  app.handleIntents({ raceFrom = choice.file })
  T.eq(#h.loadCalls, loads)
  T.no(app.refine)
  wait(h, function() return app.discoveryState == 'done' and #app.raceChoices() > 0 end)
  T.ok(displayed())
  app.refine = { active = true, kind = 'quali', needsDiscovery = true }
  T.eq(#app.raceChoices(), 0, 'attente de la relecture après chargement')
  app.refine = nil
  app.loadCheck = { state = 'validating' }
  T.eq(#app.raceChoices(), 0, 'validation en cours')
  app.loadCheck = nil
  T.eq(app.raceChoices()[1].file, choice.file)
  T.eq(app.perf.errors, 0)
end

tests['AX69 P3-04 arrêt prolongé dans les stands, chrono retardé et reprise de la télémétrie'] = function()
  for _, flag in ipairs({ 'isInPitlane', 'isInPit' }) do
    local car = { lapCount = 0, lapTimeMs = 0, previousLapTimeMs = 0, splinePosition = 0, speedMs = 45,
      isLapValid = true, isInPitlane = false, isInPit = false, brakeBias = 0.6, fuel = 50, mass = 1300,
      wheels = { [0] = {}, {}, {}, {} } }
    local host = { ac = { getCar = function() return car end } }
    local ctx = { trackLength = 180, conditions = { bucket = 'sec' }, raceSession = true }
    local rec, now = Recorder.new(240), 0
    local function signature() return 'A', 'B' end
    local function tick()
      now = now + 1 / 30
      return Recorder.update(rec, host, now, signature, ctx)
    end
    tick()
    car.lapCount = 1
    for i = 0, 119 do
      car.splinePosition, car.lapTimeMs = i / 120, i * 1000 / 30
      tick()
    end
    T.eq(rec.n, 120)
    car.lapCount, car.splinePosition, car.lapTimeMs, car.speedMs, car[flag] = 2, 0, 0, 0, true
    tick()
    T.ok(rec.pending, 'chrono retardé attendu')
    car.previousLapTimeMs = 4000
    local lap = assert(tick())
    T.ok(lap.acValid and lap.valid, tostring(lap.reason))
    T.eq(lap.n, 120)
    T.near(lap.time, 4, 1e-6)
    for _ = 1, 12000 do tick() end
    T.eq(rec.n, 0, 'aucune accumulation immobile ' .. flag)
    T.ok(rec.acDisq)
    for _, name in ipairs(Recorder.CHANNELS) do T.eq(#rec.buf[name], 120, name) end
    car[flag], car.speedMs, car.splinePosition = false, 10, 0.2
    tick()
    T.eq(rec.n, 1, 'reprise en roulant')
    car.lapCount, car.splinePosition, car.speedMs = 3, 0, 42
    tick()
    T.eq(rec.n, 1)
    T.no(rec.invalid)
    T.no(rec.acDisq)
  end
end

tests['AX70 P1-04 une aide présente dans le fichier mais non observable reste à confirmer'] = function()
  for _, field in ipairs({ 'absMode', 'tractionControlMode', 'physicsAvailable' }) do
    local h, app, _, e = version()
    judge(app, e, 'essayer')
    local target = assert(app.loadCheck).target
    T.ok(target.ABS and target.TRACTION_CONTROL)
    local getCar = h.ac.getCar
    local proxy = setmetatable({}, { __index = function(_, k)
      if k ~= field then return h.car[k] end
      if k == 'physicsAvailable' then return false end
      return nil
    end })
    h.ac.getCar = function(i)
      if i == 0 then return proxy end
      return getCar(i)
    end
    T.ok(Id.equal(app.setupValues(app.currentSetupText()), target), 'texte inchangé')
    drain(h, app)
    T.no(app.loaded.quali, field)
    T.no(app.loadVerified)
    T.eq(app.loadTest.state, 'unknown', field)
    T.eq(#h.recycled, 0)
    T.eq(app.perf.errors, 0)
  end
end

tests['AX71 P1-07 limites de carburant et des aides manquantes dans les crans du mod'] = function()
  local d = { setup = { spinners = { sp('WING_0', 2, 0, 9) } },
    carState = { ok = true, values = { maxFuel = 75, absModes = 6, tractionControlModes = 12 } } }
  local function setup(key, value)
    return '[WING_0]\nVALUE=2\n[' .. key .. ']\nVALUE=' .. value .. '\n'
  end
  for key, limit in pairs({ FUEL = 75, ABS = 6, TRACTION_CONTROL = 12 }) do
    T.no(Id.check(setup(key, 0), d))
    T.no(Id.check(setup(key, limit), d))
    T.ok(Id.check(setup(key, -1), d), key)
    T.ok(Id.check(setup(key, limit + 1), d), key)
    T.ok(Id.check(setup(key, ''), d), key)
    T.ok(Id.check('[WING_0]\nVALUE=2\n[' .. key .. ']\n; vide', d), key)
  end
  d.carState.ok = false
  T.no(Id.check(setup('FUEL', 90), d), 'une mesure de capacité invalide ne doit pas servir de référence')
end

tests['AX72 P1-06 la copie manuelle lit les valeurs réellement présentes avant de déclarer le succès'] = function()
  for _, why in ipairs({ 'texte', 'écart', 'modèle' }) do
    local h, app = ready()
    local good = assert(app.currentSetupText())
    if why == 'texte' then h.ac.stringifyCurrentSetup = function() return good .. '[FUEL]\nVALUE=30\n' end
    elseif why == 'modèle' then h.ac.stringifyCurrentSetup = function() return good:gsub('MODEL=[^\n]+', 'MODEL=autre') end
    else
      h.ac.stringifyCurrentSetup = function() return good end
      spinner(h, 'FUEL').value = 22
    end
    app.handleIntents({ saveCopy = true })
    T.eq(h.writeCalls, 0, why)
    T.no(app.writeTest.ok)
    T.contains(app.ui.message, 'impossible')
    T.eq(app.perf.errors, 0)
  end
end

tests['AX73 P2-04 une horloge remise à zéro réinitialise les mesures même sans changement de numéro de séance'] = function()
  for _, mode in ipairs({ 'horloge', 'numéro' }) do
    local h, app = ready()
    h.sim.time = h.sim.time + 120000
    wait(h, function() return true end)
    local rec = app.recorder
    local lap = { family = 'A', signature = 'A', bucket = 'sec', valid = true, acValid = true, time = 70,
      fuelStart = 50, fuelEnd = 47, waterMm = 1.2, observedAt = app.now }
    Recorder.keepLap(rec, lap)
    app.fuelSample(lap)
    local r = { active = false, minLaps = 3, minTime = 212, history = {}, kind = 'quali' }
    app.refines.quali = r
    T.eq(Memory.pace(rec.laps.family.A), 1)
    if mode == 'horloge' then h.sim.time = 1000 else h.sim.currentSessionIndex = 1 end
    app.nextContextAt = 0
    wait(h, function() return true end)
    T.eq(Memory.pace(rec.laps.family.A), 0, mode)
    T.no(rec.laps.last, mode)
    T.eq(Recorder.best(rec, 'A', 'sec'), lap, 'historique de calibration conservé')
    T.no(app.fuelSampleMean('sec'), mode)
    T.eq(r.minLaps, 0)
    T.eq(r.minTime, 0)
    T.eq(app.perf.errors, 0)
  end
end

tests['AX74 P2-04 la remise à zéro détectée par le meilleur chrono garde les seules mesures du nouveau tour'] = function()
  for _, marker in ipairs({ 0, 88000 }) do
    local h, app = ready()
    local r = { kind = 'quali', active = true, phase = 'tours', history = {}, laps = 0 }
    app.refine, app.refines.quali = r, r
    local function lap(time, fuel, best)
      local l = { family = 'A', signature = 'A', bucket = 'sec', valid = true, acValid = true,
        time = time, fuelStart = 50, fuelEnd = 50 - fuel }
      Recorder.keepLap(app.recorder, l)
      h.car.bestLapTimeMs = best
      app.handleLap(l)
      return l
    end
    lap(86, 7, 86000)
    local last = lap(88, 3, marker)
    T.eq(app.fuelSampleMean('sec'), 3, 'consommation de la nouvelle séance')
    T.eq(Memory.sessionTime(app.recorder.laps.family.A, 'race'), 88)
    T.eq(r.laps, 1)
    T.eq(r.minLaps, 1)
    T.eq(r.minTime, 88)
    T.eq(app.recorder.laps.last, last)
    T.eq(app.perf.errors, 0)
  end
end

tests['AX75 P1-02 une relecture des données physiques différentes invalide aussi les essais en attente'] = function()
  local h, app, r, e = version()
  local before = h.writeCalls
  T.ok(app.discovery.fingerprint)
  app.discovery.fingerprint = app.discovery.fingerprint + 1
  T.ok(app.expired('quali', e, true))
  judge(app, e, 'essayer')
  T.eq(h.writeCalls, before)
  T.eq(#h.loadCalls, 0)
  app.invalidate('quali')
  T.eq(e.status, 'périmée')
  T.no(r.driven)
end

local function pendingRace()
  local h, app = ready()
  h.car.fuelPerLap = 2.2
  Fake.raceReady(h, app, 6)
  app.handleIntents({ refineStart = 'race' })
  local r = assert(app.refine)
  wait(h, function() return r.version >= 1 and r.phase == 'tours' end)
  judge(app, assert(app.race.decision), 'essayer')
  T.ok(app.loadCheck, app.ui.message)
  return h, app, r
end

tests['AX76 P2-06 ne pas écrire dans un autre preset ou après le départ pendant la confirmation de CSP'] = function()
  for _, mode in ipairs({ 'autre préréglage', 'inconnu', 'mouvement', 'hors stand' }) do
    local h, app = pendingRace()
    if mode == 'autre préréglage' then h.sim.currentQuickPitPreset = 2
    elseif mode == 'inconnu' then h.sim.currentQuickPitPreset = nil
    elseif mode == 'mouvement' then h.car.speedMs = 3
    else h.car.isInPit = false end
    app.loadTick()
    T.eq(h.pitCalls, 0, mode)
    T.ok(app.loaded.race, 'le setup et le menu d’arrêt ont des confirmations distinctes')
    T.no(assert(app.pitStrategy).ok)
    T.no(app.pitCompoundSet)
    T.eq(app.perf.errors, 0)
  end
  for _, mode in ipairs({ 'séance', 'horloge', 'mouvement', 'sortie', 'après le composé' }) do
    local h, app = pendingRace()
    h.afterPitSet = function()
      if mode == 'séance' then h.sim.currentSessionIndex = 5
      elseif mode == 'horloge' then app.newSessionMeasurements()
      elseif mode == 'mouvement' then h.car.speedMs = 3
      elseif mode == 'sortie' or h.pitCalls == 5 then h.car.isInPit = false end
    end
    app.loadTick()
    local written = mode == 'après le composé' and 5 or 1
    T.eq(h.pitCalls, written, mode)
    local result = assert(assert(app.pitStrategy).result)
    T.no(result.ok, mode)
    T.eq(#result.skipped, 5 - written)
    for _, e in ipairs(result.skipped) do T.ok(e.interrupted) end
    for _, e in ipairs(result.done) do T.no(e.checked) end
    T.no(app.pitCompoundSet)
    T.eq(app.perf.errors, 0)
  end
end

tests['AX77 P1-04 nouvelle séance pendant la confirmation, aucune attribution ou action au stand'] = function()
  for _, mode in ipairs({ 'numéro', 'type', 'horloge' }) do
    local h, app, r = pendingRace()
    local path = app.loadCheck.path
    if mode == 'numéro' then h.sim.currentSessionIndex = 5
    elseif mode == 'type' then h.sim.raceSessionType = K.sessionTypeRace
    else app.newSessionMeasurements() end
    app.loadTick()
    T.no(app.loadCheck, mode)
    T.no(app.loaded.race, mode)
    T.no(r.driven, mode)
    T.no(app.loadTest.ok, mode)
    T.contains(app.loadTest.reason, 'séance')
    T.eq(h.pitCalls, 0, mode)
    T.ok(h.written[path])
    T.eq(app.perf.errors, 0)
  end
end

tests['AX78 P2-06 preset absent, invalide ou changé entre les quatre roues'] = function()
  local h = ready()
  local target = { PRESSURE_LF = 25, PRESSURE_RF = 25, PRESSURE_LR = 25, PRESSURE_RR = 25, TYRES = 0 }
  for _, bad in ipairs({ false, -1, 3, 44, 4294967295, 0.25, 0 / 0, '0', math.huge }) do
    h.sim.currentQuickPitPreset = bad
    local res = Exporter.applyPitStrategy(h, target)
    T.no(res and res.ok)
    T.eq(h.pitCalls, 0, tostring(bad))
  end
  h.sim.currentQuickPitPreset = 0
  h.afterPitSet = function() h.sim.currentQuickPitPreset = 1 end
  local res = assert(Exporter.applyPitStrategy(h, target))
  T.no(res.ok)
  T.eq(h.pitCalls, 1)
  T.eq(#res.done, 1)
  T.no(res.done[1].checked)
  T.eq(#res.skipped, 4)
  for _, e in ipairs(res.skipped) do T.ok(e.interrupted) end
  h.afterPitSet = nil
  for preset = 0, 2 do
    h.sim.currentQuickPitPreset = preset
    T.ok(assert(Exporter.applyPitStrategy(h, target, preset)).ok)
  end

  -- Le menu peut fournir une nouvelle liste, ou réutiliser celle de la première lecture.
  local original = h.ac.getPitstopSpinners
  for _, mode in ipairs({ 'verrou', 'plafond', 'valeur', 'illisible', 'retiré', 'type' }) do
    local reads, calls = original(), h.pitCalls
    local before = h.pitstop.PRESSURE_RF
    h.ac.getPitstopSpinners = function() return reads end
    h.afterPitSet = function()
      if mode == 'verrou' then reads[4].readOnly = true
      elseif mode == 'plafond' then reads[4].max = 24
      elseif mode == 'valeur' then reads[4].value, h.pitstop.PRESSURE_RF = 29, 29
      elseif mode == 'illisible' then reads = nil
      elseif mode == 'retiré' then table.remove(reads, 4)
      else reads[4].type = 'repair' end
    end
    local result = assert(Exporter.applyPitStrategy(h, target))
    T.no(result.ok, mode)
    T.eq(h.pitCalls, calls + 1, mode)
    T.eq(#result.skipped, 4)
    T.no(result.done[1].checked)
    T.eq(h.pitstop.PRESSURE_RF, mode == 'valeur' and 29 or before)
    h.pitstop.PRESSURE_RF = before
  end
end

tests['AX79 P2-06 le composé partagé est celui du preset vérifié pendant cette séance'] = function()
  local h, app = pendingRace()
  app.loadTick()
  T.ok(app.pitStrategy and app.pitStrategy.ok, app.pitStrategy and app.pitStrategy.note or app.ui.message)
  T.ok(app.companionState().pitc, 'confirmation initiale')
  local compound = h.pitstop.COMPOUND
  h.pitstop.COMPOUND = -1
  T.no(app.companionState().pitc, 'le pilote a retouché la gomme')
  h.pitstop.COMPOUND = compound
  T.ok(app.companionState().pitc)
  local read, calls = h.ac.getPitstopSpinners, h.pitCalls
  for _, mode in ipairs({ 'mauvais type', 'doublon', 'dépassement' }) do
    h.ac.getPitstopSpinners = function()
      local list = read()
      if mode == 'mauvais type' then list[2].name, list[2].type = 'TYRES', 'pressure'
      elseif mode == 'doublon' then list[#list + 1] = { name = 'COMPOUND', type = 'repair' }
      else
        while #list <= K.maxPitSpinners do list[#list + 1] = { name = 'EXTRA' .. #list, type = 'repair' } end
      end
      return list
    end
    T.no(app.companionState().pitc, mode)
    local result = Exporter.applyPitStrategy(h, { TYRES = compound })
    T.no(result and result.ok)
    T.eq(h.pitCalls, calls, mode)
  end
  h.ac.getPitstopSpinners = read
  h.sim.currentQuickPitPreset = 1
  T.no(app.companionState().pitc, 'le pilote a changé de preset')
  h.sim.currentQuickPitPreset = 0
  app.newSessionMeasurements()
  T.no(app.pitCompoundSet)
  T.no(app.pitStrategy)
  T.no(app.companionState().pitc, 'nouvelle séance')
end

tests['AX80 P1-08 réservoir, course et relais à un nombre exact de tours'] = function()
  local cfg = { raceLaps = 19, raceMinutes = 0, fuelMarginPct = 5, drsTrafficPct = 0 }
  local args = { settings = cfg, space = { byKey = {} }, track = { length = 4000 } }
  local p = { args = args, setup = { fuel = 65 }, race = { fuelPerLapMeasured = 3 } }
  -- 19 tours + 1 de réserve, à 3 L/tour et 5 % de marge, puis 2 L de sécurité, soit exactement 65 L.
  for _, fixed in ipairs({ true, false }) do
    if not fixed then
      args.space = Space.build({ spinners = { sp('FUEL', 30, 1, 65) } })
      p.setup.fuel = 30
    end
    for _, delta in ipairs({ 0, -0.00001, 0.00001 }) do
      p.race.fuelPerLapMeasured = 3 + delta
      local plan, i = Strategy.plan(p, 100)
      T.eq(i.stintLaps, delta <= 0 and 19 or 18)
      T.eq(plan.laps, i.stintLaps)
      T.eq(i.stops, delta <= 0 and 0 or 1)
      T.eq(i.fuelStart, (fixed or delta <= 0) and 65 or 62)
      T.eq(i.fuelState, 'réserve')
    end
  end

  -- Comparer le calcul en litres à un calcul indépendant en centilitres et pourcentages entiers.
  local count, exact = 0, 0
  cfg.raceLaps = 200
  for _, tank in ipairs({ 35, 50, 65, 68, 79, 86, 100, 101, 110, 120, 128 }) do
    args.space = Space.build({ spinners = { sp('FUEL', 30, 1, tank) } })
    for pct = 0, 25, 5 do
      cfg.fuelMarginPct = pct
      for cl = 100, 800, 5 do
        p.race.fuelPerLapMeasured = cl / 100
        local n, d = (tank - 2) * 10000, cl * (100 + pct)
        local laps = math.floor(n / d) - 1
        local _, i = Strategy.plan(p, 100)
        T.eq(i.stintLaps, laps)
        T.eq(i.stops, math.ceil(200 / laps) - 1)
        T.eq(i.fuelStart, 2 + math.ceil((laps + 1) * d / 10000))
        count = count + 1
        if n % d == 0 then exact = exact + 1 end
      end
    end
  end
  local _, app = ready()
  local s = { type = K.sessionTypeRace, isTimedRace = true, durationMinutes = 29, laps = 0 }
  local d = { session = { session = s }, simCurrent = {} }
  local weekend = { discovery = { session = { session = { type = 1 }, sessions = { s } }, simCurrent = d.simCurrent },
    sessionRaceLaps = app.sessionRaceLaps }
  cfg.raceLaps, cfg.raceMinutes, cfg.ruleMaxStintMin = 0, 29, 31
  for _, delta in ipairs({ 0, -0.001, 0.001 }) do
    d.simCurrent.time = 69.6 + delta
    local n = delta < 0 and 27 or 26
    T.eq(Strategy.raceLaps(cfg, nil, d.simCurrent.time), n)
    T.eq(Strategy.ruleStintCap(35, cfg, 74.4 + delta), delta > 0 and 24 or 25)
    T.eq(app.sessionRaceLaps(d), n)
    T.eq(Ui.sessionRaceLaps(weekend), n)
    s.hasAdditionalLap = true
    T.eq(app.sessionRaceLaps(d), n + 1)
    T.eq(Ui.sessionRaceLaps(weekend), n + 1)
    s.hasAdditionalLap = false
  end
  local timings = 0
  for minutes = 1, 120 do
    cfg.raceMinutes, cfg.ruleMaxStintMin, s.durationMinutes = minutes, minutes, minutes
    for laps = 1, 200 do
      local ms = minutes * 60000 / laps
      if ms == math.floor(ms) and ms >= 30000 and ms <= 360000 then
        T.eq(Strategy.raceLaps(cfg, nil, ms / 1000), laps + 1)
        T.eq(Strategy.ruleStintCap(250, cfg, ms / 1000), laps)
        d.simCurrent.time = ms / 1000
        T.eq(app.sessionRaceLaps(d), laps + 1)
        T.eq(Ui.sessionRaceLaps(weekend), laps + 1)
        timings = timings + 1
      end
    end
  end
  T.eq(timings, 2748)
  for _, skin in ipairs({ false, true }) do
    local h, active = ready({ session = 3, skin = skin, beforeDiscovery = function(x)
      x.session.type, x.session.isTimedRace, x.session.laps = 3, false, 14
    end })
    T.eq(active.raceLaps, 14)
    active.handleIntents({ raceLaps = 42 })
    active.handleIntents({ rediscover = true })
    wait(h, function() return active.discoveryState == 'done' end)
    T.eq(active.raceLaps, 42, 'choix gardé pendant la séance')
    active.discovery.simCurrent.time = 69.6
    h.session.durationMinutes, h.session.isTimedRace, h.session.laps = 29, true, 0
    active.newSessionMeasurements()
    T.eq(active.raceLaps, 26, 'nouvelle course au temps sous le même numéro')
    T.eq(Ui.sessionRaceLaps(active), 26)
    local drawn = {}
    for _, key in ipairs({ 'text', 'textColored', 'textWrapped' }) do
      local raw = h.ui[key]
      h.ui[key] = function(text, ...)
        drawn[#drawn + 1] = tostring(text)
        return raw(text, ...)
      end
    end
    h.width, h.tab, active.ui.tab, active.settings.language = 1800, 'Course', 'Course', 'fr'
    script.SETUPLAB__MAIN(1 / 60)
    T.eq(active.perf.errors, 0)
    T.contains(table.concat(drawn, '|'), '26 tours')
    h.session.isTimedRace, h.session.laps = false, 17
    active.handleIntents({ rediscover = true })
    wait(h, function() return active.discoveryState == 'done' end)
    T.eq(active.raceLaps, 17, 'la saisie de la séance précédente ne prend plus le dessus')
    active.handleIntents({ raceLaps = 42 })
    T.ok(active.raceLapsStored())
    active.ui.message = nil
    for _, lang in ipairs({ 'fr', 'en', 'es', 'de', 'it' }) do
      for _, width in ipairs({ 390, 520, 640, 760, 1100, 1920 }) do
        h.width, drawn, active.settings.language = width, {}, lang
        script.SETUPLAB__MAIN(1 / 60)
        local line = Ui.raceLapsInfo(active)
        T.contains(line, '17')
        T.contains(line, '42')
        T.contains(table.concat(drawn, '|'), line, lang .. ' ' .. width)
        T.eq(active.perf.errors, 0)
      end
    end
    active.settings.language = 'fr'
    require('src/i18n').set('fr')
  end
  PY.note('AX80', count .. ' volumes dont ' .. exact .. ' seuils exacts, ' .. timings .. ' durées exactes')
end

tests['AX81 P3-03 gain nul sans signe et indication du carburant dans les cinq langues'] = function()
  local L = require('src/i18n')
  local old = L.lang
  for _, n in ipairs({ 0, 0.00049, -0.00049 }) do
    T.eq(Ui.gainText(n), '0.000 s')
    T.eq(Ui.compactGain(n), '0.000')
  end
  T.eq(Ui.gainText(0.001, ' / tour'), '-0.001 s / tour')
  T.eq(Ui.gainText(-0.15), '+0.150 s')
  T.eq(Ui.compactGain(0.125), '-.125')
  T.eq(Ui.compactGain(-1.25), '+1.250')
  for _, lang in ipairs(L.LANGS) do
    L.set(lang)
    local r = { calibrated = true, fuel = { from = 62, liters = 12 }, race = { fuelFrom = 12, fuelStart = 45 } }
    T.contains(Ui.resultNotes('race', 'sec', r)[1].text, '12.0 L › 45.0 L')
    T.contains(Ui.resultNotes('quali', 'sec', r)[1].text, '62.0 L › 12.0 L')
  end
  L.set(old)
end

tests['AX82 P2-03 météo de séance à jour avant le prochain calcul, modèle et ancien calcul préservés'] = function()
  for _, skin in ipairs({ true, false }) do
    local h, app = ready({ skin = skin })
    local base = app.discovery.conditions
    local ref = Conditions.snapshot(base, app.context, 'sec')
    T.eq(base.roadTemp, 32)
    T.eq(base.airTemp, 24)
    h.sim.ambientTemperature, h.sim.roadTemperature, h.sim.roadGrip = 26, 34, 0.97
    app.nextContextAt = 0
    wait(h, function() return app.context and app.context.roadTemp == 34 end)
    local drawn = {}
    for _, key in ipairs({ 'text', 'textColored', 'textWrapped' }) do
      local raw = h.ui[key]
      h.ui[key] = function(s, ...)
        drawn[#drawn + 1] = tostring(s)
        return raw(s, ...)
      end
    end
    app.settings.language = 'fr'
    h.width, h.openSections, h.tab = 1100, true, skin and 'Tour rapide' or 'Réglages'
    script.SETUPLAB__MAIN(1 / 60)
    T.eq(app.perf.errors, 0)
    local text = table.concat(drawn, '|')
    T.contains(text, 'air 26 °C')
    T.contains(text, 'piste 34 °C')
    T.contains(text, 'grip 97 %')
    if skin then
      T.contains(text, '|26°|')
      T.contains(text, '|97%|')
      local label, tiles = assert(app.ui.sessionLabel), assert(app.ui.weatherTiles)
      local function redraw()
        drawn, h.ids = {}, {}
        script.SETUPLAB__MAIN(1 / 60)
        T.eq(app.perf.errors, 0)
        return app.ui.sessionLabel
      end
      T.eq(label, redraw())
      T.eq(tiles, app.ui.weatherTiles)
      app.settings.language = 'en'
      local english = redraw()
      T.no(english == label)
      T.no(english.text == label.text)
      T.eq(english.lang, 'en')
      local session = app.wet.state
      app.wet.state = 'pluie'
      local rain = redraw()
      T.no(rain == english)
      T.ok(rain.wet)
      T.no(rain.text == english.text)
      app.wet.state, app.settings.language = session, 'fr'
      local air = app.context.airTemp
      app.context.airTemp = 18
      T.contains(redraw().text, 'air 18 °C')
      T.eq(tiles[1], '18°')
      app.context.airTemp = air
      drawn, h.ids, h.hover, h.width = {}, {}, true, 390
      script.SETUPLAB__MAIN(1 / 60)
      T.eq(app.perf.errors, 0)
      local hover = table.concat(drawn, '|')
      T.contains(hover, app.discovery.car.name .. ' (' .. app.discovery.car.id .. ')')
      T.contains(hover, app.discovery.trackFiles.name .. ' (' .. app.discovery.trackFiles.fullId .. ')')
      T.contains(hover, 'grip 97 %')
    else
      local cfg = require('src/config')
      local view = assert(app.ui.mainTabs)
      local function redraw(tab)
        h.tab, h.ids, drawn = tab, {}, {}
        local intents = {}
        Ui.main(view.host, app, intents)
        T.eq(app.ui.mainTabs, view)
        T.eq(view.intents, nil)
        return intents
      end
      redraw('Tour rapide')
      local current, sim = assert(app.ui.currentTiles), app.discovery.simCurrent
      sim.time, sim.vMax = 78.123, 80
      redraw('Tour rapide')
      T.eq(current, app.ui.currentTiles)
      T.eq(current[2].value, '288 km/h')
      T.contains(current[1].tip, Ui.lapTime(sim.time))
      T.contains(current[1].tip, '288 km/h')
      T.contains(table.concat(drawn, '|'), '288 km/h')
      redraw('Capacités')
      local list, counts = assert(app.ui.capsTiles), app.discovery.caps.counts
      counts.available = counts.available + 1
      redraw('Capacités')
      T.eq(list, app.ui.capsTiles)
      T.eq(list[1].value, tostring(counts.available))
      counts.available = counts.available - 1
      h.sliders = { [cfg.byKey.refineMinLaps.label] = 4 }
      local first = redraw('Réglages')
      T.eq(first.setting.key, 'refineMinLaps')
      T.eq(first.setting.value, 4)
      h.sliders = { [cfg.byKey.refineMinLaps.label] = 5 }
      local second = redraw('Réglages')
      T.eq(second.setting.value, 5)
      T.eq(first.setting.value, 4)
      h.click = 'whk_join'
      local link = redraw('Aide')
      T.eq(link.openURL, cfg.whk.patreon)
      T.eq(second.openURL, nil)
      T.eq(redraw('Aide').openURL, nil)
    end
    T.eq(base.roadTemp, 32)
    T.eq(ref.roadTemp, 32)
    local latest = Conditions.snapshot(base, app.context, 'sec')
    T.eq(latest.roadTemp, 34)
    T.eq(latest.roadGrip, 0.97)
    local bad = Conditions.snapshot(latest, { roadGripIgnored = 0 }, 'sec')
    T.eq(bad.roadGripIgnored, 0)
    T.eq(bad.roadGrip, nil)
    T.ok(Conditions.drift(latest, bad, 'sec'))
    T.ok(Conditions.drift(bad, latest, 'sec'))
    local recovered = Conditions.snapshot(bad, app.context, 'sec')
    T.eq(recovered.roadGripIgnored, nil)
    T.eq(recovered.roadGrip, latest.roadGrip)
  end
end

local function chooseSecond(opts)
  local h, app = ready(opts)
  Fake.raceReady(h, app, 12)
  local first = app.memory['qualif|sec']
  local name = 'SetupLab_Qualif_v2.ini'
  local text = first.text:gsub('(%[FUEL%]%s+VALUE=)%d+', function(k) return k .. '26' end)
  T.eq(Id.values(first.text).FUEL, 62)
  T.eq(Id.values(text).FUEL, 26)
  Fake.validated(h, app, name, text, 2)
  local files = app.raceChoices()
  T.eq(#files, 2)
  T.eq(files[1].file, name)
  T.no(files[1].inCar)
  T.ok(files[2].inCar)
  app.handleIntents({ raceFrom = name })
  T.eq(#h.loadCalls, 1)
  local check, r = assert(app.loadCheck), assert(app.refine)
  T.ok(r.active and r.kind == 'race')
  T.no(app.race, 'calcul avant la confirmation du chargement demandé')
  return h, app, check, r
end

tests['AX83 P2-05 chargement refusé ou en attente avec une autre qualification valide déjà dans la voiture'] = function()
  for _, mode in ipairs({ 'sans effet', 'refus', 'fichier', 'délai', 'accepté' }) do
    local h, app, check, r = chooseSecond({ loadNoApply = mode == 'sans effet', skin = true })
    if mode == 'refus' then h.ac.getCarSetupState = function() return 'illegal', 'test' end end
    if mode == 'fichier' then h.written[check.path] = h.written[check.path] .. ';modifié' end
    if mode == 'délai' or mode == 'accepté' then
      h.ac.getCarSetupState = function() return 'validating' end
      for _ = 1, 8 do
        h.sim.time = h.sim.time + 1000 / 60
        script.SETUPLAB__UPDATE(1 / 60)
        T.no(app.race)
      end
      T.eq(app.loadCheck, check)
      app.handleIntents({ raceStart = true })
      T.no(app.race)
      if mode == 'accepté' then h.ac.getCarSetupState = function() return 'legal' end end
    end
    wait(h, function() return app.loadCheck == nil end, 1000)
    if mode ~= 'accepté' then
      T.no(app.loadTest.ok, mode)
      T.no(r.active, mode)
      T.no(app.auto)
      app.autoTick()
      T.no(app.race)
      T.no(app.pendingComputes.race)
    else
      T.ok(app.loadTest.ok, app.ui.message)
      wait(h, function() return app.race and app.race.state == 'done' end)
      T.ok(app.refine.active)
      T.eq(Id.values(app.currentSetupText()).FUEL, 26)
      T.eq(assert(app.qualiInCar()).file, check.saved.name, 'même famille mais carburant différent')
      T.eq(assert(app.qualiInCar(true)).file, check.saved.name)
      T.ok(app.raceChoices()[1].inCar)
      T.no(app.raceChoices()[2].inCar)
      T.eq(app.race.result.race.laps, 12)
    end
    T.eq(#h.loadCalls, 1)
    T.eq(app.perf.errors, 0)
  end
end

tests['AX84 P2-05 nouvelle vérification de la base de course après la découverte'] = function()
  for _, mode in ipairs({ 'fichier', 'valeurs', 'piste' }) do
    local h, app, check, r = chooseSecond()
    app.loadTick()
    T.ok(app.loadTest.ok)
    T.ok(r.needsDiscovery)
    T.no(app.race)
    if mode == 'fichier' then
      h.written[check.path] = h.written[check.path] .. ';autre fichier'
    elseif mode == 'valeurs' then
      local old = h.ac.stringifyCurrentSetup
      h.ac.stringifyCurrentSetup = function(...) return old(...):gsub('(%[FUEL%]%s+VALUE=)%d+', function(k) return k .. '62' end) end
    else
      h.sim.rainWetness, h.sim.rainWater = 1, 1
      app.wet.state = 'pluie'
    end
    wait(h, function() return not r.active or app.race ~= nil end, 6000)
    T.no(app.race, mode)
    T.no(r.active, mode)
    T.no(app.auto)
    T.eq(app.perf.errors, 0)
  end
end

tests['AX85 P2-05 les deux interfaces et les raccourcis attendent la relecture demandée par un chargement'] = function()
  for _, skin in ipairs({ false, true }) do
    local h, app = ready({ skin = skin })
    Fake.raceReady(h, app, 12)
    h.tab = 'Course'
    local function actions()
      h.ids = {}
      script.SETUPLAB__MAIN(1 / 60)
      local found = 0
      for id in pairs(h.ids) do
        if id:find('Calculer le setup course', 1, true) or id:find('Affinage automatique (course)', 1, true) then
          found = found + 1
        end
      end
      return found
    end
    T.eq(actions(), 2)
    local r = { active = true, kind = 'quali', phase = 'tours', needsDiscovery = true, history = {}, version = 0 }
    app.refine = r
    T.eq(actions(), 0)
    app.handleIntents({ raceStart = true })
    T.eq(app.refine, r)
    T.ok(r.active and r.needsDiscovery)
    T.no(app.race)
    local prior = app.discovery
    app.handleIntents({ refineStart = 'race' })
    local race = assert(app.refine)
    T.eq(race.kind, 'race')
    T.ok(race.active and race.needsDiscovery, 'changement de mode avec relecture obligatoire')
    T.no(app.race)
    T.eq(actions(), 0)
    app.handleIntents({ raceLaps = 13 })
    T.eq(app.raceLaps, 13)
    T.no(app.race)
    wait(h, function() return app.race and app.race.state == 'done' end)
    T.no(prior == app.discovery, 'aucun calcul de course sur la découverte précédente')
    T.eq(app.race.discovery, app.discovery)
    T.eq(app.race.result.race.laps, 13)
    T.eq(app.perf.errors, 0)
  end
end

tests['AX86 P2-05 reprise de course sur une autre version, échec et réussite'] = function()
  for _, applied in ipairs({ false, true }) do
    local h, app = ready({ skin = true, loadNoApply = not applied })
    Fake.raceReady(h, app, 12)
    local text = app.memory['qualif|sec'].text:gsub('(%[FUEL%]%s+VALUE=)%d+', function(k) return k .. '26' end)
    local name = 'SetupLab_Course_v2.ini'
    h.written[folder(h) .. '/' .. name] = text
    local key = app.storeKey('mem', app.discovery, 'course', 'sec')
    T.ok(Store.put(app.store, key, { file = name, hash = U.hashString(text), version = 2, time = 90, gain = 0.1, locked = false }))
    app.refreshMemory()
    app.handleIntents({ raceResume = 'course|sec' })
    local r = assert(app.refine)
    T.ok(app.loadCheck)
    T.no(app.race)
    T.eq(r.base, 2)
    wait(h, function() return not app.loadCheck end)
    T.eq(app.loadTest.ok, applied)
    T.eq(r.active, applied)
    if applied then
      wait(h, function() return app.race and app.race.state == 'done' end)
      T.eq(app.loaded.race.name, name)
      T.eq(app.race.result.race.laps, 12)
    else
      T.no(app.auto)
      app.autoTick()
      T.no(app.pendingComputes.race)
      T.no(app.race)
    end
    T.eq(app.perf.errors, 0)
  end
end

tests['AX87 P1-04 message de confirmation retiré après un chargement vérifié'] = function()
  local h, app, r, e = version({ skin = true })
  judge(app, e, 'essayer')
  local check = assert(app.loadCheck)
  local label = Loader.waiting(check)
  T.eq(app.setupWait(), label)
  wait(h, function() return not app.loadCheck and not app.setupWait() and app.discoveryState == 'done' end)
  T.ok(app.loadTest.ok)
  T.no(r.waiting == label, 'chargement encore annoncé après confirmation')
  T.eq(app.perf.errors, 0)
end

tests['AX88 P3-04 mêmes chronos et scores de relais avec ou sans les bilans intermédiaires'] = function()
  local Car, Stint = require('src/car_model'), require('src/stint_sim')
  for _, name in ipairs({ 'urd_px1_aura', 'whk_dtm_2026' }) do
    local ers = name == 'urd_px1_aura'
    local _, app = ready({ car = require('fixtures/cars/' .. name), kers = ers, drs = not ers })
    local base, track = app.discovery.carBase, {}
    for key, value in pairs(app.discovery.trackModel) do track[key] = value end
    local mask = {}
    if ers then
      T.ok(base.ers and base.ers.usable)
      for i = 1, track.n do mask[i] = i % 3 == 0 and 1 or 0 end
    else
      T.ok(base.drs and base.drs.usable)
    end
    for _, loop in ipairs({ true, false }) do
      track.closed = loop
      local plan = Stint.plan({ laps = 9, fuelStart = 32, fuelPerLap = 2.5, kmPerLapF = 5, kmPerLapR = 5,
        trafficFraction = loop and 0.3 or 0, slipstreamDrag = 0.06, dirtyAirLift = 0.1, drs = not ers })
      local function run(detail)
        local cfg = { airTemp = 24, roadGrip = 0.98, ersSpec = ers and base.ers or nil }
        local ev = Stint.newEvaluator({ base = base, track = track, plan = plan, compound = 1,
          weights = { bal = 0.4, stab = 0.8, traffic = 1 }, conditions = cfg })
        ev.simOpts.recordBalance = detail
        if ers then ev.simOpts.ersMask = mask end
        -- Les hauteurs dépendent des crans effectivement lus, notamment sur la DTM.
        local setup = Space.apply(app.discovery.space, Car.defaultSetup(base), {})
        local mid = assert(Stint.lapRun(ev, setup, 4, nil, nil, true))
        T.eq(mid.balanceMean ~= nil, detail)
        local score, info = Stint.evaluate(ev, setup)
        T.finite(score)
        local exact = assert(Stint.runExact(ev, setup))
        return { score = score, info = info, exact = exact, times = ev.sampleTimes, speed = ev.buf.v, load = ev.buf.nLoad }
      end
      local detailed, normal = run(true), run(false)
      local function same(a, b)
        for k, v in pairs(a) do
          if type(v) == 'table' then same(v, assert(b[k])) else T.eq(v, b[k], name .. ' ' .. tostring(k)) end
        end
      end
      same(detailed, normal)
      same(normal, detailed)
    end
  end
end

tests['AX89 P3-04 une interruption ne ralentit pas les tranches suivantes, pic conservé'] = function()
  for _, pause in ipairs({ 0.010, 0.100, 0.500, 1.500 }) do
    for _, budget in ipairs({ 0.002, 0.0005 }) do
      local s, now, done, calls = U.schedulerNew(0.9), 0, 0, 0
      local function clock() return now end
      U.schedulerAdd(s, 'pause', function(ctx)
        now = now + pause
        ctx.tick()
        for i = 1, 75 do
          now = now + 0.00002
          done = i
          ctx.tick()
        end
        return done
      end, function(ok, n)
        T.ok(ok)
        T.eq(n, 75)
        calls = calls + 1
      end)
      T.ok(U.schedulerStep(s, clock, 0.002, 1))
      T.eq(done, 0, 'rendu immédiat après la pause')
      local count = 1
      while U.schedulerBusy(s) and count < 10 do
        T.ok(U.schedulerStep(s, clock, budget, 1))
        T.ok(s.stats.lastSliceMs <= budget * 1000 + 1e-8, 'budget de reprise')
        count = count + 1
      end
      T.eq(count, budget == 0.002 and 2 or 5)
      T.eq(done, 75)
      T.eq(calls, 1)
      T.eq(s.stats.maxSliceMs, pause * 1000, 'pic de tranche conservé')
      T.eq(s.stats.maxUnitMs, pause * 1000, 'pic de travail conservé')
    end
  end
  local s, now, done = U.schedulerNew(0.9), 0, 0
  U.schedulerAdd(s, 'lent', function(ctx)
    for i = 1, 4 do
      now, done = now + 0.004, i
      ctx.tick()
    end
  end)
  local function clock() return now end
  for i = 1, 4 do
    U.schedulerStep(s, clock, 0.002, 1)
    T.eq(done, i, 'une seule opération quand chaque unité dépasse le budget')
  end
  U.schedulerStep(s, clock, 0.002, 1)
  T.no(U.schedulerBusy(s))
end

return tests
