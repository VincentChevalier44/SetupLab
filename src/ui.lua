-- SetupLab — fenêtres ImGui (§12.1, §3.3 « panneau Capacités »).
-- Rendu en lecture seule de l'état (§5.5) : aucun calcul, aucune écriture. Les clics sont
-- traduits en intentions que la colle exécute après le rendu.
-- Tableau de bord (demande de Vincent du 21/10/2026 : interface épurée, dense, bien organisée, adaptée à
-- la largeur de la fenêtre) : chiffres clés en tuiles, tableaux compacts, détails dans des sections
-- repliables et des infobulles ; fenêtre large : réglages à gauche, graphiques à droite. Toute fonction
-- CSP facultative passe par Util.call ou un test de présence (D7). Un libellé de bouton n'apparaît qu'une
-- fois par onglet : deux boutons de même identifiant ImGui, et l'un des deux ne réagit plus.

local Util = require('src/util')
local Memory = require('src/track_memory')
local Conditions = require('src/conditions')
local Config = require('src/config')
local Caps = require('src/caps')
local SetupSpace = require('src/setup_space')
local L = require('src/i18n')
local Skin = require('src/skin')
local Dash = require('src/dash')
local Calibration = require('src/calibration')
local Explain = require('src/explain')

local M = {}

local K = Config.K
local KINDS = { 'quali', 'race' }
local BUCKETS = { 'sec', 'pluie' }
local BUTTON_STYLES = { 'Button', 'ButtonHovered', 'ButtonActive' }

-- Couleurs des contrôles ImGui (repli sans le thème) : jetons du kit « Racing 26 » (src/skin.lua), une seule palette.
local C = Skin.COLORS
local function alpha(c, a) return { c[1], c[2], c[3], a } end
local STATUS_COLOR = {
  available = C.go, pending = C.warn, unavailable = C.danger, na = C.grey,
  text = C.light, muted = C.grey, accent = C.blue, best = C.best,
  tile = C.bar, line = C.line, field = C.control, fieldHover = C.fieldHover, accentDark = C.select,
  bg = C.bg, overlay = alpha(C.panel, 0.96), -- fond de l'overlay en jeu : celui des panneaux
  -- boutons de l'étape suivante (décision de Vincent du 22/10/2026 : plus visibles) ; texte sombre lisible dans les trois
  -- états (contraste d'au moins 5:1, bouton pressé compris)
  primaryButton = C.blue, primaryButtonHovered = C.blueHover, primaryButtonActive = C.blueActive,
  goButton = C.go, goButtonHovered = C.goHover, goButtonActive = C.goActive,
  dangerButton = C.danger, dangerButtonHovered = C.dangerHover, dangerButtonActive = C.dangerActive,
  primaryButtonText = C.dark, goButtonText = C.goText, dangerButtonText = C.dangerText,
}

function M.new()
  return { message = nil, colors = nil, point = nil, vecs = {} }
end

-- Langue (décision de Vincent du 26/10/2026 : anglais par défaut, français au choix, tout traduit) : l'interface
-- dessine à travers un ui qui traduit chaque texte affiché et chaque libellé de bouton, case, onglet, section, curseur
-- et saisie. Un libellé garde son identifiant ImGui français (« ### ») : les mêmes boutons dans les deux langues.
local lblCache, lblCount = {}, 0
local function lbl(text)
  if type(text) ~= 'string' then return text end
  local cache = lblCache[L.lang]
  if cache == nil then
    cache = {}
    lblCache[L.lang] = cache
  end
  local hit = cache[text]
  if hit then return hit end
  local visible, id = text:match('^(.-)###(.*)$')
  if visible == nil then visible, id = text, text end
  local out = L.t(visible) .. '###' .. id
  if lblCount >= 2000 then
    lblCache, lblCount = { [L.lang] = {} }, 0
  end
  lblCache[L.lang][text], lblCount = out, lblCount + 1
  return out
end

local TRANSLATED = {
  text = function(real, s, ...) return real.text(L.t(s), ...) end,
  textWrapped = function(real, s, ...) return real.textWrapped(L.t(s), ...) end,
  textColored = function(real, s, ...) return real.textColored(L.t(s), ...) end,
  drawText = function(real, s, ...) return real.drawText(L.t(s), ...) end,
  setTooltip = function(real, s, ...) return real.setTooltip(L.t(s), ...) end,
  measureText = function(real, s, ...) return real.measureText(L.t(type(s) == 'string' and (s:match('^(.-)###') or s) or s), ...) end,
  button = function(real, s, ...) return real.button(lbl(s), ...) end,
  checkbox = function(real, s, ...) return real.checkbox(lbl(s), ...) end,
  slider = function(real, s, ...) return real.slider(lbl(s), ...) end,
  inputText = function(real, s, ...) return real.inputText(lbl(s), ...) end,
  tabItem = function(real, s, ...) return real.tabItem(lbl(s), ...) end,
  treeNode = function(real, s, ...) return real.treeNode(lbl(s), ...) end,
  selectable = function(real, s, ...) return real.selectable(lbl(s), ...) end,
  progressBar = function(real, f, size, overlay, ...) return real.progressBar(f, size, L.t(overlay), ...) end,
}

-- Hôte qui dessine en traduisant (créé une fois par hôte) et, si l'hôte le permet, avec le thème Racing 26
-- (src/skin.lua) : polices de l'app, boutons inclinés, interrupteurs. ui.skin, ui.skinText et ui.skinButton n'existent
-- qu'avec le thème ; ui.plainText : texte ImGui (infobulles).
function M.translating(host)
  if host.translating then return host end
  local real = host.ui
  local overrides = { plainText = function(s, ...) return real.text(L.t(s), ...) end }
  local okS, skin = false, nil
  -- une fonction de l'ui peut être une fonction C de CSP (cdata, J0) : appelable comme une fonction Lua
  local ffi = host.ffi
  local okA, missing = Skin.available(real, ffi)
  M.skinStatus = okA and 'actif' or ('indisponible : ui.' .. tostring(missing) .. ' absente')
  if okA and host.rgbm and host.vec2 then
    okS, skin = pcall(Skin.new, real, host.rgbm, host.vec2, function(s) return L.t(s) end, host.fontDir)
    if not okS then M.skinStatus = 'en échec : ' .. Util.truncate(tostring(skin), K.textMax.status) end
  end
  if okS and skin then
    for _, name in ipairs({ 'text', 'textWrapped', 'textColored', 'drawText', 'measureText', 'pushFont', 'popFont', 'checkbox' }) do
      overrides[name] = skin[name]
    end
    overrides.button = function(label, size) return skin.button(label, size, nil) end
    overrides.skin, overrides.skinText, overrides.skinButton = skin, skin.textAs, skin.button
  end
  local proxy = setmetatable({}, { __index = function(t, key)
    local own = overrides[key]
    if own ~= nil then
      rawset(t, key, own)
      return own
    end
    local value = real[key]
    local wrap = TRANSLATED[key]
    if wrap and Caps.isCallable(value, ffi) then
      local fn = function(...) return wrap(real, ...) end
      rawset(t, key, fn)
      return fn
    end
    return value
  end })
  return setmetatable({ ui = proxy, translating = true }, { __index = host })
end

local translated = setmetatable({}, { __mode = 'k' })
local skinnable = setmetatable({}, { __mode = 'k' })
local function hostFor(host, app)
  L.set(app.settings and app.settings.language)
  -- en français sans thème (hôte sans DWrite), rien à changer : l'hôte d'origine, sans détour ; la disponibilité du thème
  -- est évaluée une fois par hôte (pas à chaque image)
  if L.lang == 'fr' then
    local can = skinnable[host]
    if can == nil then
      local okA, missing = Skin.available(host.ui, host.ffi)
      can = okA == true
      skinnable[host] = can
      if not can then M.skinStatus = 'indisponible : ui.' .. tostring(missing) .. ' absente' end
    end
    if not can then return host end
  end
  local h = translated[host]
  if h == nil or h.ui == nil then
    h = M.translating(host)
    translated[host] = h
  end
  return h
end

-- Couleurs construites une seule fois (rgbm est fourni par l'hôte).
local function colors(state, host)
  if state.colors then return state.colors end
  local out = {}
  for status, c in pairs(STATUS_COLOR) do
    local ok, value = Util.call(host.rgbm, c[1], c[2], c[3], c[4])
    out[status] = ok and value or nil
  end
  state.colors = out
  return out
end

-- Meilleur tour d'un setup sur un état de piste (clé de l'enregistreur : « signature#pluie » si mouillé).
local function bestLap(app, signature, bucket)
  local best = app.recorder and app.recorder.laps and app.recorder.laps.best
  if best == nil or signature == nil then return nil end
  return best[bucket == 'pluie' and (tostring(signature) .. '#pluie') or signature]
end

-- Vos temps avec un setup (demande de Vincent du 22/10/2026 : « se baser sur mes temps à moi ») : tours
-- valides, même état de piste, par « famille » de setup (sans les réglages changés en roulant : sur la DTM,
-- un tour avec la répartition de freinage touchée au volant compte pour la version chargée). Statistiques de
-- l'enregistreur (Recorder.keepFamily : best, count, sum, traffic, incident ; de la séance : acBest, sessionBest,
-- sessionCount) ou nil.
local function realLaps(app, family, bucket)
  local fam = app.recorder and app.recorder.laps and app.recorder.laps.family
  if fam == nil or family == nil then return nil end
  return fam[bucket == 'pluie' and (tostring(family) .. '#pluie') or family]
end

-- Temps de référence de vos tours : meilleur tour (tour rapide) ou moyenne (course), ou nil. Audit C02 (21/12/2026) :
-- seulement les tours de la version elle-même ; ceux de l'essai complet ne sont jamais prêtés à une version partielle
-- (des réglages refusés y étaient) : M.trialLaps les donne à part.
local function versionLaps(app, e)
  local family = e.status == 'essai' and e.trial and e.trial.family or e.preview and e.preview.family or e.family
  return realLaps(app, family, e.bucket)
end

function M.trialLaps(app, e)
  return e.trialFamily and realLaps(app, e.trialFamily, e.bucket) or nil
end

-- Tour rapide : votre meilleur tour de la séance tel qu'AC le compte avec ce setup (demandes de Vincent du 09/11/2026 : les
-- mêmes temps que l'onglet d'informations du jeu, séance en cours), tours en trafic ou avec un incident compris ; course :
-- moyenne des tours analysés.
local function realTime(stats, kind)
  if stats == nil then return nil end
  if kind ~= 'race' then return Util.isFinite(stats.acBest) and stats.acBest or nil end
  -- tours de rythme de course (14/11/2026 : trafic et incidents comptés par AC compris, aussi en essai)
  return Memory.sessionTime(stats, kind)
end

-- Meilleur tour propre de la séance (sans trafic ni incident : celui de l'analyse) quand il diffère du meilleur tour d'AC :
-- son temps, false sans tour propre, nil s'il est le même.
M.comparisonTime = Memory.sessionTime
local function cleanBestApart(stats, kind)
  if kind == 'race' or stats == nil or not Util.isFinite(stats.acBest) then return nil end
  local clean = stats.sessionBest
  if Util.isFinite(clean) and math.abs(clean - stats.acBest) < K.lapTimeEps then return nil end
  return Util.isFinite(clean) and clean or false
end

-- Séance de course (demande de Vincent du 05/11/2026) : course lancée (rien ne se charge avant l'arrivée, arrêt au stand
-- compris) ; séance de course avant l'arrivée (le setup proposé l'est à l'arrivée) ; terminée (le setup proposé l'est pour
-- votre prochaine course).
local function raceRun(app)
  return app.raceRunning ~= nil and app.raceRunning() == true
end
local function raceIn(app)
  return app.raceIn ~= nil and app.raceIn() == true
end
local function raceEnd(app)
  return app.raceSession ~= nil and app.raceSession() == true and not raceRun(app)
end

-- Nombre de tours derrière votre temps (relecture du 15/11/2026) : course, ceux de la moyenne (tours de rythme de course) ;
-- tour rapide, les tours valides.
local function lapCount(stats, kind)
  if stats == nil then return 0 end
  if kind == 'race' then return (Memory.pace(stats)) end
  return stats.sessionCount or stats.clean or 0
end
M.lapCount = lapCount

-- Tours analysés pour une version en préparation, selon l'affinage en cours (course : rythme de course ; tour rapide :
-- tours propres) ; mêmes nombres partout (relecture du 15/11/2026).
local function pendingLaps(app, pending)
  local kind = (app.refine and app.refine.kind == 'race') and 'race' or 'quali'
  return lapCount(realLaps(app, pending.originFamily, pending.bucket), kind)
end
M.pendingLaps = pendingLaps

