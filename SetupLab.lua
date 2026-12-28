-- SetupLab — colle CSP : construit l'hôte injecté, enregistre les rappels du manifest,
-- applique les garde-fous globaux (§5, §16) et pilote les tâches de fond (D6).
-- Seul fichier à lire les globales CSP ; les modules reçoivent l'hôte en paramètre (D5).

local Util = require('src/util')
local Config = require('src/config')
local Caps = require('src/caps')
local Datasource = require('src/datasource')
local Ui = require('src/ui')
local Exporter = require('src/exporter')
local TrackModel = require('src/track_model')
local Baseline = require('src/baseline')
local CarModel = require('src/car_model')
local SetupSpace = require('src/setup_space')
local Sim = require('src/laptime_sim')
local Optimizer = require('src/optimizer')
local Recorder = require('src/recorder')
local Store = require('src/store')
local Calibration = require('src/calibration')
local L = require('src/i18n')
local Updater = require('src/updater')
local Identity = require('src/setup_identity')
local K = Config.K

-- Rechargement du script : l'instance précédente est libérée avant tout (§16.7).
local previous = rawget(_G, 'SETUPLAB')
if type(previous) == 'table' and type(previous.release) == 'function' then pcall(previous.release) end

local okFfi, ffi = pcall(require, 'ffi')
-- horloge officielle de CSP, seule fonction os.* utilisée (accord de Vincent du 29/10/2026, A2 amendé) ; absente
-- (CSP 0.2.11) ou os indisponible : nil
local okClock, preciseClock = pcall(function() return os.preciseClock end)
-- heure locale de Windows, en lecture seule, pour les noms des fichiers enregistrés : seconde exception à l'interdiction
-- d'os.* (accord de Vincent du 03/11/2026), car CSP 0.3.1 et plus bloque GetLocalTime par FFI ; absente : nil
local okDate, osDate = pcall(function() return os.date end)
-- réseau : seulement pour la mise à jour en jeu (demande de Vincent du 02/11/2026), depuis src/updater.lua
local okWeb, webLib = pcall(function() return web end)

local host = {
  ac = ac, physics = physics, io = io, ui = ui, requireSession = true,
  vec2 = vec2, vec3 = vec3, rgbm = rgbm,
  ffi = okFfi and ffi or nil,
  preciseClock = okClock and preciseClock or nil,
  osDate = okDate and type(osDate) == 'function' and osDate or nil,
  web = okWeb and type(webLib) == 'table' and webLib or nil,
  -- navigateur : seulement les liens de la section « WHK Racing » de l'onglet AIDE (Config.whkUrlAllowed), sur un clic
  openURL = (function()
    local okU, f = pcall(function() return os.openURL end)
    return okU and type(f) == 'function' and f or nil
  end)(),
}
-- Polices de la refonte Racing 26 (fonts/, licence OFL), livrées avec l'app : absentes, le thème garde Segoe UI
do
  local okD, scriptDir = pcall(function() return ac.getFolder(ac.FolderID.ScriptOrigin) end)
  local okE, present = pcall(function()
    return type(scriptDir) == 'string' and scriptDir ~= '' and io.fileExists(scriptDir .. '/fonts/barlow/Barlow-Regular.ttf')
  end)
  host.fontDir = okD and okE and present == true and 'fonts' or nil
end

local app = {
  Files = require('src/setup_files'), Loader = require('src/setup_loader'),
  Memory = require('src/track_memory'),
  Conditions = require('src/conditions'),
  Refine = require('src/refinement'), Selection = require('src/selection'),
  settings = Config.defaults(),
  log = Util.logNew(K.logCapacity, K.logMinInterval, K.logMaxChars),
  scheduler = Util.schedulerNew(K.unitDecay),
  clock = nil, clockReason = nil, clockSource = nil,
  utcOffset = nil, utcOffsetReason = nil, utcOffsetSource = nil, -- décalage heure locale - UTC (noms des fichiers)
  static = nil,
  context = nil, contextKey = nil, nextContextAt = 0,
  conditionsKey = nil, pendingSessionKey = nil, -- séance de la découverte ; nouvelle séance vue une fois
  inert = nil,
  updateSource = nil, otherSourceCalls = 0,
  discovery = nil, discoveryState = 'idle', discoveryError = nil,
  report = nil, reportTruncated = false,
  writeTest = nil,           -- dernier test d'écriture (copie du setup courant, D17)
  loadCheck = nil,           -- chargement demandé : vérification du setup en cours (signature en direct)
  loadTest = nil,            -- issue du dernier appel à ac.loadSetup : vérifié, écart, refus, non concluant
  loadVerified = nil,        -- dernier chargement vérifié (capacité setup_load)
  pendingComputes = {},      -- genres de calcul demandés pendant une découverte (lancés à sa fin)
  updater = Updater.new(),   -- mise à jour en jeu (1.5.3) : idle, checking, current, available, downloading…
  updaterSeen = nil,
  saved = {},                -- genre -> dernier setup enregistré : chemin, texte, signature, voiture (chargement)
  refine = nil,              -- mode affinage : genre, phase, tours comptés, versions enregistrées (historique)
  auto = false,              -- SetupLab actif (case à cocher, décision de Vincent du 21/10/2026) : affinage automatique du
                             -- genre de la séance ; pour ce lancement d'AC seulement (rien d'écrit avant le clic)
  names = { quali = '', race = '' }, -- nom choisi pour les fichiers de chaque genre (vide : « SetupLab »)
  backups = {},              -- copies « Avant chargement » écrites pendant ce lancement : nom, empreinte, valeurs
  fileOps = {},              -- rangement des fichiers en attente (voiture arrêtée) : Corbeille, meilleur tour dans le nom
  filesNote = nil,           -- dernier rangement fait (affiché sous le nom du setup)
  written = {},              -- nom de fichier -> empreinte du contenu écrit par SetupLab (chargeable, D8 amendé)
  writtenGen = 0,            -- compteur des changements de written (relecture des setups de qualification)
  -- lectures réussies de la voiture et du circuit, gardées pendant le lancement d'AC (décision de Vincent du 12/11/2026) :
  -- une découverte ne relit plus les fichiers ni la ligne IA (appels de CSP longs, à-coups en roulant)
  readCache = {},
  memory = {},               -- « séance|état » -> setup validé de ce circuit (figé ou non), fichier relu et vérifié
  memoryFiles = {},          -- chemin -> fichier de la mémoire relu (empreinte, texte, signature, instant de la relecture)
  loaded = {},               -- genre -> valeurs du dernier setup chargé par SetupLab (retouches du pilote)
  pins = { quali = {}, race = {} }, -- genre -> cran retouché à la main après un chargement -> { value, from }
  start = {},                -- genre -> point de départ de l'affinage choisi : { mode, signature?, file?, ready }
  refines = {},              -- genre -> dernier affinage de la séance (repris tel quel : versions et essais gardés)
  manualKind = nil,          -- genre lancé à la main depuis un onglet (SetupLab actif ne le remplace pas)
  identityMisses = 0,        -- relectures d'affilée sans voiture ni circuit identifiés
  proposalOrigins = {},      -- genre -> signature du setup d'origine du setup proposé (validation, §14.1)
  quali = nil,               -- calcul de qualification : état, progression, résultat (§10.6)
  race = nil,                -- calcul course : état, progression, résultat (§10.6, §8.7)
  recorder = Recorder.new(), -- tours enregistrés (§9.1)
  knownSetups = {},          -- signature des crans -> setup physique connu (découverte, setup proposé)
  knownOrder = {},           -- ordre d'arrivée des setups connus (éviction)
  reconnaissanceTries = 0,   -- reconnaissances tentées dans ce contexte
  proposals = {},            -- genre (quali, race) -> signature du dernier setup enregistré
  calibration = nil,         -- dernière calibration lancée : état, résultat (§9.2)
  calibrations = {},         -- calibration par composé (index CSP) et état de piste (calKey), facteurs (§9.2)
  wet = { state = 'sec' },   -- état de la piste (D16 amendé) : « sec » ou « pluie », avec hystérésis
  proposalBuckets = {},      -- genre -> état de piste du calcul du setup proposé (validation, §14.1)
  validations = {},          -- genre -> validation du setup proposé (§14.1) : gain prévu contre gain mesuré
  liveConditions = {},       -- conditions de piste courantes (contexte, 1 Hz)
  recordContext = {},
  reconnaissance = nil,      -- ligne reconstituée depuis un tour (sans ligne IA, A14)
  measureOnly = nil,         -- mode « mesure uniquement » (§9.4) : modèle estimé sur un tour
  perf = { lastMs = 0, avgMs = 0, maxMs = 0, guardSkips = 0, slowFrames = 0, slowSlices = 0, errors = 0, skipNext = false },
  now = 0,
  released = false,
  disposers = {},
  ui = Ui.new(),
}

local frameCost = 0

-- Persistance (§13) : réglages de l'app relus et validés au chargement (aucune confiance dans le stockage).
app.store = Store.open(host)
app.storeNotice = Store.notice
do
  local stored = Store.get(app.store, 'settings')
  if stored then
    for _, key in ipairs(Config.EDITABLE) do
      if stored[key] ~= nil then app.settings[key] = stored[key] end
    end
    app.settings = Config.validate(app.settings)
  end
  -- nouvelle installation : stockage ouvert, aucune donnée relue (premier placement de l'overlay, 17/12/2026)
  app.storeFresh = app.store.status == 'ouvert' and (app.store.loaded or 0) == 0
end

-- Horodatage (s) des entrées stockées : temps système du contexte.
local function stamp()
  return app.context and app.context.systemTime or nil
end

-- Clé d'une calibration (§9.2) : index CSP du composé sur piste sèche (clé d'avant la pluie), « index#pluie »
-- sur piste mouillée (D16 amendé le 21/10/2026, décision de Vincent : facteurs propres au mouillé, jamais
-- mélangés avec ceux du sec).
local function calKey(index, bucket)
  if bucket == 'pluie' then return tostring(index) .. '#pluie' end
  return index
end

-- Horodatage des noms de fichiers : heure locale de Windows (demande de Vincent du 21/10/2026 : l'heure
-- de l'enregistrement se lit dans la liste des setups d'AC) ; sans elle, heure universelle, dite dans le
-- nom. Deux enregistrements dans la même seconde : suffixe -2, -3… (Exporter.freeName).
local function fileStamp()
  local t = app.context and app.context.systemTime or 0
  local offset = app.utcOffset and app.utcOffset() or nil
  if offset then return Util.formatFileStamp(t + offset) end
  return Util.formatFileStamp(t) .. 'UTC'
end

-- Séance de la mémoire (décision de Vincent du 21/10/2026 : mémoire par circuit et par type de séance) :
-- « course » pour un setup course ; « qualif » pour un setup tour rapide en qualification ; « essai » sinon
-- (essai ou journée circuit, hotlap, time attack).
local function memoryGroup(kind)
  if kind == 'race' then return 'course' end
  if app.context and app.context.sessionType == K.sessionTypeQuali then return 'qualif' end
  return 'essai'
end

-- Genre affiné quand SetupLab est actif : course en séance de course, tour rapide sinon (décision de Vincent) ; un
-- affinage lancé à la main depuis un onglet garde son genre jusqu'à la séance suivante (relecture du 29/10/2026 : en
-- séance de course sans qualification validée, l'affinage du tour rapide était remplacé à l'image suivante).
local function sessionKind()
  return (app.context and app.context.sessionType == K.sessionTypeRace) and 'race' or 'quali'
end
local function autoKind()
  return app.manualKind or sessionKind()
end

-- Séance de course (demande de Vincent du 05/11/2026 : « quand on fait des courses, on arrive sur la partie et on est
-- directement positionné sur la grille… à la fin de la course on propose un setup adapté par rapport à cette course ») :
-- l'affinage de la course part du setup en place et analyse vos tours de course, trafic compris ; rien n'est chargé avant
-- l'arrivée ; le setup proposé l'est à l'arrivée, pour votre prochaine course.
local function raceSession()
  return app.context ~= nil and app.context.sessionType == K.sessionTypeRace
end

-- Arrivée passée : votre voiture a vu le drapeau ; la fin de la séance seulement si ce champ est illisible (la séance
-- peut finir avec la voiture de tête, avant votre propre arrivée).
local function raceOver()
  local okC, car = Util.call(Util.get(host.ac, 'getCar'), 0)
  local finished = nil
  if okC and car ~= nil then finished = Util.get(car, 'isRaceFinished') end
  if type(finished) == 'boolean' then return finished end
  local okS, sim = Util.call(Util.get(host.ac, 'getSim'))
  return okS and sim ~= nil and Util.get(sim, 'isSessionFinished') == true
end

-- Séance de course, arrivée pas encore passée (grille avant le départ comprise) : le setup proposé l'est à l'arrivée.
local function raceIn()
  return raceSession() and not raceOver()
end

-- Course lancée : séance de course, départ donné (séance commencée ; illisible : lancée, par prudence), arrivée pas encore
-- passée. Rien ne se charge alors dans la voiture, arrêt au stand compris. Avant le départ, tout reste comme avant
-- (partir de sa qualification, essayer la v1 de course au stand).
local function raceRunning()
  if not raceIn() then return false end
  local okS, sim = Util.call(Util.get(host.ac, 'getSim'))
  return not (okS and sim ~= nil and Util.get(sim, 'isSessionStarted') == false)
