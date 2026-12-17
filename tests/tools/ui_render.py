"""Banc de rendu de l'interface de SetupLab hors jeu (demande du pilote du 16/12/2026 : fenêtres responsive et nettes).

Méthode commune des apps WHK Racing (specs/METHODE_RESPONSIVE.md de la session AdvancedIA, section 4) : chaque page
est dessinée dans le faux hôte (tests/fakehost.lua + tests/geohost.lua) à plusieurs tailles de fenêtre, les appels de
dessin sont enregistrés, rendus en PNG avec les vraies polices de l'app (tests/fontmetrics.py, PIL), et les défauts
sont relevés : taille ou position de texte fractionnaire, texte hors fenêtre, textes qui se chevauchent, texte qui
dépasse sa découpe, colonne perdue, commandes qui changent selon la largeur. Le rendu PIL n'est pas celui de DWrite :
il juge la géométrie, pas la netteté (seul l'essai en jeu la juge).

Usage : python -I tests/tools/ui_render.py <dossier de sortie> [filtre de page] [LxHxlangue,...] [--no-png]
"""
from pathlib import Path
import json
import sys

TOOLS = Path(__file__).resolve().parent
TESTS = TOOLS.parent
sys.path.insert(0, str(TESTS / '_vendor'))
sys.path.insert(0, str(TESTS))

import fontmetrics  # noqa: E402
import run_tests  # noqa: E402
from PIL import Image, ImageDraw  # noqa: E402

TABS = ['Tour rapide', 'Course', 'Mémoire', 'Mesure', 'Réglages', 'Capacités', 'Aide']
STATES = ['depart', 'v1', 'essai', 'validee', 'course']
# méthode commune v4 (17/12/2026) : fenêtres dès 480 px, taille du texte 0,75 à 1,5 ; overlay 0,5 à 1,5
SIZES = [(390, 390), (480, 390), (663, 646), (640, 520), (760, 700), (900, 700), (1100, 900), (1400, 900), (1920, 1000), (1920, 390)]
SCALES = [0.5, 0.85, 1, 1.5]
OVERLAY_SIZES = [(280, 160), (420, 230), (640, 320)]
OVERLAY_SCALES = [0.5, 1, 1.5]

