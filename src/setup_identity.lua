-- Représentation commune des crans CSP, des fichiers AC et des copies à restaurer.
-- La signature de télémétrie exclut le carburant. Elle ne sert jamais de preuve d'identité d'un fichier.
local Util = require('src/util')
local K = require('src/config').K
local M = {}

-- Réglages que le script de la voiture change lui-même après un chargement (vu en jeu le 28/12/2026 : un seul sur 2 341,
-- « Dummy Cam »). Clé -> valeur du dernier fichier chargé : ils ne comptent plus dans les comparaisons, et la signature garde
-- la valeur du fichier, pour que les tours restent rattachés à ce setup. Seulement les réglages propres aux scripts.
M.moving = {}
local SCRIPT_ITEM = '^CUSTOM_SCRIPT_ITEM_'

M.aids = { ABS = true, TRACTION_CONTROL = true }
local bareFor = nil -- voiture pour laquelle CSP ne donne sa copie du setup que sans informations annexes
local limits = { FUEL = 'maxFuel', ABS = 'absModes', TRACTION_CONTROL = 'tractionControlModes' }

-- La locale n'est chargée qu'en présence d'un libellé et non d'un nom interne.
function M.key(name, locale)
  if type(name) ~= 'string' or name == '' then return nil end
  if locale and not name:match('^[%u%d_]+$') then
    if type(locale) == 'function' then locale = locale() end
    name = type(locale) == 'table' and locale[name] or name
  end
  local code = name:upper()
  if code == 'COMPOUND' or code == 'TYRES' then return 'TYRES' end
  if code == 'CAR' or code == '__EXT_PATCH' or code == 'FUEL' or M.aids[code] then return code end
  if code == 'FINAL_RATIO' or code == 'INTERNAL_FINAL_RATIO' or code == 'FINAL_GEAR_RATIO' then return 'FINAL_GEAR_RATIO' end
  if code:match('^GEAR_%d+$') then return code end
  local n = tonumber(code:match('^INTERNAL_GEAR_(%d+)$'))
  if n and n >= 2 and n < 1000 then return 'GEAR_' .. (n - 1) end
  return name
end

-- Nom d'un cran donné par CSP. Dans les fichiers d'AC, INTERNAL_GEAR_0 est la marche arrière, 1 le point mort et 2 la
-- première. Chez un joueur (capture du 27/12/2026, bêta 2.0.7), CSP nomme la première INTERNAL_GEAR_1 : un point mort n'a
-- pas de rapport à régler, donc ce nom dans la liste dit que CSP y compte les vitesses à partir de 1. Décidé sur la liste
-- entière et sur les noms bruts (jamais sur un libellé traduit), pour les crans seulement : les fichiers gardent M.key.
function M.gearsFromOne(list)
  local fromOne = false
  for i = 1, #list do
    local sp = Util.get(list, i)
    local name = Util.get(sp, 'name')
    if type(name) == 'string' then
      if name:match('^GEAR_%d+$') then return false end
      if name == 'INTERNAL_GEAR_1' then fromOne = true end
    end
  end
  return fromOne
end

function M.spinnerKey(name, fromOne, locale)
  local n = fromOne and type(name) == 'string' and tonumber(name:match('^INTERNAL_GEAR_(%d+)$')) or nil
  if n and n >= 1 and n < 1000 then return 'GEAR_' .. n end
  return M.key(name, locale)
end

-- Sans copie du setup par CSP, rien ne confirme cette numérotation. setup.ini la confirme s'il a exactement ces vitesses.
-- Renvoie le premier nom non confirmé, ou nil.
function M.unprovenGear(spinners, setupIni)
  local count, first = 0, nil
  local sections = type(setupIni) == 'table' and setupIni.sections or {}
  for _, sp in ipairs(spinners) do
    if sp.gearFromOne then
      count = count + 1
      if not sections[sp.name] then first = first or sp.sourceName end
    end
  end
  if count == 0 then return nil end
  if first then return first end
  return sections['GEAR_' .. (count + 1)] and 'INTERNAL_GEAR_1' or nil
end