-- Tours de course analysés pour une version, trafic compris : « 12 tours de course analysés (dont 9 en trafic) ».
local function raceLapsLine(app, e)
  local f = realLaps(app, e.originFamily, e.bucket)
  local n, t, i = lapCount(f, 'race'), f and f.traffic or 0, f and f.incident or 0
  local s = n > 1 and 's' or ''
  local parts = {}
  if t > 0 then parts[#parts + 1] = t .. ' en trafic' end
  if i > 0 then parts[#parts + 1] = i .. ' avec incident' end
  return n .. ' tour' .. s .. ' de course analysé' .. s .. (#parts > 0 and (' (dont ' .. table.concat(parts, ', ') .. ')') or '')
end

-- vec2 réutilisable, créé une fois (aucune allocation par image).
local function vec(host, state, name)
  state.vecs = state.vecs or {}
  local v = state.vecs[name]
  if v == nil then
    local ok, made = Util.call(host.vec2, 0, 0)
    v = ok and made or nil
    state.vecs[name] = v
  end
  return v
end

-- ---------------------------------------------------------------------------
-- Éléments du tableau de bord
-- ---------------------------------------------------------------------------

local function colored(host, text, color)
  if host.ui.skinText then
    host.ui.skinText(text, color, false)
  elseif color then
    host.ui.textColored(text, color)
  else
    host.ui.text(text)
  end
end

-- Police CSP (ui.Font : Small, Title…) le temps de fn ; sans elle, police courante.
local function withFont(host, name, fn, ...)
  local ui = host.ui
  local fonts = Util.get(ui, 'Font')
  local pushed = false
  if type(fonts) == 'table' and fonts[name] ~= nil then pushed = Util.call(ui.pushFont, fonts[name]) end
  if not pushed then return fn(...) end
  local ok, err = pcall(fn, ...)
  Util.call(ui.popFont)
  if not ok then error(err, 0) end
end

-- Texte coloré qui revient à la ligne (couleur du texte poussée) ; sans pushStyleColor : texte coloré.
local function wrapped(host, text, color)
  local ui = host.ui
  if ui.skinText then
    ui.skinText(text, color, true)
    return
  end
  local styles = Util.get(ui, 'StyleColor')
  local pushed = color ~= nil and type(styles) == 'table' and styles.Text ~= nil and Util.call(ui.pushStyleColor, styles.Text, color)
  if color ~= nil and not pushed then
    ui.textColored(text, color)
  else
    ui.textWrapped(text)
  end
  if pushed then Util.call(ui.popStyleColor, 1) end
end

-- Texte secondaire, en petit, qui revient à la ligne (fenêtre étroite).
local function small(host, text, color)
  withFont(host, 'Small', wrapped, host, text, color)
end

-- Infobulle de l'élément précédent, au survol (texte brut : « % » sans danger), largeur bornée.
local function tip(host, text)
  if text == nil or text == '' then return end
  local ui = host.ui
  local okH, hovered = Util.call(ui.itemHovered)
  if not (okH and hovered) then return end
  Util.call(ui.tooltip, function()
    local pushed = Util.call(ui.pushTextWrapPosition, K.uiTooltipWidth)
    if ui.plainText then ui.plainText(text) else ui.text(text) end
    if pushed then Util.call(ui.popTextWrapPosition) end
  end)
end

-- Section repliable (en-tête encadré), ouverte d'office si open ; identifiant stable malgré un titre
-- qui change (« ### »), retrait réduit (densité).
local TREE_FRAMED, TREE_OPEN = 0x2, 0x20
local function section(host, title, id, open, fn)
  local ui = host.ui
  if ui.treeNode == nil then
    small(host, title, nil)
    fn()
    return
  end
  local styles = Util.get(ui, 'StyleVar')
  local pushed = type(styles) == 'table' and styles.IndentSpacing ~= nil
    and Util.call(ui.pushStyleVar, styles.IndentSpacing, K.uiIndent)
  ui.treeNode(title .. '###' .. id, TREE_FRAMED + (open and TREE_OPEN or 0), fn)
  if pushed then Util.call(ui.popStyleVar, 1) end
end

-- Tableau compact : colonnes ImGui sans bordure, largeurs en fractions de la largeur disponible ; une
-- cellule est un texte, ou { text, color, tip }. Sans colonnes : cellules sur une ligne.
local function grid(host, id, widths, rows)
  local ui = host.ui
  local hasColumns = ui.columns ~= nil and ui.nextColumn ~= nil
  if hasColumns then
    local okW, avail = Util.call(ui.availableSpaceX)
    ui.columns(#widths, false, id)
    if okW and Util.isFinite(avail) then
      for i = 1, #widths - 1 do Util.call(ui.setColumnWidth, i - 1, widths[i] * avail) end
    end
  end
  for _, row in ipairs(rows) do
    for i, cell in ipairs(row) do
      if type(cell) == 'table' then
        colored(host, cell.text, cell.color)
        tip(host, cell.tip)
      else
        ui.text(cell)
      end
      if hasColumns then
        ui.nextColumn()
      elseif i < #row then
        ui.sameLine()
      end
    end
  end
  if hasColumns then ui.columns(1, false) end
end

-- En-tête de colonne (discret, infobulle facultative).
local function head(palette, text, help)
  return { text = text, color = palette.muted, tip = help }
end

-- Chiffres clés en tuiles : autant par ligne que la largeur le permet, étiquette discrète, valeur en
-- grand (couleur de l'état), infobulle au survol. Sans dessin possible : une ligne par chiffre.
local function tiles(host, state, list, palette)
  local ui = host.ui
  local okW, avail = Util.call(ui.availableSpaceX)
  local okC, cursor = Util.call(ui.getCursor)
  local p, q = vec(host, state, 'tileA'), vec(host, state, 'tileB')
  if not (okW and okC and cursor and Util.isFinite(avail) and p and q) or ui.setCursor == nil or ui.drawText == nil then
    for _, t in ipairs(list) do
      colored(host, t.label .. ' : ' .. t.value, t.color)
      tip(host, t.tip)
    end
    return
  end
  local x0, y0 = cursor.x, cursor.y
  local gap, height = K.uiGap, K.uiTileHeight
  local perRow = math.max(1, math.min(#list, math.floor((avail + gap) / (K.uiTileMin + gap))))
  local width = (avail - gap * (perRow - 1)) / perRow
  for i, t in ipairs(list) do
    local x = x0 + ((i - 1) % perRow) * (width + gap)
    local y = y0 + math.floor((i - 1) / perRow) * (height + gap)
    p.x, p.y = x, y
    ui.setCursor(p)
    q.x, q.y = width, height
    ui.dummy(q)
    tip(host, t.tip)
    q.x, q.y = x + width, y + height
    if ui.skin then
      ui.skin.panel(x, y, x + width, y + height, palette.tile, 6)
    else
      Util.call(ui.drawRectFilled, p, q, palette.tile, 4)
    end
    p.x, p.y = x + 8, y + 4
    withFont(host, 'Small', ui.drawText, t.label, p, palette.muted)
    p.x, p.y = x + 8, y + 19
    local value = t.value
    if ui.skin then
      local okF, fitted = Util.call(ui.skin.fitIn, 'display', L.t(tostring(value)), Skin.SIZE.title, math.max(20, width - 16))
      if okF and fitted then value = fitted end
    end
    withFont(host, 'Title', ui.drawText, value, p, t.color or palette.text)
  end
end

-- Élément suivant sur la même ligne s'il y tient (libellé mesuré), sinon à la ligne.
local function nextInline(host, label)
  local ui = host.ui
  ui.sameLine()
  local okR, room = Util.call(ui.availableSpaceX)
  local need
  if ui.skin then
    local okB, w = Util.call(ui.skin.buttonWidth, label)
    need = okB and Util.isFinite(w) and w + 8 or nil
  else
    local okM, size = Util.call(ui.measureText, label:match('^(.-)###') or label)
    need = okM and type(size) ~= 'number' and size and Util.isFinite(size.x) and size.x + K.uiButtonPad or nil
  end
  if okR and need and Util.isFinite(room) and room < need then Util.call(ui.newLine) end
end

-- Bouton d'action (décision de Vincent du 22/10/2026 : « il faut que ce soit plus visible au niveau des
-- boutons ») : l'étape suivante en couleur pleine (primary : valider, enregistrer ; go : charger, confirmer ;
-- danger : écarter une version plus lente), pleine largeur si full. ui.button appelé directement (une erreur,
-- un identifiant en double, se voient) ; seules les couleurs passent par Util.call, autant retirées que posées.
local function actionButton(host, state, palette, label, style, full)
  local ui = host.ui
  if ui.skinButton then
    local size = full and vec(host, state, 'bigButton') or nil
    if size then size.x, size.y = -1, K.uiBigButtonHeight end
    return ui.skinButton(label, size, style)
  end
  local styles = Util.get(ui, 'StyleColor')
  local pushed = 0
  if style and type(styles) == 'table' then
    for _, slot in ipairs(BUTTON_STYLES) do
      local color = palette[style .. slot]
      if styles[slot] ~= nil and color ~= nil and Util.call(ui.pushStyleColor, styles[slot], color) then pushed = pushed + 1 end
    end
    local text = palette[style .. 'ButtonText']
    if styles.Text ~= nil and text ~= nil and Util.call(ui.pushStyleColor, styles.Text, text) then pushed = pushed + 1 end
  end
  local size = full and vec(host, state, 'bigButton') or nil
  if size then size.x, size.y = -1, K.uiBigButtonHeight end
  local clicked = ui.button(label, size)
  if pushed > 0 then Util.call(ui.popStyleColor, pushed) end
  return clicked
end

-- Carte : contenu en retrait, barre de couleur à gauche (dessinée après coup, sans rien recouvrir). Avec le thème :
-- panneau à coin coupé et filet de 3 px en haut à la couleur de l'état (Racing 26), dessiné avant le contenu à la hauteur
-- de l'image précédente, pour ne rien recouvrir.
local function card(host, state, color, fn)
  local ui = host.ui
  local okA, top = Util.call(ui.getCursor)
  local x, y = okA and top and top.x, okA and top and top.y
  local p, q = vec(host, state, 'cardA'), vec(host, state, 'cardB')
  if ui.skin and x and p and q then
    -- carte n de l'image (numérotées dans l'ordre d'affichage, remis à zéro à chaque image)
    state.cardIndex = (state.cardIndex or 0) + 1
    local key = state.cardIndex
    state.cardHeights = state.cardHeights or {}
    local h = state.cardHeights[key]
    local okW, avail = Util.call(ui.availableSpaceX)
    if h and okW and Util.isFinite(avail) then
      -- Racing 26 : panneau à coin coupé, filet de 3 px en haut à la couleur de l'état
      ui.skin.panel(x, y, x + avail, y + h, ui.skin.colors.panel, Skin.CUT)
      p.x, p.y = x, y
      q.x, q.y = x + avail - Skin.CUT, y + 3
      Util.call(ui.drawRectFilled, p, q, color, 0)
    end
    q.x, q.y = 1, 10
    Util.call(ui.dummy, q)
    Util.call(ui.indent, 14)
    fn()
    Util.call(ui.unindent, 14)
    q.x, q.y = 1, 4
    Util.call(ui.dummy, q)
    local okB, bottom = Util.call(ui.getCursor)
    if okB and bottom and Util.isFinite(bottom.y) then state.cardHeights[key] = math.max(0, bottom.y - y - 4) end
    q.x, q.y = 1, 4
    Util.call(ui.dummy, q)
    return
  end
  Util.call(ui.indent, K.uiIndent)
  fn()
  Util.call(ui.unindent, K.uiIndent)
  local okB, bottom = Util.call(ui.getCursor)
  if x and okB and bottom and p and q and Util.isFinite(bottom.y) and bottom.y > y then
    p.x, p.y = x, y
    q.x, q.y = x + 3, bottom.y - 4
    Util.call(ui.drawRectFilled, p, q, color, 1)
  end
end

-- ---------------------------------------------------------------------------
-- Mise en forme
-- ---------------------------------------------------------------------------

-- Temps au tour « m:ss.mmm », arrondi au millième d'abord (jamais « 1:60.000 »).
function M.lapTime(seconds)
  if not Util.isFinite(seconds) then return '—' end
  local ms = math.floor(seconds * 1000 + 0.5)
  return string.format('%d:%02d.%03d', math.floor(ms / 60000), math.floor(ms / 1000) % 60, ms % 1000)
end

-- Valeur physique d'un réglage avec son unité d'affichage.
local UNITS = {
  wing = { 1, '°', 1 }, pressure = { 1, ' psi', 1 }, spring = { 0.001, ' N/mm', 0 }, heave = { 0.001, ' N/mm', 0 },
  arb = { 1, ' N/m', 0 }, rod = { 1000, ' mm', 1 }, camber = { 1, '°', 1 }, brakeBias = { 100, ' %', 1 },
  brakePower = { 100, ' %', 0 }, diffPower = { 100, ' %', 0 }, limiter = { 100, ' %', 0 }, fuel = { 1, ' L', 0 },
  gear = { 1, '', 3 }, final = { 1, '', 3 },
}
function M.physicalText(kind, value)
  local u = UNITS[kind] or { 1, '', 3 }
  return Util.fmt(value and value * u[1], u[3]) .. u[2]
end

-- Écart signé « -0.330 s » (négatif : plus rapide).
-- Conserver le signe du temps affiché uniquement si la différence atteint la milliseconde arrondie.
local function signedDelta(value, compact)
  if math.abs(value) < K.lapTimeEps then return '0.000' end
  local magnitude = Util.fmt(math.abs(value), 3)
  if compact then magnitude = magnitude:gsub('^0', '') end
  return (value < 0 and '-' or '+') .. magnitude
end

function M.compactGain(gain)
  return signedDelta(-gain, true)
end

local function gainText(gain, suffix)
  return signedDelta(-gain) .. ' s' .. (suffix or '')
end

-- Durée réelle estimée d'un calcul (A13) : coût mesuré d'une évaluation, tranche et fréquence d'images.
-- lapsPerEval : tours simulés par évaluation (1 en qualification ; relais échantillonné en course).
function M.estimateSeconds(app, budget, lapsPerEval, kind)
  local evalMs = app.evalCost and app.evalCost(kind or 'quali') or nil
  if evalMs == nil then
    local d = app.discovery
    evalMs = d and d.simCurrent and d.simCurrent.evalMs
  end
  if not Util.isFinite(evalMs) then return nil end
  evalMs = evalMs * (lapsPerEval or 1)
  local fps = app.context and app.context.fps
  local slow = M.slowFrames(app)
  if not Util.isFinite(fps) or fps <= 0 then fps = Config.K.fpsNominal end
  -- images/s en chute : la tranche est réduite (A4), le calcul est d'autant plus long
  local slice = app.settings.sliceBudgetMs
  if slow then slice = slice * Config.K.slowFpsSliceFactor end
  local cpuMs = budget * evalMs * Config.K.optEstimateFactor
  return cpuMs / (slice * fps)
end

-- Durée affichée avant le lancement (§14.3) : estimée au budget réglé, à la fréquence d'images et à la
-- tranche réelles, jamais plafonnée (le budget ne dépend jamais du temps : résultat reproductible,
-- §10.5). Renvoie le texte et vrai si la durée dépasse la durée indicative (affichée en orange).
function M.durationText(estimate, target, slow)
  if estimate == nil then return ' (durée estimée après la découverte)', false end
  local text = ', durée estimée ≈ ' .. Util.fmt(estimate, 0) .. ' s'
  local long = estimate > target
  if long then text = text .. ' : plus de ' .. target .. ' s, baisser le budget dans l\'onglet Réglages pour aller plus vite' end
  if slow then text = text .. ' (images/s en chute, la tranche de calcul est réduite)' end
  return text, long
end

-- Images/s en chute (tranche de calcul réduite, A4) : règle de la colle (app.fpsSlow).
function M.slowFrames(app)
  local fps = app.context and app.context.fps
  return app.fpsSlow ~= nil and app.fpsSlow(fps) or false
end

-- Mode en ligne : en pause faute du réglage « Actif en ligne » ; sous le bandeau de pause, un bouton l'active en un
-- clic (constat de Vincent du 03/11/2026 : en ligne, il a basculé l'interrupteur ACTIF de l'en-tête, la case de
-- l'onglet RÉGLAGES restait introuvable).
M.ONLINE_ENABLE = 'Activer SetupLab en ligne###online_enable'
function M.onlineOffer(app)
  return app.inert ~= nil and app.context ~= nil and app.context.online == true and app.settings.onlineActive ~= true
end

-- Ligne d'état principale (une seule phrase, la plus importante d'abord).
function M.statusLine(app)
  if app.inert then return app.inert, 'pending' end
  if app.discoveryState == 'running' then return 'Découverte en cours…', 'pending' end
  if app.discoveryState == 'failed' then return 'Découverte interrompue : ' .. tostring(app.discoveryError), 'unavailable' end
  -- piste mouillée (D16 amendé le 21/10/2026) : setups pluie, humidité et eau de la piste
  if app.wet and app.wet.state == 'pluie' then
    return 'Piste mouillée : setups pluie (humidité ' .. Util.fmt((app.wet.wetness or 0) * 100, 0) .. ' %, eau '
      .. Util.fmt((app.wet.water or 0) * 100, 0) .. ' %).', 'pending'
  end
  if app.discoveryState == 'done' then
    return 'Découverte terminée (' .. Util.fmt(app.discovery and app.discovery.durationMs, 1) .. ' ms de calcul).', 'available'
  end
  return 'En attente du contexte voiture/circuit.', 'na'
end

-- Confiance du modèle : celle du dernier calcul terminé (composé retenu calibré ou non), sinon
-- calibration disponible pour un composé. Renvoie « calibré », « non calibré » ou « non calibré
-- (calibration disponible) ».
-- La vue et l'enregistrement doivent décrire le même choix, y compris après un tri.
function M.resultFor(q, entry)
  local e = entry or (q and q.decision)
  if e and (e.expired or e.status == 'écartée' or e.selectionNote) then return nil end
  if q and (not entry or q.decision == entry) and (q.expired or q.invalidConditions) then return nil end
  if e then return e.view end
  return q and q.state == 'done' and q.result or nil
end

function M.modelState(app)
  local latest, at = nil, nil
  for _, kind in ipairs(KINDS) do
    local q = app[kind]
    local result = M.resultFor(q)
    if result and (not at or (q.doneAt or 0) >= at) then latest, at = result, q.doneAt or 0 end
  end
  if latest and latest.ers and latest.ers.uncertain then return 'ERS incertain' end
  if latest then return latest.calibrated and 'calibré' or 'non calibré' end
  for _, c in pairs(app.calibrations or {}) do
    local r = c.result or c.previous
    if r and r.usable then return 'non calibré (calibration disponible)' end
  end
  return 'non calibré'
end

-- ---------------------------------------------------------------------------
-- Graphiques
-- ---------------------------------------------------------------------------

-- Profils de vitesse superposés (actuel, proposé) : v(s) normalisé, sans allocation par point.
local function plotProfiles(host, state, profiles, palette)
  local ui = host.ui
  local okW, width = Util.call(ui.availableSpaceX)
  local okC, origin = Util.call(ui.getCursor)
  if not (okW and okC and Util.isFinite(width) and origin) then return end
  width = math.max(100, width - 4)
  local height = Config.K.plotHeight
  if state.point == nil then
    local okP, point = Util.call(host.vec2, 0, 0)
    local okQ, corner = Util.call(host.vec2, 0, 0)
    if not (okP and okQ) then return end
    state.point, state.corner = point, corner
  end
  local point, corner = state.point, state.corner
  local vmax = 1
  for _, pr in ipairs(profiles) do
    for i = 1, #pr.profile.v do vmax = math.max(vmax, pr.profile.v[i]) end
  end
  corner.x, corner.y = origin.x + width, origin.y + height
  ui.drawRect(origin, corner, palette.na)
  for _, pr in ipairs(profiles) do
    local prof = pr.profile
    for i = 1, #prof.v do
      point.x = origin.x + prof.s[i] / prof.length * width
      point.y = origin.y + height - prof.v[i] / vmax * (height - 4)
      ui.pathLineTo(point)
    end
    ui.pathStroke(pr.color, false, 1.5)
  end
  point.x, point.y = width, height
  ui.dummy(point)
  small(host, 'Vitesse simulée le long du tour (0 à ' .. Util.fmt(vmax * 3.6, 0) .. ' km/h)'
    .. (#profiles > 1 and ' : orange = actuel, vert = proposé' or ''), palette.muted)
end

-- Équilibre par virage (§12.1) : une ligne par setup (actuel, proposé), virage par virage le long du
-- tour, autour de l'équilibre neutre (1) ; au-dessus survireur, au-dessous sous-vireur.
local function plotCorners(host, state, series, palette)
  local ui = host.ui
  local okW, width = Util.call(ui.availableSpaceX)
  local okC, origin = Util.call(ui.getCursor)
  if not (okW and okC and Util.isFinite(width) and origin) or state.point == nil then return end
  width = math.max(100, width - 4)
  local height = Config.K.plotHeight
  local point, corner = state.point, state.corner
  local span = 0.05
  for _, s in ipairs(series) do
    for _, c in ipairs(s.corners) do span = math.max(span, math.abs(c.balance - 1)) end
  end
  corner.x, corner.y = origin.x + width, origin.y + height
  ui.drawRect(origin, corner, palette.na)
  point.x, point.y = origin.x, origin.y + height / 2
  ui.pathLineTo(point)
  point.x = origin.x + width
  ui.pathLineTo(point)
  ui.pathStroke(palette.na, false, 1)
  for _, s in ipairs(series) do
    if #s.corners > 0 then
      for _, c in ipairs(s.corners) do
        point.x = origin.x + c.s / s.length * width
        point.y = origin.y + height / 2 - (c.balance - 1) / span * (height / 2 - 4)
        ui.pathLineTo(point)
      end
      ui.pathStroke(s.color, false, 1.5)
    end
  end
  point.x, point.y = width, height
  ui.dummy(point)
  small(host, 'Équilibre par virage (milieu = neutre, au-dessus survireur, au-dessous sous-vireur, ±'
    .. Util.fmt(span, 2) .. ') : orange = actuel, vert = proposé', palette.muted)
end

-- Graphiques d'un résultat : vitesse, puis équilibre par virage.
local function resultPlots(host, app, r, palette)
  if r.profileCurrent and r.profileProposed then
    plotProfiles(host, app.ui, {
      { profile = r.profileCurrent, color = palette.pending }, { profile = r.profileProposed, color = palette.available },
    }, palette)
  end
  if r.cornersCurrent and r.cornersProposed and r.profileCurrent then
    plotCorners(host, app.ui, {
      { corners = r.cornersCurrent, length = r.profileCurrent.length, color = palette.pending },
      { corners = r.cornersProposed, length = r.profileCurrent.length, color = palette.available },
    }, palette)
  end
end

-- ---------------------------------------------------------------------------
-- Détails d'un résultat (sections repliables)
-- ---------------------------------------------------------------------------

-- Composé retenu (D18) : changé ou conservé, imposé, comparatif au setup actuel, notes.
local function compoundLines(host, r, palette)
  local c = r.compound
  if c == nil then return end
  local parts = {}
  for _, e in ipairs(c.comparison) do
    parts[#parts + 1] = tostring(e.short or e.name) .. (e.use and e.use ~= 'sec' and (' (' .. e.use .. ')') or '') .. ' '
      .. Util.fmt(e.J, 2) .. (e.conflict and ' (hors fenêtre)' or '')
  end
  host.ui.textWrapped('Composé : ' .. tostring(c.name) .. ' (' .. (c.changed and 'changé' or 'conservé')
    .. (c.imposed and (', ' .. (c.rule == 'quali' and 'règle de qualification : le plus tendre' or 'imposé')) or '')
    .. ') ; critère au setup actuel : ' .. table.concat(parts, ' ; ') .. ' s')
  if c.note then wrapped(host, c.note, palette.pending) end
  if c.calibrationNote then wrapped(host, c.calibrationNote, palette.pending) end
end

-- Pneus par essieu (§8.6) : température mesurée contre la fenêtre, pressions à chaud prévues, idéale et
-- mesurée (tableau) ; surchauffe signalée (pression jamais abaissée), notes en dessous.
local function tyreLines(host, r, palette)
  local t = r.tyres
  if t == nil then return end
  local rows = { { head(palette, 'Pneus'), head(palette, 'Température'), head(palette, 'Fenêtre'),
    head(palette, 'À chaud (psi)', 'Pression à chaud : setup actuel › proposé'), head(palette, 'Idéale') } }
  local notes = {}
  for _, axle in ipairs({ 'F', 'R' }) do
    local e = t[axle]
    local name = axle == 'F' and 'Pneus avant' or 'Pneus arrière'
    local state = palette[e.state == 'surchauffe' and 'unavailable' or (e.state == 'froid' and 'pending' or 'na')]
    rows[#rows + 1] = {
      { text = axle == 'F' and 'Avant' or 'Arrière', color = state },
      { text = e.temp and (Util.fmt(e.temp, 0) .. ' °C') or (Util.fmt(e.tempUsed, 0) .. ' °C supposés'), color = state },
      e.lo and (Util.fmt(e.lo, 0) .. '–' .. Util.fmt(e.hi, 0) .. ' °C') or 'inconnue',
      Util.fmt(e.hotCurrent, 1) .. ' › ' .. Util.fmt(e.hotProposed, 1),
      { text = Util.fmt(e.ideal, 1), tip = e.hotMeasured and ('Mesurée : ' .. Util.fmt(e.hotMeasured, 1) .. ' psi') or nil },
    }
    if e.gasLawGap and math.abs(e.gasLawGap) > 0.5 then
      notes[#notes + 1] = { name .. ' : pression mesurée ' .. (e.gasLawGap > 0 and 'au-dessus' or 'en dessous') .. ' de la loi des gaz de '
        .. Util.fmt(math.abs(e.gasLawGap), 1) .. ' psi : calcul ancré sur la mesure.' }
    end
    if not e.anchored then
      notes[#notes + 1] = { name .. ' : pression à chaud estimée sans mesure (loi des gaz, H4) : recherche réduite à ±'
        .. Config.K.optRadiusReduced .. ' crans ; rouler un tour en température pour l\'ancrer.', palette.pending }
    end
    if e.spread then
      notes[#notes + 1] = { name .. ' — Intérieur − extérieur : ' .. Util.fmt(e.spread, 1) .. ' °C'
        .. (e.camberGuard and (' ; ' .. e.camberGuard) or '') }
    end
    if e.state == 'froid' then
      notes[#notes + 1] = { name .. ' sous la fenêtre sur le tour mesuré : pression calculée au plateau de la courbe.',
        palette.pending }
    end
  end
  grid(host, 'tyres', { 0.18, 0.22, 0.2, 0.24, 0.16 }, rows)
  for _, note in ipairs(notes) do wrapped(host, note[1], note[2]) end
  if not t.measured then
    wrapped(host, 'Pneus : aucun tour mesuré, température supposée au plateau de la courbe (A19).', palette.pending)
  end
end

-- ERS (§8.9) : stratégie optimisée contre le profil de la voiture, bilan d'énergie, zones de déploiement.
local function ersLines(host, r, palette)
  local e = r.ers and r.ers.proposed
  if e == nil then return end
  wrapped(host, 'ERS (à confirmer, H21 à H23) : stratégie optimisée ' .. M.lapTime(e.timeOptimized) .. ', profil « '
    .. tostring(e.profileName) .. ' » de la voiture ' .. M.lapTime(e.timeDefault) .. ', sans ERS ' .. M.lapTime(e.timeNone),
    palette.pending)
  host.ui.textWrapped('Énergie par tour : déployée ' .. Util.fmt(e.deployed, 0) .. ' kJ (limite ' .. Util.fmt(e.maxPerLap, 0)
    .. '), récupérée ' .. Util.fmt(e.recovered, 0) .. ' kJ ; batterie ' .. Util.fmt(e.socStart, 0) .. ' -> '
    .. Util.fmt(e.socEnd, 0) .. ' kJ sur ' .. Util.fmt(e.capacity, 0)
    .. (e.mode == 'race' and ' (régime établi)' or ' (pleine au départ : supposé)'))
  if e.bestProfile then
    host.ui.text('Meilleur profil du cockpit : ' .. e.bestProfile.index .. ' « ' .. tostring(e.bestProfile.name) .. ' » ('
      .. M.lapTime(e.bestProfile.time) .. ')')
  end
  local parts = {}
  for _, z in ipairs(e.zones) do
    parts[#parts + 1] = Util.fmt(z.s0, 0) .. '–' .. Util.fmt(z.s1, 0) .. ' m'
      .. (z.profile and ' (profil)' or (z.fraction and z.fraction < 1 and (' (' .. Util.fmt(z.fraction * 100, 0) .. ' %)') or ''))
  end
  if #parts > 0 then host.ui.textWrapped('Déployer : ' .. table.concat(parts, ' ; ')) end
  if e.fallbackDefault then small(host, 'Le profil de la voiture fait aussi bien que le plan : profil conservé.', palette.na) end
end

-- DRS simulé (H8) : zones, temps ouvert, vitesse de pointe, part du gain.
local function drsLines(host, r, palette)
  local drs = r.drs
  if drs == nil then return end
  wrapped(host, 'DRS (à confirmer, H8) : ouvert dans ' .. drs.zones .. ' zone(s), ' .. Util.fmt(drs.openTime, 1)
    .. ' s par tour, pointe ' .. Util.fmt(drs.vTop and drs.vTop * 3.6, 0) .. ' -> ' .. Util.fmt(drs.vTopOpen and drs.vTopOpen * 3.6, 0)
    .. ' km/h ; gain sans DRS ' .. Util.fmt(drs.gainNoDrs, 3) .. ' s, dont DRS ' .. Util.fmt(drs.share, 3) .. ' s', palette.pending)
end

-- Relais de course (§8.7) : tours, arrêts, carburant, usure, relais proposé, trafic.
local function raceLines(host, r, palette)
  local race = r.race
  local ui = host.ui
  wrapped(host, 'Course : ' .. race.laps .. ' tours (' .. race.lapsSource .. ') ; relais de ' .. race.stintLaps .. ' tours'
    .. (race.stops > 0 and (', ' .. race.stops .. ' arrêt(s) au stand (' .. (race.stopsBy or 'réservoir')
      .. ')') or ''),
    palette[(race.fuelState == 'impossible' or race.rules and race.rules.impossible) and 'unavailable'
      or race.assumed and 'pending' or 'available'])
  ui.textWrapped('Carburant : ' .. Util.fmt(race.fuelFrom, 0) .. ' -> ' .. Util.fmt(race.fuelStart, 0) .. ' L ('
    .. Util.fmt(race.fuelPerLap, 2) .. ' L/tour, source ' .. race.fuelSource .. ', marge ' .. Util.fmt(race.margin * 100, 0) .. ' %'
    .. (race.fuelState == 'réserve' and race.reserveLaps and (', réserve ' .. race.reserveLaps .. ' tour + '
      .. Util.fmt(race.safetyLiters, 0) .. ' L') or '') .. ')')
  -- avertissement carburant : avec les alertes du résultat (M.resultNotes, les deux écrans)
  -- règles de course d'AdvancedIA (1.5.12), seulement quand elles s'appliquent
  if race.rules then
    local parts = {}
    if race.rules.stops then parts[#parts + 1] = L.f('%s arrêt(s) obligatoire(s)', race.rules.stops) end
    if race.rules.maxStintMin then
      parts[#parts + 1] = L.f('relais de %s min au plus', Util.fmt(race.rules.maxStintMin, 0))
    end
    wrapped(host, L.t('Règles') .. ' AdvancedIA : ' .. table.concat(parts, ' · '), palette.text)
  end
  wrapped(host, 'Usure : ' .. Util.fmt(race.kmPerLapF, 2) .. ' / ' .. Util.fmt(race.kmPerLapR, 2) .. ' km virtuels par tour (avant / '
    .. 'arrière, ' .. race.kmSource .. ') ; température des pneus : ' .. race.tyreTemp,
    palette[race.kmSource == 'mesure' and 'na' or 'pending'])
  local s = r.stintProposed
  if s then
    ui.textWrapped('Relais proposé : ' .. M.lapTime(s.total) .. ' au total, meilleur tour ' .. M.lapTime(s.best) .. ', dégradation '
      .. Util.fmt(s.degradationPct, 2) .. ' %/tour' .. (s.critical and (', tour critique ' .. s.critical) or ', aucun tour critique'))
    ui.textWrapped('Équilibre (1 = neutre) : ' .. Util.fmt(s.balanceFirst, 3) .. ' au premier tour -> ' .. Util.fmt(s.balanceLast, 3)
      .. ' au dernier (usure)')
  end
  ui.textWrapped('Trafic : ' .. Util.fmt(race.trafficFraction * 100, 0) .. ' % des tours (aspiration ×' .. Util.fmt(race.slipstream, 2)
    .. (race.drs and ', DRS dans ses zones (à confirmer, H8)' or '') .. ') ; effet sur le tour moyen ' .. Util.fmt(r.traffic, 3)
    .. ' s')
end

-- Carburant de la règle tour rapide.
local function qualiFuelLines(host, r, palette)
  local f = r.fuel
  host.ui.textWrapped('Carburant (règle tour rapide) : ' .. Util.fmt(f.from, 0) .. ' -> ' .. Util.fmt(f.liters, 0)
    .. ' L (' .. Util.fmt(f.perLap, 2) .. ' L/tour, source ' .. f.source .. ')')
  if f.source ~= 'CSP' then
    wrapped(host, 'Consommation estimée par le modèle (marge de ' .. Util.fmt(Config.K.qualiFuelMarginModel * 100, 0)
      .. ' %) : après un tour en piste, relancer la découverte pour utiliser la mesure du jeu.', palette.pending)
  end
end

-- Piste mouillée (D16 amendé le 21/10/2026, décision de Vincent) : conditions retenues, hypothèses du modèle,
-- règle des aides (avant -> après, ou la raison de ne rien changer).
local AID_NAMES = { TRACTION_CONTROL = 'Antipatinage', ABS = 'ABS' }
-- Règle pluie d'une aide : avant -> après, ou la raison de ne rien changer.
local function aidText(section, e)
  local text = AID_NAMES[section] .. ' : '
  if not e.to then return text .. tostring(e.note) end
  return text .. tostring(e.from) .. ' -> ' .. e.to .. ' (règle pluie'
    .. ((e.slipFrom or e.slipTo) and (', glissement admis ' .. Util.fmt(e.slipFrom, 2) .. ' -> ' .. Util.fmt(e.slipTo, 2)) or '')
    .. ')' .. (e.assistNote and (' ; ' .. e.assistNote) or '')
end

-- État de la piste retenu par un calcul sous la pluie.
local function wetTrackText(c)
  return 'Piste : humidité ' .. Util.fmt((c.wetness or 0) * 100, 0) .. ' %, eau ' .. Util.fmt((c.water or 0) * 100, 0)
    .. ' % ; eau sous les pneus ' .. (Util.isFinite(c.waterMm) and (Util.fmt(c.waterMm, 2) .. ' mm, mesurée sur le dernier tour')
    or (Util.fmt(Conditions.depth(c), 1) .. ' mm, estimée'))
end

local function wetLines(host, q, r, palette)
  local c = q.conditions or {}
  host.ui.textWrapped(wetTrackText(c))
  wrapped(host, 'Modèle pluie à confirmer : film d\'eau selon le pneu, aquaplanage au-delà de ce que les rainures '
    .. 'évacuent (en v²), pneus plus froids ; vos tours mouillés le calibrent (calibration pluie, à part du sec).', palette.pending)
  for _, section in ipairs({ 'TRACTION_CONTROL', 'ABS' }) do
    local e = r.aids and r.aids[section]
    if e then wrapped(host, aidText(section, e), e.assistNote and palette.pending or nil) end
  end
end

-- Sections de détail d'un résultat, repliées (la course ouvre son relais).
local function resultDetails(host, kind, q, r, palette)
  if q.conditions and q.conditions.bucket == 'pluie' then
    section(host, 'Pluie : composé ' .. tostring(r.compound and r.compound.name or '—'), kind .. '_wet', true, function()
      wetLines(host, q, r, palette)
    end)
  end
  if kind == 'race' then
    local race = r.race
    section(host, 'Relais : ' .. race.laps .. ' tours, ' .. race.stops .. ' arrêt(s), départ ' .. Util.fmt(race.fuelStart, 0) .. ' L',
      'race_stint', true, function() raceLines(host, r, palette) end)
  elseif r.fuel and r.fuel.liters then
    section(host, 'Carburant : ' .. Util.fmt(r.fuel.liters, 0) .. ' L', 'quali_fuel', false, function()
      qualiFuelLines(host, r, palette)
    end)
  end
  if r.compound or r.tyres then
    local name = r.compound and r.compound.name
    section(host, 'Pneus et composé' .. (name and (' : ' .. tostring(name)) or ''), kind .. '_tyres', false, function()
      compoundLines(host, r, palette)
      tyreLines(host, r, palette)
    end)
  end
  if r.ers and r.ers.proposed then
    section(host, 'ERS', kind .. '_ers', false, function() ersLines(host, r, palette) end)
  end
  if r.drs then
    section(host, 'DRS', kind .. '_drs', false, function() drsLines(host, r, palette) end)
  end
end

-- Réglages proposés (valeur actuelle › proposée, crans, gain), triés par gain ; explication au survol.
local function changesTable(host, kind, r, palette)
  local ui = host.ui
  if #r.changes == 0 then
    if (r.deltas and (r.deltas.fuel or 0) ~= 0) or (r.compound and r.compound.changed) then return end
    for _, aid in pairs(r.aids or {}) do if aid.to ~= nil then return end end
  end
  if #r.changes == 0 and r.refined == 0 then
    wrapped(host, 'Recherche incomplète : aucun optimum raffiné. Augmenter la tranche de calcul ou le budget, puis relancer.',
      palette.pending)
    return
  elseif #r.changes == 0 then
    ui.text('Aucun réglage à changer : le setup actuel est le meilleur trouvé.')
    return
  end
  local okW, avail = Util.call(ui.availableSpaceX)
  local narrow = okW and Util.isFinite(avail) and avail < K.uiNarrow
  local help = 'Survoler un réglage : son explication, tirée de la simulation.'
  local rows = { narrow and { head(palette, 'Réglage', help), head(palette, 'Actuel › proposé'), head(palette, 'Gain (s)') }
    or { head(palette, 'Réglage', help), head(palette, 'Actuel'), head(palette, 'Proposé'), head(palette, 'Crans'),
      head(palette, 'Gain (s)') } }
  for _, c in ipairs(r.changes) do
    local from, to = M.physicalText(c.var.kind, c.from), M.physicalText(c.var.kind, c.to)
    local clicks = (c.clicks > 0 and '+' or '') .. c.clicks
    local why = Explain.text(c, L.lang)
    if c.atBound then why = (why and (why .. '\n') or '') .. 'À confirmer : optimum en limite de la plage explorée.' end
    local label = { text = c.var.label, color = c.atBound and palette.pending or nil, tip = why }
    local gain = c.atBound and { text = 'à confirmer', color = palette.pending, tip = 'Optimum en limite de la plage explorée.' }
      or (c.required and { text = 'requis', color = palette.pending,
        tip = 'Sans ce réglage, le setup proposé ne serait plus valide (hauteur minimale…) : pas un gain au chrono.' })
      or (r.partial and { text = '—', color = palette.muted })
      or { text = gainText(c.contribution), color = c.contribution >= K.lapTimeEps and palette.available or palette.muted }
    if narrow then
      rows[#rows + 1] = { label, from .. ' › ' .. to .. ' (' .. clicks .. ')', gain }
    else
      rows[#rows + 1] = { label, from, { text = to, color = palette.available }, clicks, gain }
    end
  end
  grid(host, 'changes_' .. kind, narrow and { 0.44, 0.38, 0.18 } or { 0.34, 0.19, 0.19, 0.12, 0.16 }, rows)
end

-- ---------------------------------------------------------------------------
-- Enregistrement, chargement, validation
-- ---------------------------------------------------------------------------

local KIND = {
  quali = {
    name = 'tour rapide', intro = 'Tour rapide : essai, journée circuit, hotlap, time attack, qualification',
    compute = 'Calculer le setup tour rapide', cancel = 'Annuler le calcul', rediscover = 'Relancer la découverte',
    saveLabel = 'Enregistrer le setup tour rapide', validate = 'Mesurer le gain réel', budgetKey = 'optBudgetEvalsQ',
    unit = ' évaluations',
    target = 'computeTargetQ', lapsPerEval = 1,
  },
  race = {
    name = 'course', intro = 'Course : relais, carburant, usure, trafic',
    compute = 'Calculer le setup course', cancel = 'Annuler le calcul course', rediscover = 'Relancer la découverte (course)',
    saveLabel = 'Enregistrer le setup course', validate = 'Mesurer le gain réel (course)', budgetKey = 'optBudgetEvalsC',
    unit = ' relais',
    target = 'computeTargetC', lapsPerEval = Config.K.raceMaxSamples + 1,
  },
}

-- Issue du dernier enregistrement de ce calcul (nom du fichier, ou raison du refus), sous le bouton : le
-- message du bandeau n'est plus visible quand la fenêtre défile (constat de Vincent du 21/10/2026).
local function saveLine(host, q, palette)
  local s = q.saveStatus
  if s then wrapped(host, s.text, palette[s.ok and 'available' or 'unavailable']) end
end

-- Chargement du setup enregistré dans la voiture (D8 amendé le 20/10/2026, en un clic depuis la 1.5.3 : décision de
-- Vincent du 02/11/2026), au stand, menu de setup ouvert ; la colle contrôle les gardes et fait la copie de
-- sauvegarde. Constat de Vincent du 22/10/2026 (« on ne voit pas le bouton de chargement ») : bouton en vert, pleine
-- largeur, l'état du stand à côté (au stand, arrêtée, menu de setup ouvert), le dernier refus dessous ; le suivi du
-- chargement sous lui (loadFollow).
local function loadLabel(_, kind)
  return 'Charger le setup ' .. KIND[kind].name .. ' dans la voiture'
end

-- État du stand et dernier refus du chargement de ce genre.
local function loadReadiness(host, app, kind, palette)
  local r = app.loadReady
  if r then
    local ready = r.pit and r.stopped and r.menu
    withFont(host, 'Small', function()
      colored(host, ready and 'Prêt à charger :' or 'Pour charger :', palette[ready and 'available' or 'pending'])
      for _, item in ipairs({ { r.grid and 'sur la grille, avant le départ' or 'au stand', r.pit }, { 'voiture arrêtée', r.stopped },
          { 'menu de setup ouvert', r.menu } }) do
        local text = item[1] .. (item[2] and ' (oui)' or ' (non)')
        nextInline(host, text)
        colored(host, text, palette[item[2] and 'available' or 'pending'])
      end
    end)
  end
  local note = app.loadNote
  if note and note.kind == kind then wrapped(host, note.text, palette.unavailable) end
end

-- Infobulle des boutons « Charger » (un clic depuis la 1.5.3).
local LOAD_TIP = 'Un clic remplace le setup en cours dans la voiture, modifications non enregistrées comprises ; une copie du '
  .. 'setup actuel est enregistrée juste avant quand elle sert.'

local function loadButton(host, app, intents, kind, palette)
  if not (app.saved and app.saved[kind]) then return end
  -- course en cours (05/11/2026) : rien ne se charge avant l'arrivée ; le fichier sert à la prochaine course
  if raceRun(app) then
    small(host, 'Enregistré pour votre prochaine course : ' .. tostring(app.saved[kind].name), palette.text)
    return
  end
  small(host, 'À charger : ' .. tostring(app.saved[kind].name), palette.text)
  loadReadiness(host, app, kind, palette)
  if actionButton(host, app.ui, palette, loadLabel(app, kind), 'go', true) then intents.load = kind end
  tip(host, LOAD_TIP)
end

-- where : endroit qui affiche le suivi (« result » : résultat ou affinage ; « memory » : mémoire du circuit), celui
-- où le chargement a été demandé.
local function loadFollow(host, app, _, kind, palette, where)
  if not (app.saved and app.saved[kind]) then return end
  if (where or 'result') ~= (app.loadWhere or 'result') then return end
  if where == 'memory' then
    local note = app.loadNote
    if note and note.kind == kind then wrapped(host, note.text, palette.unavailable) end
  end
  local check, test = app.loadCheck, app.loadTest
  if check and check.kind == kind then
    small(host, app.Loader.waiting(check), palette.muted)
  elseif test and test.kind == kind then
    wrapped(host, test.ok and ('Chargé et vérifié dans la voiture : ' .. tostring(test.path))
      or ('Dernier chargement : ' .. tostring(test.reason)), palette[test.ok and 'available' or 'pending'])
  end
end

-- Verdict d'une validation en jeu (§14.1) : conforme sous la tolérance, sinon écart à corriger.
function M.validationText(v)
  if v == nil then return nil end
  if v.state == 'running' then return 'Mesure du gain réel en cours…', 'na' end
  if v.state == 'failed' then return 'Mesure du gain réel impossible : ' .. tostring(v.error), 'unavailable' end
  if v.state ~= 'done' then return nil end
  local numbers = 'gain prévu ' .. Util.fmt(v.predicted, 3) .. ' s, mesuré ' .. Util.fmt(v.measured, 3) .. ' s'
  if v.conforming then
    -- audit C07 (21/12/2026) : sous la tolérance, le signe mesuré est dit ; une tolérance qui couvre le gain et la perte
    -- ne confirme pas le sens de l'effet
    local tol = Util.isFinite(v.tolerance) and v.tolerance or 0
    if Util.isFinite(v.measured) and Util.isFinite(v.predicted) and math.abs(v.predicted) <= tol then
      return 'Effet non établi : ' .. numbers .. ' (' .. (v.measured >= 0 and 'plus rapide' or 'plus lent') .. ', tolérance de '
        .. Util.fmt(tol, 2) .. ' s : elle couvre le gain comme la perte)', 'pending'
    end
    if Util.isFinite(v.measured) and Util.isFinite(v.predicted) and v.measured * v.predicted < 0 then
      return 'Conforme au modèle mais de signe opposé : ' .. numbers .. ' (tolérance de ' .. Util.fmt(tol, 2)
        .. ' s) : effet non établi', 'pending'
    end
    return 'Validé en jeu : ' .. numbers .. ' (conforme à ' .. Util.fmt(v.tolerance, 2) .. ' s près)', 'available'
  end
  return 'Écart en jeu : ' .. numbers .. ' (au-delà de ' .. Util.fmt(v.tolerance, 2) .. ' s) : recalibrer (onglet Mesure), '
    .. 'puis recalculer le setup', 'pending'
end

-- Boutons d'un résultat : enregistrer (en couleur tant que ce résultat n'est pas enregistré), mesurer le gain
-- réel ; puis le chargement (en vert) ; issues en dessous. refineOwnsLoad : le chargement est dans la carte
-- d'affinage (un seul bouton).
local function actionsRow(host, app, intents, kind, q, palette, refineOwnsLoad)
  local ui = host.ui
  local spec = KIND[kind]
  local saved = app.saved and app.saved[kind]
  local savedHere = q.saved and q.saved.ok and saved and saved.name == q.saved.name
  if actionButton(host, app.ui, palette, spec.saveLabel, (not savedHere and not refineOwnsLoad) and 'primary' or nil, false) then
    intents[kind .. 'Save'] = true
  end
  tip(host, 'Nouveau fichier à chaque clic (nom choisi, sinon …_AAAA-MM-JJ_HHhMMmSSs.ini), autant de fois que voulu ; '
    .. 'le setup actuel n\'est jamais modifié.')
  nextInline(host, spec.validate)
  if ui.button(spec.validate) then intents.validate = kind end
  tip(host, 'Gain réel contre gain prévu (§14.1) : un tour propre avec le setup d\'origine, puis avec le setup proposé chargé.')
  saveLine(host, q, palette)
  if not refineOwnsLoad then
    loadButton(host, app, intents, kind, palette)
    loadFollow(host, app, intents, kind, palette)
  end
  local text, color = M.validationText(app.validations and app.validations[kind])
  if text then wrapped(host, text, palette[color]) end
end

-- Icône de cadenas avant l'élément suivant (si CSP la fournit).
local function padlock(host, locked)
  local ui = host.ui
  local icon = Util.get(Util.get(ui, 'Icons'), locked and 'Padlock' or 'PadlockUnlocked')
  if icon == nil then return end
  if Util.call(ui.icon, icon, K.uiIconSize) then ui.sameLine() end
end

-- ---------------------------------------------------------------------------
-- Affinage (demande de Vincent du 21/10/2026)
-- ---------------------------------------------------------------------------

-- Les 4 étapes (demande de Vincent du 26/10/2026 : « être un peu plus clair », « guider un peu plus l'utilisateur ») :
-- Départ, Rouler, Essayer, Valider ; les mêmes noms partout (carte d'étape, versions, aide, notices). Faites en vert,
-- la suivante en bleu.
local STEPS = { 'Départ', 'Rouler', 'Essayer', 'Valider' }
local function stepsLine(host, palette, reached)
  withFont(host, 'Small', function()
    for i, label in ipairs(STEPS) do
      local text = i .. '. ' .. label
      if i > 1 then nextInline(host, text) end
      colored(host, text, palette[i <= reached and 'available' or (i == reached + 1 and 'accent' or 'muted')])
    end
  end)
end

-- Vos temps : « 1:58.432 (4 tours) » (moyenne en course), ou « — ».
local function realText(stats, kind)
  local t = realTime(stats, kind)
  if t == nil then return '—' end
  -- tour rapide : les tours propres de la séance (comme le meilleur tour affiché) ; course : ceux de l'analyse
  local n = lapCount(stats, kind)
  local s = n > 1 and 's' or ''
  local apart = cleanBestApart(stats, kind)
  if apart == false then return M.lapTime(t) .. ' (AC · aucun tour propre)' end
  if apart then return M.lapTime(t) .. ' (AC · propre ' .. M.lapTime(apart) .. ', ' .. n .. ' tour' .. s .. ')' end
  return M.lapTime(t) .. ' (' .. (kind == 'race' and 'moy. ' or '') .. n .. ' tour' .. s .. ')'
end

-- Une ligne d'un réglage changé : « Aileron arrière 6° › 2° (-0.341 s) » (négatif : plus rapide).
local function itemText(e, item)
  local c = item.change
  if c then
    return L.t(c.var.label) .. ' ' .. M.physicalText(c.var.kind, c.from) .. ' › ' .. M.physicalText(c.var.kind, c.to)
      .. (c.required and (' (' .. L.t('requis') .. ')')
        or (not e.selectionNote and not e.partial and not e.preview and c.contribution and (' (' .. gainText(c.contribution) .. ')') or ''))
  elseif item.compound then
    return (L.t('Composé de pneus : %s'):gsub('%%s', tostring(e.compound and e.compound.name), 1))
  end
  return L.t(AID_NAMES[item.aid] or item.aid) .. ' ' .. tostring(item.from) .. ' › ' .. tostring(item.to)
end

-- Réglages changés d'une version (demande de Vincent du 26/10/2026 : « un je valide globalement le setup ou alors un
-- petit bouton… modifier juste quelque chose… on désactive l'aileron arrière mais on garde le reste ») : un résumé,
-- tous gardés par défaut ; « Modifier… » ouvre la liste, réglage par réglage sous le titre de sa famille, chacun gardé
-- (vert) ou refusé (rouge) d'un clic. Après la validation : le résumé seul.
local function effectsList(host, app, intents, e, palette, kind)
  local groups = e.groups or {}
  if #groups == 0 then return end
  local editable = e.status == nil or e.status == 'essai'
  local kept, total, lines = 0, 0, {}
  for _, g in ipairs(groups) do
    for _, item in ipairs(g.items) do
      total = total + 1
      if item.keep then kept = kept + 1 end
      lines[#lines + 1] = itemText(e, item) .. (item.keep and '' or L.t(' · refusé'))
    end
  end
  local summary = total .. ' réglage' .. (total > 1 and 's' or '') .. ' changé' .. (total > 1 and 's' or '')
    .. (kept < total and (' · ' .. kept .. ' gardé' .. (kept > 1 and 's' or '')) or '')
  small(host, summary, palette[kept < total and 'pending' or 'muted'])
  tip(host, table.concat(lines, '\n'))
  if not editable then return end
  app.ui.modify = app.ui.modify or {}
  local key = kind .. '_' .. e.version
  local open = app.ui.modify[key] == true
  nextInline(host, 'Modifier…')
  if host.ui.button((open and 'Masquer le détail' or 'Modifier…') .. '###modify_' .. key) then app.ui.modify[key] = not open end
  tip(host, 'Pour garder la version sauf un ou plusieurs réglages : les refuser un par un (un réglage refusé garde son ancienne '
    .. 'valeur, dans cette version et dans les calculs suivants).')
  if not open then return end
  for _, g in ipairs(groups) do
    withFont(host, 'Small', function()
      local estimate = not e.partial and not e.preview and not e.selectionNote and g.measured and g.contribution
      local note = estimate and (' · ' .. (L.t('%s prévu'):gsub('%%s', gainText(estimate), 1))) or ''
      colored(host, L.t(g.label):upper() .. note, palette.muted)
    end)
    for _, item in ipairs(g.items) do
      local id = '###effect_' .. kind .. '_' .. e.version .. '_' .. item.key
      if item.required then
        colored(host, L.t('requis'), palette.pending)
      else
        if actionButton(host, app.ui, palette, (item.keep and 'Gardé' or 'Refusé') .. id, item.keep and 'go' or 'danger', false) then
          intents.effect = { version = e.version, key = item.key, keep = not item.keep }
        end
        tip(host, item.keep and 'Gardé : ce réglage sera dans la version validée. Un clic pour le refuser.'
          or 'Refusé : ce réglage garde son ancienne valeur, dans cette version et dans les calculs suivants. Un clic pour le garder.')
      end
      host.ui.sameLine()
      colored(host, itemText(e, item), palette[item.keep and 'text' or 'muted'])
    end
  end
  if kept < total and host.ui.button('Tout garder###keep_all_' .. key) then
    intents.effect = { version = e.version, key = '*', keep = true }
  end
end

-- Une version de l'affinage (décision de Vincent du 26/10/2026) : proposée (rien d'enregistré), essayée (fichier
-- d'essai chargé au stand, roulé), validée (fichier des réglages gardés). Modèle (données seules, pour les deux rendus) :
-- temps, état de l'essai, actions (libellé ImGui avec son identifiant, intention, infobulle). suffix : libellés de la
-- version en piste quand ce n'est pas la dernière.
function M.versionModel(app, r, e, kind, suffix)
  local v = 'v' .. e.version
  local m = { v = v, e = e, driven = r.driven == e.version, status = e.status }
  -- version partielle (audit C02) : ses propres tours seulement ; ceux de son essai complet sont dits à part
  local mine, before = versionLaps(app, e), realLaps(app, e.originFamily, e.bucket)
  local tMine, tBefore = realTime(mine, kind), realTime(before, kind)
  m.mine, m.before, m.tMine, m.tBefore = mine, before, tMine, tBefore
  if e.status == 'écartée' or e.expired then return m end
  local comparable, prior = Memory.sessionTime(mine, kind), Memory.sessionTime(before, kind)
  if m.driven or tMine then
    local line = 'Vos temps : ' .. v .. ' ' .. realText(mine, kind) .. ' ; avant ' .. realText(before, kind)
    local altered = e.trial and e.trial.text ~= (e.preview and e.preview.text or e.text)
    if not e.selectionNote and not altered and comparable and prior and comparable == tMine and prior == tBefore then
      local diff = prior - comparable
      m.realGain = diff
      line = line .. ' ; gain réel ' .. gainText(diff) .. ' (prévu ' .. gainText(e.gain) .. ')'
      if lapCount(mine, kind) >= 2 and lapCount(before, kind) >= 2 and math.abs(diff) > K.validateTolAbs then
        m.verdict = diff > 0 and 'faster' or 'slower'
      end
    end
    m.timesLine = line
  end
  local trial = M.trialLaps(app, e)
  if trial and realTime(trial, kind) then
    m.trialLine = L.f('Temps avec la sélection précédente · %s', realText(trial, kind))
  end
  local kept, total = 0, 0
  for _, g in ipairs(e.groups or {}) do
    for _, item in ipairs(g.items) do
      total = total + 1
      if item.keep then kept = kept + 1 end
    end
  end
  m.kept, m.total = kept, total
  local partial = kept < total and (' (' .. kept .. '/' .. total .. ' réglages)') or ''
  local base = app.fileBase and app.fileBase(kind, e.bucket) .. '_v' .. e.version or v
  m.base, m.laps = base, lapCount(mine, kind)
  local acts = {}
  m.actions = acts
  local running = raceRun(app)
  if e.status == nil and running then
    -- course en cours : pas d'essai ; la version validée est enregistrée pour votre prochaine course
    acts.validate = { label = 'Valider' .. partial .. ' · pour la prochaine course###Valider ' .. v .. suffix,
      short = 'Valider pour la prochaine course',
      intent = { refineJudge = { version = e.version, verdict = 'valider' } },
      tip = 'Enregistre tout de suite ' .. base .. '.ini (réglages gardés), pour votre prochaine course : rien n\'est chargé '
        .. 'pendant la course. Il devient le setup de référence de la course sur ce circuit, gardé en mémoire.' }
  elseif e.status == nil then
    local trial = base .. '_' .. (app.fileWords and app.fileWords().trial or 'essai')
    acts.try = { label = 'Essayer ' .. v .. suffix, intent = { refineJudge = { version = e.version, verdict = 'essayer' } },
      tip = 'Au stand, SetupLab écrit ' .. trial .. '.ini avec les réglages gardés et vérifie leur chargement. Validez pour '
        .. 'garder cette version.' }
    acts.validate = { label = 'Valider sans essai' .. partial .. ' · la met dans la voiture###Valider ' .. v .. suffix,
      intent = { refineJudge = { version = e.version, verdict = 'valider' } },
      tip = 'Enregistre tout de suite ' .. base .. '.ini (réglages gardés), sans l\'essayer, et le met dans la voiture ; il '
        .. 'devient le setup de référence de cette séance, gardé en mémoire pour ce circuit.' }
  elseif e.status == 'essai' then
    local saved = app.saved and app.saved[kind]
    m.fileThere = e.trial ~= nil and app.written[e.trial.file] == e.trial.hash and saved ~= nil and saved.path == e.trial.path
    if not m.driven and not m.fileThere then
      acts.try = { label = 'Essayer ' .. v .. suffix, intent = { refineJudge = { version = e.version, verdict = 'essayer' } } }
    end
    acts.validate = { label = 'Valider ' .. v .. partial .. '###Valider ' .. v .. suffix,
      intent = { refineJudge = { version = e.version, verdict = 'valider' } },
      tip = 'Enregistre ' .. base .. '.ini avec les réglages gardés et en fait le setup de référence de cette séance, gardé en '
        .. 'mémoire pour ce circuit.' }
  end
  -- Recommencer (décision de Vincent du 22/10/2026, plus parlant qu'« Écarter ») et Figer
  acts.restart = { label = 'Recommencer (ne pas garder ' .. v .. ')' .. suffix,
    intent = { refineJudge = { version = e.version, verdict = 'écarter' } }, style = m.verdict == 'slower' and 'danger' or nil,
    tip = e.status == 'validée'
      and ('Rétablit la référence précédente si elle reste disponible. Au stand, SetupLab peut la recharger et ranger le fichier '
        .. 'de cette version.')
      or ('Écarte cette version. Au stand, SetupLab peut recharger le setup précédent. Une nouvelle proposition suivra après vos '
        .. 'prochains tours.') }
  acts.lock = { label = 'Figer ' .. v .. suffix .. ' (cadenas)', intent = { refineLock = e.version },
    tip = 'Valide (réglages gardés) et verrouille : gardé en mémoire pour ce circuit, cette séance et cet état de piste, '
      .. 'proposé à chaque visite ; l\'affinage automatique s\'arrête. Déverrouillable (onglet Mémoire).' }
  return m
end

local function apply(intents, intent)
  for k, value in pairs(intent) do intents[k] = value end
end

-- Rendu ImGui d'une version : un seul bouton principal à la fois ; les autres choix en petit dessous.
local function versionBlock(host, app, intents, r, e, palette, suffix, kind)
  local ui = host.ui
  local m = M.versionModel(app, r, e, kind, suffix)
  local v, driven, acts = m.v, m.driven, m.actions
  if e.expired then small(host, v .. ' · ' .. e.expired, palette.pending) return end
  if e.selectionNote then wrapped(host, e.selectionNote, palette.pending) end
  if e.status == 'écartée' then
    small(host, v .. ' non gardée : pas reproposée.' .. (driven and ' Encore dans la voiture : charger la référence au stand.' or ''),
      palette[driven and 'pending' or 'muted'])
    return
  end
  local function timesLine()
    if m.trialLine then small(host, m.trialLine, palette.muted) end
    if m.timesLine == nil then return end
    wrapped(host, m.timesLine, palette[m.verdict == 'slower' and 'unavailable' or (m.verdict == 'faster' and 'available' or 'muted')])
    if m.verdict == 'slower' then
      wrapped(host, v .. ' est plus lente en réalité que votre setup d\'avant : ne pas la garder (Recommencer) ?',
        palette.unavailable)
    end
  end
  local before, tBefore, laps = m.before, m.tBefore, m.laps
  if e.status == nil then
    -- en piste : provisoire, l'analyse continue jusqu'au retour au stand (décision de Vincent du 22/10/2026)
    local ready = e.ready ~= false
    local analyzed = lapCount(before, kind)
    stepsLine(host, palette, 2)
    if not e.selectionNote then
      tBefore = Memory.sessionTime(before, kind)
      wrapped(host, v .. (ready and ' prête : gain prévu ' or ' en préparation : gain prévu provisoire ') .. Util.fmt(e.gain, 3) .. ' s'
        .. (tBefore and (' ; objectif estimé ' .. M.lapTime(tBefore - e.gain) .. ' (votre ' .. M.lapTime(tBefore)
          .. ' moins le gain prévu)') or (kind == 'race' and ' ; roulez un tour de course pour un objectif sur vos temps'
            or ' ; roulez un tour propre pour un objectif sur vos temps')), palette.accent)
    end
    if raceRun(app) or (raceIn(app) and not ready) then
      small(host, 'SetupLab continue d\'analyser vos tours de course (' .. raceLapsLine(app, e) .. ') ; elle vous sera proposée '
        .. 'à l\'arrivée, pour votre prochaine course. Rien n\'est chargé pendant la course.', palette.pending)
    elseif not ready then
      small(host, 'SetupLab continue d\'analyser vos tours (' .. analyzed .. ' analysé' .. (analyzed > 1 and 's' or '')
        .. ') ; elle sera prête à votre retour au stand.', palette.pending)
    end
    effectsList(host, app, intents, e, palette, kind)
    if acts.try then
      if actionButton(host, app.ui, palette, acts.try.label, nil, true) then apply(intents, acts.try.intent) end
      tip(host, acts.try.tip)
    end
    if ui.button(acts.validate.label) then apply(intents, acts.validate.intent) end
    tip(host, acts.validate.tip)
    nextInline(host, acts.restart.label)
  elseif e.status == 'essai' then
    stepsLine(host, palette, (driven and laps > 0) and 3 or 2)
    if driven then
      wrapped(host, v .. ' en essai : dans la voiture', palette.available)
    elseif m.fileThere then
      wrapped(host, v .. ' en essai : ' .. tostring(e.trial.file) .. ' — à charger au stand', palette.accent)
    else
      wrapped(host, v .. ' en essai : pas dans la voiture', palette.accent)
    end
    timesLine()
    if not driven and m.fileThere then
      small(host, 'Étape suivante : la charger au stand (bouton vert ci-dessous) et rouler.', palette.accent)
    elseif not driven then
      small(host, '« Essayer ' .. v .. ' » la met dans la voiture (un clic, au stand).', palette.accent)
      if actionButton(host, app.ui, palette, acts.try.label, 'primary', false) then apply(intents, acts.try.intent) end
    elseif laps == 0 then
      small(host, kind == 'race' and 'Roulez au moins un tour de course avec elle, puis validez-la.'
        or 'Roulez au moins un tour propre avec elle, puis validez-la.', palette.accent)
    end
    effectsList(host, app, intents, e, palette, kind)
    if actionButton(host, app.ui, palette, acts.validate.label, nil, true) then apply(intents, acts.validate.intent) end
    tip(host, acts.validate.tip)
  else
    stepsLine(host, palette, 4)
    wrapped(host, v .. ' : ' .. tostring(e.file) .. ' — ' .. e.status .. (driven and not e.trialInCar and ' (en piste)' or ''),
      palette[driven and 'available' or 'text'])
    timesLine()
    if e.trialInCar then
      small(host, 'L\'essai complet est encore dans la voiture : charger ' .. v .. ' (réglages gardés) au stand.', palette.pending)
    elseif not driven then
      small(host, 'Étape suivante : la charger au stand (bouton vert ci-dessous).', palette.accent)
    end
    effectsList(host, app, intents, e, palette, kind)
  end
  if actionButton(host, app.ui, palette, acts.restart.label, acts.restart.style, false) then apply(intents, acts.restart.intent) end
  tip(host, acts.restart.tip)
  nextInline(host, acts.lock.label)
  padlock(host, true)
  if ui.button(acts.lock.label) then apply(intents, acts.lock.intent) end
  tip(host, acts.lock.tip)
end

-- Carte du mode affinage : phase et raison d'attente, dernière version et son chargement au stand,
-- historique (prévu, roulé). Renvoie vrai si la carte affiche le chargement du genre (un seul bouton
-- « Charger » par onglet : identifiant ImGui unique).
local function refineCard(host, app, intents, kind, palette)
  local r = app.refine
  if not (r and r.kind == kind) then return false end
  if kind ~= 'race' and app.start and app.start[kind] == nil then
    small(host, 'Choisissez d\'abord le point de départ (carte du haut).', palette.accent)
    return false
  end
  local ui = host.ui
  local name = KIND[kind].name
  card(host, app.ui, palette[r.active and 'accent' or 'na'], function()
    colored(host, 'Affinage ' .. name .. (r.active and '' or ' (arrêté)') .. (r.version > (r.base or 0) and (' — v' .. r.version) or ''),
      palette[r.active and 'accent' or 'na'])
    local laps = kind == 'race' and ' tours de course' or ' tours propres'
    tip(host, 'Un calcul ' .. (app.settings.refineLaps > 1 and ('tous les ' .. app.settings.refineLaps .. laps)
      or (kind == 'race' and 'à chaque tour de course' or 'à chaque tour propre'))
      .. ' ; chaque setup proposé est annoncé à l\'écran ; rien n\'est enregistré avant « Valider » ; '
      .. 'l\'essayer au stand (un clic), trier ses réglages, puis valider ; jusqu\'à l\'arrêt.')
    -- version en piste (si ce n'est pas la dernière) et dernière version : à valider, écarter ou figer, puis à
    -- charger (décisions de Vincent du 21/10/2026 : « on valide ou on ne valide pas à chaque étape »)
    local last, inCar = nil, nil
    for _, e in ipairs(r.history) do
      if e.version and e.version == r.version then last = e end
      if e.version and r.driven and e.version == r.driven then inCar = e end
    end
    local pending = last and last.status == nil and last or nil
    if r.active then
      local phase
      if r.needsDiscovery then
        phase = 'Nouvelle découverte au stand, puis nouveau calcul.'
      elseif r.phase == 'calcul' then
        phase = (app.pendingComputes and app.pendingComputes[kind]) and 'Calcul en attente de la découverte…' or 'Calcul en cours…'
      elseif r.nextAt and app.now < r.nextAt then
        phase = 'Nouvel essai dans ' .. Util.fmt(r.nextAt - app.now, 0) .. ' s.'
      elseif r.due then
        phase = 'Nouveau calcul dès la fin des tâches en cours.'
      elseif pending then
        phase = 'v' .. pending.version .. ' attend votre avis ; nouvelle analyse ' .. (app.settings.refineLaps > 1
          and ('après ' .. app.settings.refineLaps .. (kind == 'race' and ' tours de course (' or ' tours propres (') .. r.laps
            .. ' / ' .. app.settings.refineLaps .. ').')
          or (kind == 'race' and 'au prochain tour de course.' or 'au prochain tour propre.'))
      elseif app.settings.refineLaps > 1 then
        phase = (kind == 'race' and 'Tours de course : ' or 'Tours propres : ') .. r.laps .. ' / ' .. app.settings.refineLaps
          .. ' avant le prochain calcul.'
      else
        phase = kind == 'race' and 'Nouveau calcul au prochain tour de course (données nouvelles).'
          or 'Nouveau calcul au prochain tour propre (données nouvelles).'
      end
      small(host, phase, palette.muted)
      if r.waiting then wrapped(host, r.waiting, palette.pending) end
    end
    if inCar and inCar ~= last then versionBlock(host, app, intents, r, inCar, palette, ' (en piste)', kind) end
    if last then versionBlock(host, app, intents, r, last, palette, '', kind) end
    if r.active then
      loadButton(host, app, intents, kind, palette)
      loadFollow(host, app, intents, kind, palette)
    end
    if #r.history > 0 then
      -- vos temps d'abord (demande de Vincent du 22/10/2026) ; temps simulés au survol de la version
      local rows = { { head(palette, 'Version'),
        head(palette, 'Vos tours', kind == 'race' and 'Moyenne de vos tours valides avec cette version'
          or 'Votre meilleur tour de la séance avec cette version (chrono d\'AC)'),
        head(palette, 'Gain prévu'),
        head(palette, 'Gain réel', 'Vos temps avec le setup de départ du calcul, moins vos temps avec cette version'),
        head(palette, 'Avis', 'Validée, non gardée ou à juger') } }
      for i = #r.history, math.max(1, #r.history - K.uiHistoryRows + 1), -1 do
        local e = r.history[i]
        local mine = e.version and versionLaps(app, e) or nil
        local before = e.version and realLaps(app, e.originFamily, e.bucket) or nil
        local tm, tb = Memory.sessionTime(mine, kind), Memory.sessionTime(before, kind)
        local pending = e.expired or e.selectionNote or (e.trial and e.trial.text ~= (e.preview and e.preview.text or e.text))
        if pending or tm ~= realTime(mine, kind) or tb ~= realTime(before, kind) then tb = nil end
        rows[#rows + 1] = {
          { text = e.version and ('v' .. e.version) or '—', color = e.version and palette.text or palette.muted,
            tip = e.expired or e.selectionNote or (e.file or e.note or '') .. '\nTemps simulés par le modèle (calé sur vos tours) : départ '
              .. M.lapTime(e.timeCurrent) .. ', prévu ' .. M.lapTime(e.timeProposed) },
          { text = e.version and realText(mine, kind) or (e.note or '—'), color = tm and palette.text or palette.muted },
          { text = pending and '—' or gainText(e.gain), color = not pending and e.gain > 0 and palette.available or palette.muted },
          { text = (tm and tb) and gainText(tb - tm) or '—',
            color = (tm and tb) and palette[(tb - tm) > 0 and 'available' or 'unavailable'] or palette.muted },
          { text = e.status == 'écartée' and 'non gardée' or e.status or (e.version and 'à juger' or (e.count and ('×' .. e.count)
            or '—')),
            color = e.status == 'validée' and palette.available or palette.muted },
        }
      end
      withFont(host, 'Small', function() grid(host, 'refine_' .. kind, { 0.15, 0.24, 0.18, 0.25, 0.18 }, rows) end)
    end
    if r.active then
      if ui.button('Arrêter l\'affinage (' .. name .. ')') then intents.refineStop = true end
      if app.auto then tip(host, 'SetupLab actif : l\'arrêt le met aussi en veille.') end
    elseif ui.button('Relancer l\'affinage (' .. name .. ')') then
      intents.refineStart = kind
    end
  end)
  return r.active
end

-- ---------------------------------------------------------------------------
-- Onglets Tour rapide et Course
-- ---------------------------------------------------------------------------

-- Lancement, attente, progression ou refus du calcul ; bouton d'affinage.
local function computeArea(host, app, intents, kind, palette)
  local ui = host.ui
  local spec = KIND[kind]
  local q = app[kind]
  local blocker = 'colle non prête'
  if app.qualiBlocker then blocker = app.qualiBlocker() end
  -- course (décision de Vincent du 26/10/2026) : qualification validée, montée, nombre de tours (encadré au-dessus)
  local raceWhy = nil
  if blocker == nil and kind == 'race' and app.raceBlocker then
    raceWhy = app.raceBlocker()
    blocker = raceWhy
  end
  -- découverte en cours : le bouton reste, le calcul suivra la découverte
  if app.discoveryState == 'running' and not app.inert then blocker = nil end
  local checking = app.setupWait and app.setupWait()
  if app.pendingComputes and app.pendingComputes[kind] then
    wrapped(host, 'Calcul ' .. spec.name .. ' lancé dès la fin de la découverte…', palette.pending)
    if ui.button(spec.cancel) then intents[kind .. 'Cancel'] = true end
  elseif q and q.state == 'running' then
    local o = q.opt
    local fraction = Util.clamp(o.evaluations / math.max(1, q.budget), 0, 1)
    local size = vec(host, app.ui, 'bar')
    if size then size.x, size.y = -1, 0 end
    Util.call(ui.progressBar, fraction, size, L.f('%s : %s / %s', L.t(o.phase), o.evaluations, q.budget))
    if ui.button(spec.cancel) then intents[kind .. 'Cancel'] = true end
    if o.currentJ and Util.isFinite(o.bestJ) then
      ui.sameLine()
      small(host, 'Meilleur gain provisoire : ' .. Util.fmt(o.currentJ - o.bestJ, 3) .. ' s (critère pénalisé)', palette.muted)
    end
  elseif checking then
    small(host, checking, palette.pending)
  elseif raceWhy then
    small(host, 'Calcul course en attente : ' .. raceWhy .. '.', palette.pending)
  elseif blocker then
    wrapped(host, 'Calcul indisponible : ' .. blocker, palette.pending)
    if app.discoveryState == 'failed' and ui.button(spec.rediscover) then intents.rediscover = true end
  else
    local budget = app.settings[spec.budgetKey]
    if ui.button(spec.compute) then intents[kind .. 'Start'] = true end
    tip(host, 'Un calcul complet depuis le setup en cours (' .. budget .. spec.unit .. ').')
    if not (app.refine and app.refine.kind == kind) then
      local label = 'Affinage automatique (' .. spec.name .. ')'
      nextInline(host, label)
      if ui.button(label) then intents.refineStart = kind end
      tip(host, 'Calcule tout de suite et annonce chaque setup amélioré (rien n\'est enregistré avant « Valider »), puis recalcule '
        .. (app.settings.refineLaps > 0 and ('tous les ' .. app.settings.refineLaps
          .. (kind == 'race' and ' tour(s) de course avec le même setup' or ' tour(s) propre(s) avec le même setup'))
          or 'en continu (chaque tour roulé affine la calibration)') .. ', jusqu\'à l\'arrêt. Le chargement se fait au stand, '
        .. 'en un clic.')
    end
    local estimate = M.estimateSeconds(app, budget, spec.lapsPerEval, kind)
    local text, long = M.durationText(estimate, Config.K[spec.target], M.slowFrames(app))
    small(host, L.t(budget .. spec.unit) .. L.t(text), long and palette.pending or palette.muted)
  end
  if q and q.state == 'failed' then
    wrapped(host, 'Calcul en échec : ' .. tostring(q.error), palette.unavailable)
  elseif q and q.state == 'cancelled' then
    small(host, 'Calcul annulé.', palette.na)
  end
  if q and q.state == 'done' and q.stale then wrapped(host, q.stale, palette.pending) end
end

-- Chiffres clés d'un résultat ; la phrase complète au survol.
local function resultTiles(host, app, kind, q, r, palette)
  local gain = (r.timeCurrent or 0) - (r.timeProposed or 0)
  local pct = Util.fmt(math.abs(gain) / math.max(1, r.timeCurrent or 1) * 100, 2) .. ' %'
  local summary
  local pending = 0
  for _, c in ipairs(r.changes) do
    if c.atBound and not r.partial then pending = pending + math.max(0, c.contribution) end
  end
  if kind == 'race' then
    summary = 'Tour moyen du relais : actuel ' .. M.lapTime(r.timeCurrent) .. ' -> proposé ' .. M.lapTime(r.timeProposed)
      .. ' (' .. gainText(gain, ' par tour, ') .. pct .. ')'
  else
    summary = 'Tour prévu : actuel ' .. M.lapTime(r.timeCurrent) .. ' -> proposé ' .. M.lapTime(r.timeProposed)
      .. ' (' .. gainText(gain, ', ') .. pct
      .. (pending > 0 and (', dont ' .. Util.fmt(pending, 3) .. ' s sur des réglages à confirmer') or '') .. ')'
  end
  -- vos temps d'abord (demande de Vincent du 22/10/2026) ; les temps simulés au survol
  local stats = realLaps(app, q.discovery and q.discovery.family, q.conditions and q.conditions.bucket or 'sec')
  local mine, comparable = realTime(stats, kind), Memory.sessionTime(stats, kind)
  local simulated = 'Temps simulés par le modèle (calé sur vos tours) : ' .. summary
  tiles(host, app.ui, {
    { label = kind == 'race' and 'Votre tour moyen' or 'Votre meilleur tour', value = mine and M.lapTime(mine) or '—',
      color = kind ~= 'race' and mine and palette.best or nil,
      tip = (mine and ('Avec le setup actuel : ' .. realText(stats, kind) .. '.')
        or (kind == 'race' and 'Roulez un tour de course avec ce setup.' or 'Roulez un tour propre avec ce setup.'))
        .. '\n' .. simulated },
    { label = 'Objectif estimé', value = comparable and M.lapTime(comparable - gain) or '—', color = palette.available,
      tip = 'Votre temps moins le gain prévu.\n' .. simulated },
    { label = (kind == 'race' and 'Gain par tour · ' or 'Gain · ') .. pct, value = gainText(gain), tip = summary,
      color = palette[gain >= K.lapTimeEps and 'available' or 'na'] },
    { label = 'Modèle', value = r.calibrated and 'calibré' or 'non calibré', color = palette[r.calibrated and 'available' or 'pending'],
      tip = r.calibrated and 'Modèle calibré.' or 'Confiance basse : modèle non calibré (§9). Gains indicatifs, à vérifier en piste.' },
  }, palette)
  if pending > 0 then
    small(host, 'Dont ' .. Util.fmt(pending, 3) .. ' s sur des réglages à confirmer (optimum en limite de la plage explorée).',
      palette.pending)
  end
end

-- Alertes d'un résultat : { text, color (clé de palette), small (petite police), key } ; partagées avec les pages
-- Racing 26 (src/dash.lua).
-- conditions (tableau de bord) : celles du calcul affiché ; sous la pluie, l'état de la piste et la règle des aides sont dits
-- ici (23/12/2026 : le texte renvoyait à une « section Pluie » que le tableau de bord n'a jamais eue).
function M.resultNotes(kind, bucket, r, conditions)
  local out = {}
  local function add(text, color, isSmall, key) out[#out + 1] = { text = text, color = color, small = isSmall, key = key } end
  if bucket == 'pluie' then
    add('Setup pluie : composé ' .. tostring(r.compound and r.compound.name or '—') .. '. Modèle pluie encore en rodage : '
      .. 'vos tours sous la pluie le calibrent, à part du sec.', 'pending', true)
    if conditions then
      add(wetTrackText(conditions), nil, true, 'wet')
      for _, section in ipairs({ 'TRACTION_CONTROL', 'ABS' }) do
        local e = r.aids and r.aids[section]
        if e then add(aidText(section, e), e.assistNote and 'pending' or nil, true, 'wet') end
      end
    end
  end
  if r.fallback then add(r.fallback, 'pending') end
  for _, axle in ipairs({ 'F', 'R' }) do
    local e = r.tyres and r.tyres[axle]
    if e and e.state == 'surchauffe' then
      add((axle == 'F' and 'Pneus avant' or 'Pneus arrière') .. ' en surchauffe : pression à froid jamais abaissée '
        .. '(une pression plus basse chauffe davantage, à confirmer) ; surveiller la température au prochain relais.',
        'unavailable')
    end
  end
  if not r.calibrated then
    add('Confiance basse : modèle non calibré (§9). Gains indicatifs, à vérifier en piste.', 'pending', true, 'calibration')
  end
  if r.ers and r.ers.uncertain then
    local e = r.ers.proposed.converged == false and r.ers.proposed or r.ers.current
    add(L.f('ERS instable après %s tours. Écart de charge de %s kJ. Gain incertain.',
      tostring(e.lapsReplayed or '?'), Util.fmt(e.drift, 1)), 'pending', nil, 'ers')
  end
  if r.race and r.race.rules and r.race.rules.problem then
    add(r.race.rules.problem, 'unavailable')
  end
  if r.minHeightWarning then add(r.minHeightWarning, 'unavailable') end
  -- audit R04 : pressions gauche et droite différentes sur un essieu, simulées à leur moyenne
  for _, s in ipairs(r.pressureSplit or {}) do
    add(string.format(s.axle == 'F' and 'Pressions avant gauche et droite différentes (%s / %s psi) : le modèle calcule '
      .. 'avec leur moyenne (%s psi), l\'écart est gardé dans le fichier ; surveiller la température de chaque pneu.'
      or 'Pressions arrière gauche et droite différentes (%s / %s psi) : le modèle calcule avec leur moyenne (%s psi), '
      .. 'l\'écart est gardé dans le fichier ; surveiller la température de chaque pneu.',
      Util.fmt(s.lo, 1), Util.fmt(s.hi, 1), Util.fmt(s.mean, 1)), 'pending', true, 'pressure')
  end
  -- carburant (audit R02 du 21/12/2026) : relais impossible, réserve réduite, réservoir trop petit, consommation bornée
  local race = kind == 'race' and r.race or nil
  local from = race and race.fuelFrom or r.fuel and r.fuel.from
  local to = race and race.fuelStart or r.fuel and r.fuel.liters
  if Util.isFinite(from) and Util.isFinite(to) and math.abs(from - to) > 1e-6 then
    add(L.f('Carburant · %s L › %s L', Util.fmt(from, 1), Util.fmt(to, 1)), 'accent', nil, 'fuel')
  end
  if race and race.fuelNote then
    add('Carburant : ' .. race.fuelNote, race.fuelState == 'impossible' and 'unavailable' or 'pending', nil, 'fuel')
  elseif kind == 'quali' and r.fuel and r.fuel.note then
    add('Carburant : ' .. r.fuel.note, 'unavailable', nil, 'fuel')
  end
  if kind == 'quali' and r.absActive == false then
    add('ABS coupé : risque de blocage au freinage pris en compte.', 'pending')
  end
  if r.drs and r.drs.warning then add(r.drs.warning, 'unavailable') end
  if r.robustSkipped then
    add('Robustesse non évaluée : budget trop petit (§10.2). Augmenter le budget pour la prendre en compte.', 'pending')
  end
  return out
end

-- Alertes d'un résultat (une ligne chacune, en couleur, toujours visibles).
local function resultWarnings(host, kind, q, r, palette)
  for _, n in ipairs(M.resultNotes(kind, q.conditions and q.conditions.bucket, r)) do
    if n.small then small(host, n.text, palette[n.color]) else wrapped(host, n.text, palette[n.color]) end
  end
end

-- Couverture du setup (demande de Vincent du 21/10/2026 : « il faut qu'il agisse absolument sur tout ») :
-- réglages optimisés, ceux qui le deviennent après un tour valide (rugosité) ou au stand (repère de hauteur),
-- et les autres, conservés avec leur raison (au survol ; détail dans l'onglet Réglages).
local function coverageLine(host, q, palette)
  local space = q.discovery and q.discovery.space
  if space == nil then return end
  local rows = SetupSpace.summary(space).rows
  local optimized, later, kept = 0, {}, {}
  for _, row in ipairs(rows) do
    if row.status == 'optimisé' then
      optimized = optimized + 1
    elseif row.detail and row.detail:find('rugosité', 1, true) then
      later[#later + 1] = L.f('%s (après un tour valide sur le sec)', L.t(row.label))
    elseif row.detail and row.detail:find('repère de hauteur', 1, true) then
      later[#later + 1] = L.f('%s (repère à vérifier voiture arrêtée au stand)', L.t(row.label))
    else
      kept[#kept + 1] = L.t(row.label) .. L.t(' : ') .. L.t(tostring(row.detail))
    end
  end
  small(host, 'Réglages : ' .. optimized .. ' optimisés' .. (#later > 0 and (', ' .. #later .. ' à venir') or '') .. ', ' .. #kept
    .. ' conservés (raisons au survol, onglet Réglages)', #later > 0 and palette.pending or palette.muted)
  local lines = {}
  for _, text in ipairs(later) do lines[#lines + 1] = L.f('À venir — %s', text) end
  for _, text in ipairs(kept) do lines[#lines + 1] = L.f('Conservé — %s', text) end
  tip(host, table.concat(lines, '\n'))
end

-- Mise en page large (réglages à gauche, graphiques à droite, chacun défilant) ou étroite (empilée,
-- graphiques dans une section repliée).
local function panes(host, app, kind, left, right)
  local ui = host.ui
  local okW, avail = Util.call(ui.availableSpaceX)
  local size = vec(host, app.ui, 'pane')
  if okW and Util.isFinite(avail) and avail >= K.uiWide and ui.childWindow and size then
    local okS, space = Util.call(ui.availableSpace)
    local height = okS and space and Util.isFinite(space.y) and space.y or 0
    size.x, size.y = math.floor(avail * K.uiLeftShare), math.max(K.uiPaneMinHeight, height)
    ui.childWindow(kind .. '_left', size, false, 0, left)
    ui.sameLine()
    size.x = 0
    ui.childWindow(kind .. '_right', size, false, 0, right)
  else
    left()
    section(host, 'Graphiques', kind .. '_plots', false, right)
  end
end

-- Vos retouches gardées (décision de Vincent du 22/10/2026) : réglages modifiés à la main depuis le dernier
-- chargement par SetupLab, que les calculs ne changent plus ; « Libérer vos retouches » les rend au calcul.
function M.pinsLabels(app, kind)
  local pins = app.pins and app.pins[kind]
  if pins == nil or next(pins) == nil then return nil end
  local labels, seen = {}, {}
  local space = app.discovery and app.discovery.space
  for _, var in ipairs(space and space.vars or {}) do
    for _, member in ipairs(var.members) do
      if pins[member.name] and not seen[var.key] then
        seen[var.key] = true
        labels[#labels + 1] = var.label
      end
    end
  end
  if pins.TYRES then labels[#labels + 1] = 'composé de pneus' end
  if pins['aid:ABS'] then labels[#labels + 1] = 'niveau d\'ABS' end
  if pins['aid:TRACTION_CONTROL'] then labels[#labels + 1] = 'niveau d\'antipatinage' end
  if #labels == 0 then return nil end
  return labels
end

local function pinsLine(host, app, intents, kind, palette)
  local labels = M.pinsLabels(app, kind)
  if labels == nil then return end
  wrapped(host, 'Vos retouches gardées (' .. KIND[kind].name .. ') : ' .. table.concat(labels, ', ')
    .. ' — les calculs ne les changent plus.', palette.accent)
  local label = 'Libérer vos retouches (' .. KIND[kind].name .. ')'
  if host.ui.button(label) then intents.pinsClear = kind end
  tip(host, 'Réglages modifiés à la main depuis le dernier chargement par SetupLab : gardés à votre valeur. Les libérer : le '
    .. 'prochain calcul peut de nouveau tous les changer.')
end

-- Mémoire du circuit (décision de Vincent du 21/10/2026) : setup validé par séance et état de piste pour cette
-- voiture sur ce circuit ; chargeable au stand ; figé (cadenas) ou non.
local function memoryCard(host, app, intents, kind, palette)
  local list = {}
  for _, g in ipairs(Config.memoryGroups) do
    if g.kind == kind then
      for _, bucket in ipairs(BUCKETS) do
        local m = app.memory and app.memory[g.key .. '|' .. bucket]
        if m then
          list[#list + 1] = { key = g.key .. '|' .. bucket, id = g.key .. '_' .. bucket, label = g.label, bucket = bucket, m = m }
        end
      end
    end
  end
  if #list == 0 then return end
  local ui = host.ui
  card(host, app.ui, palette.available, function()
    colored(host, 'Mémoire du circuit', palette.text)
    local loadable = false
    for _, e in ipairs(list) do loadable = loadable or e.m.text ~= nil end
    -- état du stand ici seulement si aucun autre bouton « Charger » n'est affiché dans l'onglet
    if loadable and not (app.saved and app.saved[kind]) then loadReadiness(host, app, '', palette) end
    tip(host, 'Setup validé pour cette voiture sur ce circuit (disposition comprise), par séance et état de piste. Figé : '
      .. 'l\'affinage automatique ne le change plus. Chargement au stand, menu de setup ouvert, en un clic.')
    for _, e in ipairs(list) do
      local m = e.m
      if m.locked then padlock(host, true) end
      wrapped(host, L.t(e.label) .. ' · ' .. L.t(e.bucket) .. L.t(' : ') .. m.file .. (m.version and (' (v' .. m.version .. ')') or '')
        .. L.t(m.locked and ' — figé' or ' — validé') .. (m.problem and (' — ' .. L.t(m.problem)) or ''),
        palette[m.problem and 'unavailable' or (m.locked and 'available' or 'text')])
      local lock = (m.locked and 'Déverrouiller' or 'Figer (cadenas)') .. '###memlock_' .. e.id
      if m.text then
        if actionButton(host, app.ui, palette, 'Charger###memload_' .. e.id, 'go', false) then intents.memoryLoad = e.key end
        tip(host, LOAD_TIP)
        nextInline(host, lock)
      end
      if ui.button(lock) then intents.memoryLock = { key = e.key, locked = not m.locked } end
    end
    loadFollow(host, app, intents, kind, palette, 'memory')
  end)
end

-- Nom du setup (demande de Vincent du 21/10/2026 : « pouvoir le nommer directement ») : fichiers nommés
-- ainsi, avec le genre et la pluie (22/10/2026) ; versions de l'affinage _v1, _v2… à la suite sur le circuit ;
-- changer le nom puis « Enregistrer » écrit le même setup sous le nouveau nom (l'ancien fichier reste). Sous le
-- nom : rangement des fichiers en attente (voiture arrêtée) et dernier rangement fait.
local function nameRow(host, app, intents, kind, palette)
  local ui = host.ui
  if ui.inputText == nil then return end
  Util.call(ui.setNextItemWidth, -1)
  local current = app.names and app.names[kind] or ''
  -- libellé affiché dans le champ vide (ui.InputTextFlags.Placeholder)
  local ok, text, changed = Util.call(ui.inputText, 'Nom du setup (facultatif)###name_' .. kind, current, 0x400000)
  if ok and changed and type(text) == 'string' then intents.name = { kind = kind, text = text } end
  tip(host, 'Accents et espaces retirés ; le genre (Qualif, Course) et « Pluie » s\'ajoutent au nom ; jamais d\'écrasement '
    .. '(-2, -3… si le nom existe). Changer le nom puis « Enregistrer » : le même setup sous le nouveau nom (l\'ancien fichier '
    .. 'reste). Sans nom : SetupLab_….' .. (kind == 'quali' and (' Voiture arrêtée, votre meilleur tour réel avec une version '
      .. 'gardée s\'ajoute à la fin de son nom (ex. _v2_1.41.792).') or ''))
  local base = app.fileBase and app.fileBase(kind, app.wet and app.wet.state or 'sec') or nil
  local r = app.refine
  local refining = r and r.active and r.kind == kind
  if base and refining then
    local n = r.version
    local last = r.history[#r.history]
    if not (last and last.version == r.version and last.status == nil) then n = r.version + 1 end
    small(host, 'Fichier : ' .. base .. '_v' .. n .. '.ini, à la validation', palette.muted)
  elseif base and app.customName and app.customName(kind) ~= '' then
    small(host, 'Fichier : ' .. base .. '.ini', palette.muted)
  end
  local waiting = app.fileOps and #app.fileOps or 0
  if waiting > 0 then
    small(host, 'Rangement des fichiers dès que la voiture est arrêtée : ' .. waiting .. ' en attente.', palette.muted)
  end
  if app.filesNote then small(host, app.filesNote, palette.muted) end
end

M.RACE_LAPS_TIP = 'Nombre de tours de la course à préparer (carburant, usure, relais). Ctrl + clic pour saisir une valeur au clavier.'

-- Course en cours puis, aux essais et en qualification, première course prévue du week-end.
local function sessionRaceLaps(app)
  local d = app.discovery
  if not d or not app.sessionRaceLaps then return nil end
  local n = app.sessionRaceLaps(d)
  if n then return n end
  for _, one in ipairs(d.session and d.session.sessions or {}) do
    n = app.sessionRaceLaps(d, one)
    if n then return n end
  end
  return nil
end

function M.raceLapsInfo(app)
  local hint = sessionRaceLaps(app)
  if app.raceLapsStored and app.raceLapsStored() then
    if hint and hint ~= app.raceLaps then return L.f('Tours prévus · %s    Choix enregistré · %s', hint, app.raceLaps) end
    return hint and L.f('prévu par la séance : %s tours · gardé pour ce circuit', hint) or L.t('gardé pour ce circuit')
  end
  if hint then return L.f('Course prévue dans la séance : %s tours.', hint) end
  return L.t(app.raceLaps and 'pour cette séance.' or 'à saisir')
end

-- Avant le setup de course (décision de Vincent du 26/10/2026 : « il faut attendre d'avoir fait un setup de
-- qualification avant » ; « l'utilisateur devra saisir le nombre de tours ») : les trois conditions, chacune avec ce
-- qui la remplit.
M.RACE_REQUIREMENT = 'La course part d\'un setup de qualification SetupLab validé (au moins une v1). Vos tours avec lui '
  .. 'donnent votre rythme.'

local function racePanel(host, app, intents, palette)
  if not (app.raceBlocker and app.raceReference) then return end
  local why, action = app.raceBlocker()
  local m = app.raceReference()
  local inCar = app.qualiInCar and app.qualiInCar() or nil
  -- séance de course (05/11/2026) : la course part du setup en place ; course lancée : rien n'est chargé avant l'arrivée
  local running, inRace = raceRun(app), raceIn(app)
  card(host, app.ui, palette[why and 'pending' or 'available'], function()
    colored(host, inRace and 'Le setup de course part du setup en place' or 'Le setup de course part de votre setup de '
      .. 'qualification', palette.text)
    tip(host, 'Le calcul de course part d\'un de vos setups de qualification de SetupLab (v1, v2, v3…, d\'une séance précédente '
      .. 'comprise), monté dans la voiture : vos tours avec lui donnent votre rythme. Il prépare le nombre de tours saisi '
      .. '(carburant, usure, relais).\nQuand SetupLab charge le setup de course (un clic au stand), le preset sélectionné '
      .. 'du menu d\'arrêt rapide prend ses pressions et ses pneus ; carburant et réparations restent les vôtres. Un setup '
      .. 'chargé depuis le menu d\'AC ne change pas le menu d\'arrêt.')
    local started = app.raceStarted and app.raceStarted() or false
    -- 1.5.3 (décision de Vincent du 02/11/2026) : départ de la course au choix, en un clic
    local rr = app.refine and app.refine.active and app.refine.kind == 'race'
    if running then
      colored(host, 'Course en cours : le setup de course part du setup qui est dans la voiture et vos tours de course, trafic '
        .. 'compris, donnent le rythme ; rien n\'est chargé avant l\'arrivée.', palette.available)
    elseif inRace then
      colored(host, 'Séance de course : le setup de course part du setup qui est dans la voiture (ou de la qualification de '
        .. 'votre choix, avant le départ) et vos tours de course, trafic compris, donnent le rythme.', palette.available)
    end
    local waiting = app.raceWaiting and app.raceWaiting()
    if waiting and not rr and not running then
      colored(host, waiting, palette.pending)
    elseif not rr and app.raceChoices and not running then
      local choices = app.raceChoices()
      local any = false
      for _, c in ipairs(choices) do any = any or c.loadable or c.inCar end
      if any then
        colored(host, 'Étape 1/4 · Départ de la course : de quelle qualif part-on ?', palette.text)
        local first = true
        for _, c in ipairs(choices) do
          if c.loadable or c.inCar then
            local style = first and 'primary' or 'go'
            if actionButton(host, app.ui, palette, 'Partir de la qualif v' .. tostring(c.version) .. '###race_from_' .. c.file,
                style, false) then
              intents.raceFrom = c.file
            end
            tip(host, 'En un clic : ' .. c.file .. ' va dans la voiture et la v1 de course se calcule.')
            small(host, c.file .. (c.inCar and ' · dans la voiture' or ''), palette[c.inCar and 'available' or 'muted'])
            first = false
          end
        end
      end
      local bucket = app.wet and app.wet.state or 'sec'
      local race = app.memory and app.memory['course|' .. bucket]
      if race and race.text and not race.problem then
        if actionButton(host, app.ui, palette, 'Reprendre ma course v' .. tostring(race.version) .. '###race_resume', 'go',
            false) then
          intents.raceResume = 'course|' .. bucket
        end
        tip(host, race.file .. ' va dans la voiture et l\'affinage de la course reprend de lui.')
      end
    end
    local ref = inCar and inCar.file or (m and m.file)
    if ref == nil and started then ref = 'course commencée : elle continue depuis le setup dans la voiture' end
    local mounted = inRace or inCar ~= nil or started or (m ~= nil and action ~= 'load' and action ~= 'loadfile')
    if not inRace or ref ~= nil then
      colored(host, '1. Setup de qualification : ' .. (ref and tostring(ref) or 'aucun — en faire un dans l\'onglet QUALIF'),
        palette[ref and 'available' or 'pending'])
      colored(host, '2. Dans la voiture : ' .. (mounted and 'oui' or 'non'), palette[mounted and 'available' or 'pending'])
    end
    if not waiting and not mounted and app.qualiFiles then
      -- vos setups de qualification du dossier : à charger depuis le menu de setup d'AC
      local names = {}
      for _, f in ipairs(app.qualiFiles()) do names[#names + 1] = f.file end
      if #names > 0 then
        small(host, 'Vos setups de qualification sur ce circuit : ' .. table.concat(names, ', ') .. '. Chargez celui de votre '
          .. 'choix depuis le menu de setup d\'AC : SetupLab le reconnaît et la course part de lui.', palette.text)
      end
    end
    if not waiting and m and action == 'load' then
      if actionButton(host, app.ui, palette, 'Charger le setup de qualification validé', 'go', true) then intents.raceRefLoad = true end
      tip(host, LOAD_TIP)
      loadFollow(host, app, intents, 'quali', palette, 'memory')
    end
    local laps = app.raceLaps
    colored(host, '3. Tours de la course : ' .. (laps and tostring(laps) or 'à saisir'), palette[laps and 'available' or 'pending'])
    if host.ui.slider then
      local ok, value, changed = Util.call(host.ui.slider, 'Tours de la course###race_laps', laps or 0, 0, K.raceLapsSliderMax,
        '%.0f', true)
      if ok and changed then
        local n = math.floor((tonumber(value) or 0) + 0.5)
        if n >= 1 and n ~= laps then intents.raceLaps = n end
      end
      tip(host, M.RACE_LAPS_TIP)
    end
    small(host, M.raceLapsInfo(app), palette.muted)
    -- menu d'arrêt réglé au dernier chargement du setup de course par SetupLab
    local pit = app.pitStrategy
    if pit and pit.note then small(host, pit.note, palette[pit.ok and 'available' or 'pending']) end
    if why then small(host, 'À faire : ' .. why .. '.', palette.pending) end
  end)
end

local function kindSection(host, app, intents, kind, palette)
  local spec = KIND[kind]
  local q = app[kind]
  local d = app.discovery
  small(host, spec.intro, palette.muted)
  if kind == 'race' then
    racePanel(host, app, intents, palette)
    local _, action = nil, nil
    if app.raceBlocker then _, action = app.raceBlocker() end
    if action == 'qualif' then
      -- rien d'autre tant qu'aucune qualification n'est validée : le setup de course part d'elle
      wrapped(host, M.RACE_REQUIREMENT, palette.pending)
      if host.ui.skin and actionButton(host, app.ui, palette, 'Aller à l\'onglet QUALIF###goto_quali', 'primary', false) then
        app.ui.tab = 'Tour rapide'
      end
      if app.qualiBlocker and app.qualiBlocker() then computeArea(host, app, intents, kind, palette) end
      return
    end
  end
  local refineOwnsLoad = refineCard(host, app, intents, kind, palette)
  pinsLine(host, app, intents, kind, palette)
  computeArea(host, app, intents, kind, palette)
  nameRow(host, app, intents, kind, palette)
  local r = M.resultFor(q)
  if r == nil then
    -- dernier setup enregistré : rappelé (§13), et chargeable quand le résultat n'est plus affiché
    local last = app.lastSaved and app.lastSaved[kind]
    if last and last.file then
      small(host, 'Dernier setup ' .. spec.name .. ' enregistré : ' .. last.file .. (last.gain and (' (gain prévu '
        .. Util.fmt(last.gain, 3) .. ' s' .. (kind == 'race' and ' par tour' or '') .. ')') or ''), palette.muted)
    end
    local saved = app.saved and app.saved[kind]
    if saved and not refineOwnsLoad then
      loadButton(host, app, intents, kind, palette)
      loadFollow(host, app, intents, kind, palette)
    end
    local sim = d and d.simCurrent
    if kind == 'quali' and sim and sim.time then
      local model = M.modelState(app)
      local fam = (app.inCarFamily and app.inCarFamily()) or d.family
      local mine = realTime(realLaps(app, fam, app.wet and app.wet.state or 'sec'), kind)
      local speed = Util.fmt(sim.vMax * 3.6, 0) .. ' km/h'
      local current = app.ui.currentTiles
      if not current then
        current = { { label = 'Votre meilleur tour' }, { label = 'Vitesse maxi' }, { label = 'Modèle' } }
        app.ui.currentTiles = current
      end
      current[1].value, current[1].color = mine and M.lapTime(mine) or '—', mine and palette.best or nil
      current[1].tip = (mine and 'Votre meilleur tour de la séance avec le setup actuel (chrono d\'AC).'
        or 'Roulez un tour propre avec ce setup.')
        .. '\nTour simulé avec le setup actuel : ' .. M.lapTime(sim.time) .. ' ; vitesse maxi ' .. speed
      current[2].value = speed
      current[3].value = model == 'non calibré (calibration disponible)' and 'calibration prête' or model
      current[3].color, current[3].tip = palette[model == 'calibré' and 'available' or 'pending'], 'Modèle ' .. model .. '.'
      tiles(host, app.ui, current, palette)
      if sim.profile then
        section(host, 'Vitesse simulée', 'quali_current_plot', true, function()
          plotProfiles(host, app.ui, { { profile = sim.profile, color = palette.pending } }, palette)
        end)
      end
    end
    return
  end
  resultTiles(host, app, kind, q, r, palette)
  resultWarnings(host, kind, q, r, palette)
  panes(host, app, kind, function()
    changesTable(host, kind, r, palette)
    coverageLine(host, q, palette)
    if kind == 'quali' then
      small(host, 'Équilibre en virage (1 = neutre, < 1 sous-vireur) : ' .. Util.fmt(r.balanceCurrent, 3) .. ' -> '
        .. Util.fmt(r.balanceProposed, 3), palette.muted)
    end
    actionsRow(host, app, intents, kind, q, palette, refineOwnsLoad)
    resultDetails(host, kind, q, r, palette)
  end, function()
    resultPlots(host, app, r, palette)
  end)
end

-- ---------------------------------------------------------------------------
-- Onglet Mesure (§9.1 à §9.3 bis, §14.1)
-- ---------------------------------------------------------------------------

-- facteurs de calibration : ceux du modèle (src/calibration.lua), dans son ordre
local FACTOR_LABELS, FACTOR_ORDER = Calibration.LABELS, Calibration.KEYS

local function measureSection(host, app, intents, palette)
  local ui = host.ui
  local rec = app.recorder
  local d = app.discovery
  small(host, 'Mesure et calibration : tours enregistrés, calibration du modèle, validation en jeu', palette.muted)
  if app.storeNote then wrapped(host, app.storeNote, palette.pending) end
  local bucket = app.wet and app.wet.state or 'sec'
  local index = d and d.compoundIndex or -1
  local current = d and app.calibrations and app.calibrations[bucket == 'pluie' and (tostring(index) .. '#pluie') or index]
  if current and current.result and current.result.stored then
    small(host, 'Calibration reprise d\'une séance précédente (même voiture, circuit, disposition et composé'
      .. (bucket == 'pluie' and ', piste mouillée' or '') .. ').', palette.muted)
  end
  if rec == nil then return end
  local last = rec.laps.last
  local c = app.calibration
  local cr = c and (c.result or c.previous)
  local calText, calColor, calTip = '—', palette.na, 'Calibration : après un tour valide (automatique si réglée).'
  if c and c.state == 'running' then
    calText, calColor, calTip = 'en cours', palette.pending, 'Calibration en cours sur ' .. c.runs .. ' tour(s)…'
  elseif c and c.state == 'failed' then
    calText, calColor, calTip = 'en échec', palette.unavailable, 'Calibration en échec : ' .. tostring(c.error)
  elseif cr then
    calText, calColor = cr.usable and 'utilisable' or 'non utilisée', palette[cr.usable and 'available' or 'pending']
    calTip = cr.usable and 'Elle servira au prochain calcul de setup.' or tostring(cr.reason)
  end
  local ownTime = d and realTime(realLaps(app, (app.inCarFamily and app.inCarFamily()) or d.family, bucket), 'quali') or nil
  tiles(host, app.ui, {
    { label = 'Dernier tour', value = last and M.lapTime(last.time) or '—',
      color = last and palette[last.valid and 'available' or 'pending'] or nil,
      tip = last and (last.valid and 'Tour valide.' or ('Rejeté : ' .. tostring(last.reason))) or nil },
    { label = 'Meilleur (séance)', value = ownTime and M.lapTime(ownTime) or '—',
      tip = 'Votre meilleur tour de la séance avec le setup actuel (chrono d\'AC).' },
    { label = 'Tours enregistrés', value = tostring(rec.finished or 0) },
    { label = 'Calibration', value = calText, color = calColor, tip = calTip },
  }, palette)
  if rec.state == 'enregistrement' then
    small(host, 'Enregistrement du tour en cours : ' .. rec.n .. ' points' .. (rec.invalid and (' (sera rejeté : '
      .. rec.invalid .. ')') or ''), rec.invalid and palette.pending or palette.muted)
  else
    small(host, 'Enregistrement : en attente du prochain passage de la ligne.', palette.muted)
  end
  if last and not last.valid then
    wrapped(host, 'Dernier tour : ' .. M.lapTime(last.time) .. ' — rejeté : ' .. tostring(last.reason), palette.pending)
  end
  for signature, known in pairs(app.knownSetups or {}) do
    for _, state in ipairs(BUCKETS) do
      local best = bestLap(app, signature, state)
      if best then
        local line = 'Meilleur tour, ' .. tostring(known.label) .. (state == 'pluie' and ', piste mouillée' or '') .. ' : '
          .. M.lapTime(best.time)
        if known.predicted and state == 'sec' then line = line .. ' (prévu ' .. M.lapTime(known.predicted) .. ')' end
        ui.text(line)
      end
    end
  end
  -- validation du setup proposé (§14.1) : gain prévu contre gain mesuré, le prévu étant simulé dans les
  -- conditions mesurées de chaque tour (carburant, pneus, piste) par la dernière calibration ; sinon
  -- l'effet de la charge de carburant se confondrait avec celui du setup
  for _, kind in ipairs(KINDS) do
    local originSignature = app.proposalOrigins and app.proposalOrigins[kind]
    local origin = originSignature and app.knownSetups[originSignature]
    local signature = app.proposals and app.proposals[kind]
    local proposed = signature and app.knownSetups[signature]
    local name = KIND[kind].name
    local v = app.validations and app.validations[kind]
    if proposed and v and v.state == 'done' then
      local text, color = M.validationText(v)
      wrapped(host, 'Setup ' .. name .. ' — ' .. text .. ' ; carburant ' .. Util.fmt(v.fuelO, 1) .. ' L contre '
        .. Util.fmt(v.fuelP, 1) .. ' L, pris en compte' .. (v.calibrated and '' or ' ; modèle non calibré'), palette[color])
    elseif proposed and origin and bestLap(app, signature, app.proposalBuckets and app.proposalBuckets[kind]) then
      small(host, 'Validation du setup ' .. name .. ' : il faut aussi un tour valide avec le setup d\'origine.', palette.muted)
    elseif proposed and origin then
      small(host, 'Pour valider le setup ' .. name .. ' : le charger dans le menu de setup, puis faire un tour propre (§14.1).',
        palette.muted)
    end
  end
  local mo = app.measureOnly
  if mo then
    ui.text('Mode mesure uniquement (§9.4) : données de la voiture illisibles, modèle estimé sur le tour.')
    if mo.state == 'running' then
      ui.text('Estimation en cours…')
    elseif mo.estimate then
      local e = mo.estimate
      ui.textWrapped('Estimé : puissance à la roue ' .. Util.fmt(e.power / 1000, 0) .. ' kW ; Cx·S ' .. Util.fmt(e.cdA, 2)
        .. ' m² ; adhérence ' .. Util.fmt(e.mu, 2) .. ' ; Cz·S ' .. Util.fmt(e.clA, 2) .. ' m²'
        .. (e.clAIdentified and '' or ' (à confirmer : virages à la limite sur une plage de vitesses trop étroite)') .. ' ; '
        .. #e.gearTotals .. ' rapports')
    end
    if mo.simTime then
      ui.text('Tour simulé ' .. M.lapTime(mo.simTime) .. ' contre ' .. M.lapTime(mo.lapTime) .. ' mesuré.')
    end
    if mo.reason then wrapped(host, 'Estimation : ' .. tostring(mo.reason), palette.pending) end
    ui.textWrapped('Sans les fichiers de la voiture, aucun réglage n\'est convertible : pas de calcul de setup (A18).')
  end
  if c and c.state == 'failed' then wrapped(host, 'Calibration en échec : ' .. tostring(c.error), palette.unavailable) end
  if cr then
    wrapped(host, cr.usable and 'Calibration utilisable : elle servira au prochain calcul de setup.' or
      ('Calibration non utilisée : ' .. tostring(cr.reason) .. '.'), palette[cr.usable and 'available' or 'pending'])
    section(host, 'Facteurs et écarts de la calibration', 'calibration_detail', false, function()
      local rows = { { head(palette, 'Facteur'), head(palette, 'Valeur'), head(palette, 'État') } }
      for _, key in ipairs(FACTOR_ORDER) do
        local state = cr.atBound[key] and 'en butée' or (cr.identified[key] and 'identifié' or 'non identifié')
        rows[#rows + 1] = { FACTOR_LABELS[key], Util.fmt(cr.factors[key], 3),
          { text = state, color = palette[cr.atBound[key] and 'pending' or (cr.identified[key] and 'available' or 'na')] } }
      end
      grid(host, 'factors', { 0.4, 0.25, 0.35 }, rows)
      for _, one in ipairs(cr.runs) do
        small(host, tostring(one.label) .. ' : écart de temps ' .. Util.fmt(one.timeError * 100, 2) .. ' %, profil de vitesse '
          .. Util.fmt(one.rms * 100, 1) .. ' % (seuils ' .. Util.fmt(Config.K.calibMaxTimeError * 100, 0) .. ' % et '
          .. Util.fmt(Config.K.calibMaxRms * 100, 0) .. ' %) ; modèle idéal '
          .. Util.fmt(one.measuredTime - one.idealTime, 2) .. ' s plus rapide que le tour réel', palette.muted)
      end
    end)
  end
  if last then
    if ui.button('Calibrer maintenant') then intents.calibrate = true end
    nextInline(host, 'Copier le tour enregistré')
    if ui.button('Copier le tour enregistré') then intents.copyLap = true end
    tip(host, 'Copie le tour (temps, profil, setup) dans le presse-papiers, à coller dans la conversation de développement.')
  end
end

-- ---------------------------------------------------------------------------
-- Onglet Réglages (§10.3, §11)
-- ---------------------------------------------------------------------------

-- Tampon d'affichage indépendant des données de la découverte et des simulations.
function M.currentWeather(app)
  local d, c = app.discovery, app.context
  if c and not c.ok then return nil end
  app.ui.weather = Conditions.weather(d and d.conditions, c, app.ui.weather)
  return app.ui.weather
end

-- Statut de chaque réglage du setup (§10.3) : optimisé ou conservé, la raison au survol.
-- Ce que SetupLab prend en compte (demande de Vincent du 26/10/2026 : « la météo, les conditions de température, la
-- piste, le grip de la piste, le nombre de virages serrés, courts, longs… ») : conditions, profil du circuit, réglages
-- de la voiture, calibration sur vos tours.
local function inputsSection(host, app, palette)
  local d = app.discovery
  if not d then return end
  section(host, 'Ce que SetupLab prend en compte', 'inputs', true, function()
    local c = M.currentWeather(app) or {}
    local wet = app.wet and app.wet.state == 'pluie'
    small(host, 'Météo et piste : air ' .. Util.fmt(c.airTemp, 0) .. ' °C, piste ' .. Util.fmt(c.roadTemp, 0) .. ' °C, grip '
      .. Util.fmt((c.roadGrip or 1) * 100, 0) .. ' %, ' .. (wet and ('piste mouillée (eau ' .. Util.fmt((app.wet.water or 0)
      * 100, 0) .. ' %)') or 'piste sèche') .. ' ; recalcul quand elles changent.', palette.text)
    if c.roadGripIgnored then
      small(host, 'Grip de la piste lu dans CSP hors plage (' .. tostring(c.roadGripIgnored) .. ') : 100 % pris à la place.',
        palette.pending)
    end
    local p = d.trackProfile
    if p then
      small(host, 'Circuit : ' .. Util.fmt((p.length or 0) / 1000, 2) .. ' km, ' .. p.corners .. ' virages (' .. p.lent
        .. ' lents, ' .. p.moyen .. ' moyens, ' .. p.rapide .. ' rapides, ' .. p.chicanes .. ' en chicane), plus longue ligne '
        .. 'droite ' .. Util.fmt(p.longest, 0) .. ' m.', palette.text)
      tip(host, 'Virage lent : sous ' .. K.slowCornerKmh .. ' km/h à l\'apex ; rapide : au-delà de ' .. K.fastCornerKmh
        .. ' km/h. Chaque virage est simulé à son rayon, avec la pente et le dévers de la piste.')
      local s = p.stats
      if s then
        small(host, 'Part du tour : pleine charge ' .. Util.fmt(s.power * 100, 0) .. ' %, freinage ' .. Util.fmt(s.brake * 100, 0)
          .. ' %, virages rapides ' .. Util.fmt(s.fast * 100, 0) .. ' %, virages lents ' .. Util.fmt(s.slow * 100, 0) .. ' %.',
          palette.text)
      end
    end
    if d.space then
      local s = SetupSpace.summary(d.space)
      small(host, 'Voiture : ' .. s.optimized .. ' réglages optimisés, ' .. (#s.rows - s.optimized)
        .. ' conservés (raison de chacun ci-dessous).', palette.text)
    end
    small(host, 'Votre pilotage : modèle ' .. M.modelState(app) .. ' (calé sur vos tours valides).', palette.text)
  end)
end

local function settingsSection(host, app, palette)
  local d = app.discovery
  if not (d and d.space) then return end
  local summary = SetupSpace.summary(d.space)
  local rows, optimized = summary.rows, summary.optimized
  section(host, 'Réglages du setup : ' .. optimized .. ' optimisés, ' .. (#rows - optimized) .. ' conservés', 'setup_status', false,
    function()
      local list = { { head(palette, 'Réglage', 'Survoler un réglage : la raison de son statut.'), head(palette, 'Sec'),
        head(palette, 'Pluie', 'Prise en compte sur piste mouillée : modélisé, règle, ou inchangé (raison au survol).') } }
      for _, row in ipairs(rows) do
        list[#list + 1] = {
          { text = row.label, tip = L.t(row.detail) .. ' (' .. table.concat(row.names, ', ') .. ')' },
          { text = row.status, color = palette[row.status == 'optimisé' and 'available' or 'na'] },
          { text = row.wetShort or '—', tip = row.wet, color = palette[row.wetShort == 'modélisé' and 'available'
            or (row.wetShort == 'règle' and 'accent' or 'na')] },
        }
      end
      -- hors des crans du setup : composé de pneus et aides au pilotage
      list[#list + 1] = { 'Composé de pneus', { text = 'choisi', color = palette.available, tip = 'D18 : composés secs comparés' },
        { text = 'modélisé', color = palette.available, tip = 'Slicks, intermédiaires et pluie comparés par le modèle mouillé '
          .. 'et la fenêtre de température mesurée ; jamais un pneu pluie d\'office sur le sec.' } }
      list[#list + 1] = { 'Aides (antipatinage, ABS)', { text = 'conservé', color = palette.na, tip = 'Aides au pilote, non modélisées.' },
        { text = 'règle', color = palette.accent, tip = 'Niveaux plus stricts de ' .. tostring(app.settings.wetAidLevels or 0)
          .. ' cran(s) (réglage « Pluie : niveaux d\'aide en plus ») ; sens lu dans la table de la voiture.' } }
      grid(host, 'setup_status_grid', { 0.44, 0.24, 0.32 }, list)
    end)
end

-- Réglages de l'app modifiables (§11) : curseurs et cases ; une modification devient une intention
-- (la colle valide, applique et enregistre).
M.EDITABLE = Config.EDITABLE

-- AdvancedIA installé ou en marche (1.5.12) : ses réglages et son état s'affichent ; sinon rien.
function M.companionShown(app)
  return app.companion ~= nil and app.companion.detected == true
end

-- Choix de la langue (décisions de Vincent du 26/10/2026 : anglais par défaut, français au choix ; du 23/12/2026 : puis
-- espagnol, italien et allemand).
local function languageButtons(host, app, intents, palette, short)
  for i, code in ipairs(L.LANGS) do
    if i > 1 then nextInline(host, short and code:upper() or L.NAMES[code]) end
    local label = (short and code:upper() or L.NAMES[code]) .. '###lang_' .. code .. (short and '_short' or '')
    if actionButton(host, app.ui, palette, label, app.settings.language == code and 'primary' or nil, false) then
      intents.setting = { key = 'language', value = code }
    end
    tip(host, Config.help.language)
  end
  if Config.machineLanguages[app.settings.language] then
    colored(host, Config.languageMachine, palette.muted)
  end
end

-- Un réglage de l'app : case ou curseur, avec son aide au survol.
local function settingWidget(host, app, intents, key)
  local ui = host.ui
  local def = Config.byKey[key]
  if def == nil then return end
  local value = app.settings[key]
  if def.kind == 'boolean' then
    if ui.checkbox(def.label, value) then intents.setting = { key = key, value = not value } end
  elseif ui.slider then
    local ok, nextValue, changed = Util.call(ui.slider, def.label, value, def.min, def.max,
      def.kind == 'integer' and '%.0f' or '%.2f', def.kind == 'integer' and true or 1)
    if ok and changed and nextValue ~= value then intents.setting = { key = key, value = nextValue } end
  end
  tip(host, Config.help[key])
end

-- Quand SetupLab propose un setup (demande de Vincent du 29/10/2026) : en tête de l'onglet, pas dans la liste.
local PROPOSAL_KEYS = { 'refineInstantFirst', 'refineMinLaps', 'refineMinMinutes' }
local PROPOSAL = {}
for _, key in ipairs(PROPOSAL_KEYS) do PROPOSAL[key] = true end

local function settingsEditor(host, app, view, palette)
  local function proposalSettings()
    for _, key in ipairs(PROPOSAL_KEYS) do settingWidget(host, app, view.intents, key) end
  end
  local function appSettings()
    for _, key in ipairs(M.EDITABLE) do
      -- AdvancedIA : réglage affiché seulement s'il est installé (sinon SetupLab reste telle quelle)
      if key ~= 'language' and key ~= 'overlayPlaced' and not PROPOSAL[key]
        and (key ~= 'companionUse' or M.companionShown(app)) then
        settingWidget(host, app, view.intents, key)
      end
    end
  end
  return function()
    colored(host, 'Langue', palette.text)
    languageButtons(host, app, view.intents, palette, false)
    section(host, 'Quand SetupLab propose un setup', 'proposal_settings', true, proposalSettings)
    section(host, 'Réglages de l\'app (conservés d\'une séance à l\'autre)', 'app_settings', true, appSettings)
    inputsSection(host, app, palette)
    settingsSection(host, app, palette)
  end
end

-- ---------------------------------------------------------------------------
-- Bandeau et fenêtre principale
-- ---------------------------------------------------------------------------

-- Séance détectée et onglet à utiliser (décision de Vincent du 20/10/2026 : onglets par usage). AC ne
-- distingue pas une journée circuit d'un essai (séance d'essai avec voitures IA).
local SESSION_NAMES = { [1] = 'essai ou journée circuit', [2] = 'qualification', [3] = 'course', [4] = 'hotlap',
  [5] = 'time attack', [6] = 'drift', [7] = 'drag' }
function M.sessionLine(context)
  local name = context and SESSION_NAMES[context.sessionType]
  if name == nil then return nil end
  if context.sessionType == 3 then
    return 'Séance : course — onglet Course (relais) ; onglet Tour rapide pour la qualification'
  end
  if context.sessionType >= 6 then return 'Séance : ' .. name .. ' — calcul pensé pour le chrono : onglet Tour rapide' end
  return 'Séance : ' .. name .. ' — onglet Tour rapide'
end

-- Ligne d'état de « SetupLab actif » (décision de Vincent du 21/10/2026) et sa couleur.
function M.autoLine(app)
  if not app.auto then
    return 'En veille : les tours sont analysés ; cocher « SetupLab actif » pour l\'affinage automatique.', 'muted'
  end
  if app.inert then return 'Actif, en attente : ' .. tostring(app.inert), 'pending' end
  if app.discoveryState == 'failed' then
    return 'Actif, en attente : découverte en échec (' .. tostring(app.discoveryError) .. ').', 'unavailable'
  end
  if app.discoveryState ~= 'done' then return 'Actif : découverte en cours, l\'affinage suivra.', 'pending' end
  local kind = app.autoKind and app.autoKind() or 'quali'
  local group = app.memoryGroupOf and app.memoryGroupOf(kind) or 'essai'
  local bucket = app.wet and app.wet.state or 'sec'
  local label = group
  for _, g in ipairs(Config.memoryGroups) do
    if g.key == group then label = g.label end
  end
  local where = label .. ', ' .. bucket
  local m = app.memory and app.memory[group .. '|' .. bucket]
  if m and m.locked then
    return 'Actif : setup figé pour ' .. where .. ' (' .. m.file .. ') ; « Déverrouiller » pour reprendre l\'affinage.', 'available'
  end
  local r = app.refine
  if r and r.active and r.kind == kind then
    local pending = nil
    for _, e in ipairs(r.history) do
      if e.version and e.version == r.version and e.status == nil then pending = e end
    end
    if pending and pending.selectionNote then return pending.selectionNote, 'pending' end
    if pending and (raceRun(app) or (raceIn(app) and pending.ready == false)) then
      return 'Actif : v' .. pending.version .. ' en préparation (' .. where .. ', ' .. raceLapsLine(app, pending)
        .. ') — proposée à l\'arrivée.', 'pending'
    end
    if pending and raceEnd(app) and kind == 'race' then
      return 'Actif : v' .. pending.version .. ' pour votre prochaine course (' .. where .. ') — à valider, ou recommencer.',
        'accent'
    end
    if pending and pending.ready == false then
      local n = pendingLaps(app, pending)
      return 'Actif : v' .. pending.version .. ' en préparation (' .. where .. ', ' .. n .. ' tour' .. (n > 1 and 's' or '')
        .. ' analysé' .. (n > 1 and 's' or '') .. ') — prête au retour au stand.', 'pending'
    end
    if pending then
      return 'Actif : v' .. pending.version .. ' prête (' .. where .. ') — à essayer puis valider, ou recommencer.', 'accent'
    end
    local saved = app.saved and app.saved[kind]
    for _, e in ipairs(r.history) do
      if e.version and e.status == 'validée' and r.driven ~= e.version and saved
        and saved.signature == e.signature and saved.text == e.text then
        if raceRun(app) then
          return 'Actif : v' .. e.version .. ' validée (' .. where .. ') — pour votre prochaine course.', 'accent'
        end
        return 'Actif : v' .. e.version .. ' validée (' .. where .. ') — à charger au stand.', 'accent'
      end
    end
    local shownVersion = r.version > (r.base or 0) and (', v' .. r.version) or ''
    return 'Actif : affinage ' .. KIND[kind].name .. ' (' .. where .. ')' .. shownVersion .. '.', 'accent'
  end
  return 'Actif : affinage ' .. KIND[kind].name .. ' au démarrage…', 'pending'
end

-- Trait de couleur sur toute la largeur (sous l'en-tête).
local function rule(host, state, color, thickness)
  local ui = host.ui
  local okC, cursor = Util.call(ui.getCursor)
  local okW, avail = Util.call(ui.availableSpaceX)
  local p, q = vec(host, state, 'ruleA'), vec(host, state, 'ruleB')
  if not (okC and cursor and okW and Util.isFinite(avail) and p and q) then return end
  p.x, p.y = cursor.x, cursor.y + 2
  q.x, q.y = cursor.x + avail, cursor.y + 2 + thickness
  Util.call(ui.drawRectFilled, p, q, color, 0)
  q.x, q.y = avail, thickness + 6
  Util.call(ui.dummy, q)
end

-- En-tête sans le thème (contrôles ImGui) : SETUPLAB, version, langue, SetupLab actif ;
-- voiture, circuit et séance ; état de l'affinage ; état des données et des calculs.
local COMPUTE_STATES = { running = 'en cours', done = 'terminé', failed = 'en échec', cancelled = 'annulé' }
local function stateOf(q)
  if q == nil then return 'non lancé' end
  return COMPUTE_STATES[q.state] or q.state
end

local function header(host, app, intents, palette)
  local ui = host.ui
  local d = app.discovery
  withFont(host, 'Title', colored, host, 'SETUPLAB', palette.text)
  tip(host, Config.appName .. ' ' .. Config.version .. ' — jalon ' .. Config.milestone
    .. (d and d.car and ('\nVoiture : ' .. tostring(d.car.id)) or '')
    .. (d and d.trackFiles and ('\nCircuit : ' .. tostring(d.trackFiles.fullId)) or ''))
  ui.sameLine()
  colored(host, Config.version, palette.muted)
  -- badge de langue (sans le thème) : un clic passe à la langue suivante
  ui.sameLine()
  local code = L.NAMES[app.settings.language] and app.settings.language or 'en'
  if ui.button(code:upper() .. '###lang_toggle') then
    local nextCode = L.LANGS[1]
    for i, c in ipairs(L.LANGS) do
      if c == code then nextCode = L.LANGS[i % #L.LANGS + 1] end
    end
    intents.setting = { key = 'language', value = nextCode }
  end
  tip(host, 'Langue : English, Français, Español, Italiano, Deutsch.')
  -- SetupLab actif (décision de Vincent du 21/10/2026 : « on l'ouvre, on l'active, on roule »)
  nextInline(host, 'SetupLab actif')
  if ui.checkbox('SetupLab actif', app.auto == true) then intents.autoToggle = true end
  tip(host, 'Actif : SetupLab affine tout seul le setup de la séance (tour rapide en essai, journée circuit, hotlap et '
    .. 'qualification ; course en course) et annonce chaque proposition ; à vous de l\'essayer, de trier ses réglages et de la '
    .. 'valider. En veille : rien n\'est calculé ni enregistré tout seul. Pour ce lancement d\'AC : jamais actif tout seul au '
    .. 'démarrage.')
  local title = {}
  if d and d.car then title[#title + 1] = tostring(d.car.name) end
  if d and d.trackFiles then title[#title + 1] = tostring(d.trackFiles.name) end
  local session = M.sessionLine(app.context)
  if session then title[#title + 1] = L.t(session) end
  if #title > 0 then small(host, table.concat(title, '  ·  '), palette.muted) end
  local autoText, autoColor = M.autoLine(app)
  small(host, autoText, palette[autoColor])
  local status, kind = M.statusLine(app)
  small(host, '• ' .. status, palette[kind])
  if M.onlineOffer(app) then
    if actionButton(host, app.ui, palette, M.ONLINE_ENABLE, 'primary', false) then
      intents.setting = { key = 'onlineActive', value = true }
    end
    tip(host, Config.help.onlineActive)
  end
  if d then
    local source = (d.carBase and d.carBaseMissing and #d.carBaseMissing == 0) and 'fichiers de la voiture'
      or (app.measureOnly and 'mesure uniquement (§9.4)' or 'données incomplètes')
    small(host, 'Données : ' .. source .. ' ; modèle ' .. M.modelState(app) .. ' ; tour rapide ' .. stateOf(app.quali)
      .. ', course ' .. stateOf(app.race), palette.muted)
  end
  rule(host, app.ui, palette.accent, 2)
end

-- Étape en cours (décision de Vincent du 26/10/2026 : « qu'on comprenne mieux le déroulement du principe de création de
-- setup, de continuation de setup ») : toujours en tête, ce qu'il faut faire maintenant et son bouton.
local START_NAMES = { mine = 'votre setup actuel', default = 'setup par défaut de la voiture', reference = 'votre référence' }
-- selected : onglet affiché ; la carte ne se montre que dans l'onglet de son genre (constat de Vincent du 02/11/2026 :
-- « Étape 3/4 · Essayer v3 » de la qualification apparaissait aussi dans les onglets COURSE et MÉMOIRE) ; nil : partout.
function M.stepModel(app, selected)
  if app.inert then return nil end
  local r = app.refine
  local kind = (r and r.active and r.kind) or (app.autoKind and app.autoKind()) or 'quali'
  if r and r.kind ~= kind then r = nil end
  local tabName = kind == 'race' and 'COURSE' or 'QUALIF'
  local tabId = kind == 'race' and 'Course' or 'Tour rapide'
  if selected ~= nil and selected ~= tabId then return nil end
  local start = app.start and app.start[kind]
  -- step : étape (1 à 4) de la barre, ou nil ; done : les 4 faites (validée ou figée) ; pendingLoad : à mettre dans la
  -- voiture (4 segments, pas finis)
  local title, text, color, actions, step, done, pendingLoad = nil, nil, 'accent', {}, nil, false, false
  local pending, trial, validated, keptInCar, rejectedInCar = nil, nil, nil, nil, nil
  for _, e in ipairs(r and r.history or {}) do
    if e.version and e.status == nil and e.version == r.version then pending = e end
    if e.version and e.status == 'essai' then trial = e end
    if e.version and e.status == 'validée' and e.trialInCar then keptInCar = e end
    if e.version and e.status == 'écartée' and r.driven == e.version then rejectedInCar = e end
    if e.version and e.status == 'validée' and app.saved and app.saved[kind] and app.saved[kind].signature == e.signature
        and app.saved[kind].text == e.text
        and r.driven ~= e.version then validated = e end
  end
  local raceWhy, raceAction = nil, nil
  if kind == 'race' and app.raceBlocker then raceWhy, raceAction = app.raceBlocker() end
  local memoryKey = app.memoryGroupOf and (app.memoryGroupOf(kind) .. '|' .. (app.wet and app.wet.state or 'sec'))
  local memory = app.memory and memoryKey and app.memory[memoryKey]
  -- qualification : la référence d'une séance d'essai sert aussi (comme pour la course)
  if kind ~= 'race' and not (memory and memory.text) and app.memory then
    local fallback = 'essai|' .. (app.wet and app.wet.state or 'sec')
    local f = app.memory[fallback]
    if f and (f.text or (f.modified and not (memory and memory.modified))) then memoryKey, memory = fallback, f end
  end
  local locked = memory and memory.text and memory.locked
  local unlock = locked and { memoryLock = { key = memoryKey, locked = false } } or {}
  local function withUnlock(intent)
    for k, value in pairs(unlock) do intent[k] = value end
    return intent
  end
  local running, finished = raceRun(app), kind == 'race' and raceEnd(app)
  local inRace = kind == 'race' and raceIn(app)
  local sessionStart = false
  local impossible = app.qualiImpossible and app.qualiImpossible()
  if impossible then
    -- calcul impossible pour de bon (voiture illisible, modèle incomplet, aucun réglage optimisable) : aucune étape à
    -- suivre, la raison et une seule action
    title, text, color = 'Calcul impossible avec cette voiture', impossible, 'unavailable'
    actions[1] = { label = 'Relancer la découverte###step_rediscover', intent = { rediscover = true }, style = 'primary',
      tip = 'Relit la voiture et le circuit (après un changement de voiture, de CSP ou de fichiers).' }
  elseif inRace and not (r and r.active) and not locked then
    -- séance de course, affinage pas lancé (demande de Vincent du 05/11/2026) : il part du setup en place
    sessionStart, step = true, 1
    title, text = 'Séance de course · Affiner pendant la course', 'SetupLab part du setup qui est dans la voiture et analyse '
      .. 'vos tours de course, trafic et incidents compris. Il calcule le setup à l\'arrivée, d\'après toute la course, pour '
      .. 'votre prochaine course. Rien n\'est chargé pendant la course.'
    if raceWhy then text = text .. ' À faire : ' .. raceWhy .. '.' end
    actions[1] = { label = 'Affiner pendant la course###step_race_session', intent = { refineStart = 'race', raceSession = true },
      style = 'primary', tip = 'Lance l\'affinage du setup de course sur cette course : un setup proposé à l\'arrivée, d\'après '
        .. 'vos tours de course.' }
  elseif kind == 'race' and raceWhy then
    -- course : elle part de la qualification validée (pas de départ à choisir)
    title, text, color = 'Course · avant le calcul', 'À faire : ' .. raceWhy .. '.', 'pending'
    if raceAction == 'qualif' then
      text = M.RACE_REQUIREMENT
      actions[1] = { label = 'Affiner le tour rapide###step_quali', intent = { refineStart = 'quali' }, style = 'primary',
        tab = 'Tour rapide', tip = 'Lance l\'affinage du setup de tour rapide (onglet QUALIF), même en séance de course.' }
    else
      text = text .. ' (onglet COURSE)'
    end
  elseif start == nil and kind ~= 'race' then
    -- 1. Départ (demande de Vincent du 26/10/2026) : de quel setup partir ; le choix active SetupLab
    step = 1
    title, text = 'Étape 1/4 · Départ', 'De quel setup SetupLab part-il ? Il le fait évoluer avec vos tours, version après '
      .. 'version (v1, v2…).'
    if locked then
      -- figée (cadenas) : choisir un départ la déverrouille
      text = tostring(memory.file) .. ' est figée (cadenas) : SetupLab ne propose plus rien sur ce circuit. Choisir un départ '
        .. 'la déverrouille.'
      actions[#actions + 1] = { label = 'Déverrouiller et reprendre ma référence###start_reference',
        intent = withUnlock({ start = { kind = kind, mode = 'reference' } }),
        style = 'primary', tip = 'Retire le cadenas, charge votre référence au stand, puis l\'affine.' }
    elseif memory and memory.text then
      actions[#actions + 1] = { label = 'Reprendre ma référence ' .. tostring(memory.file) .. '###start_reference',
        intent = { start = { kind = kind, mode = 'reference' } }, style = 'primary',
        tip = 'Votre setup validé sur ce circuit : chargé au stand, puis affiné.' }
    elseif memory and memory.modified then
      -- référence changée depuis sa validation (réenregistrée depuis le menu d'AC…) : dite, reprise si vous le choisissez
      -- (avis de Vincent du 28/11/2026)
      text = tostring(memory.file) .. ' a changé depuis sa validation (réglages modifiés dans le menu d\'AC ?) : SetupLab '
        .. 'ne la reprend comme référence que si vous la choisissez.'
      local intent = { start = { kind = kind, mode = 'reference', adopt = true } }
      if memory.locked then intent.memoryLock = { key = memoryKey, locked = false } end
      local label = memory.locked and 'Déverrouiller et reprendre ce fichier' or 'Reprendre ma référence telle qu\'elle est'
      actions[#actions + 1] = { label = label .. '###start_reference', intent = intent,
        style = 'primary', tip = 'Votre référence ' .. tostring(memory.file) .. ', modifiée depuis sa validation : gardée '
          .. 'comme référence avec ses réglages actuels, chargée au stand, puis affinée.' }
    end
    actions[#actions + 1] = { label = 'Mon setup actuel###start_mine', intent = withUnlock({ start = { kind = kind, mode = 'mine' } }),
      style = #actions == 0 and 'primary' or nil,
      tip = 'Le setup qui est dans la voiture : le vôtre (chargé depuis le menu de setup d\'AC) ou celui par défaut.' }
    if app.defaultAvailable == nil or app.defaultAvailable() then
      actions[#actions + 1] = { label = 'Setup par défaut de la voiture###start_default',
        intent = withUnlock({ start = { kind = kind, mode = 'default' } }),
        tip = 'Le setup d\'origine de la voiture : écrit dans un fichier SetupLab, chargé au stand, puis affiné.' }
    end
  elseif kind ~= 'race' and not start.ready then
    step = 1
    title, text, color = 'Étape 1/4 · Charger le départ', 'Au stand, menu de setup ouvert : bouton vert « Charger » (onglet '
      .. tabName .. ') pour mettre ' .. tostring(start.file) .. ' dans la voiture.', 'pending'
  elseif locked then
    done = true
    title, text, color = 'Setup figé', tostring(memory.file) .. ' est figé (cadenas) : SetupLab ne propose plus rien pour '
      .. 'cette séance. Déverrouillez-le pour reprendre l\'affinage.', 'muted'
    actions[1] = { label = 'Déverrouiller###step_unlock', intent = { memoryLock = { key = memoryKey, locked = false } },
      style = 'primary' }
  elseif not app.auto and not (r and r.active) then
    title, text, color = 'SetupLab en veille', 'Cochez « SetupLab actif » pour reprendre l\'affinage.', 'muted'
  elseif rejectedInCar and not (app.saved and app.saved[kind]) then
    local backups = app.backups or {}
    local backup = backups[#backups] and backups[#backups].name
    title, text, color = 'v' .. rejectedInCar.version .. ' non gardée · encore dans la voiture', 'Au stand, menu de setup '
      .. 'd\'AC : chargez votre setup d\'avant' .. (backup and (' (' .. backup .. ')') or '') .. ', ou changez de départ '
      .. 'ci-dessous. SetupLab repart du setup qui sera dans la voiture.', 'pending'
  elseif r and r.choice then
    -- 1.5.3 (décision de Vincent du 02/11/2026) : après chaque validation, continuer l'affinage ou figer
    local v, chosen = 'v' .. r.choice, nil
    for _, e in ipairs(r.history) do
      if e.version == r.choice then chosen = e end
    end
    local file = tostring(chosen and chosen.file or v)
    step, pendingLoad = 4, r.driven ~= r.choice
    done = not pendingLoad
    title, text, color = 'Étape 4/4 · ' .. v .. ' validée', 'Enregistrée : ' .. file .. '. Continuer l\'affinage (une '
      .. 'nouvelle version avec vos prochains tours), ou la figer ?', 'available'
    if (running or finished) and r.driven ~= r.choice then
      -- séance de course : enregistrée pour la prochaine course (rien ne se charge pendant la course)
      step, pendingLoad, done = 4, false, true
      text = 'Enregistrée : ' .. file .. ', pour votre prochaine course. Continuer l\'affinage, ou la figer ?'
    elseif r.driven ~= r.choice then
      text = 'Enregistrée : ' .. file .. '. Elle n\'est pas encore dans la voiture (bouton vert « Charger »). Continuer '
        .. 'l\'affinage, ou la figer ?'
    end
    actions[1] = { label = 'Continuer l\'affinage###step_continue', intent = { refineChoice = { version = r.choice } },
      style = 'primary', tip = 'SetupLab propose une nouvelle version à partir de ' .. v .. ' avec vos prochains tours.' }
    actions[2] = { label = 'Figer ' .. v .. ' (cadenas)###step_lock', intent = { refineChoice = { version = r.choice,
      lock = true } }, tip = 'Verrouille ' .. v .. ' : gardée en mémoire pour ce circuit, proposée à chaque visite ; '
      .. 'l\'affinage s\'arrête. Déverrouillable (onglet Mémoire).' }
  elseif (trial or pending) and (trial or pending).selectionNote then
    local e = trial or pending
    step, title, text, color = 3, 'v' .. e.version .. ' · ' .. L.t('Réglages proposés'), e.selectionNote, 'pending'
  elseif trial then
    local v = 'v' .. trial.version
    local f = versionLaps(app, trial)
    local saved = app.saved and app.saved[kind]
    local fileThere = trial.trial ~= nil and app.written[trial.trial.file] == trial.trial.hash and saved ~= nil
      and saved.path == trial.trial.path
    if r.driven ~= trial.version and not fileThere then
      step = 3
      title, text = 'Étape 3/4 · Essayer ' .. v, '« Essayer ' .. v .. ' » la met dans la voiture (un clic, au stand).'
      actions[1] = { label = 'Essayer ' .. v .. '###step_action', intent = { refineJudge = { version = trial.version,
        verdict = 'essayer' } }, style = 'primary' }
    elseif r.driven ~= trial.version then
      step = 3
      title, text = 'Étape 3/4 · Essayer ' .. v, 'Fichier d\'essai écrit : au stand, menu de setup ouvert, bouton vert '
        .. '« Charger » (onglet ' .. tabName .. '), puis roulez.'
    elseif lapCount(f, kind) > 0 then
      step = 4
      title, text = 'Étape 4/4 · Valider ' .. v, 'Elle vous convient : validez-la. Pour refuser un réglage précis : « Modifier… » '
        .. '(onglet ' .. tabName .. ').'
      actions[1] = { label = 'Valider ' .. v .. '###step_action', intent = { refineJudge = { version = trial.version,
        verdict = 'valider' } }, style = 'primary' }
    else
      step = 3
      title, text = 'Étape 3/4 · Essayer ' .. v,
        kind == 'race' and 'Roulez au moins un tour de course avec elle.' or 'Roulez au moins un tour propre avec elle.'
    end
  elseif keptInCar then
    step, pendingLoad = 4, true
    title, text = 'v' .. keptInCar.version .. ' validée · à charger au stand', 'L\'essai complet est encore dans la voiture : '
      .. 'au stand, bouton vert « Charger » (onglet ' .. tabName .. ') pour mettre v' .. keptInCar.version .. ' (réglages '
      .. 'gardés), puis roulez.'
  elseif pending and (running or (inRace and pending.ready == false)) then
    -- course lancée (ou séance de course, version pas encore prête) : la version reste provisoire, mise à jour à chaque
    -- tour ; proposée à l'arrivée
    step = 2
    title, text, color = 'Course · v' .. pending.version .. ' provisoire', 'Gain prévu ' .. Util.fmt(pending.gain, 3) .. ' s, '
      .. 'd\'après ' .. raceLapsLine(app, pending) .. '. SetupLab la recalcule à l\'arrivée, d\'après toute la course, pour '
      .. 'votre prochaine course. Rien n\'est chargé pendant la course.', 'pending'
  elseif pending and finished then
    -- arrivée : le setup de cette course, pour la prochaine
    local v = 'v' .. pending.version
    step = 4
    title, text = 'Course terminée · ' .. v .. ' pour votre prochaine course', 'Gain prévu ' .. Util.fmt(pending.gain, 3)
      .. ' s, d\'après ' .. raceLapsLine(app, pending) .. '. Pour refuser un réglage : « Modifier… » ; puis Valider : le '
      .. 'fichier est enregistré pour votre prochaine course.'
    actions[1] = { label = 'Valider ' .. v .. '###step_action', intent = { refineJudge = { version = pending.version,
      verdict = 'valider' } }, style = 'primary' }
  elseif pending and pending.ready == false then
    step = 2
    title, text, color = 'Étape 2/4 · Rouler', 'v' .. pending.version .. ' en préparation : SetupLab continue d\'analyser vos '
      .. 'tours ; elle sera prête à votre retour au stand.', 'pending'
  elseif pending then
    local v = 'v' .. pending.version
    step = 3
    title, text = 'Étape 3/4 · Essayer ' .. v, 'Gain prévu ' .. Util.fmt(pending.gain, 3) .. ' s. « Essayer » la met dans la '
      .. 'voiture, au stand, en un clic.'
    actions[1] = { label = 'Essayer ' .. v .. '###step_action', intent = { refineJudge = { version = pending.version,
      verdict = 'essayer' } }, style = 'primary' }
  elseif finished and r and r.active and not r.choice then
    -- arrivée (constat de Vincent du 05/11/2026 : « il ne m'affiche absolument rien ») : le calcul du setup de cette
    -- course, avec sa progression ; avant lui, l'enregistrement du dernier tour
    local q = app.race
    local d = app.discovery
    local laps = d and raceLapsLine(app, { originFamily = d.family, bucket = app.wet and app.wet.state or 'sec' }) or nil
    step, color = 4, 'pending'
    title = 'Course terminée · calcul du setup de course'
    if q and q.state == 'running' and q.opt and q.budget then
      local pct = math.floor(Util.clamp((q.opt.evaluations or 0) / math.max(1, q.budget), 0, 1) * 100 + 0.5)
      text = 'SetupLab calcule le setup de cette course' .. (laps and (', d\'après ' .. laps) or '') .. ' : ' .. pct
        .. ' %. Il vous sera annoncé dès qu\'il est prêt, pour votre prochaine course.'
    else
      text = tostring(r.waiting or 'calcul du setup de course à l\'arrivée')
    end
  elseif validated and (running or finished) then
    step, done = 4, true
    title, text = 'v' .. validated.version .. ' validée · pour votre prochaine course', 'Enregistrée : ' .. tostring(validated.file)
      .. '. Rien n\'est chargé pendant la course : chargez-la au stand avant votre prochaine course.'
  elseif validated then
    step, pendingLoad = 4, true
    title, text = 'v' .. validated.version .. ' validée · à charger au stand', 'Au stand, bouton vert « Charger », puis roulez : '
      .. 'l\'affinage repart d\'elle (étape 2).'
  else
    step = 2
    title, text = 'Étape 2/4 · Rouler', tostring(r and r.waiting
      or (kind == 'race' and 'Nouveau calcul au prochain tour de course.' or 'Nouveau calcul au prochain tour propre.'))
    if inRace then title = 'Course · analyse de vos tours' end
    local last = app.recorder and app.recorder.laps and app.recorder.laps.last
    if last and last.valid == false and r and r.phase == 'tours' then
      text = text .. (last.acValid and ' — dernier tour hors analyse : ' or ' — dernier tour non compté : ')
        .. L.t(tostring(last.reason or 'non valide')) .. (last.acValid and ' · compté au chrono d\'AC' or '')
    end
    if r and r.waiting and app.refineMinReached and not app.refineMinReached(r) then
      text = text .. ' (réglable : onglet RÉGLAGES, « Quand SetupLab propose un setup »)'
    end
  end
  return { kind = kind, tabName = tabName, tabId = tabId, title = title, text = text, color = color, actions = actions,
    step = step, done = done, pendingLoad = pendingLoad, start = kind ~= 'race' and start or nil, refine = r,
    sessionStart = sessionStart, raceRunning = running,
    pending = pending, trial = trial, validated = validated, keptInCar = keptInCar, rejectedInCar = rejectedInCar,
    memory = memory, memoryKey = memoryKey, locked = locked }
end

local function stepCard(host, app, intents, palette, selected)
  local model = M.stepModel(app, selected)
  if model == nil then return end
  local title, text, color, actions, kind, start = model.title, model.text, palette[model.color], model.actions, model.kind,
    model.start
  card(host, app.ui, color, function()
    withFont(host, 'Title', colored, host, title, color)
    -- Racing 26 : barre d'étapes (4 segments inclinés) ; validée ou figée : les 4 en vert
    local n, done = model.step, model.done
    local S = host.ui.skin
    if S and (n or done) then
      local okC, at = Util.call(host.ui.getCursor)
      local okW, avail = Util.call(host.ui.availableSpaceX)
      if okC and at and okW and Util.isFinite(avail) and Util.isFinite(at.x) then
        S.segments(at.x, at.y + 2, math.max(60, avail - 14), 5, 4, done and 4 or n, done and S.colors.go or S.colors.blue)
        local gap = vec(host, app.ui, 'stepGap')
        if gap then
          gap.x, gap.y = 1, 12
          Util.call(host.ui.dummy, gap)
        end
      end
    end
    wrapped(host, text, palette.text)
    for i, a in ipairs(actions) do
      if i > 1 then nextInline(host, a.label) end
      if actionButton(host, app.ui, palette, a.label, a.style, #actions == 1) then
        for k, value in pairs(a.intent) do intents[k] = value end
        if a.tab then app.ui.tab = a.tab end
      end
      if a.tip then tip(host, a.tip) end
    end
    -- départ choisi : rappel discret, et le changer
    if start and kind ~= 'race' then
      withFont(host, 'Small', function()
        colored(host, 'Départ : ' .. tostring(START_NAMES[start.mode] or start.mode)
          .. (start.file and (' (' .. start.file .. ')') or ''), palette.muted)
      end)
      nextInline(host, 'Changer de départ')
      if host.ui.button('Changer de départ###start_change') then intents.startReset = kind end
      tip(host, 'Repartir d\'un autre setup : votre setup actuel, celui par défaut de la voiture, ou votre référence.')
    end
  end)
end

-- Couleurs ImGui du thème Racing 26 : boutons, champs, en-têtes de section et onglets (onglet actif en cyan).
local THEME = {
  { 'Text', 'text' }, { 'TextDisabled', 'muted' }, { 'Border', 'line' }, { 'Separator', 'line' },
  { 'FrameBg', 'field' }, { 'FrameBgHovered', 'fieldHover' }, { 'FrameBgActive', 'fieldHover' },
  { 'Button', 'field' }, { 'ButtonHovered', 'fieldHover' }, { 'ButtonActive', 'accentDark' },
  { 'Header', 'field' }, { 'HeaderHovered', 'fieldHover' }, { 'HeaderActive', 'accentDark' },
  { 'Tab', 'bg' }, { 'TabHovered', 'fieldHover' }, { 'TabActive', 'field' }, { 'TabUnfocused', 'bg' },
  { 'TabUnfocusedActive', 'field' }, { 'CheckMark', 'accent' }, { 'SliderGrab', 'accent' }, { 'SliderGrabActive', 'accent' },
  { 'PlotHistogram', 'accent' }, { 'PopupBg', 'bg' }, { 'ScrollbarBg', 'bg' }, { 'ScrollbarGrab', 'field' },
  { 'ScrollbarGrabHovered', 'fieldHover' }, { 'ScrollbarGrabActive', 'accentDark' },
}
-- Trait bleu de 2 px sous l'onglet actif : appelé en tête du contenu de l'onglet, l'élément précédent est l'onglet.
local function tabUnderline(host, state, palette)
  local ui = host.ui
  local okA, a = Util.call(ui.itemRectMin)
  local okB, b = Util.call(ui.itemRectMax)
  local p, q = vec(host, state, 'tabA'), vec(host, state, 'tabB')
  if not (okA and okB and type(a) ~= 'number' and type(b) ~= 'number' and a and b and p and q) then return end
  if not (Util.isFinite(a.x) and Util.isFinite(b.x) and Util.isFinite(b.y)) then return end
  p.x, p.y = a.x, b.y - 2
  q.x, q.y = b.x, b.y
  Util.call(ui.drawRectFilled, p, q, palette.accent, 0)
end

-- Couleurs du thème résolues une fois (emplacement ImGui, couleur), puis posées à chaque image.
local function pushTheme(host, state, palette)
  local ui = host.ui
  local push = Util.get(ui, 'pushStyleColor')
  if not Caps.isCallable(push, host.ffi) then return 0 end
  local list = state.theme
  if list == nil then
    list = {}
    local styles = Util.get(ui, 'StyleColor')
    for _, item in ipairs(type(styles) == 'table' and THEME or {}) do
      local slot, color = styles[item[1]], palette[item[2]]
      if slot ~= nil and color ~= nil then list[#list + 1] = { slot, color } end
    end
    state.theme = list
  end
  for i = 1, #list do push(list[i][1], list[i][2]) end
  return #list
end

-- Onglet Mémoire : les setups validés ou figés de cette voiture sur ce circuit, par séance et état de piste.
local function memorySection(host, app, intents, palette)
  small(host, 'Setups validés ou figés pour cette voiture sur ce circuit (disposition comprise), par séance et état de piste ; '
    .. 'proposés à chaque visite.', palette.muted)
  if not app.memory or not next(app.memory) then
    small(host, 'Aucun setup validé pour l\'instant sur ce circuit.', palette.muted)
    return
  end
  memoryCard(host, app, intents, 'quali', palette)
  memoryCard(host, app, intents, 'race', palette)
end

-- Onglet Aide : le principe, pas à pas.
local HELP = {
  { 'Le principe', {
    'SetupLab calcule un setup pour la voiture et le circuit, puis l\'affine avec vos tours : il apprend votre façon de '
      .. 'piloter et propose des versions successives (v1, v2…).',
    'Rien n\'est enregistré sans votre accord, et le setup de la voiture ne change que sur votre clic, au stand.',
  } },
  { 'Les 4 étapes', {
    '1. Départ : choisissez de quel setup partir : votre setup actuel (celui qui est dans la voiture, le vôtre ou celui par '
      .. 'défaut), le setup par défaut de la voiture, ou votre référence validée sur ce circuit. Le choix active SetupLab et '
      .. 'met ce setup dans la voiture.',
    '2. Rouler : après le nombre de tours propres choisi (onglet RÉGLAGES, 0 pour tout de suite ; ou premier setup tout de '
      .. 'suite, d\'après la voiture et la piste), SetupLab propose une version. En piste, il annonce '
      .. 'qu\'il a le minimum d\'informations et continue d\'analyser vos tours ; elle est prête à votre retour au stand.',
    '3. Au stand, « Essayer vN » charge la sélection. Roulez avec elle. Pour revenir au setup précédent, utilisez « Recommencer ».',
    '4. Valider : « Valider vN » la garde telle quelle ; « Modifier… » pour refuser un réglage précis (par exemple l\'aileron '
      .. 'arrière) et garder le reste, la version gardée allant dans la voiture. Elle devient votre référence pour ce circuit. '
      .. 'SetupLab demande ensuite, à chaque fois : continuer l\'affinage (à partir d\'elle) ou la figer.',
  } },
  { 'Course', {
    'Le setup de course part d\'une de vos qualifs validées sur ce circuit (v1, v2…, même d\'un lancement d\'AC précédent) : '
      .. '« Partir de la qualif vN » la met dans la voiture et lance l\'affinage de la course, en un clic ; « Reprendre ma '
      .. 'course vN » reprend une course validée. Saisissez le nombre de tours de la course (onglet COURSE).',
    'Pendant une course (départ sur la grille) : ouvrez « SetupLab Track » depuis la barre d\'apps de CSP ; onglet COURSE, '
      .. '« Affiner pendant la course ». SetupLab part du setup qui est dans la voiture et analyse vos tours de course, trafic '
      .. 'compris (jamais pour la calibration). Rien n\'est chargé pendant la course ; à l\'arrivée, il vous propose le setup '
      .. 'de cette course : validez-le pour la prochaine.',
  } },
  { 'Overlay en jeu', {
    'La fenêtre « SetupLab Overlay » (barre d\'apps de CSP) montre en roulant si le setup en piste est mieux ou moins bien que '
      .. 'celui d\'avant, sur vos tours, et les réglages changés avec leur gain prévu.',
  } },
  { 'Fichiers', { Config.cleanupHelp } },
  { 'Mise à jour', {
    'Une fois par lancement d\'AC, SetupLab regarde sur GitHub si une version plus récente est publiée (réglage dans '
      .. 'l\'onglet RÉGLAGES). Si oui, « Mettre à jour », en haut de la fenêtre, l\'installe en un clic (au stand, voiture '
      .. 'arrêtée), après avoir vérifié '
      .. 'l\'archive ; CSP recharge alors SetupLab. Aucune donnée de jeu ni personnelle n\'est envoyée ; GitHub voit seulement '
      .. 'votre adresse IP, comme pour toute page web.',
  } },
  { 'Notice complète', {
    'Notice d\'utilisation, dans le dossier de l\'app (apps/lua/SetupLab/docs) : notice.fr.html en français, notice.html en '
      .. 'anglais. Problèmes et idées : https://github.com/VincentChevalier44/SetupLab/issues',
  } },
}
local function helpSection(host, palette, view)
  local blocks = {}
  for i, block in ipairs(HELP) do
    blocks[i] = { title = block[1], id = 'help_' .. i, draw = function()
      for _, text in ipairs(block[2]) do wrapped(host, text, palette.text) end
    end }
  end
  -- section « WHK Racing » (2.0.5), même contenu que la page du thème (src/dash.lua)
  local function whk()
    local intents = view.intents
    wrapped(host, 'Conçu par un pilote virtuel, pour les pilotes virtuels.', palette.muted)
    wrapped(host, 'Nos applications gratuites vous plaisent ?', palette.text)
    wrapped(host, 'Toutes les applications WHK Racing sont gratuites et le resteront. Aidez-nous à continuer de les '
      .. 'développer, de les améliorer et d\'accompagner vos courses.', palette.text)
    if host.ui.button('Soutenir WHK Racing sur Patreon###whk_patreon') then intents.openURL = Config.whk.patreon end
    if host.ui.button('Rejoindre gratuitement · Suivre le développement###whk_join') then
      intents.openURL = Config.whk.patreon
    end
    small(host, 'Découvrez nos autres applications', palette.muted)
    for _, a in ipairs(Config.whk.apps) do
      if a.current then
        small(host, a.name .. ' (cette app)', palette.muted)
      elseif a.url then
        if host.ui.button(a.name .. '###whk_app_' .. a.name) then intents.openURL = a.url end
      else
        small(host, a.name, palette.muted)
      end
    end
  end
  return function()
    for i, block in ipairs(blocks) do section(host, block.title, block.id, i <= 2, block.draw) end
    section(host, 'WHK RACING', 'help_whk', false, whk)
  end
end

-- Barre de message (Racing 26) : fond cyan sombre, filet cyan de 3 px à gauche, à la hauteur de l'image précédente ;
-- sans le thème, le message en couleur d'accent.
local function messageBar(host, app, palette)
  local message = app.ui.message
  local note = app.storeNotice and app.storeNotice(app.store)
  if note and not (message or ''):find(note, 1, true) then wrapped(host, note, palette.pending) end
  if not message then return end
  local ui, S = host.ui, host.ui.skin
  if not S then
    small(host, message, palette.accent)
    return
  end
  local okC, at = Util.call(ui.getCursor)
  local okW, avail = Util.call(ui.availableSpaceX)
  local h = app.ui.messageHeight
  local p, q = vec(host, app.ui, 'msgA'), vec(host, app.ui, 'msgB')
  if okC and at and okW and Util.isFinite(avail) and Util.isFinite(at.y) and h and p and q then
    p.x, p.y = at.x, at.y
    q.x, q.y = at.x + avail, at.y + h
    Util.call(ui.drawRectFilled, p, q, S.colors.select, 0)
    q.x = at.x + 3
    Util.call(ui.drawRectFilled, p, q, S.colors.blue, 0)
  end
  q.x, q.y = 1, 4
  Util.call(ui.dummy, q)
  Util.call(ui.indent, 12)
  small(host, message, palette.text)
  Util.call(ui.unindent, 12)
  local okB, bottom = Util.call(ui.getCursor)
  if okC and at and okB and bottom and Util.isFinite(bottom.y) and Util.isFinite(at.y) then
    app.ui.messageHeight = math.max(0, bottom.y - at.y)
  end
  q.x, q.y = 1, 4
  Util.call(ui.dummy, q)
end

-- Mise à jour en jeu (1.5.3) : une ligne en tête quand une version plus récente est publiée, l'état pendant
-- l'installation, la raison d'un échec (avec le lien de la page).
local function updateLine(host, app, intents, palette)
  local u = app.updater
  if not u then return end
  if u.state == 'available' and u.info then
    wrapped(host, 'Mise à jour disponible : ' .. tostring(u.info.version) .. ' (installée : ' .. tostring(Config.version)
      .. ')', palette.available)
    if actionButton(host, app.ui, palette, 'Mettre à jour###update_apply', 'go', false) then intents.updateApply = true end
    tip(host, Config.updateHelp)
  elseif u.state == 'downloading' or u.state == 'extracting' then
    colored(host, 'Mise à jour en cours : ' .. (u.state == 'downloading' and 'téléchargement' or 'installation') .. '…',
      palette.pending)
  elseif u.state == 'done' then
    colored(host, u.restartHint or 'Mise à jour installée : CSP recharge SetupLab.', u.restartHint and palette.pending or palette.available)
  elseif u.state == 'failed' then
    wrapped(host, 'Mise à jour impossible : ' .. tostring(u.why) .. '.', palette[u.mixed and 'unavailable' or 'pending'])
    if u.info and not u.wrote and actionButton(host, app.ui, palette, 'Réessayer###update_apply', 'go', false) then
      intents.updateApply = true
    end
    if u.info then
      small(host, 'Installez-la à la main depuis ' .. u.info.page, palette.muted)
      if host.ui.button('Copier le lien###update_link') then intents.updateCopyLink = true end
    end
  end
end

-- Conserver les fonctions des onglets tant que l'hôte et le thème sont les mêmes.
-- Seule la destination des clics appartient à l'image en cours.
local function mainTabs(host, app, palette)
  local view = { host = host, palette = palette }
  -- onglets (décision de Vincent du 26/10/2026 : onglets propres, l'onglet actif en couleur) ; identifiants français
  -- stables, libellés traduits
  local tabs = {
    { 'QUALIF###Tour rapide', function() kindSection(host, app, view.intents, 'quali', palette) end },
    { 'COURSE###Course', function() kindSection(host, app, view.intents, 'race', palette) end },
    { 'MÉMOIRE###Mémoire', function() memorySection(host, app, view.intents, palette) end },
    { 'MESURE###Mesure', function() measureSection(host, app, view.intents, palette) end },
    { 'RÉGLAGES###Réglages', settingsEditor(host, app, view, palette) },
    { 'DIAGNOSTIC###Capacités', function() M.capsSection(host, app, view.intents, palette) end },
    { 'AIDE###Aide', helpSection(host, palette, view) },
  }
  for _, tab in ipairs(tabs) do
    local id = select(2, Skin.split(tab[1]))
    tab.draw = function()
      tabUnderline(host, app.ui, palette)
      stepCard(host, app, view.intents, palette, id)
      tab[2]()
    end
  end
  view.draw = function()
    for _, tab in ipairs(tabs) do host.ui.tabItem(tab[1], tab.draw) end
  end
  view.tabs = tabs
  return view
end

local function drawMain(host, app, intents, palette, view)
  local ui, tabs = host.ui, view.tabs
  -- thème Racing 26 : pages de la maquette (src/dash.lua) ; contenu ImGui pour les onglets pas encore refaits
  if ui.skin and Dash.main(host, app, intents, M, tabs) then return end
  local okC0, origin0 = Util.call(ui.getCursor)
  local okS0, size0 = Util.call(ui.windowSize)
  local a0, b0 = vec(host, app.ui, 'bgA'), vec(host, app.ui, 'bgB')
  if okC0 and origin0 and okS0 and size0 and a0 and b0 and Util.isFinite(size0.x) and Util.isFinite(size0.y) then
    a0.x, a0.y = origin0.x, origin0.y
    b0.x, b0.y = origin0.x + size0.x, origin0.y + size0.y
    Util.call(ui.drawRectFilled, a0, b0, palette.bg, 0)
  end
  header(host, app, intents, palette)
  updateLine(host, app, intents, palette)
  local tabBar = ui.tabBar and ui.tabItem
  -- avec onglets : la carte d'étape dans l'onglet de son genre seulement (dessinée dans l'onglet affiché)
  if not tabBar then stepCard(host, app, intents, palette) end
  messageBar(host, app, palette)
  -- sans ui.tabBar, sections les unes sous les autres (une erreur dans un onglet n'est pas rattrapée ici : la colle
  -- la compte, sans redessiner les sections en double)
  if tabBar then
    ui.tabBar('setuplab_tabs', view.draw)
  else
    for _, tab in ipairs(tabs) do
      tab[2]()
      ui.separator()
    end
  end
end

function M.main(host, app, intents)
  host = hostFor(host, app)
  local palette = colors(app.ui, host)
  local view = app.ui.mainTabs
  if not view or view.host ~= host or view.palette ~= palette then
    view = mainTabs(host, app, palette)
    app.ui.mainTabs = view
  end
  local pushed = pushTheme(host, app.ui, palette)
  app.ui.cardIndex, view.intents = 0, intents
  local ok, err = pcall(drawMain, host, app, intents, palette, view)
  view.intents = nil
  if pushed > 0 then host.ui.popStyleColor(pushed) end
  if not ok then error(err, 0) end
end

-- Fenêtre en piste pendant que celle du menu de setup s'affiche : une ligne, sans bouton (une seule fenêtre traite les
-- clics).
function M.trackYield(host, app)
  host = hostFor(host, app)
  wrapped(host, 'SetupLab est ouvert dans le menu de setup ; cette fenêtre reprend en piste.', colors(app.ui, host).muted)
end

-- Onglet Capacités : panneau du J0, rapport, test d'écriture.
function M.capsSection(host, app, intents, palette)
  local ui = host.ui
  local d = app.discovery
  if d and d.caps then
    local counts = d.caps.counts or Caps.countByStatus(d.caps)
    local list = app.ui.capsTiles
    if not list then
      list = { { label = 'Disponibles' }, { label = 'À confirmer' }, { label = 'Indisponibles' }, { label = 'Sans objet' } }
      app.ui.capsTiles = list
    end
    list[1].value, list[1].color = tostring(counts.available), palette.available
    list[2].value, list[2].color = tostring(counts.pending), palette.pending
    list[3].value, list[3].color = tostring(counts.unavailable), palette.unavailable
    list[4].value, list[4].color = tostring(counts.na), palette.na
    tiles(host, app.ui, list, palette)
    section(host, 'Détail des capacités', 'caps_detail', false, function()
      local rows = {}
      for _, entry in ipairs(d.caps.list) do
        rows[#rows + 1] = {
          { text = '• ' .. entry.label, color = palette[entry.status], tip = entry.detail ~= '' and entry.detail or nil },
          { text = Caps.STATUS_LABEL[entry.status], color = palette[entry.status] },
        }
      end
      grid(host, 'caps_grid', { 0.66, 0.34 }, rows)
    end)
  else
    small(host, 'Capacités : sondage en attente.', palette.muted)
  end
  if ui.button('Relancer la découverte') then intents.rediscover = true end
  nextInline(host, 'Copier le rapport J0')
  if ui.button('Copier le rapport J0') then intents.copyReport = true end
  tip(host, 'Le rapport J0 se colle tel quel dans la conversation de développement. À faire de préférence depuis l\'écran de '
    .. 'setup, voiture aux stands.')
  nextInline(host, 'Enregistrer une copie du setup actuel')
  if ui.button('Enregistrer une copie du setup actuel') then intents.saveCopy = true end
  tip(host, 'Test d\'écriture : un nouveau fichier, copie exacte du setup actuel, sans rien modifier ni écraser.')
  -- audit F06 : mémoire d'un format inconnu ou plus récent, gardée intacte ; repartir à vide seulement sur ce clic
  if app.store and app.store.status == 'incompatible' then
    if ui.button('Repartir d\'une mémoire vide') then intents.storeReset = true end
    tip(host, 'La mémoire de SetupLab vient d\'une version plus récente ou est illisible : elle est gardée telle quelle et '
      .. 'rien n\'est enregistré. Ce bouton la remplace par une mémoire vide ; vos fichiers de setup ne sont pas touchés.')
  end
  local test = app.writeTest
  if test then
    wrapped(host, test.ok and ('Test d\'écriture réussi : ' .. tostring(test.path))
      or ('Test d\'écriture en échec : ' .. tostring(test.reason)), palette[test.ok and 'available' or 'unavailable'])
  else
    small(host, 'Écriture non testée.', palette.muted)
  end
  small(host, 'Thème de l\'interface : ' .. tostring(M.skinStatus or 'non évalué')
    .. (ui.skin and (ui.skin.fontDir and ' ; polices de l\'app' or ' ; polices absentes : Segoe UI') or ''),
    palette[ui.skin and 'available' or 'pending'])
  small(host, Config.appName .. ' ' .. Config.version .. ' — jalon ' .. Config.milestone, palette.muted)
end

-- ---------------------------------------------------------------------------
-- Overlay en jeu (bêta 1.3)
-- ---------------------------------------------------------------------------
-- Demande de Vincent du 22/10/2026 : « un petit overlay qui va permettre d'avoir une petite synthèse des
-- réglages qui ont été changés, de voir directement s'il y a un gain ou s'il y a une perte au niveau de chaque
-- réglage », « si le setup est mieux ou moins bien ». Réponses : compact (verdict, les réglages qui comptent le
-- plus, le reste sur une ligne) ; gain prévu chiffré par réglage. Le verdict vient de vos tours (le setup
-- entier) ; le gain d'un réglage est celui que prévoit le modèle (un réglage seul ne se mesure pas en piste).
local OVERLAY_ROWS = 4

-- Setup de SetupLab dans la voiture : version de l'affinage roulée, sinon référence de la mémoire chargée ;
-- et la version en attente de validation.
local function overlaySetup(app, kind)
  local r = app.refine
  local driven, pending = nil, nil
  if r and r.kind == kind then
    for _, e in ipairs(r.history) do
      if e.version and e.version == r.driven then driven = e end
      if e.version and e.version == r.version and e.status == nil then pending = e end
    end
  end
  local loaded = app.loaded and app.loaded[kind]
  if driven == nil and loaded then
    for _, m in pairs(app.memory or {}) do
      if m.file == loaded.name then driven = { file = m.file, family = m.family, bucket = m.bucket, fromMemory = true } end
    end
  end
  if pending and pending.selectionNote then pending = nil end
  return driven, pending
end

-- Réglages changés d'une version, du plus au moins important (gain prévu), triés une fois.
-- 1.5.11 : refait quand la liste de la version change (version en préparation recalculée à chaque tour : avant, l'overlay
-- gardait les réglages du premier calcul).
local function overlayChanges(e)
  if e.overlayChanges == nil or e.overlayChangesOf ~= e.changeList then
    local list = {}
    for _, c in ipairs(e.changeList or {}) do list[#list + 1] = c end
    table.sort(list, function(a, b) return math.abs(a.contribution or 0) > math.abs(b.contribution or 0) end)
    e.overlayChanges, e.overlayChangesOf = list, e.changeList
  end
  return e.overlayChanges
end

local function signedGain(gain)
  return signedDelta(gain)
end

-- Flèche (icône de CSP) avant le texte suivant ; sans icône, rien.
local function arrow(host, up, color)
  local ui = host.ui
  local icon = Util.get(Util.get(ui, 'Icons'), up and 'ArrowUp' or 'ArrowDown')
  if icon ~= nil and Util.call(ui.icon, icon, K.uiIconSize, color) then ui.sameLine() end
end

function M.overlay(host, app, intents)
  host = hostFor(host, app)
  local ui = host.ui
  -- thème Racing 26 : planches « Overlay en piste » et barre SetupLab (src/dash.lua, src/window.lua)
  if ui.skin and Dash.overlay(host, app, M, intents) then return end
  local palette = colors(app.ui, host)
  local okS, size = Util.call(ui.windowSize)
  local origin = vec(host, app.ui, 'overlayOrigin')
  if okS and size and origin and palette.overlay then Util.call(ui.drawRectFilled, origin, size, palette.overlay, 6) end
  if app.inert then
    colored(host, 'SetupLab · en veille : ' .. tostring(app.inert), palette.muted)
    return
  end
  local r = app.refine
  local kind = (r and r.kind) or (app.autoKind and app.autoKind()) or 'quali'
  local e, pending = overlaySetup(app, kind)
  local last = app.recorder and app.recorder.laps and app.recorder.laps.last
  local tMine = nil
  if e == nil then
    colored(host, 'SetupLab · aucun setup de SetupLab en piste', palette.muted)
    small(host, app.auto and 'Actif : chaque setup proposé s\'annonce ici ; l\'essayer au stand, trier ses réglages, puis le valider.'
      or 'Pour l\'affinage pendant que vous roulez : cochez « SetupLab actif » dans la fenêtre SetupLab, sur l\'écran de '
        .. 'setup (au stand).',
      palette.muted)
  else
    local name = e.version and ('v' .. e.version) or tostring(e.file)
    local where = (kind == 'race' and 'Course' or 'Qualif') .. ', ' .. (e.bucket == 'pluie' and 'pluie' or 'sec')
    colored(host, 'SetupLab · ' .. name .. ' en piste (' .. where .. ')', palette.accent)
    if e.status == 'écartée' then small(host, name .. ' non gardée : charger la référence au stand.', palette.pending) end
    -- verdict sur vos tours (le setup entier)
    local mine, before = versionLaps(app, e), realLaps(app, e.originFamily, e.bucket)
    local tBefore = Memory.sessionTime(before, kind)
    tMine = Memory.sessionTime(mine, kind)
    local word = kind == 'race' and 'Moyenne ' or 'Meilleur '
    if tMine and tBefore then
      colored(host, word .. M.lapTime(tMine) .. '   avant ' .. M.lapTime(tBefore), palette.text)
      local gain = tBefore - tMine
      if math.abs(gain) < K.lapTimeEps then
        colored(host, 'Identique au setup d\'avant', palette.muted)
      else
        local color = palette[gain > 0 and 'available' or 'unavailable']
        arrow(host, gain > 0, color)
        colored(host, (gain > 0 and 'Mieux de ' or 'Moins bien de ') .. Util.fmt(math.abs(gain), 3) .. ' s', color)
      end
    elseif tMine then
      colored(host, word .. realText(mine, kind) .. (e.fromMemory and '' or ' ; avant : aucun tour'), palette.text)
    else
      colored(host, (kind == 'race' and 'Un tour de course avec ' or 'Un tour propre avec ') .. name .. ' : verdict sur vos temps.',
        palette.muted)
    end
  end
  if last and Util.isFinite(last.time) and last.time > 0 then
    local text = 'Dernier tour ' .. M.lapTime(last.time)
    if not last.valid then
      text = text .. (last.acValid and ' : hors analyse (' or ' : non compté (') .. L.t(tostring(last.reason or 'non valide')) .. ')'
        .. (last.acValid and ' · compté au chrono d\'AC' or '')
        .. ((kind == 'race' and last.racePace) and ' · compté pour la course' or '')
    -- un tour de course (trafic, incident) n'est compté que par l'affinage de la course (relecture du 15/11/2026)
    elseif not (tMine and e and last.family == e.family) and r and r.active
        and (r.kind == 'race' or not (last.traffic or last.incident)) then
      local raceLap = r.kind == 'race'
      text = text .. (raceLap and ' : tour de course compté' or ' : tour propre compté')
    elseif tMine and e and last.family == e.family then
      local delta = last.time - tMine
      text = text .. (math.abs(delta) < K.lapTimeEps and kind ~= 'race' and ' (votre meilleur)' or (' (' .. signedGain(delta) .. ')'))
    end
    small(host, text, palette.muted)
  end
  if e then
    ui.separator()
    local list = e.fromMemory and {} or overlayChanges(e)
    if e.fromMemory then
      small(host, 'Setup de la mémoire du circuit : ' .. tostring(e.file), palette.muted)
    elseif #list == 0 then
      small(host, 'Aucun réglage changé.', palette.muted)
    else
      local rows = {}
      for i = 1, math.min(#list, OVERLAY_ROWS) do
        local c = list[i]
        -- optimum en limite de la plage explorée : gain prévu suivi de « ? » (à confirmer)
        local gain = { text = gainText(c.contribution or 0) .. (c.atBound and ' ?' or ''),
          color = palette[c.atBound and 'pending' or ((c.contribution or 0) >= 0 and 'available' or 'unavailable')],
          tip = c.atBound and 'À confirmer : optimum en limite de la plage explorée.' or nil }
        rows[#rows + 1] = { { text = c.var.label, tip = Explain.text(c, L.lang) },
          M.physicalText(c.var.kind, c.from) .. ' › ' .. M.physicalText(c.var.kind, c.to), gain }
      end
      grid(host, 'overlay', { 0.42, 0.36, 0.22 }, rows)
      if #list > OVERLAY_ROWS then
        local rest = 0
        for i = OVERLAY_ROWS + 1, #list do rest = rest + (list[i].contribution or 0) end
        local n = #list - OVERLAY_ROWS
        small(host, '+ ' .. n .. ' autre' .. (n > 1 and 's' or '') .. ' réglage' .. (n > 1 and 's' or '') .. ' : '
          .. gainText(rest), palette[rest >= 0 and 'available' or 'unavailable'])
      end
    end
  end
  if pending and pending ~= e then
    ui.separator()
    if pending.ready == false then
      local n = pendingLaps(app, pending)
      colored(host, 'v' .. pending.version .. ' en préparation : ' .. gainText(pending.gain or 0) .. ' prévu (provisoire), '
        .. n .. ' tour' .. (n > 1 and 's' or '') .. ' analysé' .. (n > 1 and 's' or ''), palette.pending)
      small(host, raceIn(app) and 'Proposée à l\'arrivée, pour votre prochaine course.' or 'Prête à votre retour au stand.',
        palette.muted)
    elseif raceRun(app) or raceEnd(app) then
      colored(host, 'v' .. pending.version .. ' : ' .. gainText(pending.gain or 0) .. ' prévu, onglet COURSE : Valider pour '
        .. 'votre prochaine course', palette.accent)
    else
      colored(host, 'v' .. pending.version .. ' prête : ' .. gainText(pending.gain or 0) .. ' prévu, au stand : Essayer, puis Valider',
        palette.accent)
    end
  end
  -- minimum avant une proposition, course en attente, version en essai : ce qu'il reste à faire
  if r and r.active and r.waiting and not pending then
    small(host, r.waiting, palette[r.phase == 'calcul' and 'accent' or 'muted'])
  end
  if e and not e.fromMemory then small(host, 'Par réglage : gain prévu par le modèle ; en haut : vos tours.', palette.muted) end
end

-- Le journal n'évolue qu'à l'ajout d'une ligne. Les deux rendus partagent une copie bornée, par langue.
function M.debugEntries(app)
  local log = app.log
  local old = app.ui.debugEntries
  if old and old.log == log and old.seq == log.seq and old.lang == L.lang then return old.rows end
  local rows = {}
  for i, e in ipairs(Util.logEntries(log)) do
    local stamp, message = Util.fmt(e.t, 1) .. ' s', L.t(e.text)
    rows[i] = { stamp = stamp, level = e.level, code = e.code, message = message,
      line = stamp .. '  ' .. e.level .. '  ' .. e.code .. L.t(' : ') .. message }
  end
  app.ui.debugEntries = { log = log, seq = log.seq, lang = L.lang, rows = rows }
  return rows
end

function M.frameStats(app)
  if not app.clock then return '—' end
  local p95, p99 = Util.framePercentiles(app.perf, app.now)
  if not p95 then return '—' end
  return Util.fmt(p95, 2) .. ' · ' .. Util.fmt(p99, 2) .. ' ms'
end

function M.debug(host, app)
  host = hostFor(host, app)
  local ui = host.ui
  -- thème Racing 26 : planche « Fenêtre Debug » (src/dash.lua)
  if ui.skin and Dash.debug(host, app, M) then return end
  local s = app.scheduler.stats
  local p = app.perf
  ui.text('Horloge : ' .. (app.clock and tostring(app.clockSource or 'QueryPerformanceCounter')
    or ('repli quota (' .. tostring(app.clockReason) .. ')'))
    .. ' ; boucle : ' .. tostring(app.updateSource or 'pas encore appelée'))
  local offset = app.utcOffset and app.utcOffset() or nil
  ui.text('Heure des noms de fichiers : ' .. (offset and ('locale (UTC' .. (offset >= 0 and '+' or '-')
    .. Util.fmt(math.abs(offset) / 3600, 2) .. ' h)') or ('UTC (' .. tostring(app.utcOffsetReason) .. ')')))
  -- lignes qui changent à chaque image : modèle traduit une fois, puis rempli (L.f)
  ui.text(L.f('Ordonnanceur : %s tranches ; dernière %s ms ; max %s ms ; au-delà de %s ms : %s ; unité max %s ms', s.slices,
    Util.fmt(s.lastSliceMs, 3), Util.fmt(s.maxSliceMs, 3), Config.K.sliceAlertMs, p.slowSlices, Util.fmt(s.maxUnitMs, 3)))
  ui.text(L.f('Tâches : %s terminées, %s en échec, %s annulées', s.completed, s.failed, s.cancelled))
  ui.text(L.f('Coût de l\'app par frame : dernier %s ms ; moyen %s ms ; max %s ms', Util.fmt(p.lastMs, 3), Util.fmt(p.avgMs, 3),
    Util.fmt(p.maxMs, 3)))
  ui.text('P95 · P99    ' .. M.frameStats(app))
  ui.text(L.f("Garde de frame : %s tranches sautées ; %s tranches réduites (chute d'images/s) ; erreurs %s", p.guardSkips,
    p.slowFrames, p.errors))
  ui.text(L.f('Journal : %s/%s lignes ; %s répétitions filtrées', app.log.count, app.log.capacity, app.log.dropped))
  ui.separator()
  local entries = M.debugEntries(app)
  for i = #entries, 1, -1 do ui.textWrapped(entries[i].line) end
end

-- Aides partagées avec les pages Racing 26 (src/dash.lua)
M.tip, M.realLaps, M.realTime, M.versionLaps, M.realText = tip, realLaps, realTime, versionLaps, realText
M.cleanBestApart = cleanBestApart
M.raceRun, M.raceIn, M.raceEnd, M.raceLapsLine = raceRun, raceIn, raceEnd, raceLapsLine
M.gainText, M.itemText, M.KIND, M.loadLabel, M.LOAD_TIP = gainText, itemText, KIND, loadLabel, LOAD_TIP
M.START_NAMES, M.sessionRaceLaps = START_NAMES, sessionRaceLaps
M.FACTOR_ORDER, M.FACTOR_LABELS = FACTOR_ORDER, FACTOR_LABELS
M.overlaySetup, M.overlayChanges, M.capsCounts = overlaySetup, overlayChanges, Caps.countByStatus

return M
