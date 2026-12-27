-- Test verrouillé du responsive (demande du pilote du 16/12/2026 : fenêtres responsive et nettes ; méthode commune des apps
-- WHK Racing, section 5, tenue par la session AdvancedIA) : LOCK_RESPONSIVE_SETUPLAB_206.
-- Méthode v5 (décisions du pilote du 17/12/2026 après-midi, verrou réécrit avec l'accord de Vincent le même jour) : la
-- fenêtre est un zoom net. Chaque onglet de la fenêtre principale, l'overlay et la fenêtre Debug, en français et en
-- anglais, de 390 à 1920 px et aux tailles du texte 0,5, 0,85 (défaut) et 1,5 (overlay aussi), à
-- trois étapes du parcours (départ, version en essai avec « Modifier… » ouvert, course) ; texte mesuré avec les vraies
-- polices de l'app (tests/fontmetrics.py, PIL ; hôte de dessin tests/geohost.lua). Exige :
-- - tailles de police et positions du texte entières ;
-- - aucun texte hors de la fenêtre, aucune colonne perdue (texte découpé sur le côté), aucun chevauchement de textes
--   (plus de 2 px en largeur et en hauteur) ;
-- - les mêmes commandes à toutes les largeurs ;
-- - l'échelle v5 : 0,85 dans la fenêtre de départ (663 px), 0,5 dans une fenêtre de 390 px (780 × 0,5), jamais plus
--   que la taille choisie ;
-- - la disposition elle-même : mise en page complète (deux colonnes) à partir de 760 px virtuels, donc dès 390 px réels ;
-- - la plus petite taille réelle de police relevée (5 px à 0,5, 8 px à 0,85 le 17/12/2026), jamais sous 5 px.
local T = require('t')
local Fake = require('fakehost')
local Geo = require('geohost')
local L = require('src/i18n')

local tests = {}

local STORE = {}
for _, lang in ipairs({ 'en', 'fr', 'es', 'it', 'de' }) do
  STORE[lang] = 'setuplab-store 1|settings#language=s:' .. lang
end
local TABS = { 'Tour rapide', 'Course', 'Mémoire', 'Mesure', 'Réglages', 'Capacités', 'Aide' }
-- 1920 × 390 : fenêtre basse, 260 px virtuels de haut à la taille 1,5 (ajout v4 du 17/12/2026)
local SIZES = { { 390, 390 }, { 663, 646 }, { 760, 700 }, { 1100, 900 }, { 1920, 1000 }, { 1920, 390 } }
local SCALES = { 0.5, 0.85, 1.5 }
local OVERLAY = { { 280, 30 }, { 280, 160 }, { 420, 230 }, { 640, 320 } }
local OVERLAY_SCALES = { 0.5, 0.85, 1.5 }
local MIN_FONT_PX = 5

local function boot(lang)
  local h = Fake.new({ car = require('fixtures/cars/lamborghini_huracan_gt3_evo2'), track = require('fixtures/tracks/monza'),
    skin = true, lang = lang, stored = { ['setuplab:data'] = STORE[lang] } })
  h.sim.raceSessionType = 1
  Geo.attach(h, PY.measure)
  h.geoBegin(780, 760)
  Fake.install(h)
  assert(loadfile(PY.appDir .. '/SetupLab.lua'))()
  local app = rawget(_G, 'SETUPLAB').app
  app.utcOffset = function() return 7200 end
  app.settings.optBudgetEvalsQ, app.settings.optBudgetEvalsC = 60, 20
  app.settings.refineMinLaps = 0
  return h, app
end

-- attente d'un état : une image dessinée sur 60 (les mesures passent par Python)
local function waitFor(h, predicate)
  for i = 1, 60000 do
    h.sim.time = h.sim.time + 1000 / 60
    script.SETUPLAB__UPDATE(1 / 60)
    if i % 60 == 0 then
      h.geoBegin(780, 760)
      script.SETUPLAB__MAIN(1 / 60)
    end
    if predicate() then return true end
  end
  return false
end

local function pits(h) h.car.isInPit, h.car.isInPitlane, h.car.speedMs = true, true, 0 end

-- deux images d'une fenêtre (hauteurs des fenêtres enfants établies) ; la dernière reste dans h.rec
local function draw(h, kind, w, hh, tab, scale)
  h.tab = tab
  local app = rawget(_G, 'SETUPLAB').app
  if kind == 'overlay' then app.settings.overlayScale = scale or 1 else app.settings.textScale = scale or 1 end
  for _ = 1, 2 do
    h.ids, h.idScope = {}, ''
    if kind == 'overlay' then
      h.geoBegin(w, hh)
      script.SETUPLAB__OVERLAY(1 / 60)
    elseif kind == 'debug' then
      h.geoBegin(w, hh, 8, 22)
      script.SETUPLAB__DEBUG(1 / 60)
    else
      -- dessin seul : l'état ne bouge pas d'une largeur à l'autre
      h.geoBegin(w, hh)
      script.SETUPLAB__MAIN(1 / 60)
    end
  end
  h.tab = nil
end

-- défauts de la dernière image (seuils de la méthode commune) ; renvoie les textes visibles et les commandes
local function check(h, w, where)
  local clips, seen, ids = {}, {}, {}
  for _, r in ipairs(h.rec) do
    local kind = r[1]
    if kind == 'P' then
      local c, box = clips[#clips], { r[2], r[3], r[4], r[5] }
      if c then box = { math.max(box[1], c[1]), math.max(box[2], c[2]), math.min(box[3], c[3]), math.min(box[4], c[4]) } end
      clips[#clips + 1] = box
    elseif kind == 'p' then
      clips[#clips] = nil
    elseif kind == 'b' then
      ids[#ids + 1] = r[2]
    elseif kind == 's' or kind == 'S' then
      local text, size, x, y = r[2], r[3], r[4], r[5]
      local tw, th = r[kind == 's' and 8 or 11], r[kind == 's' and 9 or 12]
      local c = clips[#clips]
      if kind == 'S' then
        local box = { r[4], r[5], r[6], r[7] }
        if c then box = { math.max(box[1], c[1]), math.max(box[2], c[2]), math.min(box[3], c[3]), math.min(box[4], c[4]) } end
        c = box
      end
      assert(size == math.floor(size), 'taille de police fractionnaire ' .. size .. ' (' .. where .. ', ' .. text .. ')')
      assert(x == math.floor(x) and y == math.floor(y), 'position de texte fractionnaire ' .. x .. ', ' .. y .. ' (' .. where
        .. ', ' .. text .. ')')
      local x0, x1, y0, y1 = x, x + tw, y, y + math.max(th - size * 0.25, size * 0.9)
      if not c or (y1 > c[2] and y0 < c[4]) then
        if c then
          assert(x0 < c[3] - 1 and x1 > c[1] + 1, 'colonne perdue (texte découpé sur le côté) : ' .. text .. ' (' .. where .. ')')
          assert(x1 <= c[3] + 1, 'texte coupé par sa zone : ' .. text .. ' (' .. where .. ')')
          x0, x1, y0, y1 = math.max(x0, c[1]), math.min(x1, c[3]), math.max(y0, c[2]), math.min(y1, c[4])
        end
        assert(x1 <= w + 1 and x0 >= -1, 'texte hors de la fenêtre : ' .. text .. ' (' .. where .. ')')
        seen[#seen + 1] = { x0, y0, x1, y1, text }
      end
    end
  end
  for i = 1, #seen do
    local a = seen[i]
    for j = i + 1, #seen do
      local b = seen[j]
      local ox = math.min(a[3], b[3]) - math.max(a[1], b[1])
      local oy = math.min(a[4], b[4]) - math.max(a[2], b[2])
      assert(not (ox > 2 and oy > 2 and a[5] ~= b[5]), 'textes qui se chevauchent : ' .. a[5] .. ' / ' .. b[5] .. ' (' .. where
        .. ')')
    end
  end
  table.sort(ids)
  return seen, table.concat(ids, ' ')
end

local function find(seen, s)
  for _, t in ipairs(seen) do
    if t[5] == s then return t end
  end
  return nil
end

local function hasLine(seen, part)
  for _, row in ipairs(seen) do
    if row[5]:find(part, 1, true) then return true end
  end
  return false
end

local function allPages(h, app, lang, state)
  -- état stable avant de dessiner (après un chargement, SetupLab relance la découverte)
  T.ok(waitFor(h, function() return app.discoveryState == 'done' and app.loadCheck == nil end), 'état stable : ' .. state)
  pits(h)
  -- repère de disposition : le panneau des pneus (à droite en deux colonnes, sous les autres en une seule)
  local tyres = L.t('Pneus à chaud · psi'):upper():gsub('à', 'À')
  local Dash = require('src/dash')
  for _, tab in ipairs(TABS) do
    local idsAt = nil
    for _, scale in ipairs(SCALES) do
    for _, size in ipairs(SIZES) do
      local w, hh = size[1], size[2]
      local where = lang .. ' ' .. state .. ' ' .. tab .. ' ' .. w .. ' px, texte ' .. scale
      draw(h, 'main', w, hh, tab, scale)
      T.eq(app.ui.tab, tab, where)
      local seen, ids = check(h, w, where)
      -- mêmes commandes à toutes les largeurs (onglets compris)
      if idsAt == nil then idsAt = ids else T.eq(ids, idsAt, 'mêmes commandes qu\'à 390 px (' .. where .. ')') end
      -- plus petite police réelle
      for _, r in ipairs(h.rec) do
        if (r[1] == 's' or r[1] == 'S') and type(r[3]) == 'number' then
          T.ok(r[3] >= MIN_FONT_PX, 'police de ' .. r[3] .. ' px sous ' .. MIN_FONT_PX .. ' px (' .. where .. ')')
        end
      end
      -- disposition : les pneus à droite à partir de 760 px, sous les autres panneaux en dessous
        if tab == 'Course' and state == 'course' then
          T.ok(hasLine(seen, '% ' .. L.t('au départ')), 'marge de carburant complète (' .. where .. ')')
          T.ok(hasLine(seen, L.t('km virtuels par tour') .. ' ('), 'source de l’usure visible (' .. where .. ')')
          T.ok(hasLine(seen, '.ini · ' .. L.t('à la validation')), 'aperçu complet du nom de fichier (' .. where .. ')')
        end
      if tab == 'Tour rapide' and state == 'essai' then
        local b = find(seen, tyres)
        T.ok(b ~= nil, 'panneau des pneus affiché (' .. where .. ')')
        if b then
          local wide = w / Dash.windowScale(w, scale) >= 760
          T.ok(wide, 'v5 : mise en page complète à toutes les largeurs (' .. where .. ')')
          local twoCols = b[1] > w / 3
          T.eq(twoCols, wide, (wide and 'deux colonnes' or 'une colonne') .. ' attendues (' .. where .. ')')
        end
      end
    end
    end
  end
  for _, scale in ipairs(OVERLAY_SCALES) do
    for _, size in ipairs(OVERLAY) do
      local w, hh = math.floor(size[1] * scale + 0.5), math.floor(size[2] * scale + 0.5)
      draw(h, 'overlay', w, hh, nil, scale)
      check(h, w, lang .. ' ' .. state .. ' overlay ' .. w .. ' px, taille ' .. scale)
    end
  end
  for _, scale in ipairs(SCALES) do
    for _, size in ipairs(SIZES) do
      if size[1] <= 1100 then
        draw(h, 'debug', size[1], size[2], nil, scale)
        local seen = check(h, size[1], lang .. ' ' .. state .. ' Debug ' .. size[1] .. ' px, texte ' .. scale)
        T.ok(find(seen, L.t("Réduites (chute d'i/s) · erreurs")), 'deux compteurs identifiables, même en petite fenêtre')
      end
    end
  end
  app.settings.textScale, app.settings.overlayScale = 1, 1
  T.eq(app.perf.errors, 0, lang .. ' ' .. state .. ' : aucune erreur de dessin')
end

-- Espagnol, italien, allemand (décision de Vincent du 23/12/2026) : la même vérification, textes souvent plus longs.
for _, lang in ipairs({ 'fr', 'en', 'es', 'it', 'de' }) do
  tests['RSP01 LOCK_RESPONSIVE_SETUPLAB_206 (' .. lang .. ') : pages nettes et sans débordement de 390 à 1920 px (v5)'] = function()
    local Dash = require('src/dash')
    T.near(Dash.windowScale(663, 0.85), 0.85, 1e-9, 'v5 : 0,85 dans la fenêtre de départ')
    T.near(Dash.windowScale(390, 0.85), 0.5, 1e-9, 'v5 : 0,5 à 390 px')
    T.near(Dash.windowScale(1920, 0.85), 0.85, 1e-9, 'v5 : jamais plus que la taille choisie')
    local h, app = boot(lang)
    T.ok(waitFor(h, function() return app.discoveryState == 'done' end), 'découverte')
    pits(h)
    allPages(h, app, lang, 'départ')
    app.settings.compoundChoice = app.discovery.compoundIndex
    app.handleIntents({ start = { kind = 'quali', mode = 'mine' } })
    T.ok(waitFor(h, function() return app.refine and app.refine.version >= 1 and app.refine.phase == 'tours' end), 'v1')
    pits(h)
    local r = app.refine
    local e = r.history[#r.history]
    app.handleIntents({ refineJudge = { version = e.version, verdict = 'essayer' } })
    T.ok(waitFor(h, function() return app.loadCheck == nil end), 'essai chargé')
    app.ui.modify = app.ui.modify or {}
    app.ui.modify['quali_' .. e.version] = true
    allPages(h, app, lang, 'essai')
    app.handleIntents({ refineJudge = { version = e.version, verdict = 'valider' } })
    T.ok(waitFor(h, function() return app.loadCheck == nil end), 'validée')
    -- continuer l'affinage, puis la course depuis la qualif validée (même parcours que DS01)
    local function tick()
      h.sim.time = h.sim.time + 1000 / 60
      script.SETUPLAB__UPDATE(1 / 60)
    end
    -- la question « continuer ou figer » paraît après une boucle de calcul : recliquée jusqu'à ce qu'elle soit réglée
    for _ = 1, 30 do
      tick()
      h.click = 'step_continue'
      draw(h, 'main', 900, 700, 'Tour rapide')
      if r.choice == nil and h.click == nil then break end
    end
    T.eq(r.choice, nil, 'continuer l\'affinage : question réglée')
    app.handleIntents({ raceLaps = 12 })
    -- le départ de la course depuis la qualif validée paraît quand la mémoire des setups est relue (tâche de fond) :
    -- attendu, puis cliqué
    local raceId = nil
    for _ = 1, 600 do
      tick()
      draw(h, 'main', 900, 700, 'Course')
      for _, rr in ipairs(h.rec) do
        if rr[1] == 'b' and tostring(rr[2]):find('^race_from_') then raceId = rr[2] end
      end
      if raceId then break end
    end
    T.ok(raceId ~= nil, 'course depuis la qualif validée proposée')
    T.no(app.raceWaiting(), 'aucun départ pendant une relecture')
    h.click = raceId
    draw(h, 'main', 900, 700, 'Course')
    h.click = nil
    T.ok(app.refine and app.refine.kind == 'race', 'course partie de la qualif : ' .. tostring(app.ui.message))
    T.ok(waitFor(h, function() return app.race ~= nil and app.race.state == 'done' end), 'calcul de course')
    pits(h)
    allPages(h, app, lang, 'course')
    -- Le détail est construit dans le contrôleur (AX23). Le titre du tableau doit respecter le même constat.
    local titles = {
      fr = { 'INCOMPLÈTE', 'NON ÉCRIT', 'RELU' },
      en = { 'INCOMPLETE', 'NOT WRITTEN', 'READ BACK' },
      es = { 'INCOMPLETA', 'NO ESCRITO', 'RELEÍDO' },
      it = { 'INCOMPLETA', 'NON SCRITTO', 'RILETTO' },
      de = { 'UNVOLLSTÄNDIG', 'NICHT GESCHRIEBEN', 'ZURÜCKGELESEN' },
    }
    for i, title in ipairs(titles[lang]) do
      app.pitStrategy = { ok = i == 3, note = 'PRESSURE_LF 25', result = { done = i == 2 and {} or { {} } } }
      draw(h, 'main', 390, 390, 'Course', 0.5)
      local seen = check(h, 390, lang .. ' état du menu d’arrêt')
      T.ok(find(seen, title), 'état affiché attendu ' .. title)
    end
  end
end

return tests
