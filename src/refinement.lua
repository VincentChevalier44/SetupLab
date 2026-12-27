-- Les décisions du pilote portent sur tous les crans, carburant et aides compris.
local Config = require('src/config')
local Util = require('src/util')
local Identity = require('src/setup_identity')
local SetupSpace = require('src/setup_space')
local M = {}

local common = { 'compoundChoice', 'wetAidLevels', 'perfStab', 'wBal', 'wStab', 'wTraffic', 'wRob',
  'driverMarginPct', 'companionUse', 'ds' }
local raceKeys = { 'raceLaps', 'raceMinutes', 'fuelMarginPct', 'drsTrafficPct' }

function M.inputs(kind, settings, laps, rules, drsBlocked, context)
  local t = { kind = kind, context = context, drsBlocked = drsBlocked or nil }
  for _, key in ipairs(common) do t[key] = settings[key] end
  if kind == 'race' then
    for _, key in ipairs(raceKeys) do t[key] = settings[key] end
    if Util.isFinite(laps) then t.raceLaps, t.raceMinutes = laps, 0 end
    if rules then
      t.ruleStops, t.ruleMaxStintMin = rules.stops, rules.maxStintMin
      t.compoundChange = rules.compoundChange or nil
      if rules.allowed then
        local indices = {}
        for index, allowed in pairs(rules.allowed) do
          if allowed then indices[#indices + 1] = tostring(index) end
        end
        table.sort(indices)
        t.compoundsAllowed = table.concat(indices, ',')
      end
    end
  else
    t.fuelQualiLaps = settings.fuelQualiLaps
  end
  return t
end

function M.drift(before, after)
  if not before then return nil end
  if before.raceLaps ~= after.raceLaps then return 'Distance de course modifiée. Relancez le calcul.' end
  for k, v in pairs(before) do if v ~= after[k] then return 'Paramètres modifiés. Relancez le calcul.' end end
  for k, v in pairs(after) do if v ~= before[k] then return 'Paramètres modifiés. Relancez le calcul.' end end
  return nil
end

function M.key(text, bucket, fallback)
  local values = Identity.parse(text)
  if not values then return fallback end
  local keys = {}
  for k, v in pairs(values) do keys[#keys + 1] = k .. '=' .. tostring(v) end
  table.sort(keys)
  return (bucket or 'sec') .. '|' .. table.concat(keys, '\n')
end

function M.version(r, proposal)
  for _, entry in ipairs(r.history) do
    if entry.version and entry.status ~= 'périmée' and entry.bucket == proposal.bucket
        and Identity.sameValues(entry.text, proposal.text) then return entry.version end
  end
  return nil
end

function M.fuelChanged(result)
  local d = result and result.deltas
  return d and Util.isFinite(d.fuel) and d.fuel ~= 0 or false
end

-- Effets d'une version (décision de Vincent du 26/10/2026) : ses réglages changés regroupés (Config.effectGroups),
-- chacun gardé par défaut ; un groupe déjà trié garde son choix quand la version est mise à jour.
local function groupOfKind(kind)
  for _, g in ipairs(Config.effectGroups) do
    if g.kinds and g.kinds[kind] then return g end
  end
  return nil
end

-- Chaque réglage changé (item, clé : variable, « TYRES », « aid:section ») est gardé ou refusé ; un groupe est gardé si
-- tous ses réglages le sont. Un choix déjà fait est conservé quand la version est mise à jour.
function M.groups(e, previous)
  local keep = {}
  for _, g in ipairs(previous or {}) do
    for _, item in ipairs(g.items or {}) do keep[item.key] = item.keep end
  end
  local byKey, list = {}, {}
  local function add(def, item)
    local g = byKey[def.key]
    if g == nil then
      g = { key = def.key, label = def.label, items = {}, contribution = 0, keep = true }
      byKey[def.key] = g
    end
    item.required = item.change and item.change.required or false
    item.keep = item.required or keep[item.key] ~= false
    g.items[#g.items + 1] = item
    if item.change and item.change.contribution and not item.required then g.measured = true end
    g.contribution = g.contribution + (item.contribution or 0)
    g.keep = g.keep and item.keep
  end
  local other = Config.effectGroups[#Config.effectGroups]
  for _, c in ipairs(e.changeList or {}) do
    add(groupOfKind(c.var.kind) or other, { key = c.var.key, change = c, label = c.var.label, contribution = c.contribution or 0 })
  end
  if M.fuelChanged(e) then
    local var = e.disc and e.disc.space and e.disc.space.byKey.fuel
    if var then
      local from, to = SetupSpace.physical(var, 0), SetupSpace.physical(var, e.deltas.fuel)
      local c = { var = var, from = from, to = to, clicks = e.deltas.fuel, required = e.fuelRequired or nil }
      add(groupOfKind('fuel') or other, { key = 'fuel', change = c, label = 'Carburant', contribution = 0 })
    end
  end
  local compound = e.compound
  if compound and compound.changed then
    for _, def in ipairs(Config.effectGroups) do
      if def.compound then add(def, { key = 'TYRES', compound = true, label = 'Composé de pneus', contribution = 0 }) end
    end
  end
  local sections = {}
  for section in pairs(e.aids or {}) do sections[#sections + 1] = section end
  table.sort(sections)
  for _, section in ipairs(sections) do
    local aid = e.aids[section]
    if aid.to then
      for _, def in ipairs(Config.effectGroups) do
        if def.aids then
          add(def, { key = 'aid:' .. section, aid = section, label = section, from = aid.from, to = aid.to, contribution = 0 })
        end
      end
    end
  end
  for _, def in ipairs(Config.effectGroups) do
    if byKey[def.key] then list[#list + 1] = byKey[def.key] end
  end
  return list
end

-- Réglages gardés et nombre de réglages changés de la version.
function M.count(e)
  local n, kept = 0, 0
  for _, g in ipairs(e.groups or {}) do
    for _, item in ipairs(g.items) do
      n = n + 1
      if item.keep then kept = kept + 1 end
    end
  end
  return kept, n
end

-- Setup des seuls effets gardés : texte, signature et famille ; nil et la raison si impossible.
function M.selection(e)
  local kept, n = M.count(e)
  if kept == n or e.status == 'validée' then
    local problem = Identity.check(e.text, e.disc)
    if problem then return nil, problem end
    return { text = e.text, signature = e.signature, family = e.family, all = true }
  end
  local d = e.disc
  if not (d and d.space and e.deltas) then return nil, 'données de la version absentes' end
  local refused = {}
  for _, g in ipairs(e.groups) do
    for _, item in ipairs(g.items) do
      if not item.keep then
        if item.required or (item.change and item.change.required) then return nil, 'Réglage requis pour cette version.' end
        if item.change then refused[item.change.var.key] = true end
        if item.compound then refused.TYRES = true end
        if item.aid then refused['aid:' .. item.aid] = true end
      end
    end
  end
  local deltas = {}
  for key, value in pairs(e.deltas) do
    if not refused[key] then deltas[key] = value end
  end
  local values, errors = SetupSpace.values(d.space, deltas, { fuel = true })
  if #errors > 0 then return nil, table.concat(errors, ' ; ') end
  local compound = e.compound
  local tyres = d.compoundIndex
  if compound and compound.changed and not refused.TYRES then
    values.TYRES = compound.index
    tyres = compound.index
  end
  local text, why = SetupSpace.render(e.baseText, values)
  if text == nil then return nil, table.concat(why or {}, ' ; ') end
  for section, aid in pairs(e.aids or {}) do
    if aid.to and not refused['aid:' .. section] then values[section] = aid.to end
  end
  if e.aids then text = SetupSpace.renderOptional(text, values) end
  local parsed, problem = SetupSpace.verifyFile(d, text, values, tyres)
  if not parsed then return nil, problem end
  local signature = Identity.signature(d.setup.spinners, parsed, tyres)
  local family = Identity.signature(d.setup.spinners, parsed, tyres, Config.K.familyIgnored)
  return { text = text, signature = signature, family = family, refused = refused, all = false,
    deltas = deltas, compoundSlot = (compound and compound.changed and not refused.TYRES) and compound.slot or nil,
    compoundIndex = tyres }
end

function M.toggle(e, key, keep)
  for _, g in ipairs(e.groups or {}) do
    local whole = key == '*' or g.key == key
    g.keep = true
    for _, item in ipairs(g.items) do
      if whole or item.key == key then
        item.keep = item.required or (item.change and item.change.required) or keep == true
      end
      g.keep = g.keep and item.keep
    end
  end
end

return M
