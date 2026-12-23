-- SetupLab — langue de l'interface (décision de Vincent du 26/10/2026 : anglais par défaut, français au choix ;
-- « il faut absolument tout traduire, les menus, toute l'application complète ainsi que les tooltips »).
-- Les textes du code sont écrits en français ; chaque autre langue vient de son dictionnaire src/lang_<code>.lua :
-- phrases exactes, et modèles à trous « %s » (nombres, noms de fichiers, phrases imbriquées, elles-mêmes traduites)
-- reconnus au moment de l'affichage. Un message déjà affiché change donc de langue avec le réglage. Un texte fait de
-- plusieurs phrases est traduit phrase par phrase si aucun modèle ne le reconnaît en entier. Module pur (aucune API
-- du jeu).
-- Langues (décision de Vincent du 23/12/2026) : anglais par défaut, puis français, espagnol, italien et allemand.
-- Un dictionnaire n'est chargé et indexé qu'à la première utilisation de sa langue (démarrage inchangé).

local M = { lang = 'en', misses = nil, computed = 0 }

M.LANGS = { 'en', 'fr', 'es', 'it', 'de' }
M.NAMES = { en = 'English', fr = 'Français', es = 'Español', it = 'Italiano', de = 'Deutsch' }
local MODULES = { en = 'src/lang_en', es = 'src/lang_es', it = 'src/lang_it', de = 'src/lang_de' }

-- Tables de la langue en cours (une « pack » par langue, construite à la première utilisation) : phrases exactes,
-- phrases calculées apprises avec leur traduction (explications des réglages, bornées), modèles, cache, et textes
-- remplis par L.f (nombres qui changent à chaque image : à part, pour ne pas chasser les traductions du cache).
local exact, learned, byLead, noLead, generic = {}, {}, {}, {}, {}
local leftover
local LEARNED_MAX = 4000
local OUTPUTS_MAX = 600
local CACHE_MAX = 3000
local LEAD = 3
local GENERIC = 6

local function escape(s)
  return (s:gsub('[%^%$%(%)%%%.%[%]%*%+%-%?]', '%%%0'))
end

