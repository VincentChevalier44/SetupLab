local Updater = require('src/updater')
-- Réutilise les objets en mémoire du test UP03. Le téléchargement est une réponse Lua simulée.
local up=assert(loadfile(PY.appDir..'/tests/test_updater.lua'))()
local support={}
for name,fn in pairs(up) do
  if name:find('^UP03 ') then
    for i=1,60 do
      local k,v=debug.getupvalue(fn,i)
      if not k then break end
      support[k]=v
    end
  end
end
local function preparer()
  local h,a=support.boot()
  local body,sha=support.newZip(h)
  support.available(h,a,body,sha)
  a.handleIntents({updateApply=true})
  assert(#h.webCalls==2)
  return h,a,function() h.webCalls[2].callback(nil,{status=200,body=body,headers={}}) end
end
tests['MA01 téléchargement terminé pendant un replay'] = function()
  local h,a,fin=preparer()
  h.sim.isReplayActive=true
  a.nextContextAt=0
  frame(h)
  assert(a.inert)
  fin()
  return #h.copies==0,fmt('inerte=%s, copies=%d, redémarrages=%d, état=%s',a.inert,#h.copies,h.restarts,a.updater.state)
end
tests['MA02 suppression de module refusée et compte rendu'] = function()
  local h,a,fin=preparer()
  h.io.recycle=function() return false end
  fin()
  local existe = h.written[support.APPDIR..'/src/vieux.lua'] ~= nil
  return not existe or a.updater.state~='done' or a.updater.stale==0,fmt('état=%s, compteur=%s, ancien module présent=%s',
    a.updater.state,tostring(a.updater.stale),tostring(existe))
end
tests['MA03 retour au stand imposé si la voiture repart avant la fin du téléchargement'] = function()
  local h,a,fin=preparer()
  h.car.isInPit=false
  h.car.speedMs=20
  fin()
  return #h.copies==0 and a.updater.state=='failed',fmt('copies=%d, état=%s',#h.copies,a.updater.state)
end
tests['MA04 validation de la liste des modules livrés'] = function()
  local liste=Updater.checkZip({'SetupLab/SetupLab.lua','SetupLab/manifest.ini'},'9.0.0','VERSION=9.0.0')
  local obsoletes=liste and Updater.staleFiles('SetupLab.lua\nmanifest.ini\nsrc/config.lua\nsrc/ui.lua\n',liste) or {}
  return liste==nil,fmt('archive limitée aux deux fichiers racine acceptée=%s, modules classés périmés=%d',
    tostring(liste~=nil),#obsoletes)
end
tests['MA05 changement de casse du nom d’un fichier Windows'] = function()
  local liste=Updater.staleFiles('src/config.lua\nsrc/ui.lua\n',{'src/Config.lua','src/ui.lua'})
  return #liste==0,fmt('anciens fichiers à enlever=%d',#liste)
end
tests['MA06 contrôle du numéro de version'] = function()
  local acceptes={}
  for _,v in ipairs({'2.0.6-','2.0.6.','2.0.6beta','2.0.6-beta..2'}) do
    if Updater.parseVersion(v) then acceptes[#acceptes+1]=v end
  end
  return #acceptes==0,'numéros ambigus acceptés = '..table.concat(acceptes,', ')
end
return tests
