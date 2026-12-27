"""Vérification hors ligne du ZIP de SetupLab et simulation de son installation.

Usage : python -I tests/check_package.py dist/SetupLab-<version>.zip [--previous <ancien.zip>]
Le script exécute uniquement l'utilitaire et la mise à jour du projet courant.
Les deux archives sont lues en mémoire. Aucun fichier extrait ni requête réseau.
"""
import argparse
import hashlib
import io
from pathlib import Path
import re
import sys
import zipfile

from lupa.luajit21 import LuaRuntime

ROOT = Path(__file__).resolve().parents[1]
sys.path.insert(0, str(ROOT / 'tests'))
import package as release


def check(ok, reason):
    if not ok:
        raise ValueError(reason)


def contents(blob, *, previous=False):
    with zipfile.ZipFile(io.BytesIO(blob)) as archive:
        root = '' if previous and 'manifest.ini' in archive.namelist() else 'SetupLab/'
        names = archive.namelist()
        check(all(name.startswith(root) for name in names), 'fichier hors du dossier SetupLab')
        check(len(names) == len(set(name.casefold() for name in names)), 'doublon dans le ZIP')
        check(sum(item.file_size for item in archive.infolist()) < 64 * 1024 * 1024, 'volume décompressé inattendu')
        return {name[len(root):]: archive.read(name) for name in names if not name.endswith('/')}


def index(files):
    files['files.txt'] = ('\n'.join(sorted(set(files) | {'files.txt', 'files.sha256'})) + '\n').encode()
    files['files.sha256'] = ''.join(
        f'{hashlib.sha256(files[name]).hexdigest()}  {name}\n' for name in sorted(files)
        if name != 'files.sha256').encode()


def inspect(path, *, rebuild=False):
    blob = path.read_bytes()
    target = contents(blob)
    sources = {p.relative_to(ROOT).as_posix(): p.read_bytes() for p in release.collect()}
    index(sources)
    check(sources.keys() == target.keys(), f'liste de fichiers différente du projet {sources.keys() ^ target.keys()}')
    for name in sources:
        check(sources[name] == target[name], f'contenu inattendu dans le ZIP pour {name}')
    release.check_links(target)
    if rebuild:
        other = release.build_zip(dict(reversed(list(sources.items()))))
        check(other == blob, 'archive différente après reconstruction')
        print('OK archive identique après reconstruction en ordre inverse')
    digest = hashlib.sha256(blob).hexdigest()
    check(path.with_suffix('.sha256').read_text(encoding='ascii').strip() == f'{digest}  {path.name}', 'empreinte différente')
    check(path.name == f'SetupLab-{release.version_of_manifest()}.zip', 'version du ZIP inattendue')
    return blob, target, (path.parent / 'update.txt').read_bytes(), digest


