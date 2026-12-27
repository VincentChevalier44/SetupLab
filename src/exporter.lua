-- SetupLab — écriture des fichiers de setup (§12.3, D8, D17).
-- Seul module à écrire les fichiers de setup (le stockage : store ; la mise à jour en jeu : updater). Règles : un
-- fichier écrit est toujours nouveau (aucun écrasement), et tout fichier écrit est relu et comparé au contenu voulu. L'hôte est
-- injecté par la colle. D8 amendé le 22/10/2026 (décision de Vincent : « il ne reste que les fichiers V1,
-- V2, V3, pas les intermédiaires » ; meilleur tour réel dans le nom) : seul ce module peut aussi mettre à la
-- Corbeille ou renommer un fichier, et seulement un fichier écrit par SetupLab, intact (empreinte).
-- D8 amendé le 20/10/2026 (décision de Vincent) : seul ce module peut charger dans la voiture un
-- setup que SetupLab a écrit (ac.loadSetup), au stand, menu de setup ouvert, sur un clic (deux clics avant la 1.5.3),
-- après une copie de sauvegarde du setup en cours quand elle sert (contrôles de la colle). Aucun fichier n'est modifié ;
-- ac.setSetupSpinnerValue et ac.saveCurrentSetup restent interdits. Depuis la 1.4.0 (noms choisis par
-- Vincent, mémoire du circuit), « écrit par SetupLab » se prouve par le nom et l'empreinte du contenu
-- relevés à l'écriture (séance) ou gardés en mémoire, plus par le préfixe du nom.

local Util = require('src/util')
local Config = require('src/config')
local K = Config.K

local M = {}

local get, call = Util.get, Util.call
local TM = K.textMax

-- Replay (audit F04 du 21/12/2026) : relu au moment d'agir, pas seulement au contexte relu chaque seconde ; état
-- illisible = refus. Renvoie la raison de refuser une écriture, un rangement ou un réglage du menu d'arrêt, ou nil.
function M.replayBlocker(host, onlineSetting)
  local okS, sim = call(get(host.ac, 'getSim'))
  if not okS or sim == nil then return 'état de la séance illisible' end
  local active, only = get(sim, 'isReplayActive'), get(sim, 'isReplayOnlyMode')
  if active == true or only == true then return 'replay en cours' end
  if active ~= false or only ~= false then return 'état de la séance illisible' end
  -- Le seul réglage disponible pendant une pause en ligne peut être conservé hors replay.
  if not onlineSetting and host.canOperate and not host.canOperate(sim) then return 'état de la séance illisible' end
  return nil
end

-- Dossier cible : <setups>/<voiture>/<circuit sans disposition>/ (forme des dossiers existants).
function M.targetFolder(host)
  local ac = host.ac
  local okF, root = call(get(ac, 'getFolder'), get(get(ac, 'FolderID'), 'UserSetups'))
  if not okF or type(root) ~= 'string' or root == '' then return nil, 'dossier des setups inconnu' end
  local okC, carId = call(get(ac, 'getCarID'), 0)
  if not (okC and Util.isSafeId(carId)) then return nil, 'identifiant de voiture refusé : ' .. tostring(carId) end
  local okT, trackId = call(get(ac, 'getTrackID'))
  if not (okT and Util.isSafeId(trackId)) then return nil, 'identifiant de circuit refusé : ' .. tostring(trackId) end
  local folder = root .. '/' .. carId .. '/' .. trackId
  if host.requireSession then
    local ok, full = call(get(ac, 'getTrackFullID'), '/')
    if not ok or type(full) ~= 'string' or host.setupContext ~= carId .. '|' .. full or full:match('^[^/]+') ~= trackId
      or host.setupFolder and host.setupFolder ~= folder then
      return nil, 'voiture ou circuit différent'
    end
    host.setupFolder = folder
  end
  return folder, nil
end

local function guarded(host, folder)
  local reason = M.replayBlocker(host)
  if reason then return reason end
  if not folder or M.targetFolder(host) ~= folder then return 'voiture ou circuit différent' end
  return nil
end

