"""Empaquetage de SetupLab (J8) : archive zip de l'app distribuable, sans le banc d'essai.

Le dossier tests/ contient des données de mods tiers (dont un mod commercial) : il n'est JAMAIS
distribué. Le script refuse d'écrire l'archive si un fichier hors de la liste blanche s'y glisse, si la
version du manifeste diffère de celle de config.lua, ou si un fichier distribué contient un appel
interdit (§16.2).

Usage : python -I tests/package.py            -> dist/SetupLab-<version>.zip et son empreinte SHA-256
"""
from pathlib import Path
import hashlib
import re
import sys
import zipfile

APP = Path(__file__).resolve().parent.parent
DIST = APP / 'dist'

# Liste blanche : fichiers et dossiers distribués (tout le reste est exclu).
FILES = ['SetupLab.lua', 'manifest.ini', 'logo.png', 'whk_racing.png', 'README.md', 'CHANGELOG.md', 'LICENSE']
DIRS = {'src': ('.lua',), 'docs': ('.md', '.html'), 'fonts': ('.ttf', '.txt')}
# os.preciseClock (horloge officielle de CSP) : seule exception, accord de Vincent du 29/10/2026 ; os.date (heure locale,
# accord du 03/11/2026) n'est jamais appelée directement : la colle la lit et la passe (aucun « os.date( » distribué) ;
# os.openURL (section « WHK Racing », demande de Vincent du 06/12/2026) de même : lue par la colle dans host.openURL,
# appelée seulement sur un clic, voiture arrêtée, pour les adresses de Config.whk (Config.whkUrlAllowed)
FORBIDDEN = re.compile(r'\b(os\.(?!preciseClock\b)\w+|loadstring|dofile)\s*\(')
# réseau : mise à jour en jeu seulement (demande de Vincent du 02/11/2026), lecture et téléchargement depuis
# src/updater.lua ; aucun envoi (post, request, socket)
NETWORK = re.compile(r'\bweb\.(\w+)')
NETWORK_ALLOWED = {'src/updater.lua': {'get', 'timeouts'}}


def version_of_config():
    text = (APP / 'src' / 'config.lua').read_text(encoding='utf-8')
    m = re.search(r"M\.version = '([0-9]+\.[0-9]+\.[0-9]+(?:-[0-9A-Za-z.]+)?)'", text)
    if not m:
        sys.exit('version introuvable dans src/config.lua')
    return m.group(1)


def version_of_manifest():
    text = (APP / 'manifest.ini').read_text(encoding='utf-8')
    m = re.search(r'^VERSION=([0-9]+\.[0-9]+\.[0-9]+(?:-[0-9A-Za-z.]+)?)$', text, re.M)
    if not m:
        sys.exit('VERSION introuvable dans manifest.ini')
    return m.group(1)


def collect():
    out = []
    for name in FILES:
        path = APP / name
        if not path.is_file():
            sys.exit(f'fichier manquant : {name}')
        out.append(path)
    for folder, suffixes in DIRS.items():
        for path in sorted((APP / folder).rglob('*')):
            if path.is_file():
                if path.suffix not in suffixes or '__pycache__' in path.parts:
                    sys.exit(f'fichier inattendu dans {folder}/ : {path.name}')
                out.append(path)
    return out


def check_docs(version):
    """Audit D01 (21/12/2026) : version courante identique partout où elle est affichée, ancres internes des notices
    existantes. Les versions anciennes du journal ne sont pas touchées : seule la première entrée est lue."""
    short = version.split('beta.', 1)[-1]
    expected = {
        'manifest.ini': [f'DESCRIPTION=Beta {short}.'],
        'README.md': [f'**Version 1.0 — beta {short}** (`{version}`)'],
        'docs/notice.html': [f'Version 1.0 — beta {short}<', f'SetupLab-{version}.zip',
                             f'SetupLab 1.0 — beta {short} (<code>{version}</code>)'],
        'docs/notice.fr.html': [f'Version 1.0 — bêta {short}<', f'SetupLab-{version}.zip',
                                f'SetupLab 1.0 — bêta {short} (<code>{version}</code>)'],
    }
    for rel, needles in expected.items():
        text = (APP / rel).read_text(encoding='utf-8')
        for needle in needles:
            if needle not in text:
                sys.exit(f'version à jour absente de {rel} : « {needle} »')
    first = re.search(r'^## (\S+)', (APP / 'CHANGELOG.md').read_text(encoding='utf-8'), re.M)
    if not first or first.group(1) != version:
        sys.exit(f'CHANGELOG.md : la première entrée doit être {version}')
    for rel in ('docs/notice.html', 'docs/notice.fr.html'):
        text = (APP / rel).read_text(encoding='utf-8')
        ids = set(re.findall(r'\bid="([^"]+)"', text))
        for ref in re.findall(r'href="#([^"]*)"', text):
            if ref and ref not in ids:
                sys.exit(f'ancre interne absente dans {rel} : #{ref}')


