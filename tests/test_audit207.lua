-- Correctifs de l'audit du 20-21/12/2026 (2.0.7) : contrôles ciblés, en plus des scénarios de l'audit (test_audit.lua).
-- Retour arrière : la mémoire écrite par cette version doit rester lisible par la 2.0.6 publiée (Vincent y revient avant
-- chaque publication : une mémoire « plus récente » serait ignorée puis écrasée à vide par la 2.0.6).
local T = require('t')
local Config = require('src/config')
local Store = require('src/store')
local Exporter = require('src/exporter')
local C = require('src/companion')
local Opt = require('src/optimizer')
local Datasource = require('src/datasource')
local Util = require('src/util')
local Fake = require('fakehost')

local K = Config.K
local tests = {}

local function store206()
  return assert(loadstring(PY.readApp('tests/compat/store_206.lua'), '@tests/compat/store_206.lua'))()
end

tests['AV01 mémoire écrite par la 2.0.7 relue par la 2.0.6 : rien d\'ignoré, mêmes entrées'] = function()
  local Old = store206()
  T.eq(Old.VERSION, Store.VERSION, 'version du format inchangée')
  local entries = {
    settings = { refineMinLaps = 8, calibrationAuto = false },
    ['mem:formula_k:monza:quali:sec'] = { file = 'Ref.ini', hash = 123456, version = 3, best = 91.2, locked = true,
      noname = true, stamp = 1792000000 },
    ['cal:formula_k:monza:1'] = { mu = 0.97, power = 1.01, model = K.modelVersion, data = 42, stamp = 1792000000 },
  }
  local text = Store.serialize(entries)
  local back, why = Old.parse(text)
  T.ok(why == nil or not tostring(why):find('ignoré'), tostring(why))
  T.eq(back.settings.refineMinLaps, 8)
  T.eq(back['mem:formula_k:monza:quali:sec'].file, 'Ref.ini')
  T.eq(back['mem:formula_k:monza:quali:sec'].locked, true)
  T.eq(back['mem:formula_k:monza:quali:sec'].noname, nil, 'champ nouveau ignoré seul par la 2.0.6')
  -- et la 2.0.7 relit la mémoire de la 2.0.6
  local again, why2 = Store.parse(Old.serialize(back))
  T.eq(why2, nil)
  T.eq(again['mem:formula_k:monza:quali:sec'].best, 91.2)
end

tests['AV02 mémoire d\'une version plus récente : gardée intacte, rien écrit, remise à vide sur demande seulement'] = function()
  local h = Fake.new({ car = require('fixtures/cars/lamborghini_huracan_gt3_evo2'), track = require('fixtures/tracks/monza'),
    stored = {} })
  h.stored[Store.KEY] = 'setuplab-store 99|settings#refineMinLaps=10'
  local store = Store.open(h)
  T.eq(store.status, 'incompatible')
  T.contains(store.reason, 'plus récente')
  Store.put(store, 'settings', { refineMinLaps = 7 })
  T.no(Store.flush(store, true), 'jamais écrit par-dessus')
  T.eq(h.stored[Store.KEY], 'setuplab-store 99|settings#refineMinLaps=10')
  T.ok(Store.reset(store))
  T.ok(Store.flush(store, true))
  T.contains(h.stored[Store.KEY], 'settings#refineMinLaps=7', 'entrées de la séance gardées')
  -- lecture en échec : rien n'est écrit non plus
  local h2 = Fake.new({ car = require('fixtures/cars/lamborghini_huracan_gt3_evo2'), track = require('fixtures/tracks/monza'),
    stored = {} })
  local real = h2.ac.storage
  h2.ac.storage = function(key, default)
    local v = real(key, default)
    return setmetatable({}, { __index = { get = function() error('disque') end, set = function(_, x) v:set(x) end } })
  end
  local broken = Store.open(h2)
  T.eq(broken.status, 'illisible')
  Store.put(broken, 'settings', { refineMinLaps = 7 })
  T.no(Store.flush(broken, true))
  T.no(Store.reset(broken), 'remise à vide réservée au format incompatible')
end

tests['AV03 replay : un état absent ou illisible suspend les opérations'] = function()
  local function session(sim) return { ac = { getSim = function() return sim end } } end
  local missing = 'état de la séance illisible'
  T.eq(Exporter.replayBlocker(session({})), missing)
  T.eq(Exporter.replayBlocker(session({ isReplayActive = false })), missing)
  T.eq(Exporter.replayBlocker(session({ isReplayActive = false, isReplayOnlyMode = false })), nil)
  local cdata = setmetatable({}, { __index = function(_, k) error('champ absent : ' .. k) end })
  T.eq(Exporter.replayBlocker(session(cdata)), missing)
  T.eq(Exporter.replayBlocker({ ac = { getSim = function() return { isReplayActive = true } end } }), 'replay en cours')
  T.eq(Exporter.replayBlocker({ ac = { getSim = function() error('x') end } }), 'état de la séance illisible')