-- Le SDK précise que les versions antérieures à CSP 0.3 suppriment définitivement le fichier.
function M.hasBin(host)
  local ok, version = call(get(host.ac, 'getPatchVersion'))
  return ok and Util.hasRecycleBin(version)
end

-- Premier nom libre : base.ini, puis base-2.ini, base-3.ini… (jamais d'écrasement, D8).
function M.freeName(host, folder, base)
  local fileExists = get(host.io, 'fileExists')
  for i = 1, K.exportMaxSuffix do
    local name = i == 1 and (base .. '.ini') or (base .. '-' .. i .. '.ini')
    if not Util.isSetupFile(name) then return nil, 'nom refusé' end
    local ok, taken = call(fileExists, folder .. '/' .. name)
    if not ok then return nil, 'io.fileExists : ' .. tostring(taken) end
    if taken == false then return name, nil end
    if taken ~= true then return nil, 'fichier déjà présent ou illisible' end
  end
  return nil, 'plus de ' .. K.exportMaxSuffix .. ' fichiers du même nom'
end

-- Une interception ou un arrêt de CSP a pu laisser un temporaire. Ne jamais le réutiliser ni le purger par préfixe.
local function stageName(io, path, text)
  local base = path .. '.' .. Util.hashString(text)
  for i = 1, K.exportMaxSuffix do
    local candidate = base .. (i > 1 and ('-' .. i) or '') .. '.tmp'
    local ok, taken = call(get(io, 'fileExists'), candidate)
    if not ok or taken == nil then return nil end
    if taken == false then return candidate end
  end
  return nil
end

local function releaseStage(host, folder, path, text)
  if not M.hasBin(host) or guarded(host, folder) then return end
  local ok, bytes = call(get(host.io, 'load'), path)
  if ok and bytes == text then call(get(host.io, 'recycle'), path) end
end

-- Écrit text dans un nouveau fichier du dossier des setups, puis le relit.
-- Renvoie { ok, path, name, bytes, reason }.
function M.writeNew(host, base, text)
  local r = { ok = false }
  local io = host.io
  local replay = M.replayBlocker(host)
  if replay then
    r.reason = replay
    return r
  end
  -- io.available (CSP 0.3) : faux ou en erreur, pas d'accès ; absente (CSP 0.2.11, la version gratuite, décision de
  -- Vincent du 22/10/2026 : l'app doit y fonctionner) : écriture tentée, le fichier relu fait foi
  local availableFn = get(io, 'available')
  if availableFn ~= nil then
    local okA, available = call(availableFn)
    if not (okA and available == true) then
      r.reason = 'pas d\'accès fichiers (io.available)'
      return r
    end
  end
  if type(text) ~= 'string' or #text == 0 then
    r.reason = 'contenu vide'
    return r
  end
  if #text > K.maxTextBytes then
    r.reason = 'contenu trop volumineux'
    return r
  end
  local folder, why = M.targetFolder(host)
  if folder == nil then
    r.reason = why
    return r
  end
  local name, whyName = M.freeName(host, folder, Util.sanitizeFileName(base))
  if name == nil then
    r.reason = whyName
    return r
  end
  local okN, acceptable = call(get(io, 'isFileNameAcceptable'), name)
  if okN and acceptable == false then
    r.reason = 'nom refusé par CSP : ' .. name
    return r
  end
  local path = folder .. '/' .. name
  r.path, r.name = path, name
  -- io.createFileDir renvoie false si le dossier existe déjà : seul io.save fait foi.
  r.reason = guarded(host, folder)
  if r.reason then return r end
  local okD, dirError = call(get(io, 'createFileDir'), path)
  if not okD then
    r.reason = 'création du dossier impossible : ' .. tostring(dirError)
    return r
  end
  -- Publication sans remplacement, y compris si un autre programme a pris le nom entre-temps.
  local move, copy = get(io, 'move'), get(io, 'copyFile')
  if not move and not copy then
    r.reason = 'io.move : publication du fichier impossible'
    return r
  end
  local target = stageName(io, path, text)
  r.reason = guarded(host, folder)
  if r.reason then return r end
  local checked, taken = false, nil
  if target then checked, taken = call(get(io, 'fileExists'), target) end
  if not checked or taken ~= false then
    r.reason = 'fichier déjà présent ou illisible'
    return r
  end
  local okS, saved = call(get(io, 'save'), target, text, true)
  if not okS then
    r.reason = 'io.save : ' .. tostring(saved)
    return r
  end
  if saved ~= true then
    r.reason = 'io.save a refusé l\'écriture'
    return r
  end
  local okL, back = call(get(io, 'load'), target)
  if not okL or back ~= text then
    r.reason = 'relecture différente du contenu écrit'
    r.temporary = target
    return r
  end
  local published = false
  for _ = 1, K.exportPublishTries do
    r.reason = guarded(host, folder)
    if r.reason then return r end
    local intact, data = call(get(io, 'load'), target)
    if not intact or data ~= text then
      r.reason, r.temporary = 'relecture différente du contenu écrit', target
      return r
    end
    -- Le troisième argument signifie remplacer pour move, échouer si déjà présent pour copyFile.
    local okM, moved = call(move or copy, target, path, not move)
    if okM and moved == true then
      published = true
      break
    end
    local again = M.freeName(host, folder, Util.sanitizeFileName(base))
    if again == nil or again == name then break end
    name, path = again, folder .. '/' .. again
    r.path, r.name = path, name
  end
  if not published then
    releaseStage(host, folder, target, text)
    r.reason = 'io.move : publication du fichier impossible'
    return r
  end
  call(get(host.ac, 'refreshSetups'))
  r.reason = guarded(host, folder)
  if r.reason then return r end
  local okP, final = call(get(io, 'load'), path)
  if not (okP and final == text) then
    r.reason = 'conflit : ' .. name .. ' a été modifié par un autre programme juste après l\'écriture, laissé tel quel'
    return r
  end
  if not move then releaseStage(host, folder, target, text) end
  r.ok, r.bytes = true, #text
  return r
end

-- Test d'écriture du J0 (D17) : copie exacte du setup courant, relu au moment du clic.
-- Aucun réglage n'est modifié ; le fichier apparaît dans la liste des setups d'AC.
-- prefix (facultatif) : copie de sauvegarde avant un chargement (Config.exportBackupPrefix) ; stamp
-- (facultatif) : horodatage du nom déjà formé (heure locale), sinon epochSeconds en UTC. text (facultatif) : texte du
-- setup en cours déjà lu par l'appelant (issue n° 3 : repli sur la découverte quand CSP rend une copie vide).
function M.saveCopy(host, epochSeconds, prefix, stamp, text)
  if text == nil then
    local okT, live = call(get(host.ac, 'stringifyCurrentSetup'), true, false)
    text = okT and live or nil
  end
  if type(text) ~= 'string' or #text == 0 then
    return { ok = false, reason = 'setup courant illisible (ac.stringifyCurrentSetup)' }
  end
  local r = M.writeNew(host, (prefix or Config.exportTestPrefix) .. (stamp or Util.formatStamp(epochSeconds)), text)
  if r.ok then r.text = text end
  return r
end

-- Fichier name du dossier de la voiture et du circuit, écrit par SetupLab et intact (hash : empreinte du
-- contenu écrit) : son chemin et son contenu, ou nil et la raison.
function M.ownFile(host, name, hash)
  local folder, why = M.targetFolder(host)
  if folder == nil then return nil, why end
  if not Util.isSetupFile(name) then return nil, 'nom refusé' end
  local path = folder .. '/' .. name
  local okL, text = call(get(host.io, 'load'), path)
  if not (okL and type(text) == 'string') then return nil, 'absent' end
  if hash == nil or Util.hashString(text) ~= hash then return nil, 'modifié depuis son écriture' end
  return path, text
end

function M.intact(host, rec)
  if not (rec and rec.file and rec.path and rec.text and rec.hash) or rec.problem or M.replayBlocker(host) then return false end
  local path, bytes = M.ownFile(host, rec.file, rec.hash)
  return path == rec.path and bytes == rec.text
end

-- Réservé à une vraie Corbeille. Un CSP plus ancien ou non identifiable conserve le fichier.
function M.recycleOwn(host, name, hash, expected, duplicate)
  local replay = M.replayBlocker(host)
  if replay then return { ok = false, reason = replay } end
  local path, text = M.ownFile(host, name, hash)
  if path == nil then return { ok = false, reason = text } end
  if type(expected) ~= 'string' or text ~= expected then return { ok = false, reason = 'modifié depuis son écriture' } end
  if not M.hasBin(host) then return { ok = false, reason = 'Corbeille indisponible sur cette version de CSP' } end
  local reason = guarded(host, path:sub(1, -#name - 2))
  if reason then return { ok = false, reason = reason } end
  local fresh, bytes = call(get(host.io, 'load'), path)
  if not fresh or bytes ~= text then return { ok = false, reason = 'modifié depuis son écriture' } end
  if duplicate then
    local kept, content = M.ownFile(host, duplicate, hash)
    if not kept or kept:lower() == path:lower() or content ~= text then return { ok = false, reason = 'copie différente' } end
  end
  reason = guarded(host, path:sub(1, -#name - 2))
  if reason then return { ok = false, reason = reason } end
  local okR, done = call(get(host.io, 'recycle'), path)
  local okE, present = call(get(host.io, 'fileExists'), path)
  if not (okR and done == true and okE and present == false) then
    return { ok = false, reason = 'io.recycle : ' .. tostring(okR and 'refus' or done) }
  end
  call(get(host.ac, 'refreshSetups'))
  return { ok = true }
end

-- Renomme un fichier écrit par SetupLab, intact, en base.ini (premier nom libre : jamais d'écrasement), puis
-- relit le nouveau fichier. Renvoie { ok, name, path, reason }.
function M.renameOwn(host, name, hash, base, expected)
  local replay = M.replayBlocker(host)
  if replay then return { ok = false, reason = replay } end
  local path, text = M.ownFile(host, name, hash)
  if path == nil then return { ok = false, reason = text } end
  if type(expected) ~= 'string' or text ~= expected then return { ok = false, reason = 'modifié depuis son écriture' } end
  local folder = M.targetFolder(host)
  if not folder or path ~= folder .. '/' .. name then return { ok = false, reason = 'voiture ou circuit différent' } end
  local newName, why = M.freeName(host, folder, Util.sanitizeFileName(base))
  if newName == nil then return { ok = false, reason = why } end
  local newPath = folder .. '/' .. newName
  local reason = guarded(host, folder)
  if reason then return { ok = false, reason = reason } end
  local okT, latest = call(get(host.io, 'load'), path)
  if not okT or latest ~= text then return { ok = false, reason = 'modifié depuis son écriture' } end
  local okM, moved = call(get(host.io, 'move'), path, newPath, false)
  if not (okM and moved == true) then return { ok = false, reason = 'io.move : ' .. tostring(okM and 'refus' or moved) } end
  call(get(host.ac, 'refreshSetups'))
  reason = guarded(host, folder)
  if reason then return { ok = false, reason = reason } end
  local okL, back = call(get(host.io, 'load'), newPath)
  if not (okL and back == text) then return { ok = false, reason = 'relecture différente après renommage' } end
  return { ok = true, name = newName, path = newPath }
end

-- Raison de refuser le chargement dans la voiture du fichier path, écrit par SetupLab (expected :
-- texte écrit), ou nil : fichier qui n'est pas un setup qualification ou course de SetupLab du dossier
-- de la voiture et du circuit actuels, modifié depuis son écriture, setup non modifiable maintenant
-- (CSP : « seulement depuis le menu de setup ») ou imposé par la session.
-- written : nom de fichier -> empreinte (Util.hashString) du contenu que SetupLab y a écrit.
function M.loadBlocker(host, path, expected, written)
  local replay = M.replayBlocker(host)
  if replay then return replay end
  local folder, why = M.targetFolder(host)
  if folder == nil then return why end
  local name = type(path) == 'string' and path:sub(1, #folder + 1) == folder .. '/' and path:sub(#folder + 2) or nil
  if name == nil or name:find('/', 1, true) or name:find('\\', 1, true) or name:find('..', 1, true) then
    return 'fichier hors du dossier des setups de la voiture et du circuit'
  end
  if not Util.isSetupFile(name) then return 'fichier non écrit par SetupLab : ' .. name end
  if type(expected) ~= 'string' or #expected == 0 then return 'contenu attendu inconnu' end
  if not (type(written) == 'table' and written[name] ~= nil and written[name] == Util.hashString(expected)) then
    return 'fichier non écrit par SetupLab : ' .. name
  end
  local okL, back = call(get(host.io, 'load'), path)
  if not okL or type(back) ~= 'string' then return 'fichier introuvable ou illisible : ' .. name end
  if back ~= expected then return 'fichier modifié depuis son écriture : ' .. name end
  local okE, editable = call(get(host.ac, 'isSetupAvailableToEdit'))
  if not (okE and editable == true) then return 'setup non modifiable maintenant : ouvrir le menu de setup au stand' end
  -- setup imposé : refus aussi quand l'état est illisible
  local okS, sim = call(get(host.ac, 'getSim'))
  if not okS or get(sim, 'fixedSetup') ~= false then return 'setup imposé par la session (ou état illisible)' end
  return guarded(host, folder)
end

-- Preset sélectionné du menu d'arrêt. Le bilan conserve la consigne et la valeur réellement relue pour chaque roue.
-- Les bornes de pression peuvent limiter la consigne. Une gomme hors liste n'est jamais remplacée par une autre.
local pitKeys = { 'PRESSURE_LF', 'PRESSURE_RF', 'PRESSURE_LR', 'PRESSURE_RR', 'TYRES' }

local pitPressure = {}
for _, key in ipairs(pitKeys) do
  if key ~= 'TYRES' then pitPressure[key] = true end
end

local function isInteger(n)
  return Util.isFinite(n) and n == math.floor(n)
end

-- La commande d'écriture cible un nom. Deux entrées homonymes, même de types différents, sont ambiguës.
-- Copier les valeurs permet de déceler une modification même si CSP réutilise les objets du menu.
local function pitIndex(list, seen)
  local index, names = {}, {}
  if not list or #list > K.maxPitSpinners then return index end
  for i = 1, #list do
    local sp = list[i]
    local name, kind = get(sp, 'name'), get(sp, 'type')
    if seen then seen[#seen + 1] = Util.truncate(tostring(name), TM.short) .. '=' .. Util.truncate(tostring(kind), TM.flag) end
    if type(name) == 'string' and name ~= '' then
      local id = name:upper()
      names[id] = (names[id] or 0) + 1
      local key
      if kind == 'compound' and id ~= 'FUEL' and not pitPressure[id] then key = 'TYRES' end
      if kind == 'pressure' and pitPressure[name] then key = name end
      if key then
        if index[key] ~= nil then
          index[key] = false
        else
          index[key] = { name = name, type = kind, readOnly = get(sp, 'readOnly'), value = Util.num(sp, 'value'),
            min = Util.num(sp, 'min'), max = Util.num(sp, 'max') }
        end
      end
    end
  end
  for key, entry in pairs(index) do
    if entry and names[entry.name:upper()] ~= 1 then index[key] = false end
  end
  return index
end

local function pitUnchanged(host, key, initial)
  local spinners = Util.listOf(call(get(host.ac, 'getPitstopSpinners')))
  local live = pitIndex(spinners)[key]
  return live and live.name == initial.name and live.type == initial.type and live.readOnly == false
    and live.value == initial.value and live.min == initial.min and live.max == initial.max
end

-- L’index du menu sélectionné vaut zéro pour le premier préréglage. Une lecture impossible ne vaut jamais zéro.
function M.pitPreset(host)
  local ok, sim = call(get(host.ac, 'getSim'))
  local preset = ok and Util.num(sim, 'currentQuickPitPreset')
  -- CSP documente les trois préréglages du menu rapide de 0 à 2 (ac.setCurrentQuickPitPreset).
  if isInteger(preset) and preset >= 0 and preset <= 2 then return preset end
  return false
end

function M.pitMatches(host, preset, compound)
  if not preset or M.pitPreset(host) ~= preset then return false end
  local spinners = Util.listOf(call(get(host.ac, 'getPitstopSpinners')))
  local sp = spinners and pitIndex(spinners).TYRES
  return sp and sp.type == 'compound' and isInteger(sp.value) and sp.value == compound and M.pitPreset(host) == preset or false
end

local function pitReady(host, preset, allowed)
  if M.replayBlocker(host) or (host.requireSession and not M.targetFolder(host)) then return false end
  if allowed then
    local ok, ready = call(allowed)
    if not ok or ready ~= true then return false end
  end
  return M.pitPreset(host) == preset
end

function M.applyPitStrategy(host, values, expected, allowed)
  local replay = M.replayBlocker(host)
  if replay then return nil, replay end
  local preset = M.pitPreset(host)
  if not preset or expected == false then return nil, 'menu d\'arrêt illisible' end
  if expected ~= nil and preset ~= expected then return nil, 'préréglage d\'arrêt changé' end
  local spinners = Util.listOf(call(get(host.ac, 'getPitstopSpinners')))
  if not spinners then return nil, 'menu d\'arrêt illisible' end
  local set = get(host.ac, 'setPitstopSpinnerValue')
  if set == nil then return nil, 'réglage du menu d\'arrêt indisponible dans cette version de CSP' end
  local result = { entries = {}, done = {}, refused = {}, skipped = {}, seen = {} }
  local index = pitIndex(spinners, result.seen)
  local stopped = false
  for _, key in ipairs(pitKeys) do
    local wanted, sp = values[key], index[key]
    if wanted ~= nil then
      local kind = key == 'TYRES' and 'compound' or 'pressure'
      local name = sp and sp.name or key
      local e = { key = key, name = name, kind = kind, requested = wanted, value = wanted, checked = false }
      result.entries[#result.entries + 1] = e
      local lo, hi = sp and sp.min, sp and sp.max
      e.before = sp and sp.value or nil
      local list = result.skipped
      if not sp or sp.type ~= kind then
        e.missing = true
      elseif sp.readOnly ~= false then
        e.locked = true
      elseif not (isInteger(wanted) and isInteger(sp.value) and isInteger(lo) and isInteger(hi) and lo <= hi) then
        e.invalid = true
      elseif kind == 'compound' and (wanted < lo or wanted > hi) then
        e.unavailable = true
      elseif stopped or not pitUnchanged(host, key, sp) or not pitReady(host, preset, allowed) then
        stopped, e.interrupted = true, true
      else
        e.value = Util.clamp(wanted, lo, hi)
        e.clamped = e.value ~= wanted
        local ok, accepted = call(set, name, e.value)
        if ok and accepted == true then
          list = result.done
        else
          e.error = not ok and Util.truncate(tostring(accepted), TM.error) or 'refus'
          list = result.refused
        end
      end
      list[#list + 1] = e
    end
  end
  local after = #result.done > 0 and Util.listOf(call(get(host.ac, 'getPitstopSpinners')))
  local read = after and not stopped and pitReady(host, preset, allowed) and pitIndex(after) or {}
  result.ok = #result.done > 0 and #result.entries == #result.done
  for _, e in ipairs(result.done) do
    local sp = read[e.key]
    if sp and sp.name == e.name and sp.type == e.kind then e.read = sp.value end
    e.checked = e.read == e.requested and not e.clamped
    if not e.checked then result.ok = false end
  end
  return result, nil
end

-- Charge le fichier dans la voiture après un dernier contrôle (M.loadBlocker). Renvoie { ok, reason,
-- called } ; called : ac.loadSetup a été appelée (son issue compte pour la capacité setup_load).
function M.loadIntoCar(host, path, expected, written, check)
  local why = M.loadBlocker(host, path, expected, written)
  if not why and check then
    why = check()
    -- La sauvegarde et l'observation de la voiture ont pu laisser le fichier changer.
    if not why then why = M.loadBlocker(host, path, expected, written) end
  end
  if why then return { ok = false, reason = why } end
  local okC, loaded = call(get(host.ac, 'loadSetup'), path)
  if not okC then return { ok = false, called = true, reason = 'ac.loadSetup : ' .. Util.truncate(tostring(loaded), TM.error) } end
  if loaded ~= true then return { ok = false, called = true, reason = 'ac.loadSetup a refusé le chargement' } end
  return { ok = true }
end

return M
