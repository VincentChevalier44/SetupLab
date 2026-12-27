-- SetupLab — utilitaires purs : maths, interpolation, LUT, analyse de texte,
-- RNG déterministe, filtres, journal circulaire, ordonnanceur coopératif, dates.
-- Aucun accès à l'API CSP (D5) : tout ce module est testable hors jeu.

local M = {}

-- Accélération de la pesanteur (m/s²), la même partout.
M.G = 9.80665

local floor, min, max, huge = math.floor, math.min, math.max, math.huge

-- Limites de format des données externes (D11). Ce ne sont pas des valeurs du PDR : elles
-- bornent le coût et la mémoire des analyses de texte, quelle que soit la taille des fichiers.
M.LIMITS = {
  lineChars = 4096,   -- une ligne plus longue est tronquée avant analyse
  numberChars = 64,   -- texte d'un nombre
  idChars = 128,      -- identifiant de contenu AC
  fileNameChars = 80, -- nom de fichier produit (1.5.11 : 64 coupait le meilleur tour d'un nom long sous la pluie)
  rtoLabelChars = 32, -- libellé d'un rapport de boîte
}

-- ---------------------------------------------------------------------------
-- Avant CSP 0.3.0, l'appel à recycle supprime définitivement le fichier.
function M.hasRecycleBin(version)
  if type(version) ~= 'string' then return false end
  local major, minor = version:match('^(%d+)%.(%d+)%.%d+')
  return major ~= nil and (tonumber(major) > 0 or tonumber(minor) >= 3)
end

-- Nombres
-- ---------------------------------------------------------------------------

function M.isFinite(x)
  return type(x) == 'number' and x == x and x > -huge and x < huge
end

function M.finiteOr(x, fallback)
  if M.isFinite(x) then return x end
  return fallback
end

function M.clamp(x, lo, hi)
  if x < lo then return lo end
  if x > hi then return hi end
  return x
end

function M.lerp(a, b, t)
  return a + (b - a) * t
end

-- Filtre exponentiel du premier ordre ; alpha borné dans [0 ; 1].
function M.ema(previous, value, alpha)
  if not M.isFinite(previous) then return value end
  alpha = M.clamp(alpha, 0, 1)
  return previous + (value - previous) * alpha
end

-- Coût cumulé des rappels de l'app pendant une image. Une fenêtre glissante de 600 mesures,
-- réinitialisée si la voiture, le tracé, la séance ou l'utilisation d'AdvancedIA change.
local windowSize = 600

function M.noteFrame(perf, ms, context, session, companion)
  if not M.isFinite(ms) or ms < 0 then return end
  local w = perf.window
  if not w then
    w = { times = {}, sorted = {} }
    perf.window = w
  end
  if not w.count or w.context ~= context or w.session ~= session or w.companion ~= companion then
    w.context, w.session, w.companion = context, session, companion
    w.pos, w.count, w.at = 0, 0, nil
  end
  w.pos = w.pos % windowSize + 1
  w.times[w.pos], w.count = ms, min(windowSize, w.count + 1)
end

-- Le tri est réservé à la fenêtre Debug, au plus une fois par seconde. Méthode du rang supérieur.
function M.framePercentiles(perf, now)
  local w = perf.window
  if not w or w.count < 100 then return nil end
  if not w.at or not now or now < w.at or now - w.at >= 1 then
    local a, n = w.sorted, w.count
    for i = 1, n do a[i] = w.times[i] end
    for i = #a, n + 1, -1 do a[i] = nil end
    table.sort(a)
    w.p95, w.p99, w.at = a[math.ceil(n * 95 / 100)], a[math.ceil(n * 99 / 100)], now
  end
  return w.p95, w.p99
end

-- ---------------------------------------------------------------------------
-- Accès protégés aux objets externes (D7) : lire un champ absent d'une structure FFI
-- lève une erreur, appeler une valeur non appelable aussi.
-- ---------------------------------------------------------------------------

local function index(object, key)
  return object[key]
end

function M.get(object, key)
  if object == nil then return nil end
  local ok, value = pcall(index, object, key)
  if ok then return value end
  return nil
end

M.ERROR_MAX = 200 -- longueur gardée d'un message d'erreur (K.textMax.error)

-- Renvoie (true, r1, r2) ou (false, message borné).
function M.call(fn, ...)
  if fn == nil then return false, 'absent' end
  local ok, a, b = pcall(fn, ...)
  if not ok then return false, M.truncate(tostring(a), M.ERROR_MAX) end
  return true, a, b
end

-- Appel d'une fonction de CSP depuis une tâche de l'ordonnanceur : exécuté sur le fil principal, hors de la coroutine
-- (issue n° 2 : en CSP 0.2.11, ac.getFolder, ac.getCarDataFiles, ac.getSetupSpinners, ac.readDataFile, ac.INIConfig et
-- ac.DataLUT11 rendent un nombre ou du vide appelés depuis une coroutine, alors que les mêmes appels réussissent au
-- lancement de l'app). Hors tâche : M.call. Mêmes retours que M.call. La fonction appelée ne doit jamais rendre la main.
local HOST_CALL = {}
local activeTask = nil

function M.callHost(fn, ...)
  if fn == nil then return false, 'absent' end
  local co = activeTask
  local n = select('#', ...)
  if co ~= nil and coroutine.running() == co and n <= 5 then
    return coroutine.yield(HOST_CALL, fn, n, ...)
  end
  return M.call(fn, ...)
end

-- Appel avec exactement n arguments (1.5.12, journal du 13/11/2026) : une fonction FFI de CSP à nombre d'arguments fixe
-- refuse des nil en trop (« wrong number of arguments for function call » : ac.hasTrackSpline() appelée avec cinq nil
-- depuis la 1.5.11, géométrie du circuit perdue).
local function callCount(fn, n, a1, a2, a3, a4, a5)
  if n == 0 then return M.call(fn) end
  if n == 1 then return M.call(fn, a1) end
  if n == 2 then return M.call(fn, a1, a2) end
  if n == 3 then return M.call(fn, a1, a2, a3) end
  if n == 4 then return M.call(fn, a1, a2, a3, a4) end
  return M.call(fn, a1, a2, a3, a4, a5)
end

-- Liste renvoyée par CSP (résultat d'un appel : ok, liste) : une table, ou un objet indexable (cdata, userdata) selon la
-- version (issue n° 2, CSP 0.2.11 : « format inattendu »), copié en table depuis l'indice 0 s'il existe (tableaux de CSP),
-- sinon 1. Renvoie la liste, ou nil et la raison (type reçu compris).
function M.listOf(ok, list)
  if not ok then return nil, tostring(list) end
  local kind = type(list)
  if kind == 'table' then return list end
  local n = 0
  if kind == 'cdata' or kind == 'userdata' then
    local okN, len = pcall(function() return #list end)
    if okN and M.isFinite(len) and len > 0 then n = math.floor(len) end
  end
  if n == 0 then return nil, 'format inattendu (' .. kind .. (kind == 'number' and (' ' .. tostring(list)) or '') .. ')' end
  local base = M.get(list, 0) ~= nil and 0 or 1
  local out = {}
  for i = 0, n - 1 do out[#out + 1] = M.get(list, base + i) end
  return out
end

-- Champ numérique d'une structure de CSP (nombre ou cdata) : fini, sinon nil.
function M.num(object, key)
  local v = M.get(object, key)
  if type(v) == 'cdata' then v = tonumber(v) end
  if M.isFinite(v) then return v end
  return nil
end

-- Drapeau d'une structure de CSP : booléen, ou nombre fini (0 : faux) ; sinon nil (NaN, infini, autre type).
function M.flag(object, key)
  local v = M.get(object, key)
  if type(v) == 'boolean' then return v end
  if type(v) == 'number' or type(v) == 'cdata' then
    local n = tonumber(v)
    if M.isFinite(n) then return n ~= 0 end
  end
  return nil
end

-- Structure renvoyée par CSP (table, cdata ou userdata) : lisible champ par champ (M.get).
function M.isStruct(v)
  local kind = type(v)
  return kind == 'table' or kind == 'cdata' or kind == 'userdata'
end

-- ---------------------------------------------------------------------------
-- Chaînes
-- ---------------------------------------------------------------------------

-- Supprime les blancs en tête et en fin, en temps linéaire (aucun motif à retour arrière :
-- une ligne de milliers d'espaces ne doit pas geler le jeu, D6).
function M.trim(s)
  local first = s:find('%S')
  if first == nil then return '' end
  local last = s:find('%S%s*$', first)
  return s:sub(first, last)
end

-- Découpe en deux autour de la première occurrence (texte brut) du séparateur.
local function splitOnce(s, separator)
  local at = s:find(separator, 1, true)
  if at == nil then return nil, nil end
  return s:sub(1, at - 1), s:sub(at + #separator)
end

-- Retire un commentaire de fin de ligne introduit par marker (texte brut).
local function stripComment(s, marker)
  local at = s:find(marker, 1, true)
  if at then return s:sub(1, at - 1) end
  return s
end

-- Ligne bornée avant toute analyse.
local function boundedLine(raw)
  if #raw > M.LIMITS.lineChars then return raw:sub(1, M.LIMITS.lineChars), true end
  return raw, false
end

-- Tronque une chaîne à n octets (les données externes sont bornées, D11).
function M.truncate(s, n)
  if type(s) ~= 'string' then return '' end
  if #s <= n then return s end
  return s:sub(1, n)
end

-- Nom de fichier sûr : lettres, chiffres, « _ », « - », « . » ; pas de « .. ».
function M.sanitizeFileName(s, maxLength)
  if type(s) ~= 'string' then return '' end
  local r = s:gsub('[^%w_%-%.]', '_')
  r = r:gsub('%.%.+', '_')
  r = r:gsub('^%.', '_')
  return M.truncate(r, maxLength or M.LIMITS.fileNameChars)
end

-- Nom de fichier tiré d'un nom saisi (décision de Vincent du 21/10/2026 : nommer le setup) : accents
-- retirés, extension .ini retirée, espaces et autres caractères remplacés par « _ » (sans doublon, ni en tête
-- ni en fin) ; au plus maxLength caractères ; '' si rien ne reste.
local ACCENTS = {}
for from, to in pairs({ ['à'] = 'a', ['â'] = 'a', ['ä'] = 'a', ['ç'] = 'c', ['è'] = 'e', ['é'] = 'e', ['ê'] = 'e', ['ë'] = 'e',
    ['î'] = 'i', ['ï'] = 'i', ['ô'] = 'o', ['ö'] = 'o', ['ù'] = 'u', ['û'] = 'u', ['ü'] = 'u', ['ÿ'] = 'y',
    ['À'] = 'A', ['Â'] = 'A', ['Ä'] = 'A', ['Ç'] = 'C', ['È'] = 'E', ['É'] = 'E', ['Ê'] = 'E', ['Ë'] = 'E',
    ['Î'] = 'I', ['Ï'] = 'I', ['Ô'] = 'O', ['Ö'] = 'O', ['Ù'] = 'U', ['Û'] = 'U', ['Ü'] = 'U' }) do
  ACCENTS[from] = to
end
function M.fileNameFrom(s, maxLength)
  if type(s) ~= 'string' then return '' end
  local r = s:gsub('[\195][\128-\191]', function(c) return ACCENTS[c] or '_' end)
  r = r:gsub('%s*%.[iI][nN][iI]%s*$', '')
  r = M.sanitizeFileName(r, 1000)
  r = r:gsub('_+', '_'):gsub('^[_%.%-]+', ''):gsub('[_%.%-]+$', '')
  r = M.truncate(r, maxLength or M.LIMITS.fileNameChars)
  return (r:gsub('[_%.%-]+$', ''))
end

-- Temps au tour dans un nom de fichier, à la façon d'AC (« 1.41.792 ») ; nil si non fini ou nul.
function M.formatLapFile(t)
  if not M.isFinite(t) or t <= 0 then return nil end
  local ms = math.floor(t * 1000 + 0.5)
  return string.format('%d.%02d.%03d', math.floor(ms / 60000), math.floor(ms / 1000) % 60, ms % 1000)
end

-- Nom de fichier sans extension, sans suffixe d'unicité (-2, -3…) ni temps au tour final.
local function fileStem(name)
  local stem = tostring(name):gsub('%.[iI][nN][iI]$', '')
  stem = stem:gsub('%-%d+$', '')
  return stem
end

-- Temps au tour lu à la fin d'un nom de fichier (« …_1.41.792.ini »), ou nil.
function M.lapFromFileName(name)
  local m, s, ms = fileStem(name):match('_(%d+)%.(%d%d)%.(%d%d%d)$')
  if m == nil then return nil end
  return tonumber(m) * 60 + tonumber(s) + tonumber(ms) / 1000
end

-- Nom d'un fichier sans extension, suffixe d'unicité ni temps au tour : le même pour un fichier et ses renommages.
function M.fileRoot(name)
  return (fileStem(name):gsub('_%d+%.%d%d%.%d%d%d$', ''))
end

-- Nom (sans extension) d'un fichier avec le temps t à la fin, à la place de l'ancien ; nil si t est invalide.
function M.withLapTime(name, t)
  local token = M.formatLapFile(t)
  if token == nil then return nil end
  local stem = fileStem(name):gsub('_%d+%.%d%d%.%d%d%d$', '')
  return stem .. '_' .. token
end

-- Numéro de version d'un nom de fichier du genre (« …_Qualif_v3… », « …_Qualif_Pluie_v3… » ; wet : mot de la
-- pluie, « Pluie » par défaut), ou nil.
-- Sans tenir compte de la casse, genre au début du nom compris (relecture du 14/11/2026 : un nom choisi « spa_quali » ou
-- « Quali » garde son écriture, et ses versions doivent rester reconnues).
function M.versionInName(name, genre, wet)
  local s = '_' .. tostring(name):lower()
  genre, wet = tostring(genre):lower(), tostring(wet or 'Pluie'):lower()
  local v = s:match('_' .. genre .. '_v(%d+)[%._%-]') or s:match('_' .. genre .. '_' .. wet .. '_v(%d+)[%._%-]')
  return v and tonumber(v) or nil
end

-- Numéro de version d'un nom de fichier écrit dans n'importe quelle langue : words = { code = { quali, race, wet } }
-- (Config.fileWords), key = 'quali' ou 'race'. Le nom n'est mis en minuscules qu'une fois (cinq langues depuis le
-- 23/12/2026 : jusqu'à 2 000 fichiers lus par découverte).
function M.versionInWords(name, words, key)
  local s = '_' .. tostring(name):lower()
  for _, w in pairs(words) do
    local genre, wet = tostring(w[key]):lower(), tostring(w.wet or 'Pluie'):lower()
    local v = s:match('_' .. genre .. '_v(%d+)[%._%-]') or s:match('_' .. genre .. '_' .. wet .. '_v(%d+)[%._%-]')
    if v then return tonumber(v) end
  end
  return nil
end

-- Texte UTF-8 bien formé (noms de dossiers Windows : toujours de l'Unicode valide).
function M.isUtf8(s)
  local i, n = 1, #s
  while i <= n do
    local c = s:byte(i)
    local extra = nil
    if c < 0x80 then extra = 0
    elseif c >= 0xC2 and c <= 0xDF then extra = 1
    elseif c >= 0xE0 and c <= 0xEF then extra = 2
    elseif c >= 0xF0 and c <= 0xF4 then extra = 3 end
    if extra == nil or i + extra > n then return false end
    for k = i + 1, i + extra do
      local b = s:byte(k)
      if b < 0x80 or b > 0xBF then return false end
    end
    i = i + extra + 1
  end
  return true
end

-- Identifiant de contenu AC (dossier voiture/circuit, nom de fichier de données) : refuse tout séparateur de chemin,
-- « .. », les caractères de contrôle, ceux interdits par Windows et les séparateurs du stockage (| # = :) ; espaces,
-- accents et parenthèses des dossiers de mods acceptés (relecture du 29/10/2026).
function M.isSafeId(s)
  return type(s) == 'string' and #s > 0 and #s <= M.LIMITS.idChars and s:find('[%c/\\:|#=*?"<>]') == nil
    and s:find('..', 1, true) == nil and s:find('^[%s%.]') == nil and s:find('[%s%.]$') == nil
end

-- Même contrôle pour les noms relus du stockage, les fichiers de l'app et les références en attente.
function M.isSetupFile(name)
  if not M.isSafeId(name) or not name:match('%.ini$') then return false end
  local stem = name:lower():match('^[^%.]+')
  return stem ~= 'nul' and stem ~= 'con' and stem ~= 'prn' and stem ~= 'aux'
    and not stem:match('^lpt%d$') and not stem:match('^com%d$')
end

-- Formatage tolérant des nombres pour l'interface et le rapport.
function M.fmt(x, decimals)
  if not M.isFinite(x) then return '—' end
  return string.format('%.' .. (decimals or 2) .. 'f', x)
end

-- ---------------------------------------------------------------------------
-- Analyse de valeurs textuelles (fichiers AC)
-- ---------------------------------------------------------------------------

-- Nombre fini depuis une valeur INI ; tout commentaire « ; » final est ignoré.
function M.parseNumber(s)
  if type(s) == 'number' then
    if M.isFinite(s) then return s end
    return nil
  end
  if type(s) ~= 'string' or #s > M.LIMITS.lineChars then return nil end
  s = M.trim(stripComment(s, ';'))
  if #s > M.LIMITS.numberChars then return nil end
  local n = tonumber(s)
  if M.isFinite(n) then return n end
  -- comme AC (lecture du nombre en tête, 1.5.11) : « 1310 // kg », « 2500Nm » ; texte brut des INI (CSP 0.2.11)
  local head = M.trim(stripComment(s, '//')):match('^[%+%-]?%d*%.?%d+[eE][%+%-]?%d+')
    or M.trim(stripComment(s, '//')):match('^[%+%-]?%d*%.?%d+')
  n = head and tonumber(head) or nil
  if M.isFinite(n) then return n end
  return nil
end

-- Liste de nombres « a, b, c » ; nil si un élément n'est pas un nombre fini.
function M.parseNumberList(s, maxItems)
  if type(s) ~= 'string' then return nil end
  local out = {}
  s = stripComment(M.truncate(s, M.LIMITS.lineChars), ';')
  for item in (s .. ','):gmatch('([^,]*),') do
    if #out >= (maxItems or 16) then return nil end
    local n = M.parseNumber(item)
    if n == nil then return nil end
    out[#out + 1] = n
  end
  if #out == 0 then return nil end
  return out
end

M.INI_LIMITS = { maxBytes = 524288, maxSections = 1024, maxKeys = 256, maxValueChars = 1024 }

-- Analyse un texte INI au format AC : sections [NOM], lignes CLE=VALEUR, commentaires « ; »
-- et lignes de séparation « // ». Les dépassements de bornes sont tronqués et signalés.
-- tick (facultatif) est appelé toutes les 64 lignes pour les tâches découpées.
function M.parseIni(text, limits, tick)
  local out = { sections = {}, order = {}, keyCount = {}, truncated = false }
  if type(text) ~= 'string' then return out end
  limits = limits or M.INI_LIMITS
  if #text > limits.maxBytes then
    text = text:sub(1, limits.maxBytes)
    out.truncated = true
  end
  if text:sub(1, 3) == '\239\187\191' then text = text:sub(4) end
  local current, currentName = nil, nil
  local lines = 0
  for raw in text:gmatch('[^\r\n]+') do
    lines = lines + 1
    if tick and lines % 64 == 0 then tick() end
    local bounded, cut = boundedLine(raw)
    if cut then out.truncated = true end
    local line = M.trim(bounded)
    local first = line:sub(1, 1)
    if line ~= '' and first ~= ';' and first ~= '/' then
      local close = first == '[' and line:find(']', 2, true) or nil
      local name = close and close > 2 and line:sub(2, close - 1) or nil
      if name then
        name = M.trim(name)
        current, currentName = out.sections[name], name
        if current == nil then
          if #out.order >= limits.maxSections then
            out.truncated = true
            current, currentName = nil, nil
          else
            current = {}
            out.sections[name] = current
            out.order[#out.order + 1] = name
            out.keyCount[name] = 0
          end
        end
      elseif current then
        local key, value = splitOnce(line, '=')
        if key then
          key = M.trim(key)
          value = M.trim(stripComment(value, ';'))
          if #value > limits.maxValueChars then
            value = value:sub(1, limits.maxValueChars)
            out.truncated = true
          end
          if current[key] == nil then
            if out.keyCount[currentName] >= limits.maxKeys then
              out.truncated = true
              key = nil
            else
              out.keyCount[currentName] = out.keyCount[currentName] + 1
            end
          end
          if key and key ~= '' then current[key] = value end
        end
      end
    end
  end
  return out
end

-- Valeur d'une table INI normalisée { sections = {...} } ; nil si absente.
function M.iniGet(ini, section, key)
  if type(ini) ~= 'table' or type(ini.sections) ~= 'table' then return nil end
  local s = ini.sections[section]
  if type(s) ~= 'table' then return nil end
  return s[key]
end

function M.iniNumber(ini, section, key, fallback)
  local n = M.parseNumber(M.iniGet(ini, section, key))
  if n == nil then return fallback end
  return n
end

-- ---------------------------------------------------------------------------
-- Tables de correspondance (LUT)
-- ---------------------------------------------------------------------------

-- Construit une LUT triée depuis des listes x/y : points non finis ignorés, abscisses
-- dupliquées fusionnées (premier point conservé). Renvoie nil si aucun point valide.
function M.lutNew(xs, ys, maxPoints)
  local pts = {}
  local n = min(#xs, #ys, maxPoints or 4096)
  for i = 1, n do
    local x, y = xs[i], ys[i]
    if M.isFinite(x) and M.isFinite(y) then pts[#pts + 1] = { x, y, i } end
  end
  if #pts == 0 then return nil end
  table.sort(pts, function(a, b)
    if a[1] ~= b[1] then return a[1] < b[1] end
    return a[3] < b[3]
  end)
  local lut = { x = {}, y = {}, n = 0 }
  for i = 1, #pts do
    local p = pts[i]
    if lut.n == 0 or p[1] > lut.x[lut.n] then
      lut.n = lut.n + 1
      lut.x[lut.n] = p[1]
      lut.y[lut.n] = p[2]
    end
  end
  return lut
end

-- Interpolation linéaire, bornée aux extrémités (comportement des LUT d'AC).
function M.lutEval(lut, x)
  local n = lut.n
  local xs, ys = lut.x, lut.y
  if n == 1 or x <= xs[1] then return ys[1] end
  if x >= xs[n] then return ys[n] end
  local lo, hi = 1, n
  while hi - lo > 1 do
    local mid = floor((lo + hi) / 2)
    if xs[mid] <= x then lo = mid else hi = mid end
  end
  local t = (x - xs[lo]) / (xs[hi] - xs[lo])
  return ys[lo] + (ys[hi] - ys[lo]) * t
end

function M.lutRange(lut)
  local ymin, ymax = huge, -huge
  for i = 1, lut.n do
    ymin = min(ymin, lut.y[i])
    ymax = max(ymax, lut.y[i])
  end
  return lut.x[1], lut.x[lut.n], ymin, ymax
end

-- Analyse une LUT texte : fichier « x|y » par ligne, ou forme en ligne « (|x=y|x=y|) ».
-- tick (facultatif) est appelé toutes les 64 lignes.
function M.parseLutText(text, maxPoints, tick)
  if type(text) ~= 'string' then return nil end
  maxPoints = maxPoints or 4096
  local xs, ys = {}, {}
  local inline = text:match('^%s*%((.*)%)%s*$')
  if inline then
    for pair in (M.truncate(inline, M.LIMITS.lineChars * 4) .. '|'):gmatch('([^|]*)|') do
      if #xs >= maxPoints then break end
      local a, b = splitOnce(pair, '=')
      if a then
        xs[#xs + 1] = M.parseNumber(a) or (0 / 0)
        ys[#ys + 1] = M.parseNumber(b) or (0 / 0)
      end
    end
  else
    local lines = 0
    for line in text:gmatch('[^\r\n]+') do
      if #xs >= maxPoints then break end
      lines = lines + 1
      if tick and lines % 64 == 0 then tick() end
      local clean = stripComment(stripComment((boundedLine(line)), ';'), '//')
      local a, rest = splitOnce(clean, '|')
      local b = rest and splitOnce(rest .. '|', '|') or nil
      if a then
        xs[#xs + 1] = M.parseNumber(a) or (0 / 0)
        ys[#ys + 1] = M.parseNumber(b) or (0 / 0)
      end
    end
  end
  return M.lutNew(xs, ys, maxPoints)
end

-- Fichier de rapports de boîte .rto : lignes « libellé|rapport ». tick : toutes les 64 lignes.
function M.parseRto(text, maxEntries, tick)
  local out = {}
  if type(text) ~= 'string' then return out end
  local lines = 0
  for line in text:gmatch('[^\r\n]+') do
    if #out >= (maxEntries or 256) then break end
    lines = lines + 1
    if tick and lines % 64 == 0 then tick() end
    local label, rest = splitOnce((boundedLine(line)), '|')
    local value = rest and splitOnce(stripComment(rest, ';') .. '|', '|') or nil
    local ratio = M.parseNumber(value)
    label = label and M.trim(label) or ''
    if label ~= '' and ratio and ratio > 0 and ratio < 100 then
      out[#out + 1] = { label = M.truncate(label, M.LIMITS.rtoLabelChars), ratio = ratio }
    end
  end
  return out
end

-- ---------------------------------------------------------------------------
-- Générateur pseudo-aléatoire déterministe (Park–Miller, exact en double précision)
-- ---------------------------------------------------------------------------

local RNG_M, RNG_A = 2147483647, 16807

function M.rngNew(seed)
  local s = floor(M.finiteOr(seed, 1)) % RNG_M
  if s <= 0 then s = s + RNG_M - 1 end
  return { state = s }
end

-- Valeur uniforme dans [0 ; 1[.
function M.rngNext(r)
  r.state = (r.state * RNG_A) % RNG_M
  return (r.state - 1) / (RNG_M - 1)
end

function M.rngRange(r, a, b)
  return a + (b - a) * M.rngNext(r)
end

-- Ordre des indices 1..n par valeur croissante de keys. Pour des échantillons presque triés (un tour
-- enregistré : progression croissante, sauf quelques points autour de la ligne), le tri par
-- insertion coûte O(n) ; au-delà de 8·n déplacements, repli sur table.sort.
function M.progressOrder(keys, n)
  local order = {}
  for i = 1, n do order[i] = i end
  local moves, limit = 0, 8 * n + 64
  for i = 2, n do
    local item = order[i]
    local key = keys[item]
    local j = i - 1
    while j >= 1 and keys[order[j]] > key do
      order[j + 1] = order[j]
      j = j - 1
      moves = moves + 1
    end
    order[j + 1] = item
    if moves > limit then
      for k = 1, n do order[k] = k end
      table.sort(order, function(a, b) return keys[a] < keys[b] end)
      return order
    end
  end
  return order
end

M.HASH_MOD = RNG_M -- empreintes cumulées : modulo (2^31 - 1), borne du schéma du stockage

-- Empreinte stable d'une chaîne (graine reproductible par contexte).
function M.hashString(s)
  local h = 5381
  for i = 1, #s do h = (h * 33 + s:byte(i)) % RNG_M end
  if h == 0 then h = 1 end
  return h
end

-- ---------------------------------------------------------------------------
-- Journal circulaire borné, débit limité par code (§16.4, §17)
-- ---------------------------------------------------------------------------

M.LEVELS = { ERROR = 1, WARN = 2, INFO = 3, DEBUG = 4 }

function M.logNew(capacity, minInterval, maxChars)
  return {
    lines = {}, head = 0, count = 0, seq = 0, dropped = 0,
    capacity = capacity, minInterval = minInterval, maxChars = maxChars or 400,
    lastByCode = {}, lastTextByCode = {}, codes = 0, maxLevel = M.LEVELS.INFO,
  }
end

-- Limiteur : un même code au plus toutes les minInterval s ; deux messages différents d'un même code au même instant
-- (même image : retouches détectées ensemble, affinage arrêté puis relancé) passent tous les deux. Horloge revenue en
-- arrière : la ligne passe.
function M.logAdd(log, now, level, code, message)
  local rank = M.LEVELS[level] or M.LEVELS.INFO
  if rank > log.maxLevel then return false end
  message = tostring(message)
  local key = code
  local last = log.lastByCode[key]
  local sameInstant = last == now and log.lastTextByCode[key] ~= message
  if last and now >= last and now - last < log.minInterval and not sameInstant then
    log.dropped = log.dropped + 1
    return false
  end
  log.lastTextByCode[key] = message
  if last == nil then
    log.codes = log.codes + 1
    if log.codes > 512 then
      log.lastByCode, log.lastTextByCode, log.codes = {}, {}, 1
    end
  end
  log.lastByCode[key] = now
  log.head = log.head % log.capacity + 1
  log.lines[log.head] = { t = now, level = level, code = code, text = M.truncate(message, log.maxChars) }
  log.count = min(log.count + 1, log.capacity)
  log.seq = log.seq + 1
  return true
end

-- Entrées du plus ancien au plus récent.
function M.logEntries(log)
  local out = {}
  local start = log.head - log.count
  for i = 1, log.count do
    local index = (start + i - 1) % log.capacity + 1
    out[i] = log.lines[index]
  end
  return out
end

-- ---------------------------------------------------------------------------
-- Ordonnanceur coopératif (D6, §5.3)
-- Chaque tâche est une coroutine ; ses boucles appellent ctx.tick(), qui rend la main
-- lorsque la tranche de temps est épuisée. Le rendu est prédictif : la durée d'une unité
-- de travail (maximum observé entre deux tick, avec décroissance unitDecay) est estimée,
-- et la main est rendue avant d'entamer une unité qui dépasserait l'échéance.
-- Sans horloge précise, un quota fixe d'unités de travail sert de repli.
-- L'annulation abandonne la coroutine.
-- ---------------------------------------------------------------------------

function M.schedulerNew(unitDecay)
  local s = {
    queue = {}, current = nil, clock = nil, deadline = 0, quotaLeft = 0,
    lastTick = 0, unit = 0, unitDecay = unitDecay or 0.9,
    stats = { slices = 0, completed = 0, failed = 0, cancelled = 0, lastSliceMs = 0, maxSliceMs = 0, maxUnitMs = 0 },
  }
  -- weight (facultatif) : coût relatif de l'unité qui vient de finir, utilisé par le repli
  -- sans horloge (un appel CSP pèse plus lourd qu'un calcul élémentaire).
  local function tick(weight)
    local clock = s.clock
    if clock then
      local now = clock()
      local unit = now - s.lastTick
      s.lastTick = now
      s.unit = max(unit, s.unit * s.unitDecay)
      if unit * 1000 > s.stats.maxUnitMs then s.stats.maxUnitMs = unit * 1000 end
      if now + s.unit >= s.deadline then coroutine.yield() end
    else
      s.quotaLeft = s.quotaLeft - (weight or 1)
      if s.quotaLeft <= 0 then coroutine.yield() end
    end
  end
  -- Horloge en secondes pendant une tranche (nil hors tranche ou sans horloge).
  local function now()
    if s.clock then return s.clock() end
    return nil
  end
  s.ctx = { tick = tick, now = now }
  return s
end

-- Contexte synchrone (tests et usages hors ordonnanceur) : tick() ne rend jamais la main.
function M.syncContext()
  return { tick = function() end, now = function() return nil end }
end

function M.schedulerAdd(s, name, fn, onDone)
  s.queue[#s.queue + 1] = { name = name, fn = fn, onDone = onDone }
end

function M.schedulerBusy(s)
  return s.current ~= nil or #s.queue > 0
end

-- Rappel de fin de tâche protégé : une erreur n'arrête rien, mais elle est gardée (s.callbackErrors) pour le journal de
-- la colle (une erreur muette laisserait un état à moitié mis à jour sans trace).
function M.schedulerCallback(s, task, ...)
  local ok, err = pcall(task.onDone, ...)
  if not ok then
    s.callbackErrors = s.callbackErrors or {}
    if #s.callbackErrors < 16 then
      s.callbackErrors[#s.callbackErrors + 1] = tostring(task.name) .. ' : ' .. M.truncate(tostring(err), M.ERROR_MAX)
    end
  end
end

local function finish(s, task, ok, value)
  s.current = nil
  if ok then
    s.stats.completed = s.stats.completed + 1
  elseif value == 'cancelled' then
    s.stats.cancelled = s.stats.cancelled + 1
  else
    s.stats.failed = s.stats.failed + 1
  end
  if task.onDone then M.schedulerCallback(s, task, ok, value, task.cpuMs) end
end

-- Exécute une tranche. clock : fonction en secondes ou nil ; budget en secondes ;
-- quota : unités de travail si l'horloge manque. Renvoie true si une tâche a tourné.
-- onDone(ok, résultat, cpuMs) reçoit le temps de calcul cumulé de la tâche (0 sans horloge).
function M.schedulerStep(s, clock, budget, quota)
  if s.current == nil and #s.queue == 0 then return false end
  s.clock = clock
  local started = clock and clock() or nil
  s.deadline = started and (started + budget) or 0
  -- Une interruption peut durer des centaines de budgets. Ne pas imposer ensuite une seule unité
  -- par image pendant toute la décroissance de cette estimation. Les pics mesurés restent intacts.
  if started then s.unit = min(s.unit, budget) end
  s.quotaLeft = quota
  local ran = false
  while true do
    local task = s.current
    if task == nil then
      task = table.remove(s.queue, 1)
      if task == nil then break end
      s.current = task
      task.cpuMs = 0
      s.unit = 0
      task.co = coroutine.create(function() return task.fn(s.ctx) end)
    end
    ran = true
    local resumedAt = clock and clock() or nil
    s.lastTick = resumedAt or 0
    activeTask = task.co
    local ok, result, fn, n, a1, a2, a3, a4, a5 = coroutine.resume(task.co)
    -- appels de CSP demandés par la tâche (M.callHost) : faits ici, sur le fil principal, avec le nombre exact
    -- d'arguments, puis la tâche reprend
    while ok and result == HOST_CALL and coroutine.status(task.co) == 'suspended' do
      ok, result, fn, n, a1, a2, a3, a4, a5 = coroutine.resume(task.co, callCount(fn, n, a1, a2, a3, a4, a5))
    end
    activeTask = nil
    if resumedAt then task.cpuMs = task.cpuMs + (clock() - resumedAt) * 1000 end
    if not ok then
      task.error = tostring(result)
      finish(s, task, false, task.error)
    elseif coroutine.status(task.co) == 'dead' then
      finish(s, task, true, result)
    else
      break
    end
    if clock then
      if clock() + s.unit >= s.deadline then break end
    elseif s.quotaLeft <= 0 then
      break
    end
  end
  s.clock = nil
  s.stats.slices = s.stats.slices + 1
  if started then
    local ms = (clock() - started) * 1000
    s.stats.lastSliceMs = ms
    if ms > s.stats.maxSliceMs then s.stats.maxSliceMs = ms end
  end
  return ran
end

-- Annule la tâche courante et les tâches en attente (toutes si name est nil).
function M.schedulerCancel(s, name)
  local kept = {}
  for _, task in ipairs(s.queue) do
    if name == nil or task.name == name then
      s.stats.cancelled = s.stats.cancelled + 1
      if task.onDone then M.schedulerCallback(s, task, false, 'cancelled') end
    else
      kept[#kept + 1] = task
    end
  end
  s.queue = kept
  local current = s.current
  if current and (name == nil or current.name == name) then
    finish(s, current, false, 'cancelled')
  end
end

-- ---------------------------------------------------------------------------
-- Dates (sans os.*, §16.2) : horodatage Unix UTC -> date civile (algorithme de Hinnant)
-- ---------------------------------------------------------------------------

function M.civilFromEpoch(t)
  t = floor(M.finiteOr(t, 0))
  local days = floor(t / 86400)
  local secs = t - days * 86400
  local z = days + 719468
  local era = floor(z / 146097)
  local doe = z - era * 146097
  local yoe = floor((doe - floor(doe / 1460) + floor(doe / 36524) - floor(doe / 146096)) / 365)
  local doy = doe - (365 * yoe + floor(yoe / 4) - floor(yoe / 100))
  local mp = floor((5 * doy + 2) / 153)
  local day = doy - floor((153 * mp + 2) / 5) + 1
  local month = mp < 10 and mp + 3 or mp - 9
  local year = yoe + era * 400
  if month <= 2 then year = year + 1 end
  return {
    year = year, month = month, day = day,
    hour = floor(secs / 3600), min = floor((secs % 3600) / 60), sec = secs % 60,
  }
end

-- Inverse de civilFromEpoch (algorithme de Hinnant) : date civile -> horodatage (s).
function M.epochFromCivil(year, month, day, hour, min, sec)
  local y = month <= 2 and year - 1 or year
  local era = floor(y / 400)
  local yoe = y - era * 400
  local mp = month > 2 and month - 3 or month + 9
  local doy = floor((153 * mp + 2) / 5) + day - 1
  local doe = yoe * 365 + floor(yoe / 4) - floor(yoe / 100) + doy
  return (era * 146097 + doe - 719468) * 86400 + (hour or 0) * 3600 + (min or 0) * 60 + (sec or 0)
end

-- « AAAAMMJJ-HHMMSS » en temps universel.
function M.formatStamp(t)
  local d = M.civilFromEpoch(t)
  return string.format('%04d%02d%02d-%02d%02d%02d', d.year, d.month, d.day, d.hour, d.min, d.sec)
end

-- « AAAA-MM-JJ_HHhMMmSSs » : horodatage des noms de fichiers, lisible dans la liste des setups d'AC
-- (t déjà corrigé du fuseau par l'appelant).
function M.formatFileStamp(t)
  local d = M.civilFromEpoch(t)
  return string.format('%04d-%02d-%02d_%02dh%02dm%02ds', d.year, d.month, d.day, d.hour, d.min, d.sec)
end

-- « JJ/MM/AAAA HH:MM UTC » pour l'affichage.
function M.formatDate(t)
  local d = M.civilFromEpoch(t)
  return string.format('%02d/%02d/%04d %02d:%02d UTC', d.day, d.month, d.year, d.hour, d.min)
end

return M
