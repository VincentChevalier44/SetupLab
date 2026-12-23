-- SetupLab — explications des réglages proposés (§12.2). Noyau pur (D5).
--
-- Une phrase courte en français par réglage : sens du changement, raison tirée du circuit ou de la
-- simulation (part du tour concernée, équilibre, pression à chaud, vitesse de pointe…), gain. Les
-- métriques « avant / après » viennent de la simulation du setup proposé avec et sans ce réglage.

local Util = require('src/util')
local Config = require('src/config')
local L = require('src/i18n')
local Sim = require('src/laptime_sim')
local LIMIT = Sim.LIMIT

local M = {}

local fmt = Util.fmt

M.FAST_CORNER = Config.K.fastCornerKmh / 3.6   -- §7.3 : virage rapide
M.SLOW_CORNER = Config.K.slowCornerKmh / 3.6   -- §7.3 : virage lent

-- Part du temps au tour (0–1) par situation, d'après un tour simulé (buf de Sim.run) : virages rapides
-- et lents (limités par l'adhérence), pleine charge, freinage.
function M.trackStats(track, buf)
  local total, fast, slow, power, brake = 0, 0, 0, 0, 0
  local n, ds = track.n, track.ds
  for k = 1, n do
    local v = buf.v[k]
    local v2 = buf.v[k < n and k + 1 or 1]
    local dt = 2 * ds / math.max(Config.K.simMinSpeed, v + v2)
    total = total + dt
    local code = buf.limit[k]
    if code == LIMIT.corner then
      if v >= M.FAST_CORNER then fast = fast + dt elseif v <= M.SLOW_CORNER then slow = slow + dt end
    elseif code == LIMIT.power then
      power = power + dt
    elseif code == LIMIT.brake then
      brake = brake + dt
    end
  end
  if total <= 0 then total = 1 end
  return { fast = fast / total, slow = slow / total, power = power / total, brake = brake / total }
end

-- Équilibre par virage (§12.1) : points limités par l'adhérence en virage regroupés en virages (suites
-- de points contigus), équilibre moyen pondéré par le temps, abscisse du milieu. Renvoie la liste
-- { s, balance, v } (v : vitesse minimale du virage).
function M.cornerBalance(track, buf)
  local list, current = {}, nil
  local n, ds = track.n, track.ds
  for k = 1, n do
    local v = buf.v[k]
    if buf.limit[k] == LIMIT.corner and (buf.balance[k] or 0) > 0 then
      local dt = ds / math.max(Config.K.simMinSpeed, v)
      if current == nil then
        current = { s0 = track.s[k], sum = 0, time = 0, v = v }
        list[#list + 1] = current
      end
      current.sum, current.time = current.sum + buf.balance[k] * dt, current.time + dt
      current.s1, current.v = track.s[k], math.min(current.v, v)
    else
      current = nil
    end
  end
  local out = {}
  for _, c in ipairs(list) do out[#out + 1] = { s = (c.s0 + c.s1) / 2, balance = c.sum / c.time, v = c.v } end
  return out
end

local function pct(x) return fmt(x * 100, 0) .. ' %' end

-- Mots des phrases, en français et en anglais (décision de Vincent du 26/10/2026 : toute l'application traduite) ;
-- la phrase anglaise est apprise par la traduction (i18n.remember) : elle s'affiche si l'anglais est choisi.
local WORDS = {
  fr = {
    sep = ' : ',
    step = ' cran', steps = ' crans', gain = ' ; gain %s s', negligible = ' ; effet seul négligeable, utile avec les autres réglages',
    cost = ' ; coût %s s seul, compensé par les autres réglages', balanceSame = 'équilibre inchangé', balance = 'équilibre %s -> %s (%s)',
    neutral = 'plus neutre', under = 'plus sous-vireur', over = 'plus survireur', top = 'pointe %s -> %s km/h',
    fast = '%s du tour en virages rapides', downforce = 'plus d\'appui', power = '%s du tour à pleine charge', drag = 'moins de traînée',
    gearing = 'étagement adapté au circuit', rearLock = 'blocage de l\'arrière en premier %s -> %s du freinage',
    moreFront = 'plus de freinage à l\'avant', moreRear = 'plus de freinage à l\'arrière', brake = '%s du tour au freinage',
    torque = 'couple limitant à haute vitesse', modulation = 'marge de dosage sans ABS', hot = ' : à chaud %s -> %s psi',
    ideal = ' (idéale %s)', closer = ' : pression à chaud plus proche de l\'idéale',
    corner = 'plus d\'adhérence en virage, un peu moins au freinage et en traction',
    traction = 'plus d\'adhérence au freinage et en traction, un peu moins en virage',
    roll = 'répartition de la raideur au roulis (équilibre)', inside = 'motricité de la roue intérieure en sortie de virage lent',
    slow = '%s du tour en virages lents', yaw = 'moins de sous-virage en sortie de virage (moment de lacet du blocage)',
    rod = ' mm : appui et assiette (repère de hauteur vérifié au stand)',
    damper = ' : variation de charge des pneus sur la rugosité mesurée, plateforme aéro',
  },
  en = {
    step = ' step', steps = ' steps', gain = '; gain %s s', negligible = '; negligible effect alone, useful with the other settings',
    cost = '; costs %s s alone, made up for by the other settings', balanceSame = 'balance unchanged', balance = 'balance %s -> %s (%s)',
    neutral = 'more neutral', under = 'more understeer', over = 'more oversteer', top = 'top speed %s -> %s km/h',
    fast = '%s of the lap in fast corners', downforce = 'more downforce', power = '%s of the lap at full throttle', drag = 'less drag',
    gearing = 'gearing suited to the track', rearLock = 'rear locking first %s -> %s of braking',
    moreFront = 'more braking at the front', moreRear = 'more braking at the rear', brake = '%s of the lap under braking',
    torque = 'torque-limited at high speed', modulation = 'modulation margin without ABS', hot = ': hot %s -> %s psi',
    ideal = ' (ideal %s)', closer = ': hot pressure closer to the ideal',
    corner = 'more grip in corners, a little less under braking and traction',
    traction = 'more grip under braking and traction, a little less in corners',
    roll = 'roll stiffness distribution (balance)', inside = 'inside wheel traction out of slow corners',
    slow = '%s of the lap in slow corners', yaw = 'less understeer on corner exit (locking yaw moment)',
    rod = ' mm: downforce and rake (height reference checked in the pits)',
    damper = ': tyre load variation over the measured roughness, aero platform',
  },
  it = {
    step = ' scatto', steps = ' scatti', gain = '; guadagno %s s',
    negligible = '; effetto trascurabile da solo, utile con gli altri parametri',
    cost = '; costa %s s da solo, compensato dagli altri parametri', balanceSame = 'bilanciamento invariato',
    balance = 'bilanciamento %s -> %s (%s)', neutral = 'più neutro', under = 'più sottosterzante',
    over = 'più sovrasterzante', top = 'velocità di punta %s -> %s km/h', fast = '%s del giro in curve veloci',
    downforce = 'più carico', power = '%s del giro a pieno gas', drag = 'meno resistenza',
    gearing = 'rapportatura adatta al circuito', rearLock = 'bloccaggio prima al posteriore %s -> %s della frenata',
    moreFront = 'più frenata all\'anteriore', moreRear = 'più frenata al posteriore',
    brake = '%s del giro in frenata', torque = 'coppia limitante ad alta velocità',
    modulation = 'margine di modulazione senza ABS', hot = ': a caldo %s -> %s psi', ideal = ' (ideale %s)',
    closer = ': pressione a caldo più vicina all\'ideale',
    corner = 'più aderenza in curva, un po\' meno in frenata e in trazione',
    traction = 'più aderenza in frenata e in trazione, un po\' meno in curva',
    roll = 'ripartizione della rigidità a rollio (bilanciamento)',
    inside = 'trazione della ruota interna in uscita dalle curve lente', slow = '%s del giro in curve lente',
    yaw = 'meno sottosterzo in uscita di curva (momento d\'imbardata del bloccaggio)',
    rod = ' mm: carico e rake (riferimento d\'altezza verificato ai box)',
    damper = ': variazione di carico delle gomme sulla rugosità misurata, piattaforma aerodinamica',
  },
  es = {
    step = ' clic', steps = ' clics', gain = '; ganancia %s s',
    negligible = '; efecto despreciable por sí solo, útil con los demás ajustes',
    cost = '; cuesta %s s por sí solo, compensado por los demás ajustes', balanceSame = 'equilibrio sin cambios',
    balance = 'equilibrio %s -> %s (%s)', neutral = 'más neutro', under = 'más subvirador', over = 'más sobrevirador',
    top = 'velocidad punta %s -> %s km/h', fast = '%s de la vuelta en curvas rápidas',
    downforce = 'más carga aerodinámica', power = '%s de la vuelta a fondo', drag = 'menos resistencia aerodinámica',
    gearing = 'desarrollos adaptados al circuito', rearLock = 'el eje trasero bloquea primero %s -> %s de la frenada',
    moreFront = 'más frenada delante', moreRear = 'más frenada detrás', brake = '%s de la vuelta frenando',
    torque = 'limitado por el par a alta velocidad', modulation = 'margen de dosificación sin ABS',
    hot = ': en caliente %s -> %s psi', ideal = ' (ideal %s)',
    closer = ': presión en caliente más cercana a la ideal',
    corner = 'más agarre en curva, algo menos en frenada y en tracción',
    traction = 'más agarre en frenada y en tracción, algo menos en curva',
    roll = 'reparto de la rigidez al balanceo (equilibrio)',
    inside = 'tracción de la rueda interior a la salida de curvas lentas', slow = '%s de la vuelta en curvas lentas',
    yaw = 'menos subviraje a la salida de curva (momento de guiñada del bloqueo)',
    rod = ' mm: carga aerodinámica y rake (referencia de altura verificada en boxes)',
    damper = ': variación de carga de los neumáticos sobre la rugosidad medida, plataforma aerodinámica',
  },
  de = {
    step = ' Stufe', steps = ' Stufen', gain = '; Gewinn %s s',
    negligible = '; Effekt allein vernachlässigbar, nützlich mit den anderen Einstellungen',
    cost = '; kostet allein %s s, durch die anderen Einstellungen ausgeglichen', balanceSame = 'Balance unverändert',
    balance = 'Balance %s -> %s (%s)', neutral = 'neutraler', under = 'mehr Untersteuern', over = 'mehr Übersteuern',
    top = 'Topspeed %s -> %s km/h', fast = '%s der Runde in schnellen Kurven', downforce = 'mehr Abtrieb',
    power = '%s der Runde unter Vollgas', drag = 'weniger Luftwiderstand',
    gearing = 'Getriebeabstufung passend zur Strecke',
    rearLock = 'Hinterachse blockiert zuerst %s -> %s der Bremsphase', moreFront = 'mehr Bremswirkung vorne',
    moreRear = 'mehr Bremswirkung hinten', brake = '%s der Runde auf der Bremse',
    torque = 'drehmomentbegrenzt bei hohem Tempo', modulation = 'Dosierspielraum ohne ABS',
    hot = ': warm %s -> %s psi', ideal = ' (ideal %s)', closer = ': Warmdruck näher am Idealwert',
    corner = 'mehr Grip in Kurven, etwas weniger beim Bremsen und in der Traktion',
    traction = 'mehr Grip beim Bremsen und in der Traktion, etwas weniger in Kurven',
    roll = 'Verteilung der Wanksteifigkeit (Balance)',
    inside = 'Traktion des kurveninneren Rads am Ausgang langsamer Kurven', slow = '%s der Runde in langsamen Kurven',
    yaw = 'weniger Untersteuern am Kurvenausgang (Giermoment der Sperre)',
    rod = ' mm: Abtrieb und Rake (Höhenreferenz in der Box geprüft)',
    damper = ': Radlastschwankung über die gemessene Unebenheit, Aero-Plattform',
  },
}

local function signed(W, clicks)
  return (clicks > 0 and '+' or '') .. clicks .. (math.abs(clicks) > 1 and W.steps or W.step)
end

local function gainText(W, contribution)
  if contribution == nil then return '' end
  if contribution >= Config.K.lapTimeEps then return W.gain:format(fmt(contribution, 2)) end
  if contribution > -Config.K.lapTimeEps then return W.negligible end
  return W.cost:format(fmt(-contribution, 2))
end

-- Morceau « libellé valeur » seulement si la valeur est connue (aucun chiffre inventé, relecture J8 m1).
local function part(text, value)
  if value == nil then return nil end
  return text
end

local function join(list)
  local out = {}
  for i = 1, #list do
    if list[i] then out[#out + 1] = list[i] end
  end
  return table.concat(out, ', ')
end

local function balanceWord(W, before, after)
  if before == nil or after == nil then return '' end
  local move = after - before
  if math.abs(move) < 0.002 then return W.balanceSame end
  return W.balance:format(fmt(before, 3), fmt(after, 3), math.abs(after - 1) < math.abs(before - 1) and W.neutral
    or (after < 1 and W.under or W.over))
end

local function sentence(W, label, c, ctx)
  local kind = c.var.kind
  local before, after, stats = ctx and ctx.before or {}, ctx and ctx.after or {}, ctx and ctx.stats or {}
  local gain = gainText(W, c.contribution)
  local topSpeed = before.vMax and after.vMax and W.top:format(fmt(before.vMax * 3.6, 0), fmt(after.vMax * 3.6, 0)) or nil
  local balance = before.balance and after.balance and balanceWord(W, before.balance, after.balance) or nil
  local sep = W.sep or ': '
  if kind == 'wing' then
    if c.clicks > 0 then
      return label .. ' ' .. signed(W, c.clicks) .. sep .. join({ part(stats.fast and W.fast:format(pct(stats.fast)), stats.fast),
        W.downforce, balance }) .. gain
    end
    return label .. ' ' .. signed(W, c.clicks) .. sep .. join({ part(stats.power and W.power:format(pct(stats.power)), stats.power),
      W.drag, topSpeed }) .. gain
  elseif kind == 'gear' or kind == 'final' then
    return label .. ' ' .. fmt(c.from, 3) .. ' -> ' .. fmt(c.to, 3) .. sep .. join({ topSpeed, W.gearing }) .. gain
  elseif kind == 'brakeBias' then
    return label .. ' ' .. fmt(c.from * 100, 1) .. ' -> ' .. fmt(c.to * 100, 1) .. ' %' .. sep .. join({
      part(before.rearLock and after.rearLock and W.rearLock:format(pct(before.rearLock), pct(after.rearLock)), before.rearLock),
      c.to > c.from and W.moreFront or W.moreRear }) .. gain
  elseif kind == 'brakePower' then
    return label .. ' ' .. fmt(c.from * 100, 0) .. ' -> ' .. fmt(c.to * 100, 0) .. ' %' .. sep .. join({
      part(stats.brake and W.brake:format(pct(stats.brake)), stats.brake), c.clicks > 0 and W.torque or W.modulation }) .. gain
  elseif kind == 'pressure' then
    return label .. ' ' .. fmt(c.from, 1) .. ' -> ' .. fmt(c.to, 1) .. ' psi' .. (before.hot and after.hot
      and (W.hot:format(fmt(before.hot, 1), fmt(after.hot, 1)) .. (after.ideal and W.ideal:format(fmt(after.ideal, 1)) or ''))
      or W.closer) .. gain
  elseif kind == 'camber' then
    return label .. ' ' .. fmt(c.from, 1) .. ' -> ' .. fmt(c.to, 1) .. '°' .. sep .. join({ c.to < c.from and W.corner or W.traction,
      balance }) .. gain
  elseif kind == 'arb' or kind == 'spring' or kind == 'heave' then
    return label .. ' ' .. signed(W, c.clicks) .. sep .. (balance or W.roll) .. gain
  elseif kind == 'diffPower' then
    return label .. ' ' .. fmt(c.from * 100, 0) .. ' -> ' .. fmt(c.to * 100, 0) .. ' %' .. sep .. (c.clicks > 0
      and join({ W.inside, part(stats.slow and W.slow:format(pct(stats.slow)), stats.slow) }) or W.yaw) .. gain
  elseif kind == 'rod' then
    return label .. ' ' .. fmt(c.from * 1000, 1) .. ' -> ' .. fmt(c.to * 1000, 1) .. W.rod .. gain
  elseif kind == 'damperSlow' or kind == 'damperFast' or kind == 'bumpStop' or kind == 'packer' then
    return label .. ' ' .. signed(W, c.clicks) .. W.damper .. gain
  elseif kind == 'limiter' then
    return label .. ' ' .. fmt(c.from * 100, 0) .. ' -> ' .. fmt(c.to * 100, 0) .. ' %' .. gain
  end
  return label .. sep .. fmt(c.from, 3) .. ' -> ' .. fmt(c.to, 3) .. gain
end

-- Explication d'un changement dans une langue : calculée à la première demande, puis gardée (et apprise par la
-- traduction). Sans mots pour la langue : la phrase française traduite.
function M.text(c, lang)
  if lang == 'fr' or type(c) ~= 'table' or c.explanation == nil then return c and c.explanation end
  if lang == 'en' and c.explanationEn then return c.explanationEn end
  c.explanations = c.explanations or {}
  local hit = c.explanations[lang]
  if hit then return hit end
  local W = WORDS[lang]
  local out = (W and c.var) and sentence(W, L.to(lang, c.var.label), c, c.explainCtx) or L.to(lang, c.explanation)
  L.remember(c.explanation, out, lang)
  c.explanations[lang] = out
  return out
end

-- Phrase d'un changement en français, et dans la langue choisie si c'est une autre (les autres langues à la demande,
-- M.text). c : { var = { kind, label }, clicks, from, to, contribution } ; ctx : { stats (trackStats), before, after
-- (métriques sans / avec le réglage : balance, rearLock, vMax, hot, ideal) }. Renvoie le français, puis l'anglais si
-- l'anglais est la langue choisie.
function M.change(c, ctx)
  local fr = sentence(WORDS.fr, c.var.label, c, ctx)
  c.explanation, c.explanationEn, c.explanations, c.explainCtx = fr, nil, nil, ctx
  if L.lang ~= 'fr' then M.text(c, L.lang) end
  return fr, c.explanations and c.explanations.en or nil
end

return M
