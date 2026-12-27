-- SetupLab — pages « Racing 26 » (maquette de Vincent, canevas Design « SetupLab 2026 — Refonte UI » ; décision du
-- 03/11/2026 : « tout refaire, puis publier »). Mise en page des planches : en-tête fixe (logo, voiture et circuit, état,
-- langue, interrupteur, onglets), puis la page de l'onglet dans une fenêtre enfant qui défile : ligne d'état, message,
-- carte d'étape, panneaux. Dessin en coordonnées de page (origine : le curseur au début de la page), boutons invisibles
-- placés au curseur. Les données et les actions viennent des modèles de src/ui.lua (stepModel, versionModel…), les
-- mêmes que pour les contrôles ImGui (repli sans DWrite) : mêmes libellés, identifiants et intentions.
-- Largeur : deux colonnes quand la fenêtre a au moins K.uiDashWide px, tout empilé en dessous (planche « Fenêtre étroite » ;
-- paliers de la méthode responsive commune des apps WHK Racing, 16/12/2026 : une colonne sous 760 px de fenêtre).
local Util = require('src/util')
local Config = require('src/config')
local L = require('src/i18n')
local Skin = require('src/skin')
local SetupSpace = require('src/setup_space')
local Window = require('src/window')
local ErsMap = require('src/ers_map')

local M = { frame = 0 }
-- légende de la carte ERS : état d'un point du tracé, libellé
local ERS_LEGEND = { { 2, 'déployer' }, { 1, 'profil de la voiture' }, { 0, 'récupérer, lever, freiner' } }
local K = Config.K

-- contexte de l'image en cours (une seule fenêtre dessinée à la fois) et vec2 réutilisés (aucune allocation par image)
local X = { host = nil, ui = nil, S = nil, c = nil, app = nil, intents = nil, U = nil, ox = 0, oy = 0, s = 1, loadShown = {} }
local V = nil
-- Titre d'une carte d'étape : blanc (maquette Racing 26), sauf les mises en garde (palette de src/ui.lua -> jeton du thème,
-- src/skin.lua) : à faire en ambre, refus en rouge.
local STATUS_TOKEN = { pending = 'warn', unavailable = 'danger' }

-- deux colonnes ? D'après la largeur de la fenêtre (palier commun), pas celle du contenu qui ôte marges et barre de défilement
local function wideAt(w) return (X.winW or w) >= K.uiDashWide end

local function vec(i, x, y)
  local p = V[i]
  p.x, p.y = x, y
  return p
end

-- ---------------------------------------------------------------------------
-- Texte : capitales (UTF-8), mesures en cache, dessin
-- ---------------------------------------------------------------------------

local UPPER = { ['é'] = 'É', ['è'] = 'È', ['ê'] = 'Ê', ['ë'] = 'Ë', ['à'] = 'À', ['â'] = 'Â', ['ä'] = 'Ä', ['ç'] = 'Ç',
  ['ô'] = 'Ô', ['ö'] = 'Ö', ['û'] = 'Û', ['ù'] = 'Ù', ['ü'] = 'Ü', ['î'] = 'Î', ['ï'] = 'Ï', ['œ'] = 'Œ', ['æ'] = 'Æ',
  -- espagnol, italien, allemand (23/12/2026) ; ß en capitales : SS (sans le ẞ, absent des polices)
  ['á'] = 'Á', ['í'] = 'Í', ['ó'] = 'Ó', ['ú'] = 'Ú', ['ñ'] = 'Ñ', ['ì'] = 'Ì', ['ò'] = 'Ò', ['ß'] = 'SS' }
