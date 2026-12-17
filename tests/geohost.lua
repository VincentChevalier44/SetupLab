-- Hôte de dessin géométrique pour le banc de mise en page (demande du pilote du 16/12/2026 : fenêtres responsive et nettes ;
-- méthode commune des apps WHK Racing, specs/METHODE_RESPONSIVE.md d'AdvancedIA, sections 4 et 5).
-- Il se greffe sur le faux hôte avec le thème (tests/fakehost.lua, opts.skin) : curseur ImGui, fenêtre enfant qui défile,
-- boutons invisibles placés au curseur, mesures du texte par une fonction donnée (vraies polices : tests/fontmetrics.py),
-- et chaque appel de dessin enregistré en coordonnées de la fenêtre (h.rec), avec la police DWrite courante.
-- Enregistrements : { 'r'|'o', x1, y1, x2, y2, couleur } rectangle plein ou filet ; { 'q', 4 points, couleur } ;
-- { 't', 3 points, couleur } ; { 'l', x1, y1, x2, y2, couleur, épaisseur } ; { 'c', x, y, rayon, couleur } ;
-- { 'i', x1, y1, x2, y2 } image ou icône ; { 's', texte, taille, x, y, couleur, police } texte ;
-- { 'S', texte, taille, x1, y1, x2, y2, couleur, police, retour à la ligne } texte dans un rectangle ;
-- { 'b', id, x1, y1, x2, y2 } bouton invisible ; { 'P', x1, y1, x2, y2 } / { 'p' } découpe (fenêtre enfant).
local G = {}

local SPACING = 4      -- espacement vertical entre deux éléments ImGui (style par défaut de CSP)
local SCROLLBAR = 14   -- largeur de la barre de défilement d'une fenêtre enfant qui défile

local function col(c)
  if type(c) ~= 'table' then return { 1, 1, 1, 1 } end
  return { c.r or c[1] or 0, c.g or c[2] or 0, c.b or c[3] or 0, c.mult or c.m or c[4] or 1 }
end

-- measure(police, taille, texte, largeur de retour à la ligne ou 0) -> largeur, hauteur
function G.attach(h, measure)
  local ui = h.ui
  -- polices de l'app trouvées (sinon le thème retombe sur Segoe UI et toutes les mesures sont fausses) : dossier de l'app
  -- et fonts/barlow/Barlow-Regular.ttf, lus par la colle au chargement (SetupLab.lua, host.fontDir)
  local FID = h.ac.FolderID
  FID.ScriptOrigin = FID.ScriptOrigin or 4099
  local appDir = 'C:/AC/apps/lua/SetupLab'
  local getFolder, fileExists = h.ac.getFolder, h.io.fileExists
  h.ac.getFolder = function(id)
    if id == FID.ScriptOrigin then return appDir end
    return getFolder(id)
  end
  h.io.fileExists = function(path)
    if path == appDir .. '/fonts/barlow/Barlow-Regular.ttf' then return true end
    return fileExists(path)
  end
  local origButton = ui.invisibleButton
  local origChild = ui.childWindow
  local fonts = {}
  local R = {}
  h.rec = R
  local F = nil        -- cadre courant : fenêtre ou fenêtre enfant
  local last = { 0, 0, 0, 0 }
  local childHeights = {}
  local nextWidth = nil

  local function font() return fonts[#fonts] or '' end
  local function add(r) R[#R + 1] = r end
  local function grow(y) if y > F.maxY then F.maxY = y end end
  -- élément placé au curseur (taille w × hh) : rectangle gardé, curseur à la ligne suivante
  local function item(w, hh)
    local x1, y1 = F.ox + F.cx, F.oy + F.cy
    last[1], last[2], last[3], last[4] = F.cx, F.cy, F.cx + w, F.cy + hh
    grow(F.cy + hh)
    F.cy, F.cx = F.cy + hh + SPACING, F.x0
    return x1, y1
  end

  -- nouvelle image d'une fenêtre W × H ; pad : marge intérieure (fenêtre Debug), titleH : barre de titre
  function G.begin(W, H, pad, titleH)
    for k = #R, 1, -1 do R[k] = nil end
    pad, titleH = pad or 0, titleH or 0
    F = { ox = 0, oy = 0, cx = pad, cy = titleH + pad, x0 = pad, w = W - pad, h = H, maxY = 0, W = W, H = H }
    h.geo = F
    for k = #fonts, 1, -1 do fonts[k] = nil end
  end
  h.geoBegin = G.begin

  ui.pushDWriteFont = function(spec) fonts[#fonts + 1] = spec end
  ui.popDWriteFont = function() fonts[#fonts] = nil end
  ui.measureDWriteText = function(text, size, wrap)
    local w, hh = measure(font(), size, tostring(text), (wrap and wrap > 0) and wrap or 0)
    return { x = w, y = hh }
  end
  ui.windowSize = function() return { x = F.W, y = F.H } end
  ui.getCursor = function() return { x = F.cx, y = F.cy } end
  ui.setCursor = function(p)
    F.cx, F.cy = p.x, p.y
  end
  ui.availableSpaceX = function() return F.w - F.cx end
  ui.availableSpace = function() return { x = F.w - F.cx, y = F.h - F.cy } end
  ui.windowWidth = function() return F.W end
  ui.getScrollY = function() return 0 end
  ui.dummy = function(size) item(size.x, size.y) end
  ui.itemRectMin = function() return { x = last[1], y = last[2] } end
  ui.itemRectMax = function() return { x = last[3], y = last[4] } end
  ui.invisibleButton = function(label, size)
    local clicked = origButton(label, size)
    local x1, y1 = item(size.x, size.y)
    add({ 'b', label:match('###(.*)$') or label, x1, y1, x1 + size.x, y1 + size.y })
    return clicked
  end
  ui.setNextItemWidth = function(w) nextWidth = w end
  -- contrôles ImGui gardés dans les pages (curseur, saisie, case) : un rectangle de 22 px de haut
  local function widget(orig)
    return function(label, ...)
      local w = nextWidth or (F.w - F.cx)
      nextWidth = nil
      local x1, y1 = item(w, 22)
      add({ 'b', tostring(label):match('###(.*)$') or tostring(label), x1, y1, x1 + w, y1 + 22 })
      return orig(label, ...)
    end
  end
  ui.slider = widget(ui.slider)
  ui.inputText = widget(ui.inputText)
  ui.checkbox = widget(ui.checkbox)

  ui.drawRectFilled = function(a, b, c)
    add({ 'r', F.ox + a.x, F.oy + a.y, F.ox + b.x, F.oy + b.y, col(c) })
  end
  ui.drawRect = function(a, b, c)
    add({ 'o', F.ox + a.x, F.oy + a.y, F.ox + b.x, F.oy + b.y, col(c) })
  end
  ui.drawQuadFilled = function(a, b, c, d, cl)
    add({ 'q', F.ox + a.x, F.oy + a.y, F.ox + b.x, F.oy + b.y, F.ox + c.x, F.oy + c.y, F.ox + d.x, F.oy + d.y, col(cl) })
  end
  ui.drawTriangleFilled = function(a, b, c, cl)
    add({ 't', F.ox + a.x, F.oy + a.y, F.ox + b.x, F.oy + b.y, F.ox + c.x, F.oy + c.y, col(cl) })
  end
  ui.drawLine = function(a, b, c, th)
    add({ 'l', F.ox + a.x, F.oy + a.y, F.ox + b.x, F.oy + b.y, col(c), th or 1 })
  end
  ui.drawCircleFilled = function(p, r, c)
    add({ 'c', F.ox + p.x, F.oy + p.y, r, col(c) })
  end
  local function image(_, a, b)
    add({ 'i', F.ox + a.x, F.oy + a.y, F.ox + b.x, F.oy + b.y })
    h.images = (h.images or 0) + 1
  end
  ui.drawImage = image
  ui.drawIcon = image
  ui.dwriteDrawText = function(text, size, pos, c)
    assert(type(pos) == 'table' and type(pos.x) == 'number', 'position de texte invalide')
    h.ui.text(text)
    local w, hh = measure(font(), size, tostring(text), 0)
    add({ 's', tostring(text), size, F.ox + pos.x, F.oy + pos.y, col(c), font(), w, hh })
    grow(pos.y + hh)
  end
  ui.dwriteDrawTextClipped = function(text, size, a, b, _, _, wrap, c)
    assert(type(a) == 'table' and type(b) == 'table' and b.x >= a.x, 'rectangle de texte invalide')
    h.ui.text(text)
    local w, hh = measure(font(), size, tostring(text), wrap and (b.x - a.x) or 0)
    add({ 'S', tostring(text), size, F.ox + a.x, F.oy + a.y, F.ox + b.x, F.oy + b.y, col(c), font(), wrap == true, w, hh })
    grow(a.y + hh)
  end
  -- texte au curseur (dwriteText : contrôles du thème hors des pages)
  local function cursorText(wrapped)
    return function(text, size, c)
      h.ui.text(text)
      local wrapW = wrapped and (F.w - F.cx) or 0
      local w, hh = measure(font(), size or 13, tostring(text), wrapW)
      local x1, y1 = item(w, hh)
      add({ 's', tostring(text), size or 13, x1, y1, col(c), font(), w, hh })
    end
  end
  ui.dwriteText = cursorText(false)
  ui.dwriteTextWrapped = cursorText(true)

  -- fenêtre enfant : placée au curseur, largeur size.x moins la barre de défilement si son contenu dépasse ; tout son
  -- contenu est enregistré (le banc rend la page entière, défilement compris)
  ui.childWindow = function(id, size, ...)
    local content = nil
    for i = 1, select('#', ...) do
      local v = select(i, ...)
      if type(v) == 'function' then content = v end
    end
    local parent = F
    local w = (size and size.x and size.x > 0) and size.x or (parent.w - parent.cx)
    local hh = (size and size.y and size.y > 0) and size.y or (parent.h - parent.cy)
    local scroll = (childHeights[id] or 0) > hh
    local child = { ox = parent.ox + parent.cx, oy = parent.oy + parent.cy, cx = 0, cy = 0, x0 = 0,
      w = w - (scroll and SCROLLBAR or 0), h = hh, maxY = 0, W = w, H = hh }
    add({ 'P', child.ox, child.oy, child.ox + child.w, child.oy + 1e6, id })
    F = child
    local ok, err = pcall(origChild, id, size, false, 0, content and function() return content() end or nil)
    F = parent
    add({ 'p' })
    if not ok then error(err, 0) end
    childHeights[id] = child.maxY
    h.childContent = child
    item(w, hh)
    grow(child.oy - parent.oy + child.maxY)
  end
  return G
end

return G
