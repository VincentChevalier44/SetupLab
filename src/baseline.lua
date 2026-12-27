-- Modèle de référence produit à la découverte. Aucun accès à CSP dans ce module.
local Util = require('src/util')
local CarModel = require('src/car_model')
local TrackModel = require('src/track_model')
local SetupSpace = require('src/setup_space')
local Explain = require('src/explain')
local Optimizer = require('src/optimizer')
local Sim = require('src/laptime_sim')
local M = {}

function M.car(d, tick)
  -- rendus de main entre les étapes : modèle de voiture (DRS, ERS compris), espace de tous les crans
  d.carBase, d.carBaseMissing = CarModel.build(d.car, d.carState, tick)
  tick()
  d.space = SetupSpace.build({ setupIni = d.car.ini['setup.ini'], spinners = d.setup.spinners, ratios = d.car.ratios,
    hiddenTabs = d.setup.hiddenTabs, blocked = d.setup.blocked, tick = tick })
  tick()
  d.verifyRows = SetupSpace.verify(d.space, d.carState, d.carBase, tick)
  tick()
  SetupSpace.attach(d.space, d.carBase)
  tick()
  -- repère de hauteur de l'aéro vérifié au stand : hauteur de caisse optimisable (recherche réduite)
  d.rideFrame = CarModel.verifyRideFrame(d.carBase, d.carState)
  local frame = d.rideFrame.status
  if frame == 'vérifié' or frame == 'corrigé' or frame == 'sans objet' then
    if frame == 'corrigé' then d.carBase.wingHeightOffset = d.rideFrame.offsets end
    SetupSpace.release(d.space, 'rod', SetupSpace.REDUCED, 'repère de hauteur de l\'aéro ' .. frame
      .. (frame == 'corrigé' and ' par la mesure au stand (à confirmer)' or ''))
  end
  d.optimizable = SetupSpace.optimizable(d.space)
  -- composé monté (D18) : retrouvé par son index CSP ; illisible -> composé par défaut, signalé
  if d.compoundIndex ~= nil then
    d.compoundSlot = CarModel.compoundSlot(d.carBase, d.compoundIndex)
    if d.compoundSlot == nil then
      d.compoundProblem = 'composé monté (index ' .. d.compoundIndex .. ') absent ou illisible dans tyres.ini'
    end
  else
    d.compoundAssumed = true
  end
end

