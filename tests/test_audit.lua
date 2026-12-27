-- Audit contradictoire de la bêta 2.0.6 (nuit du 20 au 21/12/2026) : les 72 scénarios de l'audit, gardés comme tests
-- de non-régression. Chaque scénario renvoie (satisfait, observation) : true = conforme, false = écart reproduit,
-- nil = mesure sans verdict. Ceux de CONFORMES doivent être conformes ; les autres sont relevés (PY.note) sans faire
-- échouer le banc, mais une erreur Lua fait toujours échouer le test.
-- Les fichiers tests/audit/*.lua reprennent tels quels commun.txt et scenarios/*.txt du dossier d'audit (seuls les
-- scénarios dont le comportement attendu a changé avec un correctif sont adaptés, avec un commentaire).
local tests = {}

local CONFORMES = {}
for id in ([[
  ET10 MA03 MA05 IH04 LI04 RB05 PH03 PH04 PH06 PH07 MT03 MT04
  ST01 ST02 ST03 ST04 ST05 ST06 ST07 ST08 ST09
  ET01 ET02 ET03 ET04 ET05 ET06 ET07 ET08 ET09
  CO01 CO02 CO03 CO04 CO05 CO06
  MA01 MA02 MA04 MA06
  MO01 MO02 MO03 MO04 MO05 MO06 MO07
  LI01 LI02 LI03 LI05 LI06
  RB01 RB02 RB03 RB04 RB06
  PH01 PH02
  MT01 MT02 MT05
  PF01 PF02 PF03 PF04
  IH01 IH02 IH03
]]):gmatch('%S+') do CONFORMES[id] = true end

local GROUPES = {
  '01_stockage', '02_etats', '03_correlation', '04_installation', '05_performance', '06_interface',
  '07_modele', '08_compagnes', '09_carburant', '10_physique', '11_meteo',
}

local commun = PY.readApp('tests/audit/commun.lua')
for _, groupe in ipairs(GROUPES) do
  local texte = commun .. '\n' .. PY.readApp('tests/audit/' .. groupe .. '.lua')
  local cas = assert(loadstring(texte, '@tests/audit/' .. groupe .. '.lua'))()
  for titre, fn in pairs(cas) do
    local id = titre:match('^(%u%u%d%d) ')
    tests['AU ' .. titre] = function()
      local ok, detail = fn()
      if CONFORMES[id] then
        assert(ok == true, id .. ' : ' .. tostring(detail))
      else
        PY.note('AU ' .. id, (ok == true and 'conforme' or ok == false and 'écart' or 'mesure') .. ' — ' .. tostring(detail))
      end
    end
  end
end

return tests
