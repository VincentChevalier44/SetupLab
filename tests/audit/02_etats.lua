tests['ET01 sauvegarde au premier instant du replay'] = function()
  local h, a = ready()
  a.nextContextAt = a.now + K.contextPeriod
  h.sim.isReplayActive = true
  frame(h)
  a.handleIntents({saveCopy=true})
  return h.writeCalls==0, fmt('écritures=%d, replay=%s, inerte=%s',h.writeCalls,tostring(h.sim.isReplayActive),tostring(a.inert))
end
tests['ET02 rangement au premier instant du replay'] = function()
  local h,a = ready()
  local texte = a.currentSetupText()
  local w = Exporter.writeNew(h,'SetupLab_Qualif_v1_essai',texte)
  a.written[w.name] = U.hashString(texte)
  a.queueFileOp({op='corbeille',name=w.name,hash=a.written[w.name],expected=texte,why='essai abandonné'})
  a.nextContextAt = a.now + K.contextPeriod
  h.sim.isReplayActive = true
  for i=1,3 do frame(h) end
  return #h.recycled==0, fmt('fichiers recyclés=%d, replay=%s',#h.recycled,tostring(h.sim.isReplayActive))
end
tests['ET03 le preset reste inchangé si la vérification se termine en replay'] = function()
  local h,a = ready()
  reference(h,a,'course','Race.ini')
  bouger(spinner(h,'FUEL'))
  a.handleIntents({memoryLoad='course|sec'})
  assert(a.loadCheck and h.pitCalls==0,a.ui.message)
  h.sim.isReplayActive = true
  a.nextContextAt = 0
  frame(h,true)
  return h.pitCalls==0, fmt('réglages pit écrits=%d, inerte=%s',h.pitCalls,tostring(a.inert))
end
tests['ET04 consommation réinitialisée avec le circuit'] = function()
  local h,a = ready()
  a.fuelSample({valid=true,bucket='sec',fuelStart=44,fuelEnd=40,time=93.4})
  assert(a.fuelSampleMean('sec') == 4)
  local k = a.contextKey
  h.ac.getTrackID = function() return 'piste_B' end
  h.ac.getTrackFullID = h.ac.getTrackID
  a.nextContextAt=0
  frame(h)
  assert(a.contextKey ~= k)
  wait(h,function() return a.discoveryState=='done' end)
  return a.fuelSampleMean('sec') == nil, fmt('nouveau circuit sans tour, consommation mesurée=%s L/tour',
    tostring(a.fuelSampleMean('sec')))
end
tests['ET05 cohérence pluie pendant le changement de circuit'] = function()
  local h,a = ready()
  h.sim.rainWetness = 0.8
  h.ac.getTrackID = function() return 'piste_B' end
  h.ac.getTrackFullID = h.ac.getTrackID
  a.nextContextAt=0
  frame(h)
  return a.wet.state == a.liveConditions.bucket, fmt('piste=%s, conditions enregistreur=%s',
    tostring(a.wet.state),tostring(a.liveConditions.bucket))
end
tests['ET06 même référence après changement manuel depuis le menu AC'] = function()
  local h,a = ready()
  local m = reference(h,a,'essai','Ref.ini')
  local sp = spinner(h,'PRESSURE_LF')
  local initial = sp.value
  bouger(sp)
  a.handleIntents({start={kind='quali',mode='reference'}})
  return sp.value == initial or a.loadCheck~=nil, fmt('cible=%s, valeur actuelle=%s, départ prêt=%s, appels de chargement=%d',
    initial,sp.value,tostring(a.start.quali and a.start.quali.ready),#h.loadCalls)
end
tests['ET07 valeur illisible au clic de départ sans écraser un essai ouvert'] = function()
  local h,a,r,e = v1()
  essayer(h,a,e)
  wait(h, function() return a.discoveryState=='done' end,true)
  h.opts.saveFails = true
  a.handleIntents({start={kind='quali',mode='default'}})
  return a.refines.quali == r, fmt('message=%s, essai encore accessible dans refines=%s, actif=%s',tostring(a.ui.message),
    tostring(a.refines.quali==r), tostring(a.refine==r))
end
tests['ET08 détection du changement de piste malgré une API temporairement illisible'] = function()
  local h,a = ready()
  local f = h.ac.getTrackFullID
  h.ac.getTrackFullID = function() return nil end
  h.sim.isReplayActive = true
  a.nextContextAt=0
  frame(h)
  h.ac.getTrackFullID=f
  a.handleIntents({saveCopy=true})
  return h.writeCalls==0,fmt('replay=%s, contexte inerte=%s, écritures=%d',tostring(h.sim.isReplayActive),tostring(a.inert),h.writeCalls)
end
tests['ET09 chargement refusé dès le départ de course'] = function()
  local h,a = ready()
  reference(h,a,'essai','Ref.ini')
  bouger(spinner(h,'FUEL'))
  a.nextContextAt=a.now+1
  h.sim.raceSessionType,h.sim.isSessionStarted = K.sessionTypeRace,true
  frame(h)
  a.handleIntents({memoryLoad='essai|sec'})
  return #h.loadCalls==0,fmt('session lue=%s, session effective=%s, appels ac.loadSetup=%d (menu éditable simulé)',
    a.context.sessionType,h.sim.raceSessionType,#h.loadCalls)
end
tests['ET10 commande de chargement face au replay immédiat'] = function()
  local h,a = ready()
  reference(h,a,'essai','Ref.ini')
  bouger(spinner(h,'FUEL'))
  h.sim.isReplayActive=true
  a.handleIntents({memoryLoad='essai|sec'})
  return #h.loadCalls==0,fmt('appels de chargement=%d, motif=%s',#h.loadCalls,tostring(a.ui.message))
end
return tests