-- Setup physique (une seule définition pour la simulation, l'optimisation et la calibration) : crans
-- de la découverte plus écarts deltas, composé monté (ou slot, position dans d.carBase.compounds).
local function physicalSetup(d, deltas, slot)
  local setup = SetupSpace.apply(d.space, CarModel.defaultSetup(d.carBase), deltas or {})
  setup.compound = slot or d.compoundSlot or setup.compound
  return setup
end
M.physicalSetup = physicalSetup

-- Conditions de calcul (§11) : températures et grip de la session, grip de la chaussée.
function M.conditions(d, absActive)
  local v = d.session and d.session.values or {}
  local assists = d.session and d.session.assists or {}
  -- taux de consommation et d'usure de la session (1 = normal) : état de simulation, sinon assistances
  local function rate(simValue, assistValue)
    if Util.isFinite(simValue) and simValue >= 0 then return simValue end
    if Util.isFinite(assistValue) and assistValue >= 0 then return assistValue end
    return nil
  end
  -- échelle des taux non confirmée en jeu (le SDK annonce 0…1) : le taux de consommation ne réduit
  -- jamais la consommation du modèle (§0.6, prudence : jamais de panne sèche)
  local fuelRate = rate(v.fuelConsumptionRate, assists.fuelRate)
  -- grip de la piste (relecture du 29/10/2026) : 0 donnait un tour de 6 h sans avertissement, 98 un tour trop rapide
  local grip, gripIgnored = TrackModel.normalizeGrip(v.roadGrip)
  return { airTemp = v.ambientTemperature, roadTemp = v.roadTemperature, roadGrip = grip, roadGripIgnored = gripIgnored,
    surfaceGrip = d.trackModel and d.trackModel.surfaceGrip or 1,
    fuelRate = fuelRate and math.max(1, fuelRate) or nil, wearRate = rate(v.tyreConsumptionRate, assists.tyresWear),
    -- ABS du moment (1.5.11) : le temps du setup actuel affiché est simulé comme le calcul le simule
    absActive = absActive }
end

-- Profil du circuit sur le tour simulé avec le setup actuel : virages par vitesse d'apex (lents, moyens, rapides),
-- chicanes, lignes droites, part du tour à pleine charge, au freinage, en virage rapide ou lent.
local function trackProfile(t, buf, tick)
  if not (t and t.segments and buf and buf.v) then return nil end
  tick()
  TrackModel.annotate(t, buf)
  tick()
  local p = { lent = 0, moyen = 0, rapide = 0, chicanes = 0, corners = 0, straights = 0, longest = 0 }
  for _, seg in ipairs(t.segments) do
    if seg.kind == 'corner' then
      p.corners = p.corners + 1
      p[seg.class or 'moyen'] = (p[seg.class or 'moyen'] or 0) + 1
      if seg.chicane then p.chicanes = p.chicanes + 1 end
    else
      p.straights = p.straights + 1
      if seg.length > p.longest then p.longest = seg.length end
    end
  end
  tick()
  local ok, stats = pcall(Explain.trackStats, t, buf)
  if ok then p.stats = stats end
  tick()
  p.length = t.length
  return p
end

-- Tour simulé avec le setup actuel (§8.2, profil de vitesse du J3) ; mesure le temps de calcul d'une
-- évaluation, hors rendus de main, pour estimer la durée d'un calcul avant son lancement (A13).
function M.simulate(d, ctx, scratch)
  local cpu, mark = 0, ctx.now()
  local function tick(weight)
    local now = ctx.now()
    if now and mark then cpu = cpu + (now - mark) end
    ctx.tick(weight)
    mark = ctx.now()
  end
  local setup = physicalSetup(d, nil)
  scratch = scratch or {}
  if not d.fingerprint or scratch.fingerprint ~= d.fingerprint then scratch.eff = nil end
  local eff, why = CarModel.configure(d.carBase, setup, d.conditions, tick, scratch.eff)
  if eff == nil then return { reason = why } end
  local buf = Sim.new(d.trackModel, scratch.buf, tick)
  local result = Sim.run(d.trackModel, eff, buf, { tick = tick })
  local now = ctx.now()
  if now and mark then cpu = cpu + (now - mark) end
  local evalMs = ctx.now() and cpu * 1000 or nil
  d.trackProfile = trackProfile(d.trackModel, buf, tick)
  local profile = Optimizer.profile(d.trackModel, buf)
  mark = ctx.now()
  -- coût avec le DRS (qualification : volet ouvert dans toutes les zones), pour le budget tenu en temps
  -- et la durée estimée (relecture J6b, m8 : sans lui, sous-estimée de moitié)
  local evalMsDrs = nil
  if d.drs and d.drs.enabled and evalMs then
    local conditions = {}
    for key, value in pairs(d.conditions) do conditions[key] = value end
    conditions.drs = true
    cpu, mark = 0, ctx.now()
    local effDrs = CarModel.configure(d.carBase, setup, conditions, tick, eff)
    if effDrs then Sim.run(d.trackModel, effDrs, buf, { tick = tick }) end
    now = ctx.now()
    if now and mark then cpu = cpu + (now - mark) end
    evalMsDrs = effDrs and cpu * 1000 or nil
  end
  -- Profil et statistiques sont copiés. Ne conserver ni l'ancien tracé ni ses coordonnées.
  buf.track = nil
  return {
    time = result.time, vMax = result.vMax, vMin = result.vMin, balance = result.balanceMean, fuel = result.fuel,
    profile = profile, evalMs = evalMs, evalMsDrs = evalMsDrs,
  }, { eff = eff, buf = buf, fingerprint = d.fingerprint }
end

-- DRS simulé (§8.9) : aile et EFFECT lisibles (drs.ini), annoncé par AC (drsPresent), zones sur le
-- circuit. Sinon, la raison.
function M.drsStatus(d)
  local drs = d.carBase and d.carBase.drs
  if drs == nil then return { enabled = false, reason = 'pas de DRS (drs.ini sans section WING_n)' } end
  local out = { enabled = false, wing = drs.wing, effect = drs.effect, limitG = drs.limitG, notes = drs.notes }
  local zones = d.trackModel and #d.trackModel.drsZones or 0
  if not drs.usable then
    out.reason = drs.reason
  elseif d.carState.ok and d.carState.flags.drsPresent == false then
    out.reason = 'AC n\'annonce pas de DRS pour cette voiture (drsPresent)'
  elseif zones == 0 then
    out.reason = 'aucune zone DRS sur ce circuit'
  else
    out.enabled, out.zones = true, zones
  end
  return out
end

-- ERS simulé (§8.9) : ers.ini lisible et modélisé, ERS annoncé par AC (kersPresent) ; sinon la raison.
function M.ersStatus(d)
  local ers = d.carBase and d.carBase.ers
  if ers == nil then return { enabled = false, reason = 'pas d\'ERS (ni ers.ini ni kers.ini)' } end
  if not ers.usable then return { enabled = false, reason = ers.reason, notes = ers.notes } end
  if d.carState.ok and d.carState.flags.kersPresent == false then
    return { enabled = false, reason = 'AC n\'annonce pas d\'ERS pour cette voiture (kersPresent)', notes = ers.notes }
  end
  return { enabled = true, notes = ers.notes }
end

-- Réglages de suspension libérés par la rugosité mesurée (H17) ; butées et course avant butée restent
-- conservées (H16 à confirmer).
local SUSPENSION_KINDS = { 'spring', 'heave', 'damperSlow', 'damperFast' }

-- Pneus de la voiture avec sensibilité à la charge (LS_EXPY) : sinon la suspension n'est pas libérée par la rugosité.
local function tyresLoadSensitive(d)
  for _, c in ipairs(d.carBase and d.carBase.compounds or {}) do
    if not (c.front and c.front.lsExpY and c.rear and c.rear.lsExpY) then return false end
  end
  return true
end
local NO_LOAD_SENSITIVITY = 'conservé : pneus sans sensibilité à la charge (ancien format de tyres.ini), effet de la '
  .. 'rugosité non modélisable'
function M.applyRoughness(d, note)
  if tyresLoadSensitive(d) then
    for _, kind in ipairs(SUSPENSION_KINDS) do SetupSpace.release(d.space, kind, SetupSpace.REDUCED, note) end
  else
    d.space.summary = nil
    for _, var in ipairs(d.space.vars) do
      for _, kind in ipairs(SUSPENSION_KINDS) do
        if var.kind == kind and var.class == SetupSpace.EXCLUDED then var.reason = NO_LOAD_SENSITIVITY end
      end
    end
  end
  d.optimizable = SetupSpace.optimizable(d.space)
end

return M
