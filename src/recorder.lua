-- SetupLab — enregistreur de tours (§9.1). Lecture seule de l'état CSP, à 30 Hz au plus.
--
-- Découpage : le passage de lapCount (compteur d'AC) termine le tour en cours. Le temps officiel
-- previousLapTimeMs n'est retenu que s'il recoupe l'une de trois références : le chrono du tour d'AC
-- (lapTimeMs) relevé la frame d'avant, son maximum pendant le tour (si AC remet le chrono à zéro une
-- frame avant d'incrémenter le compteur), ou la durée en temps de simulation (hors pause). S'il n'est
-- pas encore à jour, il est attendu jusqu'à K.recorderTimeWait. Le premier tour vu en partie (app
-- ouverte en cours de tour, tour de sortie des stands, départ arrêté) n'est jamais enregistré. Un tour
-- est rejeté, avec sa raison, si AC
-- l'invalide, si la voiture passe par la voie des stands ou sort de la piste, si la couverture de la
-- piste a un trou ou recule (retour au stand, téléportation), si la mémoire est pleine, si le setup
-- est illisible ou change pendant le tour, si la répartition de freinage change en roulant, ou si une autre
-- voiture roule juste devant ou à côté (trafic), en ligne comme hors ligne.
-- Séance de course (demande de Vincent du 05/11/2026, context.raceSession) : un tour en trafic n'est pas rejeté ; il est
-- marqué (lap.traffic) et compte pour l'analyse de la course (rythme, consommation, usure, pneus), jamais pour le meilleur
-- tour d'un setup (calibration, validation, tour rapide). Le tour commencé après l'arrivée (drapeau) est rejeté.
-- Même règle pour les incidents de pilotage (choix de Vincent du 05/11/2026) : en séance de course, un tour avec sortie de
-- piste, coupe, tête-à-queue, glissade, blocage de roue, choc ou tour invalidé par AC est gardé, marqué (lap.incident,
-- le premier) ; la voie des stands, la voiture replacée sur la piste et les autres raisons le rejettent toujours.
-- Temps d'AC (demande de Vincent du 09/11/2026 : « il ne m'affiche pas les mêmes [temps] que ceux que je peux avoir
-- nativement dans l'onglet information… la télémétrie doit être parfaite ») : un tour qu'AC compte (jamais invalidé par AC,
-- temps officiel confirmé, même setup du début à la fin) mais que SetupLab écarte de son analyse pour une raison de qualité
-- (M.QUALITY_REASONS : trafic, incident, répartition de freinage touchée…) est marqué lap.acValid ; son temps entre dans le
-- meilleur tour d'AC de sa famille (f.acBest), jamais dans le meilleur tour propre (f.best), le nombre ni la moyenne.
-- L'origine de la ligne IA peut s'écarter de la ligne de chronométrage : les écarts de couverture se
-- mesurent en tenant compte du bouclage de la progression.
--
-- DRS (§8.9, hypothèse H8) : si context.drsWing est donné (index de l'aile mobile, celui d'aero.ini et
-- de getCarPhysics().wings), l'état du volet est relevé à chaque échantillon (tour avec DRS ouvert,
-- part du tour) ; à chaque ouverture, les coefficients cl et cd de l'aile juste avant et juste après
-- sont comparés : c'est la mesure de l'effet réel du volet.
--
-- Rugosité (H17) : en ligne droite (accélérations faibles, vitesse suffisante, sans freiner), la charge de
-- chaque roue est relevée par fenêtres de K.roughWindow échantillons ; la variance autour de la droite de
-- tendance de chaque fenêtre (l'appui croît avec la vitesse) mesure la variation de charge due à la piste.
--
-- ERS (§8.9, hypothèse H24) : si context.ers, le déploiement instantané (kersInput, 0–1) est relevé à
-- chaque échantillon, ainsi que la charge de la batterie (kersCharge) au début et à la fin du tour et
-- l'énergie déployée dans le tour (maximum de kersCurrentKJ) : de quoi simuler le tour mesuré avec son
-- déploiement réel (calibration) et vérifier le bilan d'énergie du modèle.
--
-- Pluie (D16 amendé le 21/10/2026, décision de Vincent) : l'eau sous chaque pneu (waterThickness, m) est
-- relevée à chaque échantillon, moyenne du tour dans lap.waterMm ; l'état de la piste (« sec » ou
-- « pluie », context.conditions.bucket, relevé à la ligne) range le tour : le meilleur tour est gardé par
-- setup ET par état (un tour sec ne sert jamais à calibrer ni à valider un setup pluie, et inversement).
--
-- Mémoire : un seul tampon de tour, réutilisé ; un tour terminé est copié une fois, sans les positions
-- (sauf sans ligne IA). Seuls le dernier tour et le meilleur tour valide de chaque setup et état
-- (K.recorderMaxSignatures au plus) sont conservés ; les setups de rec.protected (setup de la
-- découverte, setup proposé) ne sont jamais évincés. Vos temps par famille : K.recorderMaxSignatures familles au plus, la
-- moins récemment roulée évincée la première, jamais une famille de laps.protectedFamilies (famille de la découverte).

local Util = require('src/util')
local Config = require('src/config')
local K = Config.K

local M = {}

local get, call = Util.get, Util.call
local floor, max, min, abs = math.floor, math.max, math.min, math.abs

-- Canaux par échantillon (tampon réutilisé) ; ceux conservés dans un tour terminé ; positions.
M.CHANNELS = { 'p', 'v', 'ax', 'ay', 'gas', 'brake', 'gear', 'rpm', 'fuel', 'ers', 'x', 'y', 'z' }
M.KEPT = { 'p', 'v', 'ax', 'ay', 'gas', 'brake', 'gear', 'rpm', 'fuel', 'ers' }
M.POSITIONS = { 'x', 'y', 'z' }

local num, bool = Util.num, Util.flag

-- Distance (en progression) d'une position à la ligne, bouclage compris.
local function toLine(p)
  return min(p, 1 - p)
end

function M.new(capacity)
  local rec = {
    capacity = capacity or K.recorderCapacity, n = 0, buf = {}, state = 'attente',
    lastLapCount = nil, nextSampleAt = nil, lastP = nil, maxGap = 0, invalid = nil, pending = nil,
    signatureStart = nil, sums = nil, laps = { last = nil, best = {}, order = {}, family = {}, familyOrder = {}, protectedFamilies = {} },
    finished = 0,
    protected = {},
    lapTimeRef = nil, lapTimePeak = nil, peakArmed = false, startTime = nil, drsPairs = {}, drsPrev = nil, trafficTime = 0,
    window = { n = 0, v = {}, load = { {}, {}, {}, {} } },
  }
  for _, name in ipairs(M.CHANNELS) do rec.buf[name] = {} end
  return rec
end

-- Abandonne le tour en cours (le prochain passage de ligne en démarrera un nouveau).
function M.abort(rec, reason)
  rec.n, rec.maxGap, rec.lastP, rec.invalid, rec.trafficTime, rec.trafficLap = 0, 0, nil, nil, 0, false
  rec.raceIncident, rec.acInvalid, rec.acDisq, rec.acResets = nil, nil, nil, nil
  rec.state = 'attente'
  rec.abortReason = reason
  rec.drsPrev = nil
end

