-- Les volumes et la faisabilité sont déterminés avant toute approximation du simulateur de relais.
local Util = require('src/util')
local Space = require('src/setup_space')
local StintSim = require('src/stint_sim')
local K = require('src/config').K
local M = {}
local min, max, floor = math.min, math.max, math.floor

-- Une division de décimaux peut placer un nombre entier de tours juste avant ou après sa valeur.
-- Ne rectifier que le bruit numérique, avant de choisir le plancher du relais ou le plafond de la course.
local function lapRatio(total, perLap)
  local ratio = total / perLap
  local nearest = floor(ratio + 0.5)
  if nearest >= 1 and math.abs(ratio - nearest) <= 1e-12 then return nearest end
  return ratio
end

-- Écart de crans du réglage FUEL donnant au moins liters (le plus petit), borné à la plage du cran.
function M.fuelDelta(space, liters)
  local var = space.byKey.fuel
  if var == nil then return nil, nil end
  for d = var.rangeLo, var.rangeHi do
    local value = Space.physical(var, d)
    if value and value >= liters - 1e-9 then return d, value end
  end
  return var.rangeHi, Space.physical(var, var.rangeHi)
end

local function finitePositive(x)
  return Util.isFinite(x) and x > 0
end

-- Le curseur, les deux fenêtres et le calcul utilisent le même arrondi et le même plafond.
local function byTime(minutes, lapTime, extra)
  if not (finitePositive(minutes) and finitePositive(lapTime)) then return nil end
  local laps = math.ceil(lapRatio(min(minutes, K.raceMaxMinutes) * 60, lapTime))
  return min(K.raceMaxLaps, laps + 1 + (extra and 1 or 0))
end

function M.sessionLaps(s, lapTime)
  if not s or s.type ~= K.sessionTypeRace then return nil end
  local laps = Util.isFinite(s.laps) and s.laps >= 1 and min(floor(s.laps), K.raceMaxLaps) or nil
  if laps and not s.isTimedRace then return laps, false end
  local timed = byTime(s.durationMinutes, lapTime, s.hasAdditionalLap)
  if timed then return timed, true end
  return laps, false
end

-- Nombre de tours de la course, source et indication d'une valeur supposée.
function M.raceLaps(settings, sessions, lapTime)
  if settings.raceLaps > 0 then return min(settings.raceLaps, K.raceMaxLaps), 'réglage', false end
  local configured = byTime(settings.raceMinutes, lapTime)
  if configured then
    return configured, 'durée réglée (' .. Util.fmt(settings.raceMinutes, 0) .. ' min)', false
  end
  for _, s in ipairs(sessions or {}) do
    local laps, timed = M.sessionLaps(s, lapTime)
    if timed then return laps, 'séance de course (' .. Util.fmt(s.durationMinutes, 0) .. ' min)', false end
    if laps then return laps, 'séance de course', false end
  end
  return K.raceDefaultLaps, 'supposée : aucune course dans la séance, régler la durée', true
end

-- Relais maximal imposé par les règles d'AdvancedIA (1.5.12) : arrêts obligatoires (settings.ruleStops), durée
-- maximale d'un relais (settings.ruleMaxStintMin, au tour prévu). Renvoie le plafond (laps sans règle) et les règles
-- appliquées ({ stops, maxStintMin }, nil sans règle).
function M.ruleStintCap(laps, settings, lapTime)
  local cap, rules = laps, nil
  local stops = settings.ruleStops
  if Util.isFinite(stops) and stops >= 1 then
    cap = min(cap, max(1, math.ceil(laps / (floor(stops) + 1))))
    rules = { stops = floor(stops) }
    if rules.stops >= laps then rules.problem = 'Trop d’arrêts obligatoires pour la distance de course.' end
  end
  local minutes = settings.ruleMaxStintMin
  if Util.isFinite(minutes) and minutes > 0 and Util.isFinite(lapTime) and lapTime > 0 then
    local allowed = lapRatio(minutes * 60, lapTime)
    cap = min(cap, max(1, floor(allowed)))
    rules = rules or {}
    rules.maxStintMin = minutes
    if allowed < 1 then rules.problem = 'Un tour dépasse la durée maximale du relais.' end
  end
  if rules and rules.problem then rules.impossible = true end
  return cap, rules
end

