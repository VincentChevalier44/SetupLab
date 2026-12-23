-- Défauts vus en jeu le 23/12/2026 dans les nouvelles langues : le banc comparait les textes entre eux, jamais à leur case ni à
-- leur bouton. État de la piste dans sa case, texte au-dessus du bouton, titre et précision séparés, liste des langues entière.
local T = require('t')
local Fake = require('fakehost')
local Geo = require('geohost')
local L = require('src/i18n')

local tests = {}
local LANGS = { 'fr', 'en', 'es', 'it', 'de' }

local function boot(lang)
  local h = Fake.new({ car = require('fixtures/cars/lamborghini_huracan_gt3_evo2'), track = require('fixtures/tracks/monza'),
    skin = true, lang = lang, stored = { ['setuplab:data'] = 'setuplab-store 1|settings#language=s:' .. lang } })
  h.sim.raceSessionType = 1
  Geo.attach(h, PY.measureGame) -- polices réellement affichées par le jeu
  h.geoBegin(780, 760)
  Fake.install(h)
  assert(loadfile(PY.appDir .. '/SetupLab.lua'))()
  local app = rawget(_G, 'SETUPLAB').app
  h.car.isInPit, h.car.isInPitlane, h.car.speedMs = true, true, 0
  for _ = 1, 60000 do
    h.sim.time = h.sim.time + 1000 / 60
    h.ids, h.idScope = {}, ''
    script.SETUPLAB__UPDATE(1 / 60)
    if app.discoveryState == 'done' then break end
  end
  T.eq(app.discoveryState, 'done')
  return h, app
end

local function draw(h, w, hh, tab)
  h.tab = tab
  for _ = 1, 2 do
    h.ids, h.idScope = {}, ''
    h.geoBegin(w, hh)
    script.SETUPLAB__MAIN(1 / 60)
  end
  h.tab = nil
end

local function capitals(s)
  s = s:upper()
  for small, big in pairs({ ['ä'] = 'Ä', ['ö'] = 'Ö', ['ü'] = 'Ü', ['é'] = 'É', ['è'] = 'È', ['à'] = 'À', ['ù'] = 'Ù', ['ó'] = 'Ó',
    ['í'] = 'Í', ['á'] = 'Á', ['ú'] = 'Ú', ['ñ'] = 'Ñ', ['ß'] = 'SS' }) do s = s:gsub(small, big) end
  return s
end

-- Premier texte dessiné qui commence ainsi : { x0, y0, x1, y1 } (texte d'une ligne ou à la ligne).
local function find(h, text)
  for _, r in ipairs(h.rec) do
    if (r[1] == 's' or r[1] == 'S') and r[2]:sub(1, #text) == text then
      return { r[4], r[5], r[4] + r[r[1] == 's' and 8 or 11], r[5] + r[r[1] == 's' and 9 or 12] }
    end
  end
  return nil
end

tests['LV01 état de la piste (sec, pluie) dans sa case, dans les 5 langues'] = function()
  for _, lang in ipairs(LANGS) do
    local h, app = boot(lang)
    for _, state in ipairs({ 'Sec', 'Pluie' }) do
      app.wet.state = state == 'Pluie' and 'pluie' or 'sec'
      for _, size in ipairs({ { 390, 390 }, { 663, 646 }, { 1100, 900 } }) do
        draw(h, size[1], size[2], 'Tour rapide')
        local word = capitals(L.t(state))
        -- la part « Pleine charge » (« 33% ») finit au bord droit de la dernière case
        local value, percent = find(h, word), nil
        for _, r in ipairs(h.rec) do
          if r[1] == 's' and r[2]:find('^%d+%%$') and value and r[5] > value[4] then percent = percent or (r[4] + r[8]) end
        end
        T.ok(value and percent, lang .. ' : « ' .. word .. ' » affiché')
        T.ok(value[3] <= percent - 1, lang .. ' ' .. size[1] .. ' px : « ' .. word .. ' » dépasse de sa case ('
          .. value[3] .. ' > ' .. percent .. ')')
      end
    end
  end
end

tests['LV02 course sans qualification : texte entier au-dessus du bouton, dans les 5 langues'] = function()
  for _, lang in ipairs(LANGS) do
    local h = boot(lang)
    for _, size in ipairs({ { 390, 390 }, { 663, 646 }, { 1100, 900 } }) do
      draw(h, size[1], size[2], 'Course')
      local body = find(h, (L.t('La course part d\'un setup de qualification SetupLab validé (au moins une v1). Vos tours avec lui '
        .. 'donnent votre rythme.')):sub(1, 20))
      local button = find(h, capitals(L.t('Aller à l\'onglet QUALIF')))
      T.ok(body and button, lang .. ' : texte et bouton affichés')
      T.ok(body[4] <= button[2] - 2, lang .. ' ' .. size[1] .. ' px : texte sous le bouton (' .. body[4] .. ' > ' .. button[2] .. ')')
    end
  end
end

return tests