function M.section(name, locale)
  local key = M.key(name, locale)
  if not key or not key:match('^[%w_]+$') then return nil end
  if key == 'FINAL_GEAR_RATIO' then return 'FINAL_RATIO' end
  local n = tonumber(key:match('^GEAR_(%d+)$'))
  if n and n < 1000 then return 'INTERNAL_GEAR_' .. (n + 1) end
  return key
end

function M.fileValue(file, name)
  if not (file and file.sections) then return nil end
  local entry = file.sections[name]
  if entry and entry.VALUE ~= nil then return Util.parseNumber(entry.VALUE), name end
  local key = M.key(name)
  if not key then return nil end
  entry = file.sections[key]
  if entry and entry.VALUE ~= nil then return Util.parseNumber(entry.VALUE), key end
  local alt = M.section(key)
  entry = file.sections[alt]
  if entry and entry.VALUE ~= nil then return Util.parseNumber(entry.VALUE), alt end
  if key == 'TYRES' then return Util.iniNumber(file, 'COMPOUND', 'VALUE', nil), 'COMPOUND' end
  if key == 'FINAL_GEAR_RATIO' then
    return Util.iniNumber(file, 'INTERNAL_FINAL_RATIO', 'VALUE', nil), 'INTERNAL_FINAL_RATIO'
  end
  return nil
end

-- Un fichier de setup est plus strict que les fichiers de données des mods. Aucun préfixe numérique,
-- aucune troncature et aucune section en double, y compris via deux noms du même rapport.
local function integer(s)
  if #s > Util.LIMITS.numberChars or not (s:match('^[+-]?%d+$') or s:match('^[+-]?%d+%.0+$')) then return nil end
  local v = tonumber(s)
  if Util.isFinite(v) and math.abs(v) <= 2147483647 then return v end
  return nil
end

function M.header(line)
  local source = line:gsub('^\239\187\191', '')
  local name = source:match('^%s*%[([^%[%]]+)%]%s*;') or source:match('^%s*%[([^%[%]]+)%]%s*$')
  if name then return M.key(Util.trim(name)) end
  return nil
end

function M.parse(text, carId)
  if type(text) ~= 'string' or #text > K.maxTextBytes or text:find('\0', 1, true) then return nil, 'fichier illisible' end
  local values, seen, count = {}, {}, 0
  local section, fields, keys, model
  if text:sub(1, 3) == '\239\187\191' then text = text:sub(4) end
  for line in text:gmatch('[^\r\n]+') do
    if #line > Util.LIMITS.lineChars then return nil, 'fichier illisible' end
    local s = Util.trim(line:match('^[^;]*'))
    if s ~= '' and s:sub(1, 1) ~= '/' and s:sub(1, 1) ~= '#' then
      local header = s:match('^%[([^%[%]]+)%]$')
      if header then
        section = M.key(Util.trim(header))
        count = count + 1
        if not section or count > K.maxSetupSections then return nil, 'fichier illisible' end
        local id = section:upper()
        if seen[id] then return nil, 'section en double (' .. section .. ')' end
        seen[id], fields, keys = true, {}, 0
      else
        local k, v = s:match('^([^=%[%]]+)=(.*)$')
        -- texte libre de la personne qui a partagé le setup : jamais une raison de refuser les réglages
        local free = section == 'ABOUT'
        if (not k and not free) or not section then return nil, 'fichier illisible' end
        k, v = Util.trim(k or ''), Util.trim(v or '')
        keys = keys + 1
        if free then
          k = nil
        elseif k == '' or keys > K.maxIniKeys or #v > K.maxValueChars or fields[k:upper()] then return nil, 'fichier illisible' end
        if k and (k:upper() == 'VALUE' or k:upper() == 'MODEL') and k:upper() ~= k then return nil, 'fichier illisible' end
        if k then fields[k:upper()] = true end
        if section == 'CAR' and k == 'MODEL' then
          model = v
        elseif section ~= 'CAR' and section ~= '__EXT_PATCH' and k == 'VALUE' then
          values[section] = integer(v)
          if values[section] == nil then return nil, 'valeur invalide (' .. section .. ')' end
        end
      end
    end
  end
  if seen.CAR and (not Util.isSafeId(model) or (carId and model ~= carId)) then
    return nil, 'voiture différente de celle du calcul'
  end
  for key in pairs(limits) do
    if seen[key] and (values[key] == nil or values[key] < 0) then return nil, 'valeur invalide (' .. key .. ')' end
  end
  if seen.TYRES and (values.TYRES == nil or values.TYRES < 0) then return nil, 'valeur invalide (TYRES)' end
  if next(values) == nil then return nil, 'aucun réglage dans le fichier' end
  return values, nil, model