-- Plan du relais et carburant de course (§10.6).
-- Consommation par tour : mesurée sur un tour du setup de référence, sinon CSP, sinon modèle (marge
-- supplémentaire) ; jamais sous la valeur CSP. Seule la simulation de masse est bornée. Inconnue : carburant actuel conservé.
-- Sans mesure ni CSP, le carburant ne descend jamais sous l'actuel (§0.6). Relais limité par le
-- réservoir (plage du cran FUEL), ou par le carburant actuel si le cran n'est pas réglable.
-- Durée : tour prévu = le plus court du meilleur tour mesuré et du tour simulé (facteurs calibrés).
function M.plan(p, lapTime, modelPerLap)
  local args, race = p.args, p.race
  -- relais maximal d'une règle (audit du 14/11/2026) : converti en tours avec le tour le plus lent des deux, pour ne
  -- jamais dépasser la durée permise ; la durée de course, elle, avec le plus rapide (plus de tours, plus de carburant)
  local ruleLap = lapTime
  if finitePositive(race.lapTimeMeasured) then
    if race.lapTimeMeasured < lapTime then lapTime = race.lapTimeMeasured else ruleLap = race.lapTimeMeasured end
  end
  local laps, lapsSource, assumed = M.raceLaps(args.settings, race.sessions, lapTime)
  local csp = finitePositive(race.fuelPerLapCsp) and race.fuelPerLapCsp or nil
  local perLap, source = nil, nil
  if finitePositive(race.fuelPerLapMeasured) then
    perLap, source = race.fuelPerLapMeasured, 'mesure'
  elseif csp then
    perLap, source = csp, 'CSP'
  elseif finitePositive(modelPerLap) then
    perLap, source = modelPerLap, 'modèle'
  end
  if perLap and csp and csp > perLap then perLap, source = csp, 'CSP (plancher)' end
  -- Conserver la consommation et la provenance pour le dimensionnement, y compris au-delà du domaine.
  local bounded = perLap and perLap > K.raceMaxFuelPerLap and perLap or nil
  local simulated = min(perLap or 0, K.raceMaxFuelPerLap)
  local margin = args.settings.fuelMarginPct / 100 + (source == 'modèle' and K.raceFuelMarginModel or 0)
  local var = args.space.byKey.fuel
  local current = p.setup.fuel
  local need = perLap and perLap * (1 + margin) or 0
  -- règles de course d'AdvancedIA (1.5.12) : relais plafonné par les arrêts obligatoires et la durée maximale d'un relais
  local cap, rules = M.ruleStintCap(laps, args.settings, ruleLap)
  local stintLaps = cap
  local fuelDelta, fuelStart, note = nil, current, nil
  -- réserve (14/11/2026, base commune des apps) : un tour et des litres de sécurité en plus du relais
  local reserveLaps, safety = K.raceFuelReserveLaps, K.raceFuelSafetyLiters
  local free = laps -- relais permis par le carburant seul (raison des arrêts, relecture du 15/11/2026)
  local function stintFrom(liters)
    free = Util.clamp(floor(lapRatio(liters - safety, need)) - reserveLaps, 1, laps)
    return min(free, cap)
  end
  -- faisabilité (audit R02 du 21/12/2026) : « réserve » (relais, tour de réserve et litres de sécurité tenus), « réserve
  -- réduite » (le relais tient, pas toute la réserve), « impossible » (pas même un tour), « indéterminé » (consommation
  -- ou capacité inconnue) ; litres manquants et tours possibles réservoir plein
  local fuelState, missing, possible, full = 'indéterminé', nil, nil, nil
  local function feasibility(capacity, start)
    if not (perLap and perLap > 0 and Util.isFinite(capacity) and capacity >= 0) then return end
    full = capacity
    possible = floor(lapRatio(capacity, perLap))
    local wanted = (stintLaps + reserveLaps) * need + safety
    if possible < 1 then
      fuelState, missing = 'impossible', perLap - capacity
    elseif Util.isFinite(start) and start + 1e-6 < wanted then
      fuelState, missing = 'réserve réduite', wanted - start
    else
      fuelState = 'réserve'
    end
  end
  if perLap == nil then
    note = 'consommation inconnue : carburant actuel conservé (rouler un tour pour la mesurer)'
  elseif var == nil then
    if need > 0 and Util.isFinite(current) then stintLaps = stintFrom(current) end
    note = 'carburant non réglable dans le setup : ' .. Util.fmt((laps + reserveLaps) * need + safety, 1) .. ' L nécessaires'
    feasibility(current, current)
  else
    local tank = Space.physical(var, var.rangeHi)
    if need > 0 and tank and tank > 0 then stintLaps = stintFrom(tank) end
    local target = (stintLaps + reserveLaps) * need + safety
    if source == 'modèle' and current and current > target then
      target = current
      note = 'consommation estimée par le modèle : carburant jamais réduit sous l\'actuel (§0.6)'
    end
    if current and (bounded or (args.pinned and args.pinned.fuel)) then target = max(current, target) end
    fuelDelta, fuelStart = M.fuelDelta(args.space, target)
    feasibility(tank, fuelStart)
  end
  if fuelState == 'impossible' then
    note = 'relais impossible : réservoir plein ' .. Util.fmt(full, 1) .. ' L pour ' .. Util.fmt(perLap, 2)
      .. ' L par tour, il manque ' .. Util.fmt(missing, 1) .. ' L pour boucler un tour'
  elseif fuelState == 'réserve réduite' then
    note = 'réserve réduite : ' .. Util.fmt(fuelStart, 1) .. ' L au départ, il manque ' .. Util.fmt(missing, 1)
      .. ' L pour la réserve (' .. reserveLaps .. ' tour et ' .. Util.fmt(safety, 0) .. ' L)'
      .. (possible and (' ; ' .. possible .. ' tour(s) au plus réservoir plein') or '')
  end
  if bounded then
    note = (note and (note .. ' ; ') or '') .. 'consommation de ' .. Util.fmt(bounded, 1) .. ' L par tour hors du domaine '
      .. 'du modèle. Simulation limitée à ' .. Util.fmt(simulated, 0) .. ' L par tour. Autonomie calculée sur la valeur réelle.'
  end
  -- raison des arrêts : la règle quand elle en impose plus que le carburant seul
  local stopsBy = 'réservoir'
  if rules and max(rules.stops or 0, math.ceil(laps / stintLaps) - 1) > math.ceil(laps / free) - 1 then stopsBy = 'règle' end
  -- usure : km virtuels par tour mesurés (setup de référence), sinon longueur × taux d'usure (à confirmer)
  local kmF, kmR, kmSource = race.kmPerLapF, race.kmPerLapR, 'mesure'
  if not (Util.isFinite(kmF) and Util.isFinite(kmR) and kmF >= 0 and kmR >= 0) then
    local rate = Util.clamp(Util.finiteOr(race.wearRate, 1), 0, K.maxSessionRate)
    kmF = args.track.length / 1000 * rate * K.raceWearKmPerLapDefault
    kmR, kmSource = kmF, 'longueur × taux d\'usure (à confirmer)'
  end
  local slip = Util.clamp(Util.finiteOr(race.slipstream, 1), 0, 1)
  local plan = StintSim.plan({
    laps = stintLaps, fuelStart = fuelStart, fuelPerLap = simulated, actualFuelPerLap = perLap,
    kmPerLapF = kmF, kmPerLapR = kmR,
    trafficFraction = args.settings.drsTrafficPct / 100, slipstreamDrag = K.raceSlipstreamDrag * slip,
    dirtyAirLift = K.raceDirtyAirLift, drs = p.drs,
  })
  local info = {
    laps = laps, lapsSource = lapsSource, assumed = assumed, stintLaps = stintLaps,
    stops = min(laps - 1, max(rules and rules.stops or 0, math.ceil(laps / stintLaps) - 1)),
    stopsBy = stopsBy,
    lapTime = lapTime, fuelStart = fuelStart, fuelDelta = fuelDelta, fuelPerLap = perLap, fuelSource = source or 'inconnue',
    simulatedFuelPerLap = simulated, fuelNote = note, margin = margin, reserveLaps = reserveLaps, safetyLiters = safety,
    fuelState = fuelState, fuelMissing = missing, fuelLapsPossible = possible, fuelPerLapBounded = bounded,
    kmPerLapF = kmF, kmPerLapR = kmR, kmSource = kmSource,
    trafficFraction = plan.trafficFraction, slipstream = slip, tyreTemp = 'plateau de la courbe de performance (A19)',
    drs = p.drs, rules = rules,
  }
  return plan, info
end

function M.blocker(result)
  local info = result and result.race
  if info and info.fuelState == 'impossible' then return info.fuelNote or 'Autonomie insuffisante pour un tour.' end
  if info and info.rules then return info.rules.problem end
  return nil
end

return M