SCENARIO = r"""
local lang = ...
local Fake = require('fakehost')
local Geo = require('geohost')
local STORE = { en = 'setuplab-store 1|settings#language=s:en', fr = 'setuplab-store 1|settings#language=s:fr' }
local h = Fake.new({ car = require('fixtures/cars/lamborghini_huracan_gt3_evo2'), track = require('fixtures/tracks/monza'),
  skin = true, lang = lang, stored = { ['setuplab:data'] = STORE[lang] } })
h.sim.raceSessionType = 1
h.texts = {}
Geo.attach(h, PY.measure)
local W, H = 780, 760
h.geoBegin(W, H)
Fake.install(h)
assert(loadfile(PY.appDir .. '/SetupLab.lua'))()
local app = rawget(_G, 'SETUPLAB').app
app.utcOffset = function() return 7200 end
app.settings.optBudgetEvalsQ, app.settings.optBudgetEvalsC = 60, 20
app.settings.refineMinLaps = 0
local function pits() h.car.isInPit, h.car.isInPitlane, h.car.speedMs = true, true, 0 end
local function frame(skipDraw)
  h.sim.time = h.sim.time + 1000 / 60
  script.SETUPLAB__UPDATE(1 / 60)
  if skipDraw then return end
  h.geoBegin(W, H)
  script.SETUPLAB__MAIN(1 / 60)
end
-- en attente d'un état : une image dessinée sur 60 (les mesures passent par Python)
local function waitFor(predicate)
  for i = 1, 60000 do
    frame(i % 60 ~= 0)
    if predicate() then return true end
  end
  error('état jamais atteint')
end
local api = {}
local e = nil
function api.state(name)
  h.tab = nil
  if name == 'depart' then
    waitFor(function() return app.discoveryState == 'done' end)
    pits()
  elseif name == 'v1' then
    app.settings.compoundChoice = app.discovery.compoundIndex
    app.handleIntents({ start = { kind = 'quali', mode = 'mine' } })
    waitFor(function() return app.refine and app.refine.version >= 1 and app.refine.phase == 'tours' end)
    pits()
  elseif name == 'essai' then
    local r = app.refine
    e = r.history[#r.history]
    app.handleIntents({ refineJudge = { version = e.version, verdict = 'essayer' } })
    waitFor(function() return app.loadCheck == nil end)
    app.ui.modify = app.ui.modify or {}
    app.ui.modify['quali_' .. e.version] = true
  elseif name == 'validee' then
    app.handleIntents({ refineJudge = { version = e.version, verdict = 'valider' } })
    waitFor(function() return app.loadCheck == nil end)
  elseif name == 'course' then
    -- même parcours que le test verrouillé (tests/test_responsive.lua) : chaque bouton attendu avant le clic
    local r = app.refine
    for _ = 1, 30 do
      h.tab = 'Tour rapide'
      h.click = 'step_continue'
      frame()
      if r.choice == nil and h.click == nil then break end
    end
    h.click = nil
    app.handleIntents({ raceLaps = 12 })
    local raceId = nil
    for _ = 1, 600 do
      h.tab = 'Course'
      frame()
      for _, rr in ipairs(h.rec) do
        if rr[1] == 'b' and tostring(rr[2]):find('^race_from_') then raceId = rr[2] end
      end
      if raceId then break end
    end
    assert(raceId, 'course depuis la qualif validée jamais proposée')
    h.click = raceId
    frame()
    h.click = nil
    assert(app.refine and app.refine.kind == 'race', 'course non partie : ' .. tostring(app.ui.message))
    waitFor(function() return app.race ~= nil and app.race.state == 'done' end)
    pits()
  end
  -- état stable avant de dessiner (après un chargement, SetupLab relance la découverte)
  waitFor(function() return app.discoveryState == 'done' and app.loadCheck == nil end)
  pits()
  h.tab = nil
  return app.perf.errors
end
-- une page : 3 images (mesures et hauteurs des fenêtres enfants établies), la dernière enregistrée
function api.draw(kind, w, hh, tab, scale)
  W, H = w, hh
  h.tab = tab
  if kind == 'overlay' then app.settings.overlayScale = scale or 1 else app.settings.textScale = scale or 1 end
  for _ = 1, 3 do
    h.ids, h.idScope = {}, ''
    if kind == 'overlay' then
      h.geoBegin(W, H)
      script.SETUPLAB__OVERLAY(1 / 60)
    elseif kind == 'debug' then
      h.geoBegin(W, H, 8, 22)
      script.SETUPLAB__DEBUG(1 / 60)
    else
      -- dessin seul : l'état ne bouge pas d'une largeur à l'autre
      h.geoBegin(W, H)
      script.SETUPLAB__MAIN(1 / 60)
    end
  end
  h.tab = nil
  return h.rec, h.geo.maxY, app.perf.errors, app.ui.tab
end
return api
"""


def rgba(c):
    return tuple(int(max(0, min(1, c[k])) * 255) for k in (1, 2, 3)) + (int(max(0, min(1, c[4])) * 255),)


def records(rec):
    out = []
    for k in range(1, len(rec) + 1):
        r = rec[k]
        out.append([r[i] for i in range(1, len(r) + 1)])
    return out


def texts_of(recs):
    """Textes enregistrés : position, taille, boîte mesurée, découpe (fenêtre enfant ou rectangle du texte)."""
    clips, out = [], []
    for r in recs:
        t = r[0]
        if t == 'P':
            box = [r[1], r[2], r[3], r[4]]
            if clips:
                c = clips[-1]
                box = [max(box[0], c[0]), max(box[1], c[1]), min(box[2], c[2]), min(box[3], c[3])]
            clips.append(box)
        elif t == 'p':
            if clips:
                clips.pop()
        elif t == 's':
            out.append({'text': r[1], 'size': r[2], 'x': r[3], 'y': r[4], 'w': r[7], 'h': r[8], 'font': r[6],
                        'color': r[5], 'clip': list(clips[-1]) if clips else None, 'lines': None})
        elif t == 'S':
            box = [r[3], r[4], r[5], r[6]]
            if clips:
                c = clips[-1]
                box = [max(box[0], c[0]), max(box[1], c[1]), min(box[2], c[2]), min(box[3], c[3])]
            lines = fontmetrics.wrap_lines(r[8], r[2], r[1], r[5] - r[3]) if r[9] else None
            out.append({'text': r[1], 'size': r[2], 'x': r[3], 'y': r[4], 'w': r[10], 'h': r[11], 'font': r[8],
                        'color': r[7], 'clip': box, 'lines': lines})
    return out


