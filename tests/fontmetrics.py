"""Mesure et rendu du texte avec les vraies polices de l'app (fonts/, licence OFL), pour le banc de mise en page.

Demande du pilote du 16/12/2026 (fenêtres responsive et nettes, même méthode qu'AdvancedIA) : le banc dessine chaque
page dans l'hôte de test, mesure le texte avec ces polices (PIL) et rend des PNG. Une police DWrite de CSP
(« Barlow Condensed:fonts/barlowcondensed;Weight=Black;Style=Italic ») devient le fichier TTF correspondant.
Le rendu PIL n'est pas celui de DWrite : il sert à la géométrie (débordements, chevauchements), pas à juger la netteté.
"""
from pathlib import Path

from PIL import ImageFont

FONTS = Path(__file__).resolve().parent.parent / 'fonts'

# famille, graisse, style -> fichier (et graisse de la police variable)
FILES = {
    ('barlow', 'regular', ''): ('barlow/Barlow-Regular.ttf', None),
    ('barlow', 'semibold', ''): ('barlow/Barlow-SemiBold.ttf', None),
    ('barlow', 'bold', ''): ('barlow/Barlow-SemiBold.ttf', None),
    ('barlow condensed', 'black', 'italic'): ('barlowcondensed/BarlowCondensed-BlackItalic.ttf', None),
    ('barlow condensed', 'ultrabold', 'italic'): ('barlowcondensed/BarlowCondensed-ExtraBoldItalic.ttf', None),
    ('barlow condensed', 'extrabold', 'italic'): ('barlowcondensed/BarlowCondensed-ExtraBoldItalic.ttf', None),
    ('barlow condensed', 'bold', ''): ('barlowcondensed/BarlowCondensed-Bold.ttf', None),
    ('barlow condensed', 'semibold', ''): ('barlowcondensed/BarlowCondensed-SemiBold.ttf', None),
    ('jetbrains mono', 'medium', ''): ('jetbrainsmono/JetBrainsMono-Variable.ttf', 500),
}
DEFAULT = ('barlow', 'regular', '')

# Ce que le jeu dessine vraiment (captures du 23/12/2026) : DWrite ne trouve pas « Barlow Condensed » dans le dossier de l'app
# et prend Segoe UI, bien plus large (« BAGNATO » en corps 16 : 78 px à l'écran, 53 px avec Barlow Condensed). Polices lues
# dans Windows, jamais copiées ; sans elles (autre système), la police prévue.
WINDOWS = Path('C:/Windows/Fonts')
GAME = {
    ('barlow condensed', 'black', 'italic'): 'seguibli.ttf',
    ('barlow condensed', 'ultrabold', 'italic'): 'seguibli.ttf',
    ('barlow condensed', 'extrabold', 'italic'): 'seguibli.ttf',
    ('barlow condensed', 'bold', ''): 'segoeuib.ttf',
    ('barlow condensed', 'semibold', ''): 'seguisb.ttf',
}

_cache = {}


def parse(spec):
    """« Famille:dossier;Weight=X;Style=Y » -> (famille, graisse, style) en minuscules."""
    if not spec:
        return DEFAULT
    parts = str(spec).split(';')
    family = parts[0].split(':')[0].strip().lower()
    weight, style = 'regular', ''
    for p in parts[1:]:
        k, _, v = p.partition('=')
        if k.strip().lower() == 'weight':
            weight = v.strip().lower()
        elif k.strip().lower() == 'style':
            style = v.strip().lower()
    key = (family, weight, style)
    if key not in FILES:
        # police inconnue (Segoe UI : polices de l'app introuvables) : erreur, jamais une mesure fausse en silence
        raise ValueError(f'police inconnue du banc : {spec}')
    return key


def font(spec, size, game=False):
    key = (parse(spec), float(size), game)
    f = _cache.get(key)
    if f is None:
        path, wght = FILES[key[0]]
        if game and (WINDOWS / GAME.get(key[0], '-')).is_file():
            path, wght = WINDOWS / GAME[key[0]], None
        # PIL : taille en pixels par cadratin, comme la taille DWrite (en DIP, 1 DIP = 1 px à 100 %)
        f = ImageFont.truetype(str(FONTS / path), size=max(1.0, float(size)), layout_engine=ImageFont.Layout.BASIC)
        if wght is not None:
            try:
                f.set_variation_by_axes([wght])
            except Exception:  # noqa: BLE001 - police variable non prise en charge par cette version de PIL
                pass
        _cache[key] = f
    return f


def line_height(spec, size, game=False):
    ascent, descent = font(spec, size, game).getmetrics()
    return ascent + descent


def wrap_lines(spec, size, text, width, game=False):
    """Retour à la ligne aux espaces (comme DWrite), mots trop longs coupés au caractère."""
    f = font(spec, size, game)
    out = []
    for para in str(text).split('\n'):
        words = para.split(' ')
        line = ''
        for word in words:
            cand = word if line == '' else line + ' ' + word
            if f.getlength(cand) <= width or line == '' and f.getlength(word) <= width:
                line = cand
                continue
            if line:
                out.append(line)
            line = ''
            # mot plus large que la ligne : coupé
            while f.getlength(word) > width and len(word) > 1:
                n = len(word)
                while n > 1 and f.getlength(word[:n]) > width:
                    n -= 1
                out.append(word[:n])
                word = word[n:]
            line = word
        out.append(line)
    return out


def measure(spec, size, text, wrap=0, game=False):
    """Largeur et hauteur du texte (largeur de la ligne la plus longue si retour à la ligne)."""
    f = font(spec, size, game)
    lh = line_height(spec, size, game)
    if wrap and wrap > 0:
        lines = wrap_lines(spec, size, text, wrap, game)
    else:
        lines = str(text).split('\n')
    w = max((f.getlength(line) for line in lines), default=0.0)
    return float(w), float(lh * max(1, len(lines)))
