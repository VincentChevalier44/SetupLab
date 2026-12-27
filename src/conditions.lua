-- Même mesure pour la simulation, l'affichage et les contrôles de validité.
local Util = require('src/util')
local K = require('src/config').K
local M = {}

function M.depth(c)
  if Util.isFinite(c.waterMm) and c.waterMm >= 0 then return c.waterMm end
  return Util.clamp(Util.finiteOr(c.water, 0), 0, 1) * K.wetWaterDepthMax
end

function M.wetness(c)
  if not c then return 0 end
  return Util.clamp(Util.finiteOr(c.wetness, Util.finiteOr(c.water, 0)), 0, 1)
end

local function moved(a, b, step)
  if not Util.isFinite(a) or not Util.isFinite(b) then return Util.isFinite(a) ~= Util.isFinite(b) end
  return math.abs(a - b) >= step - K.conditionsEps
end

local function recent(now, at)
  return Util.isFinite(at) and now >= at and now - at <= K.waterSampleMaxAge
end

-- Le contexte rafraîchi alimente les deux interfaces et chaque nouveau calcul.
-- Un grip CSP hors plage invalide l'ancienne mesure. Le simulateur revient alors à 100 %.
function M.weather(base, c, out)
  out = out or {}
  out.airTemp = Util.finiteOr(c and c.airTemp, base and base.airTemp)
  out.roadTemp = Util.finiteOr(c and c.roadTemp, base and base.roadTemp)
  if c and Util.isFinite(c.roadGrip) then
    out.roadGrip, out.roadGripIgnored = c.roadGrip, nil
  elseif c and c.roadGripIgnored ~= nil then
    out.roadGrip, out.roadGripIgnored = nil, c.roadGripIgnored
  else
    out.roadGrip, out.roadGripIgnored = base and base.roadGrip, base and base.roadGripIgnored
  end
  return out
end

function M.snapshot(base, c, bucket, last, now)
  local out = {}
  for key, value in pairs(base or {}) do out[key] = value end
  M.weather(base, c, out)
  out.bucket, out.waterMm, out.waterAt = bucket, nil, nil
  if bucket ~= 'pluie' then
    out.wetness, out.water = 0, 0
    return out
  end
  out.wetness = Util.isFinite(c.rainWetness) and Util.clamp(c.rainWetness, 0, 1) or nil
  out.water = Util.isFinite(c.rainWater) and Util.clamp(c.rainWater, 0, 1) or nil
  local prev = last and last.conditions
  if prev and last.valid and not last.neutral and not last.transition and last.bucket == bucket
      and Util.isFinite(last.waterMm) and last.waterMm >= 0 and recent(now, last.observedAt)
      and not moved(prev.water, out.water, K.conditionsWaterStep)
      and not moved(prev.wetness, out.wetness, K.conditionsWaterStep) then
    out.waterMm, out.waterAt = last.waterMm, last.observedAt
  end
  return out
end

function M.drift(ref, c, bucket, now)
  if not (ref and c) then return nil end
  if ref.bucket and ref.bucket ~= bucket then
    return ref.bucket == 'pluie' and 'piste mouillée -> sèche' or 'piste sèche -> mouillée'
  end
  if ref.bucket == 'pluie' then
    if moved(ref.wetness, c.rainWetness, K.conditionsWaterStep) then return 'humidité de la piste modifiée' end
    if moved(ref.water, c.rainWater, K.conditionsWaterStep) then
      if not (Util.isFinite(ref.water) and Util.isFinite(c.rainWater)) then return 'mesure d’eau modifiée' end
      return 'eau sur la piste ' .. Util.fmt(ref.water * 100, 0) .. ' -> ' .. Util.fmt(c.rainWater * 100, 0) .. ' %'
    end
    if ref.waterAt and not recent(now, ref.waterAt) then return 'mesure d’eau trop ancienne' end
  end
  local function differs(key, step)
    return Util.isFinite(ref[key]) and Util.isFinite(c[key]) and math.abs(c[key] - ref[key]) >= step - K.conditionsEps
  end
  if differs('roadTemp', K.conditionsTempStep) then
    return 'piste ' .. Util.fmt(ref.roadTemp, 1) .. ' -> ' .. Util.fmt(c.roadTemp, 1) .. ' °C'
  end
  if differs('airTemp', K.conditionsTempStep) then
    return 'air ' .. Util.fmt(ref.airTemp, 1) .. ' -> ' .. Util.fmt(c.airTemp, 1) .. ' °C'
  end
  local before = ref.roadGripIgnored ~= nil and 1 or ref.roadGrip
  local after = c.roadGripIgnored ~= nil and 1 or c.roadGrip
  if Util.isFinite(before) and Util.isFinite(after) and moved(before, after, K.conditionsGripStep) then
    return 'adhérence ' .. Util.fmt(before * 100, 1) .. ' -> ' .. Util.fmt(after * 100, 1) .. ' %'
  end
  return nil
end

function M.calibrationReason(basis, d, road)
  if not (basis and d and basis.data and basis.data == d.fingerprint) then return 'fichiers de la voiture changés depuis' end
  if basis.model ~= K.modelVersion then return 'modèle de l\'app changé depuis' end
  road = Util.finiteOr(road, d.conditions and d.conditions.roadTemp)
  if not (Util.isFinite(basis.roadTemp) and Util.isFinite(road)) then return 'température de piste inconnue' end
  if math.abs(basis.roadTemp - road) > K.storeCalTempTol then
    return 'piste à ' .. Util.fmt(basis.roadTemp, 0) .. ' °C contre ' .. Util.fmt(road, 0) .. ' °C aujourd\'hui'
  end
  return nil
end

return M
