-- Matrice de l'audit initial. Une découverte par couple, puis qualification et course sur le sec et sous la pluie.
-- Les fichiers de mods ne quittent pas le banc local. Les écritures et relectures de setups sont simulées.
local T, Fake = require('t'), require('fakehost')
local Id, Space = require('src/setup_identity'), require('src/setup_space')
local Strategy = require('src/race_strategy')
local tests = {}

local function wait(h, test)
  for _ = 1, 60000 do
    h.sim.time = h.sim.time + 1000 / 60
    script.SETUPLAB__UPDATE(1 / 60)
    if test() then return end
  end
  error('échéance dépassée')
end

local function run(h, app, id, kind, bucket)
  if kind == 'race' then Fake.raceReady(h, app, 6) end
  local q = app[kind]
  app.handleIntents({ [kind .. 'Start'] = true })
  T.ok(q ~= app[kind], app.ui.message)
  q = assert(app[kind])
  wait(h, function() return q.state ~= 'running' end)
  T.eq(q.state, 'done', q.error)
  T.eq(q.conditions.bucket, bucket)
  local r = q.result
  T.finite(r.timeCurrent)
  T.finite(r.timeProposed)
  T.ok(r.timeCurrent > 0 and r.timeProposed > 0)
  T.no(Strategy.blocker(r))
  -- Distinguer une perte en temps brut d'une dégradation selon le critère du modèle.
  T.finite(r.currentJ)
  T.finite(r.proposedJ)
  if kind == 'race' and not (r.compound and r.compound.imposed) then
    T.ok(r.proposedJ <= r.currentJ + 1e-9, 'dégradation du score de course avec une gomme libre')
  end
  PY.note('score ' .. id .. ' ' .. bucket .. ' ' .. kind, string.format('%.6f → %.6f (%s, %s)',
    r.currentJ, r.proposedJ, r.compound and r.compound.imposed and 'imposé' or 'libre',
    r.compound and r.compound.changed and 'différent' or 'identique'))
  local d = q.discovery
  local before = h.ac.stringifyCurrentSetup(true, false)
  app.handleIntents({ [kind .. 'Save'] = true })
  T.ok(q.saveStatus and q.saveStatus.ok, app.ui.message)
  local saved = assert(app.saved[kind])
  T.eq(saved.bucket, bucket)
  T.eq(h.written[saved.path], saved.text)
  T.eq(h.ac.stringifyCurrentSetup(true, false), before)
  local why, actual = Id.check(saved.text, d)
  T.no(why, why)
  local expected, errors = Space.values(d.space, r.deltas, { fuel = true })
  T.eq(#errors, 0)
  for key, value in pairs(expected) do T.eq(actual[Id.key(key)], value, key) end
  if r.compound then T.eq(actual.TYRES, r.compound.index) end
  for key, aid in pairs(r.aids or {}) do
    if aid.to then T.eq(actual[key], aid.to, key) end
  end
  if r.race then
    T.eq(r.race.laps, 6)
    if d.space.byKey.fuel then T.eq(actual.FUEL, r.race.fuelStart) end
  elseif r.fuel and r.fuel.liters then
    T.eq(actual.FUEL, r.fuel.liters)
  end
  T.eq(app.perf.errors, 0)
  PY.note(id .. ' ' .. bucket .. ' ' .. kind, string.format('%d éval. %.3f → %.3f s, %s L, %d modifications hors carburant',
    r.evaluations, r.timeCurrent, r.timeProposed, tostring(actual.FUEL), #r.changes))
end

local function scenario(id, car, track)
  return function()
    local h = Fake.new({ car = require('fixtures/cars/' .. car), track = require('fixtures/tracks/' .. track),
      kers = car == 'urd_px1_aura', drs = car == 'whk_dtm_2026', applyAids = true })
    h.sim.raceSessionType = 1
    Fake.install(h)
    assert(loadfile(PY.appDir .. '/SetupLab.lua'))()
    local app = rawget(_G, 'SETUPLAB').app
    app.settings.optBudgetEvalsQ, app.settings.optBudgetEvalsC = 100, 20
    wait(h, function() return app.discoveryState == 'done' and app.report ~= nil end)
    T.eq(h.writeCalls, 0)
    for _, bucket in ipairs({ 'sec', 'pluie' }) do
      if bucket == 'pluie' then
        h.sim.rainIntensity, h.sim.rainWater, h.sim.rainWetness = 0.5, 0.5, 0.5
        Fake.settleConditions(h, app)
      end
      T.eq(app.wet.state, bucket)
      run(h, app, id, 'quali', bucket)
      run(h, app, id, 'race', bucket)
    end
    T.eq(#h.loadCalls, 0)
    T.eq(h.pitCalls, 0)
  end
end

local cars = { 'formula_k', 'lamborghini_huracan_gt3_evo2', 'urd_px1_aura', 'whk_dtm_2026' }
local tracks = { 'spa', 'monza', 'ks_red_bull_ring-layout_gp', 'ks_nordschleife-nordschleife' }
for i, car in ipairs(cars) do
  for j, track in ipairs(tracks) do
    local id = string.format('MX%02d', (i - 1) * #tracks + j)
    tests[id .. ' ' .. car .. ' ' .. track] = scenario(id, car, track)
  end
end

return tests