end
-- Grille avant le départ (constat de Vincent du 09/11/2026 : « il me dit qu'il faut que je sois dans les stands » en
-- reprenant sa course, ou en partant de sa qualif sur la grille d'un week-end) : séance de course, départ pas encore donné
-- (séance lue non commencée ; illisible : pas de grille, par prudence). AC y laisse modifier le setup : le chargement y est
-- permis comme au stand (D8 amendé), menu de setup ouvert et voiture arrêtée.
local function raceGrid()
  return raceIn() and not raceRunning()
end
app.raceSession, app.raceOver, app.raceIn, app.raceRunning = raceSession, raceOver, raceIn, raceRunning
app.raceGrid = raceGrid

-- État du stand pour le chargement, lu en une fois (la garde, l'affichage près de « Charger » et le journal d'un refus
-- disent la même chose) : au stand, voie des stands, grille avant le départ (place : l'un ou l'autre), vitesse (km/h),
-- voiture arrêtée, menu de setup ouvert, séance commencée.
local function pitState()
  local okC, car = Util.call(Util.get(host.ac, 'getCar'), 0)
  local okS, sim = Util.call(Util.get(host.ac, 'getSim'))
  local okE, editable = Util.call(Util.get(host.ac, 'isSetupAvailableToEdit'))
  local hasCar = okC and car ~= nil
  local speed = hasCar and Util.get(car, 'speedMs') or nil
  local s = { car = hasCar, inPit = hasCar and Util.get(car, 'isInPit') == true,
    pitlane = hasCar and Util.get(car, 'isInPitlane') == true, grid = hasCar and raceGrid(),
    kmh = Util.isFinite(speed) and math.abs(speed) * 3.6 or nil, menu = okE and editable == true,
    started = nil }
  if okS and sim ~= nil then s.started = Util.get(sim, 'isSessionStarted') end
  s.place = s.inPit or s.grid
  s.stopped = s.kmh ~= nil and s.kmh <= K.loadMaxSpeedKmh
  return s
end
-- Où se charge le setup, pour les messages : « sur la grille » avant le départ d'une course, sinon « au stand ».
local function loadPlace()
  return raceGrid() and 'sur la grille' or 'au stand'
end

-- Estimation de la distance pour la séance courante ou pour la course prévue du week-end.
local function sessionRaceLaps(d, planned)
  local s = planned or (d and d.session and d.session.session)
  if not d or not s or s.type ~= K.sessionTypeRace then return nil end
  local lap = d.simCurrent and d.simCurrent.time
  -- vos tours avec ce setup (audit du 14/11/2026) : le tour simulé non calibré est souvent plus lent que vous, donc trop
  -- peu de tours et trop peu de carburant ; le plus rapide des deux est pris
  local f = app.recorder and d.family and app.recorder.laps.family[Recorder.bestKey(d.family, app.wet and app.wet.state or 'sec')]
  -- Le chrono officiel peut aussi inclure un tour neutralisé ou une transition.
  local measured = app.Memory.best(f)
  if Util.isFinite(measured) and measured > 0 and (not Util.isFinite(lap) or measured < lap) then lap = measured end
  local best = f and f.best
  if Util.isFinite(best) and best > 0 and (not Util.isFinite(lap) or best < lap) then lap = best end
  return (Optimizer.sessionLaps(s, lap))
end
app.sessionRaceLaps = sessionRaceLaps

-- Nom de fichier choisi pour un genre (sans accent ni espace) ; '' si aucun.
local function customName(kind)
  return Util.fileNameFrom(app.names[kind], K.nameMaxChars)
end

-- Base des noms de fichiers (décision de Vincent du 22/10/2026 : « on a du mal à les différencier ») : nom
-- choisi, sinon « SetupLab », puis le genre (Qualif, Course ; pas répété si le nom choisi finit déjà par lui)
-- et « Pluie » sous la pluie.
-- Mots dans la langue choisie (Qualif / Quali, Course / Race, Pluie / Wet) ; le genre n'est pas ajouté si le nom
-- choisi finit déjà par lui, dans une langue ou l'autre.
local function fileWords()
  return Config.fileWordsFor(app.settings.language)
end
app.fileWords = fileWords

local function fileBase(kind, bucket)
  local custom = customName(kind)
  local words = fileWords()
  local base = custom ~= '' and custom or Config.fileDefaultName
  local low = base:lower()
  -- le nom finit déjà par le genre : en français, en anglais ou dans la langue choisie seulement (« Porsche_Carrera »
  -- n'est pas un setup de course pour un joueur en anglais, 23/12/2026)
  local has = false
  for _, w in ipairs({ Config.fileWords.fr, Config.fileWords.en, words }) do
    local genre = w[kind]:lower()
    has = has or low == genre or low:sub(-#genre - 1) == '_' .. genre
  end
  if not has then base = base .. '_' .. words[kind] end
  return base .. (bucket == 'pluie' and ('_' .. words.wet) or '')
end
app.fileBase = fileBase

-- Clés stockées de la voiture et du circuit (disposition comprise) de la découverte.
local function storeKey(kind, d, ...)
  -- pendant une découverte (app.discovery à nil) : la dernière terminée ; sans elle, un « Valider » ou un « Figer » cliqué
  -- pendant la découverte relancée après un chargement n'était pas gardé (relecture du 02/11/2026)
  d = d or app.lastDiscovery
  if not (d and d.car and d.trackFiles and type(d.trackFiles.fullId) == 'string') then return nil end
  -- identifiant complet « circuit/disposition » : la disposition est une partie de la clé (§13), « - » sans
  local track, layout = d.trackFiles.fullId:match('^([^/]+)/([^/]+)$')
  if track == nil then track, layout = d.trackFiles.fullId, '-' end
  return Store.entryKey(kind, d.car.id, track, layout, ...)
end
app.storeKey = storeKey

-- Chaque ligne gardée au journal est aussi recopiée dans le log de CSP (Documents\Assetto Corsa\logs\
-- custom_shaders_patch.log, lignes « [Lua: App: SetupLab] »), au même débit et sur une seule ligne : ce qui s'est
-- passé se relit après la séance, sans rapport J0 (accord de Vincent du 02/11/2026). Sans ac.log, rien ne change.
local function log(level, code, message)
  if Util.logAdd(app.log, app.now, level, code, message) then
    local e = app.log.lines[app.log.head]
    Util.call(Util.get(host.ac, 'log'), level .. ' ' .. tostring(code) .. ' : ' .. (e.text:gsub('%s*[\r\n]+%s*', ' | ')))
  end
end

-- Mémoire du circuit (décision de Vincent du 21/10/2026) : setup validé par voiture, circuit, disposition,
-- séance et état de piste ; figé (cadenas) ou non. Le fichier est désigné par son nom et l'empreinte de son
-- contenu (le dossier se déduit de la voiture et du circuit).
-- Champs d'une case de la mémoire gardés d'un lancement à l'autre (schéma « mem » de src/store.lua).
-- vhash : empreinte des seules valeurs des réglages (2.0.3) : un fichier réenregistré depuis le menu d'AC aux mêmes
-- réglages (en-tête [ABOUT], fichier .sp à côté) reste la même référence
local MEM_FIELDS = { 'file', 'hash', 'version', 'gain', 'time', 'locked', 'best', 'mean', 'laps', 'vhash', 'noname' }
local function memoryPut(m)
  if m.group ~= 'course' then app.qualiScan = nil end
  app.memory[m.group .. '|' .. m.bucket] = m
  local key = storeKey('mem', app.discovery, m.group, m.bucket)
  if key == nil then return false end
  if m.text and app.valuesHash then m.vhash = app.valuesHash(m.text) end
  local fields = {}
  for _, name in ipairs(MEM_FIELDS) do fields[name] = m[name] end
  fields.locked = m.locked == true
  return Store.put(app.store, key, fields, stamp())
end

-- Versions de qualification validées de ce circuit, gardées d'un lancement d'AC à l'autre (1.5.3) : la course peut partir
-- de l'une d'elles. Liste { key, file, hash, version, stamp }, la plus récente d'abord.
local function validatedEntries(d)
  local base = storeKey('ver', d or app.discovery, 'qualif')
  local list = {}
  if base == nil then return list end
  local prefix = base .. ':'
  for key, entry in pairs(app.store.entries or {}) do
    if key:sub(1, #prefix) == prefix and type(entry.file) == 'string' and entry.hash then
      list[#list + 1] = { key = key, file = entry.file, hash = entry.hash, wet = entry.wet,
        version = entry.version, stamp = entry.stamp or 0 }
    end
  end
  table.sort(list, function(x, y)
    if x.stamp ~= y.stamp then return x.stamp > y.stamp end
    return x.key < y.key
  end)
  return list
end

local function validatedPut(file, hash, version, bucket)
  local key = storeKey('ver', app.discovery, 'qualif', hash)
  if key == nil then return false end
  Store.put(app.store, key, { file = file, hash = hash, version = version, wet = bucket == 'pluie' }, stamp())
  app.qualiScan = nil
  local list = validatedEntries()
  for i = #list, K.validatedMax + 1, -1 do Store.remove(app.store, list[i].key) end
  return true
end

-- Exécute fn sous pcall et ajoute sa durée au coût de la frame courante.
local function measure(fn, ...)
  local started = app.clock and app.clock() or nil
  local ok, err = pcall(fn, ...)
  if started then frameCost = frameCost + (app.clock() - started) * 1000 end
  return ok, err
end

-- ---------------------------------------------------------------------------
-- Découverte J0 : lecture de toutes les sources puis évaluation des capacités
-- ---------------------------------------------------------------------------

-- Signature d'un setup : noms et valeurs des crans, dans l'ordre de CSP (overrides : valeurs
-- remplacées, pour le setup proposé), et composé de pneus (index CSP ; ce n'est pas un cran).
-- Les crans viennent toujours de Datasource.copySpinner (mêmes règles d'assainissement à la
-- découverte et en roulant) ; le carburant n'en fait pas partie (mesuré à part, il change entre deux
-- relais sans changer le setup).
local signatureOf = Identity.signature
Identity.reset()

-- Signature et famille d'un setup lu dans un fichier (crans du fichier) : composé du fichier (TYRES), sinon celui de la
-- découverte d.
local function fileSignatures(d, values)
  local tyres = Util.isFinite(values.TYRES) and values.TYRES or d.compoundIndex
  return signatureOf(d.setup.spinners, values, tyres), signatureOf(d.setup.spinners, values, tyres, K.familyIgnored)
end

-- Composé monté (index CSP), lu en direct ; nil si illisible.
local function liveCompound()
  local ok, car = Util.call(Util.get(host.ac, 'getCar'), 0)
  local index = ok and Util.get(car, 'compoundIndex') or nil
  if type(index) == 'cdata' then index = tonumber(index) end
  if Util.isFinite(index) and index >= 0 and index == math.floor(index) then return index end
  return nil
end

-- Au passage de la ligne, retourner les deux signatures. Pour l'affichage périodique, la famille suffit.
local function liveSignature(familyOnly)
  local d = app.discovery or app.lastDiscovery
  local spinners = Datasource.readSpinners(host, nil, d and d.car and d.car.ini['setup.ini'], d and d.car and d.car.ratios)
  if spinners == nil or #spinners == 0 then return nil end
  local compound = liveCompound()
  local family = signatureOf(spinners, nil, compound, K.familyIgnored)
  if familyOnly then return nil, family end
  return signatureOf(spinners, nil, compound), family
end

-- Setups connus de la calibration : bornés (K.recorderMaxKnownSetups) ; le setup de la découverte et
-- le setup proposé ne sont jamais évincés, ni de cette liste, ni des meilleurs tours de l'enregistreur.
local function protectedSignatures()
  local list = {}
  if app.discovery and app.discovery.signature then list[app.discovery.signature] = true end
  for _, signature in pairs(app.proposals) do list[signature] = true end
  for _, signature in pairs(app.proposalOrigins) do list[signature] = true end
  return list
end

local function rememberSetup(signature, entry)
  if app.knownSetups[signature] == nil then app.knownOrder[#app.knownOrder + 1] = signature end
  app.knownSetups[signature] = entry
  local protected = protectedSignatures()
  app.recorder.protected = protected
  while #app.knownOrder > K.recorderMaxKnownSetups do
    local evicted = false
    for i, old in ipairs(app.knownOrder) do
      if not protected[old] then
        table.remove(app.knownOrder, i)
        app.knownSetups[old] = nil
        evicted = true
        break
      end
    end
    if not evicted then break end
  end
end

local physicalSetup = Baseline.physicalSetup
app.physicalSetup = physicalSetup

local function discover(ctx)
  local d = { static = app.static, clockOk = app.clock ~= nil, clockReason = app.clockReason, clockSource = app.clockSource,
    writeTest = app.writeTest,
    loadTest = app.loadTest, loadVerified = app.loadVerified, pitStrategy = app.pitStrategy,
    -- menu d'arrêt rapide (lu et réglé après un chargement de course, D8 amendé le 02/11/2026)
    pitApi = Caps.pitApiPresent(host) }
  d.session = Datasource.readSession(host)
  ctx.tick()
  local cache = app.readCache
  local _, carId = Util.callHost(Util.get(host.ac, 'getCarID'), 0)
  if cache.car and type(carId) == 'string' and cache.carId == carId then
    d.car, d.fingerprint, d.carCached = cache.car, cache.fingerprint, true
  else
    d.car = Datasource.readCar(host, 0, ctx)
    d.fingerprint = Datasource.fingerprint(d.car, ctx.tick)
    -- seulement une lecture complète (fichiers de base lus) : une lecture en échec est refaite à la découverte suivante
    if type(carId) == 'string' and d.car.id == carId and d.car.ini['car.ini'] and d.car.ini['tyres.ini'] then
      cache.car, cache.carId, cache.fingerprint = d.car, carId, d.fingerprint
    end
  end
  ctx.tick()
  d.carState = Datasource.readCarState(host, 0)
  ctx.tick()
  d.telemetry = Datasource.telemetryCheck(host, 0)
  ctx.tick()
  d.setup = Datasource.readSetup(host, ctx, d.car.ini['setup.ini'], d.car.ratios)
  local compoundIndex = d.carState.ok and d.carState.values.compoundIndex or nil
  if not (Util.isFinite(compoundIndex) and compoundIndex >= 0 and compoundIndex == math.floor(compoundIndex)) then
    compoundIndex = nil
  end
  d.compoundIndex = compoundIndex
  d.signature = signatureOf(d.setup.spinners, nil, compoundIndex)
  d.family = signatureOf(d.setup.spinners, nil, compoundIndex, K.familyIgnored)
  -- Modèle de voiture (paramètres de base) et espace de setup vérifié contre l'état du jeu (§10.3).
  -- D7 : une voiture inattendue ne doit pas faire perdre la découverte ni le rapport J0.
  if d.car then
    local okCar, why = pcall(Baseline.car, d, ctx.tick)
    if not okCar then
      d.carBase, d.carBaseMissing, d.space, d.verifyRows, d.optimizable = nil, nil, nil, nil, nil
      d.carModelError = Util.truncate(tostring(why), K.textMax.error)
      log('ERROR', 'car_model', d.carModelError)
    end
    ctx.tick()
  end
  local _, fullId = Util.callHost(Util.get(host.ac, 'getTrackFullID'), '/')
  local trackKey = type(fullId) == 'string' and (fullId .. '|' .. tostring(app.settings.ds)) or nil
  if cache.track and trackKey and cache.trackKey == trackKey then
    d.trackFiles, d.track, d.trackCached = cache.trackFiles, cache.track, true
  else
    d.trackFiles = Datasource.readTrackFiles(host, ctx)
    d.track = Datasource.sampleTrack(host, app.settings.ds, ctx)
    -- sans ligne IA : ligne reconstituée depuis un tour enregistré (reconnaissance, A14)
    if not d.track.ok and app.reconnaissance and app.reconnaissance.ok then d.track = app.reconnaissance end
    Datasource.probeBank(host, d.track, ctx)
    -- ligne IA lue en entier : gardée (une ligne reconstituée d'un tour, ou une lecture en échec, ne l'est jamais)
    if d.track.ok and trackKey and d.track.source == 'ligne IA' then
      cache.trackFiles, cache.track, cache.trackKey = d.trackFiles, d.track, trackKey
    end
  end
  -- D7 : une erreur du modèle de circuit ne doit pas faire échouer toute la découverte.
  local okModel, model, why = pcall(TrackModel.build, d.track, d.trackFiles, app.settings.ds, ctx.tick, app.lastDiscovery)
  if okModel then
    d.trackModel, d.trackModelReason = model, why
  else
    d.trackModel, d.trackModelReason = nil, 'erreur du modèle de circuit : ' .. tostring(model)
  end
  d.raycast = Datasource.probeRaycast(host, 0)
  ctx.tick()
  d.drs, d.ers = Baseline.drsStatus(d), Baseline.ersStatus(d)
  d.store = { status = app.store.status, loaded = app.store.loaded, reason = app.store.reason }
  if d.trackModel and d.carBase and #d.carBaseMissing == 0 and d.space then
    d.conditions = Baseline.conditions(d, app.absActiveOf(d))
    local scratch = app.discoveryBuffers
    app.discoveryBuffers = nil
    local okSim, sim, buffers = pcall(Baseline.simulate, d, ctx, scratch)
    if okSim then app.discoveryBuffers = buffers end
    d.simCurrent = okSim and sim or { reason = 'erreur de simulation : ' .. tostring(sim) }
  end
  ctx.tick()
  d.caps = Caps.evaluate(app.static, d)
  ctx.tick()
  return d
end

-- Rapport J0 construit en tâche découpée (aucun travail long hors tranche).
local function scheduleReport(d)
  local date = app.context and app.context.systemTime and Util.formatDate(app.context.systemTime) or '—'
  local stats = app.scheduler.stats
  local info = {
    appVersion = Config.version, milestone = Config.milestone, date = date, updateSource = app.updateSource,
    perf = {
      slices = stats.slices, maxSliceMs = stats.maxSliceMs, maxUnitMs = stats.maxUnitMs,
      slowSlices = app.perf.slowSlices, avgMs = app.perf.avgMs, clock = app.clock ~= nil, clockSource = app.clockSource,
    },
    -- mode en ligne (test du 03/11/2026) : de quoi régler les seuils d'après le rapport
    online = {
      session = app.context and app.context.online == true, active = app.settings.onlineActive == true,
      sessionType = app.context and app.context.sessionType, cars = app.context and app.context.carsCount,
      trafficRejects = app.trafficRejects or 0,
    },
  }
  local entries = Util.logEntries(app.log)
  Util.schedulerAdd(app.scheduler, 'report', function(ctx)
    local text, truncated = Caps.buildReport(info, d, entries, ctx.tick)
    return { text = text, truncated = truncated }
  end, function(ok, result)
    if ok and app.discovery == d then
      app.report, app.reportTruncated = result.text, result.truncated
    elseif not ok and result ~= 'cancelled' then
      -- une erreur du rapport se reproduirait à l'identique : pas de nouvel essai à chaque seconde
      d.reportFailed = true
      log('ERROR', 'report', result)
    end
  end)
end


-- Raison de ne pas reprendre une entrée stockée par une autre version du modèle ou pour d'autres fichiers
-- de la voiture (D9), ou nil.
local function staleReason(entry, d)
  if entry.model ~= K.modelVersion then return 'modèle de l\'app changé depuis' end
  if entry.data == nil or entry.data ~= d.fingerprint then return 'fichiers de la voiture changés depuis' end
  return nil
end

local function restoreCalibration(d, cal, index, bucket)
  for _, key in ipairs(Calibration.KEYS) do
    if cal[key] == nil then return 'incomplète' end
    -- producteur : une calibration utilisable n'a aucun facteur en butée (D11 : rien d'autre n'est cru)
    local b = K.calibBounds[key]
    if cal[key] <= b[1] + 1e-9 or cal[key] >= b[2] - 1e-9 then return 'facteur en butée' end
  end
  local stale = app.Conditions.calibrationReason(cal, d)
  if stale then return stale end
  local factors, identified = {}, {}
  for _, key in ipairs(Calibration.KEYS) do factors[key], identified[key] = cal[key], cal['id_' .. key] == true end
  local key = calKey(index, bucket)
  app.calibrations[key] = { state = 'done', compoundIndex = index, bucket = bucket, runs = 0, result = { factors = factors,
    usable = true, stored = true, basis = cal, atBound = {}, identified = identified, runs = {},
    compoundIndex = index } }
  if bucket == app.wet.state then app.calibration = app.calibrations[key] end
  return nil
end

local function restoreRoughness(d, rough)
  local stale = staleReason(rough, d)
  if stale then return stale end
  if not (rough.G0 and rough.G0 > 0 and rough.front and rough.front > 0 and rough.rear and rough.rear > 0) then
    return 'incomplète'
  end
  if math.max(rough.front, rough.rear) / math.min(rough.front, rough.rear) > K.roughConsistency then
    return 'avant et arrière incohérents'
  end
  d.conditions.roughness = rough.G0
  app.roughness = { G0 = rough.G0, front = rough.front, rear = rough.rear, speed = rough.speed, consistent = true,
    stored = true }
  Baseline.applyRoughness(d, 'rugosité mesurée lors d\'une séance précédente')
  return nil
end

-- Fichier renommé (meilleur tour dans le nom) avant que CSP n'écrive le stockage (AC quitté juste après, relecture
-- du 22/10/2026) : retrouvé par son nom sans temps au tour et, si connue, l'empreinte de son contenu. Renvoie le
-- nouveau nom et le contenu, ou nil.
local function findRenamed(folder, name, hash)
  local list = Util.listOf(Util.call(Util.get(host.io, 'scanDir'), folder, '*.ini'))
  if not list then return nil end
  local root = Util.fileRoot(name)
  for i = 1, math.min(#list, K.scanMaxFiles) do
    local candidate = list[i]
    if Util.isSetupFile(candidate) and candidate ~= name and Util.fileRoot(candidate) == root then
      if hash == nil then return candidate, nil end
      local okL, text = Util.call(Util.get(host.io, 'load'), folder .. '/' .. candidate)
      if okL and type(text) == 'string' and Util.hashString(text) == hash then return candidate, text end
    end
  end
  return nil
end

-- Données d'une séance précédente (§13), validées et datées : calibration du composé monté (piste à
-- K.storeCalTempTol près), rugosité de la piste, derniers setups enregistrés.
function app.checkCalibrations(d, road)
  if not d then return end
  for key, c in pairs(app.calibrations) do
    local result = c.result or c.previous
    if result and result.usable and app.Conditions.calibrationReason(result.basis, d, road) then
      if c.state == 'running' then
        c.previous = nil
      else
        if app.calibration == c then app.calibration = nil end
        app.calibrations[key] = nil
      end
    end
  end
end

local function restoreStored(d)
  local now = stamp()
  local index = d.compoundIndex or -1
  local notes = {}
  app.checkCalibrations(d)
  local cal = Store.get(app.store, storeKey('cal', d, index), now)
  if cal and app.calibrations[index] == nil then
    local why = restoreCalibration(d, cal, index, 'sec')
    if why then notes[#notes + 1] = 'calibration d\'une séance précédente ignorée (' .. why .. ')' end
  end
  -- calibration sur piste mouillée : clé à part (D16 amendé), même règle de température de piste
  local wetCal = Store.get(app.store, storeKey('calwet', d, index), now)
  if wetCal and app.calibrations[calKey(index, 'pluie')] == nil then
    local why = restoreCalibration(d, wetCal, index, 'pluie')
    if why then notes[#notes + 1] = 'calibration pluie d\'une séance précédente ignorée (' .. why .. ')' end
  end
  local rough = Store.get(app.store, storeKey('rough', d), now)
  if rough and d.conditions and d.space and not d.conditions.roughness then
    local why = restoreRoughness(d, rough)
    if why then notes[#notes + 1] = 'rugosité d\'une séance précédente ignorée (' .. why .. ')' end
  end
  app.storeNote = #notes > 0 and (table.concat(notes, ' ; ') .. '.') or nil
  if app.storeNote then
    app.storeNote = app.storeNote:sub(1, 1):upper() .. app.storeNote:sub(2)
    log('INFO', 'store', app.storeNote)
  end
  -- Une saisie reste prioritaire pendant la séance, y compris si le stockage est indisponible.
  app.raceLapsKey = storeKey('rlaps', d)
  if not app.raceLapsTyped then
    local rlaps = Store.get(app.store, app.raceLapsKey, now)
    local planned = raceSession() and sessionRaceLaps(d) or nil
    app.raceLaps = planned or (rlaps and rlaps.laps)
  end
  app.lastSaved = {}
  local folder = Exporter.targetFolder(host)
  for _, kind in ipairs({ 'quali', 'race' }) do
    local last = Store.get(app.store, storeKey('last', d, kind), now)
    -- renommé depuis (meilleur tour dans le nom) : le nom affiché suit
    if last and last.file and folder then
      local okE, exists = Util.call(Util.get(host.io, 'fileExists'), folder .. '/' .. last.file)
      local renamed = okE and exists ~= true and findRenamed(folder, last.file, nil)
      if renamed then last.file = renamed end
    end
    app.lastSaved[kind] = last
  end
  if app.refreshMemory then app.refreshMemory(true) end
end

local function onDiscovered(ok, result, cpuMs)
  if ok then
    result.durationMs = cpuMs
    app.discovery, app.lastDiscovery = result, result
    app.discoveryState = 'done'
    -- courbes de pneu non lues (1.5.11) : dites une fois par découverte
    local ignored = {}
    for _, c in ipairs(result.carBase and result.carBase.compounds or {}) do
      for _, tyre in ipairs({ c.front, c.rear }) do
        for _, key in ipairs(tyre and tyre.ignoredCurves or {}) do ignored[key] = true end
      end
    end
    local names = {}
    for key in pairs(ignored) do names[#names + 1] = key end
    table.sort(names)
    if #names > 0 then
      log('WARN', 'tyre_curves', 'Courbes de pneu non lues par le modèle (' .. table.concat(names, ', ')
        .. ") : adhérence d'après DY_REF, LS_EXPY et DCAMBER, à confirmer par la calibration")
    end
    -- setup physique de la découverte, conservé pour la calibration (même voiture, même circuit)
    if result.space and result.carBase and #result.carBaseMissing == 0 then
      -- audit C02 : copie (deux signatures peuvent avoir partagé la même table avant la 2.0.7)
      local before = app.knownSetups[result.signature]
      local known = { label = before and before.label or 'setup de la découverte', predicted = before and before.predicted,
        factors = before and before.factors }
      known.setup = physicalSetup(result, nil)
      known.compoundIndex = result.compoundIndex
      known.predicted = known.predicted or (result.simCurrent and result.simCurrent.time)
      rememberSetup(result.signature, known)
    end
    app.recorder.protected = protectedSignatures()
    -- vos temps avec le setup de départ : jamais évincés (gain des versions, tours analysés)
    app.recorder.laps.protectedFamilies = result.family and { [result.family] = true } or {}
    if app.detectPins and (app.discoverySeq or 0) == (app.loadSeq or 0) then app.detectPins(result) end
    restoreStored(result)
    scheduleReport(result)
    local counts = Caps.countByStatus(result.caps)
    log('INFO', 'discovery', 'Découverte terminée : ' .. counts.available .. ' disponibles, ' .. counts.pending
      .. ' à confirmer, ' .. counts.unavailable .. ' indisponibles')
    for _, entry in ipairs(result.caps.list) do
      if entry.status == Caps.UNAVAILABLE then log('WARN', 'cap_' .. entry.id, entry.label .. ' : ' .. entry.detail) end
    end
  elseif result == 'cancelled' then
    app.discoveryState = 'idle'
  else
    app.discoveryState = 'failed'
    app.discoveryError = Util.truncate(tostring(result), K.textMax.error)
    log('ERROR', 'discovery', app.discoveryError)
  end
end

local function startDiscovery()
  Util.schedulerCancel(app.scheduler)
  app.discovery, app.report, app.discoveryError, app.quali, app.race = nil, nil, nil, nil, nil
  app.discoveryState = 'running'
  app.discoverySeq = app.loadSeq or 0
  -- Après confirmation, une relecture manuelle remplit aussi la demande automatique du chargement.
  if app.refine and not app.loadCheck then app.refine.needsDiscovery = false end
  app.conditionsKey = app.context and app.context.conditionsKey or nil
  app.pendingSessionKey = nil
  -- lectures de la découverte faites une fois ici, sur le fil principal, pour le rapport J0 (issue n° 2) ; jamais en
  -- ligne en pause ni en replay (la découverte ne démarre pas alors)
  if app.static and app.static.mainProbe == nil then
    local okP, probe = pcall(Caps.probeMain, host)
    app.static.mainProbe = okP and probe or {}
  end
  Util.schedulerAdd(app.scheduler, 'discovery', discover, onDiscovered)
end

-- ---------------------------------------------------------------------------
-- Boucle (§5)
-- ---------------------------------------------------------------------------

-- Conditions d'un calcul : copie des conditions de la découverte, températures et adhérence de la piste
-- relues au lancement (valeurs finies seulement). Chaque calcul garde sa propre copie : un calcul en
-- cours ne change jamais de conditions (reproductibilité, §10.5).

local function computeConditions(d)
  local c = Datasource.readContext(host)
  if not c.ok then c = app.context or {} end
  return app.Conditions.snapshot(d.conditions, c, app.wet.state, app.recorder.laps.last, app.now)
end

local function conditionsDrift(ref, current)
  return app.Conditions.drift(ref, current or app.context, app.wet.state, app.now)
end

function app.calcInputs(kind)
  local rules = app.companionUsing and app.Companion.rules(app.companion) or nil
  local drs = app.companionUsing and app.Companion.drsAllowed(app.companion) == false
  local d = app.discovery or app.lastDiscovery
  local inputs = app.Refine.inputs(kind, app.settings, app.raceLaps, rules, drs, app.contextKey)
  inputs.data = d and d.fingerprint
  return inputs
end

function app.expired(kind, rec, readLive)
  if not rec then return nil end
  if rec.expired then return rec.expired end
  local changed = rec.inputs and app.Refine.drift(rec.inputs, app.calcInputs(kind))
  if changed then return changed end
  if not rec.conditions then return nil end
  local c = readLive and Datasource.readContext(host) or app.context
  if readLive and not (c and c.ok and c.key == app.contextKey) then return 'Contexte de jeu indisponible.' end
  local drift = conditionsDrift(rec.conditions, c)
  if drift then return 'Conditions modifiées. Relancez le calcul.' end
  return nil
end

function app.invalidate(kind)
  local q, r, saved = app[kind], app.refines[kind], app.saved[kind]
  local reason = q and q.inputs and app.Refine.drift(q.inputs, app.calcInputs(kind))
  if reason then
    q.expired, q.stale = reason, reason
    if q.state == 'running' then Util.schedulerCancel(app.scheduler, kind) end
  end
  if saved and saved.inputs and app.Refine.drift(saved.inputs, app.calcInputs(kind)) then app.saved[kind] = nil end
  for _, e in ipairs(r and r.history or {}) do
    if e.version and (e.status == nil or e.status == 'essai') then
      local stale = app.expired(kind, e)
      if stale then
        e.expired, e.status, e.ready = stale, 'périmée', false
        e.snapshot, e.preview, e.originalView = nil, nil, nil
        if r.driven == e.version then r.driven = nil end
        r.waiting, r.due, r.nextAt = stale, true, nil
      end
    end
  end
end

-- Mode en ligne (demande de Vincent du 03/11/2026 : « exactement pareil que le mode hors ligne ») : seule décision de la
-- pause en ligne, prise à l'image (inertNow, chargement) comme à la relecture du contexte. Réglage « Actif en ligne »
-- coché (par défaut) : en ligne comme hors ligne, toutes les séances ; décoché : pause. Renvoie sa raison, ou nil.
local function onlinePause(online)
  if online and not app.settings.onlineActive then
    return 'Session en ligne : SetupLab est en pause (« Actif en ligne » décoché, onglet RÉGLAGES).'
  end
  return nil
end

-- Nouvelle séance signalée par le jeu, son horloge ou les chronos officiels. Dans ce dernier cas,
-- le premier tour vient déjà d'être enregistré. La boucle le recrédite après la remise à zéro.
function app.newSessionMeasurements(last)
  local rec = app.recorder
  Recorder.newSession(rec)
  app.Companion.newSession(app.companion)
  app.sessionGen = (app.sessionGen or 0) + 1
  app.raceLapsTyped = nil
  app.clearDistanceNotice()
  -- Un redémarrage peut garder le même numéro. Relire la distance même sans nouvelle découverte.
  if raceSession() and app.context.conditionsKey == app.conditionsKey and app.discovery then
    local live = Datasource.readContext(host)
    if live.ok and live.key == app.contextKey and live.conditionsKey == app.conditionsKey then
      local session = Datasource.readSession(host)
      local laps = session.ok and sessionRaceLaps(app.discovery, session.session)
      if laps then
        app.discovery.session = session
        if laps ~= app.raceLaps then
          app.raceLaps = laps
          app.invalidate('race')
        end
      end
    end
  end
  if app.loadCheck then app.loadCheck.interrupted = true end
  if app.pitStrategy then app.clearPit() end
  if not last then
    Recorder.abort(rec, 'nouvelle séance')
    rec.pending, rec.lastLapCount = nil, nil
    app.wet.pending, app.wet.pendingSince = nil, nil
  end
  rec.laps.last = last
  app.acBestSeen, app.retouchPending, app.fuelSamples = nil, nil, nil
  app.perf.window = nil
  for _, r in pairs(app.refines) do app.Memory.resetMinimum(r, app.wet.state) end
end

-- Horloge de la séance revenue en arrière (séance recommencée : sim.time repart du début) : les échéances et les instants
-- retenus sont décalés d'autant, rien ne reste bloqué jusqu'à ce que l'horloge rattrape l'ancienne valeur (relecture du
-- contexte, nouvelle tentative de l'affinage, arrivée, setup surveillé, fichiers de la mémoire).
local function clockRewound()
  local last = app.lastNow
  app.lastNow = app.now
  if last == nil or app.now >= last - K.contextPeriod then return end
  app.newSessionMeasurements()
  local back = last - app.now
  app.nextContextAt = math.min(app.nextContextAt - back, app.now)
  local r = app.refine
  if r and r.nextAt then r.nextAt = r.nextAt - back end
  if r and r.minClock then r.minClock = nil end
  if app.raceFinishAt then app.raceFinishAt = app.raceFinishAt - back end
  if app.setupWatch and app.setupWatch.since then app.setupWatch.since = app.setupWatch.since - back end
  for _, m in pairs(app.memoryFiles or {}) do
    if m.at then m.at = m.at - back end
  end
end

local function refreshContext()
  local c = Datasource.readContext(host)
  -- voiture ou circuit illisible sur une seule relecture : pas de mode inerte (un calcul en cours serait
  -- annulé pour rien) ; les drapeaux en ligne et replay, eux, comptent dès la première relecture
  if not c.ok and c.identityOnly then
    app.identityMisses = app.identityMisses + 1
    if app.identityMisses < K.contextMissesInert then return end
  else
    app.identityMisses = 0
  end
  app.context = c
  local inert = nil
  local onlineReason = c.ok and onlinePause(c.online) or nil
  if not c.ok then
    inert = 'Contexte illisible : ' .. tostring(c.reason)
  elseif onlineReason then
    inert = onlineReason
  elseif c.replay then
    inert = 'Replay : SetupLab est inactif.'
  end
  if inert ~= app.inert then
    app.inert = inert
    -- audit L03 : état neutre publié une fois en entrant en pause (replay, pause en ligne, contexte illisible)
    if inert and app.companion then app.Companion.publishIdle(app.companion, host) end
    if inert then
      for _, r in pairs(app.refines) do app.dropIntent(r) end
      -- replay, pause en ligne (décision de Vincent du 12/11/2026) : calculs gelés (l'ordonnanceur ne tourne plus), repris
      -- au retour ; contexte illisible : rien n'est sûr, tout est annulé
      if not c.ok then
        Util.schedulerCancel(app.scheduler)
        app.pendingComputes = {}
      end
      log('INFO', 'inert', inert)
    end
  end
  if inert then return end
  -- état de la piste (D16 amendé) : « pluie » dès K.wetEnter, « sec » sous K.wetExit seulement (hystérésis :
  -- une piste au seuil ne bascule pas d'un mode à l'autre à chaque relecture) ; hors de la clé de séance
  local level = math.max(c.rainWetness or 0, c.rainWater or 0, c.rainIntensity or 0)
  local wet = app.wet
  local want = nil
  if wet.state ~= 'pluie' and level >= K.wetEnter then
    want = 'pluie'
  elseif wet.state == 'pluie' and level <= K.wetExit then
    want = 'sec'
  end
  -- bascule seulement si l'état tient K.wetHoldSeconds de suite (première relecture : l'état de la piste tel quel)
  if want == nil then
    wet.pending, wet.pendingSince = nil, nil
  elseif wet.seen and K.wetHoldSeconds > 0 then
    -- horloge revenue en arrière (séance recommencée) : le compte repart
    if wet.pending ~= want or app.now < wet.pendingSince then wet.pending, wet.pendingSince = want, app.now end
    -- AdvancedIA en marche (1.5.12) et du même avis sur la piste : bascule sans attendre ; sinon, attente habituelle
    local confirmed = app.companionUsing == true and app.Companion.wet(app.companion) == (want == 'pluie')
    if app.now - wet.pendingSince < K.wetHoldSeconds and not confirmed then want = nil end
  end
  wet.seen = true
  if want == 'pluie' then
    wet.state, wet.pending = 'pluie', nil
    log('INFO', 'wet', 'Piste mouillée : setups pluie (humidité ' .. Util.fmt((c.rainWetness or 0) * 100, 0) .. ' %, eau '
      .. Util.fmt((c.rainWater or 0) * 100, 0) .. ' %)')
  elseif want == 'sec' then
    wet.state, wet.pending = 'sec', nil
    log('INFO', 'wet', 'Piste sèche : setups secs')
  end
  wet.wetness, wet.water, wet.intensity = c.rainWetness, c.rainWater, c.rainIntensity
  if c.key ~= app.contextKey and app.contextKey and wet.seen and want == nil and wet.pending then
    -- autre voiture ou autre circuit : l'état de la piste se relit tel quel
    wet.state = wet.pending
    wet.pending, wet.pendingSince = nil, nil
  end
  -- conditions de l'enregistreur après le changement d'identité (audit F09, ET05) : même état de piste que l'affichage
  app.liveConditions = { airTemp = c.airTemp, roadTemp = c.roadTemp, roadGrip = c.roadGrip, bucket = wet.state,
    wetness = c.rainWetness, water = c.rainWater }
  if c.key ~= app.contextKey then
    if app.contextKey then log('INFO', 'context', 'Voiture ou circuit changé : résultats périmés, nouvelle découverte') end
    app.contextKey = c.key
    app.Files.reset(app, host, c.key)
    app.raceLaps, app.raceLapsTyped, app.raceLapsKey = nil, nil, nil
    app.clearDistanceNotice()
    app.discoveryBuffers = nil
    app.recorder, app.knownSetups, app.proposals, app.calibration, app.reconnaissance = Recorder.new(), {}, {}, nil, nil
    app.measureOnly, app.knownOrder, app.reconnaissanceTries = nil, {}, 0
    app.calibrations, app.validations = {}, {}
    app.proposalOrigins, app.pendingComputes, app.saved, app.refine = {}, {}, {}, nil
    app.memory, app.memoryFiles = {}, {}
    app.loaded, app.pins, app.start, app.lastLoadKind = {}, { quali = {}, race = {} }, {}, nil
    app.refines, app.manualKind = {}, nil
    app.retouchPending, app.retouchSeen, app.retouchLogged, app.trialFamilies = nil, nil, nil, nil
    app.loadNote, app.proposalBuckets, app.lastLoadRequest, app.pitCompoundSet = nil, {}, nil, nil
    app.loadCheck, app.loadTest, app.loadVerified = nil, nil, nil
    app.pitStrategy, app.qualiScan, app.inCar, app.lastDiscovery = nil, nil, nil, nil
    app.acBestSeen, app.recSessionKey = nil, c.conditionsKey
    -- audit F09 (ET04) et F05 (ST05) : consommation mesurée sur l'ancien circuit et rangements prévus dans son dossier
    -- oubliés
    app.fuelSamples = nil
    startDiscovery()
  elseif app.discoveryState == 'idle' then
    startDiscovery()
  elseif app.discoveryState == 'done' and app.report == nil and not app.discovery.reportFailed
      and not Util.schedulerBusy(app.scheduler) then
    scheduleReport(app.discovery)
  end
  -- nouvelle séance (type, numéro) : nouvelle découverte, une fois la séance confirmée par deux
  -- relectures du contexte (aucune relance en boucle sur une valeur qui oscille) ; séance illisible :
  -- rien (la dernière lue reste la référence)
  -- vos meilleurs tours de la séance (relecture du 09/11/2026) : suivis à part de la découverte, qui peut prendre la clé de
  -- la nouvelle séance avant sa confirmation
  if c.conditionsKey and c.conditionsKey ~= app.recSessionKey then
    if app.recSessionKey then app.newSessionMeasurements() end
    app.recSessionKey = c.conditionsKey
  end
  if app.conditionsKey == nil then app.conditionsKey = c.conditionsKey end
  if app.discoveryState ~= 'running' and c.conditionsKey and c.conditionsKey ~= app.conditionsKey then
    if app.pendingSessionKey == c.conditionsKey then
      local lost = {}
      for _, kind in ipairs({ 'quali', 'race' }) do
        local q = app[kind]
        if q and (q.state == 'running' or q.state == 'done') then
          lost[#lost + 1] = (q.state == 'running' and 'calcul ' or 'résultat ') .. (kind == 'race' and 'course' or 'tour rapide')
        end
      end
      -- week-end (demande de Vincent du 30/11/2026 : « il faut toujours que la V2 soit chargée… et qu'on continue ») : le
      -- setup dans la voiture ne change pas avec la séance. Hors séance de course (essai -> qualification), le point de
      -- départ et l'affinage du tour rapide (versions, essai en cours, tours comptés) continuent dans la nouvelle séance ;
      -- sans cela, un nouveau départ créait un nouvel affinage et envoyait la version à l'essai à la Corbeille. La course
      -- garde son affinage par séance (raceStarted).
      local rq = app.refines and app.refines.quali
      local carried = sessionKind() == 'quali' and rq ~= nil and rq.sessionKey == app.conditionsKey
      if carried then
        rq.sessionKey = c.conditionsKey
        -- version encore ouverte (proposée ou à l'essai) : validée dans cette séance, elle en devient la référence
        for _, e in ipairs(rq.history or {}) do
          if e.version and (e.status == nil or e.status == 'essai') then e.group = memoryGroup('quali') end
        end
      end
      local cleared = #lost > 0 and (' (effacés : ' .. table.concat(lost, ', ')
        .. ' ; les setups enregistrés restent chargeables)') or ''
      if carried then
        app.ui.message = 'Nouvelle séance : SetupLab continue avec le setup dans la voiture, point de départ et affinage du '
          .. 'tour rapide gardés' .. cleared .. '.'
      else
        app.ui.message = 'Nouvelle séance : nouvelle découverte' .. cleared .. '.'
      end
      log('INFO', 'session', app.ui.message)
      -- séance de course : nouveau point de départ (la course part du setup en place) ; un affinage lancé à la main d'un
      -- onglet reprend le genre de la séance
      if sessionKind() == 'race' then app.start = {} end
      app.manualKind = nil
      startDiscovery()
    else
      app.pendingSessionKey = c.conditionsKey
    end
  else
    app.pendingSessionKey = nil
  end
  -- séance de course (05/11/2026) : avant le départ, course lancée, arrivée ; chaque passage au journal (champs de CSP
  -- isSessionStarted et isRaceFinished, à confirmer en jeu)
  local raceState = raceSession() and (raceOver() and 'arrivée' or (raceRunning() and 'course lancée' or 'avant le départ'))
    or nil
  if raceState ~= app.raceState then
    -- course recommencée après l'arrivée : la prochaine arrivée sera annoncée de nouveau
    if app.raceState == 'arrivée' then
      for _, r in pairs(app.refines or {}) do
        for _, e in ipairs(r.history or {}) do e.finishNoticed = nil end
      end
    end
    app.raceState = raceState
    app.raceFinishAt = raceState == 'arrivée' and app.now or nil
    if raceState then log('INFO', 'race', 'Séance de course : ' .. raceState) end
  end
  -- Signaler les variations pendant la recherche et revérifier la validité au moment de publier.
  app.checkCalibrations(app.discovery, c.roadTemp)
  for _, kind in ipairs({ 'quali', 'race' }) do
    app.invalidate(kind)
    local q = app[kind]
    if q and q.conditions and not q.expired then
      local drift = conditionsDrift(q.conditions)
      if q.state == 'running' and drift then q.conditionsChanged = q.conditionsChanged or drift end
      q.stale, q.invalidConditions = nil, drift
      if q.state == 'done' and drift then
        q.stale = 'Calculé dans d\'autres conditions (' .. drift .. ') : recalculer pour les conditions actuelles.'
      elseif q.state == 'done' and q.conditionsChanged then
        q.stale = 'Conditions changées pendant le calcul (' .. q.conditionsChanged .. '), revenues depuis : résultat '
          .. 'valable pour les conditions actuelles.'
      end
    end
  end
end

-- ---------------------------------------------------------------------------
-- Mesure et calibration (J5, §9)
-- ---------------------------------------------------------------------------

-- Lance la calibration sur le meilleur tour valide de chaque setup connu (§9.2, §14.1).
-- Calibration d'un composé (index CSP ; par défaut le composé monté à la découverte) : facteurs par
-- composé (§9.2), sur le meilleur tour de chaque setup connu monté avec ce composé.
-- bucket : état de la piste des tours (« sec » ou « pluie », l'état actuel par défaut) : jamais de tour
-- sec dans une calibration pluie, ni l'inverse (D16 amendé).
local function startCalibration(compoundIndex, bucket)
  local d = app.discovery
  if not (d and d.trackModel and d.carBase and d.carBaseMissing and #d.carBaseMissing == 0) then return false end
  if compoundIndex == nil then compoundIndex = d.compoundIndex end
  -- composé illisible : clé −1 (jamais d'index nil dans les tables)
  if compoundIndex == nil then compoundIndex = -1 end
  bucket = bucket or app.wet.state
  local key = calKey(compoundIndex, bucket)
  local signatures = {}
  for signature in pairs(app.knownSetups) do signatures[#signatures + 1] = signature end
  table.sort(signatures)
  -- ici, seulement le choix des tours (léger) ; profils mesurés et tampons sont préparés dans la
  -- tâche découpée (tri des échantillons, tampons de simulation : plusieurs ms sur la Nordschleife)
  local chosen = {}
  for _, signature in ipairs(signatures) do
    local known = app.knownSetups[signature]
    local lap = Recorder.best(app.recorder, signature, bucket)
    -- ABS changé pendant le tour (audit R06) : pas un tour de calibration
    local basis = lap and { roadTemp = lap.conditions and lap.conditions.roadTemp, data = lap.data or d.fingerprint,
      model = lap.model or K.modelVersion }
    if app.Memory.comparable(lap) and known.setup and (known.compoundIndex or -1) == compoundIndex
        and not app.Conditions.calibrationReason(basis, d, app.context and app.context.roadTemp) then
      chosen[#chosen + 1] = { lap = lap, known = known, signature = signature }
    end
  end
  if #chosen == 0 then return false end
  Util.schedulerCancel(app.scheduler, 'calibration')
  local prior = app.calibrations[key]
  local c = { state = 'running', runs = #chosen, previous = prior and (prior.result or prior.previous),
    compoundIndex = compoundIndex, bucket = bucket }
  app.calibrations[key] = c
  app.calibration = c
  local track, base = d.trackModel, d.carBase
  local absNow = app.absActiveOf(d)
  Util.schedulerAdd(app.scheduler, 'calibration', function(ctx)
    local runs = {}
    for _, pair in ipairs(chosen) do
      local measured = Calibration.measured(track, pair.lap, ctx.tick)
      if measured then
        local conditions, fuel = Calibration.lapConditions(pair.lap)
        conditions.surfaceGrip = track.surfaceGrip
        conditions.roughness = d.conditions and d.conditions.roughness
        -- chaque tour avec son propre ABS (audit R06 du 21/12/2026) ; tour sans relevé : l'ABS du moment (1.5.11)
        conditions.absActive = absNow
        if pair.lap.absActive ~= nil then conditions.absActive = pair.lap.absActive end
        -- tour roulé avec l'ERS : simulé avec son déploiement relevé (sinon la puissance l'absorberait)
        if d.ers and d.ers.enabled and measured.ers then conditions.ersSpec = base.ers end
        local setup = {}
        for key, value in pairs(pair.known.setup) do setup[key] = value end
        if fuel then setup.fuel = fuel end
        runs[#runs + 1] = Calibration.newRun({ track = track, base = base, setup = setup, conditions = conditions,
          measured = measured, label = pair.known.label, signature = pair.signature })
        ctx.tick()
      end
    end
    if #runs == 0 then return nil end
    return Calibration.run(runs, ctx)
  end, function(ok, result)
    if app.calibrations[key] ~= c then return end
    if ok and result == nil then
      c.state, c.error = 'failed', 'aucun tour exploitable'
    elseif ok then
      result.compoundIndex = c.compoundIndex
      c.state, c.result, c.runs = 'done', result, #result.runs
      if result.usable then
        -- conditions des tours calibrés (moyenne), pas celles de la découverte : la piste a pu évoluer
        local function lapMean(key)
          local sum, count = 0, 0
          for _, pair in ipairs(chosen) do
            local value = pair.lap.conditions and pair.lap.conditions[key]
            if Util.isFinite(value) then sum, count = sum + value, count + 1 end
          end
          if count > 0 then return sum / count end
          return d.conditions and d.conditions[key]
        end
        local fields = { airTemp = lapMean('airTemp'), roadTemp = lapMean('roadTemp'),
          laps = #result.runs, data = d.fingerprint, model = K.modelVersion }
        result.basis = fields
        if app.Conditions.calibrationReason(fields, d, app.context and app.context.roadTemp) then
          result.usable, result.reason = false, 'conditions de calibration modifiées'
          return
        end
        for _, factor in ipairs(Calibration.KEYS) do
          fields[factor], fields['id_' .. factor] = result.factors[factor], result.identified[factor] == true
        end
        Store.put(app.store, storeKey(bucket == 'pluie' and 'calwet' or 'cal', d, compoundIndex), fields, stamp())
      end
      log('INFO', 'calibration', 'Calibration ' .. bucket .. ' sur ' .. c.runs .. ' tour(s) : ' .. (result.usable and 'utilisable' or
        ('non utilisée (' .. tostring(result.reason) .. ')')))
    elseif result == 'cancelled' then
      c.state = 'cancelled'
    else
      c.state, c.error = 'failed', Util.truncate(tostring(result), K.textMax.error)
      log('ERROR', 'calibration', c.error)
    end
  end)
  return true
end

-- Facteurs utilisables par composé (index CSP -> facteurs) sur un état de piste (l'actuel par défaut) :
-- seulement les calibrations qui tiennent les seuils (§14.3) ; l'optimiseur applique ceux du composé qu'il
-- retient (§9.2).
local function usableFactors(bucket, road)
  bucket = bucket or app.wet.state
  if not app.discovery then return {} end
  app.checkCalibrations(app.discovery, road or (app.context and app.context.roadTemp))
  local map = {}
  for _, c in pairs(app.calibrations) do
    local r = c.result or c.previous
    if r and r.usable and (c.bucket or 'sec') == bucket and c.compoundIndex ~= nil then map[c.compoundIndex] = r.factors end
  end
  return map
end
app.usableFactors = usableFactors

-- Rugosité de la piste (H17) mesurée sur un tour valide du setup de la découverte : ressorts, pilonnage,
-- amortisseurs, butées et course avant butée deviennent optimisables (recherche réduite) si l'avant et
-- l'arrière donnent des rugosités cohérentes.
local function measureRoughness(d, lap)
  if not (d.carBase and d.space and d.conditions and lap.loadSigma) then return end
  local setup = physicalSetup(d, nil)
  -- tâche découpée : une configuration complète ne tient pas dans la frame du passage de ligne
  Util.schedulerAdd(app.scheduler, 'roughness', function(ctx)
    return CarModel.roughness(d.carBase, setup, lap, d.conditions, ctx.tick)
  end, function(ok, r)
    if not ok or r == nil or app.discovery ~= d then return end
    app.roughness = r
    if not r.consistent then
      log('WARN', 'roughness', 'Rugosité incohérente entre l\'avant et l\'arrière : suspension conservée')
      return
    end
    d.conditions.roughness = r.G0
    Baseline.applyRoughness(d, 'rugosité mesurée sur un tour')
    Store.put(app.store, storeKey('rough', d), { G0 = r.G0, front = r.front, rear = r.rear, speed = r.speed,
      data = d.fingerprint, model = K.modelVersion }, stamp())
    log('INFO', 'roughness', 'Rugosité de la piste mesurée : suspension optimisable')
  end)
end

-- Validation du setup proposé (§14.1) : gain prévu par le modèle qui a servi à la décision (facteurs
-- utilisés par le calcul), dans les conditions mesurées de chacun des deux tours (carburant, pneus,
-- piste), contre le gain mesuré (temps officiels). Indépendante de la calibration, qui est par composé.
-- Validation en jeu (§14.1) du setup proposé de ce genre (quali, race) : gain prévu contre gain mesuré ;
-- verdict conforme à K.validateTolAbs / K.validateTolRel près, sinon écart (recalibrer).
local function startValidation(kind)
  local d = app.discovery
  local signature = app.proposals[kind]
  -- setup d'origine : celui à partir duquel le setup proposé a été calculé, même après un chargement et
  -- une nouvelle découverte sur le setup proposé
  local originSignature = app.proposalOrigins[kind]
  local proposed = signature and app.knownSetups[signature]
  local origin = originSignature and app.knownSetups[originSignature]
  -- tours du même état de piste que le calcul du setup proposé (jamais un tour sec contre un tour mouillé)
  local bucket = app.proposalBuckets[kind] or 'sec'
  local lapO = originSignature and Recorder.best(app.recorder, originSignature, bucket)
  local lapP = signature and Recorder.best(app.recorder, signature, bucket)
  if not (proposed and origin and app.Memory.comparable(lapO) and app.Memory.comparable(lapP)
      and d and d.trackModel and d.carBase and originSignature ~= signature) then
    return false
  end
  local v = { state = 'running', kind = kind }
  app.validations[kind] = v
  Util.schedulerCancel(app.scheduler, 'validation_' .. kind)
  local track, base = d.trackModel, d.carBase
  local absNow = app.absActiveOf(d)
  Util.schedulerAdd(app.scheduler, 'validation_' .. kind, function(ctx)
    local function predict(known, lap)
      local conditions, fuel = Calibration.lapConditions(lap)
      conditions.surfaceGrip = track.surfaceGrip
      conditions.roughness = d.conditions and d.conditions.roughness
      conditions.factors = proposed.factors
      conditions.absActive = absNow
      if lap.absActive ~= nil then conditions.absActive = lap.absActive end
      local setup = {}
      for key, value in pairs(known.setup) do setup[key] = value end
      if fuel then setup.fuel = fuel end
      local measured = (d.ers and d.ers.enabled and lap.ersUsed) and Calibration.measured(track, lap, ctx.tick) or nil
      if measured and measured.ers then conditions.ersSpec = base.ers end
      local eff = CarModel.configure(base, setup, conditions, ctx.tick)
      if eff == nil then return nil end
      return Sim.run(track, eff, nil, { tick = ctx.tick, ersMask = measured and measured.ers }).time, setup.fuel
    end
    local tO, fuelO = predict(origin, lapO)
    local tP, fuelP = predict(proposed, lapP)
    if tO == nil or tP == nil then return nil end
    return { predicted = tO - tP, measured = lapO.time - lapP.time, fuelO = fuelO, fuelP = fuelP,
      calibrated = proposed.factors ~= nil, compoundChanged = origin.compoundIndex ~= proposed.compoundIndex }
  end, function(ok, result)
    if app.validations[kind] ~= v then return end
    if ok and result then
      for key, value in pairs(result) do v[key] = value end
      v.state = 'done'
      v.conforming, v.tolerance = Calibration.verdict(v.predicted, v.measured)
      log('INFO', 'validation', 'Validation ' .. kind .. ' · ' .. Ui.validationText(v))
    elseif result == 'cancelled' then
      v.state = 'cancelled'
    else
      v.state, v.error = 'failed', ok and 'setup non simulable' or Util.truncate(tostring(result), K.textMax.error)
    end
  end)
  return true
end

-- Mode « mesure uniquement » (§9.4) : voiture dont les données sont illisibles. Modèle estimé sur le
-- tour (puissance, traînée, adhérence, appui, boîte), simulé pour comparaison. Sans les fichiers de
-- la voiture, aucun réglage n'est convertible en grandeur physique : pas d'optimisation (A18).
local function startMeasureOnly(lap)
  local d = app.discovery
  local c = lap.conditions or {}
  -- sur le meilleur tour seulement (§9.3 bis) : un tour plus lent sous-estimerait l'adhérence
  local current = app.measureOnly
  if current and current.lapTime and current.state ~= 'failed' and current.lapTime <= lap.time then return end
  local m = { state = 'running', lapTime = lap.time }
  app.measureOnly = m
  Util.schedulerCancel(app.scheduler, 'measure')
  Util.schedulerAdd(app.scheduler, 'measure', function(ctx)
    local e, why = Calibration.estimate(lap, { mass = lap.mass, airTemp = c.airTemp, track = d.trackModel }, ctx.tick)
    if e == nil then return { reason = why } end
    local base = Calibration.measuredBase(e, { cgHeight = lap.cgHeight })
    local eff = CarModel.configure(base, CarModel.defaultSetup(base), { airTemp = c.airTemp, roadGrip = c.roadGrip,
      surfaceGrip = d.trackModel.surfaceGrip }, ctx.tick)
    if eff == nil then return { estimate = e, reason = 'modèle estimé inutilisable' } end
    local result = Sim.run(d.trackModel, eff, nil, { tick = ctx.tick })
    return { estimate = e, simTime = result.time }
  end, function(ok, result)
    if app.measureOnly ~= m then return end
    if ok then
      m.state, m.estimate, m.simTime, m.reason = 'done', result.estimate, result.simTime, result.reason
      log('INFO', 'measure_only', 'Mode mesure uniquement : ' .. (result.reason or ('tour simulé ' .. Util.fmt(result.simTime, 3)
        .. ' s contre ' .. Util.fmt(lap.time, 3) .. ' s mesuré')))
    elseif result == 'cancelled' then
      m.state, m.reason = 'failed', 'estimation interrompue : elle reprendra au prochain tour valide'
    else
      m.state, m.reason = 'failed', Util.truncate(tostring(result), K.textMax.error)
      log('ERROR', 'measure_only', m.reason)
    end
  end)
end

-- Contrôle croisé avec le chrono d'AC (demande de Vincent du 09/11/2026 : « la télémétrie doit être parfaite ») : à chaque
-- nouveau meilleur tour d'AC de la séance, une ligne du journal ; un avertissement si ce tour n'entre pas dans les temps
-- d'AC de SetupLab (et pourquoi).
-- Tour qui vient de finir, déjà compté par l'enregistreur : il appartient à la séance recommencée.
-- acCounted : AC a compté un meilleur tour dans la séance recommencée (chrono d'AC à zéro : aucun, pas d'acBest).
local function recreditLap(lap, acCounted)
  local f = lap.family and app.recorder.laps.family[Recorder.bestKey(lap.family, lap.bucket)]
  if f == nil then return end
  app.Memory.credit(f, lap, acCounted, Recorder.raceLap(lap))
end

local function acBestCheck(lap)
  local okC, car = Util.call(Util.get(host.ac, 'getCar'), 0)
  local ms = okC and car ~= nil and tonumber(Util.get(car, 'bestLapTimeMs')) or nil
  if not (Util.isFinite(ms) and ms > 0) then
    -- chrono d'AC remis à zéro (séance recommencée, même clé de séance) : vos meilleurs tours aussi
    if app.acBestSeen and Util.isFinite(ms) then
      app.newSessionMeasurements(lap)
      recreditLap(lap, false)
    end
    return
  end
  local best = ms / 1000
  if app.acBestSeen and math.abs(best - app.acBestSeen) < K.lapTimeEps then return end
  -- chrono d'AC plus lent qu'avant : séance recommencée (même clé de séance) ; vos meilleurs tours repartent de zéro
  if app.acBestSeen and best > app.acBestSeen then
    app.newSessionMeasurements(lap)
    recreditLap(lap, true)
  end
  app.acBestSeen = best
  local same = Util.isFinite(lap.time) and math.abs(lap.time - best) < K.lapTimeEps
  local known = nil
  for _, f in pairs(app.recorder.laps.family) do
    if Util.isFinite(f.acBest) and (known == nil or f.acBest < known) then known = f.acBest end
  end
  if same and not lap.acValid then
    log('WARN', 'lap_time', 'Meilleur tour d\'AC ' .. Util.fmt(best, 3) .. ' s non compté dans vos temps ('
      .. tostring(lap.reason or (lap.acInvalid and 'tour invalidé par AC') or '?') .. ')')
  elseif not same and (known == nil or best < known - K.lapTimeEps) then
    log('WARN', 'lap_time', 'Meilleur tour d\'AC ' .. Util.fmt(best, 3) .. ' s : tour non enregistré par SetupLab')
  else
    log('INFO', 'lap_time', 'Meilleur tour d\'AC de la séance : ' .. Util.fmt(best, 3) .. ' s')
  end
end

-- Plus petit de deux temps finis (ou nil).
local function minTime(a, b)
  if not Util.isFinite(a) then return Util.isFinite(b) and b or nil end
  if not Util.isFinite(b) then return a end
  return math.min(a, b)
end

-- Vos temps réels dans la mémoire du circuit (09/11/2026 : elle montrait le tour simulé) : meilleur tour d'AC avec le setup
-- d'une case (tour rapide), moyenne des tours analysés (course) ; même famille de setup et même état de piste.
local function memoryLap(lap)
  if lap.family == nil then return end
  for _, m in pairs(app.memory) do
    if m.family == lap.family and m.bucket == lap.bucket and m.problem == nil then
      if m.group == 'course' then
        if Recorder.raceLap(lap) then
          local n = m.laps or 0
          m.mean, m.laps = ((m.mean or 0) * n + lap.time) / (n + 1), n + 1
          memoryPut(m)
        end
      elseif app.Memory.comparable(lap) and lap.acValid and (m.best == nil or lap.time < m.best - K.lapTimeEps) then
        m.best = lap.time
        memoryPut(m)
      end
    end
  end
end
app.memoryLap = memoryLap

-- Consommation de course (constat de Vincent du 14/11/2026 : pas assez d'essence ; base commune des apps) : litres
-- des derniers tours de rythme de course de ce lancement (voiture et circuit fixes), sans plein au stand.
function app.fuelSample(lap)
  if not Recorder.raceLap(lap) then return end
  local a, b = lap.fuelStart, lap.fuelEnd
  if not (Util.isFinite(a) and Util.isFinite(b) and a > b) then return end
  -- par état de piste (audit du 14/11/2026 : des tours sous la pluie consomment moins)
  local all = app.fuelSamples or {}
  app.fuelSamples = all
  local bucket = lap.bucket or 'sec'
  local list = all[bucket] or {}
  all[bucket] = list
  list[#list + 1] = a - b
  while #list > K.raceFuelSamples do table.remove(list, 1) end
end

-- Moyenne des derniers tours de rythme de course (L/tour) sur cet état de piste, ou nil.
function app.fuelSampleMean(bucket)
  local list = app.fuelSamples and app.fuelSamples[bucket or 'sec']
  if list == nil or #list == 0 then return nil end
  local sum = 0
  for i = 1, #list do sum = sum + list[i] end
  return sum / #list
end

local function onLap(lap)
  local raceOnly = lap.valid and (lap.traffic or lap.incident) and ('valide pour la course seulement ('
    .. tostring(lap.incident or 'trafic') .. ')') or nil
  log('INFO', 'lap', 'Tour enregistré : ' .. Util.fmt(lap.time, 3) .. ' s, ' .. (raceOnly or lap.valid and 'valide' or
    ('rejeté (' .. tostring(lap.reason) .. ')' .. (lap.acValid and ' ; compté dans vos temps d\'AC' or ''))))
  if lap.biasAuto then
    log('INFO', 'lap', 'Répartition de freinage réglée par la voiture elle-même (elle va et vient dans le tour) : '
      .. 'ses variations ne rejettent plus les tours de cette voiture.')
  end
  lap.observedAt = app.now
  lap.data, lap.model = app.discovery and app.discovery.fingerprint, K.modelVersion
  acBestCheck(lap)
  memoryLap(lap)
  if app.retouchCheck then app.retouchCheck(lap) end
  app.fuelSample(lap)
  -- Les chronos comparables seulement peuvent déplacer ou promouvoir une référence.
  if app.queueBestRename then app.queueBestRename(lap) end
  if not lap.valid or not Recorder.raceLap(lap) then
    -- tours rejetés pour trafic comptés (rapport J0, réglage des seuils)
    if lap.reason == Recorder.TRAFFIC_REASON then app.trafficRejects = (app.trafficRejects or 0) + 1 end
    -- affinage en attente de son minimum : le tour rejeté est dit à l'écran, avec sa raison (constat du 29/10/2026)
    local r = app.refine
    if r and r.active and r.phase == 'tours' and app.refineMinReached and not app.refineMinReached(r) then
      L.set(app.settings.language)
      Util.call(Util.get(host.ac, 'setMessage'), L.t('SetupLab : tour non compté'),
        L.t(tostring(lap.reason or 'non valide')) .. ' — ' .. L.t(app.refineMinText(r)), nil, K.alertSeconds)
      app.ui.message = 'Tour non compté : ' .. tostring(lap.reason or 'non valide') .. ' ; ' .. app.refineMinText(r) .. '.'
    end
    return
  end
  -- tour de course en trafic ou avec un incident de pilotage (séance de course, choix de Vincent du 05/11/2026 : « comptés
  -- pour la course ») : il compte pour l'affinage de la course seulement ; jamais pour la calibration, la rugosité, la
  -- validation ni le tour rapide
  local trafficLap = lap.traffic == true or lap.incident ~= nil
  -- affinage : tours propres avec le même setup, comptés depuis la fin du dernier calcul ; version roulée
  local r = app.refine
  if r and r.active and not (trafficLap and r.kind ~= 'race') then
    -- minimum avant une proposition (décision de Vincent du 26/10/2026) : tours propres avec le setup en cours
    if lap.family ~= nil and lap.family == r.minFamily and (lap.bucket or 'sec') == r.minBucket then
      r.minLaps = (r.minLaps or 0) + 1
    else
      r.minFamily, r.minBucket, r.minLaps, r.minTime = lap.family, lap.bucket or 'sec', 1, lap.time or 0
    end
    if r.phase == 'tours' and app.refineMinReached then
      r.waiting = app.refineMinReached(r) and (r.kind == 'race' and 'tour de course compté : calcul du setup en cours'
        or 'tour propre compté : calcul du setup en cours')
        or app.refineMinText(r)
      -- le message de la fenêtre suit (sinon « 0/1 tour propre » restait affiché après le tour)
      local what = (lap.incident and ('Tour de course compté, avec incident (' .. lap.incident .. ', '))
        or (trafficLap and 'Tour de course compté, en trafic (')
        or (r.kind == 'race' and 'Tour de course compté (' or 'Tour propre compté (')
      app.ui.message = what .. Util.fmt(lap.time, 3) .. ' s) : ' .. r.waiting .. '.'
    end
    if r.phase == 'tours' then
      local lapKey = Recorder.bestKey(lap.signature, lap.bucket)
      r.laps = lapKey == r.lapSignature and r.laps + 1 or 1
      r.lapSignature = lapKey
      -- un tour propre apporte des données : nouvel essai tout de suite après un refus
      if r.laps >= app.settings.refineLaps or r.retry then r.due, r.nextAt = true, nil end
    end
    -- Un tour seul ne distingue pas deux versions différant uniquement par l'essence.
    local driven, matches = nil, 0
    for _, entry in ipairs(r.history) do
      if entry.version and entry.signature == lap.signature and entry.bucket == lap.bucket then
        matches = matches + 1
        driven = entry.version
      end
    end
    if matches == 1 and not app.loaded[r.kind] then
      local current = app.discovery and app.discovery.setup
      for _, entry in ipairs(r.history) do
        if entry.version == driven and current and Identity.sameValues(entry.text, current.text) then r.driven = driven end
      end
    end
  end
  if trafficLap then return end
  local d = app.discovery
  -- sans ligne IA : premier tour valide -> reconnaissance du circuit, puis nouvelle découverte ;
  -- nouvelle tentative au tour suivant si elle échoue (K.reconnaissanceMaxTries au plus)
  local noLine = d and d.track and (not d.track.ok or d.track.source == 'reconnaissance')
  if noLine and d.trackModel == nil and app.reconnaissanceTries < K.reconnaissanceMaxTries then
    app.reconnaissanceTries = app.reconnaissanceTries + 1
    app.reconnaissance = Recorder.reconnaissance(lap, nil)
    log('INFO', 'reconnaissance', app.reconnaissance.ok and 'Circuit reconstitué depuis le tour enregistré (sans ligne IA)'
      or ('Reconnaissance impossible : ' .. tostring(app.reconnaissance.reason)))
    if app.reconnaissance.ok then startDiscovery() end
    return
  end
  -- circuit reconstitué : la progression d'AC est inexploitable, elle est refaite par les positions
  if d and d.trackModel and d.trackModel.source == 'reconnaissance' and Recorder.progressUnusable(lap) then
    local progress = Recorder.progressFromPositions(lap)
    if progress == nil then return end
    lap.p = progress
  end
  -- voiture illisible : mode « mesure uniquement » (§9.4)
  if d and d.trackModel and (d.carBase == nil or #(d.carBaseMissing or {}) > 0) then
    startMeasureOnly(lap)
    return
  end
  if app.knownSetups[lap.signature] == nil then
    app.ui.message = 'Tour valide avec un setup que l\'app ne connaît pas : relancer la découverte pour l\'utiliser.'
    return
  end
  -- rugosité de la piste : sur piste sèche seulement (l'eau change la charge des roues)
  if d and lap.signature == d.signature and lap.bucket == 'sec' then measureRoughness(d, lap) end
  if app.settings.calibrationAuto then startCalibration(app.knownSetups[lap.signature].compoundIndex, lap.bucket) end
  for kind, signature in pairs(app.proposals) do
    if (lap.signature == signature or lap.signature == app.proposalOrigins[kind])
        and lap.bucket == (app.proposalBuckets[kind] or 'sec') then
      startValidation(kind)
    end
  end
end
app.handleLap = onLap

-- Enregistrement des tours : à chaque frame, lecture seule, très léger (§9.1).
local function recordFrame()
  local d = app.discovery
  local tm = d and d.trackModel
  local rc = app.recordContext
  -- la couverture se contrôle sur la progression de la ligne IA, absente en reconnaissance
  rc.trackLength = (tm and tm.source ~= 'reconnaissance') and tm.length or nil
  -- positions gardées seulement sans ligne IA (reconnaissance, puis progression des tours suivants)
  rc.keepPositions = d ~= nil and d.track ~= nil and (not d.track.ok or d.track.source == 'reconnaissance')
  rc.conditions = app.liveConditions
  if tm then rc.conditions.surfaceGrip = tm.surfaceGrip end
  -- aile mobile du DRS (mesure de son effet, H8), dès que drs.ini en désigne une
  rc.drsWing = d and d.drs and d.drs.wing or nil
  rc.ers = d ~= nil and d.ers ~= nil and d.ers.enabled == true
  -- trafic : autres voitures examinées en ligne comme hors ligne (IA comprise)
  rc.carsCount = app.context and app.context.carsCount or nil
  -- séance de course (choix de Vincent du 05/11/2026) : tours en trafic gardés pour la course, tour après l'arrivée rejeté
  -- affinage de la course en essai ou en qualification (relecture du 15/11/2026, constat de Vincent du 14/11) : mêmes
  -- règles qu'en séance de course, sinon ses tours en trafic ne comptaient ni pour l'étape, ni pour le minimum, ni pour
  -- le calcul suivant, alors que ses temps de course les affichaient
  -- séance de course : règles de la course (tour invalidé par AC gardé comme incident, tour après l'arrivée) ; affinage
  -- de la course ailleurs : trafic et incidents de pilotage seulement (relecture du 15/11/2026 : une coupe invalidée par
  -- AC en essai reste rejetée)
  local r = app.refine
  rc.raceSession = raceSession()
  rc.raceRules = rc.raceSession or (r ~= nil and r.active == true and r.kind == 'race')
  local lap = Recorder.update(app.recorder, host, app.now, liveSignature, rc)
  -- suites du tour (mémoire, affinage, retouches) protégées à part : une erreur n'abandonne pas le tour qui commence
  if lap then
    local okL, errL = pcall(onLap, lap)
    if not okL then
      app.perf.errors = app.perf.errors + 1
      log('ERROR', 'lap', errL)
    end
  end
end

-- Mode inerte vu dès la frame (le contexte n'est relu qu'à 1 Hz) : en ligne avec « Actif en ligne » décoché
-- (onlinePause) ou en replay, rien n'est enregistré et le tour en cours est abandonné.
local function inertNow(sim)
  if app.inert or sim == nil then return true end
  local online = false
  for _, guard in ipairs(Datasource.CONTEXT_GUARDS) do
    local value = Util.get(sim, guard.key)
    if value == true then
      if guard.kind ~= 'online' then return true end
      online = true
    elseif value ~= false and not (guard.absentIsFalse and value == nil) then
      return true
    end
  end
  return online and onlinePause(true) ~= nil
end

host.canOperate = function(sim) return not inertNow(sim) end
host.canPublish = function() return Exporter.replayBlocker(host, true) == nil end

function host.clipboard(text)
  local reason = Exporter.replayBlocker(host, true)
  if reason then return false, reason end
  return Util.call(Util.get(host.ac, 'setClipboardText'), text)
end

function host.openPage(url)
  if Exporter.replayBlocker(host, true) or not Config.whkUrlAllowed(url) then return false end
  local ok, result = Util.call(host.openURL, url)
  return ok and result ~= false
end
host.checkLive = function(values)
  return Datasource.checkLive(host, app.discovery or app.lastDiscovery, values)
end

-- Écriture du stockage ; chaque entrée retirée par la purge (stockage plein) est journalisée.
function app.raceLapsStored()
  local s, key = app.store, app.raceLapsKey
  local record = key and s.entries[key]
  return s.status == 'ouvert' and not s.dirty and record ~= nil
    and Util.isFinite(app.raceLaps) and app.raceLaps >= 1 and record.laps == app.raceLaps
end

function app.clearDistanceNotice()
  if app.ui.message == app.distanceNotice then app.ui.message = nil end
  app.distanceNotice = nil
end

function app.showDistanceNotice()
  local kept = app.raceLapsStored()
  local note = kept and 'tours, gardés pour ce circuit.' or 'tours pour cette séance.'
  local message = 'Course : ' .. app.raceLaps .. ' ' .. note
  local warning = Store.notice(app.store)
  if not kept and warning then message = message .. ' ' .. warning end
  app.ui.message, app.distanceNotice = message, message
end

function app.storeFlush(force, onlineSetting)
  if not app.store.dirty or Exporter.replayBlocker(host, onlineSetting) then return false end
  local failed = app.store.failed
  local written = Store.flush(app.store, force, function() return Exporter.replayBlocker(host, onlineSetting) == nil end)
  if app.store.failed and not failed then log('WARN', 'store', Store.notice(app.store) .. ' ' .. app.store.reason) end
  local d = app.discovery
  if d then d.store = { status = app.store.status, loaded = app.store.loaded, reason = app.store.reason } end
  local purged = app.store.purged
  if purged then
    app.store.purged = nil
    for _, key in ipairs(purged) do log('INFO', 'store_purge', 'Stockage plein : entrée retirée (' .. key .. ')') end
  end
  -- Actualiser le message après une nouvelle tentative sans effacer une annonce plus récente.
  if written and app.distanceNotice then
    if app.ui.message == app.distanceNotice then app.showDistanceNotice() else app.distanceNotice = nil end
  end
  return written
end


-- Confirmation d'une décision du pilote. Un fichier INI peut être enregistré même si sa référence reste en séance.
function app.commitMemory(m)
  local key = storeKey('mem', app.discovery, m.group, m.bucket)
  app.store.requested = true
  return key and app.storeFlush(true) and app.store.entries[key] ~= nil
end

-- Images/s en chute (tranche de calcul réduite) : nettement sous la moyenne habituelle du joueur, ou sous K.fpsFloor.
function app.fpsSlow(fps)
  if not Util.isFinite(fps) or fps <= 0 then return false end
  if fps < K.fpsFloor then return true end
  local avg = app.perf.fpsAvg
  return Util.isFinite(avg) and fps < avg * K.fpsDropRatio or false
end

-- ---------------------------------------------------------------------------------------------------------------------
-- Apps compagnes (1.5.12, demande de Vincent du 12/11/2026) : AdvancedIA lu s'il est installé et en marche, SetupLab.state
-- publié pour SpotterEngineer. Sans elles, rien ne change. Fil principal seulement (src/companion.lua).
app.Companion = require('src/companion')
app.companion = app.Companion.new()
app.suite = app.Companion.suiteNew()
app.companionTrial = { version = nil, laps = 0, tid = 0 }

function app.companionVerdict(lapId) return app.Companion.lapVerdict(app.companion, lapId) end
function app.companionCarIdle(index) return app.Companion.carIdle(app.companion, index) end

-- Réglage d'une version (genre de cran) -> mot du contrat SetupLab.state (tch) ; absent : « - ».
app.companionChangeWord = { wing = 'aero', spring = 'springs', heave = 'springs', damperSlow = 'dampers',
  damperFast = 'dampers', heaveDamper = 'dampers', arb = 'arb', rod = 'height', camber = 'alignment', toe = 'alignment',
  pressure = 'pressure', diffPower = 'diff', diffCoast = 'diff', diffPreload = 'diff', brakeBias = 'brakes',
  brakePower = 'brakes', gear = 'gears', final = 'gears', fuel = 'fuel' }

-- Nom court d'un composé (index CSP) de la voiture découverte, ou nil.
function app.compoundShort(index)
  local d = app.discovery
  for _, c in ipairs(d and d.carBase and d.carBase.compounds or {}) do
    if c.index == index then return c.short or c.name end
  end
  return nil
end

-- Valeurs de SetupLab.state (contrat v1 avec SpotterEngineer) : setup en place reconnu par SetupLab, plan de course,
-- pressions à chaud visées, état de l'affinage, verdict des tours d'essai.
function app.companionState()
  local s = { kind = 'none', stamp = app.now, tv = '-', tch = '-', tid = app.companionTrial.tid,
    sess = app.context and app.context.sessionIndex }
  local r = app.refine
  local kind = (r and r.active and r.kind) or app.lastLoadKind
  if kind ~= 'quali' and kind ~= 'race' then return s end
  s.kind = kind
  local rr = app.refines[kind]
  local e, last = nil, nil
  for _, x in ipairs(rr and rr.history or {}) do
    if x.version then
      last = x
      if x.version == rr.driven then e = x end
    end
  end
  if e then s.ver = (e.status == 'validée' and 'v' or 'e') .. e.version end
  local q = app[kind]
  local view = Ui.resultFor(q, e)
  if e and e.status == 'essai' and e.trial then view = e.trial.view end
  if view then
    local t = view.tyres or {}
    s.hotF, s.hotR = t.F and t.F.hotProposed, t.R and t.R.hotProposed
    local info = view.race
    if info then s.fuel, s.fpl, s.stint, s.stops = info.fuelStart, info.fuelPerLap, info.stintLaps, info.stops end
  end
  local d = app.discovery
  s.compound = d and app.compoundShort(d.compoundIndex)
  if app.pitCompoundSet and app.pitStrategy and Exporter.pitMatches(host, app.pitStrategy.preset, app.pitCompoundSet) then
    s.pitc = app.compoundShort(app.pitCompoundSet)
  end
  -- audit L01 (21/12/2026) : « prête » seulement quand la version l'est vraiment (au stand, e.ready) ; readyN reste un
  -- numéro de version, celui de la dernière version prête : il ne monte qu'à ce moment-là
  local readyN = 0
  for _, x in ipairs(rr and rr.history or {}) do
    if x.version and x.ready and not x.selectionNote and x.version > readyN then readyN = x.version end
  end
  s.readyN = readyN
  if rr and rr.active then
    s.tune = (last and last.ready and not last.selectionNote and last.version ~= rr.driven
       and last.status ~= 'écartée' and last.status ~= 'validée')
      and 'ready' or 'running'
  end
  -- verdict sur les tours de l'essai en place (mêmes temps que l'interface : Ui.versionModel)
  local trial = app.companionTrial
  if e and e.status ~= 'validée' and e.status ~= 'écartée' then
    local m = Ui.versionModel(app, rr, e, kind, '')
    local mine, before = Ui.lapCount(m.mine, kind), Ui.lapCount(m.before, kind)
    s.tlap = mine
    if Util.isFinite(m.realGain) then s.tdl = -m.realGain end
    if mine < 2 or before < 2 or not Util.isFinite(m.realGain) then
      s.tv = 'wait'
    elseif math.abs(m.realGain) <= K.validateTolAbs then
      s.tv = 'same'
    else
      s.tv = m.realGain > 0 and 'better' or 'worse'
    end
    local best, bestGain = nil, 0
    local changes = view and view.changes or e.changeList
    for _, c in ipairs(changes or {}) do
      local gain = c.contribution or 0
      if c.var and gain > bestGain then best, bestGain = c.var.kind, gain end
    end
    s.tch = best and not (view and view.partial) and app.companionChangeWord[best] or '-'
    if trial.version ~= e.version then
      trial.version, trial.laps = e.version, 0
    end
    if mine > trial.laps then trial.tid, trial.laps = trial.tid + (mine - trial.laps), mine end
  end
  s.tid = trial.tid
  return s
end

-- Une image : liaison avec AdvancedIA (ouverte une fois), contexte de l'enregistreur, publication de SetupLab.state.
function app.companionTick(sim)
  local C, c = app.Companion, app.companion
  local sess = Util.num(sim, 'currentSessionIndex')
  if sess ~= nil and sess ~= app.companionSess then
    if app.companionSess ~= nil then C.newSession(c) end
    app.companionSess = sess
  end
  if not c.opened then
    C.detect(c, host)
    C.open(c, host)
    if c.installed then
      log('INFO', 'companion', 'AdvancedIA installé (' .. tostring(c.release) .. ') : pont '
        .. (c.hello and 'ouvert' or ('non ouvert : ' .. tostring(c.reason))))
    end
  end
  -- horloge réelle lue seulement avec le pont ouvert (sans AdvancedIA, rien de plus dans la frame)
  local wall = c.hello and app.clock and app.clock() or app.now
  if C.step(c, host, wall) and c.installed then
    log('INFO', 'companion', 'AdvancedIA : ' .. c.state .. (c.reason ~= '' and (' (' .. c.reason .. ')') or ''))
  end
  local use = app.settings.companionUse == true and C.connected(c)
  app.companionUsing = use
  local rc = app.recordContext
  rc.lapVerdict = use and app.companionVerdict or nil
  rc.carIdle = use and app.companionCarIdle or nil
  -- SetupLab.state : recomposé au plus une fois par seconde, écrit seulement si une valeur change (jamais en mode inerte)
  if not app.inert and (app.now >= (app.companionStateAt or 0) or app.now < (app.companionStateAt or 0) - 2) then
    app.companionStateAt = app.now + K.companionStatePeriod
    C.publish(c, host, C.stateText(app.companionState()))
  end
  -- suite VC (2.0.4, décisions de Vincent du 30/11/2026) : « hello » d'AILineStudio répondu ; ligne modifiée donnée aux IA
  -- par AILineStudio (en mémoire, physics.setAISpline) notée une fois au journal seulement : la ligne du circuit que lit
  -- SetupLab ne change pas, ses calculs non plus
  local changed = C.suiteStep(app.suite, host, app.now, Config.version)
  if changed then
    log('INFO', 'suite', 'AILineStudio donne une ligne IA modifiée aux IA sur ' .. changed .. ' ; SetupLab garde la ligne '
      .. 'du circuit')
  end
end

local function update(dt)
  app.frameNo = (app.frameNo or 0) + 1
  if not app.settings.enabled then
    if app.companion then app.Companion.publishIdle(app.companion, host) end
    return
  end
  local frameStarted = app.clock and app.clock() or nil
  local okSim, sim = Util.call(Util.get(host.ac, 'getSim'))
  local fps = okSim and Util.num(sim, 'fps') or nil
  -- moyenne habituelle d'abord (l'image courante n'y pèse presque rien) : la chute se compare à ce qui précède
  local slowNow = app.fpsSlow(fps)
  if fps and fps > 0 then app.perf.fpsAvg = Util.ema(app.perf.fpsAvg, fps, K.fpsAvgAlpha) end
  local simTime = okSim and Util.get(sim, 'time') or nil
  if Util.isFinite(simTime) then
    app.now = simTime / 1000
  elseif Util.isFinite(dt) and dt > 0 and dt <= K.dtMax then
    app.now = app.now + dt
  end
  clockRewound()
  if app.now >= app.nextContextAt then
    app.nextContextAt = app.now + K.contextPeriod
    refreshContext()
    -- rien n'est écrit en replay ni en pause en ligne (I09) ; le mode en ligne s'écrit à part, tout de suite
    if not app.inert then app.storeFlush() end
  end
  app.companionTick(okSim and sim or nil)
  if okSim and not inertNow(sim) then
    app.recordContext.paused = Util.get(sim, 'isPaused') == true
    -- une erreur de l'enregistreur ne gèle pas les calculs ni les fichiers de l'image (relecture du 16/11/2026) ; le tour
    -- en cours est abandonné, chaque erreur journalisée une fois
    local okRec, errRec = pcall(recordFrame)
    if not okRec then
      app.perf.errors = app.perf.errors + 1
      if errRec ~= app.recordError then log('ERROR', 'record', errRec) end
      app.recordError = errRec
      pcall(Recorder.abort, app.recorder, 'erreur')
    end
  elseif app.recorder.state ~= 'attente' then
    Recorder.abort(app.recorder, 'mode inerte')
  end
  if app.memoryDue and app.refreshMemory then app.refreshMemory('step') end
  if app.auto and app.autoTick then app.autoTick() end
  -- calcul demandé pendant la découverte (affinage exclu : il lance le sien), même fenêtres fermées (audit P02)
  if app.launchPending and not app.inert and not (app.refine and app.refine.active and app.refine.phase == 'calcul') then
    app.launchPending()
  end
  if app.raceSetupWatch then app.raceSetupWatch() end
  if app.refine and app.refine.active then app.refineTick() end
  -- mise à jour : une seule vérification par lancement d'AC, quelques secondes après le démarrage (jamais en replay ni
  -- en pause en ligne)
  if app.updater.state == 'idle' and app.settings.updateCheck and app.frameNo >= K.updateCheckFrame and not app.inert then
    if Updater.check(app.updater, host, Config.version) then
      log('INFO', 'update', 'Recherche d\'une mise à jour (GitHub)')
      local okSha, got = Updater.selfTest(host.ac)
      log('INFO', 'update_sha', okSha and 'Empreinte SHA-256 de CSP : ok' or ('Empreinte SHA-256 de CSP : valeur inattendue ('
        .. got:sub(1, 80) .. ')'))
    end
  end
  if app.updater.state ~= app.updaterSeen then
    app.updaterSeen = app.updater.state
    local u = app.updater
    if u.state == 'available' then
      log('INFO', 'update_result', 'Mise à jour disponible : ' .. tostring(u.latest))
    elseif u.state == 'current' then
      log('INFO', 'update_result', 'SetupLab est à jour (' .. tostring(Config.version) .. ')')
    elseif u.state == 'unreachable' then
      log('INFO', 'update_result', 'Mise à jour non vérifiée : ' .. tostring(u.why))
    end
  end
  -- constat d'un chargement, fenêtres fermées (sinon l'interface le suit, après ses clics de l'image)
  if app.loadCheck and app.loadTick and (app.frameNo or 0) - (app.uiDrawFrame or -10) > 2 then app.loadTick() end
  if #app.fileOps > 0 and app.fileOpsTick then
    local okF, errF = pcall(app.fileOpsTick)
    if not okF then
      app.perf.errors = app.perf.errors + 1
      log('ERROR', 'files', errF)
    end
  end
  if app.retouchPending and app.retouchTick then
    local okR, errR = pcall(app.retouchTick)
    if not okR then
      app.perf.errors = app.perf.errors + 1
      log('ERROR', 'retouch', errR)
    end
  end
  if app.scheduler.callbackErrors then app.schedulerErrors() end
  if app.inert or not Util.schedulerBusy(app.scheduler) then return end
  -- audit P01 (21/12/2026) : garde durablement dépassée (interface lourde à chaque image) : une tranche minimale toutes les
  -- K.guardMaxSkips images, pour que le calcul avance quand même (jamais bloqué tant que la fenêtre est ouverte)
  local forced = false
  if app.perf.skipNext then
    app.perf.guardRun = (app.perf.guardRun or 0) + 1
    if app.perf.guardRun < K.guardMaxSkips then
      app.perf.guardSkips = app.perf.guardSkips + 1
      return
    end
    forced = true
  end
  app.perf.guardRun = 0
  local budget = app.settings.sliceBudgetMs / 1000
  local quota = K.workQuotaFallback
  -- après votre arrivée (séance de course) : la course est finie, le calcul du setup de course passe à pleine part
  if slowNow and not (raceSession() and raceOver()) then
    budget, quota = budget * K.slowFpsSliceFactor, math.max(1, math.floor(quota * K.slowFpsSliceFactor))
    app.perf.slowFrames = app.perf.slowFrames + 1
  end
  -- AdvancedIA en marche (1.5.12) : son coût par image au-delà de K.companionCostFreeMs est laissé libre
  local aiaCost = app.companionUsing and app.Companion.costMs(app.companion) or nil
  if aiaCost and aiaCost > K.companionCostFreeMs then
    budget = math.max(K.sliceMinMs / 1000, budget - (aiaCost - K.companionCostFreeMs) / 1000)
  end
  -- travail déjà fait dans cette frame (contexte, stockage, fin de tour) retiré de la tranche : la frame
  -- du passage de ligne reste dans son budget (§14.3). Le résultat ne dépend pas du découpage (Q11).
  if frameStarted then budget = math.max(K.sliceMinMs / 1000, budget - (app.clock() - frameStarted)) end
  if forced then budget, quota = K.sliceMinMs / 1000, 1 end
  local stats = app.scheduler.stats
  if Util.schedulerStep(app.scheduler, app.clock, budget, quota) then
    app.perf.frameSliceMs = stats.lastSliceMs
    if stats.lastSliceMs > K.sliceAlertMs then app.perf.slowSlices = app.perf.slowSlices + 1 end
  end
end

-- Erreurs des rappels de fin de tâche (Util.schedulerCallback) : journalisées et comptées.
function app.schedulerErrors()
  local errors = app.scheduler.callbackErrors
  if errors == nil then return end
  app.scheduler.callbackErrors = nil
  for _, text in ipairs(errors) do
    app.perf.errors = app.perf.errors + 1
    log('ERROR', 'task_done', text)
  end
end

-- Capacités et rapport J0 refaits après un test d'écriture ou un chargement.
local function refreshCaps()
  local d = app.discovery
  if d and app.discoveryState == 'done' then
    d.writeTest, d.loadTest, d.loadVerified = app.writeTest, app.loadTest, app.loadVerified
    d.pitStrategy = app.pitStrategy
    d.caps = Caps.evaluate(app.static, d)
    app.report = nil
    scheduleReport(d)
  end
end

function app.clearPit()
  app.pitStrategy, app.pitCompoundSet = nil, nil
  refreshCaps()
end

-- Même contrôle des crans avant une copie explicite, une sauvegarde de sécurité ou une promotion.
function app.observedSetup()
  local text = app.currentSetupText()
  local problem = app.setupProblem(text, app.discovery or app.lastDiscovery)
  if problem then return nil, problem end
  local values, why = app.Loader.observe(host, text)
  if not values then return nil, why end
  return text, nil, values
end

-- Test d'écriture (D17), sur clic uniquement : copie exacte du setup courant dans un nouveau
-- fichier, relu après écriture. Le résultat met à jour la capacité et le rapport J0.
local function saveCopy()
  if app.inert then
    app.ui.message = 'Enregistrement impossible : ' .. app.inert
    return
  end
  local text, why = app.observedSetup()
  local r = text and Exporter.saveCopy(host, app.context and app.context.systemTime or 0, nil, fileStamp(), text)
    or { ok = false, reason = why }
  app.writeTest = r
  if r.ok then
    app.ui.message = 'Copie du setup enregistrée : ' .. r.path .. ' (' .. r.bytes .. ' octets, relue et identique).'
    log('INFO', 'write', 'Test d\'écriture réussi : ' .. r.path)
  else
    app.ui.message = 'Enregistrement impossible : ' .. tostring(r.reason)
    log('WARN', 'write', app.ui.message)
  end
  refreshCaps()
end

-- ---------------------------------------------------------------------------
-- Qualification (J4, §10.6)
-- ---------------------------------------------------------------------------

-- Raison pour laquelle le calcul ne peut pas être lancé, ou nil.
local function qualiBlocker()
  if app.inert then return app.inert end
  if app.discoveryState == 'failed' then
    return 'découverte en échec (' .. tostring(app.discoveryError) .. ') : cliquer « Relancer la découverte » ; si l\'échec '
      .. 'persiste, copier le rapport J0 (onglet DIAGNOSTIC)'
  end
  if app.discoveryState == 'running' then return 'découverte en cours' end
  if app.discoveryState ~= 'done' then return 'découverte en attente du contexte (voiture, circuit, séance)' end
  local d = app.discovery
  if d.trackModel == nil then return 'modèle du circuit indisponible (' .. tostring(d.trackModelReason) .. ')' end
  if d.carModelError then return 'modèle de la voiture en erreur (' .. d.carModelError .. ')' end
  -- fichiers de la voiture tous illisibles (1.5.11, issue n° 2) : dire quoi faire plutôt que la liste des paramètres
  if d.car and d.car.ini['car.ini'] == nil and d.car.ini['tyres.ini'] == nil then
    return 'données de cette voiture illisibles par CSP (voiture protégée, ou CSP trop ancienne) : roulez un tour propre '
      .. "pour le mode mesure uniquement (onglet MESURE) ; rapport J0 à copier depuis l'onglet DIAGNOSTIC"
  end
  if d.carBase == nil or #d.carBaseMissing > 0 then
    return 'modèle de la voiture incomplet (' .. table.concat(d.carBaseMissing or {}, ', ') .. ')'
  end
  if d.space == nil then return 'espace de setup indisponible' end
  if d.compoundProblem then return d.compoundProblem end
  if d.compoundAssumed then return 'composé monté illisible : relancer la découverte' end
  if d.simCurrent == nil or d.simCurrent.time == nil then
    return 'setup actuel non simulable (' .. tostring(d.simCurrent and d.simCurrent.reason) .. ')'
  end
  if #d.optimizable == 0 and not (d.space and d.space.byKey.fuel) then return 'aucun réglage optimisable' end
  return nil
end
app.qualiBlocker = qualiBlocker

-- Calcul impossible pour de bon avec cette voiture (relecture du 14/11/2026 : la carte disait « Rouler » et l'affinage
-- relançait un essai toutes les 10 s sans fin) : raison, ou nil. Les causes qu'un tour ou une nouvelle découverte lève
-- (circuit appris d'un tour, composé illisible, découverte en cours) n'en sont pas.
function app.qualiImpossible()
  if app.inert or app.discoveryState ~= 'done' then return nil end
  local d = app.discovery
  if d.carModelError or (d.car and d.car.ini['car.ini'] == nil and d.car.ini['tyres.ini'] == nil)
      or d.carBase == nil or #(d.carBaseMissing or {}) > 0 or d.space == nil
    or (#(d.optimizable or {}) == 0 and not d.space.byKey.fuel) then
    return qualiBlocker()
  end
  return nil
end

-- Setup de course (décision de Vincent du 26/10/2026) : « il faut attendre d'avoir fait un setup de qualification
-- avant, et le setup de course sera calculé sur le rythme sur le setup qui a déjà été fait en qualification et qui est
-- validé » ; « l'utilisateur devra saisir le nombre de tours ». Référence de tour rapide validée de ce circuit et de cet
-- état de piste (qualification, sinon essai), montée dans la voiture (vos tours avec elle donnent le rythme), nombre
-- de tours saisi (gardé par circuit, raceBlocker). Renvoie l'entrée de la mémoire et sa clé, ou nil.
local function raceReference()
  local bucket = app.wet and app.wet.state or 'sec'
  for _, group in ipairs({ 'qualif', 'essai' }) do
    local m = app.memory[group .. '|' .. bucket]
    if m and m.text and not m.problem and m.file and not app.Files.isTrial(m.file, Config.fileWords) then
      return m, group .. '|' .. bucket
    end
  end
  return nil, nil
end

-- Seule une course vraiment chargée et toujours en place peut continuer sans repartir de la qualification.
local function raceStarted(verify)
  local l = app.loaded and app.loaded.race
  local d = app.discovery or app.lastDiscovery
  if not (l and l.values and l.name and d and d.setup and app.lastLoadKind == 'race') then return false end
  local bucket = app.wet.state
  local m = app.memory['course|' .. bucket]
  local reference = m and not m.problem and m.file == l.name and m or nil
  local rr = app.refines.race
  if rr and rr.sessionKey == app.conditionsKey then
    for _, e in ipairs(rr.history or {}) do
      local item = e.status == 'essai' and e.trial or e.status == 'validée' and e
      if item and e.bucket == bucket and item.file == l.name and (not item.recycled or rr.driven == e.version) then
        reference = item
      end
    end
  end
  if not reference or not Identity.equal(l.values, Identity.values(reference.text)) then return false end
  if verify then
    if reference.recycled then
      -- Le temporaire d'un essai confirmé est rangé par SetupLab. Il ne justifie jamais un autre chargement.
      local folder = Exporter.targetFolder(host)
      if not folder or reference.path ~= folder .. '/' .. l.name or app.written[l.name] or Exporter.replayBlocker(host) then
        return false
      end
      local okE, exists = Util.call(Util.get(host.io, 'fileExists'), reference.path)
      if not okE or exists ~= false then return false end
    elseif not Exporter.intact(host, reference) then
      return false
    end
    return app.Loader.ready(host, app.currentSetupText(), reference.text)
  end
  if not l.family then l.family = select(2, fileSignatures(d, l.values)) end
  local family = app.inCarFamily and app.inCarFamily() or d.family
  return family ~= nil and family == l.family
end
app.raceStarted = raceStarted

local function raceQualiBase(verify)
  local m = raceReference()
  local inCar = raceStarted(verify) or (app.qualiInCar and app.qualiInCar(verify)) or nil
  if inCar == nil then
    local files = app.qualiFiles and app.qualiFiles() or {}
    if m == nil then
      local known = app.qualiKnown and app.qualiKnown() or 0
      if #files == 0 and known == 0 then
        return 'valider d\'abord un setup de tour rapide (qualification) sur ce circuit', 'qualif'
      end
      return 'charger depuis le menu de setup d\'AC un de vos setups de qualification de SetupLab : la course partira de lui',
        'loadfile'
    end
    return 'charger d\'abord le setup de qualification validé (' .. tostring(m.file) .. ') : la course part de lui'
      .. (#files > 1 and ' ; ou un autre de vos setups de qualification depuis le menu de setup d\'AC' or ''), 'load'
  end
  return nil, nil
end

-- Garde de la course : départ (setup de qualification de SetupLab ; en séance de course, le setup en place suffit,
-- choix de Vincent du 05/11/2026 « partir du setup en place ») et nombre de tours. Renvoie la raison et l'action.
local function raceBlocker(verify)
  local why, action = raceQualiBase(verify)
  if why and not raceSession() then return why, action end
  if not (Util.isFinite(app.raceLaps) and app.raceLaps >= 1) then return 'saisir le nombre de tours de la course', 'laps' end
  return nil, nil
end
app.raceReference, app.raceBlocker, app.raceQualiBase = raceReference, raceBlocker, raceQualiBase

-- Premier réglage dont le cran du jeu diffère de celui de l'espace (setup changé depuis la découverte).
local function changedSetting(d)
  local live = Datasource.readSetup(host, Util.syncContext(), d.car and d.car.ini['setup.ini'], d.car and d.car.ratios)
  local liveValues = {}
  for _, sp in ipairs(live.spinners) do liveValues[sp.name] = sp.value end
  -- crans illisibles à cet instant : rien n'indique un setup changé (sinon découverte relancée pour rien)
  if #live.spinners == 0 then return nil, live end
  for name, member in pairs(d.space.members) do
    if liveValues[name] ~= member.current then return name, live end
  end
  if liveCompound() ~= d.compoundIndex then return 'composé de pneus', live end
  return nil, live
end

-- Texte du setup en cours (issue n° 3, 18/11/2026 : CSP rend parfois une copie vide du setup au clic alors que la découverte
-- l'avait lue en entier). Copie vide : le fichier reconstruit depuis les crans relus à l'instant (rapports du 01 et
-- 03/12/2026 : copie vide dès la découverte sur certaines versions de CSP), posé sur la copie de la découverte quand CSP
-- l'avait donnée (ses métadonnées gardées) ; reconstruction impossible : le texte de la découverte, seulement si la voiture
-- a encore exactement ses crans et son composé ; sinon nil (illisible, comme avant). Repli dit une fois par découverte.
function app.currentSetupText()
  local text = Identity.currentCopy(host)
  if text then return text end
  local d = app.discovery
  local live = Datasource.readSetup(host, Util.syncContext(), d and d.car and d.car.ini['setup.ini'],
    d and d.car and d.car.ratios)
  local base = d and d.setup and d.setup.text
  if live.sectionValues then
    local rebuilt = live.text
    if type(base) == 'string' and #base > 0 and not d.setup.textRebuilt then
      rebuilt = SetupSpace.withSections(base, live.sectionValues) or rebuilt
    end
    if app.textFallbackSaid ~= d then
      app.textFallbackSaid = d
      log('INFO', 'setup_text', 'Copie du setup en cours vide (ac.stringifyCurrentSetup) : fichier reconstruit depuis les '
        .. #live.spinners .. ' crans de la voiture, relus à l\'instant')
    end
    return rebuilt
  end
  local was = d and d.setup and d.setup.spinners
  if type(base) ~= 'string' or #base == 0 or type(was) ~= 'table' or #was == 0 then return nil end
  if #live.spinners ~= #was then return nil end
  local values = {}
  for _, sp in ipairs(was) do values[sp.name] = sp.value end
  for _, sp in ipairs(live.spinners) do
    if values[sp.name] == nil or values[sp.name] ~= sp.value then return nil end
  end
  if liveCompound() ~= d.compoundIndex then return nil end
  if app.textFallbackSaid ~= d then
    app.textFallbackSaid = d
    log('INFO', 'setup_text', 'Copie du setup en cours vide (ac.stringifyCurrentSetup) : texte de la découverte repris, '
      .. 'crans et composé de la voiture inchangés depuis')
  end
  return base
end

-- Calculs de setup : qualification (J4) et course (J6), mêmes garde-fous, même enregistrement.
local COMPUTE = {
  quali = { label = 'tour rapide', budgetKey = 'optBudgetEvalsQ', prepare = Optimizer.prepareQuali, run = Optimizer.runQuali },
  race = { label = 'course', budgetKey = 'optBudgetEvalsC', prepare = Optimizer.prepareRace, run = Optimizer.runRace },
}

-- Mesures pour la course (§8.7) : séances du week-end, taux d'usure et aspiration de la session, et,
-- sur le meilleur tour valide du setup de la découverte (même composé : la signature le contient),
-- consommation et km virtuels par tour.
local function raceMeasures(d, bucket)
  local session = d.session or {}
  -- consommation CSP relue au lancement : à la découverte, au stand, elle vaut souvent 0 (SDK)
  local live = Datasource.readCarState(host, 0)
  local m = {
    sessions = session.sessions, wearRate = d.conditions and d.conditions.wearRate,
    slipstream = session.assists and session.assists.slipstream,
    fuelPerLapCsp = live.ok and live.values.fuelPerLap or nil,
  }
  local lap = Recorder.best(app.recorder, d.signature, bucket)
  -- séance de course : à défaut d'un tour libre, le dernier tour de course (en trafic) du setup donne la consommation et
  -- l'usure (choix de Vincent du 05/11/2026)
  local last = app.recorder.laps.last
  if not lap and last and last.valid and last.signature == d.signature and last.bucket == bucket
      and Recorder.raceLap(last) then lap = last end
  if lap then
    m.lapTimeMeasured = lap.time
    if lap.fuelStart and lap.fuelEnd and lap.fuelStart > lap.fuelEnd then m.fuelPerLapMeasured = lap.fuelStart - lap.fuelEnd end
    local dk = lap.tyreKmDelta
    if dk and dk[1] and dk[2] and dk[3] and dk[4] then m.kmPerLapF, m.kmPerLapR = (dk[1] + dk[2]) / 2, (dk[3] + dk[4]) / 2 end
  end
  -- consommation (14/11/2026, base commune des apps) : moyenne des derniers tours de rythme de course, quel que soit le setup
  local mean = app.fuelSampleMean(bucket)
  if mean then m.fuelPerLapMeasured = mean end
  return m
end

-- État mesuré des pneus (§8.6) : dernier tour valide du setup de la découverte (pneus les plus proches
-- d'un relais en cours), sinon son meilleur tour, sur le même état de piste ; nil sans tour.
local function tyreStateOf(d, bucket)
  local last = app.recorder.laps.last
  local lap = (last and last.valid and last.signature == d.signature and last.bucket == bucket and Recorder.raceLap(last)) and last
    or Recorder.best(app.recorder, d.signature, bucket)
  if lap == nil then return nil end
  return CarModel.tyreState(d.carBase, d.compoundSlot, lap, physicalSetup(d, nil))
end

-- Coût mesuré d'une évaluation (ms) pour le calcul kind : avec le DRS en qualification s'il est simulé.
function app.evalCost(kind)
  local s = app.discovery and app.discovery.simCurrent
  if s == nil then return nil end
  if kind == 'quali' and s.evalMsDrs then return s.evalMsDrs end
  return s.evalMs
end

-- ABS actif selon le jeu (absMode > 0 ; 0 : désactivé), sinon nil (electronics.ini).
local function absActiveOf(d)
  local live = Datasource.readCarState(host, 0)
  local mode = live.ok and live.values.absMode or nil
  if Util.isFinite(mode) then return mode > 0 end
  local abs = d.session and d.session.assists and d.session.assists.abs
  if abs == 'off' then return false end
  if abs == 'on' then return true end
  return nil
end

app.absActiveOf = absActiveOf

-- fromPending : calcul lancé à la fin de la découverte qu'il attendait (pas de nouvelle relance).
local function startCompute(kind, fromPending)
  local spec = COMPUTE[kind]
  local checking = app.setupWait()
  if checking then
    app.ui.message = checking
    return
  end
  -- découverte en cours : le calcul la suit (décision de Vincent du 20/10/2026)
  if app.discoveryState == 'running' and not app.inert then
    app.pendingComputes[kind] = true
    app.ui.message = 'Calcul ' .. spec.label .. ' lancé dès la fin de la découverte.'
    return
  end
  local blocker = qualiBlocker()
  if blocker then
    app.ui.message = 'Calcul impossible : ' .. blocker
    return
  end
  local d = app.discovery
  local changed = changedSetting(d)
  if changed then
    if fromPending then
      app.ui.message = 'Setup encore modifié pendant la découverte (' .. changed .. ') : cliquer de nouveau sur Calculer.'
      return
    end
    -- setup modifié depuis la découverte : découverte relancée sur le setup en cours, puis calcul ; les
    -- calculs et résultats de l'ancien setup sont effacés (et dits)
    local lost = {}
    for _, other in ipairs({ 'quali', 'race' }) do
      local o = app[other]
      if o and o.state == 'running' then
        lost[#lost + 1] = 'calcul ' .. COMPUTE[other].label .. ' en cours interrompu'
      elseif o and o.state == 'done' and other ~= kind then
        lost[#lost + 1] = 'résultat ' .. COMPUTE[other].label .. ' de l\'ancien setup effacé'
      end
    end
    app.pendingComputes[kind] = true
    app.ui.message = 'Setup modifié depuis la découverte (' .. changed .. ') : découverte relancée, le calcul ' .. spec.label
      .. ' suivra' .. (#lost > 0 and (' ; ' .. table.concat(lost, ', ')) or '') .. '.'
    log('INFO', kind, app.ui.message)
    startDiscovery()
    return
  end
  if kind == 'race' then
    local why = raceBlocker(true)
    if why then
      app.ui.message = 'Calcul course impossible : ' .. why .. '.'
      return
    end
  end
  Util.schedulerCancel(app.scheduler, kind)
  local budget = app.settings[spec.budgetKey]
  local q = { kind = kind, state = 'running', discovery = d, opt = Optimizer.newState({ budget = budget }), budget = budget }
  q.inputs = app.calcInputs(kind)
  app[kind] = q
  log('INFO', kind, 'Calcul ' .. spec.label .. ' lancé (' .. budget .. ' évaluations)')
  Util.schedulerAdd(app.scheduler, kind, function(ctx)
    -- tout l'état du calcul est pris au même instant, au démarrage de la tâche (elle peut attendre derrière
    -- un autre calcul ; aucune autre tâche ne tourne ensuite avant sa fin) : conditions du moment,
    -- rugosité et espace optimisable cohérents, facteurs, pneus, mesures de course, copie des réglages
    -- (reproductibilité, §10.5)
    local conditions = computeConditions(d)
    q.conditions = conditions
    local settings = {}
    for key, value in pairs(app.settings) do settings[key] = value end
    -- course : nombre de tours saisi pour ce circuit (garde de course)
    if kind == 'race' then
      settings.raceLaps, settings.raceMinutes = q.inputs.raceLaps, q.inputs.raceMinutes
      settings.ruleStops, settings.ruleMaxStintMin = q.inputs.ruleStops, q.inputs.ruleMaxStintMin
    end
    q.drsBlocked = q.inputs.drsBlocked
    -- aides au pilotage (règle pluie, D16 amendé) : niveaux du fichier de setup du calcul, aides du jeu
    local file = d.setup and d.setup.file
    local aids = SetupSpace.aidsPlan(d.carBase.aids, {
      ABS = file and Util.iniNumber(file, 'ABS', 'VALUE', nil) or nil,
      TRACTION_CONTROL = file and Util.iniNumber(file, 'TRACTION_CONTROL', 'VALUE', nil) or nil,
    }, settings.wetAidLevels, conditions.bucket == 'pluie')
    local assists = d.session and d.session.assists or {}
    if aids.TRACTION_CONTROL.to and assists.tractionControl == 'off' then
      aids.TRACTION_CONTROL.assistNote = 'antipatinage coupé dans les aides du jeu : le niveau du setup ne s\'applique pas'
    end
    if aids.ABS.to and assists.abs == 'off' then
      aids.ABS.assistNote = 'ABS coupé dans les aides du jeu : le niveau du setup ne s\'applique pas'
    end
    local absActive = absActiveOf(d)
    local baseAbs = absActive
    if baseAbs == nil then baseAbs = d.carBase.absPresent == true end
    -- vos retouches au stand (décision de Vincent du 22/10/2026) : jamais changées par le calcul ; un niveau d'aide refusé
    -- n'est plus proposé (jusqu'à « Libérer vos retouches »)
    local pins = app.pins[kind] or {}
    for _, section in ipairs({ 'ABS', 'TRACTION_CONTROL' }) do
      local aid = aids[section]
      if d.space.locked[section] and aid then
        aid.to, aid.assistNote, aid.note = nil, nil, d.space.locked[section]
      elseif pins['aid:' .. section] and aid and aid.to then
        aid.to, aid.assistNote = nil, nil
        aid.note = 'niveau refusé : gardé (« Libérer vos retouches » pour le reproposer)'
      end
    end
    if aids.ABS.to and assists.abs ~= 'off' then absActive = aids.ABS.to > 0 end
    local pinned, pinnedLabels = {}, {}
    for _, var in ipairs(d.space.vars) do
      for _, member in ipairs(var.members) do
        if pins[member.name] and not pinned[var.key] then
          pinned[var.key] = true
          pinnedLabels[#pinnedLabels + 1] = var.label
        end
      end
    end
    if d.space.locked.TYRES then
      if not Util.isFinite(d.compoundIndex) then error('composé monté illisible', 0) end
      settings.compoundChoice = d.compoundIndex
      pinnedLabels[#pinnedLabels + 1] = 'composé de pneus'
    elseif pins.TYRES and (settings.compoundChoice or -1) < 0 then
      settings.compoundChoice = Util.isFinite(pins.TYRES.value) and pins.TYRES.value or d.compoundIndex
      pinnedLabels[#pinnedLabels + 1] = 'composé de pneus'
    end
    -- qualification sur piste sèche : le plus tendre (règle de Vincent du 09/11/2026) ; un composé refusé ou imposé
    -- dans les réglages passe avant
    if kind == 'quali' and (settings.compoundChoice or -1) < 0 and conditions.bucket ~= 'pluie' then
      local index, c = CarModel.softestCompound(d.carBase, d.compoundIndex)
      if index then
        settings.compoundChoice = index
        q.qualiTyre = tostring(c.short or c.name)
        log('INFO', 'quali_tyres', 'Pneus de qualification : ' .. tostring(c.name) .. ' (le plus tendre de la gamme)')
      elseif app.qualiTyreNoted ~= d then
        app.qualiTyreNoted = d
        local names = {}
        for _, cc in ipairs(d.carBase.compounds or {}) do
          names[#names + 1] = tostring(cc.name) .. (cc.short and (' (' .. tostring(cc.short) .. ')') or '')
        end
        log('INFO', 'quali_tyres', 'Règle des pneus de qualification non appliquée (aucun pneu tendre reconnu) : '
          .. table.concat(names, ', '))
      end
    end
    q.pinned = pinnedLabels
    -- audit R01 (21/12/2026) : consommation et carburant relus au lancement du calcul (CSP donne 0 tant qu'il n'a pas
    -- d'estimation, et la découverte peut dater d'avant) ; illisibles : ceux de la découverte, dit au journal
    local okCar, liveCar = Util.call(Util.get(host.ac, 'getCar'), 0)
    local fuelPerLapNow = okCar and liveCar ~= nil and tonumber(Util.get(liveCar, 'fuelPerLap')) or nil
    local fuelNow = okCar and liveCar ~= nil and tonumber(Util.get(liveCar, 'fuel')) or nil
    -- 0 : pas encore d'estimation de CSP ; une valeur positive de la découverte reste alors la meilleure connue
    local found = d.carState.ok and d.carState.values or {}
    if not (Util.isFinite(fuelPerLapNow) and fuelPerLapNow > 0) then
      local before = found.fuelPerLap
      if Util.isFinite(before) and before > 0 then fuelPerLapNow = before end
    end
    if not Util.isFinite(fuelNow) then
      fuelNow = found.fuel
      log('INFO', 'fuel', 'Carburant illisible au lancement du calcul : valeur de la découverte.')
    end
    local args = {
      base = d.carBase, space = d.space, track = d.trackModel, conditions = conditions,
      settings = settings, fuelPerLap = fuelPerLapNow, budget = budget,
      fuelNow = fuelNow,
      compound = d.compoundSlot, compoundChoice = settings.compoundChoice,
      factorsByCompound = usableFactors(conditions.bucket, conditions.roadTemp),
      race = kind == 'race' and raceMeasures(d, conditions.bucket) or nil, drs = d.drs and d.drs.enabled and not q.drsBlocked,
      tyres = tyreStateOf(d, conditions.bucket),
      absActive = absActive, ers = d.ers and d.ers.enabled, pinned = pinned,
    }
    local trackCoarse = nil
    local coarseDs = math.min(K.trackAutoMaxDs, d.trackModel.ds * K.optCoarseDsFactor)
    -- recherche grossière seulement si son pas est nettement plus grand (Nordschleife : pas fin déjà au
    -- plafond, le tracé grossier coûterait autant sans donner de point sélectionnable)
    if coarseDs >= d.trackModel.ds * K.optCoarseMinRatio then
      trackCoarse = TrackModel.build(d.track, d.trackFiles, coarseDs, ctx.tick)
    end
    args.trackCoarse = trackCoarse
    local problem = spec.prepare(args)
    local result, why = spec.run(problem, ctx, q.opt)
    if result == nil then error(why, 0) end
    q.snapshot = app.Selection.snapshot(problem, baseAbs)
    result.aids = aids
    if q.qualiTyre and result.compound and result.compound.imposed then result.compound.rule = 'quali' end
    return result
  end, function(ok, result, cpuMs)
    if app[kind] ~= q then return end
    local stale = q.expired or app.Refine.drift(q.inputs, app.calcInputs(kind))
    if stale then
      q.state, q.expired, q.stale = 'cancelled', stale, stale
    elseif ok then
      q.state, q.result, q.cpuMs, q.doneAt = 'done', result, cpuMs, app.now
      log('INFO', kind, 'Calcul ' .. spec.label .. ' terminé : ' .. Util.fmt(result.timeCurrent, 3) .. ' -> '
        .. Util.fmt(result.timeProposed, 3) .. ' s (' .. result.evaluations .. ' évaluations, '
        .. Util.fmt(cpuMs and cpuMs / 1000, 1) .. ' s de calcul)')
    elseif result == 'cancelled' then
      q.state = 'cancelled'
    else
      q.state, q.error = 'failed', Util.truncate(tostring(result), K.textMax.error)
      log('ERROR', kind, q.error)
    end
  end)
end

-- Setup proposé d'un calcul terminé, sans rien écrire : texte du fichier (setup du calcul et changements
-- proposés, composé, aides de la règle pluie), signature, état de piste, setup physique (calibration et
-- validation des tours roulés avec lui). Renvoie p, ou nil et la raison.
-- Un calcul propose-t-il un changement ? Réglages, gomme ou aides (audit C05 : la gomme seule compte).
function app.proposalChanges(result)
  if result == nil then return false end
  if #(result.changes or {}) > 0 or app.Refine.fuelChanged(result) then return true end
  if result.compound and result.compound.changed then return true end
  for _, e in pairs(result.aids or {}) do
    if e.to ~= nil and e.to ~= e.from then return true end
  end
  return false
end

local function proposalOf(kind)
  local q = app[kind]
  if q == nil or q.state ~= 'done' then return nil, 'aucun setup ' .. COMPUTE[kind].label .. ' calculé' end
  local result = Ui.resultFor(q)
  if not result then
    local e = q.decision
    return nil, q.expired or q.invalidConditions and 'Conditions modifiées. Relancez le calcul.'
      or (e and (e.expired or e.selectionNote)) or 'Proposition indisponible. Relancez le calcul.'
  end
  local expired = app.expired(kind, q, true) or Optimizer.strategyBlocker(result)
  if expired then return nil, expired end
  local d = q.discovery
  local values, errors = SetupSpace.values(d.space, result.deltas, { fuel = true })
  local compound = result.compound
  -- composé (D18) : [TYRES] VALUE=index, seulement s'il change (section absente : refus explicite)
  if compound and compound.changed then values.TYRES = compound.index end
  -- setup du jeu changé depuis le calcul : dit, sans refus (crans illisibles : rien à dire)
  local changed, live = changedSetting(d)
  if #live.spinners == 0 then changed = nil end
  -- texte du setup illisible à la découverte : setup relu, seulement s'il est encore celui du calcul
  local base = d.setup.text
  if base == nil and not changed then base = live.text end
  local text, why = nil, errors
  if #errors == 0 then text, why = SetupSpace.render(base, values) end
  if text == nil and base == nil and #errors == 0 and not changed then
    -- avis de wattu (Overtake, 10/11/2026), reproduit au banc : CSP rend une copie vide du setup en cours, à la découverte
    -- comme au clic ; rien sur quoi écrire. Cause et action dites, réponse de CSP au journal.
    log('WARN', kind .. '_save', 'ac.stringifyCurrentSetup : découverte ' .. tostring(d.setup.textReason) .. ', relecture '
      .. tostring(live.textReason) .. (live.rebuildReason and (' ; reconstruction depuis les crans impossible : '
        .. live.rebuildReason) or ''))
    return nil, 'setup courant illisible : CSP a rendu une copie vide du setup en cours. Au stand, menu de setup ouvert, '
      .. 'cliquez de nouveau ; si le message revient, copiez le rapport J0 (onglet DIAGNOSTIC) et envoyez-le avec votre '
      .. 'version de CSP'
  end
  if text == nil then
    return nil, table.concat(why or {}, ' ; ') .. (changed and (' (setup du jeu changé depuis le calcul : ' .. changed .. ')') or '')
  end
  for section, e in pairs(result.aids or {}) do
    if e.to ~= nil then values[section] = e.to end
  end
  if result.aids then text = SetupSpace.renderOptional(text, values) end
  local parsed, problem = SetupSpace.verifyFile(d, text, values, compound and compound.index or d.compoundIndex)
  if not parsed then return nil, problem end
  local e = q.decision
  if e then
    local selected, whySelected = app.Refine.selection(e)
    if not selected then return nil, whySelected end
    if text ~= selected.text or (not selected.all and not (e.preview and e.preview.text == text and e.preview.result == result)) then
      return nil, 'La sélection a changé. Vérifiez les réglages gardés.'
    end
  end
  local signature, family = fileSignatures(d, parsed)
  return { q = q, view = result, d = d, text = text, baseText = base, signature = signature, family = family, originFamily = d.family,
    changed = changed,
    bucket = q.conditions and q.conditions.bucket or 'sec',
    known = { label = 'setup proposé (' .. COMPUTE[kind].label .. ')', predicted = result.timeProposed,
      setup = physicalSetup(d, result.deltas, compound and compound.slot),
      compoundIndex = compound and compound.index, factors = result.factorsUsed } }
end

-- Enregistrement (D8, D17, §12.3) : nouveau fichier nommé, construit à partir du setup du calcul (texte
-- relu à la découverte) en ne remplaçant que les VALUE des réglages proposés. Constat de Vincent du
-- 21/10/2026 (« il ne fait rien du tout ») : l'enregistrement était refusé dès qu'un cran avait changé
-- depuis le calcul (répartition de freinage touchée au volant, carburant), avec un message en haut de la
-- fenêtre seulement. Désormais jamais refusé pour cela : le fichier est toujours le setup simulé, le
-- changement est dit ; enregistrable autant de fois que voulu (nouveau nom à chaque clic) ; l'issue
-- s'affiche aussi sous le bouton (q.saveStatus). Sans écriture possible : presse-papiers. Seulement sur un
-- clic (« Enregistrer ») : l'affinage n'enregistre qu'à la validation (décision de Vincent du 21/10/2026).
-- Renvoie 'saved' ou 'failed' (nil sans résultat).
local function saveResult(kind)
  local spec = COMPUTE[kind]
  local q = app[kind]
  if q == nil or q.state ~= 'done' then
    app.ui.message = 'Aucun setup ' .. spec.label .. ' calculé.'
    return nil
  end
  local function status(ok, text)
    q.saveStatus = { ok = ok, text = text }
  end
  if app.inert then
    app.ui.message = 'Enregistrement impossible : ' .. app.inert
    status(false, app.ui.message)
    return 'failed'
  end
  local p, why = proposalOf(kind)
  if p == nil then
    app.ui.message = 'Setup non enregistré : ' .. tostring(why)
    status(false, app.ui.message)
    log('WARN', kind .. '_save', app.ui.message)
    return 'failed'
  end
  local d, text, proposedSignature, bucket = p.d, p.text, p.signature, p.bucket
  local note = p.changed and (' Le setup du jeu a changé depuis le calcul (' .. p.changed .. ') : le fichier reprend le '
    .. 'setup du calcul, avec les changements proposés.') or ''
  -- nom choisi (demande de Vincent du 21/10/2026), sinon horodaté ; genre et pluie dans le nom (22/10/2026) ;
  -- jamais d'écrasement (-2, -3…)
  local custom = customName(kind)
  local name = fileBase(kind, bucket) .. (custom ~= '' and '' or ('_' .. fileStamp()))
  local r = Exporter.writeNew(host, name, text)
  q.saved = r
  if not r.ok then
    app.saved[kind] = nil
    local okC, copied = false, false
    if not Exporter.replayBlocker(host) then okC, copied = host.clipboard(text) end
    local folder = Exporter.targetFolder(host)
    app.ui.message = 'Écriture impossible (' .. tostring(r.reason) .. ').'
      .. ((okC and copied ~= false) and (' Contenu copié dans le presse-papiers : le coller dans un fichier ' .. name
        .. '.ini' .. (folder and (' du dossier ' .. folder) or '') .. '.') or ' Copie dans le presse-papiers impossible.')
    status(false, app.ui.message)
    log('WARN', kind .. '_save', app.ui.message)
    return 'failed'
  end
  local hash = Util.hashString(text)
  r.text = text
  app.written[r.name] = hash
  app.writtenGen = app.writtenGen + 1
  -- setup proposé connu : ses tours serviront à la validation et à la calibration (§14.1) ; un autre
  -- setup proposé, ou une autre origine, rend caduque la validation du précédent
  if app.proposals[kind] ~= proposedSignature or app.proposalOrigins[kind] ~= d.signature
      or (app.proposalBuckets[kind] or 'sec') ~= bucket then
    Util.schedulerCancel(app.scheduler, 'validation_' .. kind)
    app.validations[kind] = nil
  end
  app.proposals[kind] = proposedSignature
  app.proposalOrigins[kind] = d.signature
  app.proposalBuckets[kind] = bucket
  -- dernier fichier enregistré, chargeable même après une nouvelle séance (résultats effacés)
  app.saved[kind] = { path = r.path, name = r.name, text = text, signature = proposedSignature, hash = hash,
    inputs = q.inputs, conditions = q.conditions, bucket = bucket, origin = d.signature, carId = d.car and d.car.id }
  rememberSetup(proposedSignature, p.known)
  app.ui.message = 'Setup ' .. spec.label .. ' enregistré : ' .. r.path .. ' (relu et identique). Le setup actuel n\'est pas modifié.'
    .. note
  q.saveCount = (q.saveCount or 0) + 1
  status(true, 'Enregistré : ' .. r.name .. (q.saveCount > 1 and (' (' .. q.saveCount .. ' fichiers pour ce calcul)') or '')
    .. note)
  log('INFO', kind .. '_save', app.ui.message)
  local saved = { file = r.name, gain = (p.view.timeCurrent or 0) - (p.view.timeProposed or 0), time = p.view.timeProposed }
  Store.put(app.store, storeKey('last', d, kind), saved, stamp())
  app.lastSaved = app.lastSaved or {}
  app.lastSaved[kind] = saved
  -- Un enregistrement manuel peut renommer un contenu strictement identique et déverrouillé.
  local m = app.memory[memoryGroup(kind) .. '|' .. bucket]
  local r2 = app.refines[kind]
  if r2 then
    for _, e in ipairs(r2.history) do
      local ref = e.group and app.memory[e.group .. '|' .. bucket]
      if e.signature == proposedSignature and e.text == text and (e.status == nil or e.status == 'validée')
          and not (ref and ref.locked) then
        e.file, e.path, e.hash, e.ownFile = r.name, r.path, hash, false
        if kind == 'quali' and e.status == 'validée' then validatedPut(r.name, hash, e.version, bucket) end
      end
    end
  end
  if m and not m.locked and m.signature == proposedSignature and m.text == text then
    m.file, m.path, m.hash = r.name, r.path, hash
    memoryPut(m)
    app.commitMemory(m)
  end
  return 'saved'
end

-- Chargement d'un setup enregistré dans la voiture (D8 amendé le 20/10/2026, décision de Vincent) :
-- seulement un fichier écrit par SetupLab (versions validées, essais, mémoire du circuit, copies « Avant chargement »),
-- au stand ou sur la grille avant le départ, voiture arrêtée, menu de setup ouvert, en un clic depuis la 1.5.3 (décision
-- de Vincent du 02/11/2026), après une copie de
-- sauvegarde du setup en cours quand elle sert ; le setup chargé est ensuite constaté section par section.
-- Gardes vérifiées au clic (requestLoad). Renvoie la raison d'un refus, ou nil.
local function loadBlocker(kind)
  if not app.settings.enabled then return 'application désactivée' end
  local okS, sim = Util.call(Util.get(host.ac, 'getSim'))
  -- gardes de l'image (en ligne, replay), pas seulement celles du contexte relu à 1 Hz
  if not okS or inertNow(sim) then return app.inert or 'séance en ligne ou replay' end
  if app.loadCheck then return 'vérification du chargement précédent en cours' end
  -- course en cours (demande de Vincent du 05/11/2026) : rien dans la voiture avant l'arrivée, arrêt au stand compris
  if raceRunning() then return 'course en cours : rien n\'est chargé avant l\'arrivée' end
  -- audit F04 (ET09) : séance relue à l'instant (le contexte ne l'est qu'à 1 Hz) : une course qui vient de partir bloque aussi
  if not raceSession() and Util.get(sim, 'raceSessionType') == K.sessionTypeRace and Util.get(sim, 'isSessionStarted') ~= false
      and not raceOver() then
    return 'course en cours : rien n\'est chargé avant l\'arrivée'
  end
  local saved = app.saved[kind]
  if not (saved and saved.text and saved.signature == app.proposals[kind]) then
    return 'enregistrer d\'abord le setup ' .. COMPUTE[kind].label
  end
  -- au stand, ou sur la grille avant le départ d'une course (09/11/2026)
  local ps = pitState()
  if not (ps.car and ps.place) then return 'voiture hors du stand' end
  if not ps.stopped then return 'voiture en mouvement' end
  if not ps.menu then
    return ps.grid and 'setup non modifiable maintenant : ouvrir le menu de setup sur la grille, avant le départ'
      or 'setup non modifiable maintenant : ouvrir le menu de setup au stand'
  end
  -- setup imposé : refus aussi quand l'état est illisible
  if Util.get(sim, 'fixedSetup') ~= false then return 'setup imposé par la session (ou état illisible)' end
  local okI, carId = Util.call(Util.get(host.ac, 'getCarID'), 0)
  if not (okI and saved.carId and carId == saved.carId) then return 'voiture différente de celle du calcul' end
  return nil
end

app.loadBlocker = loadBlocker

local setupValues = Identity.values

-- Dossier des setups de la voiture et du circuit, lu au plus une fois par image (relecture du 02/11/2026 : huit lectures
-- par image, trois appels CSP chacune, onglet COURSE ouvert).
local function folderNow()
  local f = app.folderNow
  if f and f.frame == app.frameNo then return f.folder end
  local folder = Exporter.targetFolder(host)
  app.folderNow = { frame = app.frameNo, folder = folder }
  return folder
end

-- Clé des fichiers écrits par SetupLab : compteur de leurs changements (écriture, renommage avec meilleur tour, Corbeille),
-- sans parcourir tous les noms à chaque appel (plusieurs fois par image en séance de course).
local function writtenKey()
  return app.writtenGen
end

local function carStopped()
  return pitState().stopped
end

-- Fichiers explicitement validés pour cette voiture, ce tracé et cet état de piste.
-- Lecture étalée au stand. Le clic de départ contrôle à nouveau le fichier et la voiture.
local function qualiFiles()
  local d = app.discovery
  local s = app.qualiScan
  local bucket = app.wet.state
  if d == nil then return (s and s.bucket == bucket and s.list) or {} end
  if not (d.setup and type(d.setup.spinners) == 'table' and #d.setup.spinners > 0) then return {} end
  -- Une liste sans aucun candidat ne requiert aucun accès au dossier tant qu'elle est à jour.
  if s and s.done and s.known == 0 and s.discovery == d and s.bucket == bucket and s.generation == writtenKey()
    and app.now >= s.at and app.now - s.at < K.memoryRecheck then return s.list end
  local folder = folderNow()
  if folder == nil then return {} end
  if s == nil or s.folder ~= folder or s.bucket ~= bucket then
    s = { folder = folder, bucket = bucket, list = {}, known = 0 }
    app.qualiScan = s
  end
  local generation = writtenKey()
  if s.done and s.discovery == d and s.generation == generation
    and app.now >= s.at and app.now - s.at < K.memoryRecheck then return s.list end
  if not carStopped() then return s.list end
  local scan = s.scan
  if not (scan and scan.discovery == d and scan.generation == generation) then
    local candidates = app.Files.qualifications(app.memory, validatedEntries(d), bucket, Config.fileWords)
    for i = #candidates, K.raceQualiFilesMax + 1, -1 do candidates[i] = nil end
    scan = { discovery = d, generation = generation, names = candidates, i = 1, list = {} }
    s.scan, s.known = scan, #candidates
  end
  if scan.frame ~= app.frameNo then
    scan.frame = app.frameNo
    local reads = 0
    while scan.i <= #scan.names and reads < K.raceQualiReadsPerFrame do
      local f = scan.names[scan.i]
      scan.i, reads = scan.i + 1, reads + 1
      local okL, text = Util.call(Util.get(host.io, 'load'), folder .. '/' .. f.file)
      -- audit F03 (CO05) : un fichier vide ou incomplet n'est pas un setup de qualification
      if okL and type(text) == 'string' and #text <= K.maxTextBytes and Util.hashString(text) == f.hash
          and app.setupProblem(text, d) == nil then
        scan.list[#scan.list + 1] = { file = f.file, version = f.version, hash = f.hash, bucket = bucket, text = text,
          family = select(2, fileSignatures(d, setupValues(text))) }
      end
    end
  end
  local list = {}
  for i, f in ipairs(scan.list) do list[i] = f end
  table.sort(list, function(x, y)
    if x.version ~= y.version then return x.version < y.version end
    return x.file < y.file
  end)
  if scan.i > #scan.names then
    s.list, s.discovery, s.generation, s.done, s.scan, s.at = list, d, generation, true, nil, app.now
  end
  return list
end
app.qualiFiles = qualiFiles
-- noms de setups de qualification connus dans le dossier (le verrou « qualification d'abord » n'attend pas leur lecture)
app.qualiKnown = function()
  local s = app.qualiScan
  return s and s.known or 0
end

-- Famille du setup dans la voiture (demande de Vincent du 02/11/2026 : setup chargé depuis le menu d'AC après la
-- découverte) : relue voiture arrêtée, au plus toutes les K.inCarFamilyEvery secondes ; en roulant, ou crans illisibles,
-- la dernière lue (sinon celle de la découverte) ; pendant une découverte, la dernière lue.
local function inCarFamily()
  local d = app.discovery
  local c = app.inCar
  if d == nil then return c and c.family or nil end
  if not (d.family and d.setup and type(d.setup.spinners) == 'table' and #d.setup.spinners > 0) then return nil end
  local known = c and c.discovery == d
  if known and math.abs(app.now - c.at) < K.inCarFamilyEvery then return c.family end
  local family = known and c.family or d.family
  local stopped = carStopped()
  if stopped then
    local _, live = liveSignature(true)
    family = live or family
  end
  app.inCar = { discovery = d, at = app.now, family = family, stopped = stopped }
  return family
end
app.inCarFamily = inCarFamily

-- Séance de course (constat de Vincent du 05/11/2026 : « il faut qu'il charge le setup actuel que l'utilisateur a chargé et
-- non pas sa référence à lui… l'utilisateur peut choisir n'importe quel setup, l'affinage en course sert à ça ») : un setup
-- chargé ou changé dans le menu de setup d'AC (voiture arrêtée) devient la base de l'affinage : nouvelle découverte dès
-- qu'il est stable (K.setupWatchStable), sans calcul ni chargement en cours. Carburant et répartition de freinage exclus
-- (famille du setup). Hors séance de course, rien ne change.
local function raceSetupWatch()
  if not raceIn() or app.inert or app.discoveryState ~= 'done' or app.loadCheck then
    app.setupWatch = nil
    return
  end
  local d = app.discovery
  if not (d and d.family) or not carStopped() or Util.schedulerBusy(app.scheduler) then return end
  local family = inCarFamily()
  if family == nil or family == d.family then
    app.setupWatch = nil
    return
  end
  local w = app.setupWatch
  if not (w and w.family == family) then
    app.setupWatch = { family = family, since = app.now }
    return
  end
  if app.now - w.since < K.setupWatchStable then return end
  app.setupWatch = nil
  app.ui.message = 'Setup changé dans le menu de setup : SetupLab le relit, l\'affinage de la course part de lui.'
  log('INFO', 'rediscover', 'Séance de course : setup changé dans le menu de setup, nouvelle découverte')
  startDiscovery()
end
app.raceSetupWatch = function()
  local ok, err = pcall(raceSetupWatch)
  if not ok then
    app.perf.errors = app.perf.errors + 1
    log('ERROR', 'setup_watch', err)
  end
end

-- Setup de qualification de SetupLab monté dans la voiture (reconnu par ses valeurs), ou nil.
local function qualiInCar(verify)
  local reference = raceReference()
  local files = not reference and qualiFiles()
  if files and #files == 0 then return nil end
  local family = inCarFamily()
  if not family then return nil end
  local live = verify and app.currentSetupText() or nil
  local cache = not verify and app.inCar
  local function matches(f)
    if not f or f.family ~= family or f.bucket ~= app.wet.state then return false end
    if not verify then
      if not (cache and cache.stopped) then return true end
      -- Deux versions peuvent avoir la même famille avec des aides ou des quantités d'essence différentes.
      -- Au stand, la mention « dans la voiture » suit la dernière lecture complète.
      if not cache.matches then
        cache.matches = {}
        cache.values = app.Loader.legal(host) and app.Loader.observe(host, app.currentSetupText()) or nil
      end
      if not (cache.values and f.text) then return false end
      if cache.matches[f.text] == nil then cache.matches[f.text] = Identity.equal(cache.values, Identity.parse(f.text)) end
      return cache.matches[f.text]
    end
    local path, text = Exporter.ownFile(host, f.file, f.hash)
    return path and text == f.text and app.Loader.ready(host, live, text)
  end
  -- Une référence déjà relue reste utilisable en piste sans lancer de balayage du dossier.
  if matches(reference) then return reference end
  for _, f in ipairs(files or qualiFiles()) do if f ~= reference and matches(f) then return f end end
  return nil
end
app.qualiInCar = qualiInCar

-- Même lecteur à l'import, à la validation, à la restauration et au dernier contrôle avant chargement.
function app.setupProblem(text, d)
  local why = Identity.check(text, d or app.discovery)
  return why
end

-- ---------------------------------------------------------------------------
-- Fichiers de SetupLab rangés (décision de Vincent du 22/10/2026 : « à partir du moment où on a validé la V1 ou
-- la V2 ou la V3, il faut qu'il ne reste que les fichiers V1, V2, V3, pas les intermédiaires » ; « le meilleur
-- temps réel qui a été effectué avec ce setup », qualification seulement). Seuls des fichiers que SetupLab a
-- écrits, prouvés par leur nom et l'empreinte de leur contenu, intacts : jamais vos fichiers, jamais un fichier
-- gardé (référence de la mémoire, figée ou non, versions validées, setup à charger). Corbeille de Windows
-- (io.recycle à partir de CSP 0.3) et renommage (io.move, jamais d'écrasement) : un fichier
-- par image, voiture arrêtée, aucun chargement en cours (jamais d'à-coup en roulant).
-- ---------------------------------------------------------------------------

-- Fichiers gardés de ce circuit : référence de la mémoire, versions validées de l'affinage et référence
-- qu'elles ont remplacée ; kindFilter : 'quali' ou 'race' (tous sinon).
local function keptFiles(kindFilter)
  local list, seen = {}, {}
  local function add(rec, kind)
    if rec and rec.file and rec.text and rec.hash and not seen[rec.file] and app.written[rec.file] == rec.hash
        and (kindFilter == nil or kind == kindFilter) then
      seen[rec.file] = true
      list[#list + 1] = { name = rec.file, text = rec.text, hash = rec.hash, family = rec.family, bucket = rec.bucket,
        kind = kind }
    end
  end
  for _, m in pairs(app.memory) do
    if not m.problem then add(m, m.group == 'course' and 'race' or 'quali') end
  end
  for _, r in pairs(app.refines) do
    for _, e in ipairs(r.history) do
      if e.version and e.status == 'validée' then
        add(e, r.kind)
        if e.replaced then add(e.replaced, e.replaced.group == 'course' and 'race' or 'quali') end
      end
    end
  end
  return list
end

local function isKept(name)
  for _, f in ipairs(keptFiles()) do
    if f.name == name then return true end
  end
  return false
end

-- Les données de télémétrie peuvent être regroupées par famille. Les fichiers restent comparés intégralement.

local function queueFileOp(op)
  if op.op == 'corbeille' and not Exporter.hasBin(host) then
    app.filesNote = 'Rangement désactivé sur cette version de CSP. Les fichiers restent en place.'
    return
  end
  -- audit F05 : chaque rangement garde le dossier (voiture et circuit) où il a été décidé ; vérifié au moment d'agir
  op.folder = op.folder or Exporter.targetFolder(host)
  op.context = app.contextKey
  if op.folder == nil or op.context == nil then return end
  for _, o in ipairs(app.fileOps) do
    if o.op == op.op and o.name == op.name and o.folder == op.folder then
      if op.time and (o.time == nil or op.time < o.time) then o.time = op.time end
      return
    end
  end
  if #app.fileOps < K.fileOpsMax then app.fileOps[#app.fileOps + 1] = op end
end

-- Validation : les copies « Avant chargement » de ce lancement identiques à un fichier gardé partent à la
-- Corbeille ; une copie qui contient autre chose (vos retouches non enregistrées) reste.
local function queueBackupCleanup()
  app.Files.queueDuplicates(app, Exporter.targetFolder(host), keptFiles(), queueFileOp)
end

-- Meilleur tour réel dans le nom des fichiers gardés de tour rapide de la même famille de setup et du même état
-- de piste, quand il bat le temps déjà dans le nom (renommés voiture arrêtée).
-- Temps d'AC (09/11/2026) : le meilleur tour compté par AC avec ce setup, comme « votre meilleur » à l'écran.
local function queueBestRename(lap)
  if not (app.Memory.comparable(lap) and lap.acValid and lap.family) then return end
  local f = app.recorder.laps.family[Recorder.bestKey(lap.family, lap.bucket)]
  local best = f and minTime(app.Memory.best(f), f.best)
  if not (Util.isFinite(best) and best > 0) then return end
  for _, k in ipairs(keptFiles('quali')) do
    if k.family == lap.family and (k.bucket or 'sec') == lap.bucket then
      local named = Util.lapFromFileName(k.name)
      if named == nil or best < named - K.lapTimeEps then
        queueFileOp({ op = 'nom', name = k.name, hash = k.hash, time = best, expected = k.text })
      end
    end
  end
end
app.queueBestRename, app.queueFileOp, app.setupValues = queueBestRename, queueFileOp, setupValues

-- Un fichier parti à la Corbeille : plus rien ne le désigne.
function app.forgetValidation(name, hash)
  for _, v in ipairs(validatedEntries()) do
    if v.file == name and (hash == nil or v.hash == hash) then Store.remove(app.store, v.key) end
  end
  app.qualiScan = nil
end

local function forgetFile(name)
  app.written[name] = nil; app.writtenGen = app.writtenGen + 1
  app.forgetValidation(name)
  for i = #app.backups, 1, -1 do
    if app.backups[i].name == name then table.remove(app.backups, i) end
  end
  for _, r in pairs(app.refines) do
    for _, e in ipairs(r.history) do
      if e.file == name then e.file, e.path = nil, nil end
    end
  end
  for kind, last in pairs(app.lastSaved or {}) do
    if last and last.file == name then
      app.lastSaved[kind] = nil
      local key = storeKey('last', app.discovery, kind)
      if key then Store.remove(app.store, key) end
    end
  end
  for path in pairs(app.memoryFiles) do
    if path:sub(-#name - 1) == '/' .. name then app.memoryFiles[path] = nil end
  end
end

-- Un fichier renommé : tout ce qui le désignait suit (versions, mémoire, setup à charger, setup chargé).
local function followRename(old, new, path)
  app.written[new], app.written[old] = app.written[old], nil; app.writtenGen = app.writtenGen + 1
  for _, v in ipairs(validatedEntries()) do
    if v.file == old then
      Store.put(app.store, v.key, { file = new, hash = v.hash, version = v.version, wet = v.wet }, stamp())
    end
  end
  local function move(rec)
    if rec and rec.file == old then rec.file, rec.path = new, path end
  end
  for _, r in pairs(app.refines) do
    for _, e in ipairs(r.history) do
      move(e)
      move(e.replaced)
      move(e.before)
    end
  end
  for _, m in pairs(app.memory) do
    if m.file == old then
      move(m)
      memoryPut(m)
    end
  end
  for _, saved in pairs(app.saved) do
    if saved.name == old then saved.name, saved.path = new, path end
  end
  for _, loaded in pairs(app.loaded) do
    if loaded.name == old then loaded.name = new end
  end
  for kind, last in pairs(app.lastSaved or {}) do
    if last and last.file == old then
      last.file = new
      local key = storeKey('last', app.discovery, kind)
      if key then Store.put(app.store, key, last, stamp()) end
    end
  end
  for oldPath, cached in pairs(app.memoryFiles) do
    if oldPath:sub(-#old - 1) == '/' .. old then
      app.memoryFiles[oldPath] = nil
      app.memoryFiles[path] = cached
      break
    end
  end
end

local function runFileOp(op)
  if op.context ~= app.contextKey or op.folder == nil or op.folder ~= Exporter.targetFolder(host) then
    log('INFO', 'files', tostring(op.name) .. ' : rangement abandonné (autre voiture ou autre circuit).')
    return
  end
  for _, m in pairs(app.memory) do
    if m.locked and m.file and m.file:lower() == op.name:lower() then return end
  end
  -- Dernier contrôle des références et des copies juste avant l'opération.
  if op.op == 'corbeille' then
    -- seulement un fichier écrit par SetupLab pendant ce lancement (version, copie de sauvegarde), même empreinte
    local backup = app.Files.isBackup(app, op.folder, op.name, op.hash)
    local own = app.written[op.name] ~= nil and app.written[op.name] == op.hash
    if op.dupOf and not backup or not op.dupOf and (backup or not own) then return end
    for _, saved in pairs(app.saved) do if saved.name == op.name then return end end
    if isKept(op.name) then return end
    if backup then
      if not isKept(op.dupOf) or op.dupOf:lower() == op.name:lower() then return end
      local path, dup = Exporter.ownFile(host, op.dupOf, app.written[op.dupOf])
      if not path or dup ~= backup.text or app.setupProblem(dup) then return end
    end
    local w = Exporter.recycleOwn(host, op.name, op.hash, backup and backup.text or op.expected, op.dupOf)
    if not w.ok then
      log('INFO', 'files', op.name .. ' laissé tel quel : ' .. tostring(w.reason) .. '.')
      return
    end
    if op.loadedTrial then op.loadedTrial.recycled = true end
    forgetFile(op.name)
    app.filesNote = 'Rangé : ' .. op.name .. ' à la Corbeille (' .. tostring(op.why) .. ').'
  else
    local base = isKept(op.name) and Util.withLapTime(op.name, op.time)
    if not base then return end
    local w = Exporter.renameOwn(host, op.name, op.hash, base, op.expected)
    if not w.ok then
      log('INFO', 'files', op.name .. ' non renommé : ' .. tostring(w.reason) .. '.')
      return
    end
    followRename(op.name, w.name, w.path)
    app.filesNote = 'Renommé avec votre meilleur tour : ' .. w.name .. '.'
  end
  log('INFO', 'files', app.filesNote)
end

-- À chaque image : un rangement au plus, voiture arrêtée, sans chargement en cours.
local function fileOpsTick()
  if #app.fileOps == 0 or app.inert or app.loadCheck or app.perf.skipNext or not carStopped() then return end
  runFileOp(table.remove(app.fileOps, 1))
end
app.fileOpsTick = fileOpsTick

-- Mémoire du circuit relue à chaque découverte (nouvelle séance, voiture ou circuit) : chaque fichier est
-- relu et comparé à son empreinte ; absent ou modifié : dit, jamais chargé. Sans clé stockable (identifiants
-- refusés) : la mémoire de la séance reste telle quelle. Un fichier est relu au plus toutes les
-- K.memoryRecheck secondes (sur la DTM, une découverte par calcul : six fichiers relus à chaque fois
-- coûteraient ~2 ms sur l'image de fin de découverte) ; le chargement, lui, revérifie toujours le contenu
-- exact (Exporter.loadBlocker).
-- mode : true au retour de la découverte (dans sa tranche de calcul), 'step' pour la relecture étalée (app.update),
-- nil pour une relecture immédiate et complète (après un enregistrement, un chargement…)
local function refreshMemory(mode)
  local d = app.discovery
  if not (d and d.setup) then return end
  local folder = Exporter.targetFolder(host)
  -- audit P03 (21/12/2026) : plus de K.memoryReadsInSlice fichiers à relire au retour de la découverte : la relecture est
  -- étalée sur les images suivantes, hors tranche, au plus K.memoryReadsInSlice fichiers par image (gardés dans le cache
  -- app.memoryFiles) ; la mémoire n'est reconstruite qu'une fois tout relu (jamais une mémoire à moitié relue)
  local function readsDue(quota)
    local due = 0
    for _, g in ipairs(Config.memoryGroups) do
      for _, bucket in ipairs({ 'sec', 'pluie' }) do
        local key = storeKey('mem', d, g.key, bucket)
        local e = key and app.store.entries[key]
        local path = e and e.file and e.hash and (folder .. '/' .. e.file)
        local cached = path and app.memoryFiles[path]
        if path and not (cached and cached.hash == e.hash and app.now >= cached.at and app.now - cached.at < K.memoryRecheck)
            and not (app.memoryTried and app.memoryTried[path]) then
          if quota > 0 then
            quota = quota - 1
            app.memoryTried = app.memoryTried or {}
            app.memoryTried[path] = true
            local ok, text = Util.call(Util.get(host.io, 'load'), path)
            if ok and type(text) == 'string' and Util.hashString(text) == e.hash then
              local signature, family = fileSignatures(d, setupValues(text))
              app.memoryFiles[path] = { hash = e.hash, text = text, signature = signature, family = family, at = app.now }
            end
          else
            due = due + 1
          end
        end
      end
    end
    return due
  end
  if mode and folder then
    if mode == true then app.memoryTried = nil end
    local due = readsDue(mode == 'step' and K.memoryReadsInSlice or 0)
    if due > (mode == true and K.memoryReadsInSlice or 0) then
      app.memoryDue = true
      return
    end
  end
  app.memoryDue, app.memoryTried = nil, nil
  for _, g in ipairs(Config.memoryGroups) do
    for _, bucket in ipairs({ 'sec', 'pluie' }) do
      local key = storeKey('mem', d, g.key, bucket)
      local e = key and Store.get(app.store, key, stamp())
      if e and e.file and e.hash then
        local m = { group = g.key, bucket = bucket, carId = d.car and d.car.id }
        for _, name in ipairs(MEM_FIELDS) do m[name] = e[name] end
        m.locked = e.locked == true
        -- validé avant la 1.5.9 (sans « best ») : le temps du nom du fichier, écrit par SetupLab depuis un de vos tours
        -- reprise d'un fichier retouché (audit C03) : le temps de son nom n'est plus le sien
        if m.best == nil and g.key ~= 'course' and not m.noname then m.best = Util.lapFromFileName(e.file) end
        local path = folder and (folder .. '/' .. e.file)
        local cached = path and app.memoryFiles[path]
        local ok, text = false, nil
        local recent = cached and cached.hash == e.hash and app.now >= cached.at and app.now - cached.at < K.memoryRecheck
        if recent then
          ok, text = true, cached.text
        elseif path then
          ok, text = Util.call(Util.get(host.io, 'load'), path)
          if not m.locked and not (ok and type(text) == 'string') then
            local renamed, renamedText = findRenamed(folder, e.file, e.hash)
            if renamed then
              log('INFO', 'memory', 'Fichier de la mémoire retrouvé sous son nouveau nom : ' .. renamed)
              e.file, m.file, m.adopted = renamed, renamed, true
              path, ok, text = folder .. '/' .. renamed, true, renamedText
            end
          end
        end
        local h = (ok and type(text) == 'string') and Util.hashString(text) or nil
        -- réenregistré depuis le menu d'AC aux mêmes réglages (2.0.3) : même référence, nouvelle empreinte gardée
        if h and not m.locked and h ~= e.hash and e.vhash and not app.setupProblem(text, d)
            and app.valuesHash(text) == e.vhash then
          log('INFO', 'memory', 'Fichier de la mémoire réenregistré aux mêmes réglages : ' .. tostring(e.file))
          e.hash, m.hash, m.adopted = h, h, true
        end
        if folder == nil then
          m.problem = 'dossier des setups inconnu'
        elseif not (ok and type(text) == 'string') then
          m.problem = 'fichier introuvable'
        elseif h ~= e.hash then
          -- réglages changés depuis la validation (avis de Vincent du 28/11/2026 : référence disparue sans un mot) : dit à
          -- l'étape Départ, qui propose de la reprendre telle qu'elle est (app.adoptMemory)
          m.problem = 'fichier modifié depuis sa validation'
          m.modified = { path = path, text = text, hash = h }
        elseif app.setupProblem(text, d) then
          m.problem = app.setupProblem(text, d)
        elseif cached and cached.text == text then
          -- audit P03 (PF02) : relu et identique : la date du cache repart (pas une relecture par appel après l'échéance)
          if not recent then cached.at = app.now end
          m.path, m.text, m.signature, m.family = path, text, cached.signature, cached.family
          if app.written[e.file] ~= e.hash then app.written[e.file] = e.hash; app.writtenGen = app.writtenGen + 1 end
        else
          m.path, m.text = path, text
          m.signature, m.family = fileSignatures(d, setupValues(text))
          if app.written[e.file] ~= e.hash then app.written[e.file] = e.hash; app.writtenGen = app.writtenGen + 1 end
          app.memoryFiles[path] = { hash = e.hash, text = text, signature = m.signature, family = m.family, at = app.now }
        end
        app.memory[g.key .. '|' .. bucket] = m
        -- validé avant la 2.0.3 : l'empreinte des réglages est gardée une fois
        if m.problem == nil and e.vhash == nil then m.adopted = true end
        if m.adopted and m.problem == nil then
          m.adopted = nil
          memoryPut(m)
        end
      elseif key then
        app.memory[g.key .. '|' .. bucket] = nil
      end
    end
  end
  -- versions de qualification validées lors d'un lancement précédent (1.5.3) : chargeables par SetupLab (D8 : fichiers
  -- écrits par lui) ; le chargement revérifie leur contenu exact (Exporter.loadBlocker)
  for _, v in ipairs(validatedEntries(d)) do
    if app.written[v.file] == nil then app.written[v.file] = v.hash; app.writtenGen = app.writtenGen + 1 end
  end
end
app.refreshMemory = refreshMemory

-- Empreinte des seules valeurs des réglages d'un setup (2.0.3) : sections et valeurs triées, en-tête et ordre ignorés.
function app.valuesHash(text)
  local d = app.discovery or app.lastDiscovery
  return Identity.valuesHash(text, d and d.car and d.car.id)
end

-- Référence modifiée depuis sa validation, reprise telle qu'elle est (avis de Vincent du 28/11/2026, choix « Dire +
-- reprendre quand même ») : son contenu actuel devient la référence. Renvoie true si elle est reprise.
function app.adoptMemory(kind, unlock)
  local m = app.memory[memoryGroup(kind) .. '|' .. app.wet.state]
  if not (m and m.modified) and kind ~= 'race' then m = app.memory['essai|' .. app.wet.state] end
  local mod = m and m.modified
  if not mod then return false end
  if m.locked and m ~= unlock then
    app.ui.message = 'Référence figée. Déverrouillez-la pour remplacer ses réglages.'
    return false
  end
  if not Exporter.intact(host, { file = m.file, path = mod.path, text = mod.text, hash = mod.hash }) then
    app.ui.message = 'Fichier modifié. Actualisez la mémoire du circuit.'
    return false
  end
  -- audit F03 (CO03) : un fichier vidé ou incomplet n'est pas repris ; la référence reste signalée
  local problem = app.setupProblem(mod.text)
  if problem then
    app.ui.message = 'Référence ' .. tostring(m.file) .. ' non reprise : ' .. problem .. '.'
    log('WARN', 'memory', app.ui.message)
    return false
  end
  m.path, m.text, m.hash, m.problem, m.modified, m.locked = mod.path, mod.text, mod.hash, nil, nil, false
  m.signature, m.family = fileSignatures(app.discovery, setupValues(mod.text))
  -- audit C03 (CO02) : d'autres réglages, d'autres mesures : meilleur tour, moyenne, gain et temps simulé de l'ancien
  -- contenu ne la suivent pas, ni le temps écrit dans son nom ; ses prochains tours les refont
  m.best, m.mean, m.laps, m.gain, m.time, m.noname = nil, nil, nil, nil, nil, true
  app.written[m.file] = m.hash; app.writtenGen = app.writtenGen + 1
  app.memoryFiles[mod.path] = { hash = m.hash, text = m.text, signature = m.signature, family = m.family, at = app.now }
  memoryPut(m)
  log('INFO', 'memory', 'Référence reprise telle qu\'elle est (modifiée depuis sa validation) : ' .. tostring(m.file))
  return true
end

-- Setup à charger d'un genre : un setup enregistré (version de l'affinage, setup de la mémoire). Tout change
-- ensemble (fichier, setup proposé, origine, état de piste) : le chargement et la validation (§14.1) restent
-- d'accord ; une autre cible annule la validation en cours.
local function setLoadTarget(kind, rec)
  if app.proposals[kind] ~= rec.signature then
    Util.schedulerCancel(app.scheduler, 'validation_' .. kind)
    app.validations[kind] = nil
  end
  local d = app.discovery or app.lastDiscovery
  app.saved[kind] = { path = rec.path, name = rec.file, text = rec.text, signature = rec.signature, hash = rec.hash,
    inputs = rec.inputs, conditions = rec.conditions,
    bucket = rec.bucket, origin = rec.origin, carId = rec.carId or (d and d.car and d.car.id) }
  app.proposals[kind], app.proposalOrigins[kind], app.proposalBuckets[kind] = rec.signature, rec.origin, rec.bucket
end

-- Un ancien chargement n'autorise à sauter la sauvegarde que si son fichier existe encore, intact.

-- Fichier écrit par SetupLab, intact, en enregistrement chargeable (setup d'avant un essai), ou nil (absent, modifié, à la
-- Corbeille).
local function ownRecord(name)
  local hash = name and app.written[name]
  local folder = hash and Exporter.targetFolder(host)
  if not folder then return nil end
  local ok, text = Util.call(Util.get(host.io, 'load'), folder .. '/' .. name)
  if not (ok and type(text) == 'string' and Util.hashString(text) == hash) then return nil end
  return { file = name, path = folder .. '/' .. name, text = text, hash = hash, signature = 'avant:' .. name }
end

-- Chargement en un clic (décision de Vincent du 02/11/2026, 1.5.3 : « est-ce qu'on a vraiment besoin de confirmation
-- de chargement ? ») : la fenêtre n'existe que sur l'écran de setup, au stand ; gardes, copie de sauvegarde du setup en
-- cours quand elle sert, ac.loadSetup, puis constat du setup chargé (loadTick). Un clic de plus pendant ce constat ne
-- recharge rien (il remplace le délai minimal des deux clics d'avant). where : endroit qui suit le chargement.
local function requestLoad(kind, where)
  local saved = app.saved[kind]
  -- loadBlocker : rien à charger, ou constat du chargement précédent en cours (le double clic ne recharge rien)
  local session = Datasource.readContext(host).conditionsKey
  local preset = kind == 'race' and Exporter.pitPreset(host)
  local why = loadBlocker(kind) or (not session and 'séance inconnue') or app.expired(kind, saved, true)
    or Exporter.loadBlocker(host, saved.path, saved.text, app.written)
    or app.setupProblem(saved.text)
  if why then
    app.ui.message = 'Chargement impossible : ' .. why .. '.'
    -- dit aussi sous le bouton (constat de Vincent du 22/10/2026 : le message du haut n'est pas vu)
    app.loadNote = { kind = kind, text = app.ui.message }
    -- état lu au refus, dans le journal (09/11/2026 : chargement sur la grille, à confirmer en jeu)
    local ps = pitState()
    log('INFO', 'load_refused', app.ui.message .. ' État : au stand ' .. tostring(ps.inPit) .. ', voie des stands '
      .. tostring(ps.pitlane) .. ', menu de setup ' .. tostring(ps.menu) .. ', séance commencée ' .. tostring(ps.started)
      .. ', séance de course ' .. tostring(raceSession()) .. ', vitesse ' .. (ps.kmh and Util.fmt(ps.kmh, 1) or '?') .. ' km/h')
    return
  end
  -- double clic : le même fichier redemandé aussitôt ne recharge rien (le constat peut finir en une image)
  local lastRequest = app.lastLoadRequest
  if lastRequest and lastRequest.path == saved.path and (app.frameNo or 0) - lastRequest.frame < K.loadRepeatFrames then
    app.ui.message = 'Chargement déjà demandé : ' .. tostring(saved.name) .. '.'
    return
  end
  app.lastLoadRequest = { path = saved.path, frame = app.frameNo or 0 }
  app.loadNote = nil
  app.loadWhere = where or 'result'
  local target = setupValues(saved.text)
  local prior, problem = app.observedSetup()
  if problem then
    app.ui.message = 'Chargement annulé : copie de sauvegarde du setup en cours impossible (' .. problem .. ').'
    app.loadNote = { kind = kind, text = app.ui.message }
    return
  end
  local already = app.Loader.ready(host, prior, saved.text)
  local backupRec, kept = app.Files.recoverable(app, prior, keptFiles(), ownRecord)
  local backupNote
  if backupRec then
    backupNote = (kept and 'setup précédent déjà enregistré : ' or 'setup précédent mis par SetupLab : ') .. backupRec.file
    app.backupsSkipped = (app.backupsSkipped or 0) + 1
  else
    local backup = Exporter.saveCopy(host, app.context and app.context.systemTime or 0, fileWords().backup, fileStamp(), prior)
    app.writeTest = backup
    if not backup.ok then
      app.ui.message = 'Chargement annulé : copie de sauvegarde du setup en cours impossible (' .. tostring(backup.reason) .. ').'
      log('WARN', 'load', app.ui.message)
      refreshCaps()
      return
    end
    backupRec = app.Files.backup(app, backup)
    backupNote = 'setup précédent sauvegardé : ' .. backup.name
  end
  local r = Exporter.loadIntoCar(host, saved.path, saved.text, app.written, function()
    local path, content = Exporter.ownFile(host, backupRec.file, backupRec.hash)
    if not path or content ~= prior or app.currentSetupText() ~= prior then return 'copie de sauvegarde non confirmée' end
    local ok, problem = app.Loader.observe(host, prior)
    if not ok then return problem end
    return loadBlocker(kind) or Exporter.replayBlocker(host)
      or (Datasource.readContext(host).conditionsKey ~= session and 'nouvelle séance' or nil)
  end)
  if not r.ok then
    -- issue de ac.loadSetup (capacité) seulement si la fonction a été appelée
    if r.called then app.loadTest = { ok = false, kind = kind, path = saved.path, reason = r.reason } end
    app.ui.message = 'Chargement impossible : ' .. tostring(r.reason) .. ' (' .. backupNote .. ').'
    app.loadNote = { kind = kind, text = app.ui.message }
    log('WARN', 'load', app.ui.message)
    refreshCaps()
    return
  end
  app.loadCheck = { kind = kind, path = saved.path, target = target, already = already, saved = saved,
    session = session, preset = preset,
    deadline = app.now + K.loadVerifySeconds, backup = backupNote, backupFile = backupRec }
  app.ui.message = 'Chargement demandé : vérification du setup en cours…'
  log('INFO', 'load', 'ac.loadSetup accepté : ' .. saved.path .. ' ; ' .. backupNote)
end

-- Vos retouches (décision de Vincent du 22/10/2026 : « s'il a calculé un setup, que je l'ai chargé et que je
-- reviens dans les stands et que je modifie un petit peu le setup, il faut qu'il le prenne en compte ») : à
-- chaque découverte, un cran différent du dernier setup chargé par SetupLab est une retouche du pilote ; il est
-- gardé (à sa valeur dans la voiture) par les calculs suivants de ce genre, jusqu'à « Libérer vos retouches ».
-- Le carburant n'en est pas une (K.signatureIgnored).
-- Seul le dernier setup chargé par SetupLab sert de référence (journal de Vincent du 02/11/2026, Imola : charger la v1
-- de course après la qualification faisait de chaque écart entre les deux une « retouche » de la qualification, gardée
-- par ses calculs suivants) ; les retouches des autres genres restent telles quelles.
-- Setup de SetupLab chargé depuis le menu d'AC (1.5.3, décision de Vincent du 02/11/2026) : la voiture a exactement un
-- fichier gardé et intact (référence de la mémoire, version validée) ; il devient le setup chargé de son genre, sans
-- retouches (ses écarts avec le setup chargé d'avant ne sont pas les vôtres). Renvoie vrai s'il est adopté.
local function adoptMenuLoad(d)
  if not d.family then return false end
  local live = nil
  for _, f in ipairs(keptFiles()) do
    if f.family == d.family then
      if live == nil then
        local text = app.currentSetupText()
        if text == nil then return false end
        live = setupValues(text)
      end
      local values = setupValues(f.text)
      if Identity.equal(live, values) and app.Loader.legal(host) and host.checkLive(live)
          and Exporter.ownFile(host, f.name, f.hash) then
        -- le dernier setup chargé par SetupLab : rien à adopter (detectPins libère les retouches revenues à sa valeur)
        local current = app.loaded[f.kind]
        if current and current.name == f.name and app.lastLoadKind == f.kind then return false end
        app.loaded[f.kind] = { values = values, name = f.name }
        app.lastLoadKind = f.kind
        local pins, kept, had = app.pins[f.kind] or {}, {}, false
        for name, pin in pairs(pins) do
          if pin.refused then kept[name] = pin else had = true end
        end
        app.pins[f.kind] = kept
        log('INFO', 'pins', 'Setup de SetupLab chargé depuis le menu d\'AC : ' .. f.name .. ' devient la référence'
          .. (had and ', retouches libérées' or '') .. '.')
        return true
      end
    end
  end
  return false
end

local function detectPins(d)
  if not (d and d.setup and d.space) then return end
  if adoptMenuLoad(d) then return end
  local kind = app.lastLoadKind
  local loaded = kind and app.loaded[kind]
  local pins = kind and app.pins[kind]
  if not (loaded and pins) then return end
  for _, sp in ipairs(d.setup.spinners) do
    if d.space.members[sp.name] and not K.signatureIgnored[sp.name] then
      local want = loaded.values[sp.name]
      local pin = pins[sp.name]
      if pin and not pin.refused and type(want) == 'number' and type(pin.from) == 'number'
          and math.abs(sp.value - pin.from) <= K.setupValueTol and math.abs(want - pin.from) <= K.setupValueTol then
        -- retouche revenue à la main à sa valeur d'origine, celle du setup chargé : libérée (une version calculée qui garde
        -- la retouche a la valeur retouchée : elle reste gardée)
        pins[sp.name] = nil
        log('INFO', 'pins', 'Retouche libérée (' .. kind .. ') : ' .. sp.name .. ' revenu à ' .. tostring(want))
      elseif pin then
        pin.value = sp.value
      elseif type(want) == 'number' and math.abs(sp.value - want) > K.setupValueTol then
        pins[sp.name] = { value = sp.value, from = want }
        log('INFO', 'pins', 'Retouche gardée (' .. kind .. ') : ' .. sp.name .. ' ' .. tostring(want) .. ' -> ' .. tostring(sp.value))
      end
    end
  end
  local tyres, pin = loaded.values.TYRES, pins.TYRES
  if type(tyres) == 'number' and d.compoundIndex then
    if pin == nil and tyres ~= d.compoundIndex then
      pins.TYRES = { value = d.compoundIndex, from = tyres }
    elseif pin and not pin.refused then
      -- relecture du 16/11/2026 : revenu au composé d'origine, celui du setup chargé, la retouche restait et imposait
      -- l'ancien choix ; une version qui garde votre composé le garde
      if d.compoundIndex == pin.from and tyres == pin.from then
        pins.TYRES = nil
        log('INFO', 'pins', 'Retouche libérée (' .. kind .. ') : TYRES revenu à ' .. tostring(tyres))
      else
        pin.value = d.compoundIndex
      end
    end
  end
end
app.detectPins = detectPins

-- État du stand pour le chargement, montré à côté du bouton « Charger » : au stand, voiture arrêtée, menu de
-- setup ouvert (lu seulement s'il y a un setup à charger).
local function loadReadiness()
  local any = next(app.saved) ~= nil
  for _, m in pairs(app.memory) do any = any or m.text ~= nil end
  if not any then
    app.loadReady = nil
    return
  end
  local ps = pitState()
  app.loadReady = { pit = ps.place, grid = ps.grid, stopped = ps.stopped, menu = ps.menu }
end

-- Stratégie d'arrêt posée après un chargement de course : ce qui a changé, dit au pilote, une phrase par constat
-- (relecture du 02/11/2026 : refus du jeu, gomme absente du menu, relecture différente ; roues nommées). Renvoie la note
-- et ok (tout posé et relu).
local PIT_WHEEL = { PRESSURE_LF = 'LF', PRESSURE_RF = 'RF', PRESSURE_LR = 'LR', PRESSURE_RR = 'RR' }
local function pitStrategyNote(res, why, file)
  file = tostring(file or '?')
  if res == nil then return 'Stratégie d\'arrêt non mise à jour : ' .. tostring(why) .. '.', false end
  local d = app.discovery
  local function compoundName(index)
    local slot = d and d.carBase and CarModel.compoundSlot(d.carBase, index)
    local c = slot and d.carBase.compounds[slot]
    return c and tostring(c.short or c.name) or ('n° ' .. Util.fmt(index, 0))
  end
  local pressures, compound, unchecked, refused = {}, nil, {}, {}
  for _, v in ipairs(res.done) do
    if v.checked then
      if v.kind == 'pressure' then pressures[#pressures + 1] = (PIT_WHEEL[v.name] or v.name) .. ' ' .. Util.fmt(v.read, 0) end
      if v.kind == 'compound' and v.read >= 0 then compound = compoundName(v.read) end
    else
      local read = Util.isFinite(v.read) and Util.fmt(v.read, 0) or '?'
      unchecked[#unchecked + 1] = (PIT_WHEEL[v.name] or v.name) .. ' ' .. Util.fmt(v.requested, 0) .. ' › ' .. read
    end
  end
  for _, v in ipairs(res.refused) do refused[#refused + 1] = tostring(v.name) end
  local p = table.concat(pressures, ', ')
  local text
  if not res.ok and #res.done > 0 then
    text = 'Stratégie d\'arrêt incomplète pour ' .. file .. '.'
    if compound then text = text .. ' Pneus : ' .. compound .. '.' end
    if #pressures > 0 then text = text .. ' Pressions : ' .. p .. '.' end
  elseif compound and #pressures > 0 then
    text = 'Stratégie d\'arrêt (preset sélectionné) mise à jour pour ' .. file .. ' : pneus ' .. compound
      .. ' (changement de pneus prévu à l\'arrêt), pressions ' .. p .. '.'
  elseif #pressures > 0 then
    text = 'Stratégie d\'arrêt (preset sélectionné) mise à jour pour ' .. file .. ' : pressions ' .. p .. '.'
  elseif compound then
    text = 'Stratégie d\'arrêt (preset sélectionné) mise à jour pour ' .. file .. ' : pneus ' .. compound
      .. ' (changement de pneus prévu à l\'arrêt).'
  elseif #refused > 0 then
    text = 'Stratégie d\'arrêt non mise à jour pour ' .. file .. ' : refusée par le jeu (' .. table.concat(refused, ', ') .. ').'
  else
    text = 'Stratégie d\'arrêt non mise à jour pour ' .. file .. ' : aucun réglage de pression ou de pneus modifiable dans le '
      .. 'menu d\'arrêt.'
  end
  if #refused > 0 and #res.done > 0 then text = text .. ' Refusé par le jeu : ' .. table.concat(refused, ', ') .. '.' end
  for _, v in ipairs(res.skipped) do
    if v.unavailable then
      text = text .. ' Pneus non posés : gomme ' .. compoundName(v.value) .. ' absente du menu d\'arrêt.'
    else
      local state = v.locked and 'verrouillé' or (v.missing and 'absent' or (v.interrupted and 'interrompu' or 'illisible'))
      unchecked[#unchecked + 1] = (PIT_WHEEL[v.name] or v.name) .. ' (' .. state .. ')'
    end
  end
  if #unchecked > 0 then text = text .. ' À vérifier dans le menu d\'arrêt : ' .. table.concat(unchecked, ', ') .. '.' end
  return text, res.ok
end

-- Stratégie d'arrêt d'un setup de course chargé par SetupLab, valeurs constatées dans la voiture (chargement vérifié, ou
-- setup déjà en place) : note sur sa ligne dans l'onglet COURSE et dans le rapport J0 ; avertissement au journal sinon.
-- Changement de gomme obligatoire (règle d'AdvancedIA en marche, 1.5.12, décision de Vincent du 12/11/2026) : le preset
-- d'arrêt prend le meilleur composé permis différent du composé monté (comparaison du dernier calcul de course, sinon
-- ordre des composés de la voiture). Renvoie les valeurs à écrire (copie si le composé change).
function app.companionPitTarget(target)
  if not app.companionUsing then return target end
  local rules = app.Companion.rules(app.companion)
  if not (rules and rules.compoundChange) or type(target.TYRES) ~= 'number' then return target end
  local q = app.race
  local comparison = q and q.state == 'done' and q.result and q.result.compound and q.result.compound.comparison or nil
  local indices, d = {}, app.discovery
  for _, c in ipairs(d and d.carBase and d.carBase.compounds or {}) do
    if app.wet.state == 'pluie' or not CarModel.isWetCompound(c) then indices[#indices + 1] = c.index end
  end
  local pick = app.Companion.pitCompound(target.TYRES, rules.allowed, comparison, indices)
  local copy = {}
  if pick == nil then
    local warning = 'Changement de gomme obligatoire (AdvancedIA) : aucun autre composé permis'
    log('WARN', 'pit', warning)
    for k, v in pairs(target) do if k ~= 'TYRES' then copy[k] = v end end
    return copy, warning
  end
  for k, v in pairs(target) do copy[k] = v end
  copy.TYRES = pick
  log('INFO', 'pit', 'Changement de gomme obligatoire (AdvancedIA) : composé ' .. tostring(app.compoundShort(pick) or pick)
    .. ' dans le preset d\'arrêt')
  return copy
end

local function applyPit(check)
  if check.kind ~= 'race' then return end
  local file = tostring(check.path):match('[^/\\]+$')
  local ps = pitState()
  local res, why, warning
  if not ps.place then
    why = 'voiture hors du stand'
  elseif not ps.stopped or raceRunning() then
    why = 'voiture en mouvement'
  else
    local target
    target, warning = app.companionPitTarget(check.target)
    local generation = app.sessionGen
    res, why = Exporter.applyPitStrategy(host, target, check.preset, function()
      local current = Datasource.readContext(host)
      if not current.ok or current.key ~= app.contextKey or check.session ~= current.conditionsKey then return false end
      local now = pitState()
      return generation == app.sessionGen and now.place and now.stopped and not raceRunning()
    end)
    if res and warning then res.ok = false end
  end
  app.pitCompoundSet = nil
  for _, e in ipairs(res and res.done or {}) do
    if e.checked and e.kind == 'compound' then app.pitCompoundSet = e.read end
  end
  local note, ok = pitStrategyNote(res, why, file)
  if warning then note = note .. ' ' .. warning .. '.' end
  app.pitStrategy = { result = res, reason = why, note = note, ok = ok, seen = res and res.seen,
    file = file, preset = check.preset }
  log(ok and 'INFO' or 'WARN', 'pit', note .. ((res and #res.seen > 0) and (' Menu d\'arrêt : ' .. table.concat(res.seen, ', '))
    or ''))
end

-- À chaque image affichée (et dans la boucle de calcul, fenêtres fermées) : constat du setup chargé.
local function loadTick()
  local check = app.loadCheck
  if check == nil then return end
  local label = COMPUTE[check.kind].label
  local why = Exporter.replayBlocker(host) or app.expired(check.kind, check.saved, true)
  if not why and (check.interrupted or check.session ~= Datasource.readContext(host).conditionsKey) then
    why = 'nouvelle séance'
  end
  if why or not Exporter.targetFolder(host) then
    app.finishLoad(check, false)
    app.loadTest = { ok = false, kind = check.kind, path = check.path, reason = why or 'voiture ou circuit différent' }
    app.ui.message = 'Chargement impossible : ' .. app.loadTest.reason .. '.'
    app.loadNote = { kind = check.kind, text = app.ui.message }
    return
  end
  local same, section, state = app.Loader.verify(host, app.currentSetupText(), check.target)
  if check.state ~= state and (state == 'validating' or state == 'unknown') then
    app.ui.message = app.Loader.waiting({ state = state })
  end
  check.state = state
  if same and check.saved then
    local path, text = Exporter.ownFile(host, check.saved.name, check.saved.hash)
    if path ~= check.path or text ~= check.saved.text then
      app.finishLoad(check, false)
      local problem = 'Fichier modifié. Actualisez la mémoire du circuit.'
      app.loadTest = { ok = false, kind = check.kind, path = check.path, reason = problem }
      app.ui.message = 'Chargement non confirmé. ' .. problem
      app.loadNote = { kind = check.kind, text = app.ui.message }
      return
    end
  end
  if same then
    app.finishLoad(check, true)
    -- setup chargé (ou déjà en place, valeurs constatées) : vos retouches se mesurent à partir de lui (celles d'avant
    -- restent gardées) ; setup de course : le preset d'arrêt rapide sélectionné prend ses pressions et son composé
    -- (demande de Vincent du 02/11/2026 : « dans le pit-stop stratégie c'est resté à 17 »)
    app.loaded[check.kind] = { values = check.target, name = check.path:match('[^/\\]+$') }
    app.lastLoadKind = check.kind
    -- vos retouches que ce setup n'a pas gardées (il change le réglage) : remplacées par lui, donc libérées ; les réglages
    -- refusés restent gardés
    for name, pin in pairs(app.pins[check.kind] or {}) do
      local v = check.target[name]
      if not pin.refused and type(v) == 'number' and type(pin.value) == 'number' and math.abs(v - pin.value) > K.setupValueTol then
        app.pins[check.kind][name] = nil
      end
    end
    applyPit(check)
    local s = app.start[check.kind]
    if s and not s.ready and s.text and Identity.equal(setupValues(s.text), check.target) then s.ready = true end
    if check.already then
      app.loadTest = { ok = false, kind = check.kind, path = check.path,
        reason = 'non concluant : le setup en cours était déjà celui du fichier' }
      app.ui.message = 'Setup ' .. label .. ' en place, mais le chargement n\'est pas constaté : la voiture avait déjà ce '
        .. 'setup (' .. check.backup .. ').'
    else
      app.loadTest = { ok = true, kind = check.kind, path = check.path }
      app.loadVerified = app.loadTest
      -- audit F02 : la famille lue dans la voiture (cache de K.inCarFamilyEvery) est relue après un chargement constaté
      app.inCar = nil
      app.loadSeq = (app.loadSeq or 0) + 1
      app.ui.message = 'Setup ' .. label .. ' chargé et vérifié dans la voiture (' .. check.backup
        .. '). Le prochain calcul relancera la découverte sur ce setup ; ses tours servent à la validation.'
    end
    -- affinage de ce genre (actif ou non) : version dans la voiture ; l'essai chargé part à la Corbeille (1.5.3, décision
    -- de Vincent du 02/11/2026 : « on n'enregistre que ce qui est validé »), le setup d'avant est noté pour « Recommencer »
    local r = app.refines[check.kind]
    local saved = check.saved
    if r then
      r.driven = nil
      for _, entry in ipairs(r.history) do
        local loaded = entry.trial or entry
        if entry.version and not entry.expired and entry.status ~= 'écartée' and saved
          and loaded.text == saved.text and loaded.signature == saved.signature then
          r.driven = entry.version
          entry.trialInCar = nil
          entry.before = entry.before or check.backupFile
          local trial = entry.trial
          if trial and trial.path == check.path and app.written[trial.file] == trial.hash then
            entry.before = check.backupFile or entry.before
            if app.saved[check.kind] == saved then app.saved[check.kind] = nil end
            queueFileOp({ op = 'corbeille', name = trial.file, hash = trial.hash, expected = trial.text,
              loadedTrial = trial, why = 'essai de v' .. entry.version .. ' chargé dans la voiture' })
          end
        end
      end
      -- setup changé : nouvelle découverte tout de suite, voiture au stand ; tours comptés de nouveau avec lui
      if r.active and r == app.refine and not check.already then
        r.needsDiscovery, r.laps, r.lapSignature, r.due, r.nextAt = true, 0, nil, true, nil
        app.Memory.resetMinimum(r, app.wet.state)
        app.ui.message = app.ui.message .. ' Affinage : nouvelle découverte au stand.'
      end
    end
    log('INFO', 'load', app.ui.message)
    refreshCaps()
    return
  end
  -- horloge revenue en arrière (séance recommencée) : échéance remise à partir de maintenant
  if check.deadline > app.now + K.loadVerifySeconds then check.deadline = app.now + K.loadVerifySeconds end
  if state == 'mismatch' and app.now >= check.deadline then
    local names = app.Loader.adoptScriptItems(host, app.currentSetupText(), check.target)
    if names then
      check.deadline = app.now + K.loadVerifySeconds
      log('INFO', 'load_script', 'Réglages changés par le script de la voiture après le chargement, ignorés : '
        .. table.concat(names, ', ', 1, math.min(#names, 4)) .. (#names > 4 and ('… (' .. #names .. ')') or ''))
      return
    end
  end
  if state == 'illegal' or app.now >= check.deadline then
    app.finishLoad(check, false)
    app.loadTest = { ok = false, kind = check.kind, path = check.path,
      reason = 'écart : setup en cours différent du fichier chargé (' .. tostring(section or 'setup illisible') .. ')' }
    app.ui.message = 'Écart : le jeu a accepté le chargement, mais le setup en cours diffère du setup ' .. label .. ' ('
      .. tostring(section or 'setup illisible') .. ') : vérifier dans le menu de setup (' .. check.backup .. ').'
    if state == 'unknown' or state == 'validating' or state == 'illegal' or state == 'aid' then
      local cause = state == 'unknown' and 'valeur non observable' or (section or 'setup illisible')
      if state == 'unknown' and section then cause = cause .. ' (' .. section .. ')' end
      app.loadTest.reason = cause
      app.ui.message = 'Chargement non confirmé. ' .. cause .. ' (' .. check.backup .. ').'
    end
    app.loadTest.state = state
    app.loadNote = { kind = check.kind, text = app.ui.message }
    log('WARN', 'load', app.ui.message)
    refreshCaps()
  end
end

-- Copie du tour enregistré (§9.1) : meilleur tour valide du setup de la découverte, sinon le dernier.
local function copyLap()
  local d = app.discovery
  local lap = (d and Recorder.best(app.recorder, d.signature, app.wet.state)) or app.recorder.laps.last
  if lap == nil or d == nil or d.trackModel == nil then
    app.ui.message = 'Aucun tour enregistré à copier (ou circuit indisponible).'
    return
  end
  local setupText = 'signature ' .. tostring(lap.signature)
  if lap.signature == d.signature then
    local parts = {}
    for _, sp in ipairs(d.setup.spinners) do parts[#parts + 1] = sp.name .. '=' .. tostring(sp.value) end
    setupText = table.concat(parts, ' ')
  end
  local text = Recorder.exportText(lap, { appVersion = Config.version, carId = d.car and d.car.id,
    trackId = d.trackFiles and d.trackFiles.fullId, setupText = setupText,
    modelTime = d.simCurrent and d.simCurrent.time, calibration = app.calibration and app.calibration.result,
    drs = d.drs and d.drs.wing and { measure = Recorder.drsSummary(app.recorder),
      expected = d.drs.effect and 1 - d.drs.effect or nil } or nil },
    function(p) return TrackModel.sAtProgress(d.trackModel, p) end, d.trackModel.length)
  local ok, result = host.clipboard(text)
  if ok and result ~= false then
    app.ui.message = 'Tour copié dans le presse-papiers (' .. #text .. ' caractères) : à coller dans la conversation.'
  else
    app.ui.message = 'Copie impossible : ' .. tostring(ok and 'refusée par CSP' or result)
  end
end

-- ---------------------------------------------------------------------------
-- Affinage (demande de Vincent du 21/10/2026) : « on lance l'analyse, au fur et à mesure des tours elle
-- analyse, on enregistre le setup, on continue, on peaufine, jusqu'à trouver le meilleur setup ».
-- Décision amendée par Vincent le même jour, après 29 fichiers écrits en un quart d'heure : « il ne faut pas
-- qu'il enregistre automatiquement au fur et à mesure des tours… il me propose un setup que moi je valide et
-- que j'utilise ou pas ; et ensuite on continue ». Rien n'est écrit sans un clic : chaque setup proposé est
-- une version en attente (vN), annoncée une fois à l'écran (ac.setMessage) ; « Valider » l'enregistre (nom
-- choisi « _vN », sinon daté) et en fait le setup à charger au stand, en un clic ; « Écarter » : jamais
-- reproposée. Nouveau calcul dès qu'il y a des données nouvelles (un tour propre, ou N tours propres selon le
-- réglage « Affinage : tours propres avant un nouveau calcul » ; un chargement dans la voiture ; un nouvel essai
-- après un refus), jamais deux fois sur les mêmes données ; jamais d'arrêt tout seul. Piloté par la boucle de
-- calcul (fenêtre masquée comprise) ; l'état vit dans app.refine (une découverte efface app.quali et
-- app.race). Jamais muet : phase et raison d'attente.
-- ---------------------------------------------------------------------------


local function refineEntry(r, version)
  for _, e in ipairs(r.history) do
    if e.version == version then return e end
  end
  return nil
end

-- Version en attente de l'avis du pilote (la dernière, ni validée ni écartée), ou nil.
local function refinePending(r)
  local e = refineEntry(r, r.version)
  if e and e.status == nil then return e end
  return nil
end

-- Version prête au retour au stand (décision de Vincent du 22/10/2026 : « qu'il donne juste un message en disant
-- j'ai le minimum d'informations et tant que l'utilisateur n'est pas retourné dans les stands, on continue
-- d'analyser les données ») : en piste, la version en attente reste provisoire et chaque tour propre la met à
-- jour ; elle est annoncée prête au stand (voie des stands comprise), de nouveau si elle a changé depuis.
local function carAtPit()
  local ok, car = Util.call(Util.get(host.ac, 'getCar'), 0)
  if not (ok and car) then return false end
  return Util.get(car, 'isInPit') == true or Util.get(car, 'isInPitlane') == true
end
app.carAtPit = carAtPit

-- Tours propres analysés pour une version : vos tours avec le setup dont elle part, même état de piste.
local function lapsAnalyzed(e)
  local f = e.originFamily and app.recorder.laps.family[Recorder.bestKey(e.originFamily, e.bucket)]
  return Ui.lapCount(f, e.group == 'course' and 'race' or 'quali')
end

local function lapsText(n)
  local s = n > 1 and 's' or ''
  return n .. ' tour' .. s .. ' propre' .. s .. ' analysé' .. s
end

-- Tours de course analysés (séance de course) : en trafic compris, et combien.
local function raceLapsText(e)
  local f = e.originFamily and app.recorder.laps.family[Recorder.bestKey(e.originFamily, e.bucket)]
  local n, t, i = Ui.lapCount(f, 'race'), f and f.traffic or 0, f and f.incident or 0
  local s = n > 1 and 's' or ''
  local parts = {}
  if t > 0 then parts[#parts + 1] = t .. ' en trafic' end
  if i > 0 then parts[#parts + 1] = i .. ' avec incident' end
  return n .. ' tour' .. s .. ' de course analysé' .. s .. (#parts > 0 and (' (dont ' .. table.concat(parts, ', ') .. ')') or '')
end

-- Moment d'annoncer une version prête : au stand (voie des stands comprise) ; en séance de course, à l'arrivée seulement
-- (pendant la course, rien ne se charge : elle reste provisoire, arrêt au stand compris).
local function readyNow()
  if raceRunning() then return false end
  if raceSession() and raceOver() then return true end
  return carAtPit() or raceGrid()
end

-- Annonce à l'écran (messages d'AC en haut de l'écran) : version prête, au stand.
local function refineAnnounce(r, e)
  if e.expired or e.selectionNote then return end
  if e.ready and e.readyAt == e.updates then return end
  -- arrivée (relecture du 05/11/2026) : une seule annonce par version ; le tour du drapeau, compté quelques images après
  -- elle, la met à jour sans nouveau message
  local finish = raceSession() and raceOver()
  if finish and e.finishNoticed then
    e.ready, e.readyAt = true, e.updates
    return
  end
  -- déjà annoncée : ses mises à jour en piste restent silencieuses jusqu'au stand suivant
  e.ready, e.readyAt, e.noticed = true, e.updates, true
  if finish then e.finishNoticed = true end
  local n = lapsAnalyzed(e)
  local title = 'SetupLab : setup ' .. COMPUTE[r.kind].label .. ' v' .. e.version .. ' prêt'
  -- course : tours de course (trafic compris), jamais dits « propres » (relecture du 15/11/2026)
  local lapsWords = r.kind == 'race' and raceLapsText(e) or lapsText(n)
  local text = 'Gain prévu ' .. Util.fmt(e.gain, 2) .. ' s' .. (n > 0 and (', d\'après ' .. lapsWords) or '')
    .. '. Dans SetupLab, au stand : Essayer (la met dans la voiture), trier ses réglages et Valider ; ou Recommencer.'
  if raceSession() and raceOver() then
    -- arrivée (demande de Vincent du 05/11/2026) : le setup de cette course, pour la prochaine
    title = 'SetupLab : setup ' .. COMPUTE[r.kind].label .. ' v' .. e.version .. ' pour votre prochaine course'
    text = 'Gain prévu ' .. Util.fmt(e.gain, 2) .. ' s, d\'après ' .. raceLapsText(e) .. '. Dans SetupLab, onglet COURSE : '
      .. 'trier ses réglages (« Modifier… ») et Valider ; ou Recommencer.'
  end
  L.set(app.settings.language)
  Util.call(Util.get(host.ac, 'setMessage'), L.t(title), L.t(text), nil, K.alertSeconds)
  log('INFO', 'refine', title .. ' — ' .. text)
end
app.refineAnnounce = refineAnnounce

-- En piste : version provisoire ; une seule annonce par version (le minimum d'informations est là).
local function refinePreparing(r, e)
  -- inchangée depuis son annonce au stand (même setup recalculé) : elle reste prête
  if e.ready and e.readyAt == e.updates then return end
  e.ready = false
  if e.noticed then return end
  e.noticed = true
  local title = 'SetupLab : setup ' .. COMPUTE[r.kind].label .. ' v' .. e.version .. ' en préparation'
  local text = 'J\'ai le minimum d\'informations ; je continue d\'analyser vos tours. Le setup sera prêt à votre retour au stand.'
  if raceRunning() then
    text = 'J\'ai le minimum d\'informations ; je continue d\'analyser vos tours de course. Le setup vous sera proposé à '
      .. 'l\'arrivée, pour votre prochaine course.'
  end
  L.set(app.settings.language)
  Util.call(Util.get(host.ac, 'setMessage'), L.t(title), L.t(text), nil, K.alertSeconds)
  log('INFO', 'refine', title .. ' — ' .. text)
end

-- Voiture qui roule en piste (minutes de roulage du minimum).
local function carRolling()
  local ok, car = Util.call(Util.get(host.ac, 'getCar'), 0)
  if not (ok and car) then return false end
  if Util.get(car, 'isInPit') == true or Util.get(car, 'isInPitlane') == true then return false end
  local speed = Util.get(car, 'speedMs')
  return Util.isFinite(speed) and math.abs(speed) * 3.6 > K.loadMaxSpeedKmh
end

-- Minimum avant une proposition (décision de Vincent du 26/10/2026 : « combien de minimum de temps ou de tour il faut
-- avant que SetupLab propose un setup ou une modification ») : tours propres et minutes de roulage avec le setup en
-- cours dans la voiture, les deux atteints ; remis à zéro à chaque chargement.
local function refineMinReached(r)
  -- calcul demandé d'un clic (« Calculer le setup course », relecture du 02/11/2026) : tout de suite
  if r.forceNext then return true end
  -- premier setup tout de suite (case cochée) : aucune version encore proposée par cet affinage
  local first = true
  for _, e in ipairs(r.history or {}) do
    if e.version then first = false end
  end
  if first and app.settings.refineInstantFirst then return true end
  -- course (demande de Vincent du 02/11/2026) : la première version part tout de suite d'un setup de qualification de
  -- SetupLab dans la voiture (ses tours ont été faits en qualification) ; les suivantes attendent le minimum
  -- (un départ du setup en place en séance de course, sans qualification de SetupLab, attend le minimum : ce sont vos
  -- tours de course qui donnent le rythme)
  if first and r.kind == 'race' and raceQualiBase() == nil then return true end
  local laps, minutes = app.settings.refineMinLaps or 0, app.settings.refineMinMinutes or 0
  return (r.minLaps or 0) >= laps and (r.minTime or 0) >= minutes * 60
end

local function refineMinText(r)
  local laps, minutes = app.settings.refineMinLaps or 0, app.settings.refineMinMinutes or 0
  -- course : tours de course (trafic compris), jamais dits « propres » (relecture du 15/11/2026)
  local what = r.kind == 'race' and (' de course') or (' propre' .. (laps > 1 and 's' or ''))
  local text = 'minimum avant une proposition : ' .. math.min(r.minLaps or 0, laps) .. '/' .. laps .. ' tour'
    .. (laps > 1 and 's' or '') .. what
  if minutes > 0 then
    text = text .. ' · ' .. Util.fmt(math.min((r.minTime or 0) / 60, minutes), 1) .. '/' .. Util.fmt(minutes, 0) .. ' min'
  end
  return text
end
app.refineMinReached, app.refineMinText = refineMinReached, refineMinText

-- Séance de course (constat de Vincent du 05/11/2026 : « on va affiner directement par rapport au setup qui a été chargé…
-- pour l'instant, il n'y a rien besoin de calculer… le calcul, il est à la fin de la course ») : l'affinage de la course
-- analyse vos tours, et le setup se calcule une fois, à l'arrivée, après l'enregistrement de votre dernier tour. Sauf :
-- un clic de calcul (« Calculer le setup course »), et avant le départ, une v1 tout de suite depuis une qualification de
-- SetupLab dans la voiture (1.5.2 : elle s'essaie au stand avant le départ). Renvoie la raison d'attendre, ou nil.
local function raceComputeWait(r)
  if r.kind ~= 'race' or not raceSession() or r.forceNext then return nil end
  if raceOver() then
    local settled = app.raceFinishAt ~= nil and app.now - app.raceFinishAt >= K.raceFinishSettle
    if app.recorder.pending or not settled then return 'arrivée : enregistrement de votre dernier tour, puis calcul du setup' end
    return nil
  end
  if not raceRunning() and raceQualiBase() == nil then return nil end
  return 'analyse de vos tours de course : le setup sera calculé à l\'arrivée'
end

local keptCount, keptSetup = app.Refine.count, app.Refine.selection
app.keptCount = keptCount

-- Une sélection partielle passe dans le même ordonnanceur que la recherche. Un second clic peut remplacer
-- la demande, jamais transférer une autorisation à une autre sélection ou à une autre séance.
function app.dropIntent(r)
  for _, e in ipairs(r and r.history or {}) do
    if e.preview then e.preview.intent = nil end
  end
end

function app.preview(r, e, intent)
  if e.expired or e.status == 'écartée' then return false end
  local kept, total = keptCount(e)
  if kept == total or e.status == 'validée' then return true end
  if kept == 0 then
    e.selectionNote = 'Aucun réglage gardé.'
    return false
  end
  local selected, why = keptSetup(e)
  if not selected then
    e.selectionError, e.selectionNote = why, why
    app.ui.message = why
    return false
  end
  local job = e.preview
  if job and job.text == selected.text then
    if job.result then return true end
    if job.failed then app.ui.message = job.failed return false end
    if intent then job.intent = intent end
    app.ui.message = 'Vérification des réglages gardés en cours.'
    return false
  end
  job = { text = selected.text, intent = intent }
  e.selectionError = nil
  e.preview, e.selectionNote = job, 'Vérification des réglages gardés en cours.'
  local id = 'selection_' .. r.kind
  Util.schedulerCancel(app.scheduler, id)
  Util.schedulerAdd(app.scheduler, id, function(ctx)
    local result, reason = app.Selection.run(e, selected, ctx)
    if not result then error(reason, 0) end
    return result
  end, function(ok, result)
    if e.preview ~= job or e.expired or (e.status and e.status ~= 'essai') then return end
    if result == 'cancelled' then
      e.preview, e.selectionNote = nil, 'Vérification interrompue. Vérifiez les réglages gardés.'
      return
    end
    if not ok then
      job.failed = Util.truncate(tostring(result), K.textMax.error)
      e.selectionError, e.selectionNote = job.failed, job.failed
      if app.refine == r then app.ui.message = job.failed end
      return
    end
    local latest = keptSetup(e)
    if not latest or latest.text ~= job.text then
      e.preview, e.selectionNote = nil, 'La sélection a changé. Vérifiez les réglages gardés.'
      return
    end
    job.result, job.family, e.view, e.selectionNote = result, latest.family, result, nil
    e.timeCurrent, e.timeProposed, e.gain = result.timeCurrent, result.timeProposed, result.timeCurrent - result.timeProposed
    if app.refine == r and not app.inert and refineEntry(r, e.version) == e then
      app.ui.message = 'Sélection vérifiée.'
      if job.intent then app.handleIntents(job.intent) end
    end
  end)
  app.ui.message = 'Vérification des réglages gardés en cours.'
  return false
end

function app.updateSelection(r, e)
  e.preview, e.selectionNote, e.selectionError = nil, nil, nil
  Util.schedulerCancel(app.scheduler, 'selection_' .. r.kind)
  if e.originalView then
    e.view = e.originalView
    e.timeCurrent, e.timeProposed = e.view.timeCurrent, e.view.timeProposed
    e.gain = (e.timeCurrent or 0) - (e.timeProposed or 0)
  end
  app.preview(r, e)
end

-- Effets refusés : gardés à leur ancienne valeur par les calculs suivants (sinon le même changement reviendrait au
-- calcul suivant), jusqu'à « Libérer » ; même mécanisme que vos retouches au stand.
local function pinRefused(kind, e, refused)
  local pins = app.pins[kind]
  for _, var in ipairs(e.disc and e.disc.space and e.disc.space.vars or {}) do
    if refused[var.key] then
      for _, member in ipairs(var.members) do
        pins[member.name] = { value = member.current, from = member.current, refused = true }
      end
    end
  end
  if refused.TYRES and e.disc and e.disc.compoundIndex then
    pins.TYRES = { value = e.disc.compoundIndex, from = e.compound and e.compound.index, refused = true }
  end
  for section, aid in pairs(e.aids or {}) do
    if refused['aid:' .. section] then pins['aid:' .. section] = { value = aid.from, from = aid.from, refused = true } end
  end
end

-- Historique : une seule ligne pour la même note d'affilée ; au-delà de K.refineHistory lignes, les notes
-- partent d'abord, jamais la version en attente.
local function refineNote(r, entry)
  local last = r.history[#r.history]
  if last and last.version == nil and last.note == entry.note then
    last.count = (last.count or 1) + 1
    last.timeCurrent, last.timeProposed, last.gain = entry.timeCurrent, entry.timeProposed, entry.gain
    return
  end
  r.history[#r.history + 1] = entry
end

local function refineTrim(r)
  local pending = refinePending(r)
  while #r.history > K.refineHistory do
    local drop = nil
    for i, e in ipairs(r.history) do
      if drop == nil and e.version == nil then drop = i end
    end
    if drop == nil then
      for i, e in ipairs(r.history) do
        if drop == nil and e ~= pending then drop = i end
      end
    end
    if drop == nil then break end
    table.remove(r.history, drop)
  end
end

-- Lance un calcul (ou le met en attente de la découverte) ; refus : dit, nouvel essai au prochain tour.
local function refineCompute(r)
  r.phase, r.due, r.laps, r.lapSignature, r.forceNext = 'calcul', false, 0, nil, nil
  r.waiting = 'calcul du setup en cours ; je continue d\'analyser vos tours'
  if r.kind == 'race' then
    -- course : le setup de qualification dont elle part, dit (carte d'étape, overlay)
    local inCar, m = qualiInCar(), raceReference()
    local source = (inCar and inCar.file) or (m and m.file)
    if source then
      r.waiting = 'calcul du setup de course en cours, à partir de ' .. tostring(source) .. ' ; je continue d\'analyser vos tours'
    end
  end
  r.before = app[r.kind]
  startCompute(r.kind)
  local q = app[r.kind]
  if app.pendingComputes[r.kind] or (q and q ~= r.before and q.state == 'running') then return end
  r.phase, r.retry = 'tours', true
  r.due, r.nextAt = app.settings.refineLaps <= 0, app.now + K.refineRetryDelay
  r.waiting = 'nouvel essai ' .. (r.due and ('dans ' .. K.refineRetryDelay .. ' s ou ') or '')
    .. 'au prochain ' .. (r.kind == 'race' and 'tour de course' or 'tour propre') .. ' : '
    .. tostring(app.ui.message or 'calcul refusé')
end

-- Fin du calcul attendu : rien n'est écrit. Un setup proposé meilleur d'au moins K.refineMinGain devient la
-- version vN, en attente de l'avis du pilote, annoncée une fois ; tant qu'elle attend, chaque nouveau calcul la
-- remplace (même numéro, données plus récentes, sans nouvelle annonce). Le calcul suivant attend des données
-- nouvelles (tour propre, chargement, nouvel essai après un refus).
local function refineFinish(r, q)
  r.phase, r.laps, r.lapSignature, r.due = 'tours', 0, nil, false
  if not (q and q ~= r.before and q.state == 'done') then
    local why = app.ui.message or 'calcul non lancé'
    if q and q ~= r.before and q.state == 'failed' then why = 'calcul en échec : ' .. tostring(q.error) end
    if q and q ~= r.before and q.state == 'cancelled' then why = 'calcul annulé' end
    r.retry = true
    r.due, r.nextAt = app.settings.refineLaps <= 0, app.now + K.refineRetryDelay
    r.waiting = 'nouvel essai ' .. (r.due and ('dans ' .. K.refineRetryDelay .. ' s ou ') or '')
    .. 'au prochain ' .. (r.kind == 'race' and 'tour de course' or 'tour propre') .. ' : '
      .. why
    return
  end
  r.retry, r.waiting, r.nextAt = false, nil, nil
  if r.choice then
    r.waiting = 'v' .. r.choice .. ' validée : continuer l\'affinage ou la figer ?'
    return
  end
  -- une version passée en essai pendant le calcul : une seule version ouverte à la fois (relecture du 16/11/2026)
  for _, e in ipairs(r.history) do
    if e.version and e.status == 'essai' then
      r.waiting = 'v' .. e.version .. ' en essai : roulez avec elle, puis validez-la (« Modifier… » pour refuser un réglage) '
        .. 'ou recommencez'
      return
    end
  end
  local result = q.result
  local gain = (result.timeCurrent or 0) - (result.timeProposed or 0)
  local note = { bucket = q.conditions and q.conditions.bucket or 'sec', timeCurrent = result.timeCurrent,
    timeProposed = result.timeProposed, calibrated = result.calibrated, gain = gain, changes = #result.changes }
  local pending = refinePending(r)
  local origin = q.discovery and app.Refine.key(q.discovery.setup.text, note.bucket, q.discovery.signature)
  local shown = nil
  if origin and r.rejected[origin] then
    -- calcul parti d'une version non gardée encore dans la voiture : rien de proposé
    note.note = 'parti d\'une version non gardée : rien de proposé'
    r.waiting = 'Le setup dans la voiture n\'est pas celui retenu : charger au stand le setup validé (bouton vert « Charger »), '
      .. 'ou changer de départ.'
  elseif not app.proposalChanges(result) or (gain < K.refineMinGain and not app.Refine.fuelChanged(result)) then
    -- audit C05 (21/12/2026) : un changement de gomme ou d'aide seul est une proposition ; « rien » dit pourquoi
    local nothing = not app.proposalChanges(result)
    note.note = nothing and 'setup actuel conservé : aucune modification à proposer'
      or ('setup actuel conservé : gain prévu sous ' .. Util.fmt(K.refineMinGain, 2) .. ' s')
    r.waiting = nothing and 'votre setup actuel est déjà le meilleur trouvé (aucune modification à proposer) : je continue '
      .. 'd\'analyser vos tours'
      or ('votre setup actuel est déjà le meilleur trouvé (gain possible sous ' .. Util.fmt(K.refineMinGain, 2)
      .. ' s) : rien à changer pour l\'instant ; je continue d\'analyser vos tours')
    if not r.noGainNoticed then
      r.noGainNoticed = true
      local title = 'SetupLab : setup ' .. COMPUTE[r.kind].label .. ' analysé'
      local text = 'Votre setup actuel est déjà le meilleur trouvé : rien à changer pour l\'instant. Je continue d\'analyser '
        .. 'vos tours.'
      L.set(app.settings.language)
      Util.call(Util.get(host.ac, 'setMessage'), L.t(title), L.t(text), nil, K.alertSeconds)
      log('INFO', 'refine', title .. ' — ' .. text)
    end
  else
    local p, why = proposalOf(r.kind)
    local known = p and app.Refine.version(r, p)
    if p == nil then
      note.note = 'proposition impossible : ' .. tostring(why)
      r.waiting = note.note
    elseif r.rejected[app.Refine.key(p.text, p.bucket, p.signature)] then
      note.note = 'identique à une version non gardée : pas reproposée'
      r.waiting = note.note .. ' ; nouveau calcul au prochain ' .. (r.kind == 'race' and 'tour de course' or 'tour propre')
    elseif known and not (pending and known == pending.version) then
      local e = refineEntry(r, known)
      note.note = 'identique à v' .. known .. (e and e.status and (' (' .. (e.status == 'écartée' and 'non gardée' or e.status)
        .. ')') or '')
        .. ((e and e.file and r.driven ~= known) and ' : la charger au stand' or '')
    else
      local e = pending
      if e == nil then
        -- après vos retouches enregistrées (2.0.2), le numéro suivant les leurs
        r.version = math.max(r.version + 1, app.nextVersion(r.kind))
        e = { version = r.version, updates = 0 }
        r.history[#r.history + 1] = e
      elseif known == nil then
        e.updates = (e.updates or 0) + 1
      end
      e.signature, e.text, e.known, e.origin = p.signature, p.text, p.known, p.d.signature
      e.family, e.originFamily = p.family, p.originFamily
      e.bucket, e.group, e.carId, e.at = p.bucket, memoryGroup(r.kind), p.d.car and p.d.car.id, app.now
      e.timeCurrent, e.timeProposed, e.calibrated, e.gain = result.timeCurrent, result.timeProposed, result.calibrated, gain
      e.changes, e.changeList, e.refined = #result.changes, result.changes, result.refined
      -- tri effet par effet : deltas, découverte d'origine, composé et aides gardés avec la version (le calcul
      -- suivant remplace app[kind])
      e.deltas, e.disc, e.compound, e.aids, e.baseText = result.deltas, p.d, result.compound, result.aids, p.baseText
      e.inputs, e.conditions, e.snapshot = q.inputs, q.conditions, q.snapshot
      e.raceLaps = result.race and result.race.laps
      local fuel = result.fuel
      e.fuelRequired = (result.race and result.race.fuelFrom and result.race.fuelStart > result.race.fuelFrom)
        or (fuel and fuel.from and fuel.liters and fuel.liters > fuel.from) or false
      e.groups = app.Refine.groups(e, e.groups)
      e.changes = select(2, keptCount(e))
      -- affichage seul (pages Racing 26 : équilibre, pneus, vitesse de la version) : son calcul, gardé pour les trois
      -- dernières versions (une découverte efface app[kind])
      e.view, e.originalView, q.decision = result, result, e
      app.updateSelection(r, e)
      local views = 0
      for i = #r.history, 1, -1 do
        local h = r.history[i]
        if h.view then
          views = views + 1
          if views > K.refineViewsKept then h.view, h.originalView, h.snapshot, h.preview = nil, nil, nil, nil end
        end
      end
      -- même setup déjà enregistré à la main : validable sans nouveau fichier
      local saved = app.saved[r.kind]
      if saved and saved.signature == p.signature and saved.text == p.text then
        e.file, e.path, e.hash = saved.name, saved.path, saved.hash
      else
        e.file, e.path, e.hash = nil, nil, nil
      end
      shown = e
      if readyNow() then refineAnnounce(r, e) else refinePreparing(r, e) end
    end
  end
  if note.note then refineNote(r, note) end
  refineTrim(r)
  app.ui.message = 'Affinage ' .. COMPUTE[r.kind].label .. ' : ' .. (shown and shown.selectionNote or shown and ('v' .. shown.version
    .. (shown.ready and (shown.updates > 0 and ' mise à jour' or ' prête') or ' en préparation') .. ', gain prévu '
    .. Util.fmt(shown.gain, 3) .. ' s' .. (shown.ready and ' : l\'essayer, trier ses réglages et la valider, ou recommencer'
      or (raceIn() and ' (provisoire) : analyse de vos tours de course jusqu\'à l\'arrivée'
        or ' (provisoire) : analyse de vos tours jusqu\'au retour au stand'))) or note.note)
    .. ' ; nouveau calcul ' .. (app.settings.refineLaps > 1 and ('après ' .. app.settings.refineLaps
      .. (r.kind == 'race' and ' tours de course.' or ' tours propres.'))
      or (r.kind == 'race' and 'au prochain tour de course.' or 'au prochain tour propre.'))
  log('INFO', 'refine', app.ui.message)
end

-- Point de départ de l'affinage (demande de Vincent du 26/10/2026 : « soit on part d'un setup par défaut et on fait
-- affiner le setup par défaut…, si je charge un setup personnel à moi, je dois pouvoir… le faire évoluer ») : choisi une
-- fois par genre et par séance. « mine » : le setup qui est dans la voiture ; « default » : le setup par défaut de la
-- voiture (valeur par défaut de chaque cran, lue par CSP), écrit dans un fichier SetupLab puis chargé au stand ;
-- « reference » : la référence validée du circuit, chargée au stand. Le choix remet à zéro vos retouches gardées.
local function startReady(kind)
  if kind == 'race' then return true end
  local s = app.start[kind]
  if s and not s.ready and s.signature and app.discovery and app.discoveryState == 'done'
      and app.discovery.signature == s.signature and s.liveChecked ~= app.discovery then
    -- audit F02 (ET06) : la découverte peut dater d'avant une retouche au menu d'AC ; les crans lus maintenant le
    -- confirment (une fois par découverte)
    s.liveChecked = app.discovery
    if app.Loader.ready(host, app.currentSetupText(), s.text) then s.ready = true end
  end
  return s ~= nil and s.ready == true
end

local function startWaiting(kind)
  local s = app.start[kind]
  if s == nil then return 'choisir le point de départ' end
  return 'charger le setup de départ au stand (' .. tostring(s.file) .. ')'
end

-- À chaque image (boucle de calcul) : découverte après un chargement, calcul attendu, calcul dû.
local function refineTick()
  local r = app.refine
  if not (r and r.active) or app.inert then return end
  if app.loadCheck then return end
  local kind = r.kind
  -- minutes de roulage avec le setup en cours (en piste, voiture qui roule, jeu non en pause)
  local now = app.now
  if r.minBucket and r.minBucket ~= app.wet.state then app.Memory.resetMinimum(r, app.wet.state) end
  r.minBucket = app.wet.state
  if r.minClock and now > r.minClock and now - r.minClock < K.refineClockGapMax and not app.recordContext.paused and carRolling() then
    r.minTime = (r.minTime or 0) + (now - r.minClock)
  end
  r.minClock = now
  -- progression du minimum toujours à jour (un calcul ou une calibration en cours ne la fige pas) ; course : sa garde
  -- d'abord (relecture du 02/11/2026)
  local raceWhy = (r.phase == 'tours' and kind == 'race') and raceBlocker() or nil
  if r.choice then
    r.waiting = 'v' .. r.choice .. ' validée : continuer l\'affinage ou la figer ?'
  elseif r.phase == 'tours' and not startReady(kind) then
    r.waiting = startWaiting(kind)
  elseif raceWhy then
    r.waiting = 'course : ' .. raceWhy
  elseif r.phase == 'tours' and raceComputeWait(r) then
    r.waiting = raceComputeWait(r)
  elseif r.phase == 'tours' and not refineMinReached(r) then
    r.waiting = refineMinText(r)
  end
  -- retour au stand (en séance de course : l'arrivée) : la version en préparation est annoncée prête (calcul en cours : à
  -- sa fin)
  local pending = refinePending(r)
  if pending and not pending.ready and r.phase ~= 'calcul' and readyNow() then refineAnnounce(r, pending) end
  -- chargement vérifié : nouvelle découverte au stand (repère de hauteur, A25), une fois les tâches en
  -- cours terminées (une calibration en cours n'est pas perdue)
  if r.needsDiscovery then
    if app.discoveryState == 'running' or Util.schedulerBusy(app.scheduler) then return end
    startDiscovery()
    return
  end
  if r.raceSource then
    if app.discoveryState == 'running' then return end
    if not app.confirmRaceSource(r) then return end
  end
  if r.phase == 'calcul' then
    if app.pendingComputes[kind] then
      if app.discoveryState == 'running' then return end
      app.pendingComputes[kind] = nil
      if app.discoveryState == 'done' then startCompute(kind, true) end
    end
    local q = app[kind]
    if q and q.state == 'running' then return end
    refineFinish(r, q)
  elseif r.due and (r.nextAt == nil or app.now >= r.nextAt) then
    -- tâches en cours d'abord (calcul lancé à la main, calibration et validation lancées par le tour qui
    -- vient de finir) : une découverte relancée par le calcul les annulerait toutes (relecture du
    -- 21/10/2026 : sur la DTM, carburant changé à chaque relais, chaque cycle perdait sa calibration) ;
    -- et rien de plus sur l'image du passage de ligne (§14.3)
    local q = app[kind]
    if app.pendingComputes[kind] or (q and q.state == 'running') or app.discoveryState == 'running'
        or Util.schedulerBusy(app.scheduler) then
      return
    end
    -- 1.5.3 (décision de Vincent du 02/11/2026) : après chaque validation, on demande : continuer l'affinage ou figer ;
    -- rien de nouveau avant la réponse (les tours restent enregistrés)
    if r.choice then return end
    -- version en essai : rien de nouveau avant son tri (une seule version ouverte à la fois)
    for _, e in ipairs(r.history) do
      if e.version and e.status == 'essai' then
        r.waiting = 'v' .. e.version .. ' en essai : roulez avec elle, puis validez-la (« Modifier… » pour refuser un réglage) '
          .. 'ou recommencez'
        -- un clic de calcul n'attend pas la fin de l'essai : la version suivante suivra le minimum de tours
        r.forceNext = nil
        return
      end
    end
    -- point de départ choisi et dans la voiture ; minimum avant une proposition ; course : garde (référence de
    -- qualification, nombre de tours)
    if not startReady(kind) then
      r.waiting = startWaiting(kind)
      return
    end
    if kind == 'race' then
      local why = raceBlocker()
      if why then
        r.waiting = 'course : ' .. why
        return
      end
    end
    local wait = raceComputeWait(r)
    if wait then
      r.waiting = wait
      return
    end
    if not refineMinReached(r) then
      r.waiting = refineMinText(r)
      return
    end
    refineCompute(r)
  end
end
app.refineTick = function()
  local ok, err = pcall(refineTick)
  if not ok then
    app.perf.errors = app.perf.errors + 1
    if app.refine then app.refine.waiting = 'erreur interne : ' .. Util.truncate(tostring(err), K.textMax.error) end
    log('ERROR', 'refine', err)
  end
end

-- Numéros de version continus sur le circuit (décision de Vincent du 22/10/2026) : le plus grand « _vN » du genre
-- déjà dans le dossier (sec et pluie), sinon 0.
local function lastVersionOnDisk(kind)
  local folder = Exporter.targetFolder(host)
  if folder == nil then return 0 end
  local list = Util.listOf(Util.call(Util.get(host.io, 'scanDir'), folder, '*.ini'))
  if not list then return 0 end
  local top = 0
  for i = 1, math.min(#list, K.scanMaxFiles) do
    local v = Util.versionInWords(list[i], Config.fileWords, kind)
    if v and v > top then top = v end
  end
  -- version gardée en mémoire dont le fichier a disparu (journal du 29/10/2026 : v12 en mémoire, fichier absent, nouvel
  -- essai numéroté v12) : son numéro n'est pas repris
  for _, m in pairs(app.memory) do
    if (m.group == 'course') == (kind == 'race') and Util.isFinite(m.version) and m.version > top then top = m.version end
  end
  return top
end

-- Texte du setup par défaut de la voiture (carburant, composé et réglages du script de la voiture : ceux du setup en
-- cours), ou nil et la raison.
function app.canReset(d, sp)
  return sp.name ~= 'FUEL' and not tostring(sp.name):find('^CUSTOM_SCRIPT') and sp.readOnly ~= true
    and sp.visible ~= false and not (d.space and d.space.locked[sp.name]) and Util.isFinite(sp.defaultValue)
end

local function defaultSetup(d)
  local values = {}
  for _, sp in ipairs(d.setup and d.setup.spinners or {}) do
    if app.canReset(d, sp) then
      values[sp.name] = sp.defaultValue
    end
  end
  if next(values) == nil then return nil, 'valeurs par défaut des réglages illisibles' end
  local text, errors = SetupSpace.render(d.setup.text, values)
  if text == nil then return nil, table.concat(errors or {}, ' ; ') end
  local parsed, problem = SetupSpace.verifyFile(d, text, values, values.TYRES or d.compoundIndex)
  if not parsed then return nil, problem end
  return text, values
end

-- Départ « Setup par défaut » possible : un cran au moins donne sa valeur par défaut (relecture du 14/11/2026 : en CSP
-- 0.2.11, crans relus de setup.ini sans valeur par défaut, le bouton ne menait qu'à un refus).
function app.defaultAvailable()
  local d = app.discovery
  for _, sp in ipairs(d and d.setup and d.setup.spinners or {}) do
    if app.canReset(d, sp) then
      return true
    end
  end
  return false
end

local function refineStop()
  local r = app.refine
  if not (r and r.active) then return end
  app.dropIntent(r)
  r.raceSource = nil
  r.active, r.phase, r.due, r.needsDiscovery, r.forceNext = false, 'arrêté', false, false, nil
  app.ui.message = 'Affinage arrêté' .. (r.version > (r.base or 0) and (' : dernière version v' .. r.version .. '.') or '.')
  log('INFO', 'refine', app.ui.message)
end

-- Un départ lancé depuis une qualification ou une course sauvegardée attend le verdict de CSP.
-- Ne jamais retomber sur une autre version encore dans la voiture si la demande échoue.
function app.cancelRaceSource(r)
  if r ~= app.refine or not r.active then return end
  app.auto, app.manualKind, app.pendingComputes.race = false, nil, nil
  refineStop()
end

function app.finishLoad(check, ok)
  app.loadCheck, app.inCar = nil, nil
  local r = check.raceStart
  if not r or r ~= app.refine or not r.active then return end
  if not ok then
    app.cancelRaceSource(r)
    return
  end
  r.raceSource = { session = check.session, saved = check.saved }
  r.needsDiscovery, r.due, r.nextAt = true, true, nil
  r.laps, r.lapSignature = 0, nil
  app.Memory.resetMinimum(r, app.wet.state)
end

-- Le fichier ou la voiture peut encore changer pendant la découverte qui suit le chargement.
function app.confirmRaceSource(r)
  local source = r.raceSource
  local saved = source.saved
  local path, text = Exporter.ownFile(host, saved.name, saved.hash)
  local issue
  if app.discoveryState ~= 'done' or source.session ~= Datasource.readContext(host).conditionsKey
      or (saved.bucket and saved.bucket ~= app.wet.state) then
    issue = 'Conditions modifiées. Relancez le calcul.'
  elseif path ~= saved.path or text ~= saved.text then
    issue = 'Fichier modifié. Actualisez la mémoire du circuit.'
  elseif not app.Loader.ready(host, app.currentSetupText(), text) then
    issue = 'Chargement non confirmé.'
  end
  r.raceSource = nil
  if not issue then return true end
  app.cancelRaceSource(r)
  app.ui.message = issue
  log('WARN', 'load', issue)
  return false
end

local function refineStart(kind)
  local prev = app.refines[kind]
  -- Si la voiture est déjà confirmée, le changement de mode peut conserver la relecture à faire.
  local rediscover = app.refine and app.refine.active and app.refine.needsDiscovery
  if prev and not prev.active and prev.sessionKey == app.conditionsKey and prev.startRef == app.start[kind] then
    if app.refine and app.refine.active and app.refine ~= prev then refineStop() end
    app.refine = prev
    prev.active, prev.phase, prev.due, prev.nextAt = true, 'tours', true, nil
    prev.needsDiscovery = rediscover or false
    -- relancer l'affinage, c'est répondre « continuer » à la question posée après une validation (1.5.3)
    prev.choice = nil
    app.ui.message = 'Affinage ' .. COMPUTE[kind].label .. ' repris' .. (prev.version > (prev.base or 0)
      and (' : v' .. prev.version .. ' et les versions précédentes sont gardées.') or '.')
    log('INFO', 'refine', app.ui.message)
    return
  end
  -- déjà actif, même genre, même séance, même point de départ : rien à refaire (versions et essais gardés)
  local cur = app.refine
  if cur and cur.active and cur.kind == kind and cur.sessionKey == app.conditionsKey and cur.startRef == app.start[kind] then
    return
  end
  -- un seul affinage actif : celui d'un autre genre s'arrête (il se reprendra tel quel)
  if app.refine and app.refine.active then refineStop() end
  for _, e in ipairs(prev and prev.history or {}) do
    if e.version and e.status == 'essai' and e.trial and app.written[e.trial.file] == e.trial.hash then
      queueFileOp({ op = 'corbeille', name = e.trial.file, hash = e.trial.hash, expected = e.trial.text,
        why = 'essai de v' .. e.version .. ' abandonné (nouvel affinage)' })
      if app.saved[kind] and app.saved[kind].name == e.trial.file then app.saved[kind] = nil end
      app.trialFamilies = app.trialFamilies or {}
      if e.family then app.trialFamilies[e.family] = true end
    end
  end
  local base = lastVersionOnDisk(kind)
  app.refine = { kind = kind, active = true, phase = 'tours', version = base, base = base, laps = 0, history = {},
    rejected = {}, sessionKey = app.conditionsKey, startRef = app.start[kind] }
  local r = app.refine
  app.refines[kind] = r
  -- tours propres déjà roulés avec le setup en cours (avant d'activer l'affinage) : ils comptent pour le minimum
  local d = app.discovery
  local f = d and d.family and app.recorder.laps.family[Recorder.bestKey(d.family, app.wet.state)]
  if f then
    local n, sum = app.Memory.pace(f)
    if kind ~= 'race' then n, sum = f.sessionCount or 0, f.sessionSum or 0 end
    r.minFamily, r.minBucket, r.minLaps, r.minTime = d.family, app.wet.state, n, sum
  end
  log('INFO', 'refine', 'Affinage ' .. COMPUTE[kind].label .. ' lancé')
  if rediscover or app.loadCheck then
    r.needsDiscovery, r.due = rediscover or false, true
    app.ui.message = app.setupWait()
    return
  end
  local why = kind == 'race' and raceBlocker() or nil
  local wait = raceComputeWait(r)
  if not startReady(kind) or not refineMinReached(r) or why or wait then
    r.due, r.nextAt = true, nil
    r.waiting = (not startReady(kind) and startWaiting(kind)) or (why and ('course : ' .. why)) or wait or refineMinText(r)
    -- la raison seule dans le message (« course : » devant une raison à deux propositions ne se traduit pas)
    local reason = (not startReady(kind) and startWaiting(kind)) or why or wait or refineMinText(r)
    app.ui.message = 'Affinage ' .. COMPUTE[kind].label .. ' lancé, en attente : ' .. reason .. '.'
    return
  end
  refineCompute(r)
  if app.refine.phase == 'calcul' then
    app.ui.message = 'Affinage ' .. COMPUTE[kind].label .. ' lancé : premier calcul, puis un nouveau '
      .. (app.settings.refineLaps > 1
        and ('tous les ' .. app.settings.refineLaps .. (kind == 'race' and ' tours de course' or ' tours propres'))
        or (kind == 'race' and 'à chaque tour de course' or 'à chaque tour propre'))
      .. ' ; chaque setup proposé est annoncé à l\'écran, rien n\'est enregistré avant « Valider ».'
  end
end


-- ---------------------------------------------------------------------------
-- Valider, écarter, figer ; mémoire du circuit ; SetupLab actif (décisions de Vincent du 21/10/2026 :
-- « on valide ou on ne valide pas à chaque étape », « un bouton avec un cadenas pour dire ce setup est
-- validé », « une mémoire par circuit et par type de séance », « on l'ouvre, on l'active, on roule »).
-- Valider : la version devient le setup de référence de la séance et de l'état de piste, gardé en mémoire.
-- Écarter : jamais reproposée ; le setup à charger redevient la référence. Figer : la référence est
-- verrouillée, l'affinage automatique s'arrête pour cette séance et cet état de piste. L'affinage part
-- toujours du setup monté dans la voiture : une version validée se charge au stand pour repartir d'elle.
-- ---------------------------------------------------------------------------

local function groupLabel(group)
  for _, g in ipairs(Config.memoryGroups) do
    if g.key == group then return g.label end
  end
  return tostring(group)
end

local function memoryTitle(m)
  return groupLabel(m.group) .. ', ' .. (m.bucket == 'pluie' and 'pluie' or 'sec')
end

local function memoryKind(group)
  return group == 'course' and 'race' or 'quali'
end

-- Vos retouches d'un setup de SetupLab (décision de Vincent du 16/11/2026 : « il doit enregistrer un setup modifié ainsi
-- que son temps s'il est meilleur ») : un setup de la mémoire roulé (ou chargé par SetupLab) puis retouché dans le menu de
-- setup, plus rapide en temps réels (tour rapide : meilleur tour compté par AC ; course : moyenne d'au moins
-- K.retouchRaceLaps tours de course), jamais contre un temps simulé, devient une nouvelle version : fichier écrit voiture
-- arrêtée, référence de la mémoire, setup à charger. Une référence figée n'est jamais remplacée.
-- Cases de la mémoire dont le setup a pu être retouché en ce setup (famille) : roulées ou chargées par SetupLab dans ce
-- lancement ; la plus proche du setup de la voiture est choisie voiture arrêtée (relecture du 16/11/2026 : setup de course
-- retouché, setup de qualif aussi roulé).
function app.retouchSlots(family, bucket)
  local list = {}
  for key, m in pairs(app.memory) do
    local rr = app.refines[memoryKind(m.group)]
    -- affinage actif de ce genre : ses versions passent par « Valider » (rien d'enregistré sans un clic)
    if m.bucket == bucket and m.problem == nil and m.family and m.family ~= family and m.text and m.file
        and not (rr and rr.active) then
      local loaded = app.loaded[memoryKind(m.group)]
      local driven = app.recorder.laps.family[Recorder.bestKey(m.family, bucket)] ~= nil
      if driven or (loaded and loaded.name == m.file) then list[#list + 1] = key end
    end
  end
  table.sort(list)
  return list
end

-- À chaque tour : vos retouches plus rapides qu'une référence (temps réels) sont mises en attente d'enregistrement.
function app.retouchCheck(lap)
  if app.inert or not app.Memory.comparable(lap) or lap.family == nil or not app.discovery then return end
  app.retouchSeen = app.retouchSeen or {}
  local key = Recorder.bestKey(lap.family, lap.bucket)
  if app.retouchSeen[key] then return end
  for _, m in pairs(app.memory) do
    local e, depth = m, 0
    while e and depth < 50 do
      if e.family == lap.family and m.bucket == lap.bucket then return end
      e, depth = e.replaced, depth + 1
    end
  end
  -- une version de l'affinage (calculée ou en essai) n'est pas une retouche : elle attend « Valider »
  if app.trialFamilies and app.trialFamilies[lap.family] then return end
  for _, r in pairs(app.refines) do
    for _, e in ipairs(r.history or {}) do
      if e.family == lap.family or e.trialFamily == lap.family or (e.trial and e.trial.family == lap.family) then return end
    end
  end
  local f = app.recorder.laps.family[key]
  local slots, sources, any = app.retouchSlots(lap.family, lap.bucket), {}, false
  for _, slot in ipairs(slots) do
    local m = app.memory[slot]
    local faster = app.Memory.retouchGain(m, f) ~= nil
    sources[#sources + 1] = { key = slot, file = m.file, path = m.path, text = m.text, hash = m.hash,
      group = m.group, bucket = m.bucket, faster = faster }
    any = any or faster
  end
  -- recalculé à chaque tour jusqu'à l'arrêt (relecture du 16/11/2026 : un premier tour plus rapide que la qualif figeait la
  -- décision avant que la moyenne de course ait ses tours) ; décidé une fois pour toutes à l'écriture ou devant un setup figé
  if not any then
    app.retouchPending = nil
    return
  end
  local known = app.retouchPending and app.retouchPending.family == lap.family
  app.retouchPending = { family = lap.family, bucket = lap.bucket, sources = sources }
  if not known then log('INFO', 'retouch', 'Vos retouches sont plus rapides : enregistrées voiture arrêtée.') end
end

-- Numéro de la prochaine version d'un genre : fichiers, mémoire, et versions des affinages (même en attente, sans fichier).
function app.nextVersion(kind)
  local top = lastVersionOnDisk(kind)
  local r = app.refines[kind]
  if r then
    top = math.max(top, r.version or 0)
    for _, e in ipairs(r.history or {}) do
      if Util.isFinite(e.version) and e.version > top then top = e.version end
    end
  end
  return top + 1
end

-- Une ligne de journal par setup roulé et par raison (vérifié à chaque arrêt).
function app.retouchLog(family, text)
  app.retouchLogged = app.retouchLogged or {}
  local key = tostring(family) .. '|' .. text
  if app.retouchLogged[key] then return end
  app.retouchLogged[key] = true
  log('INFO', 'retouch', text)
end

-- Voiture arrêtée, aucun chargement ni rangement en cours : le setup retouché, encore dans la voiture, est écrit.
function app.retouchTick()
  local pending = app.retouchPending
  if pending == nil or app.inert or app.loadCheck or #app.fileOps > 0 or not carStopped() then return end
  local d = app.discovery
  if not (d and d.setup) then return end
  local legal, why, state = app.Loader.legal(host)
  if state == 'validating' then
    pending.since = pending.since or app.now
    if app.now >= pending.since and app.now - pending.since < K.loadVerifySeconds then return end
  end
  app.retouchPending = nil
  if not legal or pending.bucket ~= app.wet.state then
    app.retouchLog(pending.family, 'Retouches non enregistrées : ' .. tostring(why or 'état de piste différent'))
    return
  end
  local _, problem, live = app.observedSetup()
  if not live then
    app.retouchLog(pending.family, 'Retouches non enregistrées : ' .. tostring(problem))
    return
  end
  local source, values, n = app.Memory.closest(live, pending.sources)
  local m = source and app.memory[source.key]
  if not m then
    app.retouchLog(pending.family, 'Retouches non enregistrées : réglage non entier, setup non comparable à la référence.')
    return
  end
  local active = app.refines[memoryKind(m.group)]
  if not app.Memory.unchanged(m, source) or (active and active.active) or not Exporter.intact(host, m) then
    app.retouchLog(pending.family, 'Retouches non enregistrées : référence indisponible ou affinage en cours.')
    return
  end
  local seenKey = Recorder.bestKey(pending.family, pending.bucket)
  local p = source.faster and app.Memory.retouchGain(m, app.recorder.laps.family[seenKey])
  if not p then
    app.retouchLog(pending.family, 'Retouches de ' .. m.file .. ' non enregistrées : pas plus rapides que ce setup.')
    return
  end
  if m.locked then
    app.retouchSeen[seenKey] = true
    app.ui.message = 'Vos retouches de ' .. m.file .. ' sont plus rapides, mais ce setup est figé (' .. memoryTitle(m)
      .. ') : rien n\'est enregistré.'
    log('INFO', 'retouch', app.ui.message)
    return
  end
  p.family, p.bucket = pending.family, pending.bucket
  local text = n > 0 and n <= K.retouchMaxChanges and SetupSpace.render(m.text, values) or nil
  local signature, family = nil, nil
  if text and not app.setupProblem(text, d) then
    for name in pairs(values) do if d.space.locked[name] then return end end
    signature, family = fileSignatures(d, setupValues(text))
  end
  if family ~= p.family then
    app.retouchLog(pending.family, 'Retouches de ' .. m.file .. ' non enregistrées : ' .. (n > K.retouchMaxChanges
      and ('trop de réglages différents (' .. n .. '), un autre setup que la référence') or 'setup de la voiture changé depuis')
      .. '.')
    return
  end
  local kind = memoryKind(m.group)
  local version = app.nextVersion(kind)
  local base = fileBase(kind, p.bucket) .. '_v' .. version
  if p.best then base = Util.withLapTime(base, p.best) or base end
  local w = Exporter.writeNew(host, base, text)
  if not w.ok then
    app.ui.message = 'Vos retouches de ' .. m.file .. ' n\'ont pas pu être enregistrées (' .. tostring(w.reason) .. ').'
    log('WARN', 'retouch', app.ui.message)
    return
  end
  app.retouchSeen[seenKey] = true
  local hash = Util.hashString(text)
  app.written[w.name] = hash; app.writtenGen = app.writtenGen + 1
  local entry = { group = m.group, bucket = m.bucket, file = w.name, hash = hash, version = version, locked = false,
    path = w.path, text = text, signature = signature, family = family, origin = m.origin, carId = m.carId,
    best = p.best, mean = p.mean, laps = p.laps, replaced = m, retouched = true }
  memoryPut(entry)
  if kind == 'quali' then validatedPut(w.name, hash, version, m.bucket) end
  setLoadTarget(kind, entry)
  -- le setup de la voiture est désormais ce fichier : référence des retouches suivantes (comme un chargement par le menu)
  -- Conserver les retouches du pilote si le fichier de référence diffère de la voiture (litres ou freinage).
  if app.Loader.ready(host, app.currentSetupText(), text) then
    local kept = {}
    for name, pin in pairs(app.pins[kind] or {}) do
      if pin.refused then kept[name] = pin end
    end
    app.loaded[kind], app.lastLoadKind, app.pins[kind] = { values = setupValues(text), name = w.name }, kind, kept
  end
  queueBackupCleanup()
  local saved = { file = w.name }
  Store.put(app.store, storeKey('last', d, kind), saved, stamp())
  app.lastSaved = app.lastSaved or {}
  app.lastSaved[kind] = saved
  app.ui.message = 'Vos retouches de ' .. m.file .. ' sont plus rapides (' .. Ui.lapTime(p.best or p.mean) .. ' contre '
    .. Ui.lapTime(p.was) .. ') : enregistrées en v' .. version .. ' (' .. w.name .. '), setup de référence ('
    .. memoryTitle(entry) .. (app.commitMemory(entry) and ') gardé en mémoire.' or ') pour cette séance.')
  log('INFO', 'retouch', app.ui.message)
end

-- Écrit le fichier d'une version, à sa validation seulement (décision de Vincent du 21/10/2026) : nom choisi
-- (sinon « SetupLab »), genre, pluie, « _vN » (22/10/2026) ; jamais d'écrasement. Elle devient le setup à charger
-- au stand. Renvoie vrai, ou faux et la raison.
local function writeVersion(r, e, kept)
  if not kept.all and not (e.preview and e.preview.text == kept.text and e.preview.result) then
    return false, 'Vérification des réglages gardés en cours.'
  end
  local trial = e.trial
  if e.file and not trial and (kept.all or e.status == 'validée') then
    -- audit F07 (ST08) : le fichier déjà enregistré est relu ; absent ou modifié, la version est réécrite sous un nom libre
    if Exporter.intact(host, e) then
      if r.kind == 'quali' and e.hash then validatedPut(e.file, e.hash, e.version, e.bucket) end
      setLoadTarget(r.kind, e)
      return true
    end
    log('INFO', 'files', 'v' .. e.version .. ' : ' .. tostring(e.file) .. ' absent ou modifié sur le disque, version réécrite.')
  end
  if app.inert then return false, app.inert end
  local base = fileBase(r.kind, e.bucket) .. '_v' .. e.version
  local w
  if trial and trial.text == kept.text and app.written[trial.file] == trial.hash then
    -- tout gardé après l'essai : le fichier d'essai devient la version (renommé, jamais réécrit)
    w = Exporter.renameOwn(host, trial.file, trial.hash, base, trial.text)
    if w.ok then followRename(trial.file, w.name, w.path) end
  else
    w = Exporter.writeNew(host, base, kept.text)
  end
  if not w.ok then return false, tostring(w.reason) end
  if trial and trial.text ~= kept.text then
    if not Identity.sameValues(trial.text, kept.text) then
      r.rejected[app.Refine.key(trial.text, trial.bucket, trial.signature)] = true
    end
    queueFileOp({ op = 'corbeille', name = trial.file, hash = trial.hash, expected = trial.text,
        why = 'essai de v' .. e.version .. ' trié' })
    e.trialFamily, e.trialInCar = trial.family, r.driven == e.version
    if e.trialInCar then r.driven = nil end
  end
  if not kept.all then
    pinRefused(r.kind, e, kept.refused)
    e.text, e.signature, e.family = kept.text, kept.signature, kept.family
    e.known = { label = 'réglages gardés', predicted = e.view.timeProposed,
      setup = physicalSetup(e.disc, kept.deltas, kept.compoundSlot), compoundIndex = kept.compoundIndex,
      factors = e.view.factorsUsed }
    e.fullGain, e.partial = e.originalView.timeCurrent - e.originalView.timeProposed, true
    e.deltas, e.compound, e.aids = kept.deltas, e.view.compound, e.view.aids
    e.changes, e.changeList = keptCount(e), e.view.changes
  end
  e.trial = nil
  e.file, e.path, e.hash, e.ownFile = w.name, w.path, Util.hashString(kept.text), true
  app.written[w.name] = e.hash; app.writtenGen = app.writtenGen + 1
  if r.kind == 'quali' then validatedPut(w.name, e.hash, e.version, e.bucket) end
  setLoadTarget(r.kind, e)
  -- tours roulés avec elle : calibration et validation en jeu (§14.1)
  if e.known then rememberSetup(e.signature, e.known) end
  local saved = { file = w.name, gain = e.gain, time = e.timeProposed }
  Store.put(app.store, storeKey('last', app.discovery, r.kind), saved, stamp())
  app.lastSaved = app.lastSaved or {}
  app.lastSaved[r.kind] = saved
  log('INFO', r.kind .. '_save', 'v' .. e.version .. ' validée, enregistrée : ' .. w.path)
  return true
end

-- Version validée : enregistrée, setup à charger, référence en mémoire (une référence figée n'est remplacée
-- qu'après déverrouillage ; la référence remplacée est gardée, rendue si la version est écartée après
-- l'essai). Renvoie l'entrée de la mémoire, ou nil (refus dit).
local function refineValidate(r, e)
  if e.status == 'écartée' then return nil end
  local expired = app.expired(r.kind, e, true)
  if expired then app.ui.message = expired return nil end
  local m = app.memory[e.group .. '|' .. e.bucket]
  -- audit C01 : le verrou est jugé sur la configuration finale (effets gardés seulement), calculée avant toute écriture ;
  -- une version partielle d'une référence figée ne la remplace pas
  local final, whyFinal = keptSetup(e)
  if final == nil then
    app.ui.message = 'v' .. e.version .. ' non validée : ' .. tostring(whyFinal) .. '.'
    return nil
  end
  local same = m ~= nil and m.text == final.text
  if m and m.locked then
    if same and m.file == e.file and m.hash == e.hash and e.status == 'validée' and Exporter.intact(host, m) then
      return m
    end
    app.ui.message = 'Setup figé pour ' .. memoryTitle(m) .. ' (' .. m.file .. ') : le déverrouiller d\'abord (Mémoire du circuit).'
    return nil
  end
  local ok, why = writeVersion(r, e, final)
  if not ok then
    app.ui.message = 'v' .. e.version .. ' non validée : écriture impossible (' .. tostring(why) .. ').'
    log('WARN', 'memory', app.ui.message)
    return nil
  end
  e.status, e.preview, e.snapshot, e.originalView = 'validée', nil, nil, nil
  r.waiting = nil
  if m and not same then e.replaced = m end
  local entry = { group = e.group, bucket = e.bucket, file = e.file, hash = e.hash, version = e.version,
    gain = e.gain, time = e.timeProposed, locked = same and m.locked or false, path = e.path, text = e.text,
    signature = e.signature,
    origin = e.origin, carId = e.carId, family = e.family }
  -- vos temps réels avec elle (09/11/2026) : même setup déjà en mémoire, les siens (les tours de ce lancement y sont déjà) ;
  -- sinon, les tours de ce lancement avec ce setup
  if same then
    entry.best, entry.mean, entry.laps = m.best, m.mean, m.laps
  else
    local f = e.family and app.recorder.laps.family[Recorder.bestKey(e.family, e.bucket)]
    local n, sum = app.Memory.pace(f)
    if f and e.group == 'course' and n > 0 then
      entry.mean, entry.laps = sum / n, n
    elseif f and e.group ~= 'course' then
      entry.best = minTime(app.Memory.best(f), f.best)
    end
  end
  memoryPut(entry)
  queueBackupCleanup()
  -- 1.5.3 (décisions de Vincent du 02/11/2026) : « Valider » met toujours la version gardée dans la voiture (après l'essai
  -- avec des effets refusés, ou validée sans essai) : l'affinage repart d'elle et vos tours la jugent
  local loadIt = not app.Loader.ready(host, app.currentSetupText(), e.text)
  local validated = 'v' .. e.version .. ' validée et enregistrée : ' .. e.file .. ' ; setup de référence ('
    .. memoryTitle(entry) .. (app.commitMemory(entry) and ') gardé en mémoire pour ce circuit. ' or ') pour cette séance. ')
  if loadIt and raceRunning() then
    -- course en cours (demande de Vincent du 05/11/2026) : rien dans la voiture avant l'arrivée
    app.ui.message = validated .. 'Course en cours : rien n\'est chargé avant l\'arrivée ; elle servira à votre prochaine '
      .. 'course.'
    log('INFO', 'memory', app.ui.message)
    return entry
  end
  if loadIt then
    -- dans la voiture en un clic ; refusé (hors du stand…) : le message de la validation reste, la raison est dite sous
    -- « Charger »
    requestLoad(r.kind)
    if app.loadCheck == nil then
      app.ui.message = validated .. (raceGrid() and 'Sur la grille avant le départ' or 'Au stand') .. ', menu de setup '
        .. 'ouvert : « Charger » pour la mettre dans la voiture ; l\'affinage repartira d\'elle.'
    end
    local requested = app.loadCheck ~= nil and app.saved[r.kind] ~= nil and app.loadCheck.path == app.saved[r.kind].path
    log('INFO', 'memory', validated .. (requested and 'Elle va dans la voiture.'
      or (app.loadNote and app.loadNote.text or 'Chargement refusé.')))
  else
    -- L'essai peut déjà avoir rejoint la Corbeille. La nouvelle référence vient d'être vérifiée
    -- dans la voiture et sur disque. La suite doit désigner ce fichier, jamais le nom de l'essai.
    app.loaded[r.kind] = { values = setupValues(e.text), name = e.file, family = e.family }
    app.lastLoadKind, r.driven, e.trialInCar = r.kind, e.version, nil
    app.inCar = nil
    app.ui.message = validated .. 'Elle est dans la voiture : l\'affinage repart d\'elle.'
    log('INFO', 'memory', app.ui.message)
  end
  return entry
end

-- Version écartée : jamais reproposée ; le setup à charger redevient la référence (s'il y en a une).
local function refineReject(r, e)
  local key = e.group .. '|' .. e.bucket
  local m = app.memory[key]
  if m and m.locked and (m.file == e.file or m.text == e.text) then
    app.ui.message = 'v' .. e.version .. ' est le setup figé (' .. memoryTitle(m) .. ') : le déverrouiller d\'abord.'
    return
  end
  -- Un refus retire la validation même si le disque conserve le fichier (copie manuelle ou CSP ancien).
  if r.kind == 'quali' and e.file and e.hash then app.forgetValidation(e.file, e.hash) end
  e.status, e.preview, e.snapshot, e.originalView = 'écartée', nil, nil, nil
  r.waiting = nil
  r.rejected[app.Refine.key(e.text, e.bucket, e.signature)] = true
  if e.trial then r.rejected[app.Refine.key(e.trial.text, e.bucket, e.trial.signature)] = true end
  if r.choice == e.version then r.choice = nil end
  -- son fichier, écrit à sa validation, part à la Corbeille voiture arrêtée (réponse de Vincent du 22/10/2026) ;
  -- un fichier enregistré à la main reste
  -- fichier d'essai (version essayée puis refusée en entier) : à la Corbeille aussi
  if e.trial and app.written[e.trial.file] == e.trial.hash then
    queueFileOp({ op = 'corbeille', name = e.trial.file, hash = e.trial.hash, expected = e.trial.text,
        why = 'essai de v' .. e.version .. ' non gardé' })
    if app.saved[r.kind] and app.saved[r.kind].name == e.trial.file then app.saved[r.kind] = nil end
    e.trial = nil
  end
  local recycle = e.file ~= nil and e.ownFile == true and e.hash ~= nil
  if recycle then queueFileOp({ op = 'corbeille', name = e.file, hash = e.hash, expected = e.text,
        why = 'v' .. e.version .. ' non gardée' }) end
  -- référence validée puis écartée (après l'essai) : la référence d'avant revient, sinon plus de référence
  if m and m.file == e.file and m.text == e.text then
    local previous = e.replaced
    if previous and previous.signature and not r.rejected[app.Refine.key(previous.text, previous.bucket, previous.signature)] then
      memoryPut(previous)
      m = previous
    else
      app.memory[key] = nil
      Store.remove(app.store, storeKey('mem', app.discovery, e.group, e.bucket))
      m = nil
    end
  end
  if e.file and app.store.dirty then
    app.store.requested = true
    app.storeFlush(true)
  end
  local back = m and m.text and m.signature and not r.rejected[app.Refine.key(m.text, m.bucket, m.signature)] and m or nil
  if back then
    setLoadTarget(r.kind, back)
  elseif app.saved[r.kind] and app.saved[r.kind].text == e.text then
    app.saved[r.kind] = nil
  end
  app.ui.message = 'v' .. e.version .. ' non gardée : ni réutilisée ni reproposée'
    .. (recycle and not Exporter.hasBin(host) and (' ' .. app.filesNote)
      or recycle and (' (son fichier ' .. e.file .. ' part à la Corbeille dès que la voiture est arrêtée).')
      or (e.file and (' (son fichier ' .. e.file .. ' reste : enregistré à la main).') or ' (jamais enregistrée).'))
    .. (back and (' Setup de référence à charger au stand : ' .. back.file .. '.') or ' Aucun setup de référence validé.')
    .. (r.driven == e.version and ' Elle est encore dans la voiture.'
      or ' SetupLab repart de votre setup actuel : nouvelle proposition avec vos prochains tours.')
  log('INFO', 'memory', app.ui.message)
  -- 1.5.3 (décision de Vincent du 02/11/2026) : la version refusée est dans la voiture : le setup d'avant y revient (la
  -- référence, sinon la copie de sauvegarde faite avant l'essai)
  if r.driven == e.version and not raceRunning() then
    local before = e.before
    if before then
      local okB, text = Util.call(Util.get(host.io, 'load'), before.path)
      if not (okB and type(text) == 'string' and Util.hashString(text) == before.hash) then before = nil end
    end
    -- mêmes valeurs que la référence : son propre fichier (l'affinage sait qu'il repart d'elle), pas sa copie
    if before and back and before.text == back.text then before = nil end
    if before then
      app.written[before.file] = before.hash; app.writtenGen = app.writtenGen + 1
      setLoadTarget(r.kind, before)
    end
    if app.saved[r.kind] then requestLoad(r.kind) end
  end
end

-- Essayer charge exactement la sélection affichée, après contrôle du modèle et du fichier.
local function refineTry(r, e)
  local expired = app.expired(r.kind, e, true) or app.setupProblem(e.text, e.disc)
  if expired then app.ui.message = expired return end
  if e.status ~= nil and e.status ~= 'essai' then
    app.ui.message = 'v' .. e.version .. ' : déjà ' .. tostring(e.status) .. '.'
    return
  end
  if raceRunning() then
    app.ui.message = 'v' .. e.version .. ' : pas d\'essai pendant la course (rien n\'est chargé avant l\'arrivée) ; validez-la '
      .. 'pour votre prochaine course.'
    return
  end
  local selected, why = keptSetup(e)
  if not selected then app.ui.message = why return end
  local reusable = e.trial and app.written[e.trial.file] == e.trial.hash and Exporter.intact(host, e.trial)
  if not reusable or e.trial.text ~= selected.text then
    if app.inert then
      app.ui.message = 'Essai impossible : ' .. app.inert
      return
    end
    local name = fileBase(r.kind, e.bucket) .. '_v' .. e.version .. '_' .. fileWords().trial
    local w = Exporter.writeNew(host, name, selected.text)
    if not w.ok then
      app.ui.message = 'v' .. e.version .. ' : essai impossible, écriture refusée (' .. tostring(w.reason) .. ').'
      return
    end
    local hash = Util.hashString(selected.text)
    app.written[w.name] = hash; app.writtenGen = app.writtenGen + 1
    if reusable and e.trial.file ~= w.name then
      queueFileOp({ op = 'corbeille', name = e.trial.file, hash = e.trial.hash, expected = e.trial.text,
        why = 'essai remplacé' })
    end
    if e.trial and e.trial.text ~= selected.text and r.driven == e.version then r.driven = nil end
    e.trial = { file = w.name, path = w.path, hash = hash, text = selected.text, signature = selected.signature, view = e.view,
      family = selected.family, bucket = e.bucket, origin = e.origin, carId = e.carId, conditions = e.conditions, inputs = e.inputs }
    if selected.all and e.known then
      rememberSetup(e.signature, e.known)
    elseif not selected.all and e.preview and e.preview.result then
      rememberSetup(selected.signature, { label = 'réglages gardés', predicted = e.view.timeProposed,
        setup = physicalSetup(e.disc, selected.deltas, selected.compoundSlot), compoundIndex = selected.compoundIndex,
        factors = e.view.factorsUsed })
    end
  end
  e.status = 'essai'
  setLoadTarget(r.kind, e.trial)
  app.ui.message = 'v' .. e.version .. ' en essai : ' .. e.trial.file .. ' ; roulez avec elle, puis validez-la (« Modifier… » '
    .. 'pour refuser un réglage).'
  log('INFO', 'refine', app.ui.message)
  -- 1.5.3 (décision de Vincent du 02/11/2026) : « Essayer » met la version dans la voiture, en un clic ; refusé (hors
  -- du stand…) : la raison est dite et le bouton « Charger » reste
  requestLoad(r.kind)
end

-- Garder ou refuser un réglage (clé d'item) ou un groupe entier (clé de groupe) d'une version en attente ou en essai ;
-- key = '*' : tous les réglages.
local function effectToggle(version, key, keep)
  local r = app.refine
  local e = r and refineEntry(r, version)
  if not (e and (e.status == nil or e.status == 'essai')) then return end
  local before = keptCount(e)
  app.Refine.toggle(e, key, keep)
  if before == keptCount(e) then return end
  local q, saved = app[r.kind], app.saved[r.kind]
  if q and q.decision == e then
    if saved and (saved.text == e.text or (e.preview and saved.text == e.preview.text)) then app.saved[r.kind] = nil end
    q.saveStatus, q.saved = nil, nil
  end
  local kept, n = keptCount(e)
  app.ui.message = 'v' .. e.version .. ' : ' .. kept .. ' réglage' .. (kept > 1 and 's' or '') .. ' gardé'
    .. (kept > 1 and 's' or '') .. ' sur ' .. n .. '.'
  app.updateSelection(r, e)
end

local function refineJudge(version, verdict)
  local r = app.refine
  local e = r and refineEntry(r, version)
  if not (e and e.signature and e.text) then
    app.ui.message = 'Version v' .. tostring(version) .. ' introuvable.'
    return
  end
  if (verdict == 'valider' or verdict == 'essayer') and keptCount(e) > 0 then
    if not app.preview(r, e, { refineJudge = { version = version, verdict = verdict } }) then return end
  end
  if verdict == 'valider' or (verdict == 'essayer' and keptCount(e) == 0) then
    local kept = keptCount(e)
    if kept == 0 then
      app.ui.message = 'v' .. e.version .. ' : aucun réglage gardé ; « Recommencer » pour ne pas la garder.'
      return
    end
    if refineValidate(r, e) then
      r.choice = e.version
      r.waiting = 'v' .. e.version .. ' validée : continuer l\'affinage ou la figer ?'
    end
  elseif verdict == 'essayer' then
    refineTry(r, e)
  elseif r.kind == 'race' and r.driven == e.version and raceRunning() then
    -- relecture du 14/11/2026 : écarter pendant la course la version en piste ne rechargeait rien (rien n'est chargé en
    -- course) et toute la course était perdue pour l'analyse (« parti d'une version non gardée ») ; à juger à l'arrivée
    app.ui.message = 'v' .. e.version .. ' est dans la voiture pendant la course : jugez-la à l\'arrivée (rien n\'est '
      .. 'chargé en course).'
  else
    refineReject(r, e)
  end
end

-- Figer (cadenas) : la référence de la séance et de l'état de piste est verrouillée, gardée en mémoire et
-- proposée au chargement ; l'affinage de ce genre s'arrête.
local function lockEntry(m, kind)
  if not Exporter.intact(host, m) or app.setupProblem(m.text) then
    app.ui.message = 'Fichier modifié. Actualisez la mémoire du circuit.'
    return false
  end
  m.locked = true
  memoryPut(m)
  local r = app.refine
  if r and r.active and r.kind == kind then refineStop() end
  if m.text and m.signature then setLoadTarget(kind, m) end
  local scope = app.commitMemory(m) and 'gardé en mémoire pour ce circuit et proposé à chaque visite.' or 'pour cette séance.'
  app.ui.message = 'Setup figé : ' .. m.file .. ' (' .. memoryTitle(m) .. '), ' .. scope
    .. ' Affinage arrêté pour cette séance ; « Déverrouiller » pour reprendre.'
  log('INFO', 'memory', app.ui.message)
  return true
end

local function refineLock(version)
  local r = app.refine
  local e = r and refineEntry(r, version)
  if not (e and e.signature and e.text) then
    app.ui.message = 'Version v' .. tostring(version) .. ' introuvable.'
    return
  end
  if e.status == 'écartée' then
    app.ui.message = 'v' .. version .. ' n\'est pas gardée : rien à figer.'
    return
  end
  if keptCount(e) == 0 then
    app.ui.message = 'v' .. e.version .. ' : aucun réglage gardé ; « Recommencer » pour ne pas la garder.'
    return
  end
  if not app.preview(r, e, { refineLock = version }) then return end
  local m = refineValidate(r, e)
  if m then lockEntry(m, r.kind) end
end

-- Réponse à la question posée après une validation (1.5.3) : continuer l'affinage à partir de la version validée,
-- ou la figer (cadenas : la référence de la séance est verrouillée, l'affinage s'arrête).
local function refineChoose(version, lock)
  local r = app.refine
  if not (r and r.choice ~= nil and r.choice == version) then return end
  local e = refineEntry(r, version)
  if lock then
    local m = e and app.memory[e.group .. '|' .. e.bucket]
    if not (m and m.file == e.file and m.text == e.text) then
      app.ui.message = 'Rien à figer : v' .. version .. ' n\'est plus la référence de cette séance.'
      return
    end
    if lockEntry(m, r.kind) then r.choice = nil end
    return
  end
  r.choice = nil
  r.due, r.nextAt = true, nil
  app.ui.message = 'Affinage ' .. COMPUTE[r.kind].label .. ' : il continue à partir de v' .. version
    .. ' ; nouvelle version avec vos prochains tours.'
  log('INFO', 'refine', app.ui.message)
end

local function memoryLock(key, locked)
  local m = app.memory[key]
  if m == nil then return end
  if locked then
    lockEntry(m, memoryKind(m.group))
    return
  end
  m.locked = false
  memoryPut(m)
  app.commitMemory(m)
  app.ui.message = 'Setup déverrouillé (' .. memoryTitle(m) .. ') : ' .. (app.auto and 'l\'affinage automatique reprend.'
    or 'cocher « SetupLab actif » pour reprendre l\'affinage automatique.')
  log('INFO', 'memory', app.ui.message)
end

local function memoryLoad(key)
  local m = app.memory[key]
  if not (m and m.text and m.signature) then
    app.ui.message = 'Chargement impossible : ' .. tostring(m and m.problem or 'setup absent de la mémoire') .. '.'
    return
  end
  local kind = memoryKind(m.group)
  setLoadTarget(kind, m)
  requestLoad(kind, 'memory')
end

-- Le chargement peut être accepté avant que les valeurs de la voiture changent.
function app.setupWait()
  if app.loadCheck then return app.Loader.waiting(app.loadCheck) end
  local r = app.refine
  if r and r.active and (r.needsDiscovery or r.raceSource) then return 'Découverte en cours…' end
  return nil
end

-- Lors d'une relecture, le résumé peut garder la liste précédente. Aucune action ne doit en partir.
function app.raceWaiting()
  if app.inert then return app.inert end
  local checking = app.setupWait()
  if checking then return checking end
  if app.discoveryState == 'failed' then return 'Découverte interrompue : ' .. tostring(app.discoveryError) end
  if app.discoveryState ~= 'done' or not app.discovery then return 'Découverte en cours…' end
  return nil
end

-- Le menu ne propose que les versions dont la validation et la provenance sont vérifiées.
local function raceChoices()
  if app.raceWaiting() then return {} end
  local inCar = qualiInCar()
  local list = {}
  for _, f in ipairs(qualiFiles()) do
    if not f.trial then
      list[#list + 1] = { file = f.file, version = f.version, hash = f.hash,
        loadable = f.hash ~= nil and app.written[f.file] == f.hash, inCar = inCar ~= nil and inCar.file == f.file }
    end
  end
  table.sort(list, function(x, y)
    if x.version ~= y.version then return x.version > y.version end
    return x.file < y.file
  end)
  return list
end
app.raceChoices = raceChoices

-- « Partir de la qualif vN » : elle va dans la voiture (un clic) et l'affinage de la course démarre ; déjà dans la voiture :
-- l'affinage démarre. Renvoie vrai si l'affinage de la course doit démarrer.
local function raceFrom(file)
  local waiting = app.raceWaiting()
  if waiting then
    app.ui.message = waiting
    return false
  end
  local choice
  for _, c in ipairs(raceChoices()) do
    if c.file == file then choice = c end
  end
  if choice == nil then
    app.ui.message = 'Départ de la course impossible : ' .. tostring(file) .. ' n\'est plus dans le dossier des setups.'
    return false
  end
  if not choice.loadable then
    app.ui.message = 'Version non validée pour ce tracé et cet état de piste.'
    return false
  end
  local d = app.discovery
  local folder = Exporter.targetFolder(host)
  local path = folder and (folder .. '/' .. file)
  local ok, text = false, nil
  if path then ok, text = Util.call(Util.get(host.io, 'load'), path) end
  if not (ok and type(text) == 'string' and Util.hashString(text) == choice.hash and d and d.setup)
      or app.setupProblem(text, d) then
    app.ui.message = 'Chargement impossible : ' .. tostring(file) .. ' a changé depuis sa validation.'
    return false
  end
  if choice.inCar and app.Loader.ready(host, app.currentSetupText(), text) then return true end
  setLoadTarget('quali', { file = file, path = path, text = text, hash = choice.hash, origin = 'memory',
    bucket = app.wet and app.wet.state or 'sec', signature = (fileSignatures(d, setupValues(text))) })
  requestLoad('quali', 'memory')
  return app.loadCheck ~= nil and app.loadCheck.path == path
end

local function startChoose(kind, mode)
  local d = app.discovery
  if mode ~= 'mine' and not (d and d.setup and app.discoveryState == 'done') then
    app.ui.message = 'Départ impossible : découverte en cours.'
    return
  end
  local label = COMPUTE[kind].label
  -- audit F07 (ET07) : le nouveau départ est préparé d'abord (setup par défaut écrit, référence trouvée) ; l'affinage
  -- en cours n'est abandonné qu'une fois le départ possible
  local rec, m
  if mode == 'default' then
    local text, values = defaultSetup(d)
    if text == nil then
      app.ui.message = 'Setup par défaut impossible : ' .. tostring(values) .. '.'
      return
    end
    -- Réutilisation du fichier par défaut uniquement si le carburant et toutes les autres sections sont identiques.
    local hash = Util.hashString(text)
    local w = nil
    local folder = Exporter.targetFolder(host)
    local same = fileWords().default .. '.ini'
    if folder and app.written[same] then
      local okL, old = Util.call(Util.get(host.io, 'load'), folder .. '/' .. same)
      if okL and type(old) == 'string' and Util.hashString(old) == app.written[same] then
        if old == text then w = { ok = true, name = same, path = folder .. '/' .. same } end
      end
    end
    w = w or Exporter.writeNew(host, fileWords().default, text)
    if not w.ok then
      app.ui.message = 'Setup par défaut impossible : écriture refusée (' .. tostring(w.reason) .. ').'
      return
    end
    app.written[w.name] = hash; app.writtenGen = app.writtenGen + 1
    rec = { file = w.name, path = w.path, text = text, hash = hash, bucket = app.wet.state,
      signature = signatureOf(d.setup.spinners, values, d.compoundIndex), carId = d.car and d.car.id }
  elseif mode == 'reference' then
    m = app.memory[memoryGroup(kind) .. '|' .. app.wet.state]
    if not (m and m.text) and kind ~= 'race' then m = app.memory['essai|' .. app.wet.state] end
    if not (m and m.text and m.signature) then
      app.ui.message = 'Départ impossible : aucune référence validée sur ce circuit.'
      return
    end
    if not Exporter.intact(host, m) or app.setupProblem(m.text) then
      app.ui.message = 'Fichier modifié. Actualisez la mémoire du circuit.'
      return
    end
  end
  -- un nouveau départ : vos retouches gardées et le setup chargé d'avant ne comptent plus ; un chargement en attente non
  -- plus ; les fichiers d'essai de l'affinage d'avant (versions jamais validées) partent à la Corbeille
  app.pins[kind], app.loaded[kind] = {}, nil
  app.loadNote = nil
  local old = app.refines[kind]
  for _, e in ipairs(old and old.history or {}) do
    if e.version and e.status == 'essai' and e.trial and app.written[e.trial.file] == e.trial.hash then
      queueFileOp({ op = 'corbeille', name = e.trial.file, hash = e.trial.hash, expected = e.trial.text,
        why = 'essai de v' .. e.version .. ' abandonné (nouveau départ)' })
    end
  end
  app.refines[kind] = nil
  if kind ~= sessionKind() then app.manualKind = kind end
  -- audit F02 (ET06) : « déjà dans la voiture » se juge sur les crans lus maintenant, pas sur la découverte (qui peut
  -- dater d'avant une retouche au menu d'AC)
  local live = (mode == 'default' or mode == 'reference') and app.currentSetupText() or nil
  if mode == 'default' then
    setLoadTarget(kind, rec)
    app.start[kind] = { mode = 'default', signature = rec.signature, file = rec.file, text = rec.text,
      ready = app.Loader.ready(host, live, rec.text) }
    app.ui.message = 'Départ : setup par défaut de la voiture, écrit dans ' .. rec.file .. ' ; il va dans la voiture ('
      .. loadPlace() .. ', menu de setup ouvert) et l\'affinage ' .. label .. ' partira de lui.'
  elseif mode == 'reference' then
    setLoadTarget(kind, m)
    app.start[kind] = { mode = 'reference', signature = m.signature, file = m.file, text = m.text,
      ready = app.Loader.ready(host, live, m.text) }
    app.ui.message = 'Départ : votre référence ' .. m.file .. (app.start[kind].ready and ', déjà dans la voiture.'
      or (' ; elle va dans la voiture (' .. loadPlace() .. ', menu de setup ouvert) et l\'affinage partira d\'elle.'))
  else
    app.start[kind] = { mode = 'mine', ready = true }
    app.saved[kind] = nil
    app.ui.message = 'Départ : votre setup actuel (celui qui est dans la voiture). L\'affinage ' .. label .. ' part de lui.'
  end
  log('INFO', 'start', app.ui.message)
  -- l'affinage repart de ce point de départ ; choisir un départ active SetupLab
  local r = app.refine
  if r and r.active then refineStop() end
  app.auto = true
  refineStart(kind)
  -- 1.5.3 (décision de Vincent du 02/11/2026) : la référence ou le setup par défaut choisi va dans la voiture en un
  -- clic ; refusé (hors du stand…) : la raison est dite et le bouton « Charger » reste
  local s = app.start[kind]
  if s and not s.ready and (mode == 'reference' or mode == 'default') then requestLoad(kind) end
end

local function autoToggle()
  app.auto = not app.auto
  if app.auto then
    local kind = autoKind()
    app.ui.message = 'SetupLab actif : affinage automatique du setup ' .. COMPUTE[kind].label .. ' (séance : '
      .. groupLabel(memoryGroup(kind)) .. ') dès la fin de la découverte ; chaque setup proposé est annoncé à l\'écran, '
      .. 'rien n\'est enregistré avant « Valider ».'
    -- en pause (en ligne, replay) : dit tel quel, l'affinage attend la fin de la pause (constat du 03/11/2026)
    if app.inert then app.ui.message = 'SetupLab actif, mais en pause : ' .. app.inert end
  else
    local r = app.refine
    if r and r.active then refineStop() end
    app.ui.message = 'SetupLab en veille : rien n\'est calculé ni enregistré tout seul (les tours restent analysés).'
  end
  log('INFO', 'auto', app.ui.message)
end

-- SetupLab actif : affinage du genre de la séance, sauf setup figé pour cette séance et cet état de piste ;
-- nouvelle séance (essai -> qualification -> course) : l'affinage suit le genre.
local function autoTick()
  if not app.auto or app.inert or app.discoveryState ~= 'done' or app.setupWait() then return end
  -- nouvelle séance lue mais pas encore confirmée (deuxième relecture du contexte) : rien avant sa découverte, sinon
  -- l'affinage de la nouvelle séance partirait sur l'ancienne découverte, avec la clé de l'ancienne séance
  if app.pendingSessionKey or (app.context and app.context.conditionsKey and app.context.conditionsKey ~= app.conditionsKey) then
    return
  end
  local kind = autoKind()
  local r = app.refine
  local m = app.memory[memoryGroup(kind) .. '|' .. app.wet.state]
  if m and m.locked then
    if r and r.active and r.kind == kind then
      refineStop()
      app.ui.message = 'Setup figé pour ' .. memoryTitle(m) .. ' (' .. m.file .. ') : affinage arrêté.'
    end
    return
  end
  if r and r.active and r.kind == kind then return end
  if r and r.active then refineStop() end
  refineStart(kind)
end
app.autoTick = function()
  local ok, err = pcall(autoTick)
  if not ok then
    app.perf.errors = app.perf.errors + 1
    app.auto = false
    app.ui.message = 'SetupLab mis en veille : erreur interne (' .. Util.truncate(tostring(err), K.textMax.error) .. ').'
    log('ERROR', 'auto', err)
  end
end
app.autoKind, app.memoryGroupOf, app.customName = autoKind, memoryGroup, customName

-- Un réglage changé : validé, gardé (réglages modifiables), journalisé.
local function applySetting(key, value)
  for _, def in ipairs(Config.settings) do
    if def.key == key then
      local valid = Config.validateOne(def, value)
      app.settings[key] = valid
      local editable = {}
      for _, name in ipairs(Config.EDITABLE) do editable[name] = app.settings[name] end
      Store.put(app.store, 'settings', editable)
      app.store.requested = true
      log('INFO', 'setting', def.label .. ' : ' .. tostring(valid))
      -- mode en ligne : changé même en pause (seule exception), écrit tout de suite et pris en compte dès l'image suivante
      if key == 'onlineActive' then
        app.storeFlush(true, true)
        app.nextContextAt = 0
      end
    end
  end
end

-- constat du chargement : aussi suivi fenêtres fermées (boucle de calcul), pas seulement quand l'interface est dessinée
app.loadTick = loadTick

-- Calcul en attente de la découverte : lancé à sa fin, fenêtres ouvertes ou non (audit P02 du 21/12/2026 : appelé aussi
-- par la boucle de calcul, plus seulement par l'interface).
function app.launchPending()
  if not next(app.pendingComputes) or app.discoveryState == 'running' or app.setupWait() then return end
  local pending = app.pendingComputes
  app.pendingComputes = {}
  for _, kind in ipairs({ 'quali', 'race' }) do
    if pending[kind] and app.discoveryState == 'done' then
      startCompute(kind, true)
    elseif pending[kind] then
      app.ui.message = 'Calcul ' .. COMPUTE[kind].label .. ' non lancé : découverte interrompue.'
    end
  end
end

local function handleIntents(intents)
  app.uiDrawFrame = app.frameNo or 0
  if next(intents) == nil then
    if app.loadCheck then loadTick() end
    if next(app.pendingComputes) then app.launchPending() end
    return
  end
  if intents.setting or intents.raceLaps ~= nil or intents.memoryLock or intents.refineChoice or intents.start
    or intents.refineLock or intents.refineJudge or intents.effect or intents.updateApply or intents.copyReport
    or intents.copyLap or intents.updateCopyLink or intents.openURL then
    local reason = Exporter.replayBlocker(host, true)
    if reason then
      app.ui.message = 'Indisponible : ' .. reason
      return
    end
  end
  if intents.setting and (not app.inert or intents.setting.key == 'onlineActive') then
    applySetting(intents.setting.key, intents.setting.value)
    app.invalidate('quali')
    app.invalidate('race')
  end
  if intents.raceLaps ~= nil then
    local n = tonumber(intents.raceLaps)
    if n and n >= 1 and n <= K.raceMaxLaps and n == math.floor(n) then
      app.raceLaps = n
      app.invalidate('race')
      app.clearDistanceNotice()
      app.raceLapsTyped = true
      local key = storeKey('rlaps', app.discovery)
      app.raceLapsKey = key
      local pending = key and Store.put(app.store, key, { laps = n }, stamp())
      app.store.requested = pending
      if pending then app.storeFlush(true) end
      app.showDistanceNotice()
    else
      app.ui.message = 'Nombre de tours de course refusé : entier de 1 à ' .. K.raceMaxLaps .. '.'
    end
  end
  local checking, before = app.setupWait(), app.loadCheck
  loadTick()
  if (checking or app.setupWait()) and (intents.raceStart or intents.qualiStart or intents.refineStart or intents.start) then
    -- Après confirmation, un passage à l'autre mode emporte la relecture. Aucun calcul avant sa fin.
    -- Une demande de chargement en cours ou liée à un fichier de départ ne peut pas être remplacée ainsi.
    local r = app.refine
    if before or not (r and r.active and r.needsDiscovery and not r.raceSource and r.kind ~= intents.refineStart) then
      intents.refineStart = nil
    end
    intents.raceStart, intents.qualiStart, intents.start = nil, nil, nil
    app.ui.message = app.setupWait() or app.ui.message
  end
  app.launchPending()
  if intents.rediscover and not app.inert then
    -- relancée à la demande : tout est relu (fichiers de la voiture, ligne IA)
    app.readCache = {}
    log('INFO', 'rediscover', 'Découverte relancée à la demande')
    startDiscovery()
  end
  if intents.saveCopy then saveCopy() end
  if intents.storeReset then
    if not Exporter.replayBlocker(host) and Store.reset(app.store) then
      app.store.requested = true
      app.ui.message = app.storeFlush(true) and 'Mémoire de SetupLab réinitialisée.' or Store.notice(app.store)
    else
      app.ui.message = 'Mémoire de SetupLab : rien à remettre à zéro.'
    end
    log('INFO', 'store', app.ui.message)
  end
  -- calcul de course demandé pendant l'affinage du tour rapide (constat de Vincent du 02/11/2026 : la carte d'étape
  -- attendait une v3) : la course devient l'affinage en cours et part tout de suite du setup de qualification de la
  -- voiture ; le tour rapide garde ses versions (repris plus tard depuis l'onglet QUALIF)
  if intents.raceFrom and not app.inert then
    if raceFrom(intents.raceFrom) then intents.refineStart = 'race' end
  end
  -- « Reprendre ma course vN » (1.5.3) : la course validée va dans la voiture et son affinage reprend d'elle
  if intents.raceResume and not app.inert then
    local waiting = app.raceWaiting()
    if waiting then
      app.ui.message = waiting
    elseif intents.raceResume ~= 'course|' .. app.wet.state then
      app.ui.message = 'Version non validée pour ce tracé et cet état de piste.'
    else
      local m = app.memory[intents.raceResume]
      memoryLoad(intents.raceResume)
      if (app.loadCheck ~= nil and m and app.loadCheck.path == m.path)
          or (Exporter.intact(host, m) and app.Loader.ready(host, app.currentSetupText(), m.text)) then
        intents.refineStart = 'race'
      end
    end
  end
  -- « Calculer le setup course » (intention générique raceStart) pendant l'affinage du tour rapide : la course devient
  -- l'affinage en cours
  if intents.raceStart and app.refine and app.refine.active and app.refine.kind ~= 'race' then
    intents.raceStart, intents.refineStart = nil, 'race'
  end
  -- changement d'affinage (course <-> tour rapide) : le calcul en cours de l'affinage d'avant est interrompu (refait à sa
  -- reprise) ; le nouveau part tout de suite au lieu d'attendre derrière lui (constat de Vincent du 02/11/2026, premier
  -- setup immédiat coché : la v3 du tour rapide, 1200 évaluations, passait avant la course)
  local old = app.refine
  if intents.refineStart == 'race' and old and old.active and old.kind ~= 'race' and old.phase == 'calcul' then
    local rr = app.refines.race
    local trialOpen = false
    if rr and rr.sessionKey == app.conditionsKey then
      for _, e in ipairs(rr.history or {}) do trialOpen = trialOpen or (e.version ~= nil and e.status == 'essai') end
    end
    if raceBlocker() == nil and not trialOpen then
      intents[old.kind .. 'Cancel'] = true
      log('INFO', 'refine', 'Calcul ' .. COMPUTE[old.kind].label .. ' de l\'affinage interrompu : l\'affinage '
        .. COMPUTE.race.label .. ' passe d\'abord (repris avec l\'affinage ' .. COMPUTE[old.kind].label .. ')')
    end
  end
  for _, kind in ipairs({ 'quali', 'race' }) do
    if intents[kind .. 'Start'] then startCompute(kind) end
    if intents[kind .. 'Cancel'] and app.pendingComputes[kind] then
      app.pendingComputes[kind] = nil
      log('INFO', kind, 'Calcul ' .. COMPUTE[kind].label .. ' en attente annulé')
    end
    if intents[kind .. 'Cancel'] and app[kind] and app[kind].state == 'running' then
      Util.schedulerCancel(app.scheduler, kind)
      log('INFO', kind, 'Calcul ' .. COMPUTE[kind].label .. ' annulé')
    end
    if intents[kind .. 'Save'] then
      -- une erreur interne se voit sous le bouton, jamais un clic sans effet (constat du 21/10/2026)
      local ok, err = pcall(saveResult, kind)
      if not ok then
        app.perf.errors = app.perf.errors + 1
        app.ui.message = 'Enregistrement interrompu par une erreur interne : ' .. Util.truncate(tostring(err), K.textMax.error)
        if app[kind] then app[kind].saveStatus = { ok = false, text = app.ui.message } end
        log('ERROR', kind .. '_save', app.ui.message)
      end
    end
  end
  -- nom du setup et case « SetupLab actif » : permis même en mode inerte (rien ne part tant qu'il dure)
  if intents.name then
    app.names[intents.name.kind] = Util.truncate(tostring(intents.name.text), K.nameMaxChars * 4)
  end
  if intents.autoToggle then autoToggle() end
  -- en pause, le seul réglage « Actif en ligne » reste modifiable (on le coche une fois connecté au serveur)
  local onlineSetting = intents.setting and intents.setting.key == 'onlineActive'
  if app.inert and (intents.calibrate or intents.validate or (intents.setting and not onlineSetting) or intents.copyLap
      or intents.load
      or intents.refineStart or intents.refineJudge or intents.refineLock or intents.memoryLoad or intents.memoryLock
      or intents.start or intents.refineChoice or intents.raceFrom or intents.raceResume or intents.updateApply) then
    app.ui.message = 'Indisponible : ' .. app.inert
    return
  end
  if intents.refineStop then
    refineStop()
    app.manualKind = nil
    -- SetupLab actif : arrêter l'affinage le met en veille (sinon il repartirait tout seul)
    if app.auto then
      app.auto = false
      app.ui.message = app.ui.message .. ' SetupLab en veille : cocher « SetupLab actif » pour reprendre.'
    end
  end
  -- point de départ (carte d'étape) : { kind, mode } ou le mode seul (genre de la séance) ; startReset : à choisir de nouveau
  if intents.startReset then app.start[intents.startReset] = nil end
  if intents.start then
    local s = intents.start
    local kind = type(s) == 'table' and s.kind or autoKind()
    local proceed = true
    if type(s) == 'table' and s.adopt then
      local unlock = intents.memoryLock
      if unlock and unlock.locked == false then
        local m = app.memory[unlock.key]
        if m and m.modified and m.bucket == app.wet.state and memoryKind(m.group) == kind then
          proceed = app.adoptMemory(kind, m)
          intents.memoryLock = nil
        else
          proceed = false
        end
      else
        proceed = app.adoptMemory(kind)
      end
    end
    if proceed then startChoose(kind, type(s) == 'table' and s.mode or s) end
  end
  -- affinage lancé à la main depuis un onglet : il part du setup qui est dans la voiture, sauf départ déjà choisi
  if intents.refineStart then
    local kind = intents.refineStart
    if kind ~= 'race' and app.start[kind] == nil then app.start[kind] = { mode = 'mine', ready = true } end
    app.manualKind = kind ~= sessionKind() and kind or nil
    -- départ de la course choisi (« Affiner pendant la course », « Partir de la qualif vN », « Reprendre ma course vN ») :
    -- il active SetupLab, comme le choix d'un départ du tour rapide (constat de Vincent du 05/11/2026 : l'interrupteur
    -- restait en veille)
    if kind == 'race' and (intents.raceSession or intents.raceFrom or intents.raceResume) and not app.auto then
      app.auto = true
      log('INFO', 'auto', 'SetupLab actif : départ de la course choisi')
    end
    refineStart(kind)
    -- course demandée d'un clic : un calcul tout de suite, même en reprenant un affinage qui a déjà des versions
    local r = app.refine
    if kind == 'race' and r and r.kind == 'race' and r.active and not intents.raceSession then
      if app.loadCheck and (intents.raceFrom or intents.raceResume) then
        app.loadCheck.raceStart = r
        Util.schedulerCancel(app.scheduler, 'race')
        app.pendingComputes.race, app.race = nil, nil
        r.phase, r.waiting = 'tours', nil
        app.ui.message = app.Loader.waiting(app.loadCheck)
      end
      r.forceNext, r.due, r.nextAt = true, true, nil
    end
    if kind == 'race' and intents.raceSession and r and r.kind == 'race' and r.active and raceIn() then
      app.ui.message = 'Affinage course lancé : SetupLab analyse vos tours de course (trafic et incidents compris) et calcule '
        .. 'le setup à l\'arrivée, pour votre prochaine course. Rien n\'est chargé pendant la course.'
      log('INFO', 'refine', app.ui.message)
    end
  end
  if intents.effect then effectToggle(intents.effect.version, intents.effect.key, intents.effect.keep) end
  if intents.refineJudge then refineJudge(intents.refineJudge.version, intents.refineJudge.verdict) end
  -- nombre de tours de la course (garde de course), gardé pour ce circuit

  if intents.raceRefLoad and not app.raceWaiting() then
    local _, key = raceReference()
    if key then memoryLoad(key) end
  end
  if intents.refineLock then refineLock(intents.refineLock) end
  if intents.refineChoice then refineChoose(intents.refineChoice.version, intents.refineChoice.lock) end
  if intents.memoryLock then memoryLock(intents.memoryLock.key, intents.memoryLock.locked) end
  if intents.memoryLoad then memoryLoad(intents.memoryLoad) end
  if intents.calibrate and not startCalibration() then
    app.ui.message = 'Calibration impossible : aucun tour valide avec un setup connu.'
  end
  if intents.copyLap then copyLap() end
  local canApply = app.updater.state == 'available' or (app.updater.state == 'failed' and not app.updater.wrote)
  if intents.updateApply and canApply and not (carAtPit() and carStopped()) then
    app.ui.message = 'Mise à jour : au stand, voiture arrêtée (CSP recharge SetupLab juste après).'
  elseif intents.updateApply and canApply then
    -- Avant un rechargement, conserver les décisions en attente si le stockage est accessible.
    if app.store.value and app.store.dirty and not app.storeFlush(true) then
      app.ui.message = Store.notice(app.store) or 'Sauvegarde en attente.'
      return
    end
    local okA, appDir = Util.call(Util.get(host.ac, 'getFolder'), Util.get(Util.get(host.ac, 'FolderID'), 'ScriptOrigin'))
    local okT, tempDir = Util.call(Util.get(host.ac, 'getFolder'), Util.get(Util.get(host.ac, 'FolderID'), 'AppDataTemp'))
    local version = app.updater.info and app.updater.info.version
    log('INFO', 'update', 'Mise à jour vers ' .. tostring(version) .. ' : téléchargement')
    Updater.apply(app.updater, host, { app = okA and appDir or nil, temp = okT and tempDir or nil,
      canWrite = function()
        if app.released then return false, 'état de la séance illisible' end
        local replay = Exporter.replayBlocker(host)
        if replay then return false, replay .. ' : réessayez au stand, voiture arrêtée' end
        return carAtPit() and carStopped(), nil
      end }, Config.version,
      function(ok, why, mixed)
        if ok then
          app.ui.message = app.updater.restartHint
            or 'Mise à jour ' .. tostring(version) .. ' installée : CSP recharge SetupLab, qui revient en veille.'
          log('INFO', 'update', app.ui.message)
          local failed = app.updater.staleFailed
          if failed and #failed > 0 then
            log('WARN', 'update', 'Anciens fichiers non retirés (' .. #failed .. ') : ' .. table.concat(failed, ', '))
          end
        else
          app.ui.message = 'Mise à jour impossible : ' .. tostring(why) .. '.'
            .. (mixed and (' Réinstallez SetupLab à la main depuis ' .. tostring(app.updater.info and app.updater.info.page)
              .. '.') or '')
          log(mixed and 'ERROR' or 'WARN', 'update', app.ui.message)
        end
      end)
  end
  if intents.updateCopyLink and app.updater.info then
    local okC, copied = host.clipboard(app.updater.info.page)
    app.ui.message = okC and copied ~= false and 'Lien de la page de la mise à jour copié.' or 'Copie du lien impossible.'
  end
  -- section « WHK Racing » (2.0.5) : navigateur ouvert sur un clic, voiture arrêtée, adresses de Config.whk seulement ;
  -- sans os.openURL, le lien est copié
  if intents.openURL then
    local url = intents.openURL
    if not Config.whkUrlAllowed(url) then
      log('WARN', 'ui', 'Lien refusé : ' .. tostring(url))
    elseif not carStopped() then
      app.ui.message = 'Liens : voiture arrêtée seulement.'
    elseif host.openPage(url) then
      app.ui.message = 'Lien ouvert dans votre navigateur.'
    else
      local okC, copied = host.clipboard(url)
      app.ui.message = okC and copied ~= false and 'Ouverture du navigateur impossible : lien copié, à coller dans votre navigateur.'
        or 'Ouverture du navigateur impossible.'
    end
  end
  if intents.pinsClear then
    app.pins[intents.pinsClear] = {}
    app.ui.message = 'Retouches libérées : le prochain calcul peut de nouveau changer tous les réglages.'
    log('INFO', 'pins', app.ui.message)
  end
  -- un clic (1.5.3)
  if intents.load then requestLoad(intents.load) end

  if intents.validate then
    if not startValidation(intents.validate) then
      app.ui.message = 'Validation en jeu (§14.1) : 1. un tour propre avec le setup d\'origine ; 2. enregistrer le setup '
        .. 'proposé puis le charger dans le menu de setup ; 3. un tour propre avec lui. Le gain mesuré est alors comparé au gain prévu.'
    end
  end
  if intents.copyReport then
    if app.report == nil then
      app.ui.message = app.discoveryState == 'done' and 'Rapport en cours de préparation, réessayer dans un instant.'
        or 'Aucun rapport : la découverte n\'est pas terminée.'
    else
      local ok, result = host.clipboard(app.report)
      if ok and result ~= false then
        app.ui.message = 'Rapport copié dans le presse-papiers (' .. #app.report .. ' caractères'
          .. (app.reportTruncated and ', tronqué' or '') .. ').'
      else
        app.ui.message = 'Copie impossible : ' .. tostring(ok and 'refusée par CSP' or result)
        log('WARN', 'clipboard', app.ui.message)
      end
    end
  end
end
app.handleIntents = handleIntents

-- ---------------------------------------------------------------------------
-- Cycle de vie
-- ---------------------------------------------------------------------------

local function release()
  if app.released then return end
  app.released = true
  -- audit L03 : SpotterEngineer ne garde pas l'état d'un script déchargé
  if app.companion then pcall(app.Companion.publishIdle, app.companion, host) end
  -- dernières entrées (tour compté, réglage) écrites avant le déchargement de l'app (jamais en mode inerte)
  if not app.inert then pcall(app.storeFlush, true) end
  Util.schedulerCancel(app.scheduler)
  for _, dispose in ipairs(app.disposers) do pcall(dispose) end
  app.disposers = {}
end

SETUPLAB = { app = app, release = release, version = Config.version }

app.clock, app.clockReason, app.clockSource = Caps.makeClock(host.ffi, host.preciseClock)
app.static = Caps.probeStatic(host)
log('INFO', 'start', Config.appName .. ' ' .. Config.version .. ' démarré ; CSP ' .. tostring(app.static.version)
  .. ' build ' .. tostring(app.static.versionCode))
if app.clock == nil then log('WARN', 'clock', 'Horloge précise indisponible (' .. tostring(app.clockReason) .. ') : repli quota') end
app.utcOffset, app.utcOffsetReason, app.utcOffsetSource = Caps.makeUtcOffset(host.ffi, host.osDate)
if app.utcOffset == nil then
  log('WARN', 'clock', 'Heure locale indisponible (' .. tostring(app.utcOffsetReason) .. ') : noms de fichiers en UTC')
elseif app.utcOffsetSource == 'os.date' then
  log('INFO', 'clock', 'Heure locale de Windows lue par os.date ; GetLocalTime bloquée par CSP')
end
do
  local ok, token = Util.call(Util.get(host.ac, 'onRelease'), release)
  if ok and Caps.isCallable(token, host.ffi) then app.disposers[#app.disposers + 1] = token end
end

-- ---------------------------------------------------------------------------
-- Rappels du manifest (méthodes de la table CSP « script »)
-- ---------------------------------------------------------------------------

-- CSP appelle la boucle soit via [SIM_CALLBACKS] UPDATE (script.SETUPLAB__UPDATE), soit via
-- script.update (convention des apps installées, dont ACAdvancedIA validée en jeu). Les deux sont
-- déclarées ; la première source qui appelle est retenue et l'autre ignorée : exactement une
-- tranche par frame quel que soit le mécanisme. Si la source retenue cesse d'être appelée alors
-- que l'autre continue (K.loopSwitchCalls appels d'affilée), la boucle bascule sur l'autre.
-- La source retenue figure dans la fenêtre debug et le rapport J0.
local function tick(source, dt)
  if app.released then return end
  if app.updateSource ~= source then
    if app.updateSource ~= nil then
      app.otherSourceCalls = app.otherSourceCalls + 1
      if app.otherSourceCalls < K.loopSwitchCalls then return end
    end
    app.updateSource, app.otherSourceCalls = source, 0
    log('INFO', 'loop', 'Boucle de calcul appelée par ' .. source)
  end
  app.otherSourceCalls = 0
  local perf = app.perf
  if app.inert or not app.clock then
    perf.window = nil
  elseif (app.frameNo or 0) > 0 then
    Util.noteFrame(perf, frameCost, app.contextKey, app.conditionsKey, app.companionUsing == true)
  end
  perf.lastMs = frameCost
  perf.avgMs = Util.ema(perf.avgMs, frameCost, K.perfEmaAlpha)
  if frameCost > perf.maxMs then perf.maxMs = frameCost end
  -- garde : le coût de l'app hors de sa propre tranche de calcul (fenêtres, lecture du contexte, fin de tour) ; sinon une
  -- fenêtre ouverte plus une tranche faisaient sauter une tranche sur deux
  perf.skipNext = frameCost - (perf.frameSliceMs or 0) > app.settings.frameGuardMs
  perf.frameSliceMs = 0
  frameCost = 0
  local ok, err = measure(update, dt)
  if not ok then
    perf.errors = perf.errors + 1
    log('ERROR', 'update', err)
  end
end

function script.SETUPLAB__UPDATE(dt)
  tick('SIM_CALLBACKS UPDATE', dt)
end

function script.update(dt)
  tick('script.update', dt)
end

function script.SETUPLAB__MAIN(_)
  if app.released then return end
  -- fenêtre du menu de setup dessinée à cette image : la fenêtre en piste lui laisse la main (une seule par image)
  app.mainDrawFrame = app.frameNo or 0
  local intents = {}
  local ok, err = measure(Ui.main, host, app, intents)
  if not ok then
    app.perf.errors = app.perf.errors + 1
    log('ERROR', 'ui_main', err)
  end
  local okI, errI = measure(handleIntents, intents)
  -- état du stand après les clics de l'image (un setup validé à l'instant est déjà « à charger »)
  measure(loadReadiness)
  if not okI then
    app.perf.errors = app.perf.errors + 1
    app.ui.message = 'Erreur interne : ' .. Util.truncate(tostring(errI), K.textMax.error)
    log('ERROR', 'intents', errI)
  end
end

-- Fenêtre en piste (demande de Vincent du 05/11/2026 : en course, on part sur la grille, sans menu de setup) : la même
-- interface que la fenêtre du menu de setup, ouverte depuis la barre d'apps en roulant. Une seule des deux dessine à
-- chaque image : celle du menu de setup, dessinée à cette image ou à la précédente, garde la main (les clics et l'état de
-- l'interface ne sont jamais traités deux fois).
function script.SETUPLAB__TRACK(_)
  if app.released then return end
  if app.mainDrawFrame ~= nil and (app.frameNo or 0) - app.mainDrawFrame <= 1 then
    measure(Ui.trackYield, host, app)
    return
  end
  local intents = {}
  local ok, err = measure(Ui.main, host, app, intents)
  if not ok then
    app.perf.errors = app.perf.errors + 1
    log('ERROR', 'ui_track', err)
  end
  local okI, errI = measure(handleIntents, intents)
  measure(loadReadiness)
  if not okI then
    app.perf.errors = app.perf.errors + 1
    app.ui.message = 'Erreur interne : ' .. Util.truncate(tostring(errI), K.textMax.error)
    log('ERROR', 'intents', errI)
  end
end

-- Overlay en jeu (bêta 1.3) : verdict sur vos tours, réglages changés et leur gain prévu.
-- Replay (demande de Vincent du 03/11/2026) : l'overlay ne s'affiche pas ; drapeaux de CSP lus à chaque image (le
-- contexte ne l'est qu'à 1 Hz). La fenêtre n'est pas cachée (CSP la garderait fermée si AC se fermait en replay) : rien
-- n'est dessiné, et sans fond elle est invisible.
local function replayNow()
  return (app.context and app.context.replay) or not host.canPublish()
end

function script.SETUPLAB__OVERLAY(_)
  if app.released or replayNow() then return end
  local intents = {}
  local ok, err = measure(Ui.overlay, host, app, intents)
  if not ok then
    app.perf.errors = app.perf.errors + 1
    log('ERROR', 'ui_overlay', err)
  end
  -- barre de l'overlay (03/11/2026) : cadenas et réduit, deux préférences d'affichage (même en veille)
  local pref = intents.overlayPref
  if pref and (pref.key == 'overlayLocked' or pref.key == 'overlayMini') then applySetting(pref.key, pref.value == true) end
  if intents.overlayPlaced then applySetting('overlayPlaced', true) end
end

function script.SETUPLAB__DEBUG(_)
  if app.released then return end
  local ok, err = measure(Ui.debug, host, app)
  if not ok then
    app.perf.errors = app.perf.errors + 1
    log('ERROR', 'ui_debug', err)
  end
end
