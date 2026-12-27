-- Nouvelle simulation quand le pilote modifie une proposition. Même piste, météo, facteurs et déploiement
-- électrique pour la référence et les crans conservés. Une combinaison non simulable ne peut pas être écrite.
local Util = require('src/util')
local CarModel = require('src/car_model')
local Sim = require('src/laptime_sim')
local Stint = require('src/stint_sim')
local Space = require('src/setup_space')
local Optimizer = require('src/optimizer')
local Explain = require('src/explain')
local M = {}

local function copy(t)
  local out = {}
  for k, v in pairs(t or {}) do out[k] = v end
  return out
end

-- Ne pas retenir les grands tampons de simulation d'une recherche terminée.
function M.snapshot(p, baseAbs)
  return {
    conditions = copy(p.conditions), plan = p.racePlan, currentSlot = p.currentSlot,
    weights = copy(p.selectionWeights or p.weights), tyres = p.tyres, pressureAnchored = p.pressureAnchored,
    mask = p.selectionMask or p.simOpts and p.simOpts.ersMask, absActive = baseAbs, fuelNow = p.args.fuelNow,
  }
end

local function legal(eff)
  if not eff or eff.belowMinHeight then return false end
  for i = 2, eff.gearCount or 0 do
    local prev, top = eff.gearVmax[i - 1], eff.gearVmax[i]
    if not (Util.isFinite(prev) and Util.isFinite(top) and top > prev) then return false end
  end
  return true
end

function M.run(e, selected, ctx)
  local snapshot, d, original = e.snapshot, e.disc, e.originalView or e.view
  if not (snapshot and d and original) then return nil, 'Données de simulation indisponibles. Relancez le calcul.' end
  local base, track, space = d.carBase, d.trackModel, d.space
  local conditions = copy(snapshot.conditions)
  local factors = original.factorsUsed or CarModel.defaultFactors()
  conditions.factors = factors
  if selected.refused['aid:ABS'] then conditions.absActive = snapshot.absActive end
  local active = selected.compoundSlot or snapshot.currentSlot
  local function setupFor(deltas, slot)
    local s = Space.apply(space, CarModel.defaultSetup(base), deltas)
    if not space.byKey.fuel and Util.isFinite(snapshot.fuelNow) then s.fuel = snapshot.fuelNow end
    s.compound = slot
    return s
  end
  local target = setupFor(selected.deltas, active)
  local current = setupFor({ fuel = selected.deltas.fuel }, snapshot.currentSlot)
  local fuel = target.fuel
  local plan = snapshot.plan and copy(snapshot.plan)
  if not Util.isFinite(fuel) or fuel < 0 then return nil, 'Quantité de carburant inconnue.' end
  if plan then
    local info = original.race
    if not info or info.fuelState == 'impossible' or fuel + 1e-6 < plan.laps * (info.fuelPerLap or 0) then
      return nil, 'Autonomie insuffisante pour ce relais.'
    end
    plan.fuelStart = fuel
  elseif original.fuel and original.fuel.perLap and selected.refused.fuel and fuel < original.fuel.perLap then
    return nil, 'Autonomie insuffisante pour un tour.'
  end
  local p = { args = { base = base, track = track, space = space }, setup = current, conditions = conditions, vars = {},
    tyres = snapshot.tyres, pressureAnchored = snapshot.pressureAnchored, currentSlot = snapshot.currentSlot,
    ersSpec = conditions.ersSpec, deltas = {} }
  local mode = plan and 'race' or 'quali'
  local ersCurrent = Optimizer.ersPlanFor(p, mode, ctx)
  local mask = ersCurrent and ersCurrent.mask or snapshot.mask
  local function evaluate(setup, baseline)
    local eff = CarModel.configure(base, setup, conditions, ctx.tick, nil)
    if not legal(eff) then return nil end
    local time, stint, traffic, buf, score, detail, lap
    if plan then
      local ev = Stint.newEvaluator({ base = base, track = track, conditions = conditions, plan = plan,
        compound = setup.compound, weights = snapshot.weights, tick = ctx.tick })
      Stint.setFactors(ev, factors)
      ev.simOpts.ersMask = mask
      stint = Stint.runExact(ev, setup)
      if not stint then return nil end
      ev.simOpts.recordBalance = true
      score, detail = Stint.evaluate(ev, setup)
      if not (detail and Util.isFinite(score)) then return nil end
      buf, time, traffic = ev.buf, stint.mean, detail.traffic
    else
      buf = Sim.new(track)
      lap = Sim.run(track, eff, buf, { tick = ctx.tick, ersMask = mask, recordBalance = true })
      time = lap and lap.time
    end
    if not Util.isFinite(time) or time <= 0 then return nil end
    return { time = time, stint = stint, lap = lap, traffic = traffic, profile = Optimizer.profile(track, buf),
      corners = Explain.cornerBalance(track, buf), stats = not baseline and Explain.trackStats(track, buf) or nil }
  end
  local first = evaluate(current, true)
  local last = evaluate(target, false)
  if not (first and last) then return nil, 'Combinaison non simulable. Modifiez la sélection.' end
  p.setup = target
  local ers = Optimizer.ersReport(ersCurrent, Optimizer.ersPlanFor(p, mode, ctx))
  if original.ers and not ers then return nil, 'Simulation ERS indisponible pour cette sélection.' end
  local c = base.compounds[active]
  local view = {
    partial = true, deltas = selected.deltas, changes = {}, aids = {}, absActive = conditions.absActive,
    timeCurrent = first.time, timeProposed = last.time, calibrated = original.calibrated, factorsUsed = original.factorsUsed,
    stintCurrent = first.stint, stintProposed = last.stint, traffic = last.traffic,
    profileCurrent = first.profile, profileProposed = last.profile, cornersCurrent = first.corners,
    cornersProposed = last.corners, stats = last.stats, pressureSplit = Optimizer.pressureSplit(space, selected.deltas),
    current = first.lap, proposed = last.lap, ers = ers, tyres = Optimizer.tyreReport(p, selected.deltas),
    balanceCurrent = first.lap and first.lap.balanceMean, balanceProposed = last.lap and last.lap.balanceMean,
    rearLockCurrent = first.lap and first.lap.rearFirstShare, rearLockProposed = last.lap and last.lap.rearFirstShare,
    minHeightWarning = Optimizer.minHeightWarning(p, fuel),
    compound = { slot = active, index = c.index, name = c.name, short = c.short, use = c.use, changed = active ~= snapshot.currentSlot },
  }
  if original.drs and not plan then
    conditions.drs = false
    local without, after = evaluate(current, true), evaluate(target, true)
    conditions.drs = true
    view.drs = Optimizer.drsReport(original.drs.zones, first.lap, last.lap, without and without.lap, after and after.lap)
  end
  for _, change in ipairs(original.changes or {}) do
    if not selected.refused[change.var.key] then view.changes[#view.changes + 1] = change end
  end
  for section, aid in pairs(original.aids or {}) do
    if not selected.refused['aid:' .. section] then view.aids[section] = aid end
  end
  if original.race then
    view.race = copy(original.race)
    view.race.fuelStart, view.race.fuelDelta = fuel, selected.deltas.fuel
  elseif original.fuel then
    view.fuel = copy(original.fuel)
    view.fuel.liters, view.fuel.delta = fuel, selected.deltas.fuel
  end
  return view
end

return M