end

tests['AV04 noms partagés coupés à huit octets sans couper un caractère'] = function()
  local text = C.stateText({ kind = 'race', compound = 'Intermé2', pitc = '1234567é', sess = 0 })
  T.eq(text:match(';pitc=([^;]+)'), '1234567')
  T.eq(text:match(';compound=([^;]+)'), 'Intermé', 'neuf octets : le dernier caractère entier tombe')
  local t2 = C.stateText({ kind = 'race', pitc = 'ééééé', sess = 0 })
  T.eq(t2:match(';pitc=([^;]+)'), 'éééé')
end

tests['AV05 carburant de qualification : réservoir trop petit signalé'] = function()
  local var = { key = 'fuel', rangeLo = 0, rangeHi = 7, kind = 'linear' }
  local space = { byKey = { fuel = var } }
  local saved = require('src/setup_space').physical
  local Space = require('src/setup_space')
  Space.physical = function(_, d) return d end
  local ok, err = pcall(function()
    local d, liters, target, note = Opt.qualiFuel(space, { fuelQualiLaps = 0 }, 2.85, false)
    T.eq(d, 7)
    T.eq(liters, 7)
    T.ok(target > 7)
    T.contains(note, 'il manque')
    local _, _, _, fine = Opt.qualiFuel(space, { fuelQualiLaps = 1 }, 2, true)
    T.eq(fine, nil)
    local _, _, _, reduced = Opt.qualiFuel(space, { fuelQualiLaps = 3 }, 2.2, true)
    T.contains(reduced, 'marge réduite')
  end)
  Space.physical = saved
  assert(ok, err)
end

tests['AV06 empreinte de la voiture : une courbe changée la change, l\'ordre de lecture non'] = function()
  local function car(scale, order)
    return {
      iniOrder = { 'car.ini' }, ini = { ['car.ini'] = { order = { 'BASIC' }, sections = { BASIC = { TOTALMASS = '1250' } } } },
      lutOrder = order, luts = {
        ['power.lut'] = Util.lutNew({ 0, 5000, 9000 }, { 100 * scale, 400 * scale, 350 * scale }),
        ['tyres.lut'] = Util.lutNew({ 0, 1 }, { 1, 2 }),
      },
      ratioOrder = {}, ratios = {},
    }
  end
  local a = Datasource.fingerprint(car(1, { 'power.lut', 'tyres.lut' }))
  T.eq(Datasource.fingerprint(car(1, { 'tyres.lut', 'power.lut' })), a, 'ordre de lecture sans effet')
  T.ok(Datasource.fingerprint(car(0.7, { 'power.lut', 'tyres.lut' })) ~= a, 'couple changé')
  local missing = car(1, { 'power.lut', 'tyres.lut' })
  missing.luts['tyres.lut'] = nil
  T.ok(Datasource.fingerprint(missing) ~= a, 'courbe devenue illisible')
  T.eq(K.modelVersion, 6, 'nouvelles conditions physiques et moyennes par essieu')
end