local function startLap(rec, signature, lapCount, now, family)
  rec.n, rec.maxGap, rec.lastP, rec.invalid, rec.inc, rec.trafficTime, rec.trafficLap = 0, 0, nil, nil, nil, 0, false
  rec.raceIncident, rec.acInvalid, rec.acDisq, rec.acResets = nil, nil, nil, nil
  rec.state = 'enregistrement'
  rec.signatureStart, rec.familyStart = signature, family
  rec.lapIndex = lapCount
  rec.startTime = now
  rec.officialMid = nil -- temps officiel du tour précédent, relevé en plein tour (resolvePending)
  -- maximum du chrono d'AC : suivi à partir de la frame suivante (la valeur de la frame du passage peut
  -- encore être celle du tour précédent)
  rec.lapTimePeak, rec.peakArmed = nil, false
  rec.window.n = 0
  rec.sums = { tyreTemp = { 0, 0, 0, 0 }, pressure = { 0, 0, 0, 0 }, km = { 0, 0, 0, 0 }, count = 0, kmCount = 0,
    tyreIn = { 0, 0, 0, 0 }, tyreOut = { 0, 0, 0, 0 }, sideCount = 0, water = 0, waterCount = 0, waterWet = 0,
    bucketWet = 0, bucketDry = 0, absOn = 0, absOff = 0,
    loadSS = { 0, 0, 0, 0 }, loadDof = 0, roughV = 0, roughN = 0, roughWindows = 0,
    ersSamples = 0, ersKjMax = nil, ersChargeFirst = nil, ersChargeLast = nil,
    kmFirst = {}, kmLast = {}, biasMin = math.huge, biasMax = -math.huge, boostMax = 0, fuelMissing = 0, drsOpen = 0,
    biasRef = nil, biasDir = 0, biasSwings = 0 }
end

