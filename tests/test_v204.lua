-- Bêta 2.0.4 (décisions de Vincent du 30/11/2026, contrat d'AILineStudio docs/CONTRACTS.md §2 à §4) : SetupLab répond au
-- « hello » de la suite VC et note une fois au journal qu'AILineStudio donne une ligne modifiée aux IA du circuit chargé
-- (rien à l'écran, aucune découverte relancée : la ligne du circuit que lit SetupLab ne change pas).
local T = require('t')
local Fake = require('fakehost')
local Config = require('src/config')
local Util = require('src/util')

local tests = {}

local function boot(opts)
  opts = opts or {}
  local h = Fake.new({ car = require('fixtures/cars/lamborghini_huracan_gt3_evo2'), track = require('fixtures/tracks/monza') })
  h.listeners, h.broadcasts, h.storeValues = {}, {}, opts.store or {}
  if not opts.oldCsp then
    h.ac.onSharedEvent = function(key, callback)
      h.listeners[key] = callback
      return {}
    end
    h.ac.broadcastSharedEvent = function(key, data)
      h.broadcasts[#h.broadcasts + 1] = { key = key, data = data }
      return 1
    end
    h.ac.load = function(key) return h.storeValues[key] end
  end
  Fake.install(h)
  assert(loadfile(PY.appDir .. '/SetupLab.lua'))()
  local app = rawget(_G, 'SETUPLAB').app
  return h, app
end

local function frames(h, n)
  for _ = 1, n do
    h.sim.time = h.sim.time + 1000 / 60
    script.SETUPLAB__UPDATE(1 / 60)
    script.SETUPLAB__MAIN(1 / 60)
  end
end

local function notices(h)
  local n = 0
  for _, m in ipairs(h.messages or {}) do
    if m.title == 'SetupLab : nouvelle ligne IA' then n = n + 1 end
  end
  return n
end

tests['VS01 suite VC : hello d\'AILineStudio répondu (au plus une fois en 5 s), le sien jamais'] = function()
  local h, app = boot()
  frames(h, 30)
  local listen = h.listeners.VC_SUITE_SYNC_V1
  T.ok(listen ~= nil, 'abonné au canal VC_SUITE_SYNC_V1')
  listen('v=1;type=hello;from=AILineStudio;release=1.0.0;caps=zones,geometry,markers,telemetry')
  T.eq(#h.broadcasts, 1, 'un ack')
  T.eq(h.broadcasts[1].key, 'VC_SUITE_SYNC_V1')
  T.eq(h.broadcasts[1].data, 'v=1;type=ack;from=SetupLab;release=' .. Config.version)
  listen('v=1;type=hello;from=AILineStudio;release=1.0.0')
  T.eq(#h.broadcasts, 1, 'pas de second ack dans les 5 s')
  frames(h, 6 * 60)
  listen('v=1;type=hello;from=AILineStudio;release=1.0.0')
  T.eq(#h.broadcasts, 2, 'nouvel ack après 5 s')
  -- messages ignorés : le sien, un ack, une autre version du canal, un texte trop long, autre chose qu'un texte
  listen('v=1;type=hello;from=SetupLab')
  listen('v=1;type=ack;from=AILineStudio')
  listen('v=2;type=hello;from=AILineStudio')
  listen('v=1;type=hello;from=AILineStudio;x=' .. string.rep('a', 300))
  listen(42)
  frames(h, 6 * 60)
  T.eq(#h.broadcasts, 2, 'rien d\'autre envoyé')
  T.eq(app.perf.errors, 0)
end

tests['VS02 ligne modifiée donnée aux IA par AILineStudio : notée une fois au journal pour ce circuit, rien à l\'écran'] =
    function()
  -- sauvegarde d'avant le lancement : point de départ, jamais signalée
  -- (AILineStudio.reload.suite depuis le 30/11/2026 ; AILineStudio.reload ne porte plus que les zones d'AdvancedIA)
  local h, app = boot({ store = { ['AILineStudio.reload.suite'] = 'v=1;what=hints;key=monza;serial=4' } })
  for _ = 1, 60000 do
    frames(h, 1)
    if app.discoveryState == 'done' then break end
  end
  T.eq(app.discoveryState, 'done', 'découverte')
  local discovery = app.discovery
  local function logged()
    local n = 0
    for _, line in ipairs(h.cspLog) do
      if line:find('AILineStudio donne une ligne IA modifiée aux IA sur monza', 1, true) then n = n + 1 end
    end
    return n
  end
  frames(h, 120)
  T.eq(notices(h), 0, 'serial du lancement : rien dit')
  -- autre circuit, indications, ancienne clé (zones d'AdvancedIA seulement) : rien
  h.storeValues['AILineStudio.reload.suite'] = 'v=1;what=spline;key=imola;serial=5'
  frames(h, 90)
  h.storeValues['AILineStudio.reload.suite'] = 'v=1;what=hints;key=monza;serial=6'
  frames(h, 90)
  h.storeValues['AILineStudio.reload'] = 'v=1;what=spline;key=monza;serial=8'
  frames(h, 90)
  h.storeValues['AILineStudio.reload'] = 'v=1;what=zones;key=monza;serial=9'
  frames(h, 90)
  T.eq(notices(h), 0, 'autre circuit, indications, ancienne clé ou zones : rien dit')
  T.eq(logged(), 0, 'rien au journal non plus')
  -- ce circuit : noté une fois au journal, rien à l'écran
  h.storeValues['AILineStudio.reload.suite'] = 'v=1;what=spline;key=monza;serial=10'
  frames(h, 90)
  T.eq(logged(), 1, 'noté au journal')
  frames(h, 180)
  T.eq(logged(), 1, 'même serial : rien de plus')
  T.eq(notices(h), 0, 'rien à l\'écran')
  T.ok(app.discovery == discovery and app.discoveryState == 'done', 'aucune découverte relancée')
  T.eq(app.perf.errors, 0)
end

-- Issue n° 3 (rapports du 01 et 03/12/2026 : CSP 0.3.0-preview649 hors ligne, CSP 0.3.1 build 4302 en ligne) : copie du
-- setup vide dès la découverte, vitesses nommées « 1er rapport » (libellé du fichier de langue d'AC) au lieu de
-- INTERNAL_GEAR_2. Fichier reconstruit depuis les crans ; noms tirés des fichiers de langue d'AC, libellé ambigu écarté.
local function localeHost(opts)
  opts = opts or {}
  local Datasource = require('src/datasource')
  Datasource.resetLocaleNames()
  local h = Fake.new({ car = require('fixtures/cars/lamborghini_huracan_gt3_evo2'), track = require('fixtures/tracks/monza'),
    gearNames = opts.gearNames })
  -- aides (ABS, antipatinage) : crans dans CSP réel (rapport de maurice) ; dans la copie seulement sur le banc
  if opts.noAids then h.aidsInSetup = {} end
  local root = 'C:/AC'
  h.ac.FolderID.Root = 77
  local getFolder = h.ac.getFolder
  h.ac.getFolder = function(id) if id == 77 then return root end return getFolder(id) end
  local dir = root .. '/system/locales/setup/'
  h.written[dir .. 'fr.ini'] = '[SETUP]\nARB_FRONT=ANTI-ROULIS AV\nINTERNAL_GEAR_2=1er rapport\nINTERNAL_GEAR_3=2eme rapport\n'
    .. 'INTERNAL_FINAL_RATIO=Finale\n[TABS]\nGEARS=Boîte\n'
  h.written[dir .. 'en.ini'] = '[SETUP]\nINTERNAL_GEAR_2=\nINTERNAL_GEAR_3=\n'
  h.written[dir .. 'xx.ini'] = '[SETUP]\nINTERNAL_GEAR_4=Gang\nINTERNAL_GEAR_5=Gang\n'
  if opts.labels then
    for _, sp in ipairs(h.spinners) do
      if sp.name == 'GEAR_1' then sp.name = '1er rapport' end
      if sp.name == 'GEAR_2' then sp.name = '2eme rapport' end
    end
  end
  if opts.blank then h.ac.stringifyCurrentSetup = function() return '' end end
  Fake.install(h)
  assert(loadfile(PY.appDir .. '/SetupLab.lua'))()
  local app = rawget(_G, 'SETUPLAB').app
  for _ = 1, 60000 do
    frames(h, 1)
    if app.discoveryState == 'done' then break end
  end
  T.eq(app.discoveryState, 'done', 'découverte')
  return h, app
end

tests['IS31 copie vide dès la découverte, vitesses en libellés : fichier reconstruit, noms des fichiers de langue d\'AC'] =
    function()
  local SetupSpace = require('src/setup_space')
  local Datasource = require('src/datasource')
  local h, app = localeHost({ labels = true, blank = true })
  local s = app.discovery.setup
  T.ok(s.textRebuilt, 'reconstruit : ' .. tostring(s.rebuildReason))
  local first, second
  for _, sp in ipairs(h.spinners) do
    if sp.name == '1er rapport' then first = sp.value end
    if sp.name == '2eme rapport' then second = sp.value end
  end
  T.ok(first ~= nil and second ~= nil, 'vitesses en libellés dans le fake')
  T.contains(s.text, '[INTERNAL_GEAR_2]\nVALUE=' .. first .. '\n')
  T.contains(s.text, '[INTERNAL_GEAR_3]\nVALUE=' .. second .. '\n')
  T.contains(s.text, '[CAR]\nMODEL=lamborghini_huracan_gt3_evo2\n')
  T.contains(s.text, '[TYRES]\nVALUE=' .. h.car.compoundIndex .. '\n')
  T.no(s.text:find('rapport', 1, true), 'aucun libellé dans le fichier')
  -- un cran par section, rien de plus : relu, chaque cran retrouve sa valeur
  local file = Util.parseIni(s.text)
  for _, sp in ipairs(h.spinners) do
    local section = SetupSpace.fileSectionOf(sp.name, Datasource.setupLocaleNames(h))
    T.eq(tonumber(Util.iniGet(file, section, 'VALUE')), sp.value, section)
  end
  -- libellé donné à deux clés (xx.ini) : écarté ; clé hors INTERNAL_* : jamais prise
  local names = Datasource.setupLocaleNames(h)
  T.eq(names.Gang, nil, 'libellé ambigu écarté')
  T.eq(names['ANTI-ROULIS AV'], nil, 'seulement les clés INTERNAL_*')
  T.eq(SetupSpace.fileSectionOf('Finale', names), 'FINAL_RATIO', 'rapport final : nom des fichiers d\'AC')
  -- J0 : reconstruit, cohérence non vérifiable (circulaire)
  local caps = app.discovery.caps.byId
  T.eq(caps.setup_text.status, 'pending')
  T.contains(caps.setup_text.detail, 'reconstruit depuis les crans')
  T.contains(caps.setup_encoding.detail, 'non vérifiable')
  -- copie de sauvegarde (J0 « Enregistrer une copie ») : le fichier reconstruit, avec le cran changé à l'instant
  local touched = h.spinners[1]
  touched.value = touched.value + (touched.step or 1)
  app.handleIntents({ saveCopy = true })
  T.ok(app.writeTest and app.writeTest.ok, tostring(app.writeTest and app.writeTest.reason))
  local copy = Util.parseIni(h.written[app.writeTest.path])
  T.eq(tonumber(Util.iniGet(copy, SetupSpace.fileSectionOf(touched.name, names), 'VALUE')), touched.value, 'cran relu à l\'instant')
  Datasource.resetLocaleNames()
  T.eq(app.perf.errors, 0)
end

tests['IS32 copie de CSP lue : contre-épreuve de la reconstruction au J0 (identique, ou écarts nommés)'] = function()
  local Datasource = require('src/datasource')
  -- fichiers d'AC (INTERNAL_GEAR_n, FINAL_RATIO) : identique section par section
  local _, app = localeHost({ gearNames = 'internal', noAids = true })
  local rb = app.discovery.setup.rebuild
  T.ok(rb and rb.total > 0, 'contre-épreuve faite')
  T.eq(rb.matched, rb.total, 'identique')
  local entry = app.discovery.caps.byId.setup_rebuild
  T.eq(entry.status, 'available', entry.detail)
  T.contains(entry.detail, rb.total .. '/' .. rb.total .. ' sections identiques à la copie de CSP')
  -- GEAR_n et INTERNAL_GEAR_n sont les mêmes réglages. Seules les aides supplémentaires restent au diagnostic.
  _, app = localeHost()
  entry = app.discovery.caps.byId.setup_rebuild
  T.eq(entry.status, 'pending')
  local rebuilt = app.discovery.setup.rebuild
  T.eq(rebuilt.matched, rebuilt.total, 'alias reconnus')
  T.eq(#rebuilt.missing, 0)
  T.contains(entry.detail, 'seulement dans la copie : ')
  T.contains(entry.detail, 'ABS')
  T.no(entry.detail:find('INTERNAL_GEAR_2', 1, true))
  Datasource.resetLocaleNames()
  T.eq(app.perf.errors, 0)
end

tests['VS03 CSP sans événements partagés ni ac.load : rien ne se passe, aucune erreur'] = function()
  local h, app = boot({ oldCsp = true })
  frames(h, 240)
  T.eq(#h.broadcasts, 0)
  T.eq(notices(h), 0)
  T.eq(app.suite.listening, false)
  T.eq(app.perf.errors, 0)
end

return tests
