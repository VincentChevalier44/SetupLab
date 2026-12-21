-- Bêta 2.0.5 : section « WHK Racing » en bas de l'onglet AIDE (demande de Vincent du 06/12/2026, contenu commun aux
-- applications WHK Racing ; décisions du 06/12 : onglet AIDE, trois tuiles, os.openURL encadré).
local T = require('t')
local Fake = require('fakehost')
local Config = require('src/config')

local tests = {}

local function same(actual, expected, message)
  local a, b = {}, {}
  for i, v in ipairs(actual) do a[i] = tostring(v) end
  for i, v in ipairs(expected) do b[i] = tostring(v) end
  T.eq(table.concat(a, ' | '), table.concat(b, ' | '), message)
end


local STORE = { en = 'setuplab-store 1|settings#language=s:en', fr = 'setuplab-store 1|settings#language=s:fr' }

-- opts.skin (pages Racing 26, sinon contrôles ImGui), opts.lang, opts.noBrowser (os.openURL absent)
local function boot(opts)
  opts = opts or {}
  local lang = opts.lang or 'fr'
  local h = Fake.new({ car = require('fixtures/cars/lamborghini_huracan_gt3_evo2'), track = require('fixtures/tracks/monza'),
    skin = opts.skin ~= false, lang = lang, stored = { ['setuplab:data'] = STORE[lang] } })
  h.sim.raceSessionType = 1
  h.opened = {}
  local saved = os.openURL
  if opts.noBrowser then
    os.openURL = nil
  else
    os.openURL = function(url) h.opened[#h.opened + 1] = url end
  end
  h.texts = {}
  local text, wrapped, colored = h.ui.text, h.ui.textWrapped, h.ui.textColored
  h.ui.text = function(s) h.texts[#h.texts + 1] = s; return text(s) end
  h.ui.textWrapped = function(s) h.texts[#h.texts + 1] = s; return wrapped(s) end
  h.ui.textColored = function(s, c) h.texts[#h.texts + 1] = s; return colored(s, c) end
  Fake.install(h)
  local ok, err = pcall(function() assert(loadfile(PY.appDir .. '/SetupLab.lua'))() end)
  -- la colle lit os.openURL au chargement : l'os du banc est remis aussitôt
  os.openURL = saved
  assert(ok, err)
  local app = rawget(_G, 'SETUPLAB').app
  return h, app
end

local function frames(h, n)
  for _ = 1, n do
    h.sim.time = h.sim.time + 1000 / 60
    h.texts = {}
    script.SETUPLAB__UPDATE(1 / 60)
    script.SETUPLAB__MAIN(1 / 60)
  end
end

local function waitFor(h, predicate, maxFrames)
  for _ = 1, maxFrames or 60000 do
    frames(h, 1)
    if predicate() then return true end
  end
  return false
end

local function pits(h) h.car.isInPit, h.car.isInPitlane, h.car.speedMs = true, true, 0 end

local function shown(h, s)
  for _, t in ipairs(h.texts) do
    if type(t) == 'string' and t:find(s, 1, true) then return true end
  end
  return false
end

-- identifiant de bouton vu pendant la dernière image (toutes portées)
local function hasId(h, id)
  for key in pairs(h.ids) do
    if key:sub(-(#id + 1)) == '|' .. id then return true end
  end
  return false
end

local function ready(opts)
  local h, app = boot(opts)
  T.ok(waitFor(h, function() return app.discoveryState == 'done' end), 'découverte')
  pits(h)
  return h, app
end

local WORDS = {
  fr = { 'WHK RACING', 'Conçu par un pilote virtuel, pour les pilotes virtuels.', 'Nos applications gratuites vous plaisent ?',
    'Toutes les applications WHK Racing sont gratuites et le resteront.', 'SOUTENIR WHK RACING SUR PATREON',
    'REJOINDRE GRATUITEMENT · SUIVRE LE DÉVELOPPEMENT', 'Découvrez nos autres applications', 'CETTE APP' },
  en = { 'WHK RACING', 'Built by a sim racer, for sim racers.', 'Enjoying our free apps?',
    'All WHK Racing applications are free and always will be.', 'SUPPORT WHK RACING ON PATREON',
    'JOIN FOR FREE · FOLLOW DEVELOPMENT', 'Discover our other applications', 'THIS APP' },
}

for _, lang in ipairs({ 'fr', 'en' }) do
  tests['WK01 section WHK Racing (' .. lang .. ') : en bas de l\'onglet AIDE, trois tuiles'] = function()
    local h, app = ready({ lang = lang })
    for _, width in ipairs({ 404, 520, 764 }) do
      h.width = width
      h.tab = 'Aide'
      h.images, h.imageNames = 0, {}
      frames(h, 2)
      for _, s in ipairs(WORDS[lang]) do T.ok(shown(h, s), width .. ' px : « ' .. s .. ' » affiché') end
      for _, name in ipairs({ 'AdvancedIA', 'SetupLab', 'SpotterEngineer' }) do T.ok(shown(h, name), name) end
      T.ok(h.images >= 2, 'logo de SetupLab et logo WHK Racing dessinés')
      -- logo officiel du 21/12/2026 sous un nouveau nom (l'ancien icon.png n'est plus distribué)
      T.ok(h.imageNames['logo.png'] and h.imageNames['whk_racing.png'] and not h.imageNames['icon.png'], 'logo.png et whk_racing.png')
      T.ok(hasId(h, 'whk_patreon') and hasId(h, 'whk_join'), 'les deux boutons Patreon')
      T.ok(hasId(h, 'whk_app_AdvancedIA') and hasId(h, 'whk_app_SpotterEngineer'), 'tuiles avec lien')
      T.ok(not hasId(h, 'whk_app_SetupLab'), 'tuile de SetupLab sans lien')
    end
    -- jamais ailleurs : ni sur les autres onglets, ni dans l'overlay
    for _, tab in ipairs({ 'Tour rapide', 'Course', 'Mémoire', 'Mesure', 'Réglages', 'Capacités' }) do
      h.tab = tab
      frames(h, 2)
      T.ok(not shown(h, 'WHK RACING') and not hasId(h, 'whk_patreon'), 'pas de section WHK Racing dans l\'onglet ' .. tab)
    end
    h.tab = nil
    h.texts, h.ids, h.idScope = {}, {}, ''
    script.SETUPLAB__OVERLAY(1 / 60)
    T.ok(not shown(h, 'WHK RACING') and not hasId(h, 'whk_patreon'), 'rien dans l\'overlay')
    T.eq(#h.opened, 0, 'rien ouvert sans clic')
    T.eq(app.perf.errors, 0, 'aucune erreur de dessin')
  end
end

tests['WK02 clics : Patreon (deux boutons) et pages Overtake, voiture arrêtée'] = function()
  local h, app = ready()
  local function click(id)
    h.tab = 'Aide'
    frames(h, 1)
    h.click = id
    frames(h, 2)
    T.eq(h.click, nil, 'clic pris : ' .. id)
  end
  click('whk_patreon')
  click('whk_join')
  click('whk_app_AdvancedIA')
  click('whk_app_SpotterEngineer')
  same(h.opened, { 'https://www.patreon.com/cw/WHKRacing', 'https://www.patreon.com/cw/WHKRacing',
    'https://www.overtake.gg/downloads/88581/', 'https://www.overtake.gg/downloads/88783/' }, 'adresses ouvertes')
  T.eq(app.ui.message, 'Lien ouvert dans votre navigateur.')
  -- la tuile de SetupLab n'est pas un bouton
  h.click = 'whk_app_SetupLab'
  frames(h, 2)
  T.eq(h.click, 'whk_app_SetupLab', 'aucun bouton pour la tuile de SetupLab')
  h.click = nil
  T.eq(#h.opened, 4)
  T.eq(app.perf.errors, 0)
end

tests['WK03 garde-fous : voiture en mouvement, adresse hors liste, navigateur absent'] = function()
  local h, app = ready()
  -- en roulant : rien d'ouvert
  h.car.isInPit, h.car.isInPitlane, h.car.speedMs = false, false, 40
  frames(h, 2)
  app.handleIntents({ openURL = Config.whk.patreon })
  T.eq(#h.opened, 0, 'rien ouvert en roulant')
  T.eq(app.ui.message, 'Liens : voiture arrêtée seulement.')
  pits(h)
  frames(h, 2)
  -- adresses hors de la section, et la page de SetupLab elle-même (tuile sans lien) : refusées, notées au journal
  local before = #(h.cspLog or {})
  for _, url in ipairs({ 'https://example.com/', 'https://www.overtake.gg/downloads/87820/', 'file:///C:/Windows', 42 }) do
    app.handleIntents({ openURL = url })
  end
  T.eq(#h.opened, 0, 'aucune adresse hors liste ouverte')
  local refused = 0
  for i = before + 1, #(h.cspLog or {}) do
    if tostring(h.cspLog[i]):find('Lien refusé', 1, true) then refused = refused + 1 end
  end
  T.ok(refused >= 1, 'refus noté au journal')
  app.handleIntents({ openURL = Config.whk.patreon })
  same(h.opened, { Config.whk.patreon }, 'adresse de la liste ouverte au stand')
  -- sans os.openURL (CSP ancienne) : le lien est copié
  local h2, app2 = ready({ noBrowser = true })
  app2.handleIntents({ openURL = Config.whk.apps[1].url })
  T.eq(h2.clipboard, 'https://www.overtake.gg/downloads/88581/', 'lien copié')
  T.eq(app2.ui.message, 'Ouverture du navigateur impossible : lien copié, à coller dans votre navigateur.')
  T.eq(#h2.opened, 0)
end

tests['WK04 sans le thème (contrôles ImGui) : même contenu, mêmes intentions'] = function()
  local h, app = ready({ skin = false })
  h.openSections = true
  frames(h, 2)
  for _, s in ipairs({ 'Conçu par un pilote virtuel, pour les pilotes virtuels.', 'Nos applications gratuites vous plaisent ?',
    'Découvrez nos autres applications', 'SetupLab (cette app)' }) do
    T.ok(shown(h, s), '« ' .. s .. ' » affiché')
  end
  h.click = 'whk_patreon'
  frames(h, 2)
  h.click = 'whk_app_SpotterEngineer'
  frames(h, 2)
  same(h.opened, { Config.whk.patreon, 'https://www.overtake.gg/downloads/88783/' })
  T.eq(app.perf.errors, 0)
end

tests['WK05 adresses de la section : trois tuiles, liste fermée'] = function()
  T.eq(Config.whk.patreon, 'https://www.patreon.com/cw/WHKRacing')
  local names = {}
  for _, a in ipairs(Config.whk.apps) do names[#names + 1] = a.name end
  same(names, { 'AdvancedIA', 'SetupLab', 'SpotterEngineer' }, 'trois tuiles, dans cet ordre')
  T.ok(Config.whkUrlAllowed('https://www.overtake.gg/downloads/88581/'))
  T.ok(Config.whkUrlAllowed('https://www.overtake.gg/downloads/88783/'))
  T.ok(not Config.whkUrlAllowed('https://www.overtake.gg/downloads/87820/'), 'page de l\'app courante : pas de lien')
  T.ok(not Config.whkUrlAllowed('https://www.patreon.com/cw/WHKRacing/'), 'adresse exacte seulement')
  T.ok(not Config.whkUrlAllowed(nil))
  -- le logo (whk_racing.png, 128 x 128) est dans la liste blanche de tests/package.py, qui refuse un fichier absent
end

return tests