DRIVER = b"""
local current, meta, body, origin, entries, checksum, mode = ...
local updater = require('src/updater')
local app, temp, disk, directories, names = 'app/', 'temp', {}, {}, {}
for name, data in pairs(origin) do disk[app .. name] = data end
local extra = app .. 'Notice-SetupLab/local.txt'
disk[extra] = 'local'
for name in pairs(entries) do names[#names + 1] = 'SetupLab/' .. name end
local damaged, writes, restarts, watched = false, 0, 0, true
local host = {}
host.ac = {
  checksumSHA256 = checksum,
  getPatchVersion = function() return '0.3.2-preview2' end,
  pauseFilesWatching = function(pause) watched = not pause end,
  restartApp = function() restarts = restarts + 1 end,
}
host.io = {
  dirExists = function(path) return directories[path] == true end,
  createDir = function(path) directories[path] = true end,
  fileExists = function(path) return disk[path] ~= nil end,
  fileInUse = function() return false end,
  load = function(path) return disk[path] end,
  scanZip = function(blob) assert(blob == body); return names end,
  loadFromZip = function(blob, path) assert(blob == body); return entries[path:sub(#updater.ROOT + 1)] end,
  extractFromZipAsync = function(blob, where, _, done)
    assert(blob == body and where:sub(1, 5) == 'temp/')
    directories[where] = true
    for name, data in pairs(entries) do disk[where .. '/SetupLab/' .. name] = data end
    done(nil)
  end,
  copyFile = function(src, dst, new)
    if not disk[src] or (new and disk[dst]) then return false end
    if dst:sub(1, #app) == app then
      writes = writes + 1
      if mode == 'truncate' and dst == app .. 'SetupLab.lua' and not damaged then
        damaged, disk[dst] = true, disk[src]:sub(1, 11)
        return true
      end
    end
    disk[dst] = disk[src]
    return true
  end,
  recycle = function(path) disk[path] = nil; return true end,
}
local requests = 0
host.web = { get = function(url, _, done)
  requests = requests + 1
  local info = url == updater.INFO_URL
  assert(info == (requests == 1) and requests <= 2)
  done(nil, { status = 200, body = info and meta or body })
end }
local job = updater.new()
assert(updater.check(job, host, current) and job.state == 'available', job.why or job.state)
assert(updater.apply(job, host, {app = 'app', temp = temp}, current))
assert(requests == 2 and watched and disk[extra] == 'local')
local expected = origin
if mode == 'install' then
  assert(job.state == 'done' and restarts == 1 and writes > 0, job.why or job.state)
  expected = entries
else
  assert(job.state == 'failed' and not job.mixed and restarts == 0, job.why or job.state)
  if mode == 'truncate' then assert(damaged and writes > 1, job.why)
  else assert(writes == 0, job.why) end
end
for name, data in pairs(expected) do assert(disk[app .. name] == data, name) end
for name, data in pairs(disk) do
  if name:sub(1, #app) == app and name ~= extra then
    local rel = name:sub(#app + 1)
    if not expected[rel] and mode == 'install' and not origin['files.sha256'] then
      assert(origin[rel] == data, name)
    else assert(expected[rel] == data, name) end
  end
end
return writes
"""


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument('archive', type=Path)
    parser.add_argument('--previous', type=Path)
    parser.add_argument('--rebuild', action='store_true', help='reconstruire avec la même version du compresseur')
    args = parser.parse_args()
    body, files, meta, digest = inspect(args.archive, rebuild=args.rebuild)
    lua = LuaRuntime(encoding=None, unpack_returned_tuples=True)
    for name in ('src/util', 'src/updater'):
        module = lua.execute((ROOT / (name + '.lua')).read_bytes())
        lua.globals().package.loaded[name.encode()] = module

    def as_lua(items):
        return lua.table_from({name.encode(): data for name, data in items.items()})

    package = as_lua(files)

    def simulate(before, mode, description):
        current = re.search(rb'^VERSION=([^\r\n]+)', before['manifest.ini'], re.M).group(1)
        writes = lua.execute(DRIVER, current, meta, body, as_lua(before), package,
                             lambda data: hashlib.sha256(data).digest(), mode)
        print(f'OK {description} ({writes} copies virtuelles dans le dossier cible)')

    synthetic = {'manifest.ini': b'[ABOUT]\nVERSION=0.1.0\n', 'SetupLab.lua': b'-- build A\n',
                 'src/util.lua': b'-- previous\n', 'src/unused.lua': b'-- retired\n'}
    index(synthetic)
    simulate(synthetic, b'install', 'installation avec ancien index et retrait justifié')
    simulate(synthetic, b'truncate', 'restauration complète après troncature du dernier fichier')
    simulate({**synthetic, 'src/util.lua': b'-- local edit\n'}, b'protect', 'modification locale protégée')
    if args.previous:
        before = contents(args.previous.read_bytes(), previous=True)
        simulate(before, b'install', 'migration depuis le paquet fourni')
        simulate(before, b'truncate', 'retour au paquet fourni après troncature')
    print(f'OK {len(files)} fichiers, {len(body)} octets, SHA-256 {digest}')


if __name__ == '__main__':
    main()
