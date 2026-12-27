-- Mesures de séance distinctes des chronos officiels et de l'historique du modèle.
local Util = require('src/util')
local K = require('src/config').K
local Identity = require('src/setup_identity')
local M = {}

-- La neutralisation, la météo et la télémétrie invalident le tour indépendamment du premier motif.
function M.stable(lap)
  return lap ~= nil and not (lap.neutral or lap.transition or lap.absChanged or lap.acDisq)
    and Util.isFinite(lap.time) and lap.time > 0
end

function M.comparable(lap)
  return M.stable(lap) and not lap.acInvalid and (lap.acValid == true or lap.valid == true)
end

function M.reset(f)
  f.acBest, f.comparableBest, f.sessionBest = nil, nil, nil
  f.sessionCount, f.sessionSum, f.sessionRaceCount, f.sessionRaceSum = 0, 0, 0, 0
  f.traffic, f.incident = 0, 0
end

function M.credit(f, lap, counted, pace)
  if lap.acValid and counted and (f.acBest == nil or lap.time < f.acBest) then f.acBest = lap.time end
  if pace and M.stable(lap) then
    f.sessionRaceSum = (f.sessionRaceSum or 0) + lap.time
    f.sessionRaceCount = (f.sessionRaceCount or 0) + 1
  end
  if not M.comparable(lap) then return end
  if lap.acValid and counted and (not f.comparableBest or lap.time < f.comparableBest) then f.comparableBest = lap.time end
  if lap.valid and not (lap.traffic or lap.incident) then
    f.sessionCount = (f.sessionCount or 0) + 1
    f.sessionSum = (f.sessionSum or 0) + lap.time
    if not f.sessionBest or lap.time < f.sessionBest then f.sessionBest = lap.time end
  end
end

function M.pace(f)
  if not f then return 0, 0 end
  if f.sessionRaceCount ~= nil then return f.sessionRaceCount, f.sessionRaceSum or 0 end
  if f.raceCount ~= nil then return f.raceCount, f.raceSum or 0 end
  return f.count or 0, f.sum or 0
end

function M.best(f)
  return f and (f.comparableBest or f.sessionBest) or nil
end

function M.sessionTime(f, kind)
  if kind ~= 'race' then return M.best(f) end
  local n, total = M.pace(f)
  if n > 0 then return total / n end
  return nil
end

function M.resetMinimum(r, bucket)
  r.minLaps, r.minTime, r.minFamily, r.minBucket = 0, 0, nil, bucket
  r.laps, r.lapSignature, r.minClock = 0, nil, nil
end

-- Vos temps réels avec ce setup plus rapides que ceux de la case m : { best | mean, laps, was }, ou nil.
function M.retouchGain(m, f)
  if m.group == 'course' then
    local n, sum = M.pace(f)
    if n >= K.retouchRaceLaps and Util.isFinite(m.mean) and (m.laps or 0) > 0 and sum / n < m.mean - K.lapTimeEps then
      return { mean = sum / n, laps = n, was = m.mean }
    end
  else
    local best = M.best(f)
    if Util.isFinite(best) and Util.isFinite(m.best) and best < m.best - K.lapTimeEps then return { best = best, was = m.best } end
  end
  return nil
end

-- La version dérivée reprend les litres et la répartition de la référence. Les autres réglages doivent
-- avoir les mêmes clés dans la voiture et dans la référence.
local function changes(live, ref)
  local values, n = {}, 0
  for key in pairs(ref) do if live[key] == nil then return nil end end
  for name, value in pairs(live) do
    if ref[name] == nil then return nil end
    if not K.familyIgnored[name] and value ~= ref[name] then
      if not (Util.isFinite(value) and value == math.floor(value)) then return nil end
      values[name], n = value, n + 1
    end
  end
  return values, n
end

-- Le choix entre course et qualification se fait sur les références du tour roulé, y compris si l'une
-- d'elles a disparu depuis. On n'attribue pas le chrono à une autre case par défaut.
function M.closest(live, sources)
  local picked, values, n = nil, nil, math.huge
  for _, source in ipairs(sources) do
    local v, k = changes(live, Identity.values(source.text))
    if v and k < n then picked, values, n = source, v, k end
  end
  return picked, values, n
end

function M.unchanged(m, source)
  return m and source and not m.problem and m.file == source.file and m.text == source.text
    and m.path == source.path and m.hash == source.hash and m.group == source.group and m.bucket == source.bucket
end

return M
