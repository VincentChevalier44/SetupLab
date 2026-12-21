-- Fenêtre « SetupLab Overlay » (demande de Vincent du 03/11/2026 : le titre était coupé par la barre de CSP ; une barre
-- SetupLab avec un cadenas pour figer l'overlay à un endroit précis, réduire, fermer). La barre de CSP est retirée
-- (manifest : NO_TITLE_BAR) ; ce module agit sur la fenêtre par l'accès aux fenêtres d'app de CSP (ac.getAppWindows,
-- ac.accessAppWindow), lu à travers l'hôte : position et taille gardées quand le cadenas est fermé, hauteur de la barre
-- quand l'overlay est réduit, déplacement en glissant la barre, fermeture (rouverte depuis la barre d'apps de CSP).
-- Sans cet accès (CSP qui ne le permet pas), rien ne bouge : la barre reste dessinée, sans le bouton Fermer.
local Util = require('src/util')

local M = {}

M.TITLE = 'SetupLab Overlay'   -- NAME de la fenêtre dans manifest.ini
M.FULL_H = 196                 -- hauteur rendue en dépliant, faute de mieux (taille du manifest)
M.RETRY_FRAMES = 120           -- fenêtre introuvable : nouvelle recherche après ces images
M.MIN_W, M.MIN_H = 140, 15     -- MIN_SIZE de la fenêtre dans manifest.ini : jamais demandé plus petit (audit I02)
M.FAILS_MAX = 3                -- échecs de suite (position, taille) avant de rechercher l'accès à la fenêtre
M.RESIZE_TRIES = 2             -- même taille demandée sans effet : la taille acceptée par CSP est gardée

-- appel d'une méthode de l'accès à la fenêtre (un argument au plus), protégé : fonctions C en jeu
local function call(object, method, arg)
  if object == nil then return false, nil end
  return pcall(function() return object[method](object, arg) end)
end

-- Accès à la fenêtre de l'overlay, cherché par son titre (état : table gardée par l'interface) ; nil si absent.
function M.find(host, state)
  -- accès gardé, revérifié toutes les RETRY_FRAMES images (audit I02 : un accès invalidé par CSP est remplacé)
  if state.accessor then
    state.check = (state.check or M.RETRY_FRAMES) - 1
    if state.check > 0 and (state.fails or 0) < M.FAILS_MAX then return state.accessor end
    state.check = M.RETRY_FRAMES
    local okV, valid = call(state.accessor, 'valid')
    if okV and valid and (state.fails or 0) < M.FAILS_MAX then return state.accessor end
    state.accessor, state.fails, state.wait = nil, 0, 0
  end
  state.wait = (state.wait or 0) - 1
  if state.wait > 0 then return nil end
  state.wait = M.RETRY_FRAMES
  local ac = host and host.ac
  local list = Util.listOf(pcall(function() return ac.getAppWindows() end))
  if not list then return nil end
  for _, w in ipairs(list) do
    local title, name = Util.get(w, 'title'), Util.get(w, 'name')
    if title == M.TITLE and type(name) == 'string' then
      local okA, accessor = pcall(function() return ac.accessAppWindow(name) end)
      local okV, valid = call(okA and accessor or nil, 'valid')
      if okV and valid then state.accessor = accessor end
      break
    end
  end
  return state.accessor
end

-- Une image de l'overlay. opts : locked (cadenas fermé), mini (réduit), barH (hauteur de la barre), dx, dy
-- (glissement de la barre, en pixels).
function M.frame(host, state, opts)
  local a = state.accessor
  if a == nil then return end
  local okP, pos = call(a, 'position')
  local okS, size = call(a, 'size')
  local px, py = okP and pos and tonumber(pos.x), okP and pos and tonumber(pos.y)
  local sx, sy = okS and size and tonumber(size.x), okS and size and tonumber(size.y)
  if not (Util.isFinite(px) and Util.isFinite(py) and Util.isFinite(sx) and Util.isFinite(sy)) then
    -- échecs répétés : l'accès est revérifié à la prochaine recherche (M.find)
    state.fails = (state.fails or 0) + 1
    return
  end
  state.fails = 0
  -- taille réelle de la fenêtre à cette image (sy change plus bas : hauteur visée au dépliage)
  local realW, realH = sx, sy
  -- taille demandée bornée au MIN_SIZE du manifest ; une même demande restée sans effet n'est pas répétée (la taille
  -- acceptée devient la taille gardée)
  local function resize(w, h)
    w, h = math.max(M.MIN_W, w), math.max(M.MIN_H, h)
    if math.abs(w - realW) <= 0.5 and math.abs(h - realH) <= 0.5 then return end
    local ask = state.asked
    if ask and ask.x == w and ask.y == h then
      ask.n = ask.n + 1
      if ask.n > M.RESIZE_TRIES then
        if state.lockSize and not opts.mini then state.lockSize = { x = realW, y = realH } end
        return
      end
    else
      state.asked = { x = w, y = h, n = 1 }
    end
    call(a, 'resize', host.vec2(w, h))
  end
  -- réduit : la barre seule ; déplié : la hauteur d'avant
  if opts.mini then
    if not state.wasMini and sy > opts.barH + 2 then state.fullH = sy end
    if math.abs(sy - opts.barH) > 1 then
      resize(sx, opts.barH)
      sy = math.max(M.MIN_H, opts.barH)
    end
  elseif state.wasMini then
    sy = (state.lockSize and state.lockSize.y) or state.fullH or M.FULL_H
    resize(sx, sy)
  end
  state.wasMini = opts.mini == true
  if opts.locked then
    -- cadenas fermé : la position (et la taille dépliée) de l'instant du verrouillage
    if state.lockPos == nil then state.lockPos = { x = px, y = py } end
    if state.lockSize == nil and not opts.mini then state.lockSize = { x = sx, y = sy } end
    if math.abs(px - state.lockPos.x) > 0.5 or math.abs(py - state.lockPos.y) > 0.5 then
      call(a, 'move', host.vec2(state.lockPos.x, state.lockPos.y))
    end
    local ls = state.lockSize
    if ls and not opts.mini and (math.abs(sx - ls.x) > 0.5 or math.abs(sy - ls.y) > 0.5) then
      resize(ls.x, ls.y)
    elseif ls and opts.mini and math.abs(sx - ls.x) > 0.5 then
      resize(ls.x, opts.barH)
    end
  else
    state.lockPos, state.lockSize = nil, nil
    local dx, dy = tonumber(opts.dx) or 0, tonumber(opts.dy) or 0
    if (dx ~= 0 or dy ~= 0) and Util.isFinite(dx) and Util.isFinite(dy) then call(a, 'move', host.vec2(px + dx, py + dy)) end
  end
