-- Bibliothèque des scénarios. Toutes les interactions passent par tests/fakehost.lua.
local Fake = require('fakehost')
local U, Config = require('src/util'), require('src/config')
local Store, Exporter = require('src/store'), require('src/exporter')
local K = Config.K
local tests = {}
local fmt = string.format
local function boot(opts)
  opts = opts or {}
  if not opts.car then opts.car = require('fixtures/cars/' .. (opts.id or 'lamborghini_huracan_gt3_evo2')) end
  if not opts.track then opts.track = require('fixtures/tracks/' .. (opts.circuit or 'monza')) end
  local h = Fake.new(opts)
  h.sim.raceSessionType = opts.session or 1
  h.car.isInPit, h.car.isInPitlane, h.car.speedMs = true, true, 0
  if opts.geometrie then
    require('geohost').attach(h,PY.measure)
    h.geoBegin(663,646)
  end
  Fake.install(h)
  assert(loadfile(PY.appDir .. '/SetupLab.lua'))()
  local app = rawget(_G, 'SETUPLAB').app
  app.settings.optBudgetEvalsQ, app.settings.optBudgetEvalsC = 80, 20
  return h, app
end
local function frame(h, main, dt)
  dt = dt or 1/60
  h.sim.time = h.sim.time + dt * 1000
  script.SETUPLAB__UPDATE(dt)
  if main then script.SETUPLAB__MAIN(dt) end
end
local function wait(h, test, main, limit)
  for n = 1, limit or 30000 do
    frame(h, main)
    if test() then return n end
  end
  error('échéance du banc dépassée')
end
local function ready(opts)
  local h, a = boot(opts)
  wait(h, function() return a.discoveryState == 'done' and a.report ~= nil end)
  assert(a.perf.errors == 0)
  a.settings.compoundChoice = a.discovery.compoundIndex
  return h, a
end
local function v1()
  local h, a = ready()
  a.handleIntents({start = {kind='quali', mode='mine'}})
  local r = assert(a.refine)
  wait(h, function() return r.version >= 1 and r.phase == 'tours' end, true)
  for i = #r.history, 1, -1 do
    if r.history[i].version then return h, a, r, r.history[i] end
  end
  error('v1 absente')
end
local function juger(a, e, verdict)
  a.handleIntents({refineJudge={version=e.version, verdict=verdict}})
end
local function essayer(h, a, e)
  juger(a, e, 'essayer')
  assert(a.loadCheck, a.ui.message)
  wait(h, function() return not a.loadCheck and #a.fileOps == 0 end, true)
  assert(a.loadTest.ok, a.ui.message)
end
local function spinner(h, name)
  for _, sp in ipairs(h.spinners) do if sp.name == name then return sp end end
  error('cran absent : ' .. name)
end
local function bouger(sp)
  local step = sp.step or 1
  sp.value = sp.value + (sp.value + step <= sp.max and step or -step)
  return sp.value
end
local function dossier(h) return assert(Exporter.targetFolder(h)) end
local function reference(h, a, groupe, nom, texte, champs)
  texte = texte or assert(a.currentSetupText())
  local chemin = dossier(h) .. '/' .. nom
  h.written[chemin] = texte
  local donnees = champs or {}
  donnees.file, donnees.hash, donnees.version = nom, U.hashString(texte), 1
  local cle = a.storeKey('mem', a.discovery, groupe, 'sec')
  assert(Store.put(a.store, cle, donnees))
  a.memoryFiles = {}
  a.refreshMemory()
  return assert(a.memory[groupe .. '|sec']), chemin, cle
end
