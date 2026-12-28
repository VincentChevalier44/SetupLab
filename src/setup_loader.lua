-- Contrôle du chargement en deux temps. L'acceptation d'une demande par AC n'atteste ni la légalité
-- ni la prise en compte du carburant et des aides. Ne publier un état chargé qu'après ce constat.
local Util = require('src/util')
local Identity = require('src/setup_identity')
local M = {}

function M.legal(host)
  local ok, state, reason = Util.call(Util.get(host.ac, 'getCarSetupState'))
  if ok and state == 'legal' then return true end
  if ok and state == 'illegal' then
    local why = type(reason) == 'string' and reason ~= '' and (' (' .. Util.truncate(reason, 120) .. ')') or ''
    return false, 'setup illégal' .. why, 'illegal'
  end
  if ok and state == 'validating' then return false, 'validation en cours', 'validating' end
  return false, 'légalité du setup inconnue', 'unknown'
end

function M.observe(host, current)
  local carId
  if host.requireSession then
    local ok, id = Util.call(Util.get(host.ac, 'getCarID'), 0)
    if not ok or not Util.isSafeId(id) then return nil, 'voiture indisponible', 'unknown' end
    carId = id
  end
  local actual, problem = Identity.parse(current, carId)
  if not actual then return nil, problem, 'unknown' end
  if host.checkLive then
    local ok, why, state = host.checkLive(actual)
    if not ok then return nil, why, state end
  end
  return actual
end

function M.verify(host, current, target)
  local legal, why, state = M.legal(host)
  if not legal then return false, why, state end
  local actual, problem, status = M.observe(host, current)
  if not actual then return false, problem, status end
  local same, section = Identity.matches(actual, target)
  if same then same, section = Identity.matches(target, actual) end
  if not same and Identity.aids[section] then return false, 'aide non confirmée (' .. section .. ')', 'aid' end
  if not same and (not section or actual[section] == nil or not target or target[section] == nil) then
    return false, section or 'setup illisible', 'unknown'
  end
  return same, section, same and 'verified' or 'mismatch'
end

-- Fin du délai de vérification : si seuls des réglages propres au script de la voiture diffèrent du fichier, c'est elle qui
-- les a changés. Ils sont notés, et la vérification suivante réussit. Renvoie leurs noms, ou nil.
function M.adoptScriptItems(host, current, target)
  if not M.legal(host) then return nil end
  local moved = Identity.scriptMoved((M.observe(host, current)), target)
  if not moved then return nil end
  local names = {}
  for key, value in pairs(moved) do
    Identity.moving[key] = value
    names[#names + 1] = key
  end
  table.sort(names)
  return names
end

function M.ready(host, current, target)
  if not target then return false end
  local wanted, _, model = Identity.parse(target)
  if not wanted then return false end
  if model and host.requireSession then
    local ok, id = Util.call(Util.get(host.ac, 'getCarID'), 0)
    if not ok or model ~= id then return false end
  end
  local same = M.verify(host, current, wanted)
  return same
end

function M.waiting(check)
  if check.state == 'validating' then return 'Validation du setup par CSP en cours…' end
  if check.state == 'unknown' then return 'Chargement en attente de valeurs vérifiables…' end
  return 'Chargement demandé : vérification du setup en cours…'
end

return M