def render(recs, texts, w, h, full_h, path):
    img = Image.new('RGB', (int(w) + 16, int(full_h) + 16), (40, 0, 40))
    lay = ImageDraw.Draw(img, 'RGBA')
    ox, oy = 8, 8
    ti = 0
    clips = []
    for r in recs:
        t = r[0]
        if t in ('r', 'o'):
            box = [r[1] + ox, r[2] + oy, r[3] + ox, r[4] + oy]
            if box[2] > box[0] and box[3] > box[1]:
                if t == 'r':
                    lay.rectangle(box, fill=rgba(r[5]))
                else:
                    lay.rectangle(box, outline=rgba(r[5]))
        elif t == 'q':
            lay.polygon([(r[1] + ox, r[2] + oy), (r[3] + ox, r[4] + oy), (r[5] + ox, r[6] + oy), (r[7] + ox, r[8] + oy)],
                        fill=rgba(r[9]))
        elif t == 't':
            lay.polygon([(r[1] + ox, r[2] + oy), (r[3] + ox, r[4] + oy), (r[5] + ox, r[6] + oy)], fill=rgba(r[7]))
        elif t == 'l':
            lay.line([(r[1] + ox, r[2] + oy), (r[3] + ox, r[4] + oy)], fill=rgba(r[5]), width=max(1, int(round(r[6] or 1))))
        elif t == 'c':
            lay.ellipse([r[1] - r[3] + ox, r[2] - r[3] + oy, r[1] + r[3] + ox, r[2] + r[3] + oy], fill=rgba(r[4]))
        elif t == 'i':
            lay.rectangle([r[1] + ox, r[2] + oy, r[3] + ox, r[4] + oy], outline=(120, 120, 120, 255))
        elif t == 'P':
            clips.append(r)
        elif t == 'p':
            if clips:
                clips.pop()
        elif t in ('s', 'S'):
            tx = texts[ti]
            ti += 1
            f = fontmetrics.font(tx['font'], tx['size'])
            clip = tx['clip']
            target = Image.new('RGBA', img.size, (0, 0, 0, 0)) if clip else None
            d = ImageDraw.Draw(target) if clip else lay
            lh = fontmetrics.line_height(tx['font'], tx['size'])
            lines = tx['lines'] or [tx['text']]
            for n, line in enumerate(lines):
                d.text((tx['x'] + ox, tx['y'] + oy + n * lh), line, font=f, fill=rgba(tx['color']))
            if clip:
                mask = Image.new('L', img.size, 0)
                ImageDraw.Draw(mask).rectangle([clip[0] + ox, clip[1] + oy, clip[2] + ox, min(clip[3], 1e5) + oy], fill=255)
                alpha = Image.composite(target.getchannel('A'), Image.new('L', img.size, 0), mask)
                img.paste(target.convert('RGB'), (0, 0), alpha)
                lay = ImageDraw.Draw(img, 'RGBA')
    # bord de la fenêtre (taille réelle) en magenta ; la page qui défile continue dessous
    lay.rectangle([ox, oy, ox + w, oy + h], outline=(255, 0, 255, 255))
    img.save(path)