end

function M.values(text)
  return M.parse(text) or {}
end

-- Beaucoup de mods ont une valeur d'origine hors de leur propre grille (pincement -13 pour un minimum de -180 et un pas
-- de 5) ou hors de leurs bornes, et AC avance de pas en pas depuis elle. La valeur montée ou d'origine est donc toujours
-- admise, et la grille part aussi de ces deux valeurs (retours de joueurs des 27 et 28/12/2026, bêta 2.0.7.1).
local function allowed(sp, v)
  if v == sp.value or v == sp.defaultValue then return true end
  local lo, hi, step = sp.min, sp.max, sp.step
  if (Util.isFinite(lo) and v < lo) or (Util.isFinite(hi) and v > hi) then return false end
  step = Util.isFinite(step) and step > 0 and step or 1
  local function aligned(from) return Util.isFinite(from) and (v - from) % step == 0 end
  return not Util.isFinite(lo) or aligned(lo) or aligned(sp.value) or aligned(sp.defaultValue)
end

-- Réglages que CSP lui-même donne autrement, ou pas du tout, dans sa copie du setup à la découverte : cette copie fait foi,
-- ils ne servent pas à refuser un fichier qui en vient. { [nom] = 'absent' | 'écart' }. Exception : les vitesses comptées à
-- partir de 1, dont la numérotation doit être confirmée par la copie.
function M.untold(d)
  local setup = d and d.setup
  local c = setup and not setup.textRebuilt and setup.file and setup.comparison
  if not c then return {} end
  if setup.untold then return setup.untold end
  local counted, out = {}, {}
  for _, sp in ipairs(setup.spinners or {}) do if sp.gearFromOne then counted[sp.name] = true end end
  for _, name in ipairs(c.missing or {}) do if not counted[name] then out[name] = 'absent' end end
  for _, m in ipairs(c.mismatched or {}) do if not counted[m.name] then out[m.name] = 'écart' end end
  setup.untold = out
  return out
end

