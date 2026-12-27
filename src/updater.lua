-- Mise à jour en jeu (demande de Vincent du 02/11/2026, bêta 1.5.3) : au lancement, une seule requête lit la dernière
-- version publiée (fichier update.txt de la branche main du dépôt GitHub) ; plus récente : un bouton « Mettre à jour ».
-- Au clic seulement : téléchargement du zip de la release, taille et empreinte SHA-256 vérifiées, contenu du zip contrôlé
-- (dossier SetupLab/ seulement, aucun chemin remontant, version du manifeste), extraction dans un dossier de travail hors
-- de l'app, copie de sauvegarde des fichiers actuels, puis remplacement des fichiers qui changent dans la même image
-- (SetupLab.lua en dernier) : CSP recharge l'app une seule fois, sur des fichiers complets. Un échec avant le
-- remplacement ne touche à rien. Pendant la copie, les fichiers d'avant sont remis et relus en cas d'échec.
-- Un ancien fichier ne part à la Corbeille qu'avec preuve de son contenu distribué. Les lectures réseau se limitent
-- au contrôle de version et au téléchargement demandé (GitHub voit l'adresse IP).
-- Hôte injecté (D5) : host.web, host.io, host.ac.
local Util = require('src/util')
local M = {}

-- Dépôt renommé SetupLab le 05/11/2026 (demande de Vincent : « il faut pas de redirection, il faut tout mettre en mode
-- natif ») : adresses du nouveau nom.
M.INFO_URL = 'https://raw.githubusercontent.com/VincentChevalier44/SetupLab/main/update.txt'
M.DOWNLOAD_PREFIX = 'https://github.com/VincentChevalier44/SetupLab/releases/download/'
M.PAGE_PREFIX = 'https://github.com/VincentChevalier44/SetupLab/releases/tag/'
-- Ancien nom : les versions 1.5.4 à 1.5.7, déjà installées, exigent ce préfixe dans la ligne « url= » de update.txt (elle
-- le garde pour elles) ; la ligne « download= » porte l'adresse du nouveau nom, lue en premier. Le téléchargement se fait
-- toujours à l'adresse du nouveau nom.
M.LEGACY_DOWNLOAD_PREFIX = 'https://github.com/VincentChevalier44/ACSetupLab/releases/download/'
M.ROOT = 'SetupLab/'
M.MAX_INFO = 4096
M.MAX_ZIP = 8 * 1024 * 1024
M.MAX_ENTRIES = 300
local MAIN = 'SetupLab.lua'

-- Appel protégé : une fonction de CSP peut être une fonction C (cdata, pas « function ») ; seule son absence compte.
local function call(fn, ...)
  if fn == nil then return false, 'fonction absente' end
  return pcall(fn, ...)
end

-- Version « 1.0.0-beta.1.5.3 » : nombres principaux, puis segments de préversion (nombres comparés en nombres).
-- Formats acceptés (audit MA06 du 21/12/2026) : « 1.0.0 » ou « 1.0.0-x.y.z », segments de préversion non vides, lettres
-- et chiffres seulement ; « 2.0.6- », « 2.0.6. », « 2.0.6beta » ou « 2.0.6-beta..2 » sont refusés.
function M.parseVersion(text)
  if type(text) ~= 'string' or #text > 41 then return nil end
  text = text:gsub('^v', '')
  local main, rest = text:match('^(%d+%.%d+%.%d+)(.*)$')
  if main == nil then return nil end
  local out = { main = {}, pre = {} }
  for n in main:gmatch('%d+') do out.main[#out.main + 1] = tonumber(n) end
  if rest ~= '' then
    if rest:sub(1, 1) ~= '-' then return nil end
    local pre = rest:sub(2)
    if pre == '' or pre:sub(-1) == '.' then return nil end
    for token in (pre .. '.'):gmatch('([^%.]*)%.') do
      if not token:match('^%w+$') then return nil end
      out.pre[#out.pre + 1] = tonumber(token) or token
    end
  end
  return out
end

-- -1, 0 ou 1 (a plus ancienne, égale, plus récente que b) ; nil si l'une est illisible. Une version sans préversion
-- passe devant ses préversions (1.0.0 > 1.0.0-beta.9).
function M.compare(a, b)
  local x, y = M.parseVersion(a), M.parseVersion(b)
  if not (x and y) then return nil end
  for i = 1, 3 do
    if x.main[i] ~= y.main[i] then return x.main[i] > y.main[i] and 1 or -1 end
  end
  if #x.pre == 0 or #y.pre == 0 then
    if #x.pre == #y.pre then return 0 end
    return #x.pre == 0 and 1 or -1
  end
  for i = 1, math.max(#x.pre, #y.pre) do
    local p, q = x.pre[i], y.pre[i]
    if p == nil then return -1 end
    if q == nil then return 1 end
    if p ~= q then
      if type(p) == type(q) then return p > q and 1 or -1 end
      return type(p) == 'number' and -1 or 1
    end
  end
  return 0
end

-- update.txt : lignes « clé=valeur » ; chaque valeur contrôlée (adresse exacte de la release, empreinte, taille).
function M.parseInfo(text)
  if type(text) ~= 'string' or #text > M.MAX_INFO then return nil, 'réponse illisible' end
  local f = {}
  for line in text:gmatch('[^\r\n]+') do
    local key, value = line:match('^%s*([%w_]+)%s*=%s*(.-)%s*$')
    if key then f[key] = value end
  end
  local version = f.version
  if M.parseVersion(version) == nil then return nil, 'version illisible' end
  local zip = 'SetupLab-' .. version .. '.zip'
  local path = 'v' .. version .. '/' .. zip
  local url = M.DOWNLOAD_PREFIX .. path
  -- « download= » (nouveau nom) d'abord ; sinon « url= », au nouveau nom ou à l'ancien (même release)
  if f.download ~= nil then
    if f.download ~= url then return nil, 'adresse du téléchargement inattendue' end
  elseif not (f.url == url or f.url == M.LEGACY_DOWNLOAD_PREFIX .. path) then
    return nil, 'adresse du téléchargement inattendue'
  end
  local sha = type(f.sha256) == 'string' and f.sha256:lower() or nil
  if not (sha and #sha == 64 and sha:match('^[0-9a-f]+$')) then return nil, 'empreinte SHA-256 illisible' end
  local size = tonumber(f.size)
  if not (size and size > 0 and size <= M.MAX_ZIP and size == math.floor(size)) then return nil, 'taille illisible' end
  return { version = version, url = url, sha256 = sha, size = size, zip = zip,
    page = M.PAGE_PREFIX .. 'v' .. version }
end

local function validPath(rel)
  if not rel:match('^[%w_%.%-%/]+$') or rel:find('..', 1, true) or rel:find('//', 1, true) or rel:sub(1, 1) == '/' then return false end
  for part in rel:lower():gmatch('[^/]+') do
    local base = part:match('^[^%.]+')
    if not base or part:sub(-1) == '.' or base == 'con' or base == 'prn' or base == 'aux' or base == 'nul'
        or base:match('^com%d$') or base:match('^lpt%d$') then return false end
  end
  local top = rel:lower():match('^([^/]+)/')
  return not top or top == 'fonts' or top == 'src' or top == 'docs'
end

-- Entrées du zip : toutes dans SetupLab/, aucun chemin absolu ni remontant ; SetupLab.lua, manifest.ini et files.txt
-- présents ; version du manifeste égale à celle annoncée. Audit MA04 (21/12/2026) : la liste files.txt du paquet (listText)
-- correspond à l'archive, et chaque module chargé par require est dans l'archive (readEntry : contenu d'un fichier de
-- l'archive) ; sinon les modules de l'app seraient pris pour d'anciens fichiers. Renvoie la liste des fichiers (chemins
-- relatifs), ou nil et la raison.
function M.checkZip(entries, version, manifest, listText, readEntry)
  if type(entries) ~= 'table' or #entries == 0 then return nil, 'archive illisible' end
  if #entries > M.MAX_ENTRIES then return nil, 'archive trop grande' end
  local files, seen, windows = {}, {}, {}
  for _, name in ipairs(entries) do
    if type(name) ~= 'string' or name:sub(1, #M.ROOT) ~= M.ROOT then return nil, 'fichier hors du dossier SetupLab' end
    local rel = name:sub(#M.ROOT + 1)
    local key = rel:lower():gsub('/$', '')
    if rel ~= '' and not validPath(rel) or windows[key] or key == 'files.sha256' and rel ~= 'files.sha256' then
      return nil, 'chemin refusé dans l\'archive'
    end
    windows[key] = rel:sub(-1) == '/' and 'dir' or 'file'
    if rel ~= '' and rel:sub(-1) ~= '/' then
      files[#files + 1] = rel
      seen[rel] = true
    end
  end
  for key in pairs(windows) do
    local parent = key:match('^(.*)/')
    while parent do
      if windows[parent] == 'file' then return nil, 'chemin refusé dans l\'archive' end
      parent = parent:match('^(.*)/')
    end
  end
  if not (seen[MAIN] and seen['manifest.ini'] and seen['files.txt']) then return nil, 'archive incomplète' end
  if listText ~= nil then
    if type(listText) ~= 'string' then return nil, 'liste des fichiers du paquet illisible' end
    local listed = {}
    for line in listText:gmatch('[^\r\n]+') do
      local rel = line:match('^%s*(.-)%s*$')
      if rel ~= '' then
        if not seen[rel] then return nil, 'archive incomplète (' .. rel .. ' absent)' end
        if listed[rel] then return nil, 'fichier en double dans la liste du paquet' end
        listed[rel] = true
      end
    end
    for _, rel in ipairs(files) do
      if not listed[rel] then return nil, 'fichier hors de la liste du paquet (' .. rel .. ')' end
    end
  end
  if readEntry ~= nil then
    for _, rel in ipairs(files) do
      if rel:match('%.lua$') then
        local text = readEntry(rel)
        if type(text) ~= 'string' then return nil, 'archive illisible (' .. rel .. ')' end
        for mod in text:gmatch('require%(%s*[\'"](src/[%w_]+)[\'"]%s*%)') do
          if not seen[mod .. '.lua'] then return nil, 'archive incomplète (' .. mod .. '.lua absent)' end
        end
      end
    end
  end
  local v = type(manifest) == 'string' and manifest:match('[\r\n]VERSION=([^\r\n]+)') or nil
  if v == nil and type(manifest) == 'string' then v = manifest:match('^VERSION=([^\r\n]+)') end
  -- espaces en fin de ligne ignorés (relecture du 16/11/2026)
  if v then v = v:match('^%s*(.-)%s*$') end
  if v ~= version then return nil, 'version du manifeste différente' end
  return files
end

-- Fichiers de l'ancienne version absents de la nouvelle (liste files.txt de l'ancienne), chemins sûrs seulement ; sans
-- distinction de casse (Windows : un fichier renommé en changeant de casse est le même fichier).
function M.staleFiles(oldList, newFiles)
  local keep, out = {}, {}
  for _, rel in ipairs(newFiles) do keep[rel:lower()] = true end
  if type(oldList) ~= 'string' then return out end
  for line in oldList:gmatch('[^\r\n]+') do
    local rel = line:match('^%s*(.-)%s*$')
    if rel ~= '' and validPath(rel) and not keep[rel:lower()] and rel:lower() ~= MAIN:lower()
        and rel:lower() ~= 'manifest.ini' and rel:lower() ~= 'files.sha256' then
      out[#out + 1] = rel
    end
  end
  return out
end

-- Empreinte rendue par ac.checksumSHA256 en hexadécimal minuscule : 32 octets bruts convertis, sinon séparateurs retirés.
function M.hexOf(sha)
  if type(sha) ~= 'string' then return nil end
  if #sha == 32 then
    return (sha:gsub('.', function(c) return string.format('%02x', c:byte()) end))
  end
  local hex = sha:lower():gsub('[^0-9a-f]', '')
  if #hex ~= 64 then return nil end
  return hex
end

-- Auto-test de l'empreinte de CSP (SHA-256 de « abc ») : vrai, ou faux et la valeur obtenue (dite au journal).
M.ABC = 'ba7816bf8f01cfea414140de5dae2223b00361a396177a9cb410ff61f20015ad'
function M.selfTest(ac)
  local ok, sha = call(ac and ac.checksumSHA256, 'abc')
  local hex = ok and M.hexOf(sha) or nil
  return hex == M.ABC, tostring(hex or sha)
end

function M.new()
  return { state = 'idle' }
end

-- Vérification : une seule requête (état « idle » seulement) ; réseau absent ou réponse illisible : rien à l'écran.
function M.check(u, host, current)
  if u.state ~= 'idle' then return false end
  local web = host.web
  if not (web and web.get ~= nil) then
    u.state = 'off'
    return false
  end
  u.state = 'checking'
  call(web.timeouts, 3000, 5000, 5000, 8000)
  local ok, sent = call(web.get, M.INFO_URL, { ['User-Agent'] = 'SetupLab/' .. tostring(current), ['Cache-Control'] = 'no-cache' },
    function(err, response)
    if u.state ~= 'checking' then return end
    if err or type(response) ~= 'table' or response.status ~= 200 then
        u.state, u.why = 'unreachable', tostring(err or (type(response) == 'table' and response.status) or 'sans réponse')
        return
      end
      local info, why = M.parseInfo(response.body)
      if info == nil then
        u.state, u.why = 'unreachable', why
        return
      end
      local order = M.compare(info.version, current)
      u.latest = info.version
      if order == 1 then
        u.state, u.info = 'available', info
      else
        u.state = 'current'
      end
    end)
  if (not ok or sent == false) and u.state == 'checking' then
    u.state, u.why = 'unreachable', 'requête refusée'
    return false
  end
  return true
end

local function dirOf(path)
  return path:match('^(.*)/[^/]*$')
end

-- Crée base et les dossiers de rel ; vrai si le dossier final existe.
local function ensureDirs(io, base, rel)
  call(io.createDir, base)
  local acc = base
  local dir = dirOf(rel)
  for part in (dir or ''):gmatch('[^/]+') do
    acc = acc .. '/' .. part
    call(io.createDir, acc)
  end
  local okD, exists = call(io.dirExists, acc)
  return okD and exists == true
end

local function fileExists(io, path)
  local ok, exists = call(io.fileExists, path)
  if ok and type(exists) == 'boolean' then return exists end
  return nil
end

local function loaded(io, path)
  local ok, text = call(io.load, path)
  if ok and type(text) == 'string' then return text end
  return nil
end

-- Le contenu de l'ancienne distribution est requis pour retirer un fichier. Une liste de noms seule ne suffit pas.
local function indexOf(text, listed)
  local hashes = {}
  if type(text) ~= 'string' or #text > M.MAX_ENTRIES * 360 then return nil end
  for line in text:gmatch('[^\r\n]+') do
    local hash, rel = line:match('^(%x+)  (.+)$')
    if not rel or #hash ~= 64 or not validPath(rel) then return nil end
    local key = rel:lower()
    if not listed[key] or key == 'files.sha256' or hashes[key] then return nil end
    hashes[key] = hash:lower()
  end
  for key in pairs(listed) do
    if key ~= 'files.sha256' and not hashes[key] then return nil end
  end
  return hashes
end

local function verified(ac, text, hash)
  if type(text) ~= 'string' or not hash then return false end
  local ok, sha = call(ac.checksumSHA256, text)
  return ok and M.hexOf(sha) == hash
end

local function packageIntact(ac, plan)
  local proof = plan.expected['files.sha256']
  if not proof then return true end -- ancien format avec vérification globale du zip
  local listed = {}
  for _, name in ipairs(plan.files) do listed[name:lower()] = true end
  local hashes = indexOf(proof, listed)
  if not hashes then return false end
  for name, content in pairs(plan.expected) do
    if name ~= 'files.sha256' and not verified(ac, content, hashes[name:lower()]) then return false end
  end
  return true
end

local function hasBin(host)
  local ok, version = call(host.ac.getPatchVersion)
  return ok and Util.hasRecycleBin(version)
end

local function writable(paths)
  if not paths.canWrite then return true end
  local ok, allowed, reason = call(paths.canWrite)
  if ok and allowed == true then return true end
  return false, reason or 'voiture sortie du stand pendant le téléchargement : réessayez au stand, voiture arrêtée'
end

-- Relecture systématique de la destination, y compris si l'API renvoie true à tort.
local function copy(io, source, target, expected, new)
  local ok, copied = call(io.copyFile, source, target, new == true)
  local after = loaded(io, target)
  return ok and copied == true and after == expected, after, ok and copied == true
end

-- Les octets observés juste après notre copie doivent être encore présents. Un fichier
-- créé ou modifié entre-temps doit rester sur place, même si cela empêche un retour complet.
local function restore(host, paths, backup, touched, saved)
  local io, all = host.io, true
  for i = #touched, 1, -1 do
    local entry = touched[i]
    local rel, target = entry.rel, paths.app .. '/' .. entry.rel
    local current = loaded(io, target)
    if saved[rel] then
      if current ~= saved[rel] and writable(paths) and loaded(io, backup .. '/' .. rel) == saved[rel] then
        if current == nil and fileExists(io, target) == false then
          call(io.copyFile, backup .. '/' .. rel, target, true)
        elseif current and current == entry.after and entry.copied then
          call(io.copyFile, backup .. '/' .. rel, target, false)
        end
      end
      if loaded(io, target) ~= saved[rel] then all = false end
    else
      if current and current == entry.after and entry.verified and hasBin(host) and writable(paths) then
        call(io.recycle, target)
      end
      if fileExists(io, target) ~= false then all = false end
    end
  end
  return all
end

local function replaceChanged(host, staging, paths, plan, onFirstWrite)
  local io, appFolder = host.io, paths.app
  local changed, expected = plan.changed, plan.expected
  table.sort(changed, function(a, b)
    if (a == MAIN) ~= (b == MAIN) then return b == MAIN end
    return a < b
  end)
  local backup = staging .. '/avant'
  local saved, touched = {}, {}
  for _, rel in ipairs(changed) do
    local target = appFolder .. '/' .. rel
    local exists = fileExists(io, target)
    if exists == nil then return false, 'contrôle des fichiers impossible' end
    if exists then
      local okU, used = call(io.fileInUse, target)
      if io.fileInUse and (not okU or used ~= false) then return false, 'fichier utilisé par le jeu (' .. rel .. ')' end
      local before = loaded(io, target)
      local hash = plan.oldHashes[rel:lower()]
      if not before or not plan.wasListed[rel:lower()] or (hash and not verified(host.ac, before, hash)) then
        return false, 'fichier local à préserver (' .. rel .. ')'
      end
      if not writable(paths) or not ensureDirs(io, backup, rel) then return false, 'dossier de sauvegarde impossible' end
      if not copy(io, target, backup .. '/' .. rel, before, true) then
        return false, 'copie de sauvegarde impossible (' .. rel .. ')'
      end
      saved[rel] = before
    end
  end
  local function cancel(rel, reason)
    local why = (reason or 'écriture refusée dans le dossier de l\'app') .. ' (' .. rel .. ')'
    if #touched == 0 then return false, why end
    if restore(host, paths, backup, touched, saved) then return false, why .. ', fichiers d\'avant remis' end
    return false, why .. ', installation mélangée', true
  end
  for _, rel in ipairs(changed) do
    local target = appFolder .. '/' .. rel
    local permitted, why = writable(paths)
    if not permitted then return cancel(rel, why) end
    if not ensureDirs(io, appFolder, rel) then return cancel(rel) end
    if saved[rel] and loaded(io, target) ~= saved[rel] or not saved[rel] and fileExists(io, target) ~= false then
      return cancel(rel, 'fichier local à préserver')
    end
    if #touched == 0 then onFirstWrite() end
    local entry = { rel = rel }
    touched[#touched + 1] = entry
    entry.verified, entry.after, entry.copied = copy(io, staging .. '/' .. M.ROOT .. rel, target, expected[rel], not saved[rel])
    if not entry.verified then return cancel(rel) end
  end
  -- Dernier contrôle du paquet entier, y compris les fichiers initialement identiques.
  for _, rel in ipairs(plan.files) do
    if loaded(io, appFolder .. '/' .. rel) ~= expected[rel] then return cancel(rel, 'relecture différente du contenu écrit') end
  end
  return true
end

local function retire(host, paths, stale, hashes)
  local removed, failed = 0, {}
  local bin = hasBin(host)
  for _, rel in ipairs(stale) do
    local path = paths.app .. '/' .. rel
    if fileExists(host.io, path) ~= false then
      local hash = hashes[rel:lower()]
      if bin and verified(host.ac, loaded(host.io, path), hash) and writable(paths) then
        call(host.io.recycle, path)
      end
      if fileExists(host.io, path) == false then removed = removed + 1 else failed[#failed + 1] = rel end
    end
  end
  return removed, failed
end

-- Une nouvelle tentative ne doit pas écraser les sauvegardes d'une précédente mise à jour.
local function newFolder(io, root)
  for i = 1, 100 do
    local dir = i == 1 and root or root .. '-' .. i
    local ok, exists = call(io.dirExists, dir)
    if ok and exists == false then return dir end
    if not ok then break end
  end
  return nil
end

-- Version installée, lue dans le manifeste du dossier de l'app (garde contre un dossier inattendu).
local function installedVersion(io, appFolder)
  local ok, text = call(io.load, appFolder .. '/manifest.ini')
  if not (ok and type(text) == 'string') then return nil end
  local v = text:match('[\r\n]VERSION=([^\r\n]+)') or text:match('^VERSION=([^\r\n]+)')
  return v and v:match('^%s*(.-)%s*$')
end

-- Au clic : téléchargement, contrôles, extraction hors de l'app, vérification des fichiers extraits, remplacement des
-- fichiers qui changent (surveillance des fichiers de CSP en pause), fichiers périmés à la Corbeille, puis redémarrage de
-- l'app. paths = { app = dossier de l'app, temp = dossier temporaire } ; current : version en cours. onDone(ok, message)
-- est appelé à la fin. Un échec avant toute écriture dans l'app peut être retenté.
function M.apply(u, host, paths, current, onDone)
  local retry = u.state == 'failed' and not u.wrote
  if not ((u.state == 'available' or retry) and u.info) then return false end
  local web, io, ac = host.web, host.io, host.ac
  local info = u.info
  local attempt = {}
  u.attempt, u.why, u.mixed = attempt, nil, nil
  local function finish(ok, why, mixed)
    if u.attempt ~= attempt then return end
    u.attempt = nil
    if ok then
      u.state = 'done'
    else
      u.state, u.why, u.mixed = 'failed', why, mixed == true
    end
    if onDone then onDone(ok, why, mixed == true) end
  end
  if not (paths and type(paths.app) == 'string' and paths.app ~= '' and type(paths.temp) == 'string' and paths.temp ~= '') then
    finish(false, 'dossiers inconnus')
    return false
  end
  if installedVersion(io, paths.app) ~= current or not fileExists(io, paths.app .. '/' .. MAIN) then
    finish(false, 'dossier de l\'app inattendu')
    return false
  end
  u.state = 'downloading'
  call(web.timeouts, 4000, 10000, 10000, 60000)
  local ok, sent = call(web.get, info.url, { ['User-Agent'] = 'SetupLab' }, function(err, response)
    if u.attempt ~= attempt or u.state ~= 'downloading' then return end
    if err or type(response) ~= 'table' or response.status ~= 200 or type(response.body) ~= 'string' then
      finish(false, 'téléchargement impossible (' .. tostring(err or (type(response) == 'table' and response.status)) .. ')')
      return
    end
    local body = response.body
    if #body ~= info.size then
      finish(false, 'taille du téléchargement inattendue')
      return
    end
    local okH, sha = call(ac.checksumSHA256, body)
    if not (okH and M.hexOf(sha) == info.sha256) then
      finish(false, 'empreinte SHA-256 différente, rien n\'est installé')
      return
    end
    local okZ, entries = call(io.scanZip, body)
    local okM, manifest = call(io.loadFromZip, body, M.ROOT .. 'manifest.ini')
    local okF, listText = call(io.loadFromZip, body, M.ROOT .. 'files.txt')
    local files, why = M.checkZip(okZ and entries or nil, info.version, okM and manifest or nil,
      okF and listText or false, function(rel)
        local okE, s = call(io.loadFromZip, body, M.ROOT .. rel)
        return okE and s or nil
      end)
    if files == nil then
      finish(false, why)
      return
    end
    local oldList = loaded(io, paths.app .. '/files.txt')
    if not oldList then finish(false, 'liste des fichiers du paquet illisible'); return end
    local stale = M.staleFiles(oldList, files)
    local plan = { files = files, changed = {}, expected = {}, wasListed = {}, oldHashes = {} }
    for line in oldList:gmatch('[^\r\n]+') do
      local name = line:match('^%s*(.-)%s*$'):lower()
      if not validPath(name) or plan.wasListed[name] then finish(false, 'liste des fichiers du paquet illisible'); return end
      plan.wasListed[name] = true
    end
    local previousIndex = loaded(io, paths.app .. '/files.sha256')
    if plan.wasListed['files.sha256'] then
      plan.oldHashes = indexOf(previousIndex, plan.wasListed)
      if not plan.oldHashes or not verified(ac, oldList, plan.oldHashes['files.txt']) then
        finish(false, 'liste des fichiers du paquet illisible')
        return
      end
    end
    local allowed, refused = writable(paths)
    if not allowed then finish(false, refused); return end
    local staging = newFolder(io, paths.temp .. '/SetupLab-update-' .. info.version:gsub('[^%w%.%-]', '_'))
    if not staging then finish(false, 'dossier de sauvegarde impossible'); return end
    u.state = 'extracting'
    local okX, started = call(io.extractFromZipAsync, body, staging, nil, function(errX)
      if u.attempt ~= attempt or u.state ~= 'extracting' then return end
      if errX then
        finish(false, 'extraction impossible (' .. tostring(errX) .. ')')
        return
      end
      -- fichiers extraits identiques à l'archive vérifiée ; seuls ceux qui changent seront écrits
      local changed = plan.changed
      for _, rel in ipairs(files) do
        local okS, staged = call(io.load, staging .. '/' .. M.ROOT .. rel)
        local okE, expected = call(io.loadFromZip, body, M.ROOT .. rel)
        if not (okS and okE and type(staged) == 'string' and staged == expected) then
          finish(false, 'extraction incomplète (' .. rel .. ')')
          return
        end
        plan.expected[rel] = expected
        local okA, current0 = call(io.load, paths.app .. '/' .. rel)
        if not (okA and current0 == staged) then changed[#changed + 1] = rel end
      end
      if not packageIntact(ac, plan) then finish(false, 'liste des fichiers du paquet illisible'); return end
      local allowedNow, reason = writable(paths)
      if not allowedNow then finish(false, reason); return end
      if installedVersion(io, paths.app) ~= current or loaded(io, paths.app .. '/files.txt') ~= oldList
        or loaded(io, paths.app .. '/files.sha256') ~= previousIndex then
        finish(false, 'dossier de l\'app inattendu')
        return
      end
      local paused, answer = call(ac.pauseFilesWatching, true)
      if not paused or answer == false then
        call(ac.pauseFilesWatching, false)
        finish(false, 'rechargement automatique impossible à suspendre')
        return
      end
      local okR, whyR, mixed = replaceChanged(host, staging, paths, plan, function() u.wrote = true end)
      if okR then
        u.changed = #changed
        u.stale, u.staleFailed = retire(host, paths, stale, plan.oldHashes)
      end
      call(ac.pauseFilesWatching, false)
      if not okR then
        -- fichiers d'avant tous remis : rien n'a changé dans l'app, la mise à jour peut être retentée sans relancer AC
        if not mixed then u.wrote = false end
        finish(false, whyR, mixed)
        return
      end
      -- Le paquet est installé même si CSP refuse le rechargement. Dans ce cas ne pas proposer de nouvelle copie.
      local okRestart, restarted = false, false
      if writable(paths) then okRestart, restarted = call(ac.restartApp) end
      if not okRestart or restarted == false then
        u.restartHint = 'Mise à jour installée. Redémarrez Assetto Corsa pour l’activer.'
      end
      finish(true, nil)
    end)
    if (not okX or started == false) and u.state == 'extracting' then finish(false, 'extraction refusée') end
  end)
  if (not ok or sent == false) and u.state == 'downloading' then
    finish(false, 'requête refusée')
    return false
  end
  return true
end

return M