tests['AV07 pressions gauche et droite différentes : signalées avec le résultat, en français et en anglais'] = function()
  local body = [==[
    return function(left, right)
      local h, a = boot()
      spinner(h, 'PRESSURE_LF').value = left
      spinner(h, 'PRESSURE_RF').value = right
      wait(h, function() return a.discoveryState == 'done' and a.report ~= nil end)
      return a
    end ]==]
  local start = assert(loadstring(PY.readApp('tests/audit/commun.lua') .. '\n' .. body, '@AV07'))()
  local a = start(29, 33)
  local split = Opt.pressureSplit(a.discovery.space, {})
  T.ok(split and #split == 1 and split[1].axle == 'F', 'écart avant relevé')
  T.ok(math.abs(split[1].lo - 29) < 0.01 and math.abs(split[1].hi - 33) < 0.01 and math.abs(split[1].mean - 31) < 0.01)
  local Ui, L = require('src/ui'), require('src/i18n')
  local found = nil
  for _, n in ipairs(Ui.resultNotes('quali', 'sec', { calibrated = true, pressureSplit = split })) do
    if n.key == 'pressure' then found = n.text end
  end
  T.contains(found, 'Pressions avant gauche et droite différentes')
  L.set('en')
  local en = L.t(found)
  L.set('fr')
  T.contains(en, 'Front left and right pressures differ')
  local same = start(31, 31)
  T.eq(Opt.pressureSplit(same.discovery.space, {}), nil, 'pressions égales : rien')
end

tests['AV08 purge du stockage : même résultat octet pour octet que la purge d\'avant, une sérialisation'] = function()
  local function fill()
    local s = { entries = {} }
    Store.put(s, 'settings', { language = 'fr' }, 1)
    for i = 1, 1400 do
      Store.put(s, 'rlaps:voiture' .. i .. ':piste:-', { laps = 20 }, 1000 + (i * 7919) % 1400)
      Store.put(s, 'mem:voiture' .. i .. ':piste:quali:sec', { hash = 'h' .. i, file = 'f' .. i .. '.ini', locked = i % 5 == 0 },
        2000 + (i * 104729) % 1400)
    end
    return s
  end
  -- la purge de la 2.0.6 (une entrée, une sérialisation), recopiée ici pour la comparaison
  local function oldPurge(store)
    local text = Store.serialize(store.entries)
    while #text > K.storeMaxBytes do
      local victim, bestRank, bestStamp = nil, math.huge, math.huge
      for key, entry in pairs(store.entries) do
        local kind = key:match('^([^:]+)')
        local rank = nil
        if kind ~= 'settings' and Store.SCHEMAS[kind] then
          rank = (kind == 'mem' and entry.locked == true) and 6 or (Store.PURGE_RANK[kind] or 1)
        end
        local stamp = entry.stamp or 0
        if rank and (rank < bestRank or (rank == bestRank and (stamp < bestStamp
            or (stamp == bestStamp and key < victim)))) then
          victim, bestRank, bestStamp = key, rank, stamp
        end
      end
      if victim == nil then break end
      store.entries[victim] = nil
      store.purged = store.purged or {}
      store.purged[#store.purged + 1] = victim
      text = Store.serialize(store.entries)
    end
    return text
  end
  local a, b = fill(), fill()
  T.ok(#Store.serialize(a.entries) > K.storeMaxBytes, 'au-delà de la limite')
  local t0 = PY.clock()
  local new = Store.purge(a)
  local t1 = PY.clock()
  local old = oldPurge(b)
  local t2 = PY.clock()
  T.eq(new, old, 'texte identique')
  T.eq(#a.purged, #b.purged)
  for i = 1, #a.purged do T.eq(a.purged[i], b.purged[i]) end
  T.ok(#new <= K.storeMaxBytes)
  PY.note('AV08', string.format('%d entrées retirées : %.1f ms (avant : %.1f ms)', #a.purged, (t1 - t0) * 1000, (t2 - t1) * 1000))
end

tests['AV09 nouveaux messages composés : traduits en entier en anglais'] = function()
  local L = require('src/i18n')
  local cases = {
    'v3 non validée : fichier illisible.',
    'v2 non validée : réglages absents pour cette voiture : ARB_FRONT.',
    'setup proposé, réglages gardés',
    'Carburant : réserve réduite : 40.0 L au départ, il manque 2.5 L pour la réserve (1 tour et 1 L) ; 12 tour(s) au plus réservoir plein',
    'Carburant : relais impossible : réservoir plein 20.0 L pour 25.00 L par tour, il manque 5.0 L pour boucler un tour ; consommation '
      .. 'de 25.0 L par tour hors du domaine du modèle : bornée à 12 L, carburant à vérifier',
    'Carburant : réservoir plein (60.0 L) : 3 tours demandent 66.0 L, il manque 6.0 L',
    "1:33.400 ; gain réel -0.120 s (prévu pour l'essai complet -0.300 s, à recalculer pour les réglages gardés)",
    'Avant 1:33.400',
    'Pressions arrière gauche et droite différentes (25.0 / 26.0 psi) : le modèle calcule avec leur moyenne (25.5 psi), '
      .. "l'écart est gardé dans le fichier ; surveiller la température de chaque pneu.",
  }
  L.set('en')
  local ok, err = pcall(function()
    for _, s in ipairs(cases) do
      local out = L.t(s)
      T.ok(out ~= s, 'non traduit : ' .. s)
      for _, frag in ipairs({ 'é', 'è', 'à', ' tour', 'réservoir', 'Avant', 'gardés', 'prévu', 'non validée' }) do
        T.ok(not out:find(frag, 1, true), 'reste du français (' .. frag .. ') : ' .. out)
      end
    end
  end)
  L.set('fr')
  assert(ok, err)
end

return tests
