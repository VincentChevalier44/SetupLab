-- Felpax (Overtake, 27/12/2026) : « Cannot load: missing for this car: COMPOUND. » CSP donne le composé comme un cran nommé
-- COMPOUND, le fichier de setup le nomme [TYRES] : le contrôle avant chargement (2.0.6.1) comparait les deux noms tels quels.
local T = require('t')
local Util = require('src/util')
local Config = require('src/config')
local Fake = require('fakehost')

local tests = {}

local function load(h)
  Fake.install(h)
  assert(loadfile(PY.appDir .. '/SetupLab.lua'))()
  local app = rawget(_G, 'SETUPLAB').app
  -- horloge simulée : 1/60 s par image et 20 µs par lecture (délais de confirmation reproductibles)
  h.clockNow = 0
  app.clock = function()
    h.clockNow = h.clockNow + 2e-5
    return h.clockNow
  end
  h.texts = {}
  local text, wrapped, colored = h.ui.text, h.ui.textWrapped, h.ui.textColored
  h.ui.text = function(s) h.texts[#h.texts + 1] = s; return text(s) end
  h.ui.textWrapped = function(s) h.texts[#h.texts + 1] = s; return wrapped(s) end
  h.ui.textColored = function(s, c) h.texts[#h.texts + 1] = s; return colored(s, c) end
  return app
end

local function frame(h)
  h.texts = {}
  h.clockNow = (h.clockNow or 0) + 1 / 60
  h.sim.time = h.sim.time + 1000 / 60
  script.SETUPLAB__UPDATE(1 / 60)
  script.SETUPLAB__MAIN(1 / 60)
end

local function untilDone(h, app, predicate)
  for _ = 1, 200000 do
    frame(h)
    if predicate(app) then return true end
  end
  return false
end

local function shown(h, fragment)
  for _, text in ipairs(h.texts) do
    if text:find(fragment, 1, true) then return text end
  end
  return nil
end

local function backups(h)
  local n = 0
  for path in pairs(h.written) do
    if path:find(Config.exportBackupPrefix, 1, true) then n = n + 1 end
  end
  return n
end

-- Hôte au stand (voiture arrêtée, setup modifiable) ; setup qualification calculé puis enregistré.
local function ready(opts)
  local h = Fake.new({ car = require('fixtures/cars/lamborghini_huracan_gt3_evo2'), track = require('fixtures/tracks/monza'),
    loadNoApply = opts and opts.loadNoApply })
  if opts and opts.prepare then opts.prepare(h) end
  local app = load(h)
  T.ok(untilDone(h, app, function(a) return a.discoveryState == 'done' end))
  app.settings.optBudgetEvalsQ = 100
  h.click = 'Calculer le setup tour rapide'
  T.ok(untilDone(h, app, function(a) return a.quali and a.quali.state ~= 'running' end))
  T.eq(app.quali.state, 'done', tostring(app.quali.error))
  T.ok(#app.quali.result.changes > 0, 'setup proposé différent du setup actuel')
  h.click = 'Enregistrer le setup tour rapide'
  frame(h)
  T.ok(app.quali.saved and app.quali.saved.ok, 'setup enregistré')
  return h, app
end

-- Un clic sur « Charger » : le chargement part tout de suite (1.5.3, décision de Vincent du 02/11/2026 : plus de
-- confirmation en deux clics).
local function clickLoad(h)
  h.click = 'Charger le setup tour rapide dans la voiture'
  frame(h)
end

local function addCompound(h)
  local n = 0
  for _ in ipairs(h.spinners) do n = n + 1 end
  h.spinners[n + 1] = { name = 'COMPOUND', label = 'Tyres', min = 0, max = 3, step = 1, value = h.car.compoundIndex,
    defaultValue = 0, displayMultiplier = 1, units = '', showClicksMode = 0, visible = true, readOnly = false,
    items = nil }
end

tests['CO01 cran COMPOUND donné par CSP : le setup calculé se charge et le chargement est constaté'] = function()
  local h, app = ready({ prepare = addCompound })
  T.eq(app.setupProblem(h.written[app.quali.saved.path]), nil, 'fichier utilisable')
  clickLoad(h)
  T.eq(#h.loadCalls, 1, 'chargement parti : ' .. tostring(app.ui.message))
  T.ok(untilDone(h, app, function(a) return a.loadCheck == nil end), 'chargement constaté')
  T.contains(app.ui.message, 'chargé et vérifié dans la voiture')
end

-- Même contrôle, boîte nommée par ses libellés traduits (issue n° 3, CSP 0.3.1 : « 1er rapport » pour INTERNAL_GEAR_2) : du
-- cran lu par CSP au clic « Charger ».
tests['CO02 rapports nommés « 1er rapport » par CSP : le setup calculé se charge et le chargement est constaté'] = function()
  local Datasource = require('src/datasource')
  Datasource.resetLocaleNames()
  local seen = 0
  local h, app = ready({ prepare = function(h)
    h.ac.FolderID.Root = 77
    local getFolder = h.ac.getFolder
    h.ac.getFolder = function(id) if id == 77 then return 'C:/AC' end return getFolder(id) end
    h.written['C:/AC/system/locales/setup/fr.ini'] =
      '[SETUP]\nINTERNAL_GEAR_2=1er rapport\nINTERNAL_GEAR_3=2eme rapport\nINTERNAL_FINAL_RATIO=Finale\n'
    h.written['C:/AC/system/locales/setup/en.ini'] = '[SETUP]\nINTERNAL_GEAR_2=\n'
    h.sectionNames = { ['1er rapport'] = 'INTERNAL_GEAR_2', ['2eme rapport'] = 'INTERNAL_GEAR_3', Finale = 'FINAL_RATIO' }
    local labels = { GEAR_1 = '1er rapport', GEAR_2 = '2eme rapport', FINAL_GEAR_RATIO = 'Finale' }
    for _, sp in ipairs(h.spinners) do
      if labels[sp.name] then sp.name, seen = labels[sp.name], seen + 1 end
    end
  end })
  T.eq(seen, 3, 'la voiture d\'essai a une boîte réglable')
  T.eq(app.setupProblem(h.written[app.quali.saved.path]), nil, 'fichier utilisable')
  clickLoad(h)
  T.eq(#h.loadCalls, 1, 'chargement parti : ' .. tostring(app.ui.message))
  T.ok(untilDone(h, app, function(a) return a.loadCheck == nil end), 'chargement constaté')
  T.contains(app.ui.message, 'chargé et vérifié dans la voiture')
  -- un réglage vraiment absent reste refusé
  local spinners = app.discovery.setup.spinners
  spinners[#spinners + 1] = { name = 'INVENTE', value = 0, min = 0, max = 1 }
  T.contains(tostring(app.setupProblem(h.written[app.quali.saved.path])), 'INVENTE')
  Datasource.resetLocaleNames()
end

-- Gomme changée par le setup proposé : la signature attendue suit [TYRES], comme le cran COMPOUND relu dans la voiture.
tests['CO03 cran COMPOUND : setup avec une autre gomme chargé et constaté, setup en cours jugé cohérent'] = function()
  local h, app = ready({ prepare = function(h)
    addCompound(h)
  end })
  T.eq(#app.discovery.setup.comparison.missingEditable, 0,
    'absents : ' .. table.concat(app.discovery.setup.comparison.missingEditable, ', '))
  T.ok(app.discovery.setup.comparison.consistent, 'crans et fichier cohérents')
  local other
  for _, c in ipairs(app.discovery.carBase.compounds) do if c.index ~= h.car.compoundIndex then other = c.index break end end
  T.ok(other ~= nil, 'la voiture d\'essai a une autre gomme')
  app.settings.compoundChoice = other
  h.click = 'Recalculer le setup tour rapide'
  frame(h)
  if app.quali.state ~= 'running' then h.click = 'Calculer le setup tour rapide' frame(h) end
  T.ok(untilDone(h, app, function(a) return a.quali and a.quali.state ~= 'running' end))
  h.click = 'Enregistrer le setup tour rapide'
  frame(h)
  T.contains(h.written[app.quali.saved.path], '[TYRES]\nVALUE=' .. other)
  clickLoad(h)
  T.eq(#h.loadCalls, 1, 'chargement parti : ' .. tostring(app.ui.message))
  T.ok(untilDone(h, app, function(a) return a.loadCheck == nil end), 'chargement constaté')
  T.eq(h.car.compoundIndex, other)
  T.contains(app.ui.message, 'chargé et vérifié dans la voiture')
  -- le setup relu dans la voiture est reconnu comme ce fichier (tours et validation rattachés au bon setup)
  local signature, before = app.saved.quali.signature, app.discovery
  app.handleIntents({ rediscover = true })
  T.ok(untilDone(h, app, function(a) return a.discoveryState == 'done' and a.discovery ~= before end), 'nouvelle découverte')
  T.eq(app.discovery.signature, signature, 'signature du fichier = signature lue dans la voiture')
end

-- jouni (Overtake, 27/12/2026, bêta 2.0.7), capture : « settings missing for this car: COMPOUND, INTERNAL_GEAR_1,
-- INTERNAL_GEAR_2, INTERNAL_GEAR_3… (6) ». Dans les fichiers d'AC la première est [INTERNAL_GEAR_2] : chez lui, CSP compte
-- les vitesses à partir de 1. Le nom du rapport final n'est pas visible sur la capture : les deux écritures sont essayées.
-- Une valeur différente par vitesse : un décalage d'un rapport se voit.
local function gearbox(h, shift, final)
  addCompound(h)
  h.sectionNames = { [final] = 'FINAL_RATIO' }
  local count = 0
  for _, sp in ipairs(h.spinners) do
    local g = tonumber(sp.name:match('^GEAR_(%d+)$'))
    if g then
      count = count + 1
      sp.value = g
      sp.defaultValue = g
      if shift then sp.name = 'INTERNAL_GEAR_' .. (g + 1 - shift) end
      h.sectionNames[sp.name] = 'INTERNAL_GEAR_' .. (g + 1)
    elseif sp.name == 'FINAL_GEAR_RATIO' then
      if shift then sp.name = final else h.sectionNames[sp.name] = 'FINAL_RATIO' end
    end
  end
  T.eq(count, 6, 'la voiture d\'essai a six vitesses réglables')
end

local function sections(text)
  local out = {}
  for name, value in text:gmatch('%[([%w_]+)%]%s*VALUE=(%-?%d+)') do out[name] = tonumber(value) end
  return out
end

-- Setup proposé, enregistré, chargé et constaté. Renvoie les sections du fichier et les crans relus dans la voiture.
local function throughGame(shift, final)
  local h, app = ready({ prepare = function(h) gearbox(h, shift, final) end })
  T.ok(app.discovery.setup.comparison.consistent, 'crans et fichier cohérents')
  local path = app.quali.saved.path
  T.eq(app.setupProblem(h.written[path]), nil, 'fichier utilisable')
  clickLoad(h)
  T.eq(#h.loadCalls, 1, 'chargement parti : ' .. tostring(app.ui.message))
  T.ok(untilDone(h, app, function(a) return a.loadCheck == nil end), 'chargement constaté')
  T.contains(app.ui.message, 'chargé et vérifié dans la voiture')
  local inCar = {}
  for _, sp in ipairs(h.spinners) do inCar[sp.name] = sp.value end
  return sections(h.written[path]), inCar, h, app
end

for id, final in pairs({ JO01 = 'FINAL_RATIO', JO02 = 'INTERNAL_FINAL_RATIO' }) do
  tests[id .. ' vitesses comptées à partir de 1 par CSP (' .. final .. ') : mêmes rapports dans le fichier et la voiture'] = function()
    local usual = throughGame(nil, final)
    local file, inCar, _, app = throughGame(1, final)
    for name, value in pairs(usual) do T.eq(file[name], value, 'même setup qu\'avec les noms habituels, ' .. name) end
    for name in pairs(file) do T.ok(usual[name] ~= nil, 'section en trop : ' .. name) end
    T.eq(file.INTERNAL_GEAR_1, nil, 'le point mort n\'a pas de section')
    for n = 1, 6 do T.eq(inCar['INTERNAL_GEAR_' .. n], file['INTERNAL_GEAR_' .. (n + 1)], 'vitesse ' .. n) end
    T.eq(inCar[final], file.FINAL_RATIO)
    -- le rapport de diagnostic garde le nom donné par CSP
    local report = require('src/caps').buildReport({ appVersion = 'x', milestone = 'y', date = 'z' }, app.discovery, {})
    T.contains(report, 'INTERNAL_GEAR_1')
  end
end

tests['JO03 noms du fichier (INTERNAL_GEAR_2 = première) : inchangé'] = function()
  local usual = throughGame(nil, 'FINAL_RATIO')
  local file, inCar = throughGame(0, 'FINAL_RATIO')
  for name, value in pairs(usual) do T.eq(file[name], value, name) end
  for n = 2, 7 do T.eq(inCar['INTERNAL_GEAR_' .. n], file['INTERNAL_GEAR_' .. n], 'vitesse ' .. (n - 1)) end
end

-- Rien ne se charge si la copie du setup donnée par CSP contredit cette numérotation.
tests['JO04 vitesses comptées à partir de 1, copie de CSP différente : enregistrement refusé, rien de chargé'] = function()
  local h = Fake.new({ car = require('fixtures/cars/lamborghini_huracan_gt3_evo2'), track = require('fixtures/tracks/monza') })
  gearbox(h, 1, 'FINAL_RATIO')
  h.opts.setupMismatch = 'INTERNAL_GEAR_2'
  local app = load(h)
  T.ok(untilDone(h, app, function(a) return a.discoveryState == 'done' end))
  T.no(app.discovery.setup.comparison.consistent, 'écart vu')
  app.settings.optBudgetEvalsQ = 100
  h.click = 'Calculer le setup tour rapide'
  T.ok(untilDone(h, app, function(a) return a.quali and a.quali.state ~= 'running' end))
  h.click = 'Enregistrer le setup tour rapide'
  frame(h)
  clickLoad(h)
  T.eq(#h.loadCalls, 0, 'rien de chargé')
end

-- Copie de CSP vide (issue n° 3) : la numérotation doit être confirmée par setup.ini, sinon le setup reste illisible.
local function blank(change)
  local h = Fake.new({ car = require('fixtures/cars/lamborghini_huracan_gt3_evo2'), track = require('fixtures/tracks/monza') })
  gearbox(h, 1, 'FINAL_RATIO')
  if change then change(h) end
  h.ac.stringifyCurrentSetup = function() return '' end
  local app = load(h)
  T.ok(untilDone(h, app, function(a) return a.discoveryState == 'done' end))
  return app.discovery.setup, app
end

tests['JO05 copie vide, vitesses comptées à partir de 1 : reconstruites si setup.ini a les mêmes, refusées sinon'] = function()
  local s = blank()
  T.ok(s.textRebuilt, 'reconstruit : ' .. tostring(s.rebuildReason))
  local file = sections(s.text)
  for n = 1, 6 do T.eq(file['INTERNAL_GEAR_' .. (n + 1)], n, 'vitesse ' .. n) end
  T.eq(file.INTERNAL_GEAR_1, nil)
  -- une vitesse de moins que dans setup.ini : rien ne confirme la numérotation
  local less, app = blank(function(h)
    for i = #h.spinners, 1, -1 do if h.spinners[i].name == 'INTERNAL_GEAR_6' then table.remove(h.spinners, i) end end
  end)
  T.no(less.textRebuilt, 'pas de fichier deviné')
  T.contains(tostring(less.rebuildReason), 'INTERNAL_GEAR_1')
  T.eq(app.currentSetupText(), nil, 'setup en cours illisible')
end

tests['JO06 numérotation des vitesses : décidée sur la liste entière'] = function()
  local Id = require('src/setup_identity')
  local function names(...) local out = {} for i, n in ipairs({ ... }) do out[i] = { name = n } end return out end
  T.ok(Id.gearsFromOne(names('FUEL', 'INTERNAL_GEAR_2', 'INTERNAL_GEAR_1')))
  T.no(Id.gearsFromOne(names('FUEL', 'INTERNAL_GEAR_2', 'INTERNAL_GEAR_3')))
  T.no(Id.gearsFromOne(names('INTERNAL_GEAR_1', 'GEAR_1')), 'les deux écritures à la fois : rien de décidé')
  T.no(Id.gearsFromOne({ {}, { name = 3 }, false }))
  T.eq(Id.spinnerKey('INTERNAL_GEAR_2', true), 'GEAR_2')
  T.eq(Id.spinnerKey('INTERNAL_GEAR_2', false), 'GEAR_1')
  T.eq(Id.spinnerKey('COMPOUND', true), 'TYRES')
  T.eq(Id.spinnerKey('Neutre', true, { Neutre = 'INTERNAL_GEAR_1' }), 'INTERNAL_GEAR_1', 'libellé traduit : règle des fichiers d\'AC')
  T.eq(Id.key('INTERNAL_GEAR_2'), 'GEAR_1', 'les sections des fichiers ne changent pas')
end

return tests