def issues(texts, recs, w, h, full_h):
    """Défauts (seuils de la méthode commune, section 4) ; la fenêtre compte toute sa hauteur de défilement."""
    found = []
    X1 = w
    vis = []
    for t in texts:
        x0, y0 = t['x'], t['y']
        x1, y1 = x0 + t['w'], y0 + max(t['h'] - t['size'] * 0.25, t['size'] * 0.9)
        c = t['clip']
        label = t['text'][:40]
        if t['text'].endswith('…') or t['text'].endswith('...'):
            found.append(('coupe...', label, 0))
        if abs(t['size'] - round(t['size'])) > 0.01:
            found.append(('taille', label, round(t['size'], 2)))
        if abs(x0 - round(x0)) > 0.01 or abs(y0 - round(y0)) > 0.01:
            found.append(('position', label, f'{x0:.2f},{y0:.2f}'))
        if c:
            if y0 >= c[3] or y1 <= c[1]:
                continue
            if x0 >= c[2] - 1 or x1 <= c[0] + 1:
                found.append(('colonne perdue', label, 0))
                continue
            if x1 > c[2] + 1:
                found.append(('coupe', label, round(x1 - c[2])))
            x0, x1, y0, y1 = max(x0, c[0]), min(x1, c[2]), max(y0, c[1]), min(y1, c[3])
        if x1 > X1 + 1:
            found.append(('hors fenetre', label, round(x1 - X1)))
        if x0 < -1:
            found.append(('hors fenetre', label, round(x0)))
        vis.append((x0, y0, x1, y1, t['text']))
    for i in range(len(vis)):
        a = vis[i]
        for j in range(i + 1, len(vis)):
            b = vis[j]
            ox = min(a[2], b[2]) - max(a[0], b[0])
            oy = min(a[3], b[3]) - max(a[1], b[1])
            if ox > 2 and oy > 2 and a[4] != b[4]:
                found.append(('chevauche', a[4][:30] + ' / ' + b[4][:30], round(ox)))
    # boutons qui se recouvrent (un clic pris par le mauvais) : signalé, compté à part
    btn = [r for r in recs if r[0] == 'b']
    for i in range(len(btn)):
        a = btn[i]
        for j in range(i + 1, len(btn)):
            b = btn[j]
            ox = min(a[4], b[4]) - max(a[2], b[2])
            oy = min(a[5], b[5]) - max(a[3], b[3])
            if ox > 2 and oy > 2 and a[1] != 'overlay_cover' and b[1] != 'overlay_cover':
                found.append(('boutons', f'{a[1]} / {b[1]}', round(ox)))
    return found


def fingerprint(recs):
    """Empreinte des appels de dessin (nombres à 1/1000) : deux versions du code qui dessinent pareil ont la même."""
    import hashlib

    def norm(v, top=True):
        # coordonnées au pixel (formes autrefois au sous-pixel, aujourd'hui arrondies), couleurs à 1/1000
        if isinstance(v, (int, float)) and not isinstance(v, bool):
            return str(int(v + 0.5) if v >= 0 else -int(-v + 0.5)) if top else f'{v:.3f}'
        if hasattr(v, 'keys') or hasattr(v, 'values'):
            return '{' + ','.join(norm(v[k], False) for k in sorted(v.keys(), key=str)) + '}'
        return str(v)
    text = '\n'.join('|'.join(norm(x) for x in r) for r in recs)
    return hashlib.md5(text.encode('utf-8')).hexdigest()


def pages():
    for tab in TABS:
        yield 'main_' + tab.replace(' ', '_').replace('é', 'e').replace('É', 'E'), 'main', tab
    yield 'overlay', 'overlay', None
    yield 'debug', 'debug', None


