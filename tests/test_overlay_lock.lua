-- Overlay très petit (méthode responsive v5.1, clause convenue avec AdvancedIA le 21/12/2026 ; audit I01 à I03) : test LOCK
-- sur la grille de l'audit (tests/overlay_lock.lua, mesures des vraies polices par tests/fontmetrics.py) et cadenas fermé
-- sans demande de taille sous le MIN_SIZE du manifest.
local tests = {}

local function scenario(file)
  local commun = PY.readApp('tests/audit/commun.lua')
  return assert(loadstring(commun .. '\n' .. PY.readApp(file), '@' .. file))()
end

tests['OL01 overlay : 2 250 cas de la grille, ni collision, ni débordement, ni texte sous 10 px'] = function()
  local bilan = scenario('tests/overlay_lock.lua')()
  assert(bilan.cas == 2250, 'cas : ' .. bilan.cas)
  PY.note('OL01', string.format('%d cas, %d textes dessinés, police la plus petite %s px, au moins %d textes par cas',
    bilan.cas, bilan.textes, tostring(bilan.police), bilan.textesMin))
  assert(bilan.police >= 10 and bilan.textesMin >= 1, 'textes absents ou trop petits')
  if #bilan.incidents > 0 then
    error(#bilan.incidents .. ' cas en défaut, dont :\n' .. table.concat(bilan.incidents, '\n', 1, math.min(12, #bilan.incidents)))
  end
end

tests['OL02 cadenas fermé, taille réduite à 50 % : aucune demande sous 140 × 15, pas de répétition'] = function()
  local Window = require('src/window')
  local h = require('fakehost').new({ car = require('fixtures/cars/lamborghini_huracan_gt3_evo2'),
    track = require('fixtures/tracks/monza'), skin = true })
  local win = h.appWindow
  local s = {}
  assert(Window.find(h, s))
  win.w, win.h = 150, 60
  local asked = {}
  local resize = win.resize
  win.resize = function(self, size)
    asked[#asked + 1] = { x = size.x, y = size.y }
    -- CSP garde le MIN_SIZE du manifest
    return resize(self, { x = math.max(size.x, 140), y = math.max(size.y, 15) })
  end
  local opts = { locked = true, mini = false, barH = 15 }
  Window.frame(h, s, opts)
  Window.rescale(h, s, 0.5 / 0.85, false)
  for _ = 1, 120 do Window.frame(h, s, opts) end
  opts.mini = true
  for _ = 1, 120 do Window.frame(h, s, opts) end
  for _, a in ipairs(asked) do
    assert(a.x >= 140 and a.y >= 15, string.format('demande sous le minimum : %d × %d', a.x, a.y))
  end
  assert(#asked <= 4, 'demandes : ' .. #asked)
end

return tests