function M.check(text, discovery)
  local d = discovery or {}
  local values, problem = M.parse(text, d.car and d.car.id)
  if not values then return problem end
  local missing, fitted = {}, {}
  local untold = M.untold(d)
  for _, sp in ipairs(d.setup and d.setup.spinners or {}) do
    local key = M.key(sp.name)
    local v = values[key]
    fitted[key] = sp.value
    if v == nil then
      if not M.aids[key] and untold[sp.name] ~= 'absent' then missing[#missing + 1] = sp.name end
    elseif untold[sp.name] ~= 'écart' and not allowed(sp, v) then
      return 'valeur invalide (' .. sp.name .. ')'
    end
  end
  if #missing > 0 then
    return 'réglages absents pour cette voiture : ' .. table.concat(missing, ', ', 1, math.min(#missing, 4))
      .. (#missing > 4 and ('… (' .. #missing .. ')') or '')
  end
  -- Les mods n'exposent pas toujours de cran pour le réservoir ou les aides.
  local car = d.carState
  if car and car.ok and car.values then
    for key, field in pairs(limits) do
      local limit = car.values[field]
      if values[key] and Util.isFinite(limit) and limit > 0 and values[key] > limit and values[key] ~= fitted[key] then
        return 'valeur invalide (' .. key .. ')'
      end
    end
  end
  if values.TYRES ~= nil then
    local compounds = d.carBase and d.carBase.compounds
    local known = not compounds or #compounds == 0 or values.TYRES == fitted.TYRES or values.TYRES == d.compoundIndex
    for _, c in ipairs(compounds or {}) do
      if c.index == values.TYRES then known = true break end
    end
    if not known then return 'valeur invalide (TYRES)' end
  end
  return nil, values
end

-- Copie du setup en cours donnée par CSP. Demandée avec ses informations annexes ([CAR], [__EXT_PATCH]), elle peut être vide
-- alors que la même demande sans elles donne tous les réglages : vu en jeu le 28/12/2026 (CSP 0.3.2-preview81, voiture à
-- 2 341 réglages, 0 octet contre 95 724), et sans doute la cause de l'issue n° 3. Il n'y manque alors que la voiture, ajoutée
-- ici. La forme qui a répondu est redemandée d'abord pour cette voiture. Renvoie le texte, nil, vrai si sans annexes ; ou nil
-- et la raison. caller : Util.call par défaut, Util.callHost depuis une tâche.
function M.currentCopy(host, caller)
  caller = caller or Util.call
  local fn = Util.get(host.ac, 'stringifyCurrentSetup')
  local okId, id = caller(Util.get(host.ac, 'getCarID'), 0)
  if not okId or type(id) ~= 'string' or not id:match('^[%w_%-%.]+$') then id = nil end
  local function bare()
    local ok, text = caller(fn, false, false)
    if not (ok and id and type(text) == 'string' and text:find('VALUE=', 1, true)) then return nil end
    if text:find('[CAR]', 1, true) then return text end
    return '[CAR]\nMODEL=' .. id .. '\n\n' .. text:gsub('^%s+', '')
  end
  if id and bareFor == id then
    local text = bare()
    if text then return text, nil, true end
  end
  local ok, text = caller(fn, true, false)
  if ok and type(text) == 'string' and #text > 0 then
    bareFor = nil
    return text
  end
  local why = ok and (type(text) == 'string' and 'vide' or ('type ' .. type(text))) or text
  local plain = bare()
  if plain then
    bareFor = id
    return plain, nil, true
  end
  return nil, why
end

-- Une valeur manquante n'est jamais égale à une valeur connue. Les aides sont contrôlées en dernier
-- pour pouvoir distinguer leur remplacement par le jeu d'un écart mécanique.
function M.matches(actual, wanted)
  if not actual or not wanted or not next(wanted) or not next(actual) then return false, nil end
  local aid
  for key, value in pairs(wanted) do
    if actual[key] ~= value and M.moving[key] == nil then
      if not M.aids[key] then return false, key end
      aid = aid or key
    end
  end
  return aid == nil, aid
end

-- Écarts entre la voiture et le fichier chargé, s'ils viennent tous de réglages propres au script : { clé = valeur du
-- fichier } ; sinon nil.
function M.scriptMoved(actual, wanted)
  if not actual or not wanted then return nil end
  local out = nil
  for key, value in pairs(wanted) do
    if actual[key] ~= value and M.moving[key] == nil then
      if actual[key] == nil or not key:match(SCRIPT_ITEM) then return nil end
      out = out or {}
      out[key] = value
    end
  end
  return out
end

function M.reset()
  M.moving, bareFor = {}, nil
end

function M.equal(a, b)
  return M.matches(a, b) and M.matches(b, a) or false
end

function M.sameValues(a, b, carId)
  local av = M.parse(a, carId)
  local bv = M.parse(b, carId)
  return M.equal(av, bv)
end

function M.signature(spinners, overrides, compoundIndex, ignored)
  ignored = ignored or K.signatureIgnored
  local parts = { 'TYRES=' .. tostring(compoundIndex) }
  for _, sp in ipairs(spinners) do
    local key = M.key(sp.name)
    if not ignored[key] then
      local value = overrides and overrides[key] or M.moving[key] or sp.value
      parts[#parts + 1] = key .. '=' .. tostring(value)
    end
  end
  table.sort(parts)
  return tostring(Util.hashString(table.concat(parts, ';')))
end

function M.valuesHash(text, carId)
  local values = M.parse(text, carId)
  if not values then return nil end
  local keys, parts = {}, {}
  for k in pairs(values) do keys[#keys + 1] = k end
  table.sort(keys)
  for i, k in ipairs(keys) do parts[i] = k .. '=' .. tostring(values[k]) end
  return Util.hashString(table.concat(parts, '\n'))
end

return M