local upCache, upCount = {}, 0
-- capitales d'un texte déjà traduit (traduire d'abord : les clés du dictionnaire restent en casse normale)
-- Valeur qui change à chaque image (coût par image, progression d'un calcul, points du tour) gardée quelques images
-- (1.5.11) : le texte reste le même entre deux rafraîchissements, ses mesures et sa traduction restent en cache (avant :
-- une chaîne nouvelle à chaque image, mesurée en DirectWrite).
local held = {}
local function hold(key, value, frames)
  local f = X.app and X.app.frameNo or 0
  local e = held[key]
  if e == nil then
    e = {}
    held[key] = e
  end
  if e.f == nil or f - e.f >= frames or f < e.f then e.f, e.v = f, value end
  return e.v
end
M.hold = hold

local function up(s)
  local hit = upCache[s]
  if hit then return hit end
  local out = s:upper():gsub('[\195\197][\128-\191]', UPPER)
  if upCount > 2000 then upCache, upCount = {}, 0 end
  upCache[s], upCount = out, upCount + 1
  return out
end

-- cache des mesures : rôle → taille → largeur de retour à la ligne (0 : aucune) → texte → { largeur, hauteur } ; aucune
-- chaîne construite par appel
local sizes, older, wcount = {}, nil, 0
local function lookup(cache, role, size, wk, s)
  local a = cache[role]
  local b = a and a[size]
  local d = b and b[wk]
  return d and d[s]
end
-- Texte net (demande du pilote du 16/12/2026, même méthode qu'AdvancedIA) : taille de police au pixel entier, position du
-- texte au pixel ; jamais de taille ni de position fractionnaire (DWrite les dessine floues).
local function pix(v) return math.floor(v + 0.5) end
M.pix = pix
-- Échelle de la fenêtre (méthode responsive v4, 17/12/2026) : la page se dessine en unités virtuelles ; X.s les convertit
-- en pixels (taille du texte choisie, réduite sous 640 px virtuels ; taille de l'overlay). Positions au pixel, tailles de
-- police entières, mesures rendues en unités virtuelles.
local function scrX(x) return pix(X.ox + x * X.s) end
local function scrY(y) return pix(X.oy + y * X.s) end
-- X.minPx : plancher de la police en pixels réels, posé par l'overlay seul (méthode v5.1, 10 px) ; nil ailleurs
local function fpx(size) return math.max(X.minPx or 1, pix(size * X.s)) end
local function bsize(w, h) return vec(3, math.max(1, pix(w * X.s)), math.max(1, pix(h * X.s))) end
-- contrôles ImGui natifs (curseurs, saisie) : leur hauteur ne suit pas l'échelle (aucune échelle de police par fenêtre
-- dans CSP) ; leurs lignes gardent la place de NATIVE_H px réels
local NATIVE_H = 22
-- échelle d'une fenêtre de réglages de W px (méthode v5 : la fenêtre est un zoom net) : la taille du texte choisie, réduite
-- par pas de 0,05 dès que la fenêtre est plus étroite que la mise en page complète (designW px à 1×), jamais sous 0,5 ;
-- en dernier recours, juste assez pour tenir 640 px virtuels
local function windowScale(W, chosen, designW)
  local step = K.uiScaleStep
  local s = Util.clamp(tonumber(chosen) or 0.85, K.uiTextScaleMin, K.uiTextScaleMax)
  s = math.min(s, math.floor(W / (designW or K.uiDesignW) / step + 1e-6) * step)
  if W / s < K.uiMinVirtual then s = math.floor(W / K.uiMinVirtual / step + 1e-6) * step end
  return math.max(K.uiScaleFloor, s)
end
M.windowScale = windowScale

local function measure(role, size, s, wrap)
  size = fpx(size)
  local wk = (wrap and wrap > 0) and math.floor(wrap * X.s) or 0
  local bySize = sizes[role]
  if bySize == nil then
    bySize = {}
    sizes[role] = bySize
  end
  local byWrap = bySize[size]
  if byWrap == nil then
    byWrap = {}
    bySize[size] = byWrap
  end
  local byText = byWrap[wk]
  if byText == nil then
    byText = {}
    byWrap[wk] = byText
  end
  local hit = byText[s]
  if hit then return hit[1] / X.s, hit[2] / X.s end
  -- génération précédente : les textes stables survivent au vidage (les nombres qui changent à chaque image, non)
  hit = older and lookup(older, role, size, wk, s)
  if hit == nil then
    local ok, m = pcall(X.S.call, role, X.ui.measureDWriteText, s, size, wk > 0 and wk or nil)
    hit = { (ok and m and m.x) or (#s * size * 0.5), (ok and m and m.y) or (size * 1.25) }
  end
  byText[s], wcount = hit, wcount + 1
  if wcount > 4000 then sizes, older, wcount = {}, sizes, 0 end
  return hit[1] / X.s, hit[2] / X.s
end

-- Ne mesurer la largeur que si elle sert à positionner le texte suivant.
local function text(role, size, s, x, y, color)
  local ui = X.S.real or X.ui
  X.S.call(role, ui.dwriteDrawText, s, fpx(size), vec(1, scrX(x), scrY(y)), color or X.c.light)
end

local function textWidth(role, size, s, x, y, color)
  text(role, size, s, x, y, color)
  return (measure(role, size, s))
end

-- Le diagnostic connaît déjà la hauteur après son calcul de mise en page.
local function textBox(role, size, s, x, y, w, color, dry, height)
  -- largeur nulle ou négative (fenêtre trop étroite) : rien, jamais un rectangle inversé pour DirectWrite (audit I01)
  if not (w and w > 0) then return 0 end
  local h = height or select(2, measure(role, size, s, w))
  if dry then return h end
  local ui = X.S.real or X.ui
  local clipped = ui.dwriteDrawTextClipped
  if clipped then
    local start = ui.Alignment and ui.Alignment.Start or -1
    local x1, y1 = scrX(x), scrY(y)
    X.S.call(role, clipped, s, fpx(size), vec(1, x1, y1), vec(2, x1 + math.floor(w * X.s), y1 + math.ceil(h * X.s) + 2),
      start, start, true, color or X.c.light)
  else
    text(role, size, s, x, y, color)
  end
  return h
end

-- texte coupé avec « … » pour tenir dans w (gardé : une recherche par texte et par largeur)
local cuts, ccount = {}, 0
local function fitted(role, size, s, w)
  if measure(role, size, s) <= w then return s end
  local fs, pw = fpx(size), math.floor(w * X.s)
  local key = role .. fs .. '|' .. pw
  local byKey = cuts[key]
  if byKey == nil then
    byKey = {}
    cuts[key] = byKey
  end
  local hit = byKey[s]
  if hit == nil then
    hit = X.S.fitIn(role, s, fs, pw)
    if ccount > 1500 then cuts, ccount = {}, 0 end
    byKey[s], ccount = hit, ccount + 1
  end
  return hit
end

-- ---------------------------------------------------------------------------
-- Formes
-- ---------------------------------------------------------------------------

local function rect(x1, y1, x2, y2, color)
  X.ui.drawRectFilled(vec(1, scrX(x1), scrY(y1)), vec(2, scrX(x2), scrY(y2)), color, 0)
end
local function panel(x1, y1, x2, y2, color)
  X.S.panel(scrX(x1), scrY(y1), scrX(x2), scrY(y2), color or X.c.panel, Skin.CUT * X.s)
end
local function slanted(x1, y1, x2, y2, slant, color)
  X.S.slanted(scrX(x1), scrY(y1), scrX(x2), scrY(y2), slant * X.s, color)
end
local function dot(x, y, r, color)
  Util.call(X.ui.drawCircleFilled, vec(1, scrX(x), scrY(y)), r * X.s, color, 16)
end
local function line(x1, y1, x2, y2, color, thickness)
  if not Util.call(X.ui.drawLine, vec(1, scrX(x1), scrY(y1)), vec(2, scrX(x2), scrY(y2)), color, (thickness or 1) * X.s) then
    rect(math.min(x1, x2), math.min(y1, y2), math.max(x1, x2) + (thickness or 1), math.max(y1, y2) + (thickness or 1), color)
  end
end

-- libellé de section : Barlow Condensed 600, capitales, gris
local function lab(s, x, y, color, size)
  text('label', size or 11, up(L.t(s)), x, y, color or X.c.grey)
end

-- ---------------------------------------------------------------------------
-- Boutons
-- ---------------------------------------------------------------------------

local function hovered()
  local ok, h = Util.call(X.ui.itemHovered)
  return ok and h == true
end
local function tip(s)
  if s and hovered() then X.U.tip(X.host, s) end
end
-- infobulle en deux textes traduits chacun (titre d'un bouton à icône, puis son explication)
local function tip2(title, s)
  if not hovered() then return end
  Util.call(X.ui.tooltip, function()
    local pushed = Util.call(X.ui.pushTextWrapPosition, K.uiTooltipWidth)
    X.ui.plainText(title)
    if s then X.ui.plainText(s) end
    if pushed then Util.call(X.ui.popTextWrapPosition) end
  end)
end

-- bouton incliné (parallélogramme 9 px) ; style : 'primary' (cyan, rayures), 'go', 'danger', 'outline', nil (contrôle) ;
-- align : 'left' (libellé à gauche, bouton principal) ; renvoie vrai au clic
local function button(label, x, y, w, h, style, size, align, shown)
  local visible, id = Skin.split(label)
  X.ui.setCursor(vec(1, scrX(x), scrY(y)))
  local clicked = X.ui.invisibleButton('###' .. id, bsize(w, h))
  local hot = hovered()
  local c = X.c
  local bg, fg = hot and c.controlHover or c.control, c.light
  if style == 'primary' then
    bg, fg = hot and c.blueHover or c.blue, c.dark
  elseif style == 'go' then
    bg, fg = hot and c.goHover or c.go, c.goText
  elseif style == 'danger' then
    bg, fg = hot and c.dangerHover or c.danger, c.dangerText
  elseif style == 'outline' then
    bg, fg = hot and c.raisedHover or c.select, c.blueSoft
  end
  slanted(x, y, x + w, y + h, 9, bg)
  size = size or 14
  local s = shown or up(L.t(visible))
  local room = w >= 60 and (w - 24) or (w - 6)
  if measure('button', size, s) > room and size > 11 then size = size - 2 end
  s = fitted('button', size, s, room)
  local tw, th = measure('button', size, s)
  local tx = align == 'left' and (x + 22) or (x + (w - tw) / 2)
  if style == 'primary' then
    -- rayures sombres sur la droite (kit Racing 26) : barres de 4 px inclinées, tous les 11 px, jamais sous le libellé
    local lean = math.floor(h * 0.53)
    local last = x + w - 9 - lean - 4
    for i = 0, 4 do
      local sx = last - i * 11
      if sx < tx + tw + 6 then break end
      X.S.quad(scrX(sx + lean), scrY(y), scrX(sx + lean + 4), scrY(y), scrX(sx + 4), scrY(y + h), scrX(sx), scrY(y + h),
        c.stripe)
    end
  end
  text('button', size, s, tx, y + (h - th) / 2, fg)
  return clicked
end

-- bouton carré à icône (Recommencer, Figer) : icône CSP si elle existe, sinon le libellé court
local function iconButton(label, icon, short, x, y, w, h)
  local _, id = Skin.split(label)
  X.ui.setCursor(vec(1, scrX(x), scrY(y)))
  local clicked = X.ui.invisibleButton('###' .. id, bsize(w, h))
  local hot = hovered()
  slanted(x, y, x + w, y + h, 9, hot and X.c.controlHover or X.c.control)
  local icons = Util.get(X.ui, 'Icons')
  local glyph = icons and Util.get(icons, icon)
  if glyph and X.ui.drawIcon then
    X.ui.drawIcon(glyph, vec(1, scrX(x + w / 2 - 8), scrY(y + h / 2 - 8)), vec(2, scrX(x + w / 2 + 8), scrY(y + h / 2 + 8)),
      X.c.light)
  else
    local tw, th = measure('button', 12, short)
    text('button', 12, short, x + (w - tw) / 2, y + (h - th) / 2, X.c.light)
  end
  return clicked
end

local function apply(intent)
  for k, value in pairs(intent) do X.intents[k] = value end
end

-- ---------------------------------------------------------------------------
-- Éléments du kit
-- ---------------------------------------------------------------------------

-- barre d'étapes : 4 segments inclinés (−20°) et leurs noms ; faites en vert, en cours en cyan, à venir en gris
local STEPS = { 'Départ', 'Rouler', 'Essayer', 'Valider' }
local function stepBar(x, y, w, step, done, labels)
  local gap = 4
  local each = (w - gap * 3) / 4
  for i = 1, 4 do
    local x1 = x + (i - 1) * (each + gap)
    local color = (done or (step and i < step)) and X.c.go or (step == i and X.c.blue or X.c.segmentOff)
    slanted(x1, y, x1 + each, y + 5, 2, color)
    if labels then
      local ink = (done or (step and i < step)) and X.c.go or (step == i and X.c.light or X.c.grey)
      lab(STEPS[i], x1, y + 9, ink, 10)
    end
  end
  return labels and 22 or 5
end

-- pastille de couleur et texte en mono (ligne d'état)
local function chip(x, y, color, name, value)
  dot(x + 3, y + 7, 3, color)
  local w = textWidth('mono', 11, up(L.t(name)), x + 12, y, X.c.grey)
  local w2 = textWidth('mono', 11, L.t(value), x + 12 + w + 6, y, X.c.light)
  return 12 + w + 6 + w2
end

-- barre de message : filet de 3 px à gauche, fond selon la sorte (info, attention, erreur) ; renvoie sa hauteur
local function messageBar(s, x, y, w, sort, dry)
  local c = X.c
  local bg, edge, ink = c.select, c.blue, c.light
  if sort == 'warn' then
    bg, edge, ink = c.warnBg, c.warn, c.warnText
  elseif sort == 'error' then
    bg, edge, ink = c.errBg, c.danger, c.badInk
  elseif sort == 'go' then
    bg, edge, ink = c.okBg, c.go, c.light
  end
  local h = math.max(24, textBox('text', 12, s, x + 12, y + 5, w - 22, ink, true) + 10)
  if dry then return h end
  rect(x, y, x + w, y + h, bg)
  rect(x, y, x + 3, y + h, edge)
  textBox('text', 12, s, x + 12, y + 5, w - 22, ink)
  return h
end

-- État des réglages et de la mémoire, commun à tous les écrans.
local function appMessages(app, x, cy, w)
  if app.ui.message then cy = cy + messageBar(L.t(app.ui.message), x, cy, w, 'info') + 8 end
  local note = app.storeNotice and app.storeNotice(app.store)
  if note and not (app.ui.message or ''):find(note, 1, true) then
    cy = cy + messageBar(L.t(note), x, cy, w, app.store.failed and 'error' or 'warn') + 8
  end
  return cy
end

-- tuile de chrono : libellé, valeur en italique très gras
local function chrono(label, value, x, y, size, color)
  lab(label, x, y)
  text('display', size, value, x, y + 15, color or X.c.light)
end

-- ---------------------------------------------------------------------------
-- En-tête (planche « En-tête + onglets ») : 84 px en large, deux lignes en étroit
-- ---------------------------------------------------------------------------

local SESSION_SHORT = { [1] = 'Essai', [2] = 'Qualification', [3] = 'Course', [4] = 'Hotlap', [5] = 'Time attack', [6] = 'Drift',
  [7] = 'Drag' }

local function gainColor(gain)
  if math.abs(gain) < K.lapTimeEps then return X.c.grey end
  return gain > 0 and X.c.go or X.c.danger
end

local function versionShort()
  local beta = tostring(Config.version):match('beta%.(.+)$')
  return beta and ('β' .. beta) or tostring(Config.version)
end

-- ligne de séance : « Qualification · sec · air 22 °C · piste 29 °C · grip 98 % »
local function sessionText(app)
  local name = app.context and SESSION_SHORT[app.context.sessionType]
  local wet = app.wet and app.wet.state == 'pluie' or false
  local c = X.U.currentWeather(app)
  local air, road, grip = c and c.airTemp, c and c.roadTemp, c and c.roadGrip
  local last = app.ui.sessionLabel
  if last and last.name == name and last.lang == L.lang and last.wet == wet
      and last.air == air and last.road == road and last.grip == grip then return last.text end
  local parts = {}
  if name then parts[#parts + 1] = L.t(name) end
  parts[#parts + 1] = L.t(wet and 'pluie' or 'sec')
  local c = X.U.currentWeather(app)
  if c and Util.isFinite(c.airTemp) then parts[#parts + 1] = L.f('air %s °C', Util.fmt(c.airTemp, 0)) end
  if c and Util.isFinite(c.roadTemp) then parts[#parts + 1] = L.f('piste %s °C', Util.fmt(c.roadTemp, 0)) end
  if c and Util.isFinite(c.roadGrip) then parts[#parts + 1] = L.f('grip %s %%', Util.fmt(c.roadGrip * 100, 0)) end
  local label = table.concat(parts, ' · ')
  app.ui.sessionLabel = { text = label, name = name, lang = L.lang, wet = wet, air = air, road = road, grip = grip }
  return label
end

local TAB_SHORT = { ['DIAGNOSTIC'] = 'DIAG.', ['DIAGNOSTICS'] = 'DIAG.' }

-- onglets inclinés (−14°) ; l'actif en cyan plein ; petit compteur (version en cours, setups en mémoire) ; renvoie la
-- hauteur. Texte net (16/12/2026) : la police garde sa taille (jamais réduite selon la largeur) ; si les onglets ne
-- tiennent pas, la marge se resserre par paliers entiers, puis ils passent sur une ligne de plus.
local TAB_PADS = { 14, 10, 7, 5 }
local tabItems = {}   -- réutilisées d'une image à l'autre (aucune allocation par image)
local function tabsRow(tabs, x, y, w, narrow, sups)
  local app = X.app
  local fs = 15
  local h = narrow and 30 or 34
  local first = narrow and 3 or 1
  -- libellés et largeurs au naturel
  local items = tabItems
  for i = #tabs + 1, #items do items[i] = nil end
  for i, tab in ipairs(tabs) do
    local it = items[i]
    if not it or it.source ~= tab[1] then
      local label, id = Skin.split(tab[1])
      it = { source = tab[1], label = label, id = id, button = '###tab_' .. id }
      items[i] = it
    end
    local visible = up(L.t(it.label))
    if narrow then visible = TAB_SHORT[visible] or visible end
    local changed = it.scale ~= X.s or it.skin ~= X.S
    if changed or it.visible ~= visible then
      it.tw, it.th = measure('button', fs, visible)
      it.visible = visible
    end
    local sup = sups[it.id]
    if changed or sup ~= it.sup then
      it.sup = sup
      it.sw = sup and (pix(measure('mono', 9, sup)) + 8) or 0
    end
    it.scale, it.skin = X.s, X.S
  end
  local p = TAB_PADS[#TAB_PADS]
  for k = first, #TAB_PADS do
    local total = 0
    for _, it in ipairs(items) do total = total + pix(it.tw) + 2 * TAB_PADS[k] + it.sw + 2 end
    p = TAB_PADS[k]
    if total - 2 <= w then break end
  end
  local cx, cy = x, y
  for _, it in ipairs(items) do
    local bw = pix(it.tw) + 2 * p + it.sw
    if cx > x and cx + bw > x + w then cx, cy = x, cy + h + 2 end
    X.ui.setCursor(vec(1, scrX(cx), scrY(cy)))
    if X.ui.invisibleButton(it.button, bsize(bw, h)) then app.ui.tab, app.ui.langMenu = it.id, nil end
    local active = app.ui.tab == it.id
    if active then
      slanted(cx, cy, cx + bw, cy + h, Skin.TAB_SLANT + 1, X.c.blue)
    elseif hovered() then
      slanted(cx, cy, cx + bw, cy + h, Skin.TAB_SLANT + 1, X.c.raised)
    end
    text('button', fs, it.visible, cx + p, cy + (h - it.th) / 2, active and X.c.dark or X.c.tabIdle)
    if it.sup then
      local sx = cx + p + pix(it.tw) + 4
      rect(sx, cy + 8, sx + it.sw - 4, cy + 8 + 13, active and X.c.dark or X.c.select)
      text('mono', 9, it.sup, sx + 2, cy + 9, active and X.c.blue or X.c.blueSoft)
    end
    cx = cx + bw + 2
  end
  return cy + h - y
end

-- interrupteur « SetupLab actif » (34 × 18) ; text : ACTIF / VEILLE à côté
local function switch(x, y, on, withText)
  local c = X.c
  local w = 34
  local label = L.t(on and 'ACTIF' or 'VEILLE')
  local tw = withText and (measure('section', 12, label) + 7) or 0
  X.ui.setCursor(vec(1, scrX(x), scrY(y)))
  local clicked = X.ui.invisibleButton('###SetupLab actif', bsize(w + tw, 18))
  X.ui.drawRectFilled(vec(1, scrX(x), scrY(y)), vec(2, scrX(x + w), scrY(y + 18)), on and c.blue or c.switchOff, 9 * X.s)
  dot(on and (x + 25) or (x + 9), y + 9, 6, on and c.knobOn or c.grey)
  if withText then text('section', 12, label, x + w + 7, y + 2, on and c.light or c.grey) end
  return clicked
end

local function header(tabs, W, narrow)
  local app, c = X.app, X.c
  local d = app.discovery
  local x0 = narrow and 12 or 16
  local logo = narrow and 34 or 42
  local rowH = narrow and 40 or 48
  -- logo, SETUP/LAB, version
  Util.call(X.ui.drawImage, 'logo.png', vec(1, scrX(x0 - 4), scrY((rowH - logo) / 2)), vec(2, scrX(x0 - 4 + logo),
    scrY((rowH - logo) / 2 + logo)))
  local wordSize = narrow and 20 or 24
  local x = x0 - 4 + logo + (narrow and 4 or 10)
  local wSetup = measure('display', wordSize, 'SETUP')
  local _, wh = measure('display', wordSize, 'SETUPLAB')
  text('display', wordSize, 'SETUP', x, (rowH - wh) / 2, c.light)
  text('display', wordSize, 'LAB', x + wSetup, (rowH - wh) / 2, c.blue)
  X.ui.setCursor(vec(1, scrX(x), scrY((rowH - wh) / 2)))
  X.ui.invisibleButton('###brand', bsize(wSetup + measure('display', wordSize, 'LAB'), wh))
  if hovered() then
    local car, track = d and d.car, d and d.trackFiles
    X.U.tip(X.host, Config.appName .. ' ' .. Config.version
      .. (car and ('\n' .. L.t('Voiture : ') .. tostring(car.name or '') .. ' (' .. tostring(car.id) .. ')') or '')
      .. (track and ('\n' .. L.t('Circuit : ') .. tostring(track.name or '') .. ' (' .. tostring(track.fullId) .. ')') or '')
      .. '\n' .. sessionText(app))
  end
  x = x + wSetup + measure('display', wordSize, 'LAB') + 8
  local ver = versionShort()
  local vw, vh = measure('mono', 10, ver)
  local vy = (rowH - vh) / 2 - 1
  X.ui.drawRectFilled(vec(1, scrX(x), scrY(vy - 2)), vec(2, scrX(x + vw + 9), scrY(vy + vh + 2)), c.outline, 0)
  X.ui.drawRectFilled(vec(1, scrX(x + 1), scrY(vy - 1)), vec(2, scrX(x + vw + 8), scrY(vy + vh + 1)), c.bg, 0)
  text('mono', 10, ver, x + 4, vy, c.grey)
  x = x + vw + 9 + 12
  -- à droite : état, langue, interrupteur
  local right = W - (narrow and 12 or 14)
  local swText = not narrow
  local tw = swText and (measure('section', 12, L.t(app.auto and 'ACTIF' or 'VEILLE')) + 7) or 0
  local sx = right - (34 + tw)
  if switch(sx, (rowH - 18) / 2, app.auto == true, swText) then X.intents.autoToggle = true end
  tip('Actif : SetupLab affine tout seul le setup de la séance (tour rapide en essai, journée circuit, hotlap et '
    .. 'qualification ; course en course) et annonce chaque proposition ; à vous de l\'essayer, de trier ses réglages et de la '
    .. 'valider. En veille : rien n\'est calculé ni enregistré tout seul. Pour ce lancement d\'AC : jamais actif tout seul au '
    .. 'démarrage.')
  -- badge de langue : un clic ouvre la liste des langues (décision de Vincent du 23/12/2026), un autre la ferme
  local langText = (L.NAMES[app.settings.language] and app.settings.language or 'en'):upper()
  local lw = measure('section', 12, langText) + 14
  local lx = sx - 8 - lw
  X.ui.setCursor(vec(1, scrX(lx), scrY((rowH - 24) / 2)))
  if X.ui.invisibleButton('###lang_toggle', bsize(lw, 24)) then
    app.ui.langMenu = not app.ui.langMenu or nil
  end
  local hot = hovered() or app.ui.langMenu == true
  X.ui.drawRectFilled(vec(1, scrX(lx), scrY((rowH - 24) / 2)), vec(2, scrX(lx + lw), scrY((rowH + 24) / 2)),
    hot and c.blue or c.langLine, 0)
  X.ui.drawRectFilled(vec(1, scrX(lx + 1), scrY((rowH - 24) / 2 + 1)), vec(2, scrX(lx + lw - 1), scrY((rowH + 24) / 2 - 1)),
    c.langBg, 0)
  local _, lh = measure('section', 12, langText)
  text('section', 12, langText, lx + 7, (rowH - lh) / 2, c.light)
  tip('Langue : English, Français, Español, Italiano, Deutsch.')
  -- état : au stand, en piste (enregistrement), en veille
  local grid = app.raceGrid and app.raceGrid()
  local atPit = (app.carAtPit and app.carAtPit()) or grid
  local idle = app.auto ~= true or app.inert ~= nil
  local state = idle and 'EN VEILLE' or (grid and 'SUR LA GRILLE' or (atPit and 'AU STAND' or 'EN PISTE · REC'))
  if narrow then state = idle and 'VEILLE' or (grid and 'GRILLE' or (atPit and 'STAND' or 'PISTE')) end
  -- en veille (SetupLab inactif, ou en pause : replay, en ligne) : pastille et point de la même couleur (1.5.11)
  local fg = idle and c.tabIdle or (atPit and c.go or c.rec)
  local bg = idle and c.pillIdle or (atPit and c.pillGo or c.pillRec)
  local ps = L.t(state)
  local pw, ph = measure('section', narrow and 11 or 12, ps)
  local px = lx - 8 - (pw + 26)
  rect(px, (rowH - 24) / 2, px + pw + 26, (rowH + 24) / 2, bg)
  dot(px + 12, rowH / 2, 3.5, fg)
  text('section', narrow and 11 or 12, ps, px + 20, (rowH - ph) / 2, fg)
  -- voiture / circuit et séance (entre la version et l'état)
  local carName = d and d.car and tostring(d.car.name) or nil
  local trackName = d and d.trackFiles and tostring(d.trackFiles.name) or nil
  local y2 = rowH
  if not narrow then
    local room = px - 12 - x
    if room > 60 and (carName or trackName) then
      rect(x - 6, 10, x - 5, rowH - 10, c.line)
      local title = (carName or '') .. ((carName and trackName) and '  /  ' or '') .. (trackName or '')
      text('section', 14, fitted('section', 14, title, room), x + 4, 8, c.light)
      text('text', 12, fitted('text', 12, sessionText(app), room), x + 4, 27, c.grey)
    end
  else
    local title = (carName or '') .. ((carName and trackName) and ' / ' or '') .. (trackName or '')
    local s = title ~= '' and (title .. ' · ' .. sessionText(app)) or sessionText(app)
    text('text', 11, fitted('text', 11, s, W - 2 * x0), x0, y2, c.grey)
    y2 = y2 + 18
  end
  -- onglets et filet cyan
  local sups = {}
  local r = app.refine
  if r and r.kind == 'quali' and (r.version or 0) > (r.base or 0) then sups['Tour rapide'] = 'v' .. r.version end
  if r and r.kind == 'race' and (r.version or 0) > (r.base or 0) then sups['Course'] = 'v' .. r.version end
  local mem = 0
  for _ in pairs(app.memory or {}) do mem = mem + 1 end
  if mem > 0 then sups['Mémoire'] = tostring(mem) end
  local th = tabsRow(tabs, narrow and 8 or 12, y2, W - (narrow and 16 or 24), narrow, sups)
  rect(0, y2 + th, W, y2 + th + 2, c.blue)
  return y2 + th + 2
end

-- ---------------------------------------------------------------------------
-- Ligne d'état et message
-- ---------------------------------------------------------------------------

local STATE_WORDS = { running = 'en cours', done = 'terminé', failed = 'en échec', cancelled = 'annulé' }
local function statusRow(x, y, w)
  local app, c = X.app, X.c
  local d = app.discovery
  local cx = x
  local disc = app.discoveryState
  if disc ~= 'done' then
    cx = cx + chip(cx, y, disc == 'failed' and c.danger or c.warn, 'Découverte',
      disc == 'running' and 'en cours' or (disc == 'failed' and 'en échec' or 'en attente')) + 16
  end
  local source = d and ((d.carBase and d.carBaseMissing and #d.carBaseMissing == 0) and 'fichiers voiture'
    or (app.measureOnly and 'mesure seule' or 'incomplètes')) or '—'
  cx = cx + chip(cx, y, source == 'fichiers voiture' and c.go or c.warn, 'Données', source) + 16
  local model = X.U.modelState(app)
  local modelShort = model == 'non calibré (calibration disponible)' and 'calibration disponible' or model
  cx = cx + chip(cx, y, model == 'calibré' and c.go or c.warn, 'Modèle', modelShort) + 16
  for _, k in ipairs({ 'quali', 'race' }) do
    local q = app[k]
    local st = q and (STATE_WORDS[q.state] or q.state) or 'non lancé'
    local ink = (q and q.state == 'done') and c.go or ((q and q.state == 'running') and c.blue or c.dim)
    local cw = measure('mono', 11, up(L.t(k == 'quali' and 'Qualif' or 'Course'))) + measure('mono', 11, L.t(st)) + 18
    if cx + cw > x + w then break end
    cx = cx + chip(cx, y, ink, k == 'quali' and 'Qualif' or 'Course', st) + 16
  end
  local perf = app.perf and hold('perf', app.perf.avgMs, 15)
  if Util.isFinite(perf) then
    local s = Util.fmt(perf, 1) .. ' ms/frame'
    local pw = measure('mono', 11, s)
    if cx + pw < x + w then text('mono', 11, s, x + w - pw, y, c.grey) end
  end
  return 18
end

-- mise à jour en jeu : ligne verte avec « Mettre à jour » (mêmes identifiants que les contrôles ImGui)
local function updateRow(x, y, w)
  local u = X.app.updater
  if not u then return 0 end
  local c = X.c
  if u.state == 'available' and u.info then
    local s = L.f('Mise à jour disponible : %s (installée : %s)', tostring(u.info.version), tostring(Config.version))
    local beside = w >= 480
    local th = textBox('bold', 13, s, 0, 0, beside and (w - 170) or (w - 24), c.light, true)
    local h = beside and math.max(34, th + 18) or (th + 18 + 32)
    rect(x, y, x + w, y + h, c.okBg)
    rect(x, y, x + 3, y + h, c.go)
    textBox('bold', 13, s, x + 12, y + 9, beside and (w - 170) or (w - 24), c.light)
    local bx, by = beside and (x + w - 150) or (x + 12), beside and (y + 4) or (y + th + 14)
    if button('Mettre à jour###update_apply', bx, by, 146, 26, 'go', 13) then X.intents.updateApply = true end
    tip(Config.updateHelp)
    return h + 8
  elseif u.state == 'downloading' or u.state == 'extracting' then
    return messageBar(L.t('Mise à jour en cours : ' .. (u.state == 'downloading' and 'téléchargement' or 'installation') .. '…'),
      x, y, w, 'info') + 8
  elseif u.state == 'done' then
    return messageBar(L.t(u.restartHint or 'Mise à jour installée : CSP recharge SetupLab.'), x, y, w,
      u.restartHint and 'warn' or 'go') + 8
  elseif u.state == 'failed' then
    local h = messageBar(L.t('Mise à jour impossible : ' .. tostring(u.why) .. '.'), x, y, w, u.mixed and 'error' or 'warn')
    local by = y + h + 6
    local bx = x
    if u.info and not u.wrote then
      if button('Réessayer###update_apply', bx, by, 130, 26, 'go', 13) then X.intents.updateApply = true end
      bx = bx + 138
    end
    if u.info then
      if button('Copier le lien###update_link', bx, by, 150, 26, nil, 13) then X.intents.updateCopyLink = true end
      tip(L.t('Installez-la à la main depuis ') .. tostring(u.info.page))
    end
    return h + (u.info and 40 or 8)
  end
  return 0
end

-- ---------------------------------------------------------------------------
-- Données de la page de calcul (qualification ou course)
-- ---------------------------------------------------------------------------

-- version de l'affinage dont parle la carte d'étape
local function focusVersion(model, r)
  if model == nil or r == nil then return nil end
  if r.choice then
    for _, e in ipairs(r.history) do if e.version == r.choice then return e end end
  end
  return model.trial or model.pending or model.keptInCar or model.validated
end

local function bucketOf(app) return app.wet and app.wet.state or 'sec' end

-- vos temps avec le setup en cours (meilleur, ou moyenne en course)
-- setup dans la voiture (audit du 14/11/2026 : retouché dans le menu d'AC hors course, sans nouvelle découverte, la
-- tuile montrait les temps du setup d'avant)
local function familyNow(app)
  local d = app.discovery
  return (app.inCarFamily and app.inCarFamily()) or (d and d.family)
end

local function mineNow(app, kind)
  return X.U.realTime(X.U.realLaps(app, familyNow(app), bucketOf(app)), kind)
end

-- « 31.0 psi › 29.0 psi » → « 31.0 › 29.0 psi » (même unité des deux côtés)
local function fromTo(a, b)
  if a == nil or a == '' then return tostring(b) end
  local ua = tostring(a):match('^[%-%d%.,]+%s*(.*)$')
  local ub = tostring(b):match('^[%-%d%.,]+%s*(.*)$')
  if ua and ub and ua ~= '' and ua == ub then
    return tostring(a):sub(1, #tostring(a) - #ua):gsub('%s+$', '') .. ' › ' .. tostring(b)
  end
  return tostring(a) .. ' › ' .. tostring(b)
end

-- lignes « réglage, actuel › proposé, delta » d'une version (ses groupes d'effets) ou d'un résultat (ses changements), en
-- cache par version ou résultat et par langue (row.item.keep : état gardé / refusé en direct)
local rowsCache = setmetatable({}, { __mode = 'k' })
local function changeRows(e, r)
  local owner = (e and e.groups) or (r and r.changes)
  if owner == nil then return {} end
  local cached = rowsCache[owner]
  local verified = e and e.status == 'validée' or false
  if cached and cached.lang == L.lang and cached.verified == verified then return cached end
  local rows = { lang = L.lang, verified = verified }
  rowsCache[owner] = rows
  if e and e.groups then
    for _, g in ipairs(e.groups) do
      for i, item in ipairs(g.items) do
        local c = item.change
        local row = { group = i == 1 and L.t(g.label) or '', item = item, key = item.key }
        if c then
          row.name = L.t(c.var.label)
          row.from, row.to = X.U.physicalText(c.var.kind, c.from), X.U.physicalText(c.var.kind, c.to)
          row.gain = c.contribution
          row.pending = c.atBound
          row.required = c.required
        elseif item.compound then
          row.name = L.t('Composé de pneus')
          row.from, row.to = '', tostring(e.compound and e.compound.name)
        else
          row.name = L.t(item.label or item.aid or '')
          row.from, row.to = tostring(item.from), tostring(item.to)
        end
        if not verified or item.keep then rows[#rows + 1] = row end
      end
    end
  elseif r and r.changes then
    for _, c in ipairs(r.changes) do
      rows[#rows + 1] = { group = '', name = L.t(c.var and c.var.label or c.label or ''),
        from = c.var and X.U.physicalText(c.var.kind, c.from) or tostring(c.from),
        to = c.var and X.U.physicalText(c.var.kind, c.to) or tostring(c.to), gain = c.contribution or 0, pending = c.atBound,
        required = c.required }
    end
  end
  return rows
end

-- réglages optimisés, à venir, conservés (couverture du setup)
local function coverage(app)
  local d = app.discovery
  local space = d and d.space
  return space and SetupSpace.summary(space) or nil
end

-- équilibre par vitesse de virage (virages lents, moyens, rapides : seuils du profil du circuit)
local function balanceBands(corners)
  if corners == nil or #corners == 0 then return nil end
  local out = { { sum = 0, n = 0 }, { sum = 0, n = 0 }, { sum = 0, n = 0 } }
  for _, c in ipairs(corners) do
    local kmh = (c.v or 0) * 3.6
    local band = kmh < K.slowCornerKmh and 1 or (kmh > K.fastCornerKmh and 3 or 2)
    out[band].sum, out[band].n = out[band].sum + c.balance, out[band].n + 1
  end
  for _, b in ipairs(out) do b.value = b.n > 0 and b.sum / b.n or nil end
  return out
end

-- ---------------------------------------------------------------------------
-- Carte d'étape
-- ---------------------------------------------------------------------------

-- actions de la carte : principale (étape) puis secondaires (version) ; chacune { label, intent, style, tip, icon }
local function cardActions(model, vm, kind)
  local app = X.app
  local main, more = nil, {}
  local first = model.actions[1]
  if first then
    main = first
    for i = 2, #model.actions do more[#more + 1] = model.actions[i] end
  elseif app.saved and app.saved[kind] and not X.U.raceRun(app) then
    main = { label = X.U.loadLabel(app, kind), intent = { load = kind }, style = 'go', tip = X.U.LOAD_TIP, load = true }
    X.loadShown[kind] = true
  end
  if vm and vm.actions then
    local verdict = main and main.intent and main.intent.refineJudge and main.intent.refineJudge.verdict
    local a = vm.actions
    if a.try and verdict ~= 'essayer' and main == nil then main = a.try end
    if a.validate and verdict ~= 'valider' then
      local short = a.validate.short or (a.validate.label:find('sans essai', 1, true) and 'Valider sans essai' or nil)
      -- libellé court (« Valider sans essai ») : le nombre de réglages gardés le suit ; le libellé complet le porte déjà
      more[#more + 1] = { label = a.validate.label, intent = a.validate.intent, tip = a.validate.tip, short = short,
        partial = (short and vm.kept < vm.total) and (vm.kept .. '/' .. vm.total) or nil }
    end
    if not (model.refine and model.refine.choice) then
      if a.restart then more[#more + 1] = { label = a.restart.label, intent = a.restart.intent, tip = a.restart.tip,
        icon = 'Restart', short = '×' } end
      if a.lock then more[#more + 1] = { label = a.lock.label, intent = a.lock.intent, tip = a.lock.tip, icon = 'Padlock',
        short = 'F' } end
    end
  end
  return main, more
end

-- conditions du chargement (au stand, arrêtée, menu ouvert) et suivi du dernier chargement
local function loadState(kind)
  local app = X.app
  local r = app.loadReady
  local parts = nil
  if r then
    -- sur la grille avant le départ d'une course (09/11/2026) : chargement permis comme au stand
    parts = { { L.t(r.grid and 'sur la grille' or 'au stand'), r.pit }, { L.t('arrêtée'), r.stopped },
      { L.t('menu ouvert'), r.menu } }
  end
  local follow, color = nil, nil
  local check, test = app.loadCheck, app.loadTest
  if check and check.kind == kind then
    follow, color = L.t(app.Loader.waiting(check)), X.c.grey
  elseif app.loadNote and app.loadNote.kind == kind then
    follow, color = L.t(app.loadNote.text), X.c.danger
  elseif test and test.kind == kind and not test.ok then
    follow, color = L.t('Dernier chargement : ') .. L.t(tostring(test.reason)), X.c.warn
  end
  return parts, follow, color
end

local PICK = {
  start_reference = { tag = 'Recommandé', title = 'Reprendre ma référence' },
  start_mine = { tag = 'Dans la voiture', title = 'Mon setup actuel' },
  start_default = { tag = 'Origine', title = 'Setup par défaut' },
}
-- étape 1 avec des départs à choisir : les cartes de choix portent les boutons
local function hasPicks(model)
  if model.step ~= 1 then return false end
  for _, a in ipairs(model.actions) do
    if PICK[select(2, Skin.split(a.label))] then return true end
  end
  return false
end

local VERBS = { essayer = 'Essayer', valider = 'Valider', ['écarter'] = 'Recommencer' }

-- conditions en pastilles : vert si remplie, ambre sinon ; à la ligne au-delà de maxW ; renvoie la largeur et la hauteur
local function conditions(parts, x, y, maxW)
  local cx, cy, widest = x, y, 0
  for _, part in ipairs(parts) do
    local tw = measure('text', 11, part[1])
    if maxW and cx > x and cx + 10 + tw > x + maxW then
      cx, cy = x, cy + 15
    end
    dot(cx + 3, cy + 7, 3, part[2] and X.c.go or X.c.warn)
    text('text', 11, part[1], cx + 10, cy, part[2] and X.c.go or X.c.warn)
    cx = cx + 10 + tw + 10
    widest = math.max(widest, cx - x)
  end
  return widest, cy - y + 13
end

-- carte d'étape (planches QUALIF) ; dry : hauteur seule ; renvoie la hauteur
local function stepCard(model, kind, x, y, w, wide, dry)
  local app, c = X.app, X.c
  local r = model.refine
  local e = focusVersion(model, r)
  local vm = (e and r) and X.U.versionModel(app, r, e, kind, '') or nil
  local picks = hasPicks(model)
  local main, more = nil, {}
  if not picks then main, more = cardActions(model, vm, kind) end
  local rightW = wide and 250 or 0
  local pad = 16
  local lw = w - 2 * pad - (wide and (rightW + 20) or 0)
  -- colonne gauche
  local title = L.t(model.title)
  local stepLabel = model.step and L.f('Étape %s / 4', model.step) or (model.done and L.t('Validée · 4 / 4') or nil)
  if stepLabel and kind == 'race' then stepLabel = stepLabel .. ' · ' .. L.t('Course') end
  local cy = y + 14
  local function at(dy) cy = cy + dy end
  local titleText = title:gsub('^[^·]+· ', '')
  if stepLabel == nil then titleText = title end
  if picks then titleText = L.t('D\'où part-on ?') end
  local intro = picks and (L.t(model.text) .. ' ' .. L.t('Le choix active SetupLab. Rien n\'est écrit sans votre clic.')) or nil
  local tsize = wide and 34 or 30
  local _, th = measure('display', tsize, up(titleText), lw)
  local textH = picks and 0 or textBox('text', 13, L.t(model.text), x + pad, 0, lw, c.soft, true)
  local parts, follow, followColor = loadState(kind)
  local h = 14 + (stepLabel and 15 or 0) + th + 8 + ((model.step or model.done) and 22 + 8 or 0) + textH + 10
  local btnH = 40
  local mainW = main and math.min(lw, math.max(190, measure('button', 16, up(L.t((Skin.split(main.label))))) + 70)) or 0
  -- secondaires : à côté du principal (large) s'ils tiennent, sinon sur une seconde rangée
  local function visOf(a)
    return up(L.t(a.short or (Skin.split(a.label)))) .. (a.partial and (' · ' .. a.partial) or '')
  end
  local moreW, icons = 0, 0
  for _, a in ipairs(more) do
    if a.icon then icons = icons + 1 end
    moreW = moreW + (a.icon and 40 or math.min(lw, measure('button', 14, visOf(a)) + 36)) + 6
  end
  local textBtns = #more - icons
  local secondRow = #more > 0 and main ~= nil and (not wide or mainW + 6 + moreW - 6 > lw)
  if main then h = h + btnH end
  if secondRow then
    h = h + 6 + 36
  elseif #more > 0 and not main then
    h = h + (wide and btnH or 42)
  end
  if main and main.intent and (main.intent.refineJudge or main.load) and parts then h = h + (wide and 18 or 33) end
  if follow then h = h + textBox('text', 11, follow, 0, 0, lw, nil, true) + 6 end
  if model.start then h = h + 18 end
  local rightH = wide and 14 + 15 + 46 + 12 + 15 + 28 + 14 + 18 or 0
  if picks then
    rightH = wide and (textBox('text', 13, intro, 0, 0, rightW, c.soft, true) + 28) or 0
    if not wide then h = h + textBox('text', 13, intro, 0, 0, lw, c.soft, true) + 8 end
  elseif not wide then
    h = h + 62
  end
  h = math.max(h + 12, rightH + 14)
  if dry then return h end
  panel(x, y, x + w, y + h)
  if stepLabel then
    lab(stepLabel, x + pad, cy, c.blueSoft)
    at(15)
  end
  if model.start then
    -- départ choisi et « changer » : sur la ligne de l'étape (à droite), sinon sur sa propre ligne
    local s = L.t('Départ') .. ' · ' .. L.t(tostring(X.U.START_NAMES[model.start.mode] or model.start.mode))
    local sw = measure('label', 11, up(s))
    local lx = stepLabel and (x + pad + lw - sw - measure('label', 11, up(L.t('changer'))) - 8) or (x + pad)
    local ly = stepLabel and (cy - 15) or cy
    lab(s, lx, ly)
    X.ui.setCursor(vec(1, scrX(lx + sw + 8), scrY(ly - 1)))
    if X.ui.invisibleButton('###start_change', bsize(measure('label', 11, up(L.t('changer'))), 14)) then
      X.intents.startReset = kind
    end
    lab('changer', lx + sw + 8, ly, hovered() and c.blue or c.light)
    tip('Repartir d\'un autre setup : votre setup actuel, celui par défaut de la voiture, ou votre référence.')
    if not stepLabel then at(18) end
  end
  textBox('display', tsize, up(titleText), x + pad, cy, lw, X.c[STATUS_TOKEN[model.color] or ''] or c.light)
  at(th + 8)
  if model.step or model.done then
    at(stepBar(x + pad, cy, lw, model.step, model.done, true) + 8)
  end
  if not picks then at(textBox('text', 13, L.t(model.text), x + pad, cy, lw, c.soft) + 10) end
  -- boutons : principal, puis secondaires (icônes Recommencer et Figer)
  local bx = x + pad
  if main then
    local style = main.style == 'go' and 'go' or (main.load and 'go' or 'primary')
    local mw = wide and mainW or lw
    if button(main.label, bx, cy, mw, btnH, style, 16, 'left') then
      apply(main.intent)
      if main.tab then app.ui.tab = main.tab end
    end
    tip(main.tip)
    bx = bx + mw + 6
  end
  local rowY, rowH = cy, (wide and not main) and btnH or (main and btnH or 36)
  if secondRow then
    rowY, rowH, bx = cy + btnH + 6, 36, x + pad
  end
  -- étroit, ou seconde rangée : les boutons texte se partagent ce que laissent les icônes
  local share = (lw - icons * 46 - math.max(0, textBtns - 1) * 6) / math.max(1, textBtns)
  for _, a in ipairs(more) do
    if a.icon then
      if iconButton(a.label, a.icon, a.short, bx, rowY, 40, rowH) then apply(a.intent) end
      tip2((Skin.split(a.label)), a.tip)
      bx = bx + 46
    else
      local vis = visOf(a)
      local natural = measure('button', 14, vis) + 36
      local bw
      if not wide then
        bw = math.max(60, share)
      else
        bw = math.max(60, math.min(natural, x + pad + lw - bx - icons * 46))
      end
      if button(a.label, bx, rowY, bw, rowH, a.style, 14, nil, vis) then
        apply(a.intent)
        if a.tab then app.ui.tab = a.tab end
      end
      tip(a.tip)
      bx = bx + bw + 6
    end
  end
  if secondRow then
    cy = rowY + 36
  elseif main or #more > 0 then
    cy = cy + rowH
  end
  if main and main.intent and (main.intent.refineJudge or main.load) and parts then
    cy = cy + 5
    local verb = main.load and 'Charger' or (VERBS[main.intent.refineJudge.verdict] or 'Charger')
    local lx = x + pad + textWidth('text', 11, L.t(verb) .. L.t(' : '), x + pad, cy, c.grey) + 4
    local _, ch = conditions(parts, lx, cy, x + pad + lw - lx)
    cy = cy + ch
  end
  if follow then at(textBox('text', 11, follow, x + pad, cy + 3, lw, followColor or c.grey) + 6) end
  if picks then
    -- explication à droite (large) ou dessous (étroit)
    if wide then
      local rx = x + w - pad - rightW
      rect(rx - 18, y + 14, rx - 17, y + h - 14, c.line)
      textBox('text', 13, intro, rx, y + 14, rightW, c.soft)
    else
      textBox('text', 13, intro, x + pad, cy, lw, c.soft)
    end
    return h
  end
  -- colonne droite : vos temps, objectif, delta, modèle
  local mine = mineNow(app, kind)
  local gain = e and not e.expired and not e.selectionNote and e.gain or nil
  local real = vm and vm.realGain or nil
  local rx = wide and (x + w - pad - rightW) or (x + pad)
  local ry = wide and (y + 14) or (y + h - 62)
  if wide then
    rect(rx - 18, y + 14, rx - 17, y + h - 14, c.line)
    local bestLabel = (vm and vm.tMine) and L.f('Votre meilleur · %s', vm.v) or L.t('Votre meilleur · setup actuel')
    if kind == 'race' then
      bestLabel = (vm and vm.tMine) and L.f('Votre tour moyen · %s', vm.v) or L.t('Votre tour moyen · setup actuel')
    end
    lab(bestLabel, rx, ry)
    local best = (vm and vm.tMine) or mine
    text('display', 42, best and X.U.lapTime(best) or '—', rx, ry + 16, (best and kind ~= 'race') and c.best or c.light)
    -- meilleur tour d'AC affiché (09/11/2026) ; le meilleur tour propre de l'analyse à côté quand il diffère
    local stats = (vm and vm.tMine) and vm.mine or X.U.realLaps(app, familyNow(app), bucketOf(app))
    local apart = X.U.cleanBestApart(stats, kind)
    if apart ~= nil then
      local s = apart and L.f('propre %s', X.U.lapTime(apart)) or L.t('aucun tour propre')
      text('text', 11, s, rx + rightW - measure('text', 11, s), ry + 2, c.grey)
    end
    local half = (rightW - 10) / 2
    if real then
      chrono('Gain réel', X.U.gainText(real), rx, ry + 72, 24, gainColor(real))
      chrono('Prévu', gain and X.U.gainText(gain) or '—', rx + half + 10, ry + 72, 24, c.grey)
    else
      chrono('Objectif', (mine and gain) and X.U.lapTime(mine - gain) or '—', rx, ry + 72, 24, c.best)
      chrono(kind == 'race' and 'Delta / tour' or 'Delta prévu', gain and X.U.gainText(gain) or '—', rx + half + 10, ry + 72, 24,
        (gain and gain >= K.lapTimeEps) and c.go or c.grey)
    end
    local raceLaps = kind == 'race' and e and e.raceLaps or nil
    if gain and Util.isFinite(raceLaps) and raceLaps > 0 then
      text('text', 11, L.f('soit %s sur %s tours', X.U.gainText(gain * raceLaps), raceLaps), rx, ry + 116, c.grey)
    end
    local model2 = X.U.modelState(app)
    local my = y + h - 14 - 18
    lab('Modèle', rx, my)
    local ms = up(L.t(model2 == 'non calibré (calibration disponible)' and 'calibration prête' or model2))
    local msw = measure('section', 12, ms)
    text('section', 12, ms, rx + rightW - msw, my, model2 == 'calibré' and c.go or c.warn)
    local seg = (rightW - 18) / 10
    local filled = model2 == 'calibré' and 10 or (model2 == 'non calibré' and 2 or 6)
    for i = 1, 10 do
      rect(rx + (i - 1) * (seg + 2), my + 15, rx + (i - 1) * (seg + 2) + seg, my + 19, i <= filled and (model2 == 'calibré' and c.go
        or c.warn) or c.segmentOff)
    end
  else
    rect(x + pad, ry - 6, x + w - pad, ry - 5, c.line)
    local third = (w - 2 * pad - 12) / 3
    local best = (vm and vm.tMine) or mine
    chrono(kind == 'race' and 'Moyenne' or 'Meilleur', best and X.U.lapTime(best) or '—', rx, ry, 20,
      (best and kind ~= 'race') and c.best or c.light)
    if real then
      chrono('Gain réel', X.U.gainText(real), rx + third + 6, ry, 20, gainColor(real))
      chrono('Prévu', gain and X.U.gainText(gain) or '—', rx + 2 * (third + 6), ry, 20, c.grey)
    else
      chrono('Objectif', (mine and gain) and X.U.lapTime(mine - gain) or '—', rx + third + 6, ry, 20, c.best)
      chrono('Delta', gain and X.U.gainText(gain) or '—', rx + 2 * (third + 6), ry, 20, (gain and gain >= K.lapTimeEps) and c.go or c.grey)
    end
  end
  return h
end

-- ---------------------------------------------------------------------------
-- Panneaux de la page de calcul
-- ---------------------------------------------------------------------------

-- setup enregistré, pas encore dans la voiture : « Charger » (même identifiant et même intention que l'ImGui), quand la
-- carte d'étape ne le porte pas déjà
local function loadBar(kind, x, y, w, dry)
  local app, c = X.app, X.c
  local saved = app.saved and app.saved[kind]
  if saved == nil or X.loadShown[kind] then return 0 end
  -- course en cours (05/11/2026) : rien ne se charge avant l'arrivée (la carte d'étape dit le fichier enregistré)
  if X.U.raceRun(app) then return 0 end
  -- déjà dans la voiture (chargé et vérifié) : rien à proposer ici
  local loaded = app.loaded and app.loaded[kind]
  if loaded and loaded.name == saved.name then return 0 end
  local label = X.U.loadLabel(app, kind)
  local vis = up(L.t((Skin.split(label))))
  local bw = math.min(w - 24, measure('button', 14, vis) + 44)
  local parts, follow, followColor = loadState(kind)
  local beside = w - 24 - bw >= 220
  local followH = follow and (textBox('text', 11, follow, 0, 0, w - 24, nil, true) + 3) or 0
  local h = 12 + 15 + 18 + (beside and 0 or 40) + (parts and 18 or 0) + followH + 10
  if dry then return h end
  rect(x, y, x + w, y + h, c.okBg)
  rect(x, y, x + 3, y + h, c.go)
  local px = x + 12
  lab('Enregistré · pas encore dans la voiture', px, y + 12, c.go)
  local fw = beside and (w - 24 - bw - 12) or (w - 24)
  text('mono', 11, fitted('mono', 11, tostring(saved.name), fw), px, y + 30, c.soft)
  local by = beside and (y + 12) or (y + 50)
  local bx = beside and (x + w - 12 - bw) or px
  if button(label, bx, by, bw, 32, 'go', 14) then X.intents.load = kind end
  tip(X.U.LOAD_TIP)
  local cy = by + (beside and 40 or 40)
  if beside then cy = y + 50 end
  if parts then
    local lx = px + textWidth('text', 11, L.t('Charger') .. L.t(' : '), px, cy, c.grey) + 4
    local _, ch = conditions(parts, lx, cy, x + w - 12 - lx)
    cy = cy + ch + 5
  end
  if follow then textBox('text', 11, follow, px, cy, w - 24, followColor or c.grey) end
  return h
end

-- alertes du résultat (src/ui.lua M.resultNotes) : une ligne chacune ; la calibration est déjà dans l'état du modèle
local NOTE_SORT = { pending = 'warn', unavailable = 'error' }
local function resultNotes(kind, bucket, result, x, y, w, conditions)
  if result == nil then return 0 end
  local cy = y
  for _, n in ipairs(X.U.resultNotes(kind, bucket, result, conditions)) do
    if n.key ~= 'calibration' then cy = cy + messageBar(L.t(n.text), x, cy, w, NOTE_SORT[n.color] or 'info') + 6 end
  end
  return cy - y
end

-- vos retouches gardées : barre fine avec « Libérer »
local function pinsBar(kind, x, y, w)
  local list = X.U.pinsLabels(X.app, kind)
  if list == nil then return 0 end
  local names = {}
  for i, s in ipairs(list) do names[i] = L.t(s) end
  local labels = table.concat(names, ', ')
  local c = X.c
  rect(x, y, x + w, y + 26, c.bar)
  local s = L.t('Vos retouches : ') .. labels .. L.t(' — les calculs ne les changent plus')
  text('text', 12, fitted('text', 12, s, w - 120), x + 12, y + 6, c.soft)
  if button('Libérer###pins_clear_' .. kind, x + w - 96, y + 2, 92, 22, nil, 12) then X.intents.pinsClear = kind end
  tip('Réglages modifiés à la main depuis le dernier chargement par SetupLab : gardés à votre valeur. Les libérer : le '
    .. 'prochain calcul peut de nouveau tous les changer.')
  return 34
end

-- réglages proposés (ou changés) : groupe, réglage, actuel › proposé, delta ; Gardé / Refusé quand « Modifier… » est ouvert
local function changesPanel(kind, e, r, x, y, w, dry)
  local app, c = X.app, X.c
  local rows = changeRows(e, r)
  if #rows == 0 then return 0 end
  local editable = e and (e.status == nil or e.status == 'essai')
  app.ui.modify = app.ui.modify or {}
  local mkey = e and (kind .. '_' .. e.version) or nil
  local open = editable and app.ui.modify[mkey] == true
  local narrow = w < 360
  local pw0 = w - 28
  -- Les titres de groupe dépendent de la langue et de la police réellement chargée.
  local groupW0 = narrow and 0 or 66
  if not narrow then
    for _, row in ipairs(rows) do
      if row.group ~= '' then groupW0 = math.max(groupW0, math.ceil(measure('label', 10, up(row.group))) + 8) end
    end
    groupW0 = math.min(groupW0, pw0 * 0.3)
  end
  -- sélecteur « Gardé | Refusé » : 124 px, plus large si les mots le demandent (« Conservado | Rechazado », vu le 23/12/2026)
  local toggleW0 = open and math.max(124, math.ceil(math.max(measure('section', 11, up(L.t('Gardé'))),
    measure('section', 11, up(L.t('Refusé')))) + 8) * 2 + 8) or 0
  -- une ligne si nom, « à confirmer », valeur et delta tiennent ; sinon valeur et delta sous le nom
  local requiredLabel = up(L.t('requis'))
  local deltaW = math.max(58, measure('mono', 11, requiredLabel) + 6)
  local function twoLines(row)
    if narrow then return true end
    local tagW = row.pending and (measure('label', 10, up(L.t('à confirmer'))) + 6) or 0
    return groupW0 + measure('text', 12, row.name) + tagW + measure('mono', 11, fromTo(row.from, row.to)) + deltaW + toggleW0 + 24 > pw0
  end
  local function heightOf(row)
    if twoLines(row) then return open and 42 or 38 end
    return open and 27 or 23
  end
  local groups = 0
  local rowsH = 0
  for _, row in ipairs(rows) do
    if row.group ~= '' then groups = groups + 1 end
    rowsH = rowsH + heightOf(row)
  end
  local h = 11 + 18 + 6 + rowsH + (narrow and groups * 18 or 0) + 8 + 26
  if dry then return h end
  panel(x, y, x + w, y + h)
  local px, pw = x + 14, w - 28
  local title = e and (e.status == 'validée' and L.f('Gardé dans %s', 'v' .. e.version) or L.t('Réglages proposés'))
    or L.t('Réglages changés')
  local tw = textWidth('section', 14, up(title), px, y + 11, c.light)
  local n = tostring(#rows)
  local nw = measure('mono', 10, n)
  rect(px + tw + 8, y + 12, px + tw + 8 + nw + 10, y + 26, c.blue)
  text('mono', 10, n, px + tw + 13, y + 13, c.dark)
  if editable then
    local label = (open and 'Masquer le détail' or 'Modifier…') .. '###modify_' .. mkey
    local bw = measure('button', 12, up(L.t(open and 'Masquer le détail' or 'Modifier…'))) + 30
    if button(label, px + pw - bw, y + 8, bw, 22, open and 'outline' or nil, 12) then app.ui.modify[mkey] = not open end
    tip('Pour garder la version sauf un ou plusieurs réglages : les refuser un par un (un réglage refusé garde son ancienne '
      .. 'valeur, dans cette version et dans les calculs suivants).')
  else
    local s = up(L.t('Actuel › proposé · delta'))
    lab('Actuel › proposé · delta', px + pw - measure('label', 11, s), y + 14)
  end
  local cy = y + 11 + 18 + 6
  local groupW = groupW0
  local maxGain = 0.001
  for _, row in ipairs(rows) do maxGain = math.max(maxGain, math.abs(row.gain or 0)) end
  local toggleW = toggleW0
  for _, row in ipairs(rows) do
    row.keep = row.item == nil or row.item.keep == true
    local ink = row.keep and c.light or c.grey
    if row.group ~= '' then
      if narrow then
        lab(row.group, px, cy + 5, c.grey, 10)
        cy = cy + 18
      else
        lab(fitted('label', 10, up(row.group), groupW - 6), px, cy + 6, c.grey, 10)
      end
    end
    local valueS = fromTo(row.from, row.to)
    local vw = measure('mono', 11, valueS)
    local tag = row.pending and up(L.t('à confirmer')) or nil
    local tagW = tag and (measure('label', 10, tag) + 6) or 0
    local two = twoLines(row)
    local rowH = heightOf(row)
    local nameW = two and (pw - groupW - toggleW - 8 - tagW) or math.max(40, pw - groupW - vw - deltaW - toggleW - 18 - tagW)
    local vy = two and (cy + 19) or cy
    local nameS = fitted('text', 12, row.name, nameW)
    local nw = textWidth('text', 12, nameS, px + groupW, cy + 4, ink)
    if tag then text('label', 10, tag, px + groupW + nw + 6, cy + 7, c.warn) end
    local vx = two and (px + groupW) or (px + pw - deltaW - toggleW - vw - 8)
    -- réglage refusé : gris secondaire (audit I04 : le gris éteint n'avait qu'un contraste de 3:1 sur le panneau)
    text('mono', 11, valueS, vx, vy + 5, c.grey)
    -- barre de gain et valeur
    local gx = px + pw - deltaW - toggleW
    local gain = row.gain or 0
    -- signé comme partout (négatif : plus rapide), sans le zéro de tête (colonne étroite)
    local gs = X.U.compactGain(gain)
    -- sans ce réglage, le setup n'est plus valide (audit C04) : pas un temps
    local measured = row.gain and not (e and (e.selectionNote or e.preview or e.partial))
    if not measured then gs = '—' end
    if row.required then gs = requiredLabel end
    local gw = measure('mono', 11, gs)
    local barW = math.max(2, (deltaW - gw - 8) * math.abs(gain) / maxGain)
    local gc = (not row.keep) and c.dim or (row.pending and c.warn or gainColor(gain))
    if measured and not row.required and math.abs(gain) >= K.lapTimeEps then
      rect(gx, vy + 10, gx + barW, vy + 14, gc)
    end
    text('mono', 11, gs, gx + deltaW - gw, vy + 5, row.keep and gc or c.grey)
    if open and not row.required then
      -- sélecteur Gardé | Refusé
      local tx = px + pw - toggleW + 8
      local half = (toggleW - 8) / 2
      X.ui.setCursor(vec(1, scrX(tx), scrY(cy + 2)))
      local clicked = X.ui.invisibleButton('###effect_' .. kind .. '_' .. e.version .. '_' .. row.key, bsize(toggleW - 8, 22))
      local hot = hovered()
      rect(tx, cy + 2, tx + toggleW - 8, cy + 24, hot and c.rowHover or c.bg)
      if row.keep then rect(tx, cy + 2, tx + half, cy + 24, c.keepBg) else rect(tx + half, cy + 2, tx + 2 * half, cy + 24, c.badBg) end
      local ks, rs = up(L.t('Gardé')), up(L.t('Refusé'))
      text('section', 11, ks, tx + (half - measure('section', 11, ks)) / 2, cy + 7, row.keep and c.go or c.grey)
      text('section', 11, rs, tx + half + (half - measure('section', 11, rs)) / 2, cy + 7, row.keep and c.grey or c.badInk)
      if clicked then X.intents.effect = { version = e.version, key = row.key, keep = not row.keep } end
      tip(row.keep and 'Gardé : ce réglage sera dans la version validée. Un clic pour le refuser.'
        or 'Refusé : ce réglage garde son ancienne valeur, dans cette version et dans les calculs suivants. Un clic pour le garder.')
    end
    rect(px, cy + rowH - 1, px + pw, cy + rowH, c.rowLine)
    cy = cy + rowH
  end
  -- pied : couverture du setup, tout garder
  cy = cy + 8
  local cov = coverage(app)
  if cov then
    local fx = px
    fx = fx + textWidth('bold', 12, tostring(cov.optimized), fx, cy, c.go) + 4
    fx = fx + textWidth('text', 12, L.t('optimisés'), fx, cy, c.grey) + 12
    if cov.later > 0 then
      fx = fx + textWidth('bold', 12, tostring(cov.later), fx, cy, c.warn) + 4
      fx = fx + textWidth('text', 12, L.t('à venir'), fx, cy, c.grey) + 12
    end
    fx = fx + textWidth('bold', 12, tostring(cov.kept), fx, cy, c.light) + 4
    text('text', 12, L.t('conservés'), fx, cy, c.grey)
  end
  if open and e then
    local kept = 0
    for _, row in ipairs(rows) do if row.keep then kept = kept + 1 end end
    if kept < #rows and button('Tout garder###keep_all_' .. mkey, px + pw - 120, cy - 4, 120, 22, nil, 12) then
      X.intents.effect = { version = e.version, key = '*', keep = true }
    end
  end
  return h
end

-- équilibre : moyen actuel › proposé, et par vitesse de virage
local function balancePanel(r, x, y, w, dry)
  if r == nil or not Util.isFinite(r.balanceProposed) then return 0 end
  -- libellés des vitesses après le nombre mesuré (« 0.98 » les touchait à la taille 1,5)
  local nx = x + math.max(130, math.ceil(14 + measure('display', 17, Util.fmt(r.balanceCurrent, 2)) + 18
    + measure('display', 30, Util.fmt(r.balanceProposed, 2)) + 8))
  local gx = nx + 52
  local gw = math.max(40, x + w - 14 - 36 - gx)
  -- libellés de la jauge : sur deux lignes quand ils ne tiennent pas côte à côte (allemand dans une fenêtre étroite,
  -- 23/12/2026), le cadre grandit d'autant
  local left, right = '‹ ' .. L.t('sous-vireur'), L.t('survireur') .. ' ›'
  local stacked = measure('text', 10, left) + measure('text', 10, right) + 8 > gw
  local h = stacked and 104 or 92
  if dry then return h end
  local c = X.c
  panel(x, y, x + w, y + h)
  lab('Équilibre', x + 14, y + 10)
  local a = textWidth('display', 17, Util.fmt(r.balanceCurrent, 2), x + 14, y + 30, c.grey)
  text('section', 14, '›', x + 14 + a + 5, y + 32, c.blue)
  text('display', 30, Util.fmt(r.balanceProposed, 2), x + 14 + a + 18, y + 22, c.light)
  text('text', 11, L.t('1 = neutre'), x + 14, y + h - 22, c.grey)
  local bands = balanceBands(r.cornersProposed)
  local cur = balanceBands(r.cornersCurrent)
  if bands == nil then return h end
  local names = { 'Lents', 'Moyens', 'Rapides' }
  for i = 1, 3 do
    local by = y + 12 + (i - 1) * 18
    lab(names[i], nx, by, c.grey, 10)
    rect(gx, by + 1, gx + gw, by + 11, c.trackBg)
    local mid = gx + gw / 2
    rect(mid, by - 1, mid + 1, by + 13, c.dim)
    local function bar(value, top, bottom, color)
      if value == nil then return end
      local span = math.max(-0.5, math.min(0.5, (value - 1) * 4)) * gw
      if span < 0 then rect(mid + span, by + top, mid, by + bottom, color) else rect(mid, by + top, mid + span, by + bottom, color) end
    end
    bar(cur and cur[i].value, 1, 11, c.band)
    bar(bands[i].value, 3, 9, c.go)
    if bands[i].value then
      local s = Util.fmt(bands[i].value, 2)
      text('mono', 11, s, x + w - 14 - measure('mono', 11, s), by, c.light)
    end
  end
  local ly = y + 12 + 3 * 18
  text('text', 10, left, gx, ly, c.grey)
  text('text', 10, right, gx + gw - measure('text', 10, right), stacked and (ly + 13) or ly, c.grey)
  return h
end

-- Composé, à droite du titre d'un panneau de largeur w. Pneus de qualification : le plus tendre de la gamme (règle de Vincent
-- du 09/11/2026) ; le nom seul si la mention recouvrirait le titre (vu en jeu le 27/12/2026), abrégé s'il est encore trop long.
local function compoundTitle(compound, title, w)
  local name = up(tostring(compound.name))
  local room = w - 28 - measure('label', 11, up(L.t(title))) - 10
  if compound.rule == 'quali' then
    local s = up(L.t('qualif · le plus tendre') .. ' · ') .. name
    if measure('section', 12, s) <= room then return s end
  end
  return fitted('section', 12, name, room)
end

-- pneus à chaud (par essieu) : pression actuelle › proposée, température, fenêtre
local function tyresPanel(r, x, y, w, dry)
  local t = r and r.tyres
  if t == nil or t.F == nil or t.R == nil then return 0 end
  local h = 78
  if dry then return h end
  local c = X.c
  panel(x, y, x + w, y + h)
  lab('Pneus à chaud · psi', x + 14, y + 10)
  local name = r.compound and r.compound.name
  if name then
    local s = compoundTitle(r.compound, 'Pneus à chaud · psi', w)
    text('section', 12, s, x + w - 14 - measure('section', 12, s), y + 9, c.light)
  end
  local tw = (w - 28 - 6) / 2
  for i, axle in ipairs({ 'F', 'R' }) do
    local e = t[axle]
    local tx = x + 14 + (i - 1) * (tw + 6)
    local ok = e.state ~= 'surchauffe' and e.state ~= 'froid'
    local bg = e.state == 'surchauffe' and c.badBg or (ok and c.okBg or c.warnBg)
    local edge = e.state == 'surchauffe' and c.danger or (ok and c.go or c.warn)
    local ink = e.state == 'surchauffe' and c.badInk or (ok and c.okInk or c.warnInk)
    rect(tx, y + 28, tx + tw, y + h - 10, bg)
    rect(tx, y + 28, tx + tw, y + 31, edge)
    local temp = e.temp and (Util.fmt(e.temp, 0) .. '°') or ''
    lab((axle == 'F' and L.t('Avant') or L.t('Arrière')) .. (temp ~= '' and (' · ' .. temp) or ''), tx + 8, y + 36, ink, 10)
    local hot = Util.fmt(e.hotProposed, 1)
    local hw = measure('display', 19, hot)
    text('display', 19, hot, tx + tw - 8 - hw, y + 38, c.light)
    local cur = Util.fmt(e.hotCurrent, 1) .. '›'
    text('mono', 10, cur, tx + tw - 8 - hw - 4 - measure('mono', 10, cur), y + 44, ink)
  end
  return h
end

-- vitesse simulée le long du tour : actuel (gris) et proposé (vert)
local function speedPanel(r, current, x, y, w, h, dry)
  local pc, pp = r and r.profileCurrent or current, r and r.profileProposed
  if pc == nil then return 0 end
  if dry then return h end
  local c = X.c
  panel(x, y, x + w, y + h)
  lab('Vitesse simulée', x + 14, y + 8)
  local lx = x + w - 14
  if pp then
    local s = L.t('proposé')
    lx = lx - measure('text', 11, s)
    text('text', 11, s, lx, y + 7, c.grey)
    rect(lx - 14, y + 13, lx - 4, y + 15, c.go)
    lx = lx - 22
  end
  local s = L.t('actuel')
  lx = lx - measure('text', 11, s)
  text('text', 11, s, lx, y + 7, c.grey)
  rect(lx - 14, y + 13, lx - 4, y + 15, c.dim)
  local gx, gy, gw, gh = x + 14, y + 26, w - 28, h - 34
  local vmax = 1
  for _, prof in ipairs(pp and { pc, pp } or { pc }) do
    for i = 1, #prof.v do vmax = math.max(vmax, prof.v[i]) end
  end
  local function plot(profile, color, thick)
    local v, s = profile.v, profile.s
    local n = v and #v or 0
    if n < 2 or s == nil or not Util.isFinite(profile.length) or profile.length <= 0 then return end
    local stepI = math.max(1, math.floor(n / math.max(40, math.floor(gw / 3))))
    local px, py = nil, nil
    for i = 1, n, stepI do
      local qx = gx + s[i] / profile.length * gw
      local qy = gy + gh - (v[i] / vmax) * gh
      if px then line(px, py, qx, qy, color, thick) end
      px, py = qx, qy
    end
  end
  plot(pc, c.dim, 1.4)
  if pp then plot(pp, c.go, 1.6) end
  return h
end

-- ERS (1.5.12, demande de Vincent du 14/11/2026) : carte du circuit, zones où déployer en couleurs (plan de SetupLab),
-- programme de déploiement conseillé au départ. Carte construite une fois par résultat et par tracé (aucune allocation
-- par image ensuite) ; jamais dessinée sur un autre tracé que celui du calcul. Renvoie la hauteur (0 sans plan ERS).
local ersMapCache = { result = nil, track = nil, map = nil }
local function ersMapOf(result)
  local e = result and result.ers and result.ers.proposed
  local d = X.app.discovery
  local track = d and d.trackModel
  if e == nil or track == nil or type(e.zones) ~= 'table' or #e.zones == 0 then return nil end
  local length = result.profileCurrent and result.profileCurrent.length
  if not (Util.isFinite(length) and math.abs(length - (track.length or 0)) < 1) then return nil end
  local cache = ersMapCache
  if cache.result ~= result or cache.track ~= track then
    cache.result, cache.track = result, track
    cache.map = ErsMap.build(track, e.zones, track.closed)
  end
  return cache.map, e
end

local function ersPanel(result, x, y, w, dry)
  local map, e = ersMapOf(result)
  if map == nil then return 0 end
  local mapW = math.min(w - 28, 520)
  local mapH = math.max(120, math.min(260, mapW * map.aspect))
  local h = 34 + mapH + 50
  if dry then return h end
  local c = X.c
  panel(x, y, x + w, y + h)
  lab('ERS · où déployer', x + 14, y + 10)
  local note = L.t('plan de SetupLab, à confirmer en jeu')
  text('text', 11, note, x + w - 14 - measure('text', 11, note), y + 9, c.grey)
  -- tracé : carte d'AC (x vers la droite, z vers le bas), proportions gardées, centré dans la boîte
  local bx, by = x + 14, y + 30
  local scale = math.min(mapW / math.max(map.width, 1e-6), mapH / math.max(map.height, 1e-6))
  local ox = bx + (w - 28 - map.width * scale) / 2
  local oy = by + (mapH - map.height * scale) / 2
  local colors = ersMapCache.colors
  if colors == nil then
    colors = {}
    ersMapCache.colors = colors
  end
  colors[ErsMap.DEPLOY], colors[ErsMap.PROFILE], colors[ErsMap.NONE] = c.go, c.warn, c.dim
  local n = map.n
  local last = map.closed and n or n - 1
  for j = 1, last do
    local k = j % n + 1
    local st = map.state[j]
    line(ox + map.x[j] * scale, oy + map.y[j] * scale, ox + map.x[k] * scale, oy + map.y[k] * scale, colors[st] or c.dim,
      st == ErsMap.NONE and 2 or 4)
  end
  -- départ (carré blanc) et sens de marche (trait vers le point suivant)
  local sx, sy = ox + map.x[1] * scale, oy + map.y[1] * scale
  rect(sx - 4, sy - 4, sx + 4, sy + 4, c.light)
  local len = math.sqrt(map.dirX * map.dirX + map.dirY * map.dirY)
  if len > 0 then line(sx, sy, sx + map.dirX / len * 16, sy + map.dirY / len * 16, c.light, 2) end
  -- légende et programme conseillé
  local ly = by + mapH + 8
  local lx = x + 14
  for _, it in ipairs(ERS_LEGEND) do
    rect(lx, ly + 6, lx + 14, ly + 9, colors[it[1]])
    local s = L.t(it[2])
    text('text', 11, s, lx + 20, ly, c.soft)
    lx = lx + 20 + measure('text', 11, s) + 18
  end
  local best = e.bestProfile
  if best and best.index ~= nil then
    local s = L.f('Programme de déploiement conseillé au départ (MGU-K) : %s « %s »', best.index, tostring(best.name or ''))
    text('text', 11, fitted('text', 11, s, w - 28), x + 14, ly + 22, c.light)
  end
  return h
end

-- versions de l'affinage : tuiles (validée, non gardée, à juger), nom du fichier, arrêt
local function versionsPanel(kind, r, x, y, w, dry)
  local app, c = X.app, X.c
  if r == nil or r.kind ~= kind then return 0 end
  local list = {}
  for i = #r.history, 1, -1 do
    local e = r.history[i]
    if e.version then table.insert(list, 1, e) end
    if #list >= 3 then break end
  end
  local px, pw = x + 14, w - 28
  local base = app.fileBase and app.fileBase(kind, bucketOf(app)) or nil
  local stopLabel = (r.active and 'Arrêter l\'affinage (' or 'Relancer l\'affinage (') .. X.U.KIND[kind].name .. ')'
  local stopW = math.min(pw, measure('button', 13, up(L.t(stopLabel))) + 30)
  local stacked = pw < 470 or pw < 80 + 170 + stopW + 12
  local inputW = stacked and math.min(200, pw - 80) or 170
  local preview
  if base then
    local n = r.version
    local last = r.history[#r.history]
    if not (last and last.version == r.version and last.status == nil) then n = r.version + 1 end
    preview = '› ' .. base .. '_v' .. n .. '.ini · ' .. L.t('à la validation')
  end
  -- Le nom complet et la règle de validation passent sous le champ si le bouton ne leur laisse pas la place.
  local beside = not stacked and preview and measure('mono', 11, preview) <= pw - 80 - inputW - stopW - 24
  local extra = math.max(0, math.ceil(NATIVE_H / X.s) - 30)
  local previewH = preview and not beside and (textBox('mono', 11, preview, 0, 0, pw, nil, true) + 5) or 0
  local h = (#list > 0 and 54 or 0) + 60 + extra + previewH + (stacked and 34 or 0)
  if dry then return h end
  panel(x, y, x + w, y + h)
  local cy = y + 10
  if #list > 0 then
    lab('Versions', px, cy + 6)
    text('text', 11, L.t('prévu / réel'), px, cy + 22, c.grey)
    local tw = (pw - 80 - 6 * (#list - 1)) / #list
    for i, e in ipairs(list) do
      local tx = px + 80 + (i - 1) * (tw + 6)
      local vm = X.U.versionModel(app, r, e, kind, '')
      local status = e.status
      local bg = status == 'validée' and c.okBg or (status == nil and c.select or c.tile)
      rect(tx, cy, tx + tw, cy + 44, bg)
      if status == nil or status == 'essai' then
        X.ui.drawRect(vec(1, scrX(tx), scrY(cy)), vec(2, scrX(tx + tw), scrY(cy + 44)), c.blue, 0, 0, 1)
      end
      local vs = 'v' .. e.version
      local vw = textWidth('display', 22, vs, tx + 10, cy + 11, status == 'écartée' and c.grey or c.light)
      local st = e.expired and 'Périmée' or (status == 'validée' and 'Validée' or (status == 'écartée' and 'Non gardée'
        or (status == 'essai' and 'En essai' or 'À juger')))
      local sc = status == 'validée' and c.go or (status == 'écartée' and c.grey or c.blueSoft)
      text('section', 11, fitted('section', 11, up(L.t(st)), tw - vw - 26), tx + 10 + vw + 10, cy + 9, sc)
      -- Le gain n'est affiché qu'après la simulation de la sélection courante.
      local pred = (e.expired or e.selectionNote) and '—' or X.U.gainText(e.gain or 0)
      local realS = vm.realGain and X.U.gainText(vm.realGain) or '—'
      local s = pred .. ' / ' .. realS
      text('mono', 11, fitted('mono', 11, s, tw - vw - 26), tx + 10 + vw + 10, cy + 25,
        (vm.realGain and vm.realGain <= -K.lapTimeEps) and c.danger or c.soft)
    end
    cy = cy + 54
  end
  -- nom du setup et fichier de la prochaine version, arrêt de l'affinage
  lab('Nom', px, cy + 8)
  local fx = px + 80
  if X.ui.inputText then
    X.ui.setCursor(vec(1, scrX(fx), scrY(cy + 1)))
    Util.call(X.ui.setNextItemWidth, pix(inputW * X.s))
    local current = app.names and app.names[kind] or ''
    local ok, s, changed = Util.call(X.ui.inputText, 'Nom du setup (facultatif)###name_' .. kind, current, 0x400000)
    if ok and changed and type(s) == 'string' then X.intents.name = { kind = kind, text = s } end
    tip('Accents et espaces retirés ; le genre (Qualif, Course) et « Pluie » s\'ajoutent au nom ; jamais d\'écrasement '
      .. '(-2, -3… si le nom existe). Changer le nom puis « Enregistrer » : le même setup sous le nouveau nom (l\'ancien fichier '
      .. 'reste). Sans nom : SetupLab_….' .. (kind == 'quali' and (' Voiture arrêtée, votre meilleur tour réel avec une version '
        .. 'gardée s\'ajoute à la fin de son nom (ex. _v2_1.41.792).') or ''))
  end
  if beside then
    text('mono', 11, preview, fx + inputW + 10, cy + 8, c.grey)
  elseif preview then
    textBox('mono', 11, preview, px, cy + 36 + extra, pw, c.grey)
  end
  local stopY = stacked and (cy + 36 + extra + previewH) or cy
  if button(stopLabel, stacked and px or (px + pw - stopW), stopY, stopW, 28, nil, 13) then
    if r.active then X.intents.refineStop = true else X.intents.refineStart = kind end
  end
  if r.active and app.auto then tip('SetupLab actif : l\'arrêt le met aussi en veille.') end
  return h
end

-- calcul à la main (hors affinage) : calculer, progression, enregistrer, mesurer le gain réel (mêmes libellés qu'ImGui)
local function toolsPanel(kind, x, y, w, dry)
  local app, c = X.app, X.c
  local spec = X.U.KIND[kind]
  local q = app[kind]
  local r = app.refine
  local refining = r and r.active and r.kind == kind
  local running = q and q.state == 'running'
  local done = X.U.resultFor(q)
  local pw = w - 28
  -- comme l'ImGui (computeArea) : colle prête, course possible, découverte en cours
  local blocker = 'colle non prête'
  if app.qualiBlocker then blocker = app.qualiBlocker() end
  local raceWhy = nil
  if blocker == nil and kind == 'race' and app.raceBlocker then
    raceWhy = app.raceBlocker()
    blocker = raceWhy
  end
  if app.discoveryState == 'running' and not app.inert then blocker = nil end
  local pending = app.pendingComputes and app.pendingComputes[kind]
  local checking = app.setupWait and app.setupWait()
  local mode = pending and 'pending' or (running and 'running' or (raceWhy and 'wait' or (blocker and 'blocked' or 'ready')))
  if checking and not (running or pending) then mode = 'checking' end
  local lines = {}
  if mode == 'pending' then
    lines[#lines + 1] = { L.t('Calcul ' .. spec.name .. ' lancé dès la fin de la découverte…'), c.warn }
  elseif mode == 'checking' then
    lines[#lines + 1] = { L.t(checking), c.warn }
  elseif mode == 'wait' then
    lines[#lines + 1] = { L.t('Calcul course en attente : ' .. tostring(raceWhy) .. '.'), c.warn }
  elseif mode == 'blocked' then
    lines[#lines + 1] = { L.t('Calcul indisponible : ' .. tostring(blocker)), c.warn }
  elseif mode == 'ready' then
    local budget = app.settings[spec.budgetKey]
    local estimate = X.U.estimateSeconds(app, budget, spec.lapsPerEval, kind)
    local dtext, long = X.U.durationText(estimate, K[spec.target], X.U.slowFrames(app))
    lines[#lines + 1] = { L.t(budget .. spec.unit) .. L.t(dtext), long and c.warn or c.grey }
  end
  if q and q.state == 'failed' then
    lines[#lines + 1] = { L.t('Calcul en échec : ' .. tostring(q.error)), c.danger }
  elseif q and q.state == 'cancelled' then
    lines[#lines + 1] = { L.t('Calcul annulé.'), c.grey }
  end
  if q and q.stale then lines[#lines + 1] = { L.t(q.stale), c.warn } end
  local labels = {}
  if mode == 'ready' then
    labels[#labels + 1] = spec.compute
    if not refining then labels[#labels + 1] = 'Affinage automatique (' .. spec.name .. ')' end
  elseif mode == 'blocked' and app.discoveryState == 'failed' then
    labels[#labels + 1] = spec.rediscover
  elseif mode == 'pending' then
    labels[#labels + 1] = spec.cancel
  end
  if done then
    labels[#labels + 1] = spec.saveLabel
    labels[#labels + 1] = spec.validate
  end
  local rowsN, used = (#labels > 0 or running) and 1 or 0, 0
  for _, label in ipairs(labels) do
    local bw = math.min(pw, measure('button', 12, up(L.t((Skin.split(label))))) + 28)
    if used > 0 and used + bw > pw then
      rowsN, used = rowsN + 1, 0
    end
    used = used + bw + 6
  end
  local linesH = 0
  for _, ln in ipairs(lines) do linesH = linesH + textBox('text', 11, ln[1], 0, 0, pw, ln[2], true) + 4 end
  local title = (refining and r.phase == 'calcul' and running) and 'Calcul de l\'affinage' or 'Calcul à la main'
  local top = math.max(26, 13 + math.ceil(select(2, measure('label', 11, up(L.t(title))))))
  local h = top + rowsN * 30 + linesH + 8
  if dry then return h end
  panel(x, y, x + w, y + h)
  local px = x + 14
  lab(title, px, y + 10)
  local cy = y + top
  if running then
    local o = q.opt
    local f = Util.clamp(o.evaluations / math.max(1, q.budget), 0, 1)
    -- bouton à la largeur de son libellé (« CANCELAR … » était coupé, vu en jeu le 23/12/2026)
    local bw = math.min(math.floor(pw * 0.5), math.max(100, measure('button', 12, up(L.t((Skin.split(spec.cancel))))) + 28))
    rect(px, cy + 4, px + pw - bw - 10, cy + 20, c.trackBg)
    rect(px, cy + 4, px + (pw - bw - 10) * f, cy + 20, c.blue)
    text('mono', 11, L.f('%s : %s / %s', L.t(o.phase), hold('evals_' .. kind, o.evaluations, 6), q.budget), px + 6, cy + 5,
      c.light)
    if button(spec.cancel, px + pw - bw, cy, bw, 24, nil, 12) then X.intents[kind .. 'Cancel'] = true end
    cy = cy + 30
    for _, ln in ipairs(lines) do cy = cy + textBox('text', 11, ln[1], px, cy, pw, ln[2]) + 4 end
    return h
  end
  local linesY = cy + rowsN * 30
  local bx = px
  local function small(label, intent, style)
    local vis = up(L.t((Skin.split(label))))
    local bw = math.min(pw, measure('button', 12, vis) + 28)
    if bx > px and bx + bw > px + pw then
      bx, cy = px, cy + 30
    end
    if button(label, bx, cy, bw, 24, style, 12) then intent() end
    bx = bx + bw + 6
  end
  if mode == 'ready' then
    small(spec.compute, function() X.intents[kind .. 'Start'] = true end)
    tip('Un calcul complet depuis le setup en cours (' .. app.settings[spec.budgetKey] .. spec.unit .. ').')
    if not refining then
      small('Affinage automatique (' .. spec.name .. ')', function() X.intents.refineStart = kind end, 'outline')
    end
  elseif mode == 'blocked' and app.discoveryState == 'failed' then
    small(spec.rediscover, function() X.intents.rediscover = true end)
  elseif mode == 'pending' then
    small(spec.cancel, function() X.intents[kind .. 'Cancel'] = true end)
  end
  if done then
    small(spec.saveLabel, function() X.intents[kind .. 'Save'] = true end)
    small(spec.validate, function() X.intents.validate = kind end)
  end
  cy = linesY
  for _, ln in ipairs(lines) do cy = cy + textBox('text', 11, ln[1], px, cy, pw, ln[2]) + 4 end
  return h
end

-- ---------------------------------------------------------------------------
-- Étape 1 : choix du départ (planche Q1) ; circuit et conditions
-- ---------------------------------------------------------------------------


local function picksRow(model, kind, x, y, w, wide, dry)
  local list = {}
  for _, a in ipairs(model.actions) do
    local _, id = Skin.split(a.label)
    if PICK[id] then list[#list + 1] = { a = a, id = id } end
  end
  if #list == 0 then return 0 end
  local cols = wide and #list or 1
  local each = (w - 8 * (cols - 1)) / cols
  -- hauteur d'après le texte le plus long (1.5.11 : en anglais, ou entre 640 et 720 px, titre sur deux lignes et texte sur
  -- quatre recouvraient le pied de la carte)
  local h1 = 150
  for _, item in ipairs(list) do
    local spec = PICK[item.id]
    local th = textBox('button', 20, up(L.t(spec.title)), 0, 0, each - 28, nil, true)
    local bh = textBox('text', 12, L.t(item.a.tip or ''), 0, 0, each - 28, nil, true)
    h1 = math.max(h1, 34 + th + 6 + bh + 8 + 30)
  end
  local rows = math.ceil(#list / cols)
  local h = rows * h1 + (rows - 1) * 8
  if dry then return h end
  local app, c = X.app, X.c
  local d = app.discovery
  for i, item in ipairs(list) do
    local col, row = (i - 1) % cols, math.floor((i - 1) / cols)
    local bx, by = x + col * (each + 8), y + row * (h1 + 8)
    X.ui.setCursor(vec(1, scrX(bx), scrY(by)))
    local clicked = X.ui.invisibleButton('###' .. item.id, bsize(each, h1))
    local hot = hovered()
    local rec = item.id == 'start_reference'
    panel(bx, by, bx + each, by + h1, rec and c.select or (hot and c.rowHover or c.panel))
    if rec or hot then
      X.ui.drawRect(vec(1, scrX(bx), scrY(by)), vec(2, scrX(bx + each), scrY(by + h1)), rec and c.blue or c.outline, 0, 0, 1)
    end
    local spec = PICK[item.id]
    if rec then
      local s = up(L.t(spec.tag))
      local sw = measure('section', 11, s)
      rect(bx + 14, by + 12, bx + 14 + sw + 12, by + 28, c.blue)
      text('section', 11, s, bx + 20, by + 14, c.dark)
    else
      lab(spec.tag, bx + 14, by + 14, c.grey, 10)
    end
    local title = up(L.t(spec.title))
    local th = textBox('button', 20, title, bx + 14, by + 34, each - 28, c.light)
    textBox('text', 12, L.t(item.a.tip or ''), bx + 14, by + 34 + th + 6, each - 28, c.soft)
    -- pied : fichier et temps
    rect(bx + 14, by + h1 - 30, bx + each - 14, by + h1 - 29, rec and c.selLine or c.line)
    local file, time = '—', nil
    if item.id == 'start_reference' and model.memory then
      file = tostring(model.memory.file)
      time = model.memory.time
    elseif item.id == 'start_mine' then
      -- retouché dans le menu d'AC (pas de nouvelle découverte) : plus le fichier de la découverte
      local same = d and familyNow(app) == d.family
      file = (same and d.setup and d.setup.name) or L.t('setup en cours')
      time = mineNow(app, kind)
    elseif item.id == 'start_default' then
      file = L.t('setup d\'origine')
    end
    text('mono', 11, fitted('mono', 11, file, each - 110), bx + 14, by + h1 - 21, rec and c.blueSoft or c.grey)
    local ts = (Util.isFinite(time) and time > 0) and X.U.lapTime(time) or '—'
    text('button', 15, ts, bx + each - 14 - measure('button', 15, ts), by + h1 - 23, rec and c.best or c.grey)
    if clicked then apply(item.a.intent) end
    tip(item.a.tip)
  end
  return h
end

-- circuit (longueur, virages, ligne droite) et conditions prises en compte (air, piste, grip, état, part du tour)
local SHARE_LABELS = { 'Pleine charge', 'Freinage', 'Virages rapides', 'Virages lents' }
local SHARE_KEYS = { 'power', 'brake', 'fast', 'slow' }
local TILE_LABELS = { 'Air', 'Piste', 'Grip', 'État' }

local function trackPanels(x, y, w, wide, dry)
  local app, c = X.app, X.c
  local d = app.discovery
  local p = d and d.trackProfile
  local cond = d and X.U.currentWeather(app)
  if p == nil and cond == nil then return 0 end
  local cols = wide and 2 or 1
  local each = (w - 8 * (cols - 1)) / cols
  local h1 = 176
  local h = cols == 2 and h1 or (2 * h1 + 8)
  if dry then return h end
  -- circuit
  panel(x, y, x + each, y + h1)
  local px = x + 14
  text('section', 14, up(L.t('Circuit')), px, y + 12, c.light)
  local fromLap = d and d.trackModel and d.trackModel.source == 'reconnaissance'
  lab(fromLap and 'tour enregistré (sans ligne IA)' or 'ligne IA · fast_lane.ai',
    px + measure('section', 14, up(L.t('Circuit'))) + 10, y + 14)
  if p then
    lab('Longueur', px, y + 40)
    local lw = textWidth('display', 22, Util.fmt((p.length or 0) / 1000, 2), px, y + 54, c.light)
    text('section', 13, 'km', px + lw + 4, y + 61, c.grey)
    lab('Virages', px, y + 86)
    local vw = textWidth('display', 22, tostring(p.corners), px, y + 100, c.light)
    text('section', 13, L.f(p.chicanes == 1 and '· %s chicane' or '· %s chicanes', p.chicanes), px + vw + 6, y + 107, c.grey)
    local bx = x + each - 14 - 112
    for i = 1, 3 do
      local label, limit, color
      if i == 1 then
        label = L.f(p.lent == 1 and '%s lent' or '%s lents', p.lent)
        limit, color = '< ' .. K.slowCornerKmh, c.blue
      elseif i == 2 then
        label = L.f(p.moyen == 1 and '%s moyen' or '%s moyens', p.moyen)
        color = c.light
      else
        label = L.f(p.rapide == 1 and '%s rapide' or '%s rapides', p.rapide)
        limit, color = '> ' .. K.fastCornerKmh, c.fast
      end
      local iy = y + 44 + (i - 1) * 20
      rect(bx, iy + 4, bx + 7, iy + 11, color)
      local iw = textWidth('text', 12, label, bx + 13, iy, c.light)
      if limit then text('text', 12, limit, bx + 13 + iw + 6, iy, c.grey) end
    end
    rect(px, y + h1 - 30, x + each - 14, y + h1 - 29, c.line)
    local s = L.t('Plus longue ligne droite')
    local sw = textWidth('text', 12, s, px, y + h1 - 22, c.grey)
    text('bold', 12, Util.fmt(p.longest, 0) .. ' m', px + sw + 8, y + h1 - 22, c.light)
  end
  -- pris en compte
  local qx = cols == 2 and (x + each + 8) or x
  local qy = cols == 2 and y or (y + h1 + 8)
  panel(qx, qy, qx + each, qy + h1)
  px = qx + 14
  local titleW = textWidth('section', 14, up(L.t('Pris en compte')), px, qy + 12, c.light)
  -- précision à droite du titre : seulement si elle tient (allemand dans une fenêtre étroite, vu en jeu le 23/12/2026)
  local sw = measure('label', 11, up(L.t('recalcul s\'ils changent')))
  if titleW + sw + 12 <= each - 28 then lab('recalcul s\'ils changent', qx + each - 14 - sw, qy + 14) end
  local tw = (each - 28 - 15) / 4
  local wet = app.wet and app.wet.state == 'pluie'
  local tiles = app.ui.weatherTiles or {}
  app.ui.weatherTiles = tiles
  tiles[1] = cond and Util.isFinite(cond.airTemp) and (Util.fmt(cond.airTemp, 0) .. '°') or '—'
  tiles[2] = cond and Util.isFinite(cond.roadTemp) and (Util.fmt(cond.roadTemp, 0) .. '°') or '—'
  tiles[3] = cond and Util.isFinite(cond.roadGrip) and (Util.fmt(cond.roadGrip * 100, 0) .. '%') or '—'
  tiles[4] = L.t(wet and 'Pluie' or 'Sec')
  for i, t in ipairs(tiles) do
    local tx = px + (i - 1) * (tw + 5)
    rect(tx, qy + 36, tx + tw, qy + 78, c.tile)
    lab(TILE_LABELS[i], tx + 8, qy + 43, c.grey, 10)
    -- plus petit s'il dépasse de sa case (« BAGNATO », piste mouillée en italien, vu en jeu le 23/12/2026)
    local value, size = up(t), 19
    while size > 11 and measure('button', size, value) > tw - 12 do size = size - 1 end
    text('button', size, fitted('button', size, value, tw - 10), tx + 8, qy + 56 + math.floor((19 - size) / 2), c.light)
  end
  local stats = p and p.stats
  if stats then
    lab('Part du tour', px, qy + 90)
    for i, key in ipairs(SHARE_KEYS) do
      local share = stats[key] or 0
      local ly = qy + 106 + (i - 1) * 16
      text('text', 12, L.t(SHARE_LABELS[i]), px, ly, c.light)
      local bx, bw = px + 100, each - 28 - 100 - 40
      rect(bx, ly + 5, bx + bw, ly + 11, c.trackBg)
      rect(bx, ly + 5, bx + bw * Util.clamp(share, 0, 1), ly + 11, c.light)
      local ps = Util.fmt(share * 100, 0) .. '%'
      text('mono', 11, ps, qx + each - 14 - measure('mono', 11, ps), ly + 1, c.light)
    end
  end
  return h
end

-- ---------------------------------------------------------------------------
-- Page d'un calcul (QUALIF ; COURSE après sa planche)
-- ---------------------------------------------------------------------------

local function kindPage(kind, x, y, w)
  local app = X.app
  local wide = wideAt(w)
  local cy = y
  local model = X.U.stepModel(app, kind == 'race' and 'Course' or 'Tour rapide')
  X.loadShown.quali, X.loadShown.race = nil, nil
  cy = cy + statusRow(x, cy, w) + 8
  cy = appMessages(app, x, cy, w)
  if model then cy = cy + stepCard(model, kind, x, cy, w, wide) + 8 end
  local hl = loadBar(kind, x, cy, w)
  if hl > 0 then cy = cy + hl + 8 end
  cy = cy + pinsBar(kind, x, cy, w)
  local r = app.refine and app.refine.kind == kind and app.refine or nil
  local q = app[kind]
  local res = X.U.resultFor(q)
  local e = model and focusVersion(model, r) or nil
  if e == nil and r then
    for i = #r.history, 1, -1 do
      if r.history[i].version then
        e = r.history[i]
        break
      end
    end
  end
  local choosing = model and model.step == 1 and model.actions[1]
  if choosing then
    cy = cy + picksRow(model, kind, x, cy, w, wide) + 8
    cy = cy + trackPanels(x, cy, w, wide) + 8
  end
  -- résultat du dernier calcul, sinon celui de la version (une découverte efface le résultat après un chargement) ;
  -- à l'étape 1, seulement un calcul à la main
  if not choosing or res then
    local result = X.U.resultFor(q, e)
    local cond = e and e.conditions or q and q.conditions
    cy = cy + resultNotes(kind, (cond and cond.bucket) or (e and e.bucket) or bucketOf(app), result, x, cy, w, cond)
    local leftW = wide and math.floor((w - 8) * 0.53) or w
    local rightW = wide and (w - 8 - leftW) or w
    local hL = changesPanel(kind, e, result, x, cy, leftW, true)
    local d = app.discovery
    local current = d and d.simCurrent and d.simCurrent.profile
    local hB = balancePanel(result, 0, 0, rightW, true)
    local hT = tyresPanel(result, 0, 0, rightW, true)
    local mkey = e and (kind .. '_' .. e.version) or nil
    local editing = wide and e and (e.status == nil or e.status == 'essai') and app.ui.modify and app.ui.modify[mkey] == true
    if editing then
      cy = cy + changesPanel(kind, e, result, x, cy, w) + 8
      local half = math.floor((w - 8) / 2)
      local hRow = math.max(hB, hT)
      if hRow > 0 then
        if hB > 0 then balancePanel(result, x, cy, half) end
        if hT > 0 then tyresPanel(result, x + half + 8, cy, w - half - 8) end
        cy = cy + hRow + 8
      end
      local hs = speedPanel(result, current, x, cy, w, 110)
      if hs > 0 then cy = cy + hs + 8 end
    elseif wide and (hL > 0 or hB > 0 or hT > 0) then
      local speedH = math.max(96, hL - hB - hT - ((hB > 0 and 8 or 0) + (hT > 0 and 8 or 0)))
      changesPanel(kind, e, result, x, cy, leftW)
      local ry = cy
      if hB > 0 then ry = ry + balancePanel(result, x + leftW + 8, ry, rightW) + 8 end
      if hT > 0 then ry = ry + tyresPanel(result, x + leftW + 8, ry, rightW) + 8 end
      ry = ry + speedPanel(result, current, x + leftW + 8, ry, rightW, speedH)
      cy = math.max(cy + hL, ry) + 8
    else
      if hL > 0 then cy = cy + changesPanel(kind, e, result, x, cy, w) + 8 end
      if hB > 0 then cy = cy + balancePanel(result, x, cy, w) + 8 end
      if hT > 0 then cy = cy + tyresPanel(result, x, cy, w) + 8 end
      local hs = speedPanel(result, current, x, cy, w, 110)
      if hs > 0 then cy = cy + hs + 8 end
    end
    local he = ersPanel(result, x, cy, w)
    if he > 0 then cy = cy + he + 8 end
  end
  local hv = versionsPanel(kind, r, x, cy, w)
  if hv > 0 then cy = cy + hv + 8 end
  cy = cy + toolsPanel(kind, x, cy, w) + 8
  return cy - y
end


-- ---------------------------------------------------------------------------
-- Onglet COURSE (planches « sans qualif validée », « départ », « essayer v1 »)
-- ---------------------------------------------------------------------------

-- sans qualification validée : la course part d'elle (mêmes action et identifiant que la carte d'étape de la course)
local NO_QUALI = { title = 'Course · avant le calcul', actions = { { label = 'Affiner le tour rapide###step_quali',
  intent = { refineStart = 'quali' }, tab = 'Tour rapide',
  tip = 'Lance l\'affinage du setup de tour rapide (onglet QUALIF), même en séance de course.' } } }
local NO_QUALI_GO = { title = NO_QUALI.title, actions = {} }
local function noQualiCard(model, x, y, w, dry)
  local c = X.c
  -- hauteur selon le texte : deux lignes en allemand, dont la seconde passait sous le bouton (vu en jeu le 23/12/2026)
  local body = L.t(X.U.RACE_REQUIREMENT)
  local h = math.max(150, 78 + textBox('text', 13, body, x + 18, y + 78, w - 36, c.soft, true) + 10 + 46)
  if dry then return h end
  panel(x, y, x + w, y + h)
  local px = x + 18
  rect(px, y + 18, px + 4, y + 36, c.warn)
  lab(model.title, px + 12, y + 21, c.warn)
  text('button', 26, up(L.t('Validez d\'abord une qualif')), px, y + 44, c.light)
  textBox('text', 13, body, px, y + 78, w - 36, c.soft)
  local bx = px
  for _, a in ipairs(model.actions) do
    local vis = up(L.t((Skin.split(a.label))))
    local bw = measure('button', 14, vis) + 44
    if button(a.label, bx, y + h - 46, bw, 32, 'primary', 14) then
      apply(a.intent)
      if a.tab then X.app.ui.tab = a.tab end
    end
    tip(a.tip)
    bx = bx + bw + 8
  end
  local gw = math.min(w - (bx - x) - 8, math.max(200, measure('button', 14, up(L.t('Aller à l\'onglet QUALIF'))) + 28))
  if button('Aller à l\'onglet QUALIF###goto_quali', bx, y + h - 46, gw, 32, nil, 14) then X.app.ui.tab = 'Tour rapide' end
  return h
end

-- départ de la course : qualifs validées au choix, nombre de tours, partir ; ou reprendre une course validée
-- Nombre de tours de la course : − curseur + (Ctrl + clic pour saisir), et ce que prévoit la séance ; renvoie la hauteur
-- Mesurer aussi la distance annoncée par la séance quand elle diffère de la saisie enregistrée.
local function lapsRow(px, cy, pw, dry)
  local app, c = X.app, X.c
  local hs = X.U.raceLapsInfo(app)
  local width = measure('text', 11, hs)
  local below = pw - 330 < math.max(120, width + 2)
  -- Le curseur ImGui conserve sa hauteur en pixels réels même aux petites échelles.
  local ext = math.max(0, math.ceil(NATIVE_H / X.s) - 32)
  local hintH = below and textBox('text', 11, hs, 0, 0, pw, nil, true) or 0
  local h = (below and (36 + math.max(22, math.ceil(hintH) + 5)) or 40) + ext
  if dry then return h end
  lab('Tours de la course', px, cy + 8)
  local laps = app.raceLaps or 0
  local sx = px + 150
  if button('−###race_laps_minus', sx, cy, 30, 28, nil, 16) and laps > 1 then X.intents.raceLaps = laps - 1 end
  if X.ui.slider then
    X.ui.setCursor(vec(1, scrX(sx + 34), scrY(cy + 2)))
    Util.call(X.ui.setNextItemWidth, pix(90 * X.s))
    local ok, value, changed = Util.call(X.ui.slider, '###race_laps', laps, 0, K.raceLapsSliderMax, '%.0f', true)
    if ok and changed then
      local n = math.floor((tonumber(value) or 0) + 0.5)
      if n >= 1 and n ~= laps then X.intents.raceLaps = n end
    end
    tip(X.U.RACE_LAPS_TIP)
  end
  if button('+###race_laps_plus', sx + 128, cy, 30, 28, nil, 16) then X.intents.raceLaps = math.max(1, laps + 1) end
  if below then
    textBox('text', 11, hs, px, cy + 36 + ext, pw, c.grey, false, hintH)
  else
    text('text', 11, hs, sx + 170, cy + 7, c.grey)
  end
  return h
end

-- Pendant l'affinage de course : le nombre de tours sous la carte d'étape (filet ambre tant qu'il manque).
local function lapsPanel(x, y, w, dry)
  local c = X.c
  local missing = not (Util.isFinite(X.app.raceLaps) and X.app.raceLaps >= 1)
  local h = 12 + lapsRow(x + 14, 0, w - 28, true) + 8
  if dry then return h end
  panel(x, y, x + w, y + h)
  if missing then rect(x, y, x + 3, y + h, c.warn) end
  lapsRow(x + 14, y + 12, w - 28)
  return h
end

-- Départs de course à choisir : une qualification validée chargeable ou dans la voiture, vos setups de qualification à
-- charger depuis le menu d'AC, ou une course à reprendre.
local function raceStartable(app)
  if app.raceWaiting and app.raceWaiting() then return false end
  for _, ch in ipairs(app.raceChoices and app.raceChoices() or {}) do
    if ch.loadable or ch.inCar then return true end
  end
  if app.qualiFiles and #app.qualiFiles() > 0 then return true end
  local race = app.memory and app.memory['course|' .. bucketOf(app)]
  return race ~= nil and race.text ~= nil and not race.problem
end

local function raceStartCard(x, y, w, wide, dry)
  local app, c = X.app, X.c
  local waiting = app.raceWaiting and app.raceWaiting()
  local choices = app.raceChoices and app.raceChoices() or {}
  local list = {}
  for _, ch in ipairs(choices) do
    if ch.loadable or ch.inCar then list[#list + 1] = ch end
  end
  local race = app.memory and app.memory['course|' .. bucketOf(app)]
  local resume = not waiting and race and race.text and not race.problem and race or nil
  local rowH = 40
  local px, pw = x + 16, w - 32
  -- vos setups de qualification du dossier, pas chargeables par SetupLab : à charger depuis le menu de setup d'AC
  local others = waiting and L.t(waiting) or nil
  if not waiting and #list == 0 and app.qualiFiles then
    local names = {}
    for _, f in ipairs(app.qualiFiles()) do names[#names + 1] = f.file end
    if #names > 0 then
      others = L.f('Vos setups de qualification sur ce circuit : %s. Chargez celui de votre choix depuis le menu de setup '
        .. 'd\'AC : SetupLab le reconnaît et la course part de lui.', table.concat(names, ', '))
    end
  end
  local why = app.raceBlocker and app.raceBlocker() or nil
  local whyS = not waiting and why and (L.t('À faire : ') .. L.t(why) .. '.') or nil
  local othersH = others and (textBox('text', 12, others, 0, 0, pw, c.soft, true) + 8) or 0
  local whyH = whyS and (textBox('text', 12, whyS, 0, 0, pw, c.warn, true) + 6) or 0
  local titleH = textBox('display', wide and 30 or 26, up(L.t('De quelle qualif part-on ?')), 0, 0, pw, c.light, true) + 8
  local h = 14 + 15 + titleH + (others and othersH or math.max(1, #list) * (rowH + 4)) + 12 + lapsRow(0, 0, pw, true)
    + (#list > 0 and 52 or 0)
    + whyH + (resume and 70 or 0) + 12
  if dry then return h end
  panel(x, y, x + w, y + h)
  local cy = y + 14
  lab('Étape 1 / 4 · Départ de la course', px, cy, c.blueSoft)
  local s = up(L.t('relais · carburant · usure · trafic'))
  lab('relais · carburant · usure · trafic', px + pw - measure('label', 11, s), cy)
  cy = cy + 15
  cy = cy + textBox('display', wide and 30 or 26, up(L.t('De quelle qualif part-on ?')), px, cy, pw, c.light) + 8
  -- qualifs validées (la sélection : celle dans la voiture, sinon la plus récente)
  app.ui.raceChoice = app.ui.raceChoice or nil
  local selected = nil
  for _, ch in ipairs(list) do
    if ch.file == app.ui.raceChoice then selected = ch end
  end
  if selected == nil then
    for _, ch in ipairs(list) do if ch.inCar and selected == nil then selected = ch end end
  end
  selected = selected or list[1]
  if others then
    cy = cy + textBox('text', 12, others, px, cy, pw, c.soft) + 8
  elseif #list == 0 then
    textBox('text', 13, L.t('Aucune qualification validée sur ce circuit : onglet QUALIF.'), px, cy + 10, pw, c.warn)
    cy = cy + rowH + 4
  end
  for _, ch in ipairs(list) do
    local on = selected and selected.file == ch.file
    X.ui.setCursor(vec(1, scrX(px), scrY(cy)))
    if X.ui.invisibleButton('###race_pick_' .. ch.file, bsize(pw, rowH)) then app.ui.raceChoice = ch.file end
    local hot = hovered()
    rect(px, cy, px + pw, cy + rowH, on and c.select or (hot and c.rowHover or c.tile))
    if on then X.ui.drawRect(vec(1, scrX(px), scrY(cy)), vec(2, scrX(px + pw), scrY(cy + rowH)), c.blue, 0, 0, 1) end
    dot(px + 14, cy + rowH / 2, 5, on and c.blue or c.dim)
    local vw = textWidth('display', 20, 'v' .. tostring(ch.version), px + 28, cy + 9, c.light)
    text('mono', 11, fitted('mono', 11, ch.file, pw - vw - 190), px + 28 + vw + 12, cy + 7, on and c.blueSoft or c.grey)
    if ch.inCar then lab('dans la voiture', px + 28 + vw + 12, cy + 23, c.go, 10) end
    cy = cy + rowH + 4
  end
  -- nombre de tours : − curseur +
  cy = cy + 8
  cy = cy + lapsRow(px, cy, pw)
  -- partir
  if selected then
    local label = 'Partir de la qualif v' .. tostring(selected.version) .. '###race_from_' .. selected.file
    local bw = math.min(pw, 280)
    if button(label, px, cy, bw, 40, 'primary', 16, 'left') then X.intents.raceFrom = selected.file end
    tip('En un clic : ' .. selected.file .. ' va dans la voiture et la v1 de course se calcule.')
    local parts = loadState('quali')
    local tx = px + bw + 14
    text('text', 12, fitted('text', 12, L.f('En un clic : v%s va dans la voiture et la v1 de course se calcule.',
      selected.version), pw - bw - 14), tx, cy + 4, c.soft)
    if parts then conditions(parts, tx, cy + 22, x + w - 16 - tx) end
    cy = cy + 52
  end
  if whyS then cy = cy + textBox('text', 12, whyS, px, cy, pw, c.warn) + 6 end
  if resume then
    rect(px, cy, px + pw, cy + 1, c.line)
    lab('ou', px, cy + 8)
    text('button', 18, up(L.f('Reprendre ma course v%s', tostring(resume.version))), px, cy + 24, c.light)
    text('mono', 11, fitted('mono', 11, tostring(resume.file), pw - 200), px, cy + 46, c.grey)
    if button('Reprendre v' .. tostring(resume.version) .. '###race_resume', px + pw - 150, cy + 22, 150, 32, 'go', 14) then
      X.intents.raceResume = 'course|' .. bucketOf(app)
    end
    tip(tostring(resume.file) .. ' va dans la voiture et l\'affinage de la course reprend de lui.')
  end
  return h
end

-- stratégie d'arrêt : menu d'arrêt rapide réglé au dernier chargement du setup de course
local function pitPanel(x, y, w, dry)
  local pit = X.app.pitStrategy
  if pit == nil or pit.note == nil then return 0 end
  local c = X.c
  local h = 14 + 16 + textBox('text', 12, L.t(pit.note), 0, 0, w - 28 - 60, c.light, true) + 14
  if dry then return h end
  panel(x, y, x + w, y + h)
  lab('Stratégie d\'arrêt', x + 14, y + 12)
  textBox('text', 12, L.t(pit.note), x + 14, y + 30, w - 28 - 60, pit.ok and c.light or c.warn)
  local partial = pit.result and pit.result.done and #pit.result.done > 0
  local s = up(L.t(pit.ok and 'relu' or (partial and 'incomplète' or 'non écrit')))
  text('section', 11, s, x + w - 14 - measure('section', 11, s), y + 12, pit.ok and c.go or c.warn)
  return h
end

-- relais : écart au meilleur tour, tour par tour ; arrêt ; carburant, usure, équilibre
local function stintPanel(r, x, y, w)
  local race, s = r and r.race, r and r.stintProposed
  if race == nil then return 0 end
  local c = X.c
  local chartH = (s and s.laps and #s.laps > 1) and 60 or 0
  local px, pw = x + 14, w - 28
  local stint = (s and s.laps and #s.laps > 0) and #s.laps or race.stintLaps or race.laps
  local rules, rows = race.rules, {}
  local top = 32 + (chartH > 0 and (chartH + 10) or 0)
  local h = top + 10
  -- Le carburant, la réserve et la source de l'usure doivent être lisibles même avec les deux panneaux côte à côte.
  local function row(label, value, color)
    local height = math.max(18, math.ceil(textBox('text', 12, value, 0, 0, pw - 96, nil, true)) + 3)
    rows[#rows + 1] = { label, value, color, height }
    h = h + height
  end
  row('Carburant', Util.fmt(race.fuelFrom, 0) .. ' › ' .. Util.fmt(race.fuelStart, 0) .. ' L · ' .. Util.fmt(race.fuelPerLap, 2)
    .. ' L/' .. L.t('tour')
    .. (race.fuelState == 'réserve' and race.reserveLaps
      and (' · ' .. L.f('réserve %s tour + %s L', race.reserveLaps, Util.fmt(race.safetyLiters, 0))) or '')
    -- base commune aux apps (1 tour + 2 L, décision de Vincent du 14/11/2026) ; la marge en % ne s'ajoute qu'au départ
    .. ' · +' .. Util.fmt(race.margin * 100, 0) .. ' % ' .. L.t('au départ'), race.fuelState == 'réserve' and c.light or c.warn)
  row('Usure', Util.fmt(race.kmPerLapF, 2) .. ' / ' .. Util.fmt(race.kmPerLapR, 2) .. ' ' .. L.t('km virtuels par tour') .. ' ('
    .. L.t(race.kmSource) .. ')', race.kmSource == 'mesure' and c.light or c.warn)
  if rules then
    local parts = {}
    if rules.stops then parts[#parts + 1] = L.f('%s arrêt(s) obligatoire(s)', rules.stops) end
    if rules.maxStintMin then parts[#parts + 1] = L.f('relais de %s min au plus', Util.fmt(rules.maxStintMin, 0)) end
    row('Règles', 'AdvancedIA · ' .. table.concat(parts, ' · '), rules.impossible and c.warn or c.light)
  end
  if s then
    row('Équilibre', Util.fmt(s.balanceFirst, 2) .. ' ' .. L.t('au T1') .. ' › ' .. Util.fmt(s.balanceLast, 2) .. ' '
      .. L.f('au T%s', stint) .. ' · ' .. (s.critical and L.f('tour critique %s', s.critical) or L.t('aucun tour critique')),
      s.critical and c.warn or c.light)
  end
  panel(x, y, x + w, y + h)
  local title = L.f('Relais · %s tours', stint) .. (race.stops > 0 and L.f(' · %s arrêt(s)', race.stops) or '')
  text('section', 13, up(title), px, y + 11, c.light)
  local cy = y + 32
  if chartH > 0 then
    local laps = s.laps
    local worst = 0
    for i = 1, #laps do worst = math.max(worst, laps[i] - s.best) end
    worst = math.max(worst, 0.1)
    local bw = pw / #laps
    for i = 1, #laps do
      local frac = (laps[i] - s.best) / worst
      local bh = math.max(2, frac * (chartH - 14))
      local crit = s.critical and i >= s.critical
      rect(px + (i - 1) * bw + 1, cy + chartH - bh, px + i * bw - 1, cy + chartH, crit and c.warn or c.blue)
    end
    if race.stops > 0 then
      -- arrêt à la fin du relais
      local sx = px + #laps * bw - 2
      rect(sx, cy, sx + 2, cy + chartH, c.light)
      local ps = L.f('Stand · T%s', #laps)
      lab(ps, sx - 6 - measure('label', 10, up(L.t(ps))), cy, c.light, 10)
    end
    text('text', 10, L.t('écart au meilleur tour'), px, cy - 2, c.grey)
    cy = cy + chartH + 10
  end
  for _, item in ipairs(rows) do
    lab(item[1], px, cy + 3, c.grey, 10)
    textBox('text', 12, item[2], px + 96, cy, pw - 96, item[3])
    cy = cy + item[4]
  end
  return h
end

-- pneus (par essieu) et trafic : pression à chaud, température ; tours en trafic, aspiration, effet
local function trafficPanel(r, x, y, w)
  local race, t = r and r.race, r and r.tyres
  if race == nil then return 0 end
  local c = X.c
  local h = 14 + 16 + (t and 54 or 0) + 2 * 18 + 12
  panel(x, y, x + w, y + h)
  local px, pw = x + 14, w - 28
  lab('Pneus · trafic', px, y + 12)
  local name = r.compound and r.compound.name
  if name then
    local s = compoundTitle(r.compound, 'Pneus · trafic', w)
    text('section', 12, s, x + w - 14 - measure('section', 12, s), y + 11, c.light)
  end
  local cy = y + 32
  if t and t.F and t.R then
    local tw = (pw - 6) / 2
    for i, axle in ipairs({ 'F', 'R' }) do
      local e = t[axle]
      local tx = px + (i - 1) * (tw + 6)
      rect(tx, cy, tx + tw, cy + 46, c.tile)
      local temp = e.temp and (' · ' .. Util.fmt(e.temp, 0) .. ' °C') or ''
      lab((axle == 'F' and L.t('Avant') or L.t('Arrière')) .. temp, tx + 8, cy + 7, c.grey, 10)
      local hot = Util.fmt(e.hotProposed, 1)
      local hw = measure('display', 19, hot)
      text('display', 19, hot, tx + tw - 8 - hw - 24, cy + 20, c.light)
      text('mono', 10, 'psi', tx + tw - 8 - 20, cy + 27, c.grey)
      local cur = Util.fmt(e.hotCurrent, 1) .. '›'
      text('mono', 10, cur, tx + tw - 8 - hw - 28 - measure('mono', 10, cur), cy + 27, c.grey)
    end
    cy = cy + 54
  end
  local function row(label, value)
    lab(label, px, cy + 3, c.grey, 10)
    text('text', 12, fitted('text', 12, value, pw - 120), px + 120, cy, c.light)
    cy = cy + 18
  end
  row('Tours en trafic', Util.fmt(race.trafficFraction * 100, 0) .. ' %')
  row('Aspiration', '×' .. Util.fmt(race.slipstream, 2) .. ' · ' .. L.t('effet') .. ' ' .. Util.fmt(r.traffic or 0, 3) .. ' s/'
    .. L.t('tour'))
  return h
end

local function racePage(x, y, w)
  local app = X.app
  local wide = wideAt(w)
  local cy = y
  cy = cy + statusRow(x, cy, w) + 8
  cy = appMessages(app, x, cy, w)
  local model = X.U.stepModel(app, 'Course')
  local r = app.refine and app.refine.kind == 'race' and app.refine or nil
  local _, action = nil, nil
  if app.raceBlocker then _, action = app.raceBlocker() end
  if action == 'qualif' then
    local inRace = app.autoKind and app.autoKind() == 'race'
    local card = (model and model.kind == 'race') and model or (inRace and NO_QUALI or NO_QUALI_GO)
    cy = cy + noQualiCard(card, x, cy, w) + 8
    return cy - y
  end
  X.loadShown.quali, X.loadShown.race = nil, nil
  local sessionStart = model and model.kind == 'race' and model.sessionStart
  -- avant le départ, vos qualifications validées restent au choix (sous la carte de la séance ; leur carte a le nombre
  -- de tours)
  local picks = sessionStart and not X.U.raceRun(app) and raceStartable(app)
  if sessionStart then
    cy = cy + stepCard(model, 'race', x, cy, w, wide) + 8
    if picks then cy = cy + raceStartCard(x, cy, w, wide) + 8 end
  elseif not (r and r.active) then
    cy = cy + raceStartCard(x, cy, w, wide) + 8
  elseif model then
    cy = cy + stepCard(model, 'race', x, cy, w, wide) + 8
  end
  if (r and r.active) or (sessionStart and not picks) then cy = cy + lapsPanel(x, cy, w) + 8 end
  local hl = loadBar('race', x, cy, w)
  if hl > 0 then cy = cy + hl + 8 end
  cy = cy + pinsBar('race', x, cy, w)
  local q = app.race
  local e = model and focusVersion(model, r) or nil
  if e == nil and r then
    for i = #r.history, 1, -1 do
      if r.history[i].version then
        e = r.history[i]
        break
      end
    end
  end
  local result = X.U.resultFor(q, e)
  local cond = e and e.conditions or q and q.conditions
  cy = cy + resultNotes('race', (cond and cond.bucket) or (e and e.bucket) or bucketOf(app), result, x, cy, w, cond)
  local hp = pitPanel(x, cy, w, true)
  if hp > 0 then cy = cy + pitPanel(x, cy, w) + 8 end
  if wide and result and result.race then
    local leftW = math.floor((w - 8) * 0.56)
    local hs = stintPanel(result, x, cy, leftW)
    local ht = trafficPanel(result, x + leftW + 8, cy, w - leftW - 8)
    cy = cy + math.max(hs, ht) + 8
  elseif result and result.race then
    cy = cy + stintPanel(result, x, cy, w) + 8
    cy = cy + trafficPanel(result, x, cy, w) + 8
  end
  local hc = changesPanel('race', e, result, x, cy, w)
  if hc > 0 then cy = cy + hc + 8 end
  local he = ersPanel(result, x, cy, w)
  if he > 0 then cy = cy + he + 8 end
  if result and result.race then
    text('text', 12, L.t('Carburant et réparations de l\'arrêt restent les vôtres.'), x + 2, cy, X.c.grey)
    cy = cy + 22
  end
  local hv = versionsPanel('race', r, x, cy, w)
  if hv > 0 then cy = cy + hv + 8 end
  cy = cy + toolsPanel('race', x, cy, w) + 8
  return cy - y
end


-- ---------------------------------------------------------------------------
-- Petites commandes : interrupteur de réglage, pas à pas avec curseur, titre de panneau
-- ---------------------------------------------------------------------------

local function panelTitle(s, x, y, right)
  text('section', 14, up(L.t(s)), x, y, X.c.light)
  if right then
    local r = up(L.t(right))
    lab(right, X.cw - 14 - measure('label', 11, r), y + 2)
  end
end

-- interrupteur d'un réglage de l'app (identifiant : son libellé, comme la case ImGui)
local function settingSwitch(def, value, x, y)
  local c = X.c
  X.ui.setCursor(vec(1, scrX(x), scrY(y)))
  local clicked = X.ui.invisibleButton('###' .. def.label, bsize(34, 18))
  X.ui.drawRectFilled(vec(1, scrX(x), scrY(y)), vec(2, scrX(x + 34), scrY(y + 18)), value and c.blue or c.switchOff, 9 * X.s)
  dot(value and (x + 25) or (x + 9), y + 9, 6, value and c.knobOn or c.grey)
  if clicked then X.intents.setting = { key = def.key, value = not value } end
end

-- pas d'un réglage numérique
local function stepOf(def)
  if def.kind == 'integer' then
    local span = (def.max or 1) - (def.min or 0)
    return span > 2000 and 100 or (span > 300 and 10 or 1)
  end
  local span = (def.max or 1) - (def.min or 0)
  return span <= 1 and 0.05 or (span <= 20 and 0.5 or 1)
end

-- − curseur + d'un réglage numérique (curseur : identifiant = son libellé, Ctrl + clic pour saisir)
local function settingStepper(def, value, x, y, w)
  local stepV = stepOf(def)
  local function set(v)
    v = math.max(def.min or v, math.min(def.max or v, v))
    if def.kind == 'integer' then v = math.floor(v + 0.5) else v = math.floor(v / stepV + 0.5) * stepV end
    if v ~= value then X.intents.setting = { key = def.key, value = v } end
  end
  if button('−###dec_' .. def.key, x, y, 26, 24, nil, 15) then set((value or 0) - stepV) end
  if X.ui.slider then
    X.ui.setCursor(vec(1, scrX(x + 30), scrY(y)))
    Util.call(X.ui.setNextItemWidth, pix((w - 60) * X.s))
    local ok, nextValue, changed = Util.call(X.ui.slider, '###' .. def.label, value, def.min, def.max,
      def.kind == 'integer' and '%.0f' or '%.2f', def.kind == 'integer' and true or 1)
    if ok and changed and nextValue ~= value then X.intents.setting = { key = def.key, value = nextValue } end
  end
  if button('+###inc_' .. def.key, x + w - 26, y, 26, 24, nil, 15) then set((value or 0) + stepV) end
end

-- une ligne de réglage : libellé à gauche (revient à la ligne), commande à droite ; renvoie sa hauteur
local function settingRow(key, x, y, w, dry)
  local def = Config.byKey[key]
  if def == nil then return 0 end
  local app, c = X.app, X.c
  local ctrlW = def.kind == 'boolean' and 34 or 190
  local lh = textBox('text', 13, L.t(def.label), 0, 0, w - ctrlW - 16, c.light, true)
  local h = math.max(26, lh + 6, def.kind == 'boolean' and 0 or (NATIVE_H / X.s + 8))
  if dry then return h end
  textBox('text', 13, L.t(def.label), x, y + 3, w - ctrlW - 16, c.light)
  X.ui.setCursor(vec(1, scrX(x), scrY(y)))
  X.ui.invisibleButton('###row_' .. key, bsize(w - ctrlW - 16, h))
  tip(Config.help[key])
  local value = app.settings[key]
  if def.kind == 'boolean' then
    settingSwitch(def, value == true, x + w - 34, y + (h - 18) / 2)
  else
    settingStepper(def, value, x + w - ctrlW, y + (h - 24) / 2, ctrlW)
  end
  rect(x, y + h, x + w, y + h + 1, c.rowLine)
  return h + 1
end

-- panneau de réglages : titre, lignes ; renvoie sa hauteur
local function settingsPanel(title, right, keys, x, y, w, dry)
  local h = 40
  for _, key in ipairs(keys) do h = h + settingRow(key, 0, 0, w - 28, true) end
  h = h + 10
  if dry then return h end
  panel(x, y, x + w, y + h)
  X.cw = x + w
  panelTitle(title, x + 14, y + 12, right)
  local cy = y + 36
  for _, key in ipairs(keys) do cy = cy + settingRow(key, x + 14, cy, w - 28) end
  return h
end

-- ---------------------------------------------------------------------------
-- Onglet MÉMOIRE (planche « setups du circuit »)
-- ---------------------------------------------------------------------------

local MEM_ROWS = {
  { key = 'qualif', title = 'Qualif', sub = 'qualification' },
  { key = 'essai', title = 'Essai', sub = 'essai · journée circuit · hotlap' },
  { key = 'course', title = 'Course', sub = 'relais complet' },
}

-- une case : setup validé, figé, fichier absent ou vide ; boutons Charger, Figer / Déverrouiller (identifiants ImGui)
local function memoryCell(row, bucket, x, y, w, h)
  local app, c = X.app, X.c
  local key = row.key .. '|' .. bucket
  local id = row.key .. '_' .. bucket
  local m = app.memory and app.memory[key]
  local px, room, dry = x + 12, w - 24, h == nil
  if not dry then
    local bg = m and (m.problem and c.badBg or (m.locked and c.select or c.okBg)) or c.tile
    rect(x, y, x + w, y + h, bg)
  end
  if m == nil then
    if not dry then lab('Vide', px, y + 10, c.grey) end
    local hint = L.t(bucket == 'pluie' and 'Aucun setup validé sur piste mouillée.' or 'Aucun setup validé sur piste sèche.')
    return 40 + textBox('text', 12, hint, px, y + 28, room, c.grey, dry)
  end
  local status = m.problem and L.t(m.modified and 'Validé · fichier modifié' or 'Validé · fichier absent')
    or (L.t(m.locked and 'Figé' or 'Validé')
    .. (m.version and (' · v' .. m.version) or ''))
  local ink = m.problem and c.badInk or (m.locked and c.blueSoft or c.go)
  local cy = y + 10
  cy = cy + math.max(18, textBox('label', 11, up(status), px, cy, room, ink, dry) + 2)
  cy = cy + math.max(16, textBox('mono', 11, tostring(m.file), px, cy, room, c.soft, dry) + 3)
  if m.problem then
    cy = cy + textBox('text', 11, L.t(m.problem), px, cy, room, c.badInk, dry)
  else
    -- vos temps réels avec ce setup (meilleur tour d'AC, moyenne en course) ; sans tour roulé, le temps prévu, dit comme tel
    -- (constat de Vincent du 09/11/2026 : le tour simulé s'affichait comme « votre meilleur »)
    local race = row.key == 'course'
    local real = m.best
    if race then real = m.mean end
    local tv, sub, color
    if Util.isFinite(real) and real > 0 then
      tv, sub, color = X.U.lapTime(real), race and 'votre tour moyen' or 'meilleur · toutes séances', race and c.light or c.best
    elseif Util.isFinite(m.time) and m.time > 0 then
      tv, sub, color = X.U.lapTime(m.time), 'temps simulé · aucun tour mesuré', c.grey
    else
      tv, sub, color = '—', race and 'votre tour moyen' or 'meilleur · toutes séances', c.light
    end
    local tw, th = measure('display', 20, tv)
    if not dry then text('display', 20, tv, px, cy, color) end
    local label = up(L.t(sub))
    local sw = room - tw - 8
    if sw < 96 then
      cy = cy + th + 2
      cy = cy + textBox('label', 10, label, px, cy, room, c.grey, dry)
    else
      local sh = textBox('label', 10, label, 0, 0, sw, c.grey, true)
      local offset = math.max(0, math.floor((th - sh) / 2))
      if not dry then textBox('label', 10, label, px + tw + 8, cy + offset, sw, c.grey, false, sh) end
      cy = cy + math.max(th, sh)
    end
  end
  if dry then return math.ceil(cy - y) + 38 end
  local by = y + h - 32
  local bx = px
  if m.text then
    if button('Charger###memload_' .. id, bx, by, 96, 24, 'go', 12) then X.intents.memoryLoad = key end
    tip(X.U.LOAD_TIP)
    bx = bx + 102
  end
  local lock = m.locked and 'Déverrouiller' or 'Figer (cadenas)'
  local lockW = math.max(m.locked and 120 or 110, measure('button', 12, up(L.t(lock))) + 26)
  if button(lock .. '###memlock_' .. id, bx, by, math.min(lockW, x + w - 12 - bx), 24, nil, 12) then
    X.intents.memoryLock = { key = key, locked = not m.locked }
  end
end

local function memoryPage(x, y, w)
  local app, c = X.app, X.c
  local wide = wideAt(w)
  local d = app.discovery
  local cy = y
  cy = appMessages(app, x, cy, w)
  local intro = L.t('Setups validés ou figés') .. ' · ' .. (d and d.car and tostring(d.car.name) or '') .. ' · '
    .. (d and d.trackFiles and tostring(d.trackFiles.name) or '') .. ' · ' .. L.t('proposés à chaque visite')
  cy = cy + textBox('text', 12, intro, x, cy, w, c.soft) + 10
  -- légende
  local lx = x
  for _, it in ipairs({ { c.go, 'validé' }, { c.blue, 'figé' }, { c.dim, 'vide' } }) do
    rect(lx, cy + 3, lx + 8, cy + 11, it[1])
    lx = lx + 14 + textWidth('text', 11, L.t(it[2]), lx + 12, cy, c.grey) + 14
  end
  cy = cy + 22
  local cellH = 112
  local leftW = wide and 150 or 0
  local colW = wide and (w - leftW - 16) / 2 or w - 28
  local rows = #MEM_ROWS
  local usable = wide and colW - 8 or colW
  for _, row in ipairs(MEM_ROWS) do
    cellH = math.max(cellH, memoryCell(row, 'sec', 0, 0, usable), memoryCell(row, 'pluie', 0, 0, usable))
  end
  local h = 14 + 22 + rows * (wide and (cellH + 8) or (2 * cellH + 26 + 8)) + 6
  panel(x, cy, x + w, cy + h)
  local gy = cy + 14
  if wide then
    lab('Piste sèche', x + 14 + leftW, gy)
    lab('Piste mouillée', x + 14 + leftW + colW + 8, gy)
  end
  gy = gy + 22
  for _, row in ipairs(MEM_ROWS) do
    if wide then
      text('button', 16, up(L.t(row.title)), x + 14, gy + 8, c.light)
      textBox('text', 11, L.t(row.sub), x + 14, gy + 30, leftW - 20, c.grey)
      memoryCell(row, 'sec', x + 14 + leftW, gy, colW - 8, cellH)
      memoryCell(row, 'pluie', x + 14 + leftW + colW, gy, colW - 8, cellH)
      gy = gy + cellH + 8
    else
      text('button', 15, up(L.t(row.title)) .. '  ·  ' .. L.t(row.sub), x + 14, gy, c.light)
      gy = gy + 22
      memoryCell(row, 'sec', x + 14, gy, colW, cellH)
      memoryCell(row, 'pluie', x + 14, gy + cellH + 4, colW, cellH)
      gy = gy + 2 * cellH + 12
    end
  end
  cy = cy + h + 8
  -- pied : conditions du chargement, suivi, rangement des fichiers
  local parts, follow, followColor = loadState('')
  if parts then
    local fx = x + textWidth('text', 11, L.t('Charger') .. L.t(' : '), x, cy, c.grey) + 4
    local cw, ch = conditions(parts, fx, cy, x + w - fx)
    local note = L.t('1 clic · copie de sauvegarde avant si besoin')
    if fx + cw + 8 + measure('text', 11, note) <= x + w then
      text('text', 11, note, fx + cw + 8, cy, c.grey)
      cy = cy + ch + 5
    else
      text('text', 11, fitted('text', 11, note, w), x, cy + ch + 2, c.grey)
      cy = cy + ch + 20
    end
  end
  if app.loadWhere == 'memory' then
    local _, f2, fc2 = loadState(app.lastLoadKind or 'quali')
    follow, followColor = follow or f2, followColor or fc2
  end
  if follow then
    cy = cy + textBox('text', 12, follow, x, cy, w, followColor or c.grey) + 6
  end
  local waiting = app.fileOps and #app.fileOps or 0
  if waiting > 0 then
    text('text', 11, L.f('%s fichier(s) à ranger › Corbeille, voiture arrêtée', waiting), x, cy, c.grey)
    cy = cy + 18
  end
  return cy - y
end

-- ---------------------------------------------------------------------------
-- Onglet MESURE (planche « tours & calibration »)
-- ---------------------------------------------------------------------------

local function measurePage(x, y, w)
  local app, c = X.app, X.c
  local wide = wideAt(w)
  local rec, d = app.recorder, app.discovery
  local cy = y
  cy = appMessages(app, x, cy, w)
  if app.storeNote then cy = cy + messageBar(L.t(app.storeNote), x, cy, w, 'warn') + 8 end
  local bucket = bucketOf(app)
  local last = rec and rec.laps.last
  local cal = app.calibration
  local cr = cal and (cal.result or cal.previous)
  local calText, calColor = '—', c.grey
  if cal and cal.state == 'running' then
    calText, calColor = 'en cours', c.warn
  elseif cal and cal.state == 'failed' then
    calText, calColor = 'en échec', c.danger
  elseif cr then
    calText, calColor = cr.usable and 'utilisable' or 'non utilisée', cr.usable and c.go or c.warn
  end
  local ownTime = d and X.U.realTime(X.U.realLaps(app, familyNow(app), bucket), 'quali') or nil
  -- tuiles
  local cols = wide and 4 or 2
  local tw = (w - 8 * (cols - 1)) / cols
  local tiles = {
    { last and (last.valid and 'Dernier tour · valide' or 'Dernier tour · rejeté') or 'Dernier tour',
      last and X.U.lapTime(last.time) or '—', last and (last.valid and c.go or c.warn) or c.light },
    { 'Meilleur · séance', ownTime and X.U.lapTime(ownTime) or '—', ownTime and c.best or c.light },
    { 'Tours enregistrés', tostring(rec and rec.finished or 0), c.light },
    { 'Calibration', up(L.t(calText)), calColor },
  }
  for i, it in ipairs(tiles) do
    local col, row = (i - 1) % cols, math.floor((i - 1) / cols)
    local tx, ty = x + col * (tw + 8), cy + row * 70
    panel(tx, ty, tx + tw, ty + 62)
    lab(it[1], tx + 12, ty + 10)
    text('display', 24, it[2], tx + 12, ty + 26, it[3])
  end
  cy = cy + math.ceil(#tiles / cols) * 70 + 4
  -- enregistrement en cours, dernier tour rejeté
  if rec then
    local s
    if rec.state == 'enregistrement' then
      s = L.f('Enregistrement du tour en cours : %s points', hold('rec_n', rec.n, 15)) .. (rec.invalid and (' · ' .. L.t('sera rejeté : ')
        .. L.t(tostring(rec.invalid))) or '')
    else
      s = L.t('Enregistrement : en attente du prochain passage de la ligne.')
    end
    cy = cy + messageBar(s, x, cy, w, rec.invalid and 'warn' or 'info') + 8
    if last and not last.valid then
      cy = cy + messageBar(L.t('Dernier tour : ') .. X.U.lapTime(last.time) .. ' — ' .. L.t('rejeté : ') .. L.t(tostring(last.reason)),
        x, cy, w, 'warn') + 8
    end
  end
  -- meilleur tour par setup (réel, prévu) | facteurs du modèle
  local list = {}
  for signature, known in pairs(app.knownSetups or {}) do
    for _, state in ipairs({ 'sec', 'pluie' }) do
      local best = rec and rec.laps.best[state == 'pluie' and (tostring(signature) .. '#pluie') or signature]
      if best then list[#list + 1] = { label = L.t(tostring(known.label)), wet = state == 'pluie', time = best.time,
        predicted = state == 'sec' and known.predicted or nil } end
    end
  end
  table.sort(list, function(a, b) return a.time < b.time end)
  local leftW = wide and math.floor((w - 8) * 0.55) or w
  local rightW = wide and (w - 8 - leftW) or w
  local hl = 40 + math.max(1, #list) * 24 + 10
  local hr = cr and (40 + #X.U.FACTOR_ORDER * 24 + 30) or 0
  local function bestPanel(px, py, pw)
    panel(px, py, px + pw, py + hl)
    X.cw = px + pw
    panelTitle('Meilleur tour par setup', px + 14, py + 12, 'réel · prévu')
    local ry = py + 38
    if #list == 0 then text('text', 12, L.t('Aucun tour valide pour l\'instant.'), px + 14, ry, c.grey) end
    for _, it in ipairs(list) do
      local name = it.label .. (it.wet and (' · ' .. L.t('mouillée')) or '')
      text('text', 12, fitted('text', 12, name, pw - 28 - 150), px + 14, ry + 3, c.light)
      local rt = X.U.lapTime(it.time)
      text('mono', 11, rt, px + pw - 14 - 150, ry + 4, c.light)
      text('mono', 11, it.predicted and X.U.lapTime(it.predicted) or '—', px + pw - 14 - 70, ry + 4, c.grey)
      rect(px + 14, ry + 22, px + pw - 14, ry + 23, c.rowLine)
      ry = ry + 24
    end
  end
  local function factorsPanel(px, py, pw)
    panel(px, py, px + pw, py + hr)
    X.cw = px + pw
    -- 1.5.11 : chaque jauge va d'une borne de calibration à l'autre (K.calibBounds), repère à 1,00 (avant : 0,90 à 1,10
    -- pour tous, un facteur à 0,78 paraissait collé à 0,90)
    panelTitle('Facteurs du modèle', px + 14, py + 12, L.t('bornes de calibration · repère à 1,00'))
    local ry = py + 38
    for _, key in ipairs(X.U.FACTOR_ORDER) do
      local v = cr.factors[key]
      local state = cr.atBound[key] and 'En butée' or (cr.identified[key] and 'Identifié' or 'Non identifié')
      local sc = cr.atBound[key] and c.warn or (cr.identified[key] and c.go or c.grey)
      text('text', 12, fitted('text', 12, L.t(X.U.FACTOR_LABELS[key]), 90), px + 14, ry + 2, c.light)
      local bx, bw = px + 110, pw - 110 - 14 - 140
      rect(bx, ry + 7, bx + bw, ry + 13, c.trackBg)
      local bounds = K.calibBounds[key] or { 0.9, 1.1 }
      local lo, hi = bounds[1], math.max(bounds[1] + 1e-6, bounds[2])
      local mid = bx + bw * Util.clamp((1 - lo) / (hi - lo), 0, 1)
      rect(mid, ry + 4, mid + 1, ry + 16, c.dim)
      local f = Util.clamp(((v or 1) - lo) / (hi - lo), 0, 1)
      dot(bx + f * bw, ry + 10, 4, sc)
      text('mono', 11, Util.fmt(v, 3), bx + bw + 10, ry + 3, c.light)
      text('section', 11, up(L.t(state)), px + pw - 14 - measure('section', 11, up(L.t(state))), ry + 4, sc)
      ry = ry + 24
    end
    local d2 = app.discovery
    local index = d2 and d2.compoundIndex or -1
    local current = d2 and app.calibrations and app.calibrations[bucket == 'pluie' and (tostring(index) .. '#pluie') or index]
    if current and current.result and current.result.stored then
      text('text', 11, fitted('text', 11, L.t('Reprise d\'une séance précédente.'), pw - 28), px + 14, ry + 4, c.grey)
    end
  end
  if wide and hr > 0 then
    bestPanel(x, cy, leftW)
    factorsPanel(x + leftW + 8, cy, rightW)
    cy = cy + math.max(hl, hr) + 8
  else
    bestPanel(x, cy, w)
    cy = cy + hl + 8
    if hr > 0 then
      factorsPanel(x, cy, w)
      cy = cy + hr + 8
    end
  end
  -- validation du gain réel
  for _, kind in ipairs({ 'quali', 'race' }) do
    local v = app.validations and app.validations[kind]
    if v and v.state == 'done' then
      local s, status = X.U.validationText(v)
      s = 'Setup ' .. X.U.KIND[kind].name .. ' — ' .. s .. ' ; carburant ' .. Util.fmt(v.fuelO, 1) .. ' L contre '
        .. Util.fmt(v.fuelP, 1) .. ' L, pris en compte' .. (v.calibrated and '' or ' ; modèle non calibré')
      cy = cy + messageBar(L.t(s), x, cy, w, status == 'available' and 'go' or 'warn') + 8
    end
  end
  -- tours de calibration
  if cr and cr.runs and #cr.runs > 0 then
    local hh = 40 + #cr.runs * 24 + 8
    panel(x, cy, x + w, cy + hh)
    X.cw = x + w
    panelTitle('Tours de calibration', x + 14, cy + 12, L.f('écart de temps · seuil %s %% · profil · seuil %s %%',
      Util.fmt(K.calibMaxTimeError * 100, 0), Util.fmt(K.calibMaxRms * 100, 0)))
    local ry = cy + 38
    for _, one in ipairs(cr.runs) do
      local okT, okR = one.timeError <= K.calibMaxTimeError, one.rms <= K.calibMaxRms
      text('text', 12, fitted('text', 12, L.t(tostring(one.label)), 140), x + 14, ry + 2, c.light)
      text('mono', 11, Util.fmt(one.timeError * 100, 2) .. '%', x + 170, ry + 3, okT and c.go or c.warn)
      text('mono', 11, Util.fmt(one.rms * 100, 1) .. '%', x + 250, ry + 3, okR and c.go or c.warn)
      text('text', 11, fitted('text', 11, L.f('idéal %s s plus rapide', Util.fmt(one.measuredTime - one.idealTime, 2)), w - 340),
        x + 330, ry + 3, c.grey)
      ry = ry + 24
    end
    cy = cy + hh + 8
  end
  -- mesure seule (données de la voiture illisibles)
  local mo = app.measureOnly
  if mo then
    local s = L.t('Mode mesure uniquement (§9.4) : données de la voiture illisibles, modèle estimé sur le tour.')
    if mo.reason then s = s .. ' ' .. L.t('Estimation : ') .. L.t(tostring(mo.reason)) end
    cy = cy + messageBar(s, x, cy, w, 'warn') + 8
  end
  if cal and cal.state == 'failed' then
    cy = cy + messageBar(L.t('Calibration en échec : ') .. L.t(tostring(cal.error)), x, cy, w, 'error') + 8
  end
  -- actions
  local bx = x
  if last then
    if button('Calibrer maintenant', bx, cy, 170, 30, 'primary', 13) then X.intents.calibrate = true end
    bx = bx + 178
    if button('Copier le tour enregistré', bx, cy, 210, 30, nil, 13) then X.intents.copyLap = true end
    tip('Copie le tour (temps, profil, setup) dans le presse-papiers, à coller dans la conversation de développement.')
    bx = bx + 218
  end
  local def = Config.byKey.calibrationAuto
  -- fenêtre étroite : l'interrupteur passe à la ligne (1.5.11 : sous 485 px environ, il sortait de la zone visible)
  if def and bx > x and x + w - bx < 260 then
    bx = x
    cy = cy + 38
  end
  if def then
    local sw = textWidth('text', 12, fitted('text', 12, L.t('Calibration automatique après chaque tour valide'), x + w - bx - 50), bx,
      cy + 7, c.soft)
    settingSwitch(def, app.settings.calibrationAuto == true, bx + sw + 10, cy + 6)
  end
  cy = cy + 40
  return cy - y
end

-- ---------------------------------------------------------------------------
-- Onglet RÉGLAGES (planche « app & prise en compte »)
-- ---------------------------------------------------------------------------

local function setupStatusPanel(x, y, w)
  local app, c = X.app, X.c
  local d = app.discovery
  if not (d and d.space) then return 0 end
  local summary = SetupSpace.summary(d.space)
  local rows, optimized = summary.rows, summary.optimized
  local extra = 2
  -- repliable (fermé par défaut) : l'en-tête seul, ou le tableau entier
  local open = app.ui.setupStatusOpen == true
  local h = open and (40 + 22 + (#rows + extra) * 22 + 12) or 40
  panel(x, y, x + w, y + h)
  X.cw = x + w
  X.ui.setCursor(vec(1, scrX(x), scrY(y)))
  if X.ui.invisibleButton('###setup_status_toggle', bsize(w, 38)) then app.ui.setupStatusOpen = not open end
  local hot = hovered()
  tip(open and 'Replier le tableau.' or 'Déplier : le statut de chaque réglage du setup, sur piste sèche et mouillée.')
  local ink = hot and c.light or c.soft
  if open then
    line(x + 14, y + 17, x + 18.5, y + 21.5, ink, 1.6)
    line(x + 18.5, y + 21.5, x + 23, y + 17, ink, 1.6)
  else
    line(x + 16.5, y + 14.5, x + 21, y + 19, ink, 1.6)
    line(x + 21, y + 19, x + 16.5, y + 23.5, ink, 1.6)
  end
  local s = L.f('%s optimisés · %s conservés', optimized, #rows - optimized)
  panelTitle('Réglages du setup', x + 30, y + 12)
  text('text', 12, s, x + w - 14 - measure('text', 12, s), y + 12, c.grey)
  if not open then return h end
  local c1, c2 = x + w - 14 - 230, x + w - 14 - 110
  local ry = y + 38
  lab('Réglage', x + 14, ry)
  lab('Sec', c1, ry)
  lab('Pluie', c2, ry)
  ry = ry + 22
  local function line(label, status, statusColor, wet, wetColor, tipText, idx)
    X.ui.setCursor(vec(1, scrX(x + 14), scrY(ry)))
    X.ui.invisibleButton('###status_' .. idx, bsize(w - 28, 20))
    tip(tipText)
    text('text', 12, fitted('text', 12, label, c1 - x - 24), x + 14, ry + 2, c.light)
    text('section', 11, up(L.t(status)), c1, ry + 3, statusColor)
    text('section', 11, up(L.t(wet)), c2, ry + 3, wetColor)
    rect(x + 14, ry + 21, x + w - 14, ry + 22, c.rowLine)
    ry = ry + 22
  end
  for i, row in ipairs(rows) do
    local st = row.status
    local sc = st == 'optimisé' and c.go or ((row.detail and (row.detail:find('rugosité', 1, true)
      or row.detail:find('repère de hauteur', 1, true))) and c.warn or c.grey)
    local ws = row.wetShort or '—'
    local wc = ws == 'modélisé' and c.go or (ws == 'règle' and c.blueSoft or c.grey)
    line(L.t(row.label), st, sc, ws, wc, L.t(row.detail) .. ' (' .. table.concat(row.names, ', ') .. ')', i)
  end
  line(L.t('Composé de pneus'), 'choisi', c.go, 'modélisé', c.go, 'D18 : composés secs comparés', #rows + 1)
  line(L.t('Aides (antipatinage, ABS)'), 'conservé', c.grey, 'règle', c.blueSoft, 'Aides au pilote, non modélisées.', #rows + 2)
  return h
end

local function settingsPage(x, y, w)
  local app, c = X.app, X.c
  local wide = wideAt(w)
  local cy = y
  cy = appMessages(app, x, cy, w)
  -- langue
  -- langues (décision de Vincent du 23/12/2026 : anglais, français, espagnol, italien, allemand) : boutons à la ligne
  -- quand la fenêtre est étroite
  lab('Langue', x, cy + 8)
  local per = math.max(1, math.floor((w - 90 + 8) / 128))
  local row = 0
  for i, code in ipairs(L.LANGS) do
    local col = (i - 1) % per
    if i > 1 and col == 0 then row = row + 1 end
    local on = app.settings.language == code
    if button(L.NAMES[code] .. '###lang_' .. code, x + 90 + col * 128, cy + row * 36, 120, 28, on and 'primary' or nil, 13) then
      X.intents.setting = { key = 'language', value = code }
    end
    tip(Config.help.language)
  end
  cy = cy + 40 + row * 36
  -- traduction faite par IA : une ligne discrète, dans la langue choisie
  if Config.machineLanguages[app.settings.language] then
    cy = cy - 4 + textBox('text', 12, L.t(Config.languageMachine), x + 90, cy - 4, w - 90, c.grey) + 8
  end
  local half = wide and math.floor((w - 8) / 2) or w
  local proposal = { 'refineInstantFirst', 'refineMinLaps', 'refineMinMinutes', 'refineLaps' }
  local compute = { 'optBudgetEvalsQ', 'optBudgetEvalsC' }
  -- affichage (17/12/2026) : taille du texte de la fenêtre et taille de l'overlay
  local display = { 'textScale', 'overlayScale' }
  local strategy = { 'perfStab', 'fuelMarginPct', 'fuelQualiLaps', 'drsTrafficPct', 'driverMarginPct', 'compoundChoice',
    'wetAidLevels', 'calibrationAuto', 'updateCheck', 'onlineActive' }
  -- AdvancedIA (1.5.12) : réglage affiché seulement s'il est installé
  if X.U.companionShown(app) then strategy[#strategy + 1] = 'companionUse' end
  local estimate = X.U.estimateSeconds(app, app.settings.optBudgetEvalsQ, X.U.KIND.quali.lapsPerEval, 'quali')
  local dur = estimate and (L.t(app.settings.optBudgetEvalsQ .. X.U.KIND.quali.unit)
    .. L.t((X.U.durationText(estimate, K.computeTargetQ, X.U.slowFrames(app))))) or nil
  if wide then
    local h1 = settingsPanel('Quand SetupLab propose', 'setup en piste', proposal, 0, 0, half, true)
    local h2 = settingsPanel('Calcul', nil, compute, 0, 0, half, true)
    local h3 = settingsPanel('Stratégie', 'gardés d\'une séance à l\'autre', strategy, 0, 0, w - half - 8, true)
    local h4 = settingsPanel('Affichage', nil, display, 0, 0, half, true)
    settingsPanel('Quand SetupLab propose', 'setup en piste', proposal, x, cy, half)
    settingsPanel('Calcul', nil, compute, x, cy + h1 + 8, half)
    local y4 = cy + h1 + 8 + h2 + 8
    if dur then
      local dh = textBox('text', 11, dur, x + 14, y4 - 10, half - 28, c.grey)
      y4 = y4 + math.ceil(dh) + 2
    end
    settingsPanel('Affichage', nil, display, x, y4, half)
    settingsPanel('Stratégie', 'gardés d\'une séance à l\'autre', strategy, x + half + 8, cy, w - half - 8)
    cy = math.max(y4 + h4, cy + h3) + 8
  else
    cy = cy + settingsPanel('Quand SetupLab propose', 'setup en piste', proposal, x, cy, w) + 8
    cy = cy + settingsPanel('Calcul', nil, compute, x, cy, w) + 8
    if dur then
      cy = cy + math.ceil(textBox('text', 11, dur, x, cy - 4, w, c.grey)) + 2
    end
    cy = cy + settingsPanel('Affichage', nil, display, x, cy, w) + 8
    cy = cy + settingsPanel('Stratégie', 'gardés d\'une séance à l\'autre', strategy, x, cy, w) + 8
  end
  local hs = setupStatusPanel(x, cy, w)
  if hs > 0 then cy = cy + hs + 8 end
  if app.ui.setupStatusOpen then text('text', 11, L.t('Survol d\'une ligne : la raison de son statut.'), x, cy, c.grey) end
  return cy + 18 - y
end

-- ---------------------------------------------------------------------------
-- Fenêtre principale
-- ---------------------------------------------------------------------------


-- ---------------------------------------------------------------------------
-- Onglet DIAGNOSTIC (planche « capacités CSP »)
-- ---------------------------------------------------------------------------

local CAP_WORDS = { available = 'Disponible', pending = 'À confirmer', unavailable = 'Indisponible', na = 'Sans objet' }

local function diagPage(x, y, w)
  local app, c = X.app, X.c
  local d = app.discovery
  local cy = y
  cy = appMessages(app, x, cy, w)
  local colors = { available = c.go, pending = c.warn, unavailable = c.danger, na = c.grey }
  if d and d.caps then
    local counts = d.caps.counts or X.U.capsCounts(d.caps)
    local cols = wideAt(w) and 4 or 2
    local tw = (w - 8 * (cols - 1)) / cols
    local list = { { 'Disponibles', counts.available, c.go }, { 'À confirmer', counts.pending, c.warn },
      { 'Indisponibles', counts.unavailable, c.danger }, { 'Sans objet', counts.na, c.grey } }
    for i, it in ipairs(list) do
      local col, row = (i - 1) % cols, math.floor((i - 1) / cols)
      local tx, ty = x + col * (tw + 8), cy + row * 64
      panel(tx, ty, tx + tw, ty + 56)
      lab(it[1], tx + 12, ty + 10, it[3])
      text('display', 24, tostring(it[2]), tx + 12, ty + 24, c.light)
    end
    cy = cy + math.ceil(#list / cols) * 64 + 4
    -- capacités, une par ligne : nom, détail, état (détail au survol s'il est coupé)
    local rows = d.caps.list
    local h = 40 + #rows * 24 + 10
    panel(x, cy, x + w, cy + h)
    X.cw = x + w
    panelTitle('Capacités · découverte J0', x + 14, cy + 12)
    local ry = cy + 38
    local nameW = math.min(230, (w - 28) * 0.38)
    for i, entry in ipairs(rows) do
      X.ui.setCursor(vec(1, scrX(x + 14), scrY(ry)))
      X.ui.invisibleButton('###cap_' .. i, bsize(w - 28, 22))
      tip2(entry.label, entry.detail ~= '' and entry.detail or nil)
      text('text', 12, fitted('text', 12, L.t(entry.label), nameW - 8), x + 14, ry + 3, c.light)
      local st = up(L.t(CAP_WORDS[entry.status] or entry.status))
      local sw = measure('section', 11, st)
      text('mono', 11, fitted('mono', 11, L.t(entry.detail or ''), w - 28 - nameW - sw - 20), x + 14 + nameW, ry + 4, c.grey)
      text('section', 11, st, x + w - 14 - sw, ry + 4, colors[entry.status] or c.grey)
      rect(x + 14, ry + 23, x + w - 14, ry + 24, c.rowLine)
      ry = ry + 24
    end
    cy = cy + h + 8
  else
    cy = cy + messageBar(L.t('Capacités : sondage en attente.'), x, cy, w, 'info') + 8
  end
  -- actions (mêmes libellés que les contrôles ImGui)
  local bx = x
  local actions = { { 'Copier le rapport J0', function() X.intents.copyReport = true end, 'primary',
    'Le rapport J0 se colle tel quel dans la conversation de développement. À faire de préférence depuis l\'écran de setup, '
      .. 'voiture aux stands.' },
    { 'Relancer la découverte', function() X.intents.rediscover = true end },
    { 'Enregistrer une copie du setup actuel', function() X.intents.saveCopy = true end, nil,
      'Test d\'écriture : un nouveau fichier, copie exacte du setup actuel, sans rien modifier ni écraser.' } }
  -- audit F06 : mémoire d'un format inconnu ou plus récent, gardée intacte ; repartir à vide seulement sur ce clic
  if app.store and app.store.status == 'incompatible' then
    actions[#actions + 1] = { 'Repartir d\'une mémoire vide', function() X.intents.storeReset = true end, nil,
      'La mémoire de SetupLab vient d\'une version plus récente ou est illisible : elle est gardée telle quelle et rien '
        .. 'n\'est enregistré. Ce bouton la remplace par une mémoire vide ; vos fichiers de setup ne sont pas touchés.' }
  end
  for _, a in ipairs(actions) do
    local vis = up(L.t(a[1]))
    local bw = measure('button', 13, vis) + 34
    if bx + bw > x + w then
      bx = x
      cy = cy + 36
    end
    if button(a[1], bx, cy, bw, 30, a[3], 13) then a[2]() end
    tip(a[4])
    bx = bx + bw + 8
  end
  cy = cy + 40
  local test = app.writeTest
  local ts = test and (test.ok and (L.t('Test d\'écriture réussi : ') .. tostring(test.path))
    or (L.t('Test d\'écriture en échec : ') .. L.t(tostring(test.reason)))) or L.t('Écriture non testée.')
  dot(x + 4, cy + 7, 3.5, test and (test.ok and c.go or c.danger) or c.dim)
  cy = cy + textBox('text', 12, ts, x + 14, cy, w - 14, test and (test.ok and c.light or c.badInk) or c.grey) + 6
  local theme = L.t('Thème de l\'interface : ' .. tostring(X.U.skinStatus or 'non évalué')
    .. (X.S.fontDir and ' ; polices de l\'app' or ' ; polices absentes : Segoe UI'))
  cy = cy + textBox('text', 12, theme, x, cy, w, c.grey) + 4
  cy = cy + textBox('mono', 11, Config.appName .. ' ' .. Config.version .. ' — ' .. L.t('jalon') .. ' ' .. L.t(Config.milestone), x, cy,
    w, c.grey) + 8
  return cy - y
end

-- ---------------------------------------------------------------------------
-- Onglet AIDE (planche « le principe »)
-- ---------------------------------------------------------------------------

local HELP_STEPS = {
  { 'Au stand', 'Départ', 'Votre setup actuel, celui par défaut de la voiture, ou votre référence validée sur ce circuit. Le choix '
    .. 'active SetupLab.' },
  { 'En piste', 'Rouler', 'Après le minimum de tours propres et de minutes, SetupLab a ce qu\'il faut. Il continue d\'analyser : la '
    .. 'version est prête au retour au stand.' },
  { 'Au stand', 'Essayer', '« Essayer vN » met la version dans la voiture, en un clic. Roulez avec : rien n\'est gardé avant '
    .. '« Valider ».' },
  { 'Au stand', 'Valider', '« Valider vN » la garde ; refusez un réglage précis ligne par ligne. Elle devient votre référence : '
    .. 'SetupLab repart d\'elle.' },
}
local HELP_MORE = {
  { 'Course', 'Après un setup de qualif SetupLab (au moins une v1), monté dans la voiture. Saisissez seulement le nombre de tours : '
    .. 'carburant, usure, relais et trafic suivent.' },
  { 'Pendant une course', 'Sur la grille : « SetupLab Track » (barre d\'apps CSP), onglet COURSE, « Affiner pendant la course ». '
    .. 'SetupLab part du setup en place et analyse vos tours, trafic compris ; il propose le setup à l\'arrivée, pour la '
    .. 'prochaine course.' },
  { 'Overlay en jeu', '« SetupLab Overlay » (barre d\'apps CSP) : en roulant, mieux ou moins bien que le setup d\'avant sur vos '
    .. 'tours, et les réglages qui ont changé.' },
  { 'Fichiers', Config.cleanupHelp },
}

-- Section « WHK Racing » (2.0.5, demande de Vincent du 06/12/2026) : contenu commun aux applications WHK Racing, dans
-- les couleurs et les formes du thème de SetupLab ; en bas de l'onglet AIDE seulement, jamais en piste ni dans l'overlay,
-- rien qui s'ouvre seul. Liens par l'intention openURL (navigateur ouvert par SetupLab.lua, voiture arrêtée).
local WHK_TEXT = 'Toutes les applications WHK Racing sont gratuites et le resteront. Aidez-nous à continuer de les '
  .. 'développer, de les améliorer et d\'accompagner vos courses.'

-- cœur dessiné (les polices de l'app n'ont pas ♥) : deux disques et une pointe ; (cx, cy) : milieu, r : demi-largeur
local function heart(cx, cy, r, color)
  dot(cx - r * 0.5, cy - r * 0.3, r * 0.56, color)
  dot(cx + r * 0.5, cy - r * 0.3, r * 0.56, color)
  X.S.quad(scrX(cx - r * 1.04), scrY(cy - r * 0.15), scrX(cx + r * 1.04), scrY(cy - r * 0.15), scrX(cx), scrY(cy + r),
    scrX(cx), scrY(cy + r), color)
end

-- petit drapeau au trait : mât, puis toile
local function flag(x, y, color)
  line(x, y, x, y + 14, color, 1.6)
  X.S.quad(scrX(x + 1), scrY(y), scrX(x + 11), scrY(y + 2), scrX(x + 11), scrY(y + 8), scrX(x + 1), scrY(y + 6), color)
end

local WHK_TILE_H = 38

-- renvoie la hauteur du panneau
local function whkPanel(x, y, w)
  local c = X.c
  local pw = w - 28
  local intro = L.t(WHK_TEXT)
  local th = textBox('text', 13, intro, 0, 0, pw, c.soft, true)
  local apps = Config.whk.apps
  local cols = (wideAt(w)) and #apps or 1
  local tilesH = math.ceil(#apps / cols) * (WHK_TILE_H + 6) - 6
  local h = 139 + th + 14 + 36 + 8 + 32 + 14 + 16 + 10 + tilesH + 14
  panel(x, y, x + w, y + h)
  -- logo, titre en couleur d'accent, devise
  Util.call(X.ui.drawImage, 'whk_racing.png', vec(1, scrX(x + 14), scrY(y + 14)), vec(2, scrX(x + 14 + 72), scrY(y + 14 + 72)))
  local tx = x + 14 + 72 + 14
  text('display', 28, 'WHK RACING', tx, y + 24, c.blue)
  -- devise sur deux lignes au plus (fenêtre étroite), sous le titre, au-dessus du filet
  textBox('text', 13, L.t('Conçu par un pilote virtuel, pour les pilotes virtuels.'), tx, y + 60, x + w - 14 - tx, c.soft)
  rect(x + 14, y + 100, x + w - 14, y + 101, c.line)
  text('section', 15, L.t('Nos applications gratuites vous plaisent ?'), x + 14, y + 115, c.light)
  textBox('text', 13, intro, x + 14, y + 139, pw, c.soft)
  local cy = y + 139 + th + 14
  -- bouton principal plein, cœur devant le libellé (même taille de texte que button())
  local label = up(L.t('Soutenir WHK Racing sur Patreon'))
  local pad = '     '
  local size = 14
  if measure('button', size, pad .. label) > pw - 24 then size = 12 end
  local shown = fitted('button', size, pad .. label, pw - 24)
  if button('Soutenir WHK Racing sur Patreon###whk_patreon', x + 14, cy, pw, 36, 'primary', size, nil, shown) then
    X.intents.openURL = Config.whk.patreon
  end
  tip('Ouvre la page Patreon de WHK Racing dans votre navigateur.')
  local fw = measure('button', size, shown)
  local spaceW = fw - measure('button', size, (shown:gsub('^ +', '')))
  heart(x + 14 + (pw - fw) / 2 + spaceW / 2 - 1, cy + 17, 5.5, c.dark)
  cy = cy + 36 + 8
  -- bouton secondaire au contour, même adresse
  if button('Rejoindre gratuitement · Suivre le développement###whk_join', x + 14, cy, pw, 32, 'outline', 13) then
    X.intents.openURL = Config.whk.patreon
  end
  tip('Ouvre la page Patreon de WHK Racing dans votre navigateur.')
  cy = cy + 32 + 14
  local disc = L.t('Découvrez nos autres applications')
  local dw = measure('text', 12, disc)
  text('text', 12, disc, x + (w - dw) / 2, cy, c.grey)
  cy = cy + 16 + 10
  -- tuiles : drapeau et nom ; celle de SetupLab sans lien, marquée « cette app »
  local tw = (pw - 8 * (cols - 1)) / cols
  for i, a in ipairs(apps) do
    local col, row = (i - 1) % cols, math.floor((i - 1) / cols)
    local bx, by = x + 14 + col * (tw + 8), cy + row * (WHK_TILE_H + 6)
    local hot = false
    if a.url and not a.current then
      X.ui.setCursor(vec(1, scrX(bx), scrY(by)))
      if X.ui.invisibleButton('###whk_app_' .. a.name, bsize(tw, WHK_TILE_H)) then X.intents.openURL = a.url end
      hot = hovered()
      tip('Ouvre sa page Overtake dans votre navigateur.')
    end
    slanted(bx, by, bx + tw, by + WHK_TILE_H, 9, hot and c.controlHover or c.control)
    flag(bx + 20, by + 12, c.blue)
    local mark = a.current and up(L.t('cette app')) or nil
    local mw = mark and (measure('label', 11, mark) + 12) or 0
    text('section', 15, fitted('section', 15, a.name, tw - 40 - 18 - mw), bx + 40, by + 10, c.light)
    if mark then text('label', 11, mark, bx + tw - 18 - measure('label', 11, mark), by + 14, c.grey) end
  end
  return h
end

local function helpPage(x, y, w)
  local c = X.c
  local wide = wideAt(w)
  local cy = y
  -- le principe
  -- colonne du titre à sa largeur mesurée (16/12/2026 : « LE PRINCIPE » passait sous le texte, colonne fixe de 150 px)
  local t1, t2 = up(L.t('Le')) .. ' ', up(L.t('principe'))
  local titleW = math.max(150, pix(measure('display', 34, t1) + measure('display', 34, t2)) + 4)
  local introW = wide and (w - 12 - 76 - 14 - titleW - 14 - 18) or (w - 28)
  local p1 = L.t('SetupLab calcule un setup pour la voiture et le circuit, puis l\'affine avec vos tours : il apprend votre '
    .. 'pilotage et propose des versions successives (v1, v2, v3…).')
  local p2 = L.t('Rien n\'est enregistré sans votre accord. Le setup de la voiture ne change que sur votre confirmation, au stand.')
  local th = textBox('text', 13, p1, 0, 0, introW, c.light, true) + 6 + textBox('text', 13, p2, 0, 0, introW, c.soft, true)
  local h = wide and math.max(100, th + 24) or (76 + 12 + th + 24)
  panel(x, cy, x + w, cy + h)
  Util.call(X.ui.drawImage, 'logo.png', vec(1, scrX(x + 12), scrY(cy + 12)), vec(2, scrX(x + 12 + 76), scrY(cy + 12 + 76)))
  local tx = x + 12 + 76 + 14
  local ty = wide and (cy + (h - 36) / 2) or (cy + 30)
  local lw = textWidth('display', 34, t1, tx, ty, c.light)
  text('display', 34, t2, tx + lw, ty, c.blue)
  local sx0 = wide and (tx + titleW + 14) or (x + 14)
  local py = wide and (cy + 12) or (cy + 12 + 76 + 12)
  if wide then rect(sx0, cy + 12, sx0 + 1, cy + h - 12, c.line) end
  local qx = wide and (sx0 + 18) or sx0
  local hh = textBox('text', 13, p1, qx, py, introW, c.light)
  textBox('text', 13, p2, qx, py + hh + 6, introW, c.soft)
  cy = cy + h + 8
  -- les 4 étapes
  local cols = wide and 4 or 2
  local sw = (w - 6 * (cols - 1)) / cols
  -- Sur certaines installations, DirectWrite substitue Segoe UI à Barlow Condensed.
  -- La hauteur du chiffre et du titre doit alors suivre la police sélectionnée.
  local titleY = 48
  for i = 1, #HELP_STEPS do
    local _, height = measure('display', 44, tostring(i))
    titleY = math.max(titleY, 8 + height)
  end
  local bodyY = titleY + 24
  for _, s in ipairs(HELP_STEPS) do
    local height = textBox('button', 20, up(L.t(s[2])), 0, 0, sw - 26, nil, true)
    bodyY = math.max(bodyY, titleY + height + 2)
  end
  local stepH = 0
  for _, s in ipairs(HELP_STEPS) do
    stepH = math.max(stepH, bodyY + textBox('text', 12, L.t(s[3]), 0, 0, sw - 26, c.soft, true) + 10)
  end
  for i, s in ipairs(HELP_STEPS) do
    local col, row = (i - 1) % cols, math.floor((i - 1) / cols)
    local sx, sy = x + col * (sw + 6), cy + row * (stepH + 6)
    panel(sx, sy, sx + sw, sy + stepH, i == 4 and c.helpLast or c.panel)
    text('display', 44, tostring(i), sx + 13, sy + 6, c.blue)
    local ls = up(L.t(s[1]))
    lab(s[1], sx + sw - 13 - measure('label', 11, ls), sy + 30, c.blueSoft)
    textBox('button', 20, up(L.t(s[2])), sx + 13, sy + titleY, sw - 26, c.light)
    textBox('text', 12, L.t(s[3]), sx + 13, sy + bodyY, sw - 26, c.soft)
  end
  cy = cy + math.ceil(#HELP_STEPS / cols) * (stepH + 6) + 2
  -- course, overlay, fichiers
  local cols2 = wide and 3 or 1
  local mw = (w - 6 * (cols2 - 1)) / cols2
  local moreH = 0
  for _, s in ipairs(HELP_MORE) do moreH = math.max(moreH, 40 + textBox('text', 12, L.t(s[2]), 0, 0, mw - 26, c.soft, true)) end
  for i, s in ipairs(HELP_MORE) do
    local col, row = (i - 1) % cols2, math.floor((i - 1) / cols2)
    local mx, my = x + col * (mw + 6), cy + row * (moreH + 6)
    panel(mx, my, mx + mw, my + moreH)
    rect(mx + 13, my + 14, mx + 17, my + 28, c.blue)
    text('section', 14, up(L.t(s[1])), mx + 24, my + 13, c.light)
    textBox('text', 12, L.t(s[2]), mx + 13, my + 36, mw - 26, c.soft)
  end
  cy = cy + math.ceil(#HELP_MORE / cols2) * (moreH + 6) + 2
  -- mise à jour en jeu (une ligne), notice
  local up2 = L.t('Une fois par lancement d\'AC, SetupLab regarde sur GitHub si une version plus récente est publiée (réglage dans '
    .. 'l\'onglet RÉGLAGES). Si oui, « Mettre à jour », en haut de la fenêtre, l\'installe en un clic (au stand, voiture '
    .. 'arrêtée), après avoir vérifié l\'archive ; CSP recharge alors SetupLab. Aucune donnée de jeu ni personnelle n\'est '
    .. 'envoyée ; GitHub voit seulement votre adresse IP, comme pour toute page web.')
  cy = cy + messageBar(up2, x, cy, w, 'info') + 8
  local nh = 74
  panel(x, cy, x + w, cy + nh)
  lab('Notice complète', x + 16, cy + 12, c.light)
  text('mono', 11, fitted('mono', 11, 'apps/lua/SetupLab/docs/notice.fr.html · notice.html', w - 32), x + 16, cy + 30, c.soft)
  local ls = up(L.t('Problèmes et idées')) .. ' · github.com/VincentChevalier44/SetupLab/issues'
  text('section', 12, fitted('section', 12, ls, w - 32), x + 16, cy + 50, c.blueSoft)
  cy = cy + nh + 8
  cy = cy + whkPanel(x, cy, w) + 8
  return cy - y
end

-- ---------------------------------------------------------------------------
-- Fenêtre « SetupLab Overlay » (planches « en piste — mieux / moins bien », « en veille ») ; barre SetupLab (demande
-- de Vincent du 03/11/2026 : titre coupé par la barre de CSP, retirée ; cadenas pour figer l'overlay à un endroit
-- précis, réduire à la barre, fermer). La fenêtre elle-même : src/window.lua.
-- ---------------------------------------------------------------------------

local OVERLAY_ROWS = 4
local BAR_H = 30
-- méthode v5.1 (clause « overlays très petits », 21/12/2026) : largeur de la barre en unités, seuils du corps compact
local OVERLAY_BAR_W, OVERLAY_COMPACT_W, OVERLAY_COMPACT_H, OVERLAY_COMPACT_S = 190, 330, 105, 0.85

-- symboles de la barre, dessinés au trait (mêmes en jeu et hors jeu, sans dépendre des icônes de CSP) ; cx : milieu
local function glyph(kind, cx, ink)
  if kind == 'close' then
    line(cx - 4.5, 10.5, cx + 4.5, 19.5, ink, 1.6)
    line(cx - 4.5, 19.5, cx + 4.5, 10.5, ink, 1.6)
  elseif kind == 'reduce' then
    line(cx - 5, 15, cx + 5, 15, ink, 1.8)
  elseif kind == 'expand' then
    line(cx - 5, 12.5, cx, 17.5, ink, 1.6)
    line(cx, 17.5, cx + 5, 12.5, ink, 1.6)
  else
    -- cadenas : corps plein ; anse fermée (locked) ou levée et ouverte à droite
    rect(cx - 4.5, 14, cx + 4.5, 21, ink)
    local lift = kind == 'locked' and 0 or 3
    line(cx - 3, 14, cx - 3, 10.5 - lift, ink, 1.3)
    line(cx - 3, 10.5 - lift, cx - 1.5, 8.5 - lift, ink, 1.3)
    line(cx - 1.5, 8.5 - lift, cx + 1.5, 8.5 - lift, ink, 1.3)
    line(cx + 1.5, 8.5 - lift, cx + 3, 10.5 - lift, ink, 1.3)
    line(cx + 3, 10.5 - lift, cx + 3, kind == 'locked' and 14 or (11.5 - lift), ink, 1.3)
  end
end

-- bouton à symbole de la barre ; renvoie le clic
local function barButton(id, kind, x, color, tipText)
  local c = X.c
  X.ui.setCursor(vec(1, scrX(x), scrY(4)))
  local clicked = X.ui.invisibleButton('###' .. id, bsize(26, 22))
  local hot = hovered()
  if hot then rect(x, 4, x + 26, 26, kind == 'close' and c.danger or c.controlHover) end
  glyph(kind, x + 13, hot and (kind == 'close' and c.dangerText or c.light) or color)
  tip(tipText)
  return clicked
end

-- état de l'overlay pour la barre et le corps (table réutilisée)
local INFO = {}
local function overlayInfo(app, U)
  local c, info = X.c, INFO
  for k in pairs(info) do info[k] = nil end
  info.edge, info.stateColor = c.dim, c.grey
  if app.inert then
    info.state, info.idle = 'En veille', tostring(app.inert)
    return info
  end
  local r = app.refine
  local kind = (r and r.kind) or (app.autoKind and app.autoKind()) or 'quali'
  local e, pending = U.overlaySetup(app, kind)
  -- ce qu'il reste à faire avant la prochaine proposition (affinage en cours, aucune version à essayer)
  if app.loadCheck and app.setupWait then
    info.waiting = app.setupWait()
  elseif r and r.active and not pending then
    info.waiting = r.waiting
  end
  if e == nil and pending then
    -- départ de votre setup ou du setup par défaut : la version proposée s'annonce
    info.kind, info.pending = kind, pending
    local g = pending.gain or 0
    info.summary = X.U.gainText(g)
    info.summaryColor = gainColor(g)
    if pending.ready == false then
      info.state, info.stateColor = L.f('v%s en préparation', pending.version), c.warn
    else
      info.state, info.stateColor, info.edge = L.f('v%s prête', pending.version), c.blueSoft, c.blue
    end
    return info
  end
  if e == nil then
    if app.auto then
      info.state, info.stateColor = 'Actif', c.go
      info.idle = 'Chaque setup proposé s\'annonce ici ; l\'essayer au stand, trier ses réglages, puis le valider.'
    else
      info.state = 'En veille'
      info.idle = 'Cochez « SetupLab actif » dans la fenêtre SetupLab, sur l\'écran de setup.'
    end
    return info
  end
  info.kind, info.e, info.pending = kind, e, pending
  info.name = e.version and ('v' .. e.version) or tostring(e.file)
  -- verdict sur vos tours (le setup entier)
  local mine, before = U.versionLaps(app, e), U.realLaps(app, e.originFamily, e.bucket)
  info.tBefore, info.tMine = U.comparisonTime(before, kind), U.comparisonTime(mine, kind)
  local gain = (info.tMine and info.tBefore) and (info.tBefore - info.tMine) or nil
  info.gain = gain
  info.edge = gain and (gain > K.lapTimeEps and c.go or (gain < -K.lapTimeEps and c.danger or c.dim)) or c.blue
  info.state, info.stateColor = L.f('%s en piste', info.name), c.blueSoft
  info.where = L.t(kind == 'race' and 'Course' or 'Qualif') .. ' · ' .. L.t(e.bucket == 'pluie' and 'pluie' or 'sec')
  -- résumé de la barre réduite : l'écart sur vos tours, sinon le dernier tour
  if gain and math.abs(gain) >= K.lapTimeEps then
    info.summary = X.U.gainText(gain)
    info.summaryColor = gain > 0 and c.go or c.danger
  else
    local last = app.recorder and app.recorder.laps and app.recorder.laps.last
    if last and Util.isFinite(last.time) and last.time > 0 then
      -- tour de rythme de course : neutre, comme l'overlay complet (relecture du 15/11/2026)
      info.summary = X.U.lapTime(last.time)
      info.summaryColor = (last.valid or (kind == 'race' and last.racePace)) and c.soft or c.warn
    end
  end
  return info
end

-- Barre : logo, SETUPLAB, état (et où, s'il reste de la place) ; résumé quand l'overlay est réduit ; à droite cadenas,
-- réduire, fermer. Glisser la barre déplace l'overlay (cadenas ouvert). Renvoie le glissement (dx, dy).
local function overlayBar(W, info, win)
  local c, app = X.c, X.app
  local locked = app.settings.overlayLocked == true
  local mini = app.settings.overlayMini == true
  local found = win.accessor ~= nil
  X.S.panel(scrX(0), scrY(0), scrX(W), scrY(BAR_H), c.overlayBar, 12 * X.s)
  rect(0, BAR_H, W, BAR_H + 2, info.edge)
  -- boutons, de droite à gauche
  local bx = W - 6 - 26
  if found then
    if barButton('overlay_close', 'close', bx, c.soft,
        'Fermer l\'overlay. Pour le rouvrir : barre d\'apps de CSP, SetupLab Overlay.') then
      Window.close(win)
    end
    bx = bx - 28
  end
  if barButton('overlay_mini', mini and 'expand' or 'reduce', bx, c.soft,
      mini and 'Afficher le détail de l\'overlay.' or 'Réduire l\'overlay à sa barre (l\'écart sur vos tours reste affiché).') then
    X.intents.overlayPref = { key = 'overlayMini', value = not mini }
  end
  bx = bx - 28
  if barButton('overlay_lock', locked and 'locked' or 'unlocked', bx, locked and c.blue or c.grey,
      locked and 'Overlay verrouillé : position et taille figées. Cliquer pour le déverrouiller.'
        or 'Verrouiller l\'overlay ici : sa position et sa taille ne bougent plus.') then
    X.intents.overlayPref = { key = 'overlayLocked', value = not locked }
  end
  local right = bx - 8
  -- textes centrés dans la hauteur de la barre (police au moins 10 px : méthode v5.1)
  local function mid(role, size, s) return math.max(0, (BAR_H - select(2, measure(role, size, s))) / 2) end
  -- logo et nom seulement s'ils tiennent avant les boutons (audit I01) ; puis l'état, puis le lieu
  local summary = (mini and info.summary) and fitted('mono', 12, info.summary, math.max(0, right - 8)) or nil
  local summaryW = summary and (measure('mono', 12, summary) + 12) or 0
  local tx = 6
  local brandW = measure('display', 13, 'SETUP') + measure('display', 13, 'LAB')
  if 34 + brandW + 10 + summaryW <= right then
    Util.call(X.ui.drawImage, 'logo.png', vec(1, scrX(8), scrY(5)), vec(2, scrX(28), scrY(25)))
    tx = 34
    tx = tx + textWidth('display', 13, 'SETUP', tx, mid('display', 13, 'SETUP'), c.light)
    tx = tx + textWidth('display', 13, 'LAB', tx, mid('display', 13, 'LAB'), c.blue) + 10
  end
  local st = up(L.t(info.state or ''))
  local sw = measure('section', 12, st)
  if st ~= '' and tx + sw <= right - summaryW then
    text('section', 12, st, tx, mid('section', 12, st), info.stateColor or c.grey)
    tx = tx + sw + 8
    if info.where and tx + measure('text', 11, info.where) <= right - summaryW then
      text('text', 11, info.where, tx, mid('text', 11, info.where), c.grey)
    end
  end
  if summary and right > 15 then
    text('mono', 12, summary, right - summaryW + 12, mid('mono', 12, summary), info.summaryColor or c.soft)
  end
  -- glisser la barre : déplace l'overlay ; cadenas fermé, la zone retient le clic (rien ne bouge)
  local dx, dy = 0, 0
  if found or locked then
    X.ui.setCursor(vec(1, scrX(0), scrY(0)))
    X.ui.invisibleButton('###overlay_drag', bsize(math.max(1, right), BAR_H))
    if locked then
      tip('Overlay verrouillé : cliquer sur le cadenas pour le déplacer.')
    else
      local okA, active = Util.call(X.ui.itemActive)
      local okD, d = Util.call(X.ui.mouseDelta)
      if okA and active and okD and d then dx, dy = tonumber(d.x) or 0, tonumber(d.y) or 0 end
    end
  end
  return dx, dy
end

-- texte de l'overlay : sur plusieurs lignes s'il tient en hauteur (jusqu'à bottom), sinon sur une ligne coupée « … » ;
-- renvoie sa hauteur (rien s'il ne reste pas une ligne)
local function overlayText(size, s, x, y, w, color, bottom)
  local _, h = measure('text', size, s, w)
  if y + h <= bottom then return textBox('text', size, s, x, y, w, color) end
  local _, one = measure('text', size, s)
  if y + one > bottom then return 0 end
  text('text', size, fitted('text', size, s, w), x, y, color)
  return one
end

-- corps sans setup de SetupLab en piste (veille, actif) : la phrase, puis ce qu'il reste à faire
local function overlayIdle(W, info, top, H)
  local h = overlayText(12, L.t(info.idle), 14, top + 10, W - 28, X.c.soft, H - 6)
  if info.waiting then overlayText(12, L.t(info.waiting), 14, top + 10 + h + 8, W - 28, X.c.warn, H - 6) end
end

-- réglages changés, triés par gain prévu (OVERLAY_ROWS au plus, autant que la place le permet ; reserve : place gardée
-- dessous) ; renvoie la position sous la liste
local function overlayChanges(list, px, cy, W, H, reserve)
  local c = X.c
  local roomRows = math.max(0, math.floor((H - cy - 8 - reserve - 16) / 19))
  local rows = math.min(#list, OVERLAY_ROWS, roomRows)
  if rows > 0 then rect(px, cy, W - 14, cy + 1, c.line) end
  cy = cy + 4
  for i = 1, rows do
    local ch = list[i]
    local g = ch.contribution or 0
    local gs = X.U.compactGain(g)
    local gc = ch.atBound and c.warn or gainColor(g)
    local gw = measure('mono', 11, gs)
    local vs2 = fromTo(X.U.physicalText(ch.var.kind, ch.from), X.U.physicalText(ch.var.kind, ch.to))
    local v2w = measure('mono', 11, vs2)
    local nameW = W - 28 - gw - v2w - 20
    text('text', 12, fitted('text', 12, L.t(ch.var.label) .. (ch.atBound and ' ?' or ''), nameW), px, cy + 1, c.light)
    text('mono', 11, vs2, W - 14 - gw - 12 - v2w, cy + 2, c.grey)
    text('mono', 11, gs, W - 14 - gw, cy + 1, gc)
    cy = cy + 19
  end
  if #list > rows and rows > 0 then
    local rest = 0
    for i = rows + 1, #list do rest = rest + (list[i].contribution or 0) end
    local n = #list - rows
    local s = L.f(n > 1 and '+ %s autres réglages' or '+ %s autre réglage', n)
    text('text', 12, s, px, cy + 1, c.grey)
    local rs = X.U.compactGain(rest)
    text('mono', 11, rs, W - 14 - measure('mono', 11, rs), cy + 1, gainColor(rest))
    cy = cy + 19
  end
  return cy
end

-- corps avec un setup en piste : verdict, dernier tour, réglages changés, version suivante ; H : bas du corps
local function overlayBody(app, U, info, W, top, H)
  local c = X.c
  local e, pending, kind, name = info.e, info.pending, info.kind, info.name
  local tMine, tBefore, gain = info.tMine, info.tBefore, info.gain
  local px = 14
  local cy = top + 10
  -- à droite : meilleur (ou moyenne) et avant
  local rightW = 118
  if tMine then
    lab(kind == 'race' and 'Moyenne' or 'Meilleur', W - 14 - rightW, cy)
    local ms = X.U.lapTime(tMine)
    text('display', 18, ms, W - 14 - measure('display', 18, ms), cy - 2, kind == 'race' and c.light or c.best)
  end
  if tBefore then
    -- « Avant » du temps (pas l'essieu : 'Avant' seul se traduit « Front ») : modèle « Avant %s », sans le trou
    text('label', 11, up((L.f('Avant %s', ''):gsub('%s+$', ''))), W - 14 - rightW, cy + 22, X.c.grey)
    local bs = X.U.lapTime(tBefore)
    text('mono', 11, bs, W - 14 - measure('mono', 11, bs), cy + 22, c.grey)
  end
  local verdictW = W - 28 - rightW - 10
  if gain and math.abs(gain) >= K.lapTimeEps then
    local s = up(L.t(gain > 0 and 'Mieux de' or 'Moins bien de')) .. ' ' .. Util.fmt(math.abs(gain), 3) .. ' s'
    text('display', W < 360 and 20 or 26, fitted('display', W < 360 and 20 or 26, s, verdictW), px, cy, gain > 0 and c.go or c.danger)
  elseif gain then
    text('display', 20, fitted('display', 20, up(L.t('Identique au setup d\'avant')), verdictW), px, cy + 2, c.grey)
  else
    overlayText(12, L.f(kind == 'race' and 'Un tour de course avec %s : verdict sur vos temps.'
      or 'Un tour propre avec %s : verdict sur vos temps.', name), px, cy + 2, verdictW, c.soft, math.min(H - 4, cy + 42))
  end
  cy = cy + 44
  -- dernier tour
  local last = app.recorder and app.recorder.laps and app.recorder.laps.last
  if last and Util.isFinite(last.time) and last.time > 0 then
    local s = L.t('Dernier tour') .. ' ' .. X.U.lapTime(last.time)
    local color = c.soft
    if not last.valid and kind == 'race' and last.racePace then
      -- compté dans la moyenne de course : dit en premier, la raison ensuite (ligne coupée à la largeur de l'overlay ;
      -- relecture du 15/11/2026)
      s = s .. ' · ' .. L.t('compté pour la course') .. ' (' .. L.t(tostring(last.reason or 'non valide')) .. ')'
    elseif not last.valid then
      s = s .. ' · ' .. (last.acValid and L.f('hors analyse (%s) · compté au chrono d\'AC', L.t(tostring(last.reason or 'non valide')))
        or (L.t('non compté') .. ' (' .. L.t(tostring(last.reason or 'non valide')) .. ')'))
      color = c.warn
    elseif tMine and last.family == e.family then
      local delta = last.time - tMine
      -- course : une moyenne, jamais « votre meilleur » (relecture du 15/11/2026)
      local same = math.abs(delta) < K.lapTimeEps and kind ~= 'race'
      s = s .. ' (' .. (same and L.t('votre meilleur') or (delta >= 0 and '+' or '-') .. Util.fmt(math.abs(delta), 3))
        .. ')'
    end
    text('text', 12, fitted('text', 12, s, W - 28), px, cy, color)
    cy = cy + 18
  end
  if e.status == 'écartée' then
    text('text', 12, fitted('text', 12, L.f('%s non gardée : charger la référence au stand.', name), W - 28), px, cy, c.warn)
    cy = cy + 18
  end
  -- réglages changés (gain prévu par le modèle)
  local list = e.fromMemory and {} or U.overlayChanges(e)
  cy = overlayChanges(list, px, cy, W, H, (pending and pending ~= e) and 34 or (info.waiting and 18 or 0))
  -- version en préparation, ou prête
  if pending and pending ~= e then
    rect(px, cy + 2, W - 14, cy + 3, c.line)
    local g = pending.gain or 0
    local gs = X.U.gainText(g)
    if pending.ready == false then
      local n = U.pendingLaps(app, pending)
      local s = L.f('v%s en préparation', pending.version) .. ' · ' .. gs .. ' ' .. L.t('provisoire')
      text('section', 12, fitted('section', 12, up(s), W - 28), px, cy + 8, c.warn)
      text('text', 11, fitted('text', 11, L.f(n > 1 and '%s tours analysés' or '%s tour analysé', n) .. ' · '
        .. L.t(U.raceIn(app) and 'proposée à l\'arrivée' or 'prête à votre retour au stand'), W - 28), px, cy + 24, c.grey)
    else
      local s = L.f('v%s prête', pending.version) .. ' · ' .. gs .. ' · '
        .. L.t((U.raceRun(app) or U.raceEnd(app)) and 'onglet COURSE : Valider' or 'au stand : Essayer, puis Valider')
      text('section', 12, fitted('section', 12, up(s), W - 28), px, cy + 8, c.blueSoft)
    end
  elseif info.waiting and H - cy > 18 then
    text('text', 11, fitted('text', 11, L.t(info.waiting), W - 28), px, cy + 4, c.grey)
  elseif not e.fromMemory and H - cy > 20 then
    text('text', 11, fitted('text', 11, L.t('Par réglage : gain prévu par le modèle · en haut : vos tours'), W - 28), px, H - 18,
      c.grey)
  end
end

-- Corps compact (méthode v5.1, clause « overlays très petits », convenue avec AdvancedIA le 21/12/2026) : une colonne,
-- l'essentiel seulement (écart sur vos tours, meilleur, avant ; ou la version proposée ; ou la phrase), chaque ligne coupée
-- à la largeur et arrêtée au bas de la fenêtre. Aucune commande de plus ni de moins que le corps complet.
local function overlayCompact(info, W, top, H)
  local c = X.c
  local x, y = 7, top + 4
  local width = W - 2 * x
  if width < 25 then return end
  local function row(role, size, s, color)
    if not s then return end
    local v = fitted(role, size, s, width)
    local _, h = measure(role, size, v)
    if y + h > H - 3 then return end
    text(role, size, v, x, y, color)
    y = y + h + 4
  end
  if info.e and info.gain then
    local same = math.abs(info.gain) < K.lapTimeEps
    row('mono', 13, same and '= 0.000 s' or X.U.gainText(info.gain), same and c.grey or (info.gain > 0 and c.go or c.danger))
    if info.tMine then row('mono', 12, X.U.lapTime(info.tMine), info.kind == 'race' and c.light or c.best) end
    if info.tBefore then row('text', 12, L.f('Avant %s', X.U.lapTime(info.tBefore)), c.grey) end
  elseif info.pending then
    row('display', 15, up(L.t(info.state or '')), info.stateColor or c.soft)
    row('mono', 12, X.U.gainText(info.pending.gain or 0), info.summaryColor or c.soft)
  else
    local phrase = info.idle or L.f(info.kind == 'race' and 'Un tour de course avec %s : verdict sur vos temps.'
      or 'Un tour propre avec %s : verdict sur vos temps.', info.name or '…')
    overlayText(13, L.t(phrase), x, y, width, c.soft, H - 3)
  end
end

-- Version proposée sans setup de SetupLab en piste (départ de votre setup ou du setup par défaut) : l'annonce, en
-- grand ; ses réglages changés dessous.
local function overlayPending(app, U, info, W, top, H)
  local c, p = X.c, info.pending
  local px, cy = 14, top + 10
  local g = p.gain or 0
  local gs = X.U.gainText(g)
  if p.ready == false then
    local s = up(L.f('v%s en préparation', p.version))
    text('display', 22, fitted('display', 22, s, W - 28), px, cy, c.warn)
    cy = cy + 30
    local n = U.pendingLaps(app, p)
    cy = cy + overlayText(12, L.f('Gain provisoire %s', gs) .. ' · ' .. L.f(n > 1 and '%s tours analysés' or '%s tour analysé', n),
      px, cy, W - 28, c.soft, H - 6) + 4
    local nextText = U.raceIn(app) and L.f('v%s vous sera proposée à l\'arrivée, pour votre prochaine course.', p.version)
      or L.f('Rentrez au stand quand vous voulez : v%s y sera prête, « Essayer v%s » la met dans la voiture.', p.version, p.version)
    cy = cy + overlayText(12, nextText, px, cy, W - 28, c.light, H - 6) + 8
  else
    local gw = measure('display', 22, gs)
    text('display', 26, fitted('display', 26, up(L.f('v%s prête', p.version)), W - 28 - gw - 12), px, cy, c.blue)
    text('display', 22, gs, W - 14 - gw, cy + 3, gainColor(g))
    cy = cy + 34
    -- prête avant le départ, puis course lancée : proposée à l'arrivée ; course terminée : à valider pour la prochaine
    local nextText = U.raceRun(app) and L.f('v%s vous sera proposée à l\'arrivée, pour votre prochaine course.', p.version)
      or (U.raceEnd(app) and L.f('Course terminée : onglet COURSE, validez v%s pour votre prochaine course.', p.version))
      or L.f('Rentrez au stand : « Essayer v%s » la met dans la voiture, puis roulez avec elle.', p.version)
    cy = cy + overlayText(12, nextText, px, cy, W - 28, c.light, H - 6) + 8
  end
  overlayChanges(U.overlayChanges(p), px, cy, W, H, 0)
end

-- intents : préférences de l'overlay (overlayPref : cadenas, réduit), gardées par la colle
function M.overlay(host, app, U, intents)
  local ui = host.ui
  X.host, X.ui, X.S, X.c, X.app, X.intents, X.U = host, ui, ui.skin, ui.skin.colors, app, intents or {}, U
  if V == nil or V.host ~= host then
    V = { host = host }
    for i = 1, 4 do V[i] = host.vec2(0, 0) end
  end
  local okS, size = Util.call(ui.windowSize)
  if not (okS and size and Util.isFinite(size.x) and Util.isFinite(size.y)) then return false end
  X.ox, X.oy = 0, 0
  -- taille de l'overlay (0,5 à 1,5, décision de Vincent du 17/12/2026) : tout suit, texte au pixel entier
  local s = Util.clamp(tonumber(app.settings.overlayScale) or 0.85, K.uiOverlayScaleMin, K.uiOverlayScaleMax)
  -- méthode v5.1 (21/12/2026) : la barre a sa propre échelle, celle de la taille choisie tant qu'elle tient (190 unités de
  -- large, BAR_H de haut), sinon réduite par pas de 0,05 ; texte de l'overlay jamais sous 10 px réels
  local sb = math.min(s, math.floor(math.min(size.x / OVERLAY_BAR_W, size.y / BAR_H) * 20 + 1e-6) / 20)
  if sb <= 0 then return true end
  X.s, X.minPx = s, K.uiOverlayMinPx
  local W, H = size.x / X.s, size.y / X.s
  local c = X.c
  app.ui.overlayWin = app.ui.overlayWin or {}
  local win = app.ui.overlayWin
  Window.find(host, win)
  local locked, mini = app.settings.overlayLocked == true, app.settings.overlayMini == true
  -- premier placement (triple écran) : une seule fois, jamais chez un joueur existant
  if app.settings.overlayPlaced ~= true and Window.placeOnce(host, win, app.storeFresh == true) then
    X.intents.overlayPlaced = true
  end
  -- taille changée : la fenêtre suit dans la même proportion (et la taille gardée par le cadenas)
  if win.scale ~= nil and win.scale ~= X.s then Window.rescale(host, win, X.s / win.scale, mini) end
  win.scale = X.s
  local info = overlayInfo(app, U)
  -- fond : la barre seule quand l'overlay est réduit
  if not mini then X.S.panel(scrX(0), scrY(0), scrX(W), scrY(H), c.overlayBg, 12 * X.s) end
  X.s = sb
  local dx, dy = overlayBar(size.x / sb, info, win)
  X.s = s
  local top = (BAR_H + 2) * sb / s
  if not mini and H > top + 20 then
    -- petite fenêtre (moins de 330 unités de large, moins de 105 sous la barre, taille sous 0,85) : corps compact
    if W < OVERLAY_COMPACT_W or H - top < OVERLAY_COMPACT_H or s < OVERLAY_COMPACT_S then
      overlayCompact(info, W, top, H)
    elseif info.e then
      overlayBody(app, U, info, W, top, H)
    elseif info.pending then
      overlayPending(app, U, info, W, top, H)
    else
      overlayIdle(W, info, top, H)
    end
    -- cadenas fermé : le corps retient le clic (rien ne déplace l'overlay)
    if locked then
      X.ui.setCursor(vec(1, scrX(0), scrY(top)))
      X.ui.invisibleButton('###overlay_cover', bsize(W, H - top))
    end
  end
  Window.frame(host, win, { locked = locked, mini = mini, barH = pix(BAR_H * sb), dx = dx, dy = dy })
  X.minPx = nil
  return true
end

-- ---------------------------------------------------------------------------
-- Fenêtre « SetupLab Debug » (planche « fenêtre Debug »)
-- ---------------------------------------------------------------------------

local LEVEL_COLORS = { INFO = 'blueSoft', WARN = 'warn', ERROR = 'danger', DEBUG = 'grey' }

function M.debug(host, app, U)
  local ui = host.ui
  X.host, X.ui, X.S, X.c, X.app, X.intents, X.U = host, ui, ui.skin, ui.skin.colors, app, {}, U
  X.minPx = nil
  if V == nil or V.host ~= host then
    V = { host = host }
    for i = 1, 4 do V[i] = host.vec2(0, 0) end
  end
  local okC, origin = Util.call(ui.getCursor)
  local okS, size = Util.call(ui.windowSize)
  if not (okC and origin and okS and size and Util.isFinite(size.x)) then return false end
  X.ox, X.oy = origin.x, origin.y
  -- même échelle que la fenêtre principale (taille du texte, plancher sous 640 px virtuels)
  X.s = windowScale(size.x - 2 * origin.x, app.settings.textScale, K.uiDesignWDebug)
  local W = (size.x - 2 * origin.x) / X.s
  local c = X.c
  rect(-origin.x / X.s, -origin.y / X.s, (size.x - origin.x) / X.s, (size.y - origin.y) / X.s, c.bg)
  local s, p = app.scheduler.stats, app.perf
  local sw = textWidth('display', 18, 'SETUP', 0, 0, c.light)
  sw = sw + textWidth('display', 18, 'LAB', sw, 0, c.blue)
  text('section', 13, up(L.t('Debug')), sw + 10, 4, c.grey)
  local offset = app.utcOffset and app.utcOffset() or nil
  local info = L.t('horloge') .. ' ' .. (app.clock and tostring(app.clockSource or 'QueryPerformanceCounter')
    or (L.t('repli quota') .. ' (' .. tostring(app.clockReason) .. ')')) .. ' · ' .. L.t('boucle') .. ' '
    .. tostring(app.updateSource or L.t('pas encore appelée')) .. ' · ' .. (offset and (L.t('noms de fichiers') .. ' UTC'
    .. (offset >= 0 and '+' or '-') .. Util.fmt(math.abs(offset) / 3600, 2) .. ' h') or (L.t('noms de fichiers') .. ' UTC'))
  local cy = 26 + textBox('mono', 11, info, 0, 26, W, c.grey) + 8
  -- trois panneaux de chiffres
  -- trois colonnes seulement si chacune garde la place de ses libellés (banc responsive du 16/12/2026 : à 640 px, titre et
  -- garde se chevauchaient)
  local cols = W >= 700 and 3 or 1
  local pw = (W - 8 * (cols - 1)) / cols
  -- Les 12 compteurs ont des emplacements fixes. Leurs valeurs et les hauteurs sont actualisées à chaque image.
  local panels = app.ui.debugPanels
  if not panels then
    panels = {
      { 'Coût de l\'app par frame', nil, { { 'Dernier' }, { 'Moyen' }, { 'Max' }, { 'P95 · P99' } } },
      { 'Ordonnanceur', nil, { { 'Tranches' }, { 'Dernière · max' }, {}, { 'Unité max' } } },
      { 'Tâches · garde', nil, { { 'Terminées' }, { 'En échec · annulées' }, { 'Tranches sautées' },
        { "Réduites (chute d'i/s) · erreurs" } } },
    }
    app.ui.debugPanels = panels
  end
  panels[1][2] = L.f('garde %s ms', app.settings.frameGuardMs or 4)
  local costs, slices, tasks = panels[1][3], panels[2][3], panels[3][3]
  costs[1][2], costs[2][2] = Util.fmt(p.lastMs, 2) .. ' ms', Util.fmt(p.avgMs, 2) .. ' ms'
  costs[3][2], costs[4][2] = Util.fmt(p.maxMs, 2) .. ' ms', U.frameStats(app)
  slices[1][2] = tostring(s.slices)
  slices[2][2] = Util.fmt(s.lastSliceMs, 2) .. ' · ' .. Util.fmt(s.maxSliceMs, 2) .. ' ms'
  slices[3][1], slices[3][2] = L.f('Au-delà de %s ms', K.sliceAlertMs), tostring(p.slowSlices)
  slices[4][2] = Util.fmt(s.maxUnitMs, 2) .. ' ms'
  tasks[1][2], tasks[2][2] = tostring(s.completed), s.failed .. ' · ' .. s.cancelled
  tasks[3][2], tasks[4][2] = tostring(p.guardSkips), p.slowFrames .. ' · ' .. p.errors
  local ph, top = 0, 32
  for _, it in ipairs(panels) do
    local gw = it[2] and (measure('label', 11, up(L.t(it[2]))) + 10) or 0
    it.title, it.width = up(L.t(it[1])), pw - 24 - gw
    it.titleH = textBox('label', 11, it.title, 0, 0, it.width, nil, true)
    top = math.max(top, math.ceil(it.titleH) + 16)
    local height = 8
    for _, kv in ipairs(it[3]) do
      -- Le texte peut changer sans changer de largeur. La géométrie reste calculée avec les dimensions courantes.
      kv.label, kv.valueW = L.t(kv[1]), measure('mono', 12, kv[2])
      kv[3] = math.max(60, pw - 34 - kv.valueW)
      kv[5] = textBox('text', 12, kv.label, 0, 0, kv[3], nil, true)
      kv[4] = math.max(20, math.ceil(kv[5]) + 3)
      height = height + kv[4]
    end
    ph = math.max(ph, height)
  end
  ph = ph + top
  for i, it in ipairs(panels) do
    local col, row = (i - 1) % cols, math.floor((i - 1) / cols)
    local px, py = col * (pw + 8), cy + row * (ph + 8)
    panel(px, py, px + pw, py + ph)
    textBox('label', 11, it.title, px + 12, py + 10, it.width, c.grey, false, it.titleH)
    if it[2] then
      local gs = up(L.t(it[2]))
      lab(it[2], px + pw - 12 - measure('label', 11, gs), py + 10)
    end
    local ry = py + top
    for _, kv in ipairs(it[3]) do
      textBox('text', 12, kv.label, px + 12, ry, kv[3], c.soft, false, kv[5])
      text('mono', 12, kv[2], px + pw - 12 - kv.valueW, ry + 1, c.light)
      ry = ry + kv[4]
    end
  end
  cy = cy + math.ceil(#panels / cols) * (ph + 8)
  -- journal : du plus récent au plus ancien
  local js = L.f('%s/%s lignes · %s répétitions filtrées', app.log.count, app.log.capacity, app.log.dropped)
  lab('Journal', 0, cy + 2)
  text('mono', 11, js, W - measure('mono', 11, js), cy + 2, c.grey)
  cy = cy + 20
  -- Les entrées changent à chaque évolution du journal ou de la langue. Conserver une seule mise en page.
  local entries = U.debugEntries(app)
  local rows = app.ui.debugLayout
  if not rows or rows.entries ~= entries or rows.width ~= W or rows.scale ~= X.s or rows.skin ~= X.S then
    rows = { entries = entries, width = W, scale = X.s, skin = X.S }
    for i, e in ipairs(entries) do
      local code = up(tostring(e.code))
      local cx = 80 + measure('section', 11, e.level)
      local lx = cx + measure('mono', 11, code) + 10
      local height = textBox('text', 12, e.message, lx, 0, W - lx, nil, true)
      rows[i] = { cx = cx, lx = lx, code = code, height = height, line = math.max(16, height) }
    end
    app.ui.debugLayout = rows
  end
  local okY, scroll = Util.call(ui.getScrollY)
  local top = (okY and Util.isFinite(scroll)) and scroll or nil
  local bottom = top and (top + size.y) or nil
  for i = #entries, 1, -1 do
    local e, pos = entries[i], rows[i]
    local y0 = scrY(cy)
    if top == nil or (y0 + pos.line * X.s >= top and y0 <= bottom) then
      text('mono', 11, e.stamp, 0, cy + 1, c.grey)
      text('section', 11, e.level, 70, cy + 1, c[LEVEL_COLORS[e.level] or 'grey'])
      text('mono', 11, pos.code, pos.cx, cy + 1, c.soft)
      textBox('text', 12, e.message, pos.lx, cy, W - pos.lx, c.light, false, pos.height)
    end
    cy = cy + pos.line + 4
  end
  ui.setCursor(vec(1, scrX(0), scrY(cy)))
  ui.dummy(bsize(W, 1))
  return true
end

-- Liste des langues ouverte par le badge de l'en-tête (décision de Vincent du 23/12/2026) : en haut à droite de la partie
-- visible du contenu. Deux passes : 'hit' avant la page (les lignes, puis un fond qui ferme la liste au clic, passent
-- avant les contrôles de la page : ImGui donne le survol au premier élément), 'draw' après (dessinée par-dessus).
local menuHot
local function langMenu(pass, w, visH)
  local app, c = X.app, X.c
  local okY, scroll = Util.call(X.ui.getScrollY)
  local top = ((okY and Util.isFinite(scroll)) and scroll or 0) / X.s
  local rowH, mw = 26, 150
  for _, code in ipairs(L.LANGS) do mw = math.max(mw, measure('text', 13, L.NAMES[code]) + 44) end
  local mx, my = math.max(1, w - mw - 2), top + 2 -- bord droit compris dans la page (coupé d'un pixel, vu en jeu)
  if pass == 'hit' then
    menuHot = nil
    for i, code in ipairs(L.LANGS) do
      X.ui.setCursor(vec(1, scrX(mx), scrY(my + 4 + (i - 1) * rowH)))
      if X.ui.invisibleButton('###lang_pick_' .. code, bsize(mw, rowH)) then
        X.intents.setting = { key = 'language', value = code }
        app.ui.langMenu = nil
      end
      if hovered() then menuHot = i end
    end
    X.ui.setCursor(vec(1, scrX(0), scrY(top)))
    if X.ui.invisibleButton('###lang_close', bsize(w, math.max(10, visH - 2))) then app.ui.langMenu = nil end
    return
  end
  local mh = #L.LANGS * rowH + 8
  rect(mx - 1, my - 1, mx + mw + 1, my + mh + 1, c.blue)
  rect(mx, my, mx + mw, my + mh, c.panel or c.bar)
  for i, code in ipairs(L.LANGS) do
    local ry = my + 4 + (i - 1) * rowH
    local on = app.settings.language == code
    if menuHot == i then rect(mx + 2, ry, mx + mw - 2, ry + rowH, c.raised) end
    if on then rect(mx + 2, ry + 4, mx + 5, ry + rowH - 4, c.blue) end
    text('mono', 11, code:upper(), mx + 12, ry + (rowH - 14) / 2, on and c.blue or c.grey)
    text('text', 13, L.NAMES[code], mx + 38, ry + (rowH - 16) / 2, on and c.light or c.light)
  end
end

local PAGES = {
  ['Tour rapide'] = function(x, y, w) return kindPage('quali', x, y, w) end,
  ['Course'] = racePage, ['Mémoire'] = memoryPage, ['Mesure'] = measurePage, ['Réglages'] = settingsPage,
  ['Capacités'] = diagPage, ['Aide'] = helpPage,
}

-- host, app, intents : comme M.main de src/ui.lua ; U : src/ui.lua (modèles, aides) ; tabs : onglets { libellé###id, … }
-- (libellés et identifiants)
function M.main(host, app, intents, U, tabs)
  local ui = host.ui
  X.host, X.ui, X.S, X.c, X.app, X.intents, X.U = host, ui, ui.skin, ui.skin.colors, app, intents, U
  X.minPx = nil
  if V == nil or V.host ~= host then
    V = { host = host }
    for i = 1, 4 do V[i] = host.vec2(0, 0) end
  end
  app.ui.tab = app.ui.tab or ((app.autoKind and app.autoKind() == 'race') and 'Course' or 'Tour rapide')
  M.frame = M.frame + 1
  X.loadShown.quali, X.loadShown.race = nil, nil
  local okC, origin = Util.call(ui.getCursor)
  local okS, size = Util.call(ui.windowSize)
  if not (okC and origin and okS and size and Util.isFinite(size.x) and Util.isFinite(size.y)) then return false end
  X.ox, X.oy = origin.x, origin.y
  -- fenêtre en pixels, page en unités virtuelles (échelle X.s)
  X.s = windowScale(size.x, app.settings.textScale)
  local W, H = size.x / X.s, size.y / X.s
  X.winW = W
  rect(0, 0, W, H, X.c.bg)
  local narrow = W < K.uiDashWide
  local top = header(tabs, W, narrow)
  -- contenu : fenêtre enfant qui défile sous l'en-tête
  local margin = narrow and 12 or 16
  ui.setCursor(vec(1, scrX(margin), scrY(top + 8)))
  local body = vec(4, pix((W - 2 * margin + 4) * X.s), math.max(100, pix((H - top - 12) * X.s)))
  local visH = math.max(100 / X.s, H - top - 12)
  local function content()
    local okB, at = Util.call(ui.getCursor)
    if not (okB and at) then return end
    X.ox, X.oy = at.x, at.y
    local okW, avail = Util.call(ui.availableSpaceX)
    local w = ((okW and Util.isFinite(avail)) and (avail / X.s) or (W - 2 * margin)) - 4
    local menu = app.ui.langMenu == true
    if menu then langMenu('hit', w, visH) end
    local y = updateRow(0, 0, w)
    if app.inert or app.discoveryState == 'failed' then
      y = y + messageBar(L.t((X.U.statusLine(app))), 0, y, w, app.inert and 'warn' or 'error') + 8
      -- mode en ligne : en pause faute du réglage, il s'active ici en un clic, sur chaque onglet
      if X.U.onlineOffer(app) then
        if button(X.U.ONLINE_ENABLE, 0, y, math.min(w, 300), 30, 'primary', 13) then
          X.intents.setting = { key = 'onlineActive', value = true }
        end
        tip(Config.help.onlineActive)
        y = y + 38
      end
    end
    local tab = app.ui.tab
    y = y + (PAGES[tab] or PAGES['Tour rapide'])(0, y, w)
    if menu then langMenu('draw', w) end
    ui.setCursor(vec(1, scrX(0), scrY(y)))
    ui.dummy(bsize(w, 1))
  end
  if ui.childWindow then
    ui.childWindow('setuplab_body', body, false, 0, content)
  else
    content()
  end
  return true
end

return M
