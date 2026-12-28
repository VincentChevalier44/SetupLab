-- Mods courants refusés à tort par la bêta 2.0.7.1 (« cannot propose: invalid value ») : acog911 (27/12) et jouni (28/12/2026),
-- Overtake. Règle : ce que la voiture a déjà, et ce que CSP met dans sa propre copie du setup, n'est jamais une raison de refuser.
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


local function complete(change)
  local h, app = ready({ prepare = change })
  clickLoad(h)
  T.eq(#h.loadCalls, 1, 'chargement parti : ' .. tostring(app.ui.message))
  T.ok(untilDone(h, app, function(a) return a.loadCheck == nil end), 'chargement constaté')
  T.contains(app.ui.message, 'chargé et vérifié dans la voiture')
  return h, app
end

local function toe(lo, hi, step, value)
  return function(h)
    for _, sp in ipairs(h.spinners) do
      if sp.name:match('^TOE_OUT_') then sp.min, sp.max, sp.step, sp.value, sp.defaultValue = lo, hi, step, value, value end
    end
  end
end

local function section(text, name) return tonumber(text:match('%[' .. name .. '%]%s*VALUE=(%-?%d+)')) end

-- jouni (Overtake, 28/12/2026) : pincement de -180 à 180 par pas de 5, valeur d'origine -13
tests['GR01 valeur d\'origine hors de la grille du mod : proposé, enregistré, chargé, valeur gardée'] = function()
  local h, app = complete(toe(-180, 180, 5, -13))
  T.eq(section(h.written[app.quali.saved.path], 'TOE_OUT_LF'), -13)
end

tests['GR02 valeur d\'origine hors des bornes du mod : proposé, enregistré, chargé, valeur gardée'] = function()
  local h, app = complete(toe(0, 30, 1, -4))
  T.eq(section(h.written[app.quali.saved.path], 'TOE_OUT_LF'), -4)
end

-- mod à physique étendue de l'installation de Vincent : 2 343 sections, réglages courants à la fin de la liste
local function crowd(count)
  return function(h)
    local usual = h.spinners
    h.spinners = {}
    for i = 1, count do
      h.spinners[i] = { name = 'STEER_JOINT_' .. i, label = 'x', min = 0, max = 9, step = 1, value = i % 10, defaultValue = 3,
        displayMultiplier = 1, units = '', showClicksMode = 0, visible = true, readOnly = false }
    end
    for _, sp in ipairs(usual) do h.spinners[#h.spinners + 1] = sp end
  end
end

tests['GR03 2 300 réglages inconnus avant les réglages courants : ceux-ci restent optimisés, setup chargé'] = function()
  local usual = select(2, complete())
  local h, app = complete(crowd(2300))
  local d = app.discovery
  T.eq(#d.setup.spinners, Config.K.maxSetupSpinners)
  T.eq(d.setup.spinnerTotal, #h.spinners)
  T.eq(#app.quali.result.changes, #usual.quali.result.changes, 'mêmes réglages proposés')
  local text = h.written[app.quali.saved.path]
  T.eq(section(text, 'STEER_JOINT_7'), 7)
  T.eq(section(text, 'STEER_JOINT_2299'), 9, 'réglage non gardé en mémoire : recopié tel quel')
  T.contains(require('src/caps').buildReport({ appVersion = 'x', milestone = 'y', date = 'z' }, d, {}), 'donnés par CSP')
end

-- CSP ne met pas toujours tous ses crans dans sa copie du setup, ou pas avec la même valeur : sa copie fait foi.
tests['GR04 réglage absent de la copie de CSP : ne bloque ni la proposition ni le chargement'] = function()
  local h, app = complete(function(h)
    h.spinners[#h.spinners + 1] = { name = 'CUSTOM_ITEM_5', label = 'x', min = 0, max = 9, step = 1, value = 3, defaultValue = 3,
      displayMultiplier = 1, units = '', showClicksMode = 0, visible = true, readOnly = false }
    local copy = h.ac.stringifyCurrentSetup
    h.ac.stringifyCurrentSetup = function(...) return (copy(...):gsub('%[CUSTOM_ITEM_5%]\nVALUE=%d+\n', '')) end
  end)
  T.eq(section(h.written[app.quali.saved.path], 'CUSTOM_ITEM_5'), nil)
  -- un réglage inconnu à la découverte reste refusé
  local spinners = app.discovery.setup.spinners
  spinners[#spinners + 1] = { name = 'INVENTE', value = 0, min = 0, max = 1 }
  T.contains(tostring(app.setupProblem(h.written[app.quali.saved.path])), 'INVENTE')
end

tests['GR05 cran différent de la copie de CSP dès la découverte : valeur de la copie gardée, rien de bloqué'] = function()
  local h, app = ready({ prepare = function(h) h.opts.setupMismatch = 'TOE_OUT_LF' end })
  T.no(app.discovery.setup.comparison.consistent)
  local copy = section(h.ac.stringifyCurrentSetup(true, false), 'TOE_OUT_LF')
  T.eq(section(h.written[app.quali.saved.path], 'TOE_OUT_LF'), copy)
  T.eq(app.setupProblem(h.written[app.quali.saved.path]), nil)
end

tests['GR06 même cran donné deux fois par CSP : chargement constaté'] = function()
  complete(function(h)
    local copy = {}
    for k, v in pairs(h.spinners[1]) do copy[k] = v end
    copy.name = 'CUSTOM_TWICE' copy.value, copy.defaultValue, copy.min, copy.max, copy.step = 2, 2, 0, 9, 1
    h.spinners[#h.spinners + 1] = copy
    local get, plain = h.ac.getSetupSpinners, h.ac.stringifyCurrentSetup
    h.ac.getSetupSpinners = function()
      local out = {}
      for _, sp in ipairs(get()) do
        out[#out + 1] = sp
        if sp.name == 'CUSTOM_TWICE' then out[#out + 1] = sp end
      end
      return out
    end
    h.ac.stringifyCurrentSetup = plain
  end)
end

tests['GR07 texte libre d\'un setup partagé : jamais une raison de refuser les réglages'] = function()
  local Id = require('src/setup_identity')
  local v = Id.parse('[CAR]\nMODEL=a\n[WING_1]\nVALUE=3\n[ABOUT]\nAUTHOR=x\nDESCRIPTION=ligne 1\nligne 2 [sans clé\nVALUE=abc\nVALUE=2\n')
  T.ok(v, 'lu')
  T.eq(v.WING_1, 3)
  T.eq(v.ABOUT, nil)
  T.eq(Id.parse('[WING_1]\nn importe quoi\nVALUE=3\n'), nil, 'ailleurs : toujours refusé')
end

tests['GR08 plafonds : valeur montée admise, valeur au-delà refusée'] = function()
  local Id = require('src/setup_identity')
  local d = { car = { id = 'a' }, compoundIndex = 7, carBase = { compounds = { { index = 0 }, { index = 1 } } },
    carState = { ok = true, values = { maxFuel = 50, absModes = 4 } },
    setup = { spinners = { { name = 'FUEL', value = 60, min = 0, max = 60, step = 1 }, { name = 'ABS', value = 5, min = 0, max = 9, step = 1 } } } }
  T.no(Id.check('[FUEL]\nVALUE=60\n[ABS]\nVALUE=5\n[TYRES]\nVALUE=7\n', d))
  T.contains(tostring(Id.check('[FUEL]\nVALUE=55\n[ABS]\nVALUE=5\n', d)), 'FUEL')
  T.contains(tostring(Id.check('[FUEL]\nVALUE=40\n[ABS]\nVALUE=6\n', d)), 'ABS')
  T.contains(tostring(Id.check('[FUEL]\nVALUE=40\n[ABS]\nVALUE=2\n[TYRES]\nVALUE=9\n', d)), 'TYRES')
end

-- Message exact des joueurs : l'affinage calcule la v1, puis « proposition impossible : valeur invalide (…) ».
tests['GR09 affinage : la v1 est proposée et se charge avec un pincement d\'origine hors grille'] = function()
  local h = Fake.new({ car = require('fixtures/cars/lamborghini_huracan_gt3_evo2'), track = require('fixtures/tracks/monza') })
  toe(-180, 180, 5, -13)(h)
  local app = load(h)
  T.ok(untilDone(h, app, function(a) return a.discoveryState == 'done' end))
  app.settings.refineInstantFirst = true
  app.settings.optBudgetEvalsQ = 100
  app.handleIntents({ start = { kind = 'quali', mode = 'mine' } })
  local seen = nil
  untilDone(h, app, function(a)
    local r = a.refine
    if r and tostring(r.waiting or r.note or ''):find('impossible', 1, true) then seen = tostring(r.waiting or r.note) end
    return seen or (r and (r.version or 0) >= 1)
  end)
  T.eq(seen, nil, 'proposition')
  T.ok(app.refine and app.refine.version >= 1, 'v1 proposée : ' .. tostring(app.ui.message))
  local e = app.refine.history[#app.refine.history]
  app.handleIntents({ refineJudge = { version = e.version, verdict = 'essayer' } })
  T.ok(untilDone(h, app, function(a) return #h.loadCalls > 0 and a.loadCheck == nil end), 'essai chargé')
end

-- Vu en jeu le 28/12/2026 (CSP 0.3.2-preview81, voiture à 2 341 réglages) : copie vide avec les informations annexes, complète
-- sans elles. Aucune section [CAR] dans cette copie.
local function bareOnly(h)
  local copy = h.ac.stringifyCurrentSetup
  h.asked = { full = 0, bare = 0 }
  h.ac.stringifyCurrentSetup = function(meta, modified)
    h.asked[meta and 'full' or 'bare'] = h.asked[meta and 'full' or 'bare'] + 1
    if meta then return '' end
    return '\n' .. copy(true, modified):gsub('%[CAR%]\nMODEL=[^\n]*\n', ''):gsub('%[__EXT_PATCH%]\nVERSION=[^\n]*\n', '')
  end
end

tests['GR10 copie de CSP vide avec ses annexes, lue sans elles : 2 300 réglages, rien de reconstruit ni de perdu'] = function()
  local h, app = complete(function(h) crowd(2300)(h) bareOnly(h) end)
  local s = app.discovery.setup
  T.no(s.textRebuilt, 'copie du jeu, pas une reconstruction')
  T.ok(s.textBare)
  local text = h.written[app.quali.saved.path]
  T.contains(text, '[CAR]\nMODEL=lamborghini_huracan_gt3_evo2')
  local count = 0
  for _ in text:gmatch('%[STEER_JOINT_%d+%]') do count = count + 1 end
  T.eq(count, 2300, 'tous les réglages dans le fichier')
  T.ok(h.asked.full <= 2, 'forme qui répond redemandée d\'abord : ' .. h.asked.full .. ' demandes vides')
  -- la forme complète revient (autre voiture, autre version) : reprise dès que l'autre ne répond plus
  h.ac.stringifyCurrentSetup = function(meta) return meta and '[CAR]\nMODEL=lamborghini_huracan_gt3_evo2\n[WING_1]\nVALUE=2\n' or '' end
  T.contains(app.currentSetupText(), 'WING_1')
end

-- Vu en jeu le 28/12/2026 : un réglage sur 2 341 (« Dummy Cam ») changé par le script de la voiture juste après le chargement.
local function scripted(name)
  return function(h)
    for i, n in ipairs({ 'CUSTOM_SCRIPT_ITEM_650290529', 'CUSTOM_SCRIPT_ITEM_7' }) do
      h.spinners[#h.spinners + 1] = { name = n, label = 'x', min = 0, max = 9, step = 1, value = 1 + i, defaultValue = 2,
        displayMultiplier = 1, units = '', showClicksMode = 0, visible = true, readOnly = false }
    end
    -- le script de la voiture agit juste après chaque chargement accepté, avant la lecture suivante
    local done = 0
    local function act()
      if #(h.loadCalls or {}) == done then return end
      done = #h.loadCalls
      for _, sp in ipairs(h.spinners) do if sp.name == name then sp.value = sp.value - 1 end end
    end
    for _, fn in ipairs({ 'getSetupSpinners', 'stringifyCurrentSetup' }) do
      local real = h.ac[fn]
      h.ac[fn] = function(...) act() return real(...) end
    end
  end
end

tests['GR11 réglage changé par le script de la voiture après le chargement : chargement constaté, même setup'] = function()
  local h, app = complete(scripted('CUSTOM_SCRIPT_ITEM_650290529'))
  local signature, before = app.saved.quali.signature, app.discovery
  app.handleIntents({ rediscover = true })
  T.ok(untilDone(h, app, function(a) return a.discoveryState == 'done' and a.discovery ~= before end))
  T.eq(app.discovery.signature, signature, 'tours rattachés au setup chargé')
  -- l'autre réglage du script reste comparé, et rien n'est retenu au lancement suivant
  T.eq(require('src/setup_identity').moving.CUSTOM_SCRIPT_ITEM_7, nil)
  load(Fake.new({ car = require('fixtures/cars/lamborghini_huracan_gt3_evo2'), track = require('fixtures/tracks/monza') }))
  T.eq(next(require('src/setup_identity').moving), nil)
end

tests['GR12 réglage connu changé après le chargement : toujours un écart'] = function()
  local h, app = ready({ prepare = scripted('TOE_OUT_LF') })
  clickLoad(h)
  T.ok(untilDone(h, app, function(a) return a.loadCheck == nil end))
  T.contains(app.ui.message, 'Écart')
  T.contains(app.ui.message, 'TOE_OUT_LF')
end

tests['GR13 tour simulé absurde (physique non comprise) : refusé avec la raison, qualification et course'] = function()
  local K, kept = Config.K, Config.K.minLapSpeed
  local h = Fake.new({ car = require('fixtures/cars/lamborghini_huracan_gt3_evo2'), track = require('fixtures/tracks/monza') })
  local app = load(h)
  T.ok(untilDone(h, app, function(a) return a.discoveryState == 'done' end))
  K.minLapSpeed = 1000
  local ok, err = pcall(function()
    h.click = 'Calculer le setup tour rapide'
    T.ok(untilDone(h, app, function(a) return a.quali and a.quali.state ~= 'running' end))
    T.no(app.quali.state == 'done', 'rien de proposé')
    T.contains(tostring(app.quali.error), 'tour simulé non plausible')
    T.contains(tostring(app.quali.error), 'km/h de moyenne')
  end)
  K.minLapSpeed = kept
  T.ok(ok, tostring(err))
  T.near(kept * 3.6, 39.6, 0.1)
end

return tests
