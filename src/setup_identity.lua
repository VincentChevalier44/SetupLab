-- Représentation commune des crans CSP, des fichiers AC et des copies à restaurer.
-- La signature de télémétrie exclut le carburant. Elle ne sert jamais de preuve d'identité d'un fichier.
local Util = require('src/util')
local K = require('src/config').K
local M = {}

M.aids = { ABS = true, TRACTION_CONTROL = true }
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
        if not section or count > K.maxIniSections then return nil, 'fichier illisible' end
        local id = section:upper()
        if seen[id] then return nil, 'section en double (' .. section .. ')' end
        seen[id], fields, keys = true, {}, 0
      else
        local k, v = s:match('^([^=%[%]]+)=(.*)$')
        if not k or not section then return nil, 'fichier illisible' end
        k, v = Util.trim(k), Util.trim(v)
        keys = keys + 1
        if k == '' or keys > K.maxIniKeys or #v > K.maxValueChars or fields[k:upper()] then return nil, 'fichier illisible' end
        if (k:upper() == 'VALUE' or k:upper() == 'MODEL') and k:upper() ~= k then return nil, 'fichier illisible' end
        fields[k:upper()] = true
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

function M.check(text, discovery)
  local d = discovery or {}
  local values, problem = M.parse(text, d.car and d.car.id)
  if not values then return problem end
  local missing = {}
  for _, sp in ipairs(d.setup and d.setup.spinners or {}) do
    local key = M.key(sp.name)
    local v = values[key]
    if v == nil then
      if not M.aids[key] then missing[#missing + 1] = sp.name end
    else
      local lo, hi, step = sp.min, sp.max, sp.step
      step = Util.isFinite(step) and step > 0 and step or 1
      if (Util.isFinite(lo) and (v < lo or (v - lo) % step ~= 0)) or (Util.isFinite(hi) and v > hi) then
        return 'valeur invalide (' .. sp.name .. ')'
      end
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
      if values[key] and Util.isFinite(limit) and limit > 0 and values[key] > limit then
        return 'valeur invalide (' .. key .. ')'
      end
    end
  end
  if values.TYRES ~= nil then
    local compounds = d.carBase and d.carBase.compounds
    local known = not compounds or #compounds == 0
    for _, c in ipairs(compounds or {}) do
      if c.index == values.TYRES then known = true break end
    end
    if not known then return 'valeur invalide (TYRES)' end
  end
  return nil, values
end

-- Une valeur manquante n'est jamais égale à une valeur connue. Les aides sont contrôlées en dernier
-- pour pouvoir distinguer leur remplacement par le jeu d'un écart mécanique.
function M.matches(actual, wanted)
  if not actual or not wanted or not next(wanted) or not next(actual) then return false, nil end
  local aid
  for key, value in pairs(wanted) do
    if actual[key] ~= value then
      if not M.aids[key] then return false, key end
      aid = aid or key
    end
  end
  return aid == nil, aid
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
      local value = overrides and overrides[key] or sp.value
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
