-- Chaque preuve d'écriture appartient à une voiture et un tracé. Une comparaison de famille n'autorise
-- aucune suppression. Les chemins que manipule ce module proviennent de l'exporteur.
local Util = require('src/util')
local Identity = require('src/setup_identity')
local K = require('src/config').K
local M = {}

function M.reset(app, host, key)
  app.backups, app.written, app.fileOps, app.folderNow = {}, {}, {}, nil
  app.writtenGen = app.writtenGen + 1
  app.filesNote, app.lastSaved = nil, {}
  host.setupContext, host.setupFolder = key, nil
end

function M.backup(app, copy)
  local record = { file = copy.name, name = copy.name, path = copy.path, hash = Util.hashString(copy.text),
    context = app.contextKey, text = copy.text, values = Identity.values(copy.text), signature = 'avant:' .. copy.name }
  if #app.backups >= K.backupsMax then table.remove(app.backups, 1) end
  app.backups[#app.backups + 1] = record
  return record
end

function M.isBackup(app, folder, name, hash)
  for _, b in ipairs(app.backups) do
    if b.name == name and b.hash == hash and b.context == app.contextKey and b.path == folder .. '/' .. name then return b end
  end
  return nil
end

function M.queueDuplicates(app, folder, kept, queue)
  if not folder then return end
  for _, b in ipairs(app.backups) do
    if b.context == app.contextKey and b.path == folder .. '/' .. b.name and b.text then
      for _, f in ipairs(kept) do
        -- L'égalité octet pour octet protège aussi les sections spécifiques aux mods, absentes des signatures.
        if f.name:lower() ~= b.name:lower() and b.text == f.text and b.hash == f.hash
            and Identity.check(f.text, app.discovery) == nil then
          queue({ op = 'corbeille', folder = folder, name = b.name, hash = b.hash, dupOf = f.name,
            why = 'copie identique à ' .. f.name })
          break
        end
      end
    end
  end
end
-- Un essai encore sur disque peut être rangé dès l'image suivante.
local function pendingRemoval(app, name)
  for _, op in ipairs(app.fileOps or {}) do
    if op.op == 'corbeille' and op.name:lower() == name:lower() then return true end
  end
  return false
end

-- Le dernier fichier chargé peut être un essai déjà rangé, ou avoir été modifié dans AC.
-- Seul un fichier encore disponible, identique et conservé permet de sauter la copie.
function M.recoverable(app, live, kept, readRecord)
  if Identity.check(live, app.discovery) then return nil end
  for _, f in ipairs(kept) do
    if f.text == live and not pendingRemoval(app, f.name) then
      local rec = readRecord(f.name)
      if rec and rec.text == live then return rec, true end
    end
  end
  local loaded = app.lastLoadKind and app.loaded[app.lastLoadKind]
  if loaded and loaded.name and not pendingRemoval(app, loaded.name) then
    local rec = readRecord(loaded.name)
    if rec and rec.text == live then return rec, false end
  end
  return nil
end

function M.isTrial(name, words)
  local base = name:lower():gsub('%-%d+%.ini$', '.ini')
  for _, w in pairs(words) do
    local suffix = '_' .. w.trial:lower() .. '.ini'
    if base:sub(-#suffix) == suffix then return true end
  end
  return false
end

-- La liste provient des validations de ce tracé. Un nom trouvé dans le dossier ne prouve rien.
-- Les anciennes entrées signées ne portent pas le drapeau pluie. Seul leur suffixe météo est déduit.
local function sameBucket(rec, bucket, words)
  if rec.bucket then return rec.bucket == bucket end
  if rec.wet ~= nil then return rec.wet == (bucket == 'pluie') end
  local name = rec.file:lower()
  for _, w in pairs(words) do
    if name:find('_' .. w.wet:lower() .. '_v%d+') then return bucket == 'pluie' end
  end
  return bucket == 'sec'
end

function M.qualifications(memory, entries, bucket, words)
  local list, seen = {}, {}
  local function add(rec)
    if not rec or rec.problem or not rec.hash or type(rec.file) ~= 'string' then return end
    local name = rec.file:lower()
    if seen[name] or not Util.isSetupFile(rec.file) then return end
    if M.isTrial(name, words) or not sameBucket(rec, bucket, words) then return end
    seen[name] = true
    list[#list + 1] = { file = rec.file, hash = rec.hash, version = rec.version or 0, bucket = bucket }
  end
  add(memory['qualif|' .. bucket])
  add(memory['essai|' .. bucket])
  for _, v in ipairs(entries) do add(v) end
  table.sort(list, function(x, y)
    if x.version ~= y.version then return x.version > y.version end
    return x.file < y.file
  end)
  return list
end

return M