def main():
    sys.stdout.reconfigure(encoding='utf-8', errors='replace')
    args = [a for a in sys.argv[1:] if not a.startswith('--')]
    png = '--no-png' not in sys.argv
    out = Path(args[0])
    out.mkdir(parents=True, exist_ok=True)
    only = args[1] if len(args) > 1 and args[1] != '-' else None
    matrix = [(w, h, sc, lang) for lang in ('fr', 'en') for sc in SCALES for (w, h) in SIZES]
    if len(args) > 2:
        matrix = []
        for item in args[2].split(','):
            parts = item.split('x')
            if len(parts) == 3:
                parts = [parts[0], parts[1], '1', parts[2]]
            matrix.append((int(parts[0]), int(parts[1]), float(parts[2]), parts[3]))
    report = {}
    for lang in sorted({m[3] for m in matrix}, key=lambda x: x != 'fr'):
        lua = run_tests.runtime()
        cache = {}

        def measure(spec, size, text, wrap, cache=cache):
            key = (spec, size, text, wrap)
            hit = cache.get(key)
            if hit is None:
                hit = fontmetrics.measure(spec, size, text, wrap)
                cache[key] = hit
            return hit
        lua.globals().PY.measure = measure
        print(f'langue {lang} : préparation des états', flush=True)
        api = lua.execute(SCENARIO, lang)
        sizes = [(w, h, sc) for (w, h, sc, lg) in matrix if lg == lang]
        scales = sorted({sc for (_, _, sc) in sizes})
        for state in STATES:
            errors = api.state(state)
            print(f'état {state} prêt', flush=True)
            ids_by_page = {}
            for name, kind, tab in pages():
                if only and only not in name and only not in state:
                    continue
                if kind == 'overlay':
                    # fenêtre de l'overlay à la taille choisie (elle suit le réglage)
                    osc = OVERLAY_SCALES if len(scales) > 1 else [1]
                    variants = [(round(w * sc), round(h * sc), sc) for sc in osc for (w, h) in OVERLAY_SIZES]
                elif kind == 'debug':
                    variants = [v for v in sizes if v[0] <= 1100]
                else:
                    variants = sizes
                for (w, h, sc) in variants:
                    rec, max_y, errors, shown = api.draw(kind, w, h, tab, sc)
                    recs = records(rec)
                    full_h = max(h, int(max_y) + 8)
                    texts = texts_of(recs)
                    key = f'{state}_{name}_{lang}_{w}x{h}' + ('' if sc == 1 else f'_s{sc}')
                    # PNG : échelle 1, et les bords de la matrice aux autres échelles
                    if png and (sc in (1, 0.85) or w <= 640 or w >= 1920 or kind == 'overlay'):
                        render(recs, texts, w, h, full_h, out / f'{key}.png')
                    iss = issues(texts, recs, w, h, full_h)
                    if kind == 'main' and shown != tab:
                        iss.append(('onglet', f'{tab} demandé, {shown} affiché', 0))
                    ids = sorted({r[1] for r in recs if r[0] == 'b' and not str(r[1]).startswith('tab_')})
                    ids_by_page.setdefault(name, {})[(w, sc)] = ids
                    kinds = {}
                    for it in iss:
                        kinds[it[0]] = kinds.get(it[0], 0) + 1
                    fonts = [r[2] for r in recs if r[0] in ('s', 'S') and isinstance(r[2], (int, float))]
                    if fonts:
                        kinds['police_min'] = int(min(fonts))
                    report[key] = {'kinds': kinds, 'issues': iss[:120], 'errors': errors, 'height': full_h,
                                   'hash': fingerprint(recs)}
                    print(f'{key:52s} ' + ' '.join(f'{k}={v}' for k, v in sorted(kinds.items()))
                          + (f' ERREURS={errors}' if errors else ''), flush=True)
            # commandes perdues selon la largeur (fenêtre principale, à partir de 640)
            for name, by_w in ids_by_page.items():
                allids = set().union(*by_w.values())
                for w, ids in by_w.items():
                    lost = sorted(allids - set(ids))
                    if lost and not name.startswith('overlay'):
                        key = f'{state}_{name}_{lang}_{w[0]}_s{w[1]}'
                        report.setdefault('_commandes', {})[key] = lost
                        print(f'{key:52s} commandes absentes : {lost}', flush=True)
    (out / 'report.json').write_text(json.dumps(report, ensure_ascii=False, indent=1), encoding='utf-8')
    total = {}
    for key, v in report.items():
        if key.startswith('_'):
            continue
        for k, n in v['kinds'].items():
            total[k] = total.get(k, 0) + n
    print('TOTAL ' + ' '.join(f'{k}={v}' for k, v in sorted(total.items())), flush=True)


if __name__ == '__main__':
    main()
