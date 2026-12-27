-- Bêta 1.5.3 (décisions de Vincent du 02/11/2026) : chargement en un clic, « Essayer » met la version dans la voiture,
-- l'essai part à la Corbeille une fois chargé (rien ne reste avant « Valider »), « Recommencer » remet le setup d'avant,
-- « Valider » après « Modifier… » met la version gardée dans la voiture.
local T = require('t')
local Config = require('src/config')
local Exporter = require('src/exporter')
local Fake = require('fakehost')

local tests = {}

local function boot(opts)
  opts = opts or {}
  local h = Fake.new({ car = require('fixtures/cars/lamborghini_huracan_gt3_evo2'), track = require('fixtures/tracks/monza') })
  h.sim.raceSessionType = opts.session or 1
  Fake.install(h)
  assert(loadfile(PY.appDir .. '/SetupLab.lua'))()
  local app = rawget(_G, 'SETUPLAB').app
  app.utcOffset = function() return 7200 end
  app.settings.optBudgetEvalsQ, app.settings.optBudgetEvalsC = 80, 20
  return h, app
end

local function frames(h, n)
  for _ = 1, n do
    h.sim.time = h.sim.time + 1000 / 60
    script.SETUPLAB__UPDATE(1 / 60)
    script.SETUPLAB__MAIN(1 / 60)
  end
end

local function waitFor(h, predicate, maxFrames)
  for i = 1, maxFrames or 60000 do
    frames(h, 1)
    if predicate() then return i end
  end
  return nil
end

local function folderOf(h)
  return assert(Exporter.targetFolder({ ac = h.ac, io = h.io }))
end