def check_images():
    """Logo officiel du 21/12/2026 (logo.png, nouveau nom : un fichier chargé par le jeu ne change jamais au même chemin) :
    chaque image nommée par le manifeste (ICON=) ou dessinée par le code (drawImage) est distribuée et présente."""
    names = set(re.findall(r'^ICON=(\S+)$', (APP / 'manifest.ini').read_text(encoding='utf-8'), re.M))
    for path in [APP / 'SetupLab.lua', *sorted((APP / 'src').glob('*.lua'))]:
        names.update(re.findall(r"drawImage,\s*'([^']+)'", path.read_text(encoding='utf-8')))
    if not names:
        sys.exit('aucune image trouvée dans manifest.ini ni dans le code')
    for name in sorted(names):
        if name not in FILES or not (APP / name).is_file():
            sys.exit(f'image absente du paquet : {name}')


def main():
    version = version_of_config()
    if version_of_manifest() != version:
        sys.exit(f'versions différentes : config.lua {version}, manifest.ini {version_of_manifest()}')
    check_docs(version)
    check_images()
    files = collect()
    for path in files:
        rel = path.relative_to(APP).as_posix()
        if rel.startswith('tests/') or rel.startswith('dist/'):
            sys.exit(f'refusé : {rel} ne doit jamais être distribué')
        if path.suffix == '.lua':
            text = path.read_text(encoding='utf-8')
            # commentaires retirés avant la recherche d'appels interdits
            code = re.sub(r'--\[\[.*?\]\]', '', text, flags=re.S)
            code = re.sub(r'--[^\n]*', '', code)
            hit = FORBIDDEN.search(code)
            if hit:
                sys.exit(f'appel interdit (§16.2) dans {rel} : {hit.group(0)}')
            for net in NETWORK.finditer(code):
                if net.group(1) not in NETWORK_ALLOWED.get(rel, set()):
                    sys.exit(f'appel réseau interdit dans {rel} : {net.group(0)}')
    DIST.mkdir(exist_ok=True)
    target = DIST / f'SetupLab-{version}.zip'
    if target.exists():
        sys.exit(f'{target.name} existe déjà : jamais d\'écrasement (changer de version)')
    rels = [path.relative_to(APP).as_posix() for path in files]
    with zipfile.ZipFile(target, 'w', zipfile.ZIP_DEFLATED) as z:
        for path, rel in zip(files, rels):
            z.write(path, 'SetupLab/' + rel)
        # liste des fichiers de la version : la mise à jour en jeu suivante retire ceux qui n'existent plus
        z.writestr('SetupLab/files.txt', '\n'.join(sorted(rels + ['files.txt'])) + '\n')
    with zipfile.ZipFile(target) as z:
        names = z.namelist()
    if any('/tests/' in n or n.endswith('.py') for n in names):
        target.unlink()
        sys.exit('archive refusée : banc d\'essai présent')
    digest = hashlib.sha256(target.read_bytes()).hexdigest()
    # fichier de version lu par la mise à jour en jeu : à pousser sur main APRÈS la publication de la release.
    # Dépôt renommé SetupLab (05/11/2026) : « download= » au nouveau nom (1.5.8 et plus) ; « url= » garde l'ancien nom,
    # exigé par les versions 1.5.4 à 1.5.7 déjà installées (sinon elles ne trouveraient plus de mise à jour).
    (DIST / 'update.txt').write_text(
        f'version={version}\nurl=https://github.com/VincentChevalier44/ACSetupLab/releases/download/v{version}/{target.name}\n'
        f'download=https://github.com/VincentChevalier44/SetupLab/releases/download/v{version}/{target.name}\n'
        f'sha256={digest}\nsize={target.stat().st_size}\n', encoding='utf-8', newline='\n')
    (DIST / f'SetupLab-{version}.sha256').write_text(f'{digest}  {target.name}\n', encoding='utf-8')
    print(f'{target} : {len(names)} fichiers, {target.stat().st_size} octets, SHA-256 {digest}')


if __name__ == '__main__':
    main()
