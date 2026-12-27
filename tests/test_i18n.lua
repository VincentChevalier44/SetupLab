-- Interface en anglais (décision de Vincent du 26/10/2026 : « il faut absolument tout traduire, les menus, toute
-- l'application complète ainsi que les tooltips explicatifs ») : les parcours principaux rejoués en anglais, toutes les
-- infobulles survolées et toutes les sections ouvertes ; chaque texte affiché resté en français est un oubli du
-- dictionnaire (tests/tools/lang_en.py). Aussi : les annonces à l'écran, l'overlay et la fenêtre de diagnostic.
local T = require('t')
local Config = require('src/config')
local L = require('src/i18n')
local CarModel = require('src/car_model')
local Sim = require('src/laptime_sim')
local Fake = require('fakehost')

local TRUTH = { mu = 0.96, power = 0.98, drag = 1.02, lift = 1.0, brake = 1.0 }
local function store(lang)
  return 'setuplab-store 1|settings#refineMinLaps=0|settings#language=s:' .. lang
end

local tests = {}

-- lang : langue de l'interface (anglais par défaut ; espagnol, italien, allemand depuis le 23/12/2026)
local function boot(carId, session, lang)
  local h = Fake.new({ car = require('fixtures/cars/' .. (carId or 'lamborghini_huracan_gt3_evo2')),
    track = require('fixtures/tracks/monza'), stored = { ['setuplab:data'] = store(lang or 'en') }, lang = lang or 'en',
    skin = true })
  h.sim.raceSessionType = session or 2
  h.hover, h.openSections = true, true
  h.shown = {}
  local function capture(text) h.shown[#h.shown + 1] = text end
  local text, wrapped, colored = h.ui.text, h.ui.textWrapped, h.ui.textColored
  h.ui.text = function(s) capture(s); return text(s) end
  h.ui.textWrapped = function(s) capture(s); return wrapped(s) end
  h.ui.textColored = function(s, c) capture(s); return colored(s, c) end
  Fake.install(h)
  assert(loadfile(PY.appDir .. '/SetupLab.lua'))()
  local app = rawget(_G, 'SETUPLAB').app
  app.utcOffset = function() return 7200 end
  app.settings.optBudgetEvalsQ, app.settings.optBudgetEvalsC = 60, 20
  return h, app
end

local function frames(h, n, profile)
  for _ = 1, n do
    if profile then
      h.car.isInPit, h.car.isInPitlane = false, false
      Fake.drive(h, profile, 1 / 60)
    end
    h.sim.time = h.sim.time + 1000 / 60
    script.SETUPLAB__UPDATE(1 / 60)
    script.SETUPLAB__MAIN(1 / 60)
  end
end

-- Une image de chaque fenêtre (principale, overlay, diagnostic), chaque onglet de la fenêtre principale.
local TABS = { 'Tour rapide', 'Course', 'Mémoire', 'Mesure', 'Réglages', 'Capacités', 'Aide' }
local function render(h)
  h.sim.time = h.sim.time + 1000 / 60
  script.SETUPLAB__UPDATE(1 / 60)
  for _, tab in ipairs(TABS) do
    h.tab = tab
    script.SETUPLAB__MAIN(1 / 60)
  end
  h.tab = 'Tour rapide'
  script.SETUPLAB__MAIN(1 / 60)
  h.tab = nil
  script.SETUPLAB__OVERLAY(1 / 60)
  script.SETUPLAB__DEBUG(1 / 60)
end

local function waitFor(h, predicate, maxFrames, profile)
  for i = 1, maxFrames or 60000 do
    frames(h, 1, profile)
    if predicate() then return i end
  end
  return nil
end

local function spinner(h, name)
  for _, sp in ipairs(h.spinners) do
    if sp.name == name then return sp end
  end
  return nil
end

local function drivenProfile(h, app)
  local d = app.discovery
  local fuel = spinner(h, 'FUEL') and spinner(h, 'FUEL').value or 30
  local setup = app.physicalSetup(d, nil, nil)
  setup.fuel = fuel
  local compound = d.carBase.compounds[setup.compound]
  local temp = CarModel.operatingTemp(compound.front)
  for w = 0, 3 do
    h.car.wheels[w].tyreCoreTemperature = temp
    h.car.wheels[w].tyrePressure = CarModel.hotPressure(w < 2 and setup.pressureF or setup.pressureR, d.conditions.airTemp, temp)
    h.car.wheels[w].tyreVirtualKM = 0.5
  end
  h.car.fuel = fuel
  local conditions = { airTemp = d.conditions.airTemp, roadGrip = d.conditions.roadGrip, surfaceGrip = d.conditions.surfaceGrip,
    factors = TRUTH }
  local eff = assert(CarModel.configure(d.carBase, setup, conditions))
  local result, buf = Sim.run(d.trackModel, eff, nil)
  local profile = { p = {}, v = {}, time = result.time }
  for k = 1, d.trackModel.n do profile.p[k], profile.v[k] = d.trackModel.p[k], buf.v[k] end
  profile.p[#profile.p + 1], profile.v[#profile.v + 1] = 1, buf.v[1]
  return profile
end

local function stop(h)
  h.car.isInPit, h.car.isInPitlane, h.car.speedMs = true, true, 0
  h.driver = nil
end

local function load(h, app, kind)
  stop(h)
  frames(h, 1)
  app.handleIntents({ load = kind or 'quali' })
  render(h)
  T.ok(waitFor(h, function() return app.loadCheck == nil end), 'chargement')
  render(h)
end

local function report(name)
  local residue = {}
  for s in pairs(L.unmatched or {}) do residue[#residue + 1] = s end
  table.sort(residue)
  for i, s in ipairs(residue) do PY.note(name .. ' tel quel ' .. i, s) end
  local list = {}
  for fr, out in pairs(L.misses) do list[#list + 1] = fr .. '  =>  ' .. out end
  table.sort(list)
  PY.note(name, #list .. ' texte(s) non traduit(s)')
  for i = 1, math.min(#list, 8000) do PY.note(name .. ' ' .. i, list[i]) end
  return #list
end

-- Parcours complet dans une langue : affinage, essai, tri, validation, overlay, mémoire, course, réglages ; renvoie le
-- nombre de textes non traduits.
local function fullFlow(lang, name)
  L.misses, L.unmatched = {}, {}
  L.reset()
  local h, app = boot(nil, nil, lang)
  T.eq(app.settings.language, lang)
  render(h)
  T.ok(waitFor(h, function() return app.discoveryState == 'done' end), 'discovery')
  app.settings.compoundChoice = app.discovery.compoundIndex
  render(h)
  -- départ (carte d'étape dessinée en anglais), affinage, version, essai, tri, validation
  app.handleIntents({ autoToggle = true })
  render(h)
  app.handleIntents({ start = 'mine' })
  T.ok(waitFor(h, function() return app.refine and app.refine.version >= 1 and app.refine.phase == 'tours' end), 'v1')
  render(h)
  local r = app.refine
  local e = r.history[#r.history]
  app.handleIntents({ refineJudge = { version = e.version, verdict = 'essayer' } })
  render(h)
  load(h, app)
  T.ok(waitFor(h, function() return not r.needsDiscovery and app.discoveryState == 'done' end))
  local profile = drivenProfile(h, app)
  T.ok(waitFor(h, function()
    local f = app.recorder.laps.family[e.family]
    return f ~= nil and f.count >= 1
  end, 150000, profile), 'a lap with the trial')
  render(h)
  stop(h)
  frames(h, 30)
  render(h)
  if e.groups[1] then app.handleIntents({ effect = { version = e.version, key = e.groups[1].key, keep = false } }) end
  render(h)
  app.handleIntents({ refineJudge = { version = e.version, verdict = 'valider' } })
  render(h)
  T.ok(waitFor(h, function() return e.status == 'validée' or (e.preview and e.preview.failed) end), 'validation')
  T.eq(e.status, 'validée', app.ui.message)
  T.ok(waitFor(h, function() return not app.loadCheck and app.discoveryState == 'done' end), 'chargement de la sélection')
  frames(h, 30)
  render(h)
  load(h, app)
  render(h)
  app.handleIntents({ refineLock = e.version })
  render(h)
  app.handleIntents({ memoryLock = { key = 'qualif|sec', locked = false } })
  render(h)
  -- course : garde, puis calcul
  app.handleIntents({ raceStart = true })
  render(h)
  T.ok(waitFor(h, function() return app.discoveryState == 'done' end), 'discovery before the race')
  Fake.raceReady(h, app, 12)
  app.handleIntents({ raceStart = true })
  T.ok(waitFor(h, function() return app.race and app.race.state ~= 'running' end), 'race ' .. tostring(app.ui.message))
  render(h)
  app.handleIntents({ raceSave = true })
  render(h)
  -- calcul à la main, enregistrement, mesure, rapport
  app.handleIntents({ qualiStart = true })
  T.ok(waitFor(h, function() return app.quali and app.quali.state ~= 'running' end), 'quali')
  render(h)
  app.handleIntents({ qualiSave = true })
  render(h)
  app.handleIntents({ validate = 'quali' })
  render(h)
  app.handleIntents({ calibrate = true })
  frames(h, 60)
  render(h)
  app.handleIntents({ saveCopy = true })
  render(h)
  -- pluie
  h.sim.rainWetness, h.sim.rainWater = 1, 0.6
  app.nextContextAt = 0
  frames(h, 2)
  app.handleIntents({ qualiStart = true })
  waitFor(h, function() return app.quali and app.quali.state ~= 'running' end)
  render(h)
  h.sim.rainWetness, h.sim.rainWater = 0, 0
  -- en ligne : inerte
  app.settings.onlineActive = false -- « Actif en ligne » décoché : pause en ligne
  h.sim.isOnlineRace = true
  app.nextContextAt = 0
  frames(h, 2)
  render(h)
  h.sim.isOnlineRace = false
  app.nextContextAt = 0
  frames(h, 2)
  render(h)
  if app.perf.errors > 0 then
    local Util = require('src/util')
    local seen = 0
    for _, e in ipairs(Util.logEntries(app.log)) do
      if e.level ~= 'INFO' and seen < 4 then
        seen = seen + 1
        PY.note(name .. ' erreur ' .. seen, e.code .. ' : ' .. e.text)
      end
    end
  end
  T.eq(app.perf.errors, 0)
  -- textes réellement affichés (dessinés sans passer par L.t compris) : aucun en français, aucun trou laissé
  -- noms des langues, écrits dans leur langue (en capitales sur les boutons), codes du badge (« DE »), et l'aide du
  -- badge qui les cite
  local bilingual = { CALIBRATION = true } -- code du journal (fenêtre Debug), le même dans toutes les langues
  for _, code in ipairs(L.LANGS) do
    bilingual[L.NAMES[code]] = true
    bilingual[code:upper()] = true
    bilingual[L.NAMES[code]:upper():gsub('ç', 'Ç'):gsub('ñ', 'Ñ')] = true
  end
  local seen, shown = {}, 0
  for _, s in ipairs(h.shown) do
    if type(s) == 'string' and not seen[s] and not bilingual[s] and not s:find('Langue', 1, true)
        and not s:find('English, Français, Español', 1, true)
        and (L.looksFrenchIn(lang, s) or s:find('{%d}') or s:find('%s', 1, true)) then
      seen[s] = true
      shown = shown + 1
      PY.note(name .. ' affiché ' .. shown, s)
    end
  end
  T.eq(shown, 0, 'textes affichés en français')
  -- mots français sans accent, que le détecteur ne voit pas (« glissement admis », 23/12/2026)
  local leftover = L.frenchWords(require('src/lang_' .. lang))
  for _, s in ipairs(h.shown) do
    local word = type(s) == 'string' and not seen[s] and not bilingual[s] and leftover(s) or nil
    if word then
      seen[s] = true
      shown = shown + 1
      PY.note(name .. ' mot français ' .. shown, word .. ' : ' .. s)
    end
  end
  T.eq(shown, 0, 'mots français affichés')
  local n = report(name)
  L.misses, L.unmatched = nil, nil
  return n, h, app
end

tests['EN01 parcours complet en anglais (affinage, essai, tri, validation, overlay, mémoire, course, réglages)'] = function()
  T.eq((fullFlow('en', 'EN01')), 0, 'tout est traduit')
end

-- Espagnol, italien, allemand (décision de Vincent du 23/12/2026) : le même parcours, rien en français ; les setups
-- enregistrés portent les mots de la langue (sans accents).
for _, item in ipairs({ { 'es', 'LG01' }, { 'it', 'LG02' }, { 'de', 'LG03' } }) do
  local lang, id = item[1], item[2]
  tests[id .. ' parcours complet en ' .. L.NAMES[lang] .. ' (affinage, essai, tri, validation, overlay, mémoire, course)'] =
      function()
    local n, h, app = fullFlow(lang, id)
    T.eq(n, 0, 'tout est traduit')
    local words = Config.fileWordsFor(lang)
    local named = false
    for path in pairs(h.written or {}) do
      local file = tostring(path):match('([^/\\]+)%.ini$')
      if file then
        if file:find('_' .. words.quali .. '_', 1, true) or file:find('_' .. words.race .. '_', 1, true) then named = true end
        T.ok(not file:find('[\128-\255]'), 'nom de fichier sans accent : ' .. file)
      end
    end
    T.ok(named, 'setup enregistré avec les mots de la langue (' .. words.quali .. ', ' .. words.race .. ')')
    T.eq(app.perf.errors, 0)
  end
end

tests['EN02 annonces à l\'écran et séance de course en anglais'] = function()
  L.misses, L.unmatched = {}, {}
  L.reset()
  local h, app = boot(nil, 3)
  T.ok(waitFor(h, function() return app.discoveryState == 'done' end), 'discovery')
  app.handleIntents({ autoToggle = true })
  frames(h, 60)
  render(h)
  local h2, app2 = boot()
  T.ok(waitFor(h2, function() return app2.discoveryState == 'done' end))
  app2.handleIntents({ start = 'mine' })
  T.ok(waitFor(h2, function() return app2.refine and app2.refine.version >= 1 end))
  render(h2)
  for _, m in ipairs(h2.messages or {}) do
    if L.looksFrench(m.title) then L.misses[m.title] = m.title end
    if L.looksFrench(m.description) then L.misses[m.description] = m.description end
  end
  -- mises en garde et échecs dits
  app2.discoveryState, app2.discoveryError = 'failed', 'simulated error'
  render(h2)
  T.eq(app.perf.errors + app2.perf.errors, 0)
  local n = report('EN02')
  L.misses, L.unmatched = nil, nil
  T.eq(n, 0, 'tout est traduit')
end

-- Coût en anglais (la langue par défaut) : interface, overlay et fenêtre de débogage dessinés pendant un calcul, textes
-- qui changent à chaque image (progression, journal) ; même budget que A02 hors calcul. Et un texte qu'aucun modèle ne
-- reconnaît (erreur de CSP, nom choisi) : traduit vite.
tests['EN03 coût de l\'interface en anglais pendant un calcul ; texte inconnu traduit vite'] = function()
  local h, app = boot()
  h.hover, h.openSections = false, false
  local function frame()
    h.sim.time = h.sim.time + 1000 / 60
    script.SETUPLAB__UPDATE(1 / 60)
    script.SETUPLAB__MAIN(1 / 60)
    script.SETUPLAB__OVERLAY(1 / 60)
    script.SETUPLAB__DEBUG(1 / 60)
  end
  for _ = 1, 60000 do
    frame()
    if app.discoveryState == 'done' then break end
  end
  app.settings.optBudgetEvalsQ = 5000
  app.handleIntents({ qualiStart = true })
  local costs = {}
  for i = 1, 600 do
    frame()
    if i > 100 then costs[#costs + 1] = app.perf.lastMs end
  end
  T.eq(app.quali.state, 'running', 'calcul en cours pendant la mesure')
  -- coût hors tranche : la frame moins la tranche de calcul
  local avg = app.perf.avgMs
  PY.note('EN03', string.format('coût moyen par frame en anglais %.3f ms (tranche comprise)', avg))
  app.handleIntents({ qualiCancel = true })
  -- tas gonflé par les tests précédents : un ramasse-miettes complet avant la mesure (comme A02)
  collectgarbage('collect')
  for _ = 1, 400 do frame() end
  PY.note('EN03 repos', string.format('coût moyen par frame en anglais, sans calcul : %.3f ms', app.perf.avgMs))
  -- à l'arrêt, plus aucune traduction recalculée : tout vient du cache (mesure exacte, sans horloge)
  L.recent = {}
  local before = L.computed
  for _ = 1, 120 do frame() end
  local seen = {}
  for i = 1, math.min(#L.recent, 12) do seen[#seen + 1] = L.recent[i] end
  PY.note('EN03 recalculs', (L.computed - before) .. ' en 120 images : ' .. table.concat(seen, ' | '))
  L.recent = nil
  T.ok(L.computed - before <= 12, (L.computed - before) .. ' traductions recalculées en 120 images, à l\'arrêt')
  T.ok(app.perf.avgMs < 0.4, 'coût moyen ' .. app.perf.avgMs .. ' ms')
  -- texte inconnu, long
  local unknown = string.rep('Erreur inattendue de CSP dans la fonction de lecture : valeur absente ; ', 6) .. 'fin.'
  L.reset()
  local started = PY.clock()
  for i = 1, 20 do L.t(unknown .. i) end
  local ms = (PY.clock() - started) * 1000 / 20
  PY.note('EN03 inconnu', string.format('%.3f ms par texte inconnu de %d caractères', ms, #unknown))
  T.ok(ms < 2, 'texte inconnu traduit en ' .. ms .. ' ms')
  T.eq(app.perf.errors, 0)
end

-- L.f avec une traduction qui change l'ordre des trous (« {1} ({2} lap{3}) ») : chaque trou à sa place, mis en forme selon
-- le format français.
tests['EN04 L.f : traduction réordonnée ({n}), trous mis en forme'] = function()
  local before = L.lang
  L.set('en')
  T.eq(L.f('%s (%s tour%s)', 'v2', 3, 's'), 'v2 (3 laps)')
  T.eq(L.f('%s (%s tour%s)%s', 'v2', 1, '', '.'), 'v2 (1 lap).')
  L.set('fr')
  T.eq(L.f('%s (%s tour%s)', 'v2', 3, 's'), 'v2 (3 tours)')
  L.set(before)
end

-- Badge de langue (décision de Vincent du 23/12/2026) : un clic ouvre la liste des cinq langues, un clic sur une langue
-- la choisit et ferme la liste ; RÉGLAGES : cinq boutons, à la ligne dans une fenêtre étroite ; en espagnol, la ligne
-- « traduction faite par IA » est dite.
tests['LG04 badge : liste des langues, choix, RÉGLAGES (5 boutons, ligne IA)'] = function()
  local h, app = boot(nil, nil, 'en')
  T.ok(waitFor(h, function() return app.discoveryState == 'done' end), 'discovery')
  h.hover = false
  h.click = '###lang_toggle'
  frames(h, 1)
  T.eq(app.ui.langMenu, true, 'liste ouverte')
  frames(h, 1)
  T.eq(app.ui.langMenu, true, 'liste toujours ouverte')
  h.click = '###lang_pick_de'
  frames(h, 2)
  T.eq(app.settings.language, 'de', 'allemand choisi dans la liste')
  T.eq(app.ui.langMenu, nil, 'liste fermée')
  -- clic ailleurs : la liste se ferme sans rien changer
  h.click = '###lang_toggle'
  frames(h, 1)
  h.click = '###lang_close'
  frames(h, 2)
  T.eq(app.ui.langMenu, nil, 'liste fermée par un clic ailleurs')
  T.eq(app.settings.language, 'de')
  -- RÉGLAGES, fenêtre étroite : un bouton par langue ; en espagnol, la ligne IA
  h.click = '###lang_es'
  h.tab = 'Réglages'
  h.width = 390
  frames(h, 3) -- onglet, clic, réglage appliqué
  T.eq(app.settings.language, 'es', 'espagnol choisi dans RÉGLAGES')
  h.shown = {}
  frames(h, 1)
  local note = L.t(Config.languageMachine)
  T.ok(note ~= Config.languageMachine, 'ligne IA traduite : ' .. note)
  local shown = false
  for _, s in ipairs(h.shown) do
    if type(s) == 'string' and s:find(note, 1, true) then shown = true end
  end
  T.ok(shown, 'ligne IA affichée dans RÉGLAGES : ' .. note)
  -- en anglais, pas de ligne IA
  h.click = '###lang_en'
  frames(h, 2)
  h.shown = {}
  frames(h, 1)
  for _, s in ipairs(h.shown) do
    T.ok(type(s) ~= 'string' or not s:find(L.en(Config.languageMachine), 1, true), 'pas de ligne IA en anglais')
  end
  h.tab = nil
  T.eq(app.perf.errors, 0)
end

-- Moteur : dictionnaire chargé à la demande, texte dans une autre langue que celle choisie (L.to), modèle réordonné,
-- détection du français propre à chaque langue.
tests['LG05 moteur : langue à la demande, L.to, détection du français par langue'] = function()
  local before = L.lang
  L.set('es')
  T.eq(L.lang, 'es')
  T.eq(L.t('Langue'), require('src/lang_es')['Langue'])
  T.eq(L.to('de', 'Langue'), require('src/lang_de')['Langue'])
  T.eq(L.t('Langue'), require('src/lang_es')['Langue'], 'langue choisie inchangée après L.to')
  T.eq(L.to('fr', 'Langue'), 'Langue')
  T.eq(L.en('Langue'), 'Language')
  L.set('xx')
  T.eq(L.lang, 'en', 'langue inconnue : anglais')
  T.ok(not L.looksFrenchIn('es', 'Presión de los neumáticos: la delantera baja un poco'))
  T.ok(L.looksFrenchIn('es', 'Pression des pneus plus basse'))
  T.ok(not L.looksFrenchIn('it', 'La pressione delle gomme è più bassa, più grip in curva'))
  T.ok(L.looksFrenchIn('it', 'Réglage conservé'))
  T.ok(not L.looksFrenchIn('de', 'Druck des Reifens vorne: höher, mehr Grip in der Kurve'))
  T.ok(L.looksFrenchIn('de', 'Réglage avant'))
  -- mots français sans accent : vus par le vocabulaire, donc le bon découpage de la phrase est retenu ; un chemin n'y compte pas
  for _, lang in ipairs({ 'es', 'it', 'de' }) do
    local french = L.frenchWords(require('src/lang_' .. lang))
    local out = L.to(lang, '25/26 lues ; échecs : coast.lut (échec : vide, brut : illisible)')
    T.ok(not out:find('illisible', 1, true) and not out:find('échec', 1, true), lang .. ' : ' .. out)
    T.eq(french('glissement 0.12'), 'glissement')
    T.eq(french('C:/Users/glissement/illisible.ini'), nil, 'chemin')
  end
  -- chaque dictionnaire a les clés de l'anglais
  local en = require('src/lang_en')
  for _, lang in ipairs({ 'es', 'it', 'de' }) do
    local d, missing = require('src/lang_' .. lang), 0
    for k in pairs(en) do
      if d[k] == nil then missing = missing + 1 end
    end
    T.eq(missing, 0, lang .. ' : textes sans traduction')
  end
  L.set(before)
end

-- Explications calculées à la demande (23/12/2026) : un calcul fait en français, puis la langue changée ; chaque
-- explication dite dans une autre langue porte les mêmes nombres que la française (ordre des trous libre), et deux
-- demandes de suite donnent le même texte.
tests['LG06 explications à la demande : mêmes nombres dans chaque langue après un calcul en français'] = function()
  local Explain = require('src/explain')
  local h, app = boot(nil, nil, 'fr')
  T.ok(waitFor(h, function() return app.discoveryState == 'done' end), 'discovery')
  app.handleIntents({ qualiStart = true })
  T.ok(waitFor(h, function() return app.quali and app.quali.state ~= 'running' end), 'quali')
  local changes = app.quali.result and app.quali.result.changes or {}
  T.ok(#changes > 0, 'réglages proposés')
  local function numbers(s)
    local list = {}
    for d in tostring(s):gmatch('%d+') do list[#list + 1] = d end
    table.sort(list)
    return table.concat(list, ' ')
  end
  local before = L.lang
  for _, lang in ipairs({ 'en', 'es', 'it', 'de' }) do
    L.set(lang)
    for _, c in ipairs(changes) do
      local text = Explain.text(c, lang)
      T.ok(type(text) == 'string' and text ~= '' and text ~= c.explanation, lang .. ' : explication traduite')
      T.eq(numbers(text), numbers(c.explanation), lang .. ' : mêmes nombres que « ' .. c.explanation .. ' »')
      T.ok(not L.looksFrenchIn(lang, text), lang .. ' : rien en français : ' .. text)
      T.eq(Explain.text(c, lang), text, lang .. ' : même texte à la deuxième demande')
    end
  end
  L.set(before)
  T.eq(app.perf.errors, 0)
end

return tests