local function backups(h)
  local list = {}
  for path in pairs(h.written) do
    if path:find(Config.exportBackupPrefix, 1, true) then list[#list + 1] = path end
  end
  return list
end

local function liveValues(app, h)
  return app.setupValues(h.ac.stringifyCurrentSetup(true, false))
end

local function sameValues(a, b)
  for name, value in pairs(b) do
    if name ~= 'FUEL' and a[name] ~= value then return false, name end
  end
  return true
end

-- Affinage du tour rapide parti du setup de la voiture, v1 proposée, voiture au stand (menu de setup ouvert).
local function v1Ready(mode)
  local h, app = boot()
  T.ok(waitFor(h, function() return app.discoveryState == 'done' end), 'découverte')
  app.settings.compoundChoice = app.discovery.compoundIndex
  h.car.isInPit, h.car.isInPitlane, h.car.speedMs = true, true, 0
  if mode == 'default' then
    -- la voiture du banc a déjà son setup par défaut : un réglage changé, pour que le départ par défaut se charge
    local sp = h.spinners[1]
    sp.value = sp.value + ((sp.value + (sp.step or 1) <= sp.max) and (sp.step or 1) or -(sp.step or 1))
    app.handleIntents({ rediscover = true })
    T.ok(waitFor(h, function() return app.discoveryState == 'done' end))
  end
  app.handleIntents({ start = { kind = 'quali', mode = mode or 'mine' } })
  local r = app.refine
  T.ok(waitFor(h, function() return r and r.version >= 1 and r.phase == 'tours' end), 'v1')
  h.car.isInPit, h.car.isInPitlane, h.car.speedMs = true, true, 0
  frames(h, 2)
  local e
  for i = #r.history, 1, -1 do
    if r.history[i].version then e = r.history[i]; break end
  end
  return h, app, r, e
end

-- « Essayer » : écrit l'essai et le charge ; constat, puis l'essai part à la Corbeille.
local function tryLoaded(h, app, r, e)
  local loads = #h.loadCalls
  app.handleIntents({ refineJudge = { version = e.version, verdict = 'essayer' } })
  T.eq(e.status, 'essai', tostring(app.ui.message))
  T.eq(#h.loadCalls, loads + 1, 'Essayer : chargé en un clic')
  T.eq(h.loadCalls[#h.loadCalls], e.trial.path, 'le fichier d\'essai')
  T.ok(waitFor(h, function() return app.loadCheck == nil end), 'chargement constaté')
  T.ok(app.loadTest and app.loadTest.ok, tostring(app.loadTest and app.loadTest.reason))
  T.eq(r.driven, e.version, 'la version en essai est dans la voiture')
  local trialPath = e.trial.path
  T.ok(waitFor(h, function() return h.written[trialPath] == nil end, 120), 'fichier d\'essai à la Corbeille')
  return trialPath
end

tests['TR01 Essayer met la version dans la voiture ; l\'essai part à la Corbeille ; Valider écrit vN'] = function()
  local h, app, r, e = v1Ready()
  local trialPath = tryLoaded(h, app, r, e)
  T.eq(h.recycled[#h.recycled], trialPath, 'Corbeille de Windows')
  T.eq(app.saved.quali, nil, 'plus rien à charger : l\'essai est dans la voiture')
  T.eq(#backups(h), 1, 'copie de sauvegarde de votre setup avant l\'essai')
  T.ok(e.before and e.before.path == backups(h)[1], 'setup d\'avant noté pour « Recommencer »')
  -- validée telle quelle : vN écrite (nouveau fichier), rien d'autre ; la voiture la garde, rien n'est rechargé
  local loads = #h.loadCalls
  app.handleIntents({ refineJudge = { version = e.version, verdict = 'valider' } })
  T.eq(e.status, 'validée', tostring(app.ui.message))
  T.ok(e.file and e.file:find('_v' .. e.version .. '.ini', 1, true), tostring(e.file))
  T.ok(h.written[folderOf(h) .. '/' .. e.file], 'version écrite à la validation')
  T.eq(#h.loadCalls, loads, 'déjà dans la voiture : rien rechargé')
  for path in pairs(h.written) do T.no(path:find('_essai', 1, true), 'aucun fichier d\'essai restant : ' .. path) end
  T.eq(app.perf.errors, 0)
end

tests['TR02 Recommencer restaure le setup précédent et protège le contenu d’un essai déjà rangé'] = function()
  local h, app, r, e = v1Ready()
  local before = liveValues(app, h)
  tryLoaded(h, app, r, e)
  T.no(sameValues(liveValues(app, h), before), 'l\'essai a changé le setup')
  local copies = #backups(h)
  local trial = h.ac.stringifyCurrentSetup(true, false)
  -- Le fichier temporaire, s'il existe encore, doit partir à la Corbeille après la confirmation.
  app.handleIntents({ refineJudge = { version = e.version, verdict = 'écarter' } })
  T.eq(e.status, 'écartée', tostring(app.ui.message))
  T.eq(h.loadCalls[#h.loadCalls], e.before.path, 'le setup d\'avant est remis dans la voiture')
  T.ok(waitFor(h, function() return app.loadCheck == nil end), 'chargement constaté')
  T.ok(app.loadTest and app.loadTest.ok, tostring(app.loadTest and app.loadTest.reason))
  local same, name = sameValues(liveValues(app, h), before)
  T.ok(same, 'votre setup d\'avant, réglage ' .. tostring(name))
  local after = backups(h)
  T.eq(#after, copies + 1, 'copie nécessaire si le fichier précédent a disparu ou est en attente de rangement')
  local kept = false
  for _, path in ipairs(after) do if h.written[path] == trial then kept = true end end
  T.ok(kept, 'le setup remplacé reste récupérable')
  T.eq(app.perf.errors, 0)
end

tests['TR03 Valider après Modifier… : la version gardée remplace l\'essai dans la voiture'] = function()
  local h, app, r, e = v1Ready()
  tryLoaded(h, app, r, e)
  -- refuser un réglage, en garder au moins un
  local refused
  for _, g in ipairs(e.groups or {}) do
    for _, item in ipairs(g.items) do
      if refused == nil and app.keptCount(e) > 1 then
        refused = item
        app.handleIntents({ effect = { version = e.version, key = item.key, keep = false } })
      end
    end
  end
  T.ok(refused, 'au moins deux réglages changés')
  local loads = #h.loadCalls
  app.handleIntents({ refineJudge = { version = e.version, verdict = 'valider' } })
  T.ok(waitFor(h, function() return e.status == 'validée' or e.selectionError end, 1500), tostring(app.ui.message))
  T.no(e.selectionError, tostring(e.selectionError))
  T.eq(e.status, 'validée', tostring(app.ui.message))
  T.eq(#h.loadCalls, loads + 1, 'version gardée chargée en un clic')
  T.eq(h.loadCalls[#h.loadCalls], folderOf(h) .. '/' .. e.file)
  T.ok(waitFor(h, function() return app.loadCheck == nil end), 'chargement constaté')
  T.ok(app.loadTest and app.loadTest.ok, tostring(app.loadTest and app.loadTest.reason))
  local same, name = sameValues(liveValues(app, h), app.setupValues(e.text))
  T.ok(same, 'la voiture a la version gardée, réglage ' .. tostring(name))
  T.eq(app.perf.errors, 0)
end

tests['TR04 Valider sans essai : la version validée va dans la voiture (accord de Vincent du 02/11/2026)'] = function()
  local h, app, r, e = v1Ready()
  local loads = #h.loadCalls
  app.handleIntents({ refineJudge = { version = e.version, verdict = 'valider' } })
  T.eq(e.status, 'validée', tostring(app.ui.message))
  T.eq(#h.loadCalls, loads + 1, 'chargée en un clic')
  T.eq(h.loadCalls[#h.loadCalls], folderOf(h) .. '/' .. e.file, 'la version validée')
  T.ok(waitFor(h, function() return app.loadCheck == nil end), 'chargement constaté')
  T.ok(app.loadTest and app.loadTest.ok, tostring(app.loadTest and app.loadTest.reason))
  T.eq(r.driven, e.version, 'elle est dans la voiture : l\'affinage repart d\'elle')
  T.eq(app.perf.errors, 0)
end

-- Tranche 3 (décision de Vincent du 02/11/2026) : après chaque validation, on demande « Continuer l'affinage » ou
-- « Figer » ; rien de nouveau n'est calculé avant la réponse.
tests['CH01 après la validation : question posée, aucun calcul ; « Continuer » : la version suivante se calcule'] = function()
  local h, app, r, e = v1Ready()
  tryLoaded(h, app, r, e)
  app.handleIntents({ refineJudge = { version = e.version, verdict = 'valider' } })
  T.eq(r.choice, e.version, 'question posée')
  T.contains(r.waiting, 'continuer l\'affinage ou la figer')
  local computed, version = app.quali, r.version
  r.due, r.nextAt, r.forceNext = true, nil, true
  frames(h, 600)
  -- la découverte relancée après le chargement efface le résultat d'avant ; aucun calcul nouveau
  T.ok(app.quali == nil or app.quali == computed, 'aucun calcul avant la réponse')
  T.eq(r.version, version, 'aucune version nouvelle')
  T.ok(r.active, 'affinage toujours actif (en attente de la réponse)')
  app.handleIntents({ refineChoice = { version = e.version } })
  T.eq(r.choice, nil)
  T.contains(app.ui.message, 'il continue à partir de v' .. e.version)
  r.forceNext = true
  T.ok(waitFor(h, function() return app.quali ~= nil and app.quali ~= computed end, 6000), 'nouveau calcul après « Continuer »')
  T.eq(app.perf.errors, 0)
end

tests['CH02 après la validation : « Figer » verrouille la version et arrête l\'affinage'] = function()
  local h, app, r, e = v1Ready()
  tryLoaded(h, app, r, e)
  app.handleIntents({ refineJudge = { version = e.version, verdict = 'valider' } })
  T.eq(r.choice, e.version)
  app.handleIntents({ refineChoice = { version = e.version, lock = true } })
  local m = app.memory[e.group .. '|' .. e.bucket]
  T.ok(m and m.locked and m.signature == e.signature, 'version figée en mémoire')
  T.no(r.active, 'affinage arrêté')
  T.eq(r.choice, nil)
  frames(h, 120)
  T.no(app.refine.active, 'pas de reprise tant que figé')
  T.eq(app.perf.errors, 0)
end

tests['CH03 « Relancer l\'affinage » vaut « Continuer » ; une réponse pour une autre version ne fait rien'] = function()
  local h, app, r, e = v1Ready()
  tryLoaded(h, app, r, e)
  app.handleIntents({ refineJudge = { version = e.version, verdict = 'valider' } })
  app.handleIntents({ refineChoice = { version = e.version + 5 } })
  T.eq(r.choice, e.version, 'réponse pour une autre version : ignorée')
  app.handleIntents({ refineStop = true })
  T.no(r.active)
  app.handleIntents({ refineStart = 'quali' })
  T.ok(app.refine == r and r.active, 'affinage repris')
  T.eq(r.choice, nil, 'relancer : continuer')
  frames(h, 2)
  T.eq(app.perf.errors, 0)
end

-- Tranche 4 (décision de Vincent du 02/11/2026) : la course part d'une qualif validée au choix, d'un lancement d'AC à
-- l'autre ; « Reprendre ma course vN ».
local function restart(h)
  Fake.install(h)
  assert(loadfile(PY.appDir .. '/SetupLab.lua'))()
  local app = rawget(_G, 'SETUPLAB').app
  app.utcOffset = function() return 7200 end
  app.settings.optBudgetEvalsQ, app.settings.optBudgetEvalsC = 80, 20
  T.ok(waitFor(h, function() return app.discoveryState == 'done' end), 'découverte au redémarrage')
  return app
end

local function nudge(h, app)
  local sp = h.spinners[1]
  sp.value = sp.value + ((sp.value + (sp.step or 1) <= sp.max) and (sp.step or 1) or -(sp.step or 1))
  app.handleIntents({ rediscover = true })
  T.ok(waitFor(h, function() return app.discoveryState == 'done' end))
  app.qualiScan = nil
end

local function choiceOf(h, app, file)
  local found
  T.ok(waitFor(h, function()
    for _, c in ipairs(app.raceChoices()) do
      if c.file == file then found = c end
    end
    return found ~= nil
  end, 120), 'qualif proposée pour la course : ' .. tostring(file))
  return found
end

tests['RC01 course : partir d\'une qualif validée, en un clic (chargée, puis l\'affinage de la course démarre)'] = function()
  local h, app, r, e = v1Ready()
  tryLoaded(h, app, r, e)
  app.handleIntents({ refineJudge = { version = e.version, verdict = 'valider' } })
  T.eq(e.status, 'validée', tostring(app.ui.message))
  app.handleIntents({ refineChoice = { version = e.version, lock = true } })
  app.handleIntents({ raceLaps = 12 })
  T.ok(waitFor(h, function() return choiceOf(h, app, e.file).inCar end, 600), 'dans la voiture')
  -- une autre base dans la voiture : la qualif validée se charge d'un clic
  nudge(h, app)
  local c = choiceOf(h, app, e.file)
  T.ok(c.loadable and not c.inCar, 'chargeable, pas dans la voiture')
  local loads = #h.loadCalls
  app.handleIntents({ raceFrom = e.file })
  T.eq(#h.loadCalls, loads + 1, 'chargée en un clic')
  T.eq(h.loadCalls[#h.loadCalls], folderOf(h) .. '/' .. e.file)
  T.ok(app.refine and app.refine.active and app.refine.kind == 'race', 'affinage de la course démarré')
  T.ok(waitFor(h, function() return app.loadCheck == nil end), 'chargement constaté')
  T.ok(app.loadTest and app.loadTest.ok, tostring(app.loadTest and app.loadTest.reason))
  local rr = app.refine
  -- le calcul de la course part de la qualif chargée (v1 proposée, ou « déjà le meilleur » avec ce petit budget)
  T.ok(waitFor(h, function() return app.race ~= nil and app.race.state == 'done' and rr.phase == 'tours' end, 60000),
    'calcul de course : ' .. tostring(rr.waiting))
  T.eq(app.perf.errors, 0)
end

tests['RC02 qualif validée lors d\'un lancement précédent d\'AC : toujours chargeable par SetupLab pour la course'] = function()
  local h, app, r, e = v1Ready()
  tryLoaded(h, app, r, e)
  app.handleIntents({ refineJudge = { version = e.version, verdict = 'valider' } })
  app.handleIntents({ refineChoice = { version = e.version } })
  -- une version validée qui n'est plus la référence de la mémoire (une v2 validée depuis l'a remplacée) : seule la
  -- liste des versions validées la garde
  local Store = require('src/store')
  for key in pairs(app.store.entries) do
    if key:find('^mem:') then Store.remove(app.store, key) end
  end
  frames(h, 70) -- le stockage s'écrit au plus une fois par seconde
  nudge(h, app)
  app = restart(h)
  T.eq(app.written[e.file], e.hash, 'reconnue comme écrite par SetupLab')
  app.handleIntents({ raceLaps = 12 })
  local c = choiceOf(h, app, e.file)
  T.ok(c.loadable, 'chargeable')
  app.handleIntents({ raceFrom = e.file })
  T.eq(h.loadCalls[#h.loadCalls], folderOf(h) .. '/' .. e.file, 'chargée en un clic')
  T.ok(waitFor(h, function() return app.loadCheck == nil end))
  T.ok(app.loadTest and app.loadTest.ok, tostring(app.loadTest and app.loadTest.reason))
  -- fichier modifié depuis : plus proposé au chargement (D8)
  h.written[folderOf(h) .. '/' .. e.file] = h.written[folderOf(h) .. '/' .. e.file] .. '\n; retouche\n'
  nudge(h, app)
  for _, choice in ipairs(app.raceChoices()) do T.no(choice.file == e.file, 'fichier modifié écarté de la liste') end
  local before = #h.loadCalls
  app.handleIntents({ raceFrom = e.file })
  T.eq(#h.loadCalls, before, 'jamais chargé une fois modifié')
  T.eq(app.perf.errors, 0)
end

tests['RC03 « Reprendre ma course vN » : la course validée revient dans la voiture et son affinage reprend'] = function()
  local h, app = boot({ session = 3 })
  -- avant le départ (05/11/2026) : essai et reprise se chargent au stand ; course lancée : rien avant l'arrivée
  h.sim.isSessionStarted = false
  T.ok(waitFor(h, function() return app.discoveryState == 'done' end))
  app.settings.refineMinLaps, app.settings.refineInstantFirst, app.settings.optBudgetEvalsC = 0, false, 300
  Fake.raceReady(h, app, 12)
  h.car.isInPit, h.car.isInPitlane, h.car.speedMs = true, true, 0
  frames(h, 2)
  app.handleIntents({ refineStart = 'race' })
  local rr = app.refine
  T.ok(waitFor(h, function() return rr.version >= 1 and rr.phase == 'tours' end, 60000), 'v1 de course : ' .. tostring(rr.waiting))
  local e
  for i = #rr.history, 1, -1 do
    if rr.history[i].version then e = rr.history[i]; break end
  end
  tryLoaded(h, app, rr, e)
  app.handleIntents({ refineJudge = { version = e.version, verdict = 'valider' } })
  T.eq(e.status, 'validée', tostring(app.ui.message))
  local m = app.memory['course|sec']
  T.ok(m and m.file == e.file, 'course validée en mémoire')
  frames(h, 70)
  nudge(h, app)
  app = restart(h)
  app.handleIntents({ raceLaps = 12 })
  T.ok(app.memory['course|sec'] and app.memory['course|sec'].text, 'course validée relue')
  local loads = #h.loadCalls
  app.handleIntents({ raceResume = 'course|sec' })
  T.eq(#h.loadCalls, loads + 1, 'chargée en un clic')
  T.eq(h.loadCalls[#h.loadCalls], folderOf(h) .. '/' .. e.file)
  T.ok(app.refine and app.refine.active and app.refine.kind == 'race', 'affinage de la course repris')
  T.eq(app.refine.base, e.version, 'numérotation à la suite')
  T.ok(waitFor(h, function() return app.loadCheck == nil end))
  T.ok(app.loadTest and app.loadTest.ok, tostring(app.loadTest and app.loadTest.reason))
  T.ok(waitFor(h, function() return app.raceStarted() and app.discoveryState == 'done' end, 1200),
    'course commencée : elle continue depuis la voiture')
  T.eq(app.raceBlocker(), nil, 'rien ne bloque')
  T.eq(app.perf.errors, 0)
end

-- Relecture adversariale du 02/11/2026 (nuit) : défauts du parcours corrigés.
tests['FL01 « Figer » cliqué pendant la découverte relancée par le chargement : gardé (stockage), affinage arrêté'] = function()
  local h, app, r, e = v1Ready()
  tryLoaded(h, app, r, e)
  app.handleIntents({ refineJudge = { version = e.version, verdict = 'valider' } })
  -- validée sans retouche : déjà dans la voiture ; une découverte tourne (relancée après l'essai)
  app.handleIntents({ rediscover = true })
  T.eq(app.discoveryState, 'running')
  app.handleIntents({ refineChoice = { version = e.version, lock = true } })
  T.ok(waitFor(h, function() return app.discoveryState == 'done' end))
  local m = app.memory[e.group .. '|' .. e.bucket]
  T.ok(m and m.locked and m.signature == e.signature, 'figée après la découverte : ' .. tostring(m and m.file))
  frames(h, 120)
  T.no(app.refine.active, 'pas de reprise toute seule')
  T.eq(app.perf.errors, 0)
end

tests['FL02 « Recommencer » après un départ par défaut : le setup par défaut revient (copie de sauvegarde inutile)'] = function()
  local h, app, r, e = v1Ready('default')
  T.ok(waitFor(h, function()
    return app.loadCheck == nil and app.discoveryState == 'done' and not (app.refine and app.refine.needsDiscovery)
  end))
  T.ok(app.loaded.quali and app.loaded.quali.name:find('SetupLab_Defaut', 1, true), 'départ par défaut chargé')
  local before = liveValues(app, h)
  local skipped = app.backupsSkipped or 0
  tryLoaded(h, app, r, e)
  T.eq(app.backupsSkipped, skipped + 1, 'copie inutile : la voiture avait le setup par défaut mis par SetupLab')
  local loads = #h.loadCalls
  app.handleIntents({ refineJudge = { version = e.version, verdict = 'écarter' } })
  T.eq(e.status, 'écartée', tostring(app.ui.message))
  T.eq(#h.loadCalls, loads + 1, 'un setup remis dans la voiture')
  T.ok(waitFor(h, function() return app.loadCheck == nil end))
  local same, name = sameValues(liveValues(app, h), before)
  T.ok(same, 'le setup par défaut revient, réglage ' .. tostring(name))
  T.eq(app.perf.errors, 0)
end

tests['FL03 réglage refusé puis version gardée chargée : le refus reste gardé pour les calculs suivants'] = function()
  local h, app, r, e = v1Ready()
  tryLoaded(h, app, r, e)
  local refused
  for _, g in ipairs(e.groups or {}) do
    for _, item in ipairs(g.items) do
      if refused == nil and app.keptCount(e) > 1 then
        refused = item
        app.handleIntents({ effect = { version = e.version, key = item.key, keep = false } })
      end
    end
  end
  T.ok(refused, 'au moins deux réglages changés')
  app.handleIntents({ refineJudge = { version = e.version, verdict = 'valider' } })
  T.ok(waitFor(h, function() return e.status == 'validée' or e.selectionError end, 1500), tostring(app.ui.message))
  T.no(e.selectionError, tostring(e.selectionError))
  T.ok(waitFor(h, function()
    return app.loadCheck == nil and app.discoveryState == 'done' and not (app.refine and app.refine.needsDiscovery)
  end))
  local any = false
  for _, pin in pairs(app.pins.quali) do any = any or pin.refused == true end
  T.ok(any, 'réglage refusé toujours gardé')
  T.eq(app.perf.errors, 0)
end

tests['FL04 version validée puis « Recommencer » : plus de question « continuer ou figer » en suspens'] = function()
  local h, app, r, e = v1Ready()
  tryLoaded(h, app, r, e)
  app.handleIntents({ refineJudge = { version = e.version, verdict = 'valider' } })
  T.eq(r.choice, e.version)
  app.handleIntents({ refineJudge = { version = e.version, verdict = 'écarter' } })
  T.eq(r.choice, nil, 'question levée')
  T.eq(app.perf.errors, 0)
end

-- Deuxième relecture (nuit du 02 au 03/11/2026) : défauts reproduits par le relecteur, corrigés.
local function settled(h, app)
  return waitFor(h, function()
    return app.loadCheck == nil and app.discoveryState == 'done' and not (app.refine and app.refine.needsDiscovery)
  end)
end

tests['FL05 « Recommencer » pendant une découverte : le setup d\'avant revient quand même'] = function()
  local h, app, r, e = v1Ready()
  local before = liveValues(app, h)
  tryLoaded(h, app, r, e)
  T.ok(settled(h, app))
  app.handleIntents({ rediscover = true })
  T.eq(app.discoveryState, 'running')
  local loads = #h.loadCalls
  app.handleIntents({ refineJudge = { version = e.version, verdict = 'écarter' } })
  T.eq(#h.loadCalls, loads + 1, 'rechargé pendant la découverte : ' .. tostring(app.ui.message))
  T.ok(waitFor(h, function() return app.loadCheck == nil end))
  local same, name = sameValues(liveValues(app, h), before)
  T.ok(same, 'setup d\'avant revenu, réglage ' .. tostring(name))
  T.eq(app.perf.errors, 0)
end

tests['FL06 répartition de freinage refusée puis « Valider » : la version gardée est rechargée'] = function()
  local h, app, r, e = v1Ready()
  tryLoaded(h, app, r, e)
  T.ok(settled(h, app))
  local trialBias = liveValues(app, h).FRONT_BIAS
  app.handleIntents({ effect = { version = e.version, key = 'brakeBias', keep = false } })
  local loads = #h.loadCalls
  app.handleIntents({ refineJudge = { version = e.version, verdict = 'valider' } })
  T.ok(waitFor(h, function() return e.status == 'validée' or e.selectionError end, 1500), tostring(app.ui.message))
  T.no(e.selectionError, tostring(e.selectionError))
  T.eq(e.status, 'validée', tostring(app.ui.message))
  local keptBias = app.setupValues(e.text).FRONT_BIAS
  if keptBias ~= trialBias then
    T.eq(#h.loadCalls, loads + 1, 'version gardée rechargée')
    T.ok(waitFor(h, function() return app.loadCheck == nil end))
    T.eq(liveValues(app, h).FRONT_BIAS, keptBias, 'répartition d\'avant revenue')
  end
  T.eq(app.perf.errors, 0)
end

tests['FL07 « Valider sans essai » puis « Recommencer » : le setup d\'avant revient'] = function()
  local h, app, r, e = v1Ready()
  local before = liveValues(app, h)
  app.handleIntents({ refineJudge = { version = e.version, verdict = 'valider' } })
  T.ok(settled(h, app))
  T.eq(r.driven, e.version, 'validée et dans la voiture')
  app.handleIntents({ refineJudge = { version = e.version, verdict = 'écarter' } })
  T.ok(waitFor(h, function() return app.loadCheck == nil end))
  local same, name = sameValues(liveValues(app, h), before)
  T.ok(same, 'setup d\'avant revenu, réglage ' .. tostring(name))
  T.eq(app.perf.errors, 0)
end

tests['FL08 retouche à la main : gardée par la version suivante, et encore après son chargement'] = function()
  local h, app, r, e = v1Ready()
  tryLoaded(h, app, r, e)
  app.handleIntents({ refineJudge = { version = e.version, verdict = 'valider' } })
  T.ok(settled(h, app))
  local sp
  for _, s in ipairs(h.spinners) do
    if sp == nil and app.discovery.space.members[s.name] and s.name ~= 'FUEL' then sp = s end
  end
  sp.value = sp.value + ((sp.value + (sp.step or 1) <= sp.max) and (sp.step or 1) or -(sp.step or 1))
  local tweak = sp.value
  app.handleIntents({ rediscover = true })
  T.ok(waitFor(h, function() return app.discoveryState == 'done' end))
  T.ok(app.pins.quali[sp.name], 'retouche gardée')
  app.handleIntents({ refineChoice = { version = e.version } })
  r.forceNext = true
  T.ok(waitFor(h, function() return r.version >= 2 and r.phase == 'tours' end), 'v2')
  local e2
  for i = #r.history, 1, -1 do
    if r.history[i].version == 2 then e2 = r.history[i] end
  end
  T.ok(e2, 'v2')
  T.eq(app.setupValues(e2.text)[sp.name], tweak, 'v2 garde la retouche')
  h.car.isInPit, h.car.isInPitlane, h.car.speedMs = true, true, 0
  frames(h, 2)
  app.handleIntents({ refineJudge = { version = 2, verdict = 'essayer' } })
  T.ok(settled(h, app))
  T.ok(app.pins.quali[sp.name], 'retouche toujours gardée après le chargement de v2')
  T.eq(app.perf.errors, 0)
end

-- Tranche 5 (décision de Vincent du 02/11/2026) : un setup de SetupLab chargé depuis le menu d'AC devient la référence,
-- sans retouches.
tests['PN05 retouche gardée, puis un setup de SetupLab rechargé depuis le menu d\'AC : retouches libérées'] = function()
  local h, app, r, e = v1Ready()
  tryLoaded(h, app, r, e)
  app.handleIntents({ refineJudge = { version = e.version, verdict = 'valider' } })
  T.eq(e.status, 'validée', tostring(app.ui.message))
  T.ok(waitFor(h, function() return app.loadCheck == nil and app.discoveryState == 'done' end))
  -- retouche à la main : gardée
  local sp = h.spinners[1]
  local was = sp.value
  sp.value = sp.value + ((sp.value + (sp.step or 1) <= sp.max) and (sp.step or 1) or -(sp.step or 1))
  app.handleIntents({ rediscover = true })
  T.ok(waitFor(h, function() return app.discoveryState == 'done' end))
  T.ok(app.pins.quali[sp.name], 'retouche gardée')
  -- le fichier de v1 rechargé depuis le menu d'AC (mêmes valeurs) : il redevient la référence, sans retouches
  sp.value = was
  app.handleIntents({ rediscover = true })
  T.ok(waitFor(h, function() return app.discoveryState == 'done' end))
  T.eq(next(app.pins.quali), nil, 'retouches libérées')
  T.eq(app.loaded.quali and app.loaded.quali.name, e.file, 'référence : le fichier de v1')
  T.eq(app.perf.errors, 0)
end

return tests
