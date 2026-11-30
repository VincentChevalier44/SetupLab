-- Bêta 2.0.4 (décision de Vincent du 30/11/2026, contrat d'AILineStudio docs/CONTRACTS.md §2 et §4) : SetupLab répond au
-- « hello » de la suite VC et dit une fois qu'une ligne IA du circuit chargé a été réenregistrée par AILineStudio (prise au
-- prochain chargement du circuit, aucune découverte relancée).
local T = require('t')
local Fake = require('fakehost')
local Config = require('src/config')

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

tests['VS02 ligne IA réenregistrée par AILineStudio : dite une fois pour ce circuit, aucune découverte relancée'] = function()
  -- sauvegarde d'avant le lancement : point de départ, jamais signalée
  local h, app = boot({ store = { ['AILineStudio.reload'] = 'v=1;what=spline;key=monza;serial=4' } })
  for _ = 1, 60000 do
    frames(h, 1)
    if app.discoveryState == 'done' then break end
  end
  T.eq(app.discoveryState, 'done', 'découverte')
  local discovery = app.discovery
  frames(h, 120)
  T.eq(notices(h), 0, 'serial du lancement : rien dit')
  -- autre circuit, autre ligne que fast_lane : rien
  h.storeValues['AILineStudio.reload'] = 'v=1;what=spline;key=imola;serial=5'
  frames(h, 90)
  h.storeValues['AILineStudio.reload'] = 'v=1;what=zones;key=monza;serial=6'
  frames(h, 90)
  T.eq(notices(h), 0, 'autre circuit ou zones : rien dit')
  -- ce circuit : dit une fois, au journal et à l'écran
  h.storeValues['AILineStudio.reload'] = 'v=1;what=spline;key=monza;serial=7'
  frames(h, 90)
  T.eq(notices(h), 1, 'dit à l\'écran')
  local logged = 0
  for _, line in ipairs(h.cspLog) do
    if line:find('réenregistrée par AILineStudio', 1, true) then logged = logged + 1 end
  end
  T.eq(logged, 1, 'dit au journal')
  frames(h, 180)
  T.eq(notices(h), 1, 'même serial : rien de plus')
  T.ok(app.discovery == discovery and app.discoveryState == 'done', 'aucune découverte relancée')
  -- traduit en anglais
  local L = require('src/i18n')
  L.set('en')
  local en = L.t(h.messages[#h.messages].description)
  L.set('fr')
  T.ok(en:find('AILineStudio', 1, true) and not en:find('réenregistrée', 1, true), en)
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