end

-- Premier placement de l'overlay (méthode commune v4, triple écran, décision du pilote du 17/12/2026) : sur un écran plus
-- large que 2,5 fois sa hauteur (triple écran), une nouvelle installation reçoit l'overlay sur le tiers central, l'écran
-- du milieu, une seule fois. Un joueur qui a déjà des données SetupLab garde la position donnée par CSP (une position
-- choisie par le joueur ne bouge jamais) ; une position déjà entièrement dans le tiers central n'est pas touchée.
-- fresh : aucune donnée SetupLab relue au lancement. Renvoie true une fois la décision prise (l'appelant la garde).
function M.placeOnce(host, state, fresh)
  local a = state.accessor
  if a == nil then return false end
  if not fresh then return true end
  -- taille de l'écran dans l'espace de l'interface (celui des positions de fenêtres, échelle d'interface comprise) ;
  -- à défaut, la fenêtre d'AC en pixels
  local okU, sw, sh = pcall(function()
    local s = host.ac.getUI().windowSize
    return tonumber(s.x), tonumber(s.y)
  end)
  if not (okU and Util.isFinite(sw) and Util.isFinite(sh) and sh > 0) then
    okU, sw, sh = pcall(function()
      local sim = host.ac.getSim()
      return tonumber(sim.windowWidth), tonumber(sim.windowHeight)
    end)
  end
  if not (okU and Util.isFinite(sw) and Util.isFinite(sh) and sh > 0) then return true end
  if sw <= 2.5 * sh then return true end
  local okP, pos = call(a, 'position')
  local okS, size = call(a, 'size')
  local px, py = okP and pos and tonumber(pos.x), okP and pos and tonumber(pos.y)
  local w = okS and size and tonumber(size.x)
  if not (Util.isFinite(px) and Util.isFinite(py) and Util.isFinite(w)) then return true end
  local third = sw / 3
  if px >= third and px + w <= 2 * third then return true end
  call(a, 'move', host.vec2(math.floor(third + math.max(0, third - w) / 2 + 0.5), py))
  return true
end

-- Taille de l'overlay changée (réglage, 17/12/2026) : la fenêtre et la taille gardée par le cadenas suivent le rapport
-- (réduit : la largeur seule, la hauteur dépliée gardée pour plus tard).
function M.rescale(host, state, ratio, mini)
  if not (Util.isFinite(ratio) and ratio > 0) then return end
  local function r(v) return math.floor(v + 0.5) end
  -- jamais sous le MIN_SIZE du manifest (audit I02 : 150 px à 85 % puis 50 % demandait 88 px à chaque image)
  if state.lockSize then
    state.lockSize = { x = math.max(M.MIN_W, r(state.lockSize.x * ratio)), y = math.max(M.MIN_H, r(state.lockSize.y * ratio)) }
  end
  if state.fullH then state.fullH = math.max(M.MIN_H, r(state.fullH * ratio)) end
  state.asked = nil
  local a = state.accessor
  if a == nil then return end
  local okS, size = call(a, 'size')
  local sx, sy = okS and size and tonumber(size.x), okS and size and tonumber(size.y)
  if not (Util.isFinite(sx) and Util.isFinite(sy)) then return end
  call(a, 'resize', host.vec2(math.max(M.MIN_W, r(sx * ratio)), math.max(M.MIN_H, mini and sy or r(sy * ratio))))
end

-- Fermer : la fenêtre est cachée ; la barre d'apps de CSP la rouvre.
function M.close(state)
  return (call(state.accessor, 'setVisible', false))
end

return M