local function index(DICT, P)
  local exact, byLead, noLead, generic = P.exact, P.byLead, P.noLead, P.generic
  local list = {}
  for fr, en in pairs(DICT) do
    if fr:find('%s', 1, true) then
      local holes = select(2, fr:gsub('%%s', ''))
      local pattern = '^' .. escape(fr):gsub('%%%%s', '(.-)') .. '$'
      -- morceau fixe le plus long : filtre rapide (recherche simple) avant le motif
      local need = ''
      for chunk in (fr .. '%s'):gmatch('(.-)%%s') do
        if #chunk > #need then need = chunk end
      end
      list[#list + 1] = { pattern = pattern, en = en, lead = fr:match('^(.-)%%s') or '', literal = #fr - 2 * holes, need = need }
      -- le modèle lui-même (L.f traduit le modèle, puis le remplit)
      exact[fr] = en
    else
      exact[fr] = en
    end
  end
  -- le modèle le plus précis d'abord (le plus de texte fixe), puis l'ordre alphabétique (résultat stable)
  table.sort(list, function(a, b)
    if a.literal ~= b.literal then return a.literal > b.literal end
    return a.pattern < b.pattern
  end)
  for _, p in ipairs(list) do
    -- modèles génériques (« %s : %s », « %s (%s) »…) : en dernier recours, après le découpage en phrases
    if p.literal <= GENERIC then
      generic[#generic + 1] = p
    elseif #p.lead >= LEAD then
      local key = p.lead:sub(1, LEAD)
      byLead[key] = byLead[key] or {}
      byLead[key][#byLead[key] + 1] = p
    else
      noLead[#noLead + 1] = p
    end
  end
end

-- Trous du modèle anglais : « {n} » (ordre libre), sinon « %s » dans l'ordre.
local function fill(en, caps)
  if en:find('{%d}') then
    return (en:gsub('{(%d)}', function(n) return caps[tonumber(n)] or '' end))
  end
  local i = 0
  return (en:gsub('%%s', function()
    i = i + 1
    return caps[i] or ''
  end))
end

-- Majuscule en tête si le texte français en avait une (« Calcul %s lancé » -> « %s computation started ») : lettre
-- simple ou accentuée (« è » -> « È »), après « ¿ » ou « ¡ » en espagnol.
local function capital(fr, out)
  local a, a2 = fr:byte(1), fr:byte(2) or 0
  local upper = (a and a >= 65 and a <= 90) or (a == 195 and a2 >= 128 and a2 <= 158)
  if not upper then return out end
  local lead = (out:byte(1) == 194 and (out:byte(2) == 191 or out:byte(2) == 161)) and 2 or 0
  local b, b2 = out:byte(lead + 1), out:byte(lead + 2) or 0
  if b and b >= 97 and b <= 122 then
    return out:sub(1, lead) .. string.char(b - 32) .. out:sub(lead + 2)
  end
  if b == 195 and b2 >= 160 and b2 <= 190 and b2 ~= 183 then
    return out:sub(1, lead) .. string.char(195, b2 - 32) .. out:sub(lead + 3)
  end
  return out
end

-- Reste-t-il du français ? (lettres accentuées, mots courants) : seulement pour signaler un oubli.
local FRENCH_WORDS = { ' le ', ' la ', ' les ', ' des ', ' du ', ' de ', ' et ', ' un ', ' une ', ' pour ', ' avec ', ' sur ',
  ' au ', ' aux ', ' est ', ' pas ', ' ou ', ' dans ', ' votre ', ' vos ', ' avant ', ' tour ', ' tours ', 'meilleur', 'moyenne',
  ' sans ', ' puis ', ' rien ', ' piste', 'qualif ', 'qualif,', 'réglage' }
local function looksFrench(s)
  if type(s) ~= 'string' then return false end
  -- lettres accentuées (pas × ni ÷), œ
  if s:find('\195[\128-\150\152-\182\184-\191]') or s:find('\197[\146\147]') then return true end
  local padded = ' ' .. s:lower() .. ' '
  for _, w in ipairs(FRENCH_WORDS) do
    if padded:find(w, 1, true) then return true end
  end
  return false
end

M.looksFrench = looksFrench

-- Reste-t-il du français dans un texte espagnol, italien ou allemand ? Les mots et les accents que la langue partage
-- avec le français n'y comptent pas (« la », « de », « un » en espagnol, « des », « du » en allemand…).
local SHARED = {
  es = { [' la '] = true, [' le '] = true, [' les '] = true, [' de '] = true, [' un '] = true, [' sur '] = true, [' vos '] = true },
  it = { [' la '] = true, [' le '] = true, [' un '] = true, [' de '] = true },
  de = { [' des '] = true, [' du '] = true, [' piste'] = true },
}
-- accents propres au français (â ç ê ë î ï ô û, œ) ; é è à ù aussi en allemand, è à ù aussi en espagnol
local ONLY_FR = '\195[\130\135\138\139\142\143\148\155\162\167\170\171\174\175\180\187]'
local MORE_FR = { de = '\195[\128\136\137\153\160\168\169\185]', es = '\195[\128\136\153\160\168\185]' }
local function looksFrenchIn(lang)
  local shared, more = SHARED[lang] or {}, MORE_FR[lang]
  return function(s)
    if type(s) ~= 'string' then return false end
    if s:find(ONLY_FR) or s:find('\197[\146\147]') or (more and s:find(more)) then return true end
    local padded = ' ' .. s:lower() .. ' '
    for _, w in ipairs(FRENCH_WORDS) do
      if not shared[w] and padded:find(w, 1, true) then return true end
    end
    return false
  end
end
M.looksFrenchIn = function(lang, s) return (lang == 'en' and looksFrench or looksFrenchIn(lang))(s) end

-- Mots propres au français pour une langue : mots (3 octets et plus) des textes français du dictionnaire qu'aucune
-- traduction n'emploie (23/12/2026 : « illisible » ou « glissement admis », sans accent, passaient pour de l'espagnol).
-- Renvoie une fonction : premier mot français d'un texte, ou nil. Chemins, fichiers et noms de sections n'y comptent pas.
local WORD = '[%a\128-\255]+'
function M.frenchWords(dict)
  local french = {}
  for fr in pairs(dict) do
    for word in fr:lower():gmatch(WORD) do
      if #word >= 3 then french[word] = true end
    end
  end
  for _, text in pairs(dict) do
    for word in text:lower():gmatch(WORD) do french[word] = nil end
  end
  return function(s)
    if s:find('[/\\_%.]') then
      s = s:gsub('%a:[/\\][^;,()]*', ' '):gsub('[%w_%-]+%.%l%l%l', ' '):gsub('%w+_[%w_]*', ' ')
    end
    for word in s:lower():gmatch(WORD) do
      if french[word] then return word end
    end
    return nil
  end
end

-- Tables d'une langue, construites à la première utilisation (dictionnaire chargé puis indexé).
local packs = {}
local function pack(lang)
  local P = packs[lang]
  if P then return P end
  P = { lang = lang, exact = {}, learned = {}, learnedCount = 0, byLead = {}, noLead = {}, generic = {}, cache = {},
    cacheSize = 0, outputs = {}, outputsSize = 0, leftover = lang == 'en' and looksFrench or looksFrenchIn(lang) }
  local ok, dict = pcall(require, MODULES[lang])
  dict = ok and type(dict) == 'table' and dict or {}
  index(dict, P)
  -- anglais : détecteur inchangé ; autres langues : aussi par le vocabulaire (accents et petits mots partagés)
  if lang ~= 'en' then
    local base, french = P.leftover, M.frenchWords(dict)
    P.leftover = function(s) return base(s) or french(s) ~= nil end
  end
  packs[lang] = P
  return P
end

-- Tables dont se servent les fonctions de traduction ci-dessous (celles de la langue en cours, ou d'une autre le
-- temps de M.to).
local active
local function activate(P)
  active = P
  exact, learned, byLead, noLead, generic, leftover = P.exact, P.learned, P.byLead, P.noLead, P.generic, P.leftover
end
-- Tables de la langue choisie (l'anglais tant qu'aucune n'est choisie ; le français n'a rien à traduire).
local current
local function chosen()
  if current == nil then
    current = pack(M.lang == 'fr' and 'en' or M.lang)
    activate(current)
  end
  return current
end

local bySentences, full

-- Un trou qui contient une fin de phrase ou de ligne a sans doute avalé du texte d'une autre phrase : le modèle n'est
-- alors retenu qu'en second choix, après le découpage en phrases.
local function whole(c)
  return not (c:find(' ; ', 1, true) or c:find('\n', 1, true) or c:find('. ', 1, true))
end

local function tryPatterns(list, s, depth, strict)
  local first = nil
  for _, p in ipairs(list) do
    if (p.lead == '' or s:sub(1, #p.lead) == p.lead) and (p.need == '' or s:find(p.need, 1, true)) then
      local caps = { s:match(p.pattern) }
      local ok = caps[1] ~= nil
      if ok and strict then
        for _, c in ipairs(caps) do ok = ok and whole(c) end
      end
      if ok then
        for i, c in ipairs(caps) do
          if c ~= '' then caps[i] = full(c, depth + 1) or c end
        end
        local out = capital(s, fill(p.en, caps))
        -- un modèle qui laisse du français : au premier niveau, le suivant peut mieux découper
        if depth > 0 or not leftover(out) then return out end
        first = first or out
      end
    end
  end
  return first
end

-- Modèle précis (début du texte d'abord, puis les autres).
local function precise(s, depth, strict)
  local list = #s >= LEAD and byLead[s:sub(1, LEAD)]
  return (list and tryPatterns(list, s, depth, strict)) or tryPatterns(noLead, s, depth, strict)
end

-- Texte fait de plusieurs phrases ou lignes : chacune traduite.
local SEPARATORS = { '\n', '. ', ' ; ', ' — ' }
function bySentences(s, depth)
  for _, sep in ipairs(SEPARATORS) do
    local start, parts = 1, {}
    while true do
      local i, j = s:find(sep, start, true)
      if i == nil then break end
      parts[#parts + 1] = s:sub(start, sep == '. ' and i or (i - 1))
      start = j + 1
    end
    if #parts > 0 then
      parts[#parts + 1] = s:sub(start)
      local out = {}
      for k, part in ipairs(parts) do
        out[k] = (part ~= '' and full(part, depth + 1)) or part
      end
      return table.concat(out, sep == '. ' and ' ' or (sep == ' ; ' and '; ' or sep))
    end
  end
  return nil
end

-- Texte entier : phrase exacte, modèle précis aux trous sans fin de phrase, phrase par phrase, modèle précis
-- quelconque, modèle générique (« %s : %s »…), ou nil.
-- Le premier découpage qui ne laisse rien en français est retenu, sinon le premier trouvé.
local STEPS = {
  function(s, depth) return precise(s, depth, true) end,
  function(s, depth) return bySentences(s, depth) end,
  function(s, depth) return precise(s, depth, false) end,
  function(s, depth) return depth <= 4 and tryPatterns(generic, s, depth, false) or nil end,
}
function full(s, depth)
  local e = exact[s] or learned[s]
  if e then return e end
  if depth > 7 or #s < 2 then return nil end
  local first = nil
  for _, step in ipairs(STEPS) do
    local out = step(s, depth)
    if out then
      if depth > 0 or not leftover(out) then return out end
      first = first or out
    end
  end
  return first
end

-- Apprend la traduction d'une phrase calculée (le module qui la calcule la connaît dans chaque langue).
function M.remember(fr, text, lang)
  lang = lang or 'en'
  if type(fr) ~= 'string' or type(text) ~= 'string' or lang == 'fr' or not MODULES[lang] then return end
  local P = pack(lang)
  if P.learned[fr] == text then return end
  if P.learnedCount >= LEARNED_MAX then
    for k in pairs(P.learned) do P.learned[k] = nil end
    P.learnedCount = 0
  end
  P.learned[fr], P.learnedCount = text, P.learnedCount + 1
  P.cache[fr] = nil
end

-- Texte dans une langue donnée, quelle que soit la langue choisie.
function M.to(lang, s)
  if type(s) ~= 'string' or s == '' or lang == 'fr' or not MODULES[lang] then return s end
  local back = active or chosen()
  activate(pack(lang))
  local out = full(s, 0) or s
  activate(back)
  return out
end

-- Texte en anglais quelle que soit la langue choisie.
function M.en(s)
  return M.to('en', s)
end

-- Oublie les traductions déjà faites (banc : oublis comptés depuis le début).
function M.reset()
  for _, P in pairs(packs) do P.cache, P.cacheSize = {}, 0 end
end

function M.set(lang)
  lang = M.NAMES[lang] and lang or 'en'
  if lang == M.lang and current then return end
  M.lang = lang
  if lang ~= 'fr' then
    current = pack(lang)
    activate(current)
  end
end

-- Texte dans la langue choisie (le texte français tel quel en français).
function M.t(s)
  if M.lang == 'fr' or type(s) ~= 'string' or s == '' then return s end
  local P = current or chosen()
  local hit = P.cache[s]
  if hit then return hit end
  if P.outputs[s] then return s end
  M.computed = M.computed + 1
  if M.recent then M.recent[#M.recent + 1] = s end
  local out = full(s, 0) or s
  if M.misses and not (exact[s] or learned[s]) and leftover(out) then M.misses[s] = out end
  -- banc : textes laissés tels quels qui contiennent des mots (à relire : français sans accent ?)
  if M.unmatched and out == s and s:find('%l%l%l%l') then M.unmatched[s] = true end
  if P.cacheSize >= CACHE_MAX then
    P.cache, P.cacheSize = {}, 0
  end
  P.cache[s], P.cacheSize = out, P.cacheSize + 1
  if out ~= s then P.cache[out], P.cacheSize = out, P.cacheSize + 1 end
  return out
end

-- Modèle français traduit puis rempli (string.format).
function M.f(fmt, ...)
  local translated = M.t(fmt)
  local out
  if translated:find('{%d}') then
    -- traduction qui change l'ordre (« {2} … {1} ») : chaque trou mis en forme selon le format français, puis placé
    local args, caps, i = { ... }, {}, 0
    for spec in fmt:gmatch('%%[%-%+ #0]*%d*%.?%d*[sdifgeExXq]') do
      i = i + 1
      caps[i] = string.format(spec, args[i])
    end
    out = fill(translated, caps)
  else
    out = string.format(translated, ...)
  end
  if M.lang ~= 'fr' then
    local P = current or chosen()
    if not P.outputs[out] then
      if P.outputsSize >= OUTPUTS_MAX then P.outputs, P.outputsSize = {}, 0 end
      P.outputs[out], P.outputsSize = true, P.outputsSize + 1
    end
  end
  return out
end

return M
