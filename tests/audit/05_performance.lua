tests['PF01 progression avec dessin durablement plus long que la garde'] = function()
  local h,a=ready({skin=true})
  local heure=0
  a.clock=function() return heure end
  local draw=h.ui.windowSize
  h.ui.windowSize=function()
    heure=heure+(a.settings.frameGuardMs+1)/1000
    return draw()
  end
  frame(h,true)
  local fini=false
  U.schedulerAdd(a.scheduler,'temoin',function(ctx) ctx.tick(); return 1 end,function() fini=true end)
  local gardes=a.perf.guardSkips
  for i=1,240 do frame(h,true) end
  local fenetre,sautees=fini,a.perf.guardSkips-gardes
  frame(h);frame(h)
  assert(a.perf.errors==0)
  return fenetre,fmt('dessin simulé=%g ms, tranches sautées=%d sur 240, terminé avant/après fermeture=%s/%s',
    a.settings.frameGuardMs+1,sautees,tostring(fenetre),tostring(fini))
end
tests['PF02 le renouvellement des références conserve le délai de relecture'] = function()
  local h,a=ready()
  local m,p = reference(h,a,'essai','Ref.ini')
  local lire=h.io.load
  local n=0
  h.io.load=function(path) if path==p then n=n+1 end return lire(path) end
  a.now=a.now+K.memoryRecheck+1
  for i=1,5 do a.refreshMemory() end
  return n<=1,fmt('cinq rafraîchissements au même instant après expiration, lectures=%d, délai demandé=%s s',n,K.memoryRecheck)
end
tests['PF03 reprise du calcul manuel différé après fermeture des fenêtres'] = function()
  local h,a=boot({skin=true})
  frame(h)
  assert(a.discoveryState=='running')
  a.handleIntents({qualiStart=true})
  assert(a.pendingComputes.quali)
  wait(h,function() return a.discoveryState=='done' and a.report end)
  for i=1,120 do frame(h) end
  local attente=a.pendingComputes.quali
  local etat=a.quali and a.quali.state
  frame(h,true)
  return not attente and etat~=nil,fmt('120 images après découverte, en attente=%s, calcul avant/après retour de la fenêtre=%s/%s',
    tostring(attente),tostring(etat),tostring(a.quali and a.quali.state))
end
tests['PF04 coût des lectures de mémoire au retour de la tâche de découverte'] = function()
  local h,a=ready()
  local text=a.currentSetupText()
  for _,g in ipairs(Config.memoryGroups) do
    for _,meteo in ipairs({'sec','pluie'}) do
      local nom=g.key..meteo..'.ini'
      h.written[dossier(h)..'/'..nom]=text
      Store.put(a.store,a.storeKey('mem',a.discovery,g.key,meteo),{hash=U.hashString(text),file=nom})
    end
  end
  a.memoryFiles={}
  local now, appels=0,0
  local load=h.io.load
  h.io.load=function(p)
    if h.written[p] then now=now+0.001;appels=appels+1 end
    return load(p)
  end
  a.clock=function() now=now+0.000002;return now end
  a.handleIntents({rediscover=true})
  wait(h,function() return a.discoveryState=='done' end)
  local duree=a.scheduler.stats.lastSliceMs
  -- 2.0.7 (correctif P03) : la relecture est étalée sur les images suivantes, hors tranche ; on attend qu'elle finisse et on
  -- relève le plus grand nombre de lectures faites dans une même image
  local avant,pire=appels,0
  wait(h,function() pire=math.max(pire,appels-avant);avant=appels;return not a.memoryDue end)
  assert(appels==6)
  return duree<=K.sliceAlertMs and pire<=K.memoryReadsInSlice,
    fmt('six lectures simulées à 1 ms, dernière tranche=%.2f ms, cible=%.2f ms, alerte=%.2f ms, au plus %d lectures par image',
    duree,a.settings.sliceBudgetMs,K.sliceAlertMs,pire)
end
tests['PF05 coût de la purge de l’historique à la limite du stockage'] = function()
  local s={entries={}}
  for i=1,1400 do
    Store.put(s,'rlaps:voiture'..i..':piste:-',{laps=20},i)
    if i%50==0 and #Store.serialize(s.entries)>K.storeMaxBytes then break end
  end
  Store.purge(s)
  s.purged=nil
  local avant=#Store.serialize(s.entries)
  for i=1,2 do
    Store.put(s,'cal:voiture'..i..':circuit:version:0',{mu=1,power=1,drag=1,lift=1,brake=1,model=4,laps=2,data=123456,
      id_mu=true,id_power=true,id_drag=true,id_lift=true,id_brake=true,airTemp=20,roadTemp=30},2000)
  end
  collectgarbage('collect')
  local t=PY.clock()
  local apres=Store.purge(s)
  local ms=1000*(PY.clock()-t)
  return nil,fmt('avant=%d octets, après=%d, entrées écartées=%d, durée d’une purge sur historique synthétique=%.3f ms',
    avant,#apres,#(s.purged or {}),ms)
end
tests['PF06 garde lorsque les FPS passent durablement de 60 à 30'] = function()
  local h,a=ready()
  a.perf.fpsAvg=60
  h.sim.fps=30
  local serie={}
  local original=U.schedulerStep
  U.schedulerStep=function(s,clock,budget,quota)
    serie[#serie+1]=budget*1000
    return original(s,clock,budget,quota)
  end
  local horloge=0
  a.clock=function() horloge=horloge+0.000002;return horloge end
  U.schedulerAdd(a.scheduler,'temoin_fps',function(ctx) for i=1,3000 do horloge=horloge+.003;ctx.tick() end end)
  for i=1,1200 do frame(h,false,1/30) end
  U.schedulerStep=original
  local retour
  for i,v in ipairs(serie) do if v>1.5 then retour=i;break end end
  return nil,fmt('budget de départ %.2f ms, retour au budget complet après %s images, dernière tranche demandée %.2f ms à 30 i/s',
    serie[1],tostring(retour),serie[#serie])
end
return tests
