"""Génère les dictionnaires de l'interface : src/lang_en.lua (français -> anglais, depuis tests/tools/lang_en.py) et
src/lang_es.lua, src/lang_it.lua, src/lang_de.lua (français -> espagnol, italien, allemand, depuis
tests/tools/lang_<code>/*.py, chacun définit un dict TR ; décision de Vincent du 23/12/2026).

Usage : python -I tests/tools/gen_lang.py
Les clés sont les textes français du code ; « %s » marque un trou (nombre, nom de fichier, phrase imbriquée). Une
valeur peut réordonner les trous avec « {1} », « {2} »… Chaînes longues Lua [==[ ]==] : aucun échappement.
Chaque langue a exactement les clés de l'anglais : un texte ajouté au code se traduit dans toutes les langues.
"""
import importlib.util
import re
import sys
from pathlib import Path

HERE = Path(__file__).resolve().parent
APP = HERE.parent.parent


LANGS = ('es', 'it', 'de')
NAMES = {'en': 'anglais', 'es': 'espagnol', 'it': 'italien', 'de': 'allemand'}


def load():
    spec = importlib.util.spec_from_file_location('lang_en', HERE / 'lang_en.py')
    module = importlib.util.module_from_spec(spec)
    spec.loader.exec_module(module)
    return module.EN


def load_tr(lang):
    """Dictionnaire d'une autre langue : les dict TR de tests/tools/lang_<code>/*.py réunis."""
    out = {}
    for part in sorted((HERE / f'lang_{lang}').glob('*.py')):
        scope = {}
        exec(compile(part.read_text(encoding='utf-8'), str(part), 'exec'), scope)
        for k, v in scope['TR'].items():
            if k in out and out[k] != v:
                raise ValueError(f'traduction en double, différente : {k!r} ({lang}/{part.name})')
            out[k] = v
    return out


def same_keys(en, tr, lang):
    problems = [f'{lang} : texte sans traduction : {k!r}' for k in sorted(en.keys() - tr.keys())]
    problems += [f'{lang} : traduction d\'un texte absent de l\'anglais : {k!r}' for k in sorted(tr.keys() - en.keys())]
    return problems


def check(en):
    problems = []
    for fr, value in en.items():
        if ']==]' in fr or ']==]' in value:
            problems.append(f'délimiteur interdit : {fr!r}')
        holes = fr.count('%s')
        if '{1}' in value:
            # trous omis permis (marques du pluriel français) ; jamais un trou qui n'existe pas
            for n in re.findall(r'{(\d)}', value):
                if int(n) > holes:
                    problems.append(f'trou {{{n}}} inexistant : {fr!r}')
        elif value.count('%s') != holes:
            problems.append(f'trous différents ({holes} / {value.count("%s")}) : {fr!r}')
        if fr.startswith('\n') or value.startswith('\n'):
            problems.append(f'saut de ligne en tête : {fr!r}')
    return problems


def render(en, lang='en'):
    if lang == 'en':
        lines = ['-- Généré par tests/tools/gen_lang.py depuis tests/tools/lang_en.py : ne pas modifier à la main.',
                 '-- Interface en anglais (décision de Vincent du 26/10/2026) : texte français du code -> texte anglais.',
                 'return {']
    else:
        lines = [f'-- Généré par tests/tools/gen_lang.py depuis tests/tools/lang_{lang}/ : ne pas modifier à la main.',
                 f'-- Interface en {NAMES[lang]} (décision de Vincent du 23/12/2026) : texte français du code -> traduction.',
                 'return {']
    for fr in sorted(en):
        lines.append('  [ [==[%s]==] ] = [==[%s]==],' % (fr, en[fr]))
    lines.append('}')
    return '\n'.join(lines) + '\n'


def tables():
    """Toutes les langues : { code: dictionnaire }, et les problèmes (trous, clés différentes de l'anglais)."""
    en = load()
    out, problems = {'en': en}, check(en)
    for lang in LANGS:
        tr = load_tr(lang)
        out[lang] = tr
        problems += [f'{lang} : {p}' for p in check(tr)] + same_keys(en, tr, lang)
    return out, problems


def stale():
    """Problèmes des dictionnaires, ou un src/lang_*.lua différent de ce qu'il doit être (banc : jamais livré périmé)."""
    dicts, problems = tables()
    for lang, d in dicts.items():
        target = APP / 'src' / f'lang_{lang}.lua'
        current = target.read_text(encoding='utf-8') if target.exists() else ''
        if current.replace('\r\n', '\n') != render(d, lang):
            problems.append(f'src/lang_{lang}.lua périmé : lancer python -I tests/tools/gen_lang.py')
    return problems


def main():
    dicts, problems = tables()
    if problems:
        print('\n'.join(problems[:60]))
        sys.exit(1)
    for lang, d in dicts.items():
        (APP / 'src' / f'lang_{lang}.lua').write_text(render(d, lang), encoding='utf-8')
        print(lang, len(d), 'entrées')


if __name__ == '__main__':
    main()