-- Copie du tour terminé (tableaux exacts, sans la réserve du tampon) ; positions seulement si
-- keepPositions (pas de ligne IA).
-- table.new (LuaJIT, fourni par CSP) : tableaux pré-alloués, la copie du passage de ligne reste légère
-- (pas d'agrandissements successifs) ; sinon tableau ordinaire.
local tableNew = rawget(table, 'new')

local function copyChannels(rec, lap, names)
  for _, name in ipairs(names) do
    local src = rec.buf[name]
    local dst = tableNew and tableNew(rec.n, 0) or {}
    for i = 1, rec.n do dst[i] = src[i] end
    lap[name] = dst
  end
end

local function copyLap(rec, keepPositions)
  local lap = { n = rec.n }
  copyChannels(rec, lap, M.KEPT)
  if keepPositions then copyChannels(rec, lap, M.POSITIONS) end
  return lap
end

-- Clé du meilleur tour : la signature du setup sur piste sèche (inchangée), suivie de « #pluie » sur
-- piste mouillée.
function M.bestKey(signature, bucket)
  if bucket == 'pluie' then return tostring(signature) .. '#pluie' end
  return signature
end

local function keep(rec, lap)
  local laps = rec.laps
  laps.last = lap
  if not lap.valid then
    -- tour compté par AC, écarté de l'analyse : meilleur tour d'AC de sa famille seulement
    if lap.acValid then M.keepFamily(laps, lap) end
    return
  end
  -- tour de course en trafic ou avec un incident : jamais le meilleur tour d'un setup (calibration, validation, tour rapide)
  if lap.traffic or lap.incident then return M.keepFamily(laps, lap) end
  local key = M.bestKey(lap.signature, lap.bucket)
  local best = laps.best[key]
  if best == nil then
    laps.order[#laps.order + 1] = key
    if #laps.order > K.recorderMaxSignatures then
      for i, old in ipairs(laps.order) do
        -- jamais la clé qui vient d'entrer (sinon son tour resterait hors de la liste, jamais évincé)
        if old ~= key and not rec.protected[tostring(old):match('^(.-)#pluie$') or old] then
          table.remove(laps.order, i)
          laps.best[old] = nil
          break
        end
      end
    end
  end
  if best == nil or lap.time < best.time then laps.best[key] = lap end
  M.keepFamily(laps, lap)
end
M.keepLap = keep -- banc d'essai

-- Vos temps par « famille » de setup (sans les réglages changés en roulant : carburant, répartition de freinage) :
-- meilleur tour, nombre de tours valides et somme des temps (moyenne de course) ; tour de course en trafic : compté dans
-- le nombre et la moyenne (traffic : combien d'entre eux), jamais dans le meilleur tour (nil tant qu'aucun tour libre).
-- De la séance (M.newSession) : acBest, meilleur tour compté par AC (tours écartés de l'analyse compris) ; sessionBest et
-- sessionCount, meilleur tour propre et nombre de tours valides.
function M.keepFamily(laps, lap)
  if lap.family == nil then return end
  local fkey = M.bestKey(lap.family, lap.bucket)
  local f = laps.family[fkey]
  local order = laps.familyOrder
  -- famille roulée en dernier : en fin de liste (la moins récemment roulée est évincée la première)
  for i = #order, 1, -1 do
    if order[i] == fkey then table.remove(order, i) break end
  end
  order[#order + 1] = fkey
  if f == nil then
    f = { best = nil, count = 0, sum = 0, traffic = 0 }
    laps.family[fkey] = f
    -- éviction : jamais la famille de ce tour, ni une famille protégée (setup de départ des versions proposées)
    local protected = laps.protectedFamilies or {}
    local i = 1
    while #order > K.recorderMaxSignatures and i < #order do
      local old = order[i]
      if protected[tostring(old):match('^(.-)#pluie$') or old] then
        i = i + 1
      else
        table.remove(order, i)
        laps.family[old] = nil
      end
    end
  end
  -- meilleur tour d'AC de la séance (09/11/2026, comme l'onglet d'informations du jeu) : tours propres et tours comptés par
  -- AC écartés de l'analyse ; remis à zéro à chaque nouvelle séance (M.newSession)
  if lap.acValid and (f.acBest == nil or lap.time < f.acBest) then f.acBest = lap.time end
  -- rythme de course (constat de Vincent du 14/11/2026 : en essai, son tour de course en trafic ne comptait pas) : tours
  -- valides, plus les tours comptés par AC écartés pour le trafic ou un incident de pilotage, comme en séance de course
  -- marqué pour l'affichage (relecture du 15/11/2026 : « hors analyse » mais compté dans la moyenne de course)
  lap.racePace = M.raceLap(lap) or nil
  if lap.racePace then
    f.raceCount, f.raceSum = (f.raceCount or 0) + 1, (f.raceSum or 0) + lap.time
    -- détail des tours de course (relecture du 15/11/2026) : aussi ceux écartés hors des règles de la course
    local traffic = lap.traffic or (not lap.valid and lap.reason == M.TRAFFIC_REASON)
    if traffic then f.traffic = (f.traffic or 0) + 1 end
    if lap.incident or (not lap.valid and not traffic) then f.incident = (f.incident or 0) + 1 end
  end
  if not lap.valid then return end
  f.count, f.sum = f.count + 1, f.sum + lap.time
  -- tours propres de la séance seulement (relecture du 15/11/2026 : un tour de course en trafic n'est pas un tour propre)
  if not (lap.traffic or lap.incident) then f.sessionCount = (f.sessionCount or 0) + 1 end
  if not (lap.traffic or lap.incident) then
    -- tours propres comptés à part (relecture du 15/11/2026 : un tour en trafic ET avec incident était retiré deux fois)
    f.clean, f.cleanSum = (f.clean or 0) + 1, (f.cleanSum or 0) + lap.time
    if f.best == nil or lap.time < f.best then f.best = lap.time end
    if f.sessionBest == nil or lap.time < f.sessionBest then f.sessionBest = lap.time end
  end
end

-- Nouvelle séance : vos meilleurs tours de la séance repartent de zéro (meilleur tour d'AC, meilleur tour propre et nombre
-- de tours de la séance) ; l'analyse (meilleur tour propre, nombre, moyenne) garde tous les tours du lancement.
function M.newSession(rec)
  for _, f in pairs(rec.laps.family) do f.acBest, f.sessionBest, f.sessionCount = nil, nil, 0 end
end

-- Tour terminé, avant le temps officiel : copie, validité (hors temps), conditions moyennes.
local function buildLap(rec, signatureEnd, context, familyEnd)
  local s = rec.sums
  local lap = copyLap(rec, context.keepPositions)
  lap.signature, lap.family = rec.signatureStart, rec.familyStart
  lap.lapCount = rec.lapIndex
  local reason = rec.invalid
  if reason == nil and (rec.signatureStart == nil or signatureEnd == nil) then reason = 'setup illisible' end
  -- premier tour d'une course (audit du 14/11/2026) : départ arrêté dit en premier (le setup lu au changement de séance,
  -- avant un réglage sur la grille, n'est pas un setup « modifié pendant le tour »)
  if reason == nil and rec.n > 0 and lap.v[1] < K.recorderMinStartSpeed then reason = 'départ arrêté' end
  -- L1 : famille comparée (répartition de freinage au volant hors famille : jugée plus bas, à sa tolérance)
  local changed = signatureEnd ~= rec.signatureStart
  if familyEnd ~= nil and rec.familyStart ~= nil then changed = familyEnd ~= rec.familyStart end
  if reason == nil and changed then reason = 'setup modifié pendant le tour' end
  if s.biasSwings >= K.recorderBiasAutoSwings and not rec.biasAuto then
    rec.biasAuto = true
    lap.biasAuto = true
  end
  if reason == nil and s.biasMax - s.biasMin > K.recorderBiasTolerance and not rec.biasAuto then
    -- règles de la course (relecture du 15/11/2026) : répartition touchée au volant gardée comme incident (tour de course,
    -- jamais tour propre), comme le trafic ; ailleurs, tour écarté de l'analyse
    if context.raceRules or context.raceSession then
      rec.raceIncident = rec.raceIncident or 'répartition de freinage modifiée en roulant'
    else
      reason = 'répartition de freinage modifiée en roulant'
    end
  end
  if reason == nil and rec.n < K.recorderMinSamples then reason = 'trop peu d\'échantillons' end
  -- ABS du tour (audit R06) : connu s'il est resté le même ; changé en roulant, signalé (jamais simulé avec un seul état)
  if s.absOn > 0 and s.absOff > 0 then
    lap.absChanged = true
  elseif s.absOn > 0 or s.absOff > 0 then
    lap.absActive = s.absOn > 0
  end
  -- tour de transition météo (audit R05 du 21/12/2026) : compté par AC, jamais pour calibrer ni comparer. Jugé sur l'état
  -- de toute la piste, au fil du tour : passage de sec à mouillé (ou l'inverse), ou forte variation d'humidité ou d'eau.
  -- Jamais sur l'eau sous les pneus (23/12/2026, signalé par un joueur) : flaques et trajectoire qui sèche la font varier
  -- d'un endroit à l'autre à chaque tour, et tous les tours d'une pluie stable étaient refusés depuis la 2.0.6.1.
  lap.wetShare = s.waterCount > 0 and s.waterWet / s.waterCount or nil
  local step = K.recorderTransitionStep
  if (s.bucketWet > 0 and s.bucketDry > 0) or (s.wetnessMax or 0) - (s.wetnessMin or 0) >= step
      or (s.trackWaterMax or 0) - (s.trackWaterMin or 0) >= step then
    lap.transition = true
    if reason == nil then reason = M.WEATHER_REASON end
  end
  if reason == nil and lap.v[1] < K.recorderMinStartSpeed then reason = 'départ arrêté' end
  -- couverture : écarts entre échantillons, et entre la ligne et le premier / dernier échantillon
  local gap = max(rec.maxGap, rec.lastP and toLine(rec.lastP) or 1, rec.n > 0 and toLine(lap.p[1]) or 1)
  if reason == nil and gap * (context.trackLength or 0) > K.recorderMaxGapM then
    reason = 'trou de couverture de ' .. Util.fmt(gap * (context.trackLength or 0), 0) .. ' m (retour au stand ?)'
  end
  lap.reason = reason
  lap.acInvalid = rec.acInvalid
  -- temps d'AC : pas le temps d'un seul setup ni d'un tour entier (relecture du 09/11/2026 : vu quelle que soit la
  -- première raison retenue)
  lap.acDisq = rec.acDisq or rec.signatureStart == nil or changed or rec.n < K.recorderMinSamples
    or gap * (context.trackLength or 0) > K.recorderMaxGapM or nil
  -- séance de course : tour en trafic, ou avec un incident de pilotage, gardé et marqué
  lap.traffic = rec.trafficLap == true or nil
  lap.incident = rec.raceIncident
  local count = max(1, s.count)
  lap.tyreTemp, lap.pressure, lap.tyreKm = {}, {}, {}
  -- températures intérieure et extérieure : seulement si elles ont été lues à chaque échantillon
  if s.sideCount == s.count and s.count > 0 then lap.tyreTempIn, lap.tyreTempOut = {}, {} end
  for w = 1, 4 do
    lap.tyreTemp[w], lap.pressure[w] = s.tyreTemp[w] / count, s.pressure[w] / count
    if lap.tyreTempIn then lap.tyreTempIn[w], lap.tyreTempOut[w] = s.tyreIn[w] / count, s.tyreOut[w] / count end
    -- km virtuels : seulement s'ils ont été lus à chaque échantillon
    lap.tyreKm[w] = s.kmCount == s.count and s.count > 0 and s.km[w] / count or nil
  end
  -- km virtuels parcourus pendant le tour (usure du relais, §8.7) ; une baisse signale un changement
  -- de pneus pendant le tour : pas de mesure
  lap.tyreKmDelta = {}
  for w = 1, 4 do
    local delta = s.kmCount == s.count and s.kmFirst[w] and s.kmLast[w] and s.kmLast[w] - s.kmFirst[w] or nil
    lap.tyreKmDelta[w] = delta and delta >= 0 and delta or nil
  end
  lap.boostMax = s.boostMax
  -- variation de charge en ligne droite (rugosité) : écart type par roue, vitesse moyenne
  if s.roughWindows >= K.roughMinWindows and s.loadDof > 0 then
    lap.loadSigma = {}
    for w = 1, 4 do lap.loadSigma[w] = math.sqrt(s.loadSS[w] / s.loadDof) end
    lap.roughSpeed, lap.roughWindows = s.roughV / s.roughN, s.roughWindows
  end
  lap.drsUsed, lap.drsShare = s.drsOpen > 0, s.count > 0 and s.drsOpen / s.count or 0
  lap.ersUsed = s.ersSamples > 0
  lap.ersDeployedKj, lap.ersChargeStart, lap.ersChargeEnd = s.ersKjMax, s.ersChargeFirst, s.ersChargeLast
  -- carburant : seulement s'il a été lu à chaque échantillon
  if s.fuelMissing == 0 and rec.n > 0 then lap.fuelStart, lap.fuelEnd = lap.fuel[1], lap.fuel[lap.n] end
  lap.mass, lap.cgHeight = context.mass, context.cgHeight
  lap.conditions = context.conditions
  lap.bucket = context.conditions and context.conditions.bucket == 'pluie' and 'pluie' or 'sec'
  -- eau sous les pneus (mm), seulement si elle a été lue à chaque échantillon
  lap.waterMm = s.waterCount == s.count and s.count > 0 and s.water / s.count * 1000 or nil
  return lap
end

-- Conclut un tour en attente de son temps officiel.
local function finalize(rec, timeSec, timeReason)
  local lap = rec.pending.lap
  rec.pending = nil
  lap.time = timeSec
  -- compté par AC : temps officiel confirmé, jamais invalidé par AC, rejet seulement pour une raison de qualité (ou aucun)
  lap.acValid = timeReason == nil and Util.isFinite(timeSec) and timeSec > 0 and lap.acInvalid ~= true
    and lap.acDisq ~= true and (lap.reason == nil or M.QUALITY_REASONS[lap.reason] == true) or nil
  lap.reason = lap.reason or timeReason
  lap.valid = lap.reason == nil
  rec.finished = rec.finished + 1
  keep(rec, lap)
  return lap
end

-- Temps officiel : retenu s'il recoupe l'une des références relevées au passage de la ligne.
local function resolvePending(rec, car, now)
  local p = rec.pending
  -- verdict d'AdvancedIA sur ce tour (publié au plus 0,5 s après la ligne) : attendu jusqu'à p.verdictBy ; au-delà, ou
  -- AdvancedIA arrêté entre-temps, le tour est jugé sans lui
  if p.verdict then
    local clean = p.verdict(p.lap.lapCount)
    if clean == false then
      p.lap.reason = p.lap.reason or M.NEUTRAL_REASON
      -- relecture du 15/11/2026 : neutralisé même quand une autre raison a été retenue d'abord (jamais de rythme de course)
      p.lap.neutral = true
      p.verdict = nil
    elseif clean == true or now >= p.verdictBy or now < p.verdictFrom then
      p.verdict = nil
    else
      return nil
    end
  end
  local ms = num(car, 'previousLapTimeMs')
  local official = ms and ms > 0 and ms / 1000 or nil
  -- temps officiel encore celui du tour précédent (relevé en plein tour : AC le publie en retard) : attendu jusqu'à
  -- l'échéance ; à l'échéance, retenu s'il recoupe (deux tours au même millième)
  local stale = ms ~= nil and ms == p.staleMs and now < p.deadline
  if official and not stale then
    for _, reference in ipairs(p.references) do
      -- tolérance : au moins la durée de l'image du passage de ligne (1.5.11 : un à-coup de plus de 0,1 s à la ligne faisait
      -- rejeter un tour qu'AC comptait)
      local tol = max(K.recorderTimeTolerance, (p.frameDt or 0) + K.recorderTimeFrameMargin)
      if abs(official - reference) <= tol then return finalize(rec, official, nil) end
    end
  end
  if now >= p.deadline then
    local list = {}
    for _, reference in ipairs(p.references) do list[#list + 1] = Util.fmt(reference, 3) end
    return finalize(rec, official, 'temps officiel incohérent (' .. Util.fmt(official, 3) .. ' s contre '
      .. table.concat(list, ' / ') .. ' s chronométrés)')
  end
  return nil
end

-- Fenêtre de ligne droite pleine : variance de la charge de chaque roue autour de sa droite de tendance.
local function closeWindow(rec)
  local win, s = rec.window, rec.sums
  local n = win.n
  local mx = (n + 1) / 2
  local sxx = 0
  for j = 1, n do sxx = sxx + (j - mx) ^ 2 end
  for w = 1, 4 do
    local y = win.load[w]
    local my = 0
    for j = 1, n do my = my + y[j] end
    my = my / n
    local sxy = 0
    for j = 1, n do sxy = sxy + (j - mx) * (y[j] - my) end
    local b = sxy / sxx
    local ss = 0
    for j = 1, n do ss = ss + (y[j] - my - b * (j - mx)) ^ 2 end
    s.loadSS[w] = s.loadSS[w] + ss
  end
  for j = 1, n do s.roughV = s.roughV + win.v[j] end
  s.loadDof, s.roughN, s.roughWindows = s.loadDof + n - 2, s.roughN + n, s.roughWindows + 1
  win.n = 0
end

-- Bascule du volet DRS (fermé puis ouvert) : rapports des coefficients de l'aile ouvert / fermé, si les
-- deux échantillons sont à vitesse voisine.
local function drsSample(rec, open, cd, cl, v)
  local prev = rec.drsPrev
  if prev and not prev.open and open and cd and cl and prev.cd and prev.cl and abs(prev.cl) > 1e-6
    and abs(prev.cd) > 1e-6 and abs(v - prev.v) <= K.drsProbeMaxDv and #rec.drsPairs < K.drsProbeMax then
    rec.drsPairs[#rec.drsPairs + 1] = { cl = cl / prev.cl, cd = cd / prev.cd, v = v }
  end
  rec.drsPrev = { open = open, cd = cd, cl = cl, v = v }
end

-- Dégâts cumulés des cinq zones (km/h de choc), ou nil si illisibles.
local function damageSum(car)
  local d = get(car, 'damage')
  if d == nil then return nil end
  local sum, any = 0, false
  for z = 0, 4 do
    local v = num(d, z)
    if v then sum, any = sum + v, true end
  end
  return any and sum or nil
end

-- Incident qui fausse la mesure du tour (demande de Vincent du 02/11/2026 : « les dérapages, les têtes à queue, les
-- blocages de roues ») : la calibration et le minimum de tours propres ne doivent pas compter un tel tour. Le moteur de
-- calcul n'est pas touché : seul le tour est rejeté, avec sa raison. Chaque lecture absente (CSP ancien, voiture sans
-- physique étendue) est simplement ignorée. Renvoie la raison, ou nil.
local function incident(rec, car, now)
  local inc = rec.inc
  if inc == nil then
    -- état au début du tour : compteurs de remises en piste, de coupes et dégâts (référence)
    rec.inc = { resets = num(car, 'resetCounter'), cuts = num(car, 'lapCutsCount'), damage = damageSum(car) }
    return nil
  end
  local resets = num(car, 'resetCounter')
  if resets and inc.resets and resets > inc.resets then return 'voiture replacée sur la piste' end
  local damage = damageSum(car)
  if damage and inc.damage and damage > inc.damage + K.incidentDamage then return 'choc (dégâts)' end
  local cuts = num(car, 'lapCutsCount')
  if cuts and inc.cuts then
    -- le compteur du tour d'avant peut encore être lu à la première image : la référence suit sa remise à zéro
    if cuts < inc.cuts then inc.cuts = cuts elseif cuts > inc.cuts then return 'coupe de piste' end
  end
  local v = num(car, 'speedMs') or 0
  -- tête-à-queue : la voiture avance de travers ou recule (angle entre son axe et sa vitesse)
  local lv = get(car, 'localVelocity')
  local vx, vz = num(lv, 'x'), num(lv, 'z')
  if vx and vz and v > K.incidentSpinSpeed and math.deg(math.atan2(abs(vx), vz)) > K.incidentSpinAngle then
    return 'tête-à-queue'
  end
  -- blocage de roue (au freinage, ABS inactif) et grosse glissade du train arrière : seulement s'ils durent
  local locked, sliding = false, false
  if v > K.incidentMinSpeed then
    local wheels = get(car, 'wheels')
    local braking = (num(car, 'brake') or 0) > K.incidentBrake and bool(car, 'absInAction') ~= true
    local rear, rearN = 0, 0
    -- roue délestée (vibreur, roue intérieure levée) : un fort glissement n'y est pas un blocage
    local mass = num(car, 'mass')
    local minLoad = mass and mass * Util.G / 4 * K.incidentMinLoad or nil
    for w = 1, 4 do
      local wheel = get(wheels, w - 1)
      local ratio = num(wheel, 'slipRatio')
      local load = num(wheel, 'load')
      local loaded = not (minLoad and load and load < minLoad)
      if braking and loaded and ratio and abs(ratio) > K.incidentLockRatio then locked = true end
      local angle = w >= 3 and num(wheel, 'slipAngle') or nil
      if angle then rear, rearN = rear + abs(angle), rearN + 1 end
    end
    sliding = rearN == 2 and rear / 2 > K.incidentSlideAngle
  end
  inc.lockSince = locked and (inc.lockSince or now) or nil
  inc.slideSince = sliding and (inc.slideSince or now) or nil
  if inc.lockSince and now - inc.lockSince >= K.incidentLockTime then return 'blocage de roue' end
  if inc.slideSince and now - inc.slideSince >= K.incidentSlideTime then return 'grosse glissade' end
  return nil
end

M.TRAFFIC_REASON = 'trafic : une autre voiture à moins de ' .. K.trafficAheadM .. ' m devant ou à côté'

-- Incidents de pilotage gardés en séance de course (le tour compte pour la course seulement).
M.RACE_INCIDENTS = { ['choc (dégâts)'] = true, ['coupe de piste'] = true, ['tête-à-queue'] = true,
  ['blocage de roue'] = true, ['grosse glissade'] = true }

-- Raisons de rejet propres à l'analyse de SetupLab : AC compte ces tours (temps officiel, même setup) ; ils restent dans
-- le meilleur tour d'AC de leur famille (f.acBest). Les incidents de pilotage, plus le trafic et trois autres raisons.
-- Tour neutralisé ou pénalisé selon AdvancedIA (1.5.12, décision de Vincent du 12/11/2026) : voiture de sécurité, VSC,
-- FCY, drapeau rouge, double jaune, delta ou pénalité de ralentissement. Compté au chrono d'AC seulement : ni calibration,
-- ni rythme de course, ni consommation, ni usure (un tour sous neutralisation consomme et use moins).
M.NEUTRAL_REASON = 'tour neutralisé ou pénalisé (AdvancedIA)'

M.WEATHER_REASON = 'météo changeante pendant le tour (piste qui sèche ou se mouille)'
M.QUALITY_REASONS = { [M.NEUTRAL_REASON] = true, [M.TRAFFIC_REASON] = true, ['sortie de piste'] = true,
  [M.WEATHER_REASON] = true,
  ['répartition de freinage modifiée en roulant'] = true, ['mémoire pleine'] = true }
for reason in pairs(M.RACE_INCIDENTS) do M.QUALITY_REASONS[reason] = true end

-- Tour de rythme de course (14/11/2026) : valide, ou compté par AC et écarté de l'analyse pour le trafic ou un incident de
-- pilotage (ce qu'une séance de course garde) ; jamais un tour neutralisé, au stand ou invalidé par AC.
function M.raceLap(lap)
  if lap == nil or lap.neutral then return false end
  if lap.valid then return true end
  return lap.acValid == true and (lap.reason == M.TRAFFIC_REASON or M.RACE_INCIDENTS[lap.reason] == true
    or lap.reason == 'sortie de piste' or lap.reason == 'répartition de freinage modifiée en roulant')
end

-- Trafic (demande de Vincent du 03/11/2026 ; même règle en ligne et hors ligne, voitures de l'IA comprises, choisie par
-- Vincent le même jour) : une autre voiture juste devant (aspiration, gêne) ou à côté
-- fausse la mesure du tour, qui ne doit compter ni pour la calibration ni pour le minimum de tours propres. Distance le
-- long de la ligne IA (progression), bouclage compris ; voitures déconnectées, inactives ou dans la voie des stands
-- ignorées. Une voiture proche à l'échantillon ajoute sa durée réelle au tour ; au-delà de K.trafficMaxTime
-- cumulées, le tour est rejeté. Renvoie la raison, ou nil.
local function traffic(rec, host, p, context)
  local length, count = context.trackLength, context.carsCount
  if not (length and length > 0 and count and count > 1) then return nil end
  local getCar = get(host.ac, 'getCar')
  local near = false
  for i = 1, min(floor(count) - 1, K.trafficMaxCars) do
    local ok, other = call(getCar, i)
    -- AdvancedIA en marche (1.5.12) : voiture arrêtée ou hors de la piste selon lui ignorée (context.carIdle)
    if ok and other ~= nil and bool(other, 'isConnected') ~= false and bool(other, 'isActive') ~= false
        and bool(other, 'isInPitlane') ~= true and not (context.carIdle and context.carIdle(i)) then
      local q = num(other, 'splinePosition')
      if q then
        local d = q - p
        if d < -0.5 then d = d + 1 elseif d > 0.5 then d = d - 1 end
        d = d * length
        if d > -K.trafficBesideM and d < K.trafficAheadM then
          near = true
          break
        end
      end
    end
  end
  if near then rec.trafficTime = rec.trafficTime + (rec.sampleDt or 1 / K.recorderHz) end
  if rec.trafficTime >= K.trafficMaxTime then
    -- séance de course : le tour reste valide, marqué en trafic (analyse de la course seulement)
    if context.raceSession or context.raceRules then
      rec.trafficLap = true
      return nil
    end
    return M.TRAFFIC_REASON
  end
  return nil
end

-- À appeler à chaque frame (lecture seule). now : temps de simulation (s). signatureFn : signature
-- des crans de setup (nil si illisible), appelée seulement au passage de la ligne. context :
-- { trackLength, conditions (températures, grip), keepPositions, paused, carsCount }.
-- Renvoie le tour terminé (temps officiel confirmé), s'il y en a un.
function M.update(rec, host, now, signatureFn, context)
  -- horloge revenue en arrière (séance recommencée) : tour en cours et tour en attente abandonnés, échéancier remis à
  -- zéro (sinon plus aucun échantillon jusqu'à ce que l'horloge rattrape l'ancienne valeur)
  if rec.lastSampleAt and now < rec.lastSampleAt - 1e-3 then
    rec.nextSampleAt, rec.lastSampleAt, rec.pending, rec.startTime = nil, nil, nil, nil
    M.abort(rec, 'horloge revenue en arrière')
  end
  local frameDt = rec.lastUpdateAt and max(0, now - rec.lastUpdateAt) or 0
  rec.lastUpdateAt = now
  local ok, car = call(get(host.ac, 'getCar'), 0)
  if not ok or car == nil then return nil end
  local lapCount = num(car, 'lapCount')
  if lapCount == nil then return nil end
  local lapTimeMs = num(car, 'lapTimeMs')
  if lapTimeMs and rec.peakArmed then rec.lapTimePeak = max(rec.lapTimePeak or 0, lapTimeMs) end
  local finished, crossed = nil, false
  if rec.lastLapCount ~= nil and lapCount ~= rec.lastLapCount then
    local previous = rec.lastLapCount
    rec.lastLapCount = lapCount
    local signature, family = nil, nil
    if signatureFn then signature, family = signatureFn() end
    if rec.state == 'enregistrement' and lapCount == previous + 1 then
      if rec.pending then finished = finalize(rec, nil, 'temps officiel non confirmé') end
      context.mass, context.cgHeight = num(car, 'mass'), num(car, 'cgHeight')
      local lap = buildLap(rec, signature, context, family)
      -- références : chrono d'AC la frame d'avant et son maximum pendant le tour (pauses exclues),
      -- durée en temps de simulation (pauses comprises)
      local references = {}
      if rec.lapTimeRef then references[#references + 1] = rec.lapTimeRef / 1000 end
      if rec.lapTimePeak then references[#references + 1] = rec.lapTimePeak / 1000 end
      if rec.startTime then references[#references + 1] = now - rec.startTime end
      -- AdvancedIA en marche : son verdict sur le tour est attendu aussi (échéance du temps officiel prolongée d'autant)
      local wait = context.lapVerdict and max(K.recorderTimeWait, K.companionLapWait) or K.recorderTimeWait
      rec.pending = { lap = lap, references = references, deadline = now + wait, staleMs = rec.officialMid,
        frameDt = frameDt, verdict = context.lapVerdict, verdictFrom = now, verdictBy = now + K.companionLapWait }
    end
    startLap(rec, signature, lapCount, now, family)
    crossed = true
  elseif rec.lastLapCount == nil then
    rec.lastLapCount = lapCount
  end
  rec.lapTimeRef = lapTimeMs
  rec.peakArmed = rec.state == 'enregistrement'
  if rec.pending then finished = resolvePending(rec, car, now) or finished end
  if rec.state ~= 'enregistrement' then return finished end
  -- tour invalidé par AC, voie des stands, voiture replacée : vus à chaque image, quelle que soit la première raison
  -- retenue (temps d'AC, 09/11/2026)
  -- image du passage de ligne : la validité d'AC peut encore être celle du tour qui s'achève (comme son chrono) ; une
  -- invalidation réelle du nouveau tour reste vue dès l'image suivante (elle dure jusqu'à la fin du tour)
  local lapValid = nil
  if not crossed then lapValid = bool(car, 'isLapValid') end
  if lapValid == false then rec.acInvalid = true end
  if bool(car, 'isInPitlane') == true then rec.acDisq = true end
  local resets = num(car, 'resetCounter')
  if resets then
    if rec.acResets == nil then rec.acResets = resets elseif resets > rec.acResets then rec.acDisq = true end
  end
  -- invalidation (la première raison est conservée) ; séance de course : incidents de pilotage gardés à part
  if rec.invalid == nil and context.raceSession then
    if bool(car, 'isInPitlane') == true then
      rec.invalid = 'passage par la voie des stands'
    elseif bool(car, 'isRaceFinished') == true and rec.startTime and now - rec.startTime < K.raceFinishLapWindow then
      -- arrivée vue au début du tour : tour de décélération après le drapeau ; un drapeau vu plus tard dans le tour
      -- (fin de course au temps, drapeau un peu avant le passage de ligne) ne rejette pas le tour qui s'achève
      rec.invalid = 'tour après l\'arrivée'
    elseif rec.raceIncident == nil then
      if lapValid == false then
        rec.raceIncident = 'tour invalidé par AC'
      elseif (num(car, 'wheelsOutside') or 0) > K.maxWheelsOutside then
        rec.raceIncident = 'sortie de piste'
      end
    end
  elseif rec.invalid == nil then
    if lapValid == false then
      rec.invalid = 'tour invalidé par AC'
    elseif bool(car, 'isInPitlane') == true then
      rec.invalid = 'passage par la voie des stands'
    elseif (num(car, 'wheelsOutside') or 0) > K.maxWheelsOutside then
      -- affinage de la course hors séance de course : sortie de piste gardée comme incident, comme en course
      if context.raceRules then
        rec.raceIncident = rec.raceIncident or 'sortie de piste'
      else
        rec.invalid = 'sortie de piste'
      end
    end
  end
  if context.paused then return finished end
  -- échéancier cumulé : à 60 images/s, un échantillon toutes les deux images exactement (une simple
  -- comparaison à 1/30 s en sauterait une de temps en temps, par arrondi)
  if rec.nextSampleAt and now < rec.nextSampleAt - 1e-4 then return finished end
  rec.nextSampleAt = (rec.nextSampleAt or now) + 1 / K.recorderHz
  if rec.nextSampleAt < now then rec.nextSampleAt = now end
  -- durée réelle de l'échantillon (sous 30 images/s, chaque image en est un) : bornée (reprise après une pause)
  rec.sampleDt = rec.lastSampleAt and min(max(now - rec.lastSampleAt, 0), K.recorderSampleDtMax) or 1 / K.recorderHz
  rec.lastSampleAt = now
  -- incidents lus au rythme des échantillons (30 Hz) : assez pour un blocage de 0,3 s ; séance de course : un incident de
  -- pilotage marque le tour (le premier), une voiture replacée le rejette
  if rec.invalid == nil then
    local why = incident(rec, car, now)
    if why and (context.raceSession or context.raceRules) and M.RACE_INCIDENTS[why] then
      rec.raceIncident = rec.raceIncident or why
    else
      rec.invalid = why
    end
  end
  if rec.n >= rec.capacity then
    rec.invalid = rec.invalid or 'mémoire pleine'
    return finished
  end
  local p = num(car, 'splinePosition')
  local v = num(car, 'speedMs')
  if p == nil or v == nil then return finished end
  -- trafic : dès qu'il y a d'autres voitures (context.carsCount), en ligne comme hors ligne
  if rec.invalid == nil and not rec.trafficLap then rec.invalid = traffic(rec, host, p, context) end
  if rec.lastP then
    local d = p - rec.lastP
    if d < -0.5 then d = d + 1 elseif d > 0.5 then d = d - 1 end
    if d < 0 then
      local back = -d * (context.trackLength or 0)
      if back > K.recorderMaxGapM then
        rec.invalid = rec.invalid or ('recul de ' .. Util.fmt(back, 0) .. ' m (téléportation ?)')
        rec.acDisq = true
      end
      d = 0
    end
    rec.maxGap = max(rec.maxGap, d)
  end
  rec.lastP = p
  local i = rec.n + 1
  rec.n = i
  if i == K.recorderMinSamples then rec.officialMid = num(car, 'previousLapTimeMs') end
  local b = rec.buf
  local acc, pos = get(car, 'acceleration'), get(car, 'position')
  b.p[i], b.v[i] = p, v
  b.ax[i], b.ay[i] = (num(acc, 'z') or 0) * Util.G, (num(acc, 'x') or 0) * Util.G
  b.gas[i], b.brake[i], b.gear[i], b.rpm[i] = num(car, 'gas') or 0, num(car, 'brake') or 0, num(car, 'gear') or 0,
    num(car, 'rpm') or 0
  local s = rec.sums
  b.ers[i] = 0
  if context.ers then
    local input, kj, charge = num(car, 'kersInput'), num(car, 'kersCurrentKJ'), num(car, 'kersCharge')
    if input then
      b.ers[i] = Util.clamp(input, 0, 1)
      if input > 0 then s.ersSamples = s.ersSamples + 1 end
    end
    if kj then s.ersKjMax = max(s.ersKjMax or 0, kj) end
    if charge then
      s.ersChargeFirst = s.ersChargeFirst or charge
      s.ersChargeLast = charge
    end
  end
  local fuel = num(car, 'fuel')
  if fuel == nil then s.fuelMissing = s.fuelMissing + 1 end
  b.fuel[i] = fuel or 0
  b.x[i], b.y[i], b.z[i] = num(pos, 'x') or 0, num(pos, 'y') or 0, num(pos, 'z') or 0
  local bias = num(car, 'brakeBias') or 0
  local boost = num(car, 'turboBoost') or 0
  s.biasMin, s.biasMax = min(s.biasMin, bias), max(s.biasMax, bias)
  -- aller-retours de la répartition (au-delà de la tolérance) : une main au volant la change par crans dans un sens,
  -- une voiture qui la règle elle-même la fait aller et venir
  if s.biasRef == nil then
    s.biasRef = bias
  elseif abs(bias - s.biasRef) > K.recorderBiasTolerance then
    local dir = bias > s.biasRef and 1 or -1
    if s.biasDir ~= 0 and dir ~= s.biasDir then s.biasSwings = s.biasSwings + 1 end
    s.biasDir, s.biasRef = dir, bias
  end
  s.boostMax = max(s.boostMax, boost)
  local wheels = get(car, 'wheels')
  local win = rec.window
  local straight = abs(b.ay[i]) < K.roughMaxAy and abs(b.ax[i]) < K.roughMaxAx and v > K.roughMinSpeed and b.brake[i] < 0.05
  -- rapport constant dans la fenêtre : un passage de rapport la recommence
  if straight and win.n > 0 and b.gear[i] ~= win.gear then win.n = 0 end
  local kmOk, sideOk, water, waterOk = true, true, 0, true
  for w = 1, 4 do
    local wheel = get(wheels, w - 1)
    s.tyreTemp[w] = s.tyreTemp[w] + (num(wheel, 'tyreCoreTemperature') or 0)
    local thickness = num(wheel, 'waterThickness')
    if thickness and thickness >= 0 then water = water + thickness / 4 else waterOk = false end
    local load = num(wheel, 'load')
    if straight and load then win.load[w][win.n + 1] = load else straight = false end
    local inside, outside = num(wheel, 'tyreInsideTemperature'), num(wheel, 'tyreOutsideTemperature')
    if inside and outside then
      s.tyreIn[w], s.tyreOut[w] = s.tyreIn[w] + inside, s.tyreOut[w] + outside
    else
      sideOk = false
    end
    s.pressure[w] = s.pressure[w] + (num(wheel, 'tyrePressure') or 0)
    local km = num(wheel, 'tyreVirtualKM')
    if km == nil then
      kmOk = false
    else
      s.km[w] = s.km[w] + km
      if s.kmFirst[w] == nil then s.kmFirst[w] = km end
      s.kmLast[w] = km
    end
  end
  if kmOk then s.kmCount = s.kmCount + 1 end
  if sideOk then s.sideCount = s.sideCount + 1 end
  if waterOk then
    s.water, s.waterCount = s.water + water, s.waterCount + 1
    if water > K.recorderWetWaterM then s.waterWet = s.waterWet + 1 end
  end
  -- ABS du tour (audit R06 du 21/12/2026) : relevé à chaque échantillon, pour simuler le tour avec son propre ABS
  local absMode = num(car, 'absMode')
  if absMode then
    if absMode > 0 then s.absOn = s.absOn + 1 else s.absOff = s.absOff + 1 end
  end
  -- état de la piste à chaque échantillon (audit R05) : un changement pendant le tour en fait un tour de transition
  local cond = context.conditions
  if cond then
    if cond.bucket == 'pluie' then s.bucketWet = s.bucketWet + 1 else s.bucketDry = s.bucketDry + 1 end
    -- humidité et eau de toute la piste (jeu, 0 à 1) : plus petite et plus grande valeur du tour
    local wetness, water = cond.wetness, cond.water
    if Util.isFinite(wetness) then
      s.wetnessMin, s.wetnessMax = min(s.wetnessMin or wetness, wetness), max(s.wetnessMax or wetness, wetness)
    end
    if Util.isFinite(water) then
      s.trackWaterMin, s.trackWaterMax = min(s.trackWaterMin or water, water), max(s.trackWaterMax or water, water)
    end
  end
  if straight then
    win.n = win.n + 1
    win.v[win.n] = v
    if win.n == 1 then win.gear = b.gear[i] end
    if win.n >= K.roughWindow then closeWindow(rec) end
  else
    win.n = 0
  end
  s.count = s.count + 1
  if context.drsWing then
    local open = bool(car, 'drsActive')
    if open ~= nil then
      if open then s.drsOpen = s.drsOpen + 1 end
      local okp, physics = call(get(host.ac, 'getCarPhysics'), 0)
      local wing = okp and get(get(physics, 'wings'), context.drsWing) or nil
      drsSample(rec, open, num(wing, 'cd'), num(wing, 'cl'), v)
    end
  end
  return finished
end

local function median(list)
  if #list == 0 then return nil end
  table.sort(list)
  local m = (#list + 1) / 2
  return (list[floor(m)] + list[math.ceil(m)]) / 2
end

-- Mesure de l'effet du volet DRS : nombre de bascules, médianes des rapports cl et cd ouvert / fermé.
function M.drsSummary(rec)
  local cl, cd = {}, {}
  for i, pair in ipairs(rec.drsPairs) do cl[i], cd[i] = pair.cl, pair.cd end
  return { n = #rec.drsPairs, cl = median(cl), cd = median(cd) }
end

-- Meilleur tour valide pour une signature de setup sur un état de piste (« sec » par défaut), ou nil.
function M.best(rec, signature, bucket)
  return rec.laps.best[M.bestKey(signature, bucket)]
end

-- Progression d'un tour reconstituée par la distance parcourue depuis la ligne, normalisée (sans
-- ligne IA, splinePosition n'est pas exploitable). Renvoie un tableau, ou nil sans positions.
function M.progressFromPositions(lap)
  if lap.x == nil or lap.n < 2 then return nil end
  local p, total = { 0 }, 0
  for i = 2, lap.n do
    local dx, dy, dz = lap.x[i] - lap.x[i - 1], lap.y[i] - lap.y[i - 1], lap.z[i] - lap.z[i - 1]
    total = total + math.sqrt(dx * dx + dy * dy + dz * dz)
    p[i] = total
  end
  if total <= 0 then return nil end
  for i = 1, lap.n do p[i] = p[i] / total end
  return p
end

-- Vrai si la progression d'AC d'un tour est inexploitable (constante ou presque).
function M.progressUnusable(lap)
  local lo, hi = math.huge, -math.huge
  for i = 1, lap.n do lo, hi = min(lo, lap.p[i]), max(hi, lap.p[i]) end
  return hi - lo < 0.5
end

-- Ré-échantillonne un tour sur un pas d'abscisse ds (m) : s via la progression IA (sAtProgress),
-- interpolation linéaire. Renvoie { s, v, gas, brake, gear, rpm } triés par s.
function M.resample(lap, sAt, length, ds)
  local order = Util.progressOrder(lap.p, lap.n)
  local S = {}
  for k, i in ipairs(order) do S[k] = sAt(lap.p[i]) end
  local out = { s = {}, v = {}, gas = {}, brake = {}, gear = {}, rpm = {} }
  local j = 1
  local count = floor(length / ds)
  for k = 0, count - 1 do
    local s = k * ds
    while j < #order and S[j + 1] < s do j = j + 1 end
    local a, b = order[j], order[min(j + 1, #order)]
    local sa, sb = S[j], S[min(j + 1, #order)]
    local f = sb > sa and Util.clamp((s - sa) / (sb - sa), 0, 1) or 0
    out.s[k + 1] = s
    for _, name in ipairs({ 'v', 'gas', 'brake', 'rpm' }) do
      out[name][k + 1] = lap[name][a] + (lap[name][b] - lap[name][a]) * f
    end
    out.gear[k + 1] = f < 0.5 and lap.gear[a] or lap.gear[b]
  end
  return out
end

-- Texte compact d'un tour (§9.1), à coller dans la conversation de développement : en-tête (temps
-- officiel, masse, carburant, pneus, turbo, setup, conditions, calibration) puis un point tous les
-- K.exportLapStepM m.
function M.exportText(lap, info, sAt, length)
  local lines = {}
  local function out(text) lines[#lines + 1] = text end
  local wheels = { 'AVG', 'AVD', 'ARG', 'ARD' }
  out('SetupLab ' .. tostring(info.appVersion) .. ' — tour enregistré')
  out('Voiture : ' .. tostring(info.carId) .. ' ; circuit : ' .. tostring(info.trackId) .. ' ; longueur ' .. Util.fmt(length, 1)
    .. ' m')
  out('Temps officiel : ' .. Util.fmt(lap.time, 3) .. ' s ; valide : ' .. tostring(lap.valid)
    .. (lap.reason and (' (' .. lap.reason .. ')') or '') .. ' ; échantillons ' .. lap.n)
  out('Masse CSP : ' .. Util.fmt(lap.mass, 1) .. ' kg ; CG : ' .. Util.fmt(lap.cgHeight, 3) .. ' m ; carburant '
    .. Util.fmt(lap.fuelStart, 2) .. ' -> ' .. Util.fmt(lap.fuelEnd, 2) .. ' L ; turbo max ' .. Util.fmt(lap.boostMax, 3))
  local tyres = {}
  for w = 1, 4 do
    tyres[#tyres + 1] = wheels[w] .. ' ' .. Util.fmt(lap.tyreTemp[w], 1) .. ' °C ' .. Util.fmt(lap.pressure[w], 2) .. ' psi '
      .. Util.fmt(lap.tyreKm[w], 2) .. ' km'
  end
  out('Pneus (moyenne du tour, cœur) : ' .. table.concat(tyres, ' ; '))
  if lap.ersUsed or lap.ersDeployedKj then
    out('ERS : déploiement relevé sur ' .. Util.fmt(lap.ersUsed and 1 or 0, 0) .. ' tour ; énergie déployée '
      .. Util.fmt(lap.ersDeployedKj, 0) .. ' kJ ; charge ' .. Util.fmt(lap.ersChargeStart, 3) .. ' -> '
      .. Util.fmt(lap.ersChargeEnd, 3))
  end
  if info.drs then
    local m = info.drs.measure or {}
    out('DRS : ouvert ' .. Util.fmt((lap.drsShare or 0) * 100, 1) .. ' % du tour ; bascules mesurées ' .. tostring(m.n or 0)
      .. ' ; cl ouvert/fermé ' .. Util.fmt(m.cl, 3) .. ' ; cd ouvert/fermé ' .. Util.fmt(m.cd, 3) .. ' (H8 : '
      .. Util.fmt(info.drs.expected, 3) .. ')')
  end
  local c = lap.conditions or {}
  out('Conditions : air ' .. Util.fmt(c.airTemp, 1) .. ' °C ; piste ' .. Util.fmt(c.roadTemp, 1) .. ' °C ; grip '
    .. Util.fmt(c.roadGrip, 3))
  out('Setup : ' .. tostring(info.setupText or lap.signature))
  if info.modelTime then out('Modèle (setup de la découverte, facteurs à 1) : ' .. Util.fmt(info.modelTime, 3) .. ' s') end
  local cal = info.calibration
  if cal then
    local parts = {}
    for _, key in ipairs({ 'mu', 'power', 'drag', 'lift', 'brake' }) do
      parts[#parts + 1] = key .. '=' .. Util.fmt(cal.factors[key], 3) .. (cal.atBound[key] and ' (butée)' or '')
        .. (cal.identified[key] and '' or ' (non identifié)')
    end
    out('Calibration : ' .. table.concat(parts, ' ; ') .. ' ; utilisable ' .. tostring(cal.usable)
      .. (cal.reason and (' (' .. cal.reason .. ')') or ''))
    for _, one in ipairs(cal.runs) do
      out('  ' .. tostring(one.label) .. ' : mesuré ' .. Util.fmt(one.measuredTime, 3) .. ' s ; calibré ' .. Util.fmt(one.simTime, 3)
        .. ' s (' .. Util.fmt(one.timeError * 100, 2) .. ' %, RMS ' .. Util.fmt(one.rms * 100, 2) .. ' %) ; idéal '
        .. Util.fmt(one.idealTime, 3) .. ' s')
    end
  end
  out('s_m;v_kmh;gaz;frein;rapport;regime')
  local r = M.resample(lap, sAt, length, K.exportLapStepM)
  for k = 1, #r.s do
    out(string.format('%.0f;%.1f;%.2f;%.2f;%d;%.0f', r.s[k], r.v[k] * 3.6, r.gas[k], r.brake[k], r.gear[k], r.rpm[k]))
  end
  return table.concat(lines, '\n') .. '\n'
end

-- Ligne IA reconstituée depuis un tour (reconnaissance, §7.1 source 2 ; arbitrage A14) : positions
-- triées par progression, sans largeur (inconnue). Format de Datasource.sampleTrack. Si la
-- progression d'AC est inexploitable, elle est remplacée par la distance parcourue depuis la ligne.
function M.reconnaissance(lap, lengthSim)
  if lap.x == nil then return { ok = false, source = 'reconnaissance', reason = 'positions non conservées' } end
  local progress = lap.p
  if M.progressUnusable(lap) then
    progress = M.progressFromPositions(lap)
    if progress == nil then return { ok = false, source = 'reconnaissance', reason = 'tour immobile' } end
  end
  local order = Util.progressOrder(progress, lap.n)
  local raw = { ok = true, source = 'reconnaissance', n = 0, x = {}, y = {}, z = {}, p = {}, left = {}, right = {},
    failures = 0, sideFailures = 0, lengthSim = lengthSim }
  local lastP = -1
  for _, i in ipairs(order) do
    if progress[i] - lastP > 1e-6 then
      local k = raw.n + 1
      raw.n = k
      raw.x[k], raw.y[k], raw.z[k], raw.p[k], raw.left[k], raw.right[k] = lap.x[i], lap.y[i], lap.z[i], progress[i], -1, -1
      lastP = progress[i]
    end
  end
  if raw.n < K.trackMinSamples then
    raw.ok = false
    raw.reason = 'tour trop court pour la reconnaissance'
  end
  return raw
end

return M
