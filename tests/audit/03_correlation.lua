local function diff(a, b)
  local out = {}
  for k,v in pairs(a) do
    if type(v)=='table' and type(b[k])=='table' then
      local s=diff(v,b[k])
      if s~='' then out[#out+1]=tostring(k)..'.'..s end
    end
    if type(v)=='number' and type(b[k])=='number' and math.abs(v-b[k]) > 1e-8 then
      out[#out+1] = fmt('%s=%g/%g', k, v, b[k])
    end
  end
  table.sort(out)
  return table.concat(out,', ')
end
tests['CO01 une version partielle possède son modèle physique et son gain propres'] = function()
  local h,a,r,e = v1()
  essayer(h,a,e)
  wait(h,function() return not r.needsDiscovery and a.discoveryState=='done' end,true)
  local essai = e.signature
  local initial, full = e.gain, e.deltas
  local item
  for _, g in ipairs(e.groups) do
    for _, it in ipairs(g.items) do
      if it.change and it.key~='fuel' and (not item or math.abs(it.contribution)>math.abs(item.contribution)) then item=it end
    end
  end
  assert(item and a.keptCount(e)>1)
  a.handleIntents({effect={version=e.version,key=item.key,keep=false}})
  juger(a,e,'valider')
  wait(h,function() return e.status=='validée' or e.selectionError end,true)
  assert(e.status=='validée' and e.partial,a.ui.message)
  local kept = {}
  for k,v in pairs(full) do if k~=item.key then kept[k]=v end end
  local attendu=a.physicalSetup(e.disc,kept,e.compound and e.compound.slot)
  local connu=a.knownSetups[e.signature]
  local complet=a.knownSetups[essai]
  local ecart=connu and diff(connu.setup,attendu) or ''
  local shared=complet~=nil and connu==complet
  local memo=a.memory[e.group..'|'..e.bucket]
  local msg=fmt('refus=%s, contribution=%s s, même table=%s, physique connue/attendue=%s, gain original=%s s, en mémoire=%s s',
    item.key,tostring(item.contribution),tostring(shared),ecart,tostring(initial),tostring(memo.gain))
  wait(h,function() return a.loadCheck==nil and not r.needsDiscovery and a.discoveryState=='done' end,true)
  local ecartInitial=complet and diff(complet.setup,a.physicalSetup(e.disc,full,e.compound and e.compound.slot)) or ''
  return not shared and ecart=='' and ecartInitial=='',msg .. ', essai initial après redécouverte='..ecartInitial
end
tests['CO02 reprendre un fichier modifié ne transfère pas ses anciens chronos'] = function()
  local h,a=ready()
  local m,p,cle=reference(h,a,'essai','Ref.ini',nil,{best=91.23,gain=2.1,time=90.12,locked=true})
  local initial=m.signature
  bouger(spinner(h,'PRESSURE_LF'))
  h.written[p]=h.ac.stringifyCurrentSetup(true,false)
  a.memoryFiles={}
  a.refreshMemory()
  assert(a.memory['essai|sec'].modified)
  a.handleIntents({start={kind='quali',mode='reference',adopt=true}})
  assert(a.memory['essai|sec'].locked and Store.get(a.store,cle).best==91.23,'verrou contourné')
  a.handleIntents({start={kind='quali',mode='reference',adopt=true},memoryLock={key='essai|sec',locked=false}})
  m=a.memory['essai|sec']
  assert(m.signature and not m.locked)
  assert(m.signature~=initial)
  local e=assert(Store.get(a.store,cle))
  return e.best==nil and e.gain==nil and e.time==nil, fmt('nouveaux réglages sans tour, meilleur=%s, gain=%s, simulation=%s, figé=%s',
    tostring(e.best),tostring(e.gain),tostring(e.time),tostring(e.locked))
end
tests['CO03 un fichier de référence vide doit être refusé avant le chargement'] = function()
  local h,a=ready()
  local m,p=reference(h,a,'essai','Ref.ini')
  h.written[p]='[CAR]\nMODEL=' .. h.carId .. '\n'
  a.memoryFiles={}
  a.refreshMemory()
  assert(a.memory['essai|sec'].modified)
  a.handleIntents({start={kind='quali',mode='reference',adopt=true}})
  m=a.memory['essai|sec']
  a.handleIntents({memoryLoad='essai|sec'})
  frame(h,true)
  return #h.loadCalls==0 and m.problem~=nil,fmt('aucune section VALUE, reprise=%s, appels=%d, message=%s',
    tostring(m.problem==nil),#h.loadCalls,tostring(a.ui.message))
end
tests['CO04 l’ordre de retour des crans ne scinde pas une même configuration'] = function()
  local h,a=ready()
  local sig, fam=a.discovery.signature,a.discovery.family
  local i,j=1,#h.spinners
  while i<j do h.spinners[i],h.spinners[j]=h.spinners[j],h.spinners[i];i,j=i+1,j-1 end
  a.handleIntents({rediscover=true})
  wait(h,function() return a.discoveryState=='done' end)
  return sig==a.discovery.signature and fam==a.discovery.family,fmt('mêmes valeurs, signatures=%s/%s, familles=%s/%s',
    sig,a.discovery.signature,fam,a.discovery.family)
end
tests['CO05 une estimation de référence absente ne doit pas compter comme le setup en place'] = function()
  local h,a=ready()
  local nom='SetupLab_Qualif_v50.ini'
  h.written[dossier(h)..'/'..nom]=''
  a.qualiScan=nil
  local f=a.qualiInCar()
  local raison=a.raceQualiBase()
  return not f and raison~=nil, fmt('fichier vide pris pour le setup courant=%s, verrou de course=%s',
    tostring(f and f.file),tostring(raison))
end
tests['CO06 qualifier puis charger une autre configuration manuellement réactive le contrôle de départ'] = function()
  local h,a=ready()
  reference(h,a,'qualif','Ancienne.ini')
  bouger(spinner(h,'FUEL'))
  a.handleIntents({memoryLoad='qualif|sec'})
  wait(h,function() return a.loadCheck==nil end,true)
  assert(a.loadTest.ok)
  bouger(spinner(h,'PRESSURE_LF'))
  for i=1,130 do frame(h) end
  local famille=a.inCarFamily()
  local why=a.raceQualiBase()
  return why~=nil, fmt('famille courante=%s, qualif=%s, refus du départ=%s',tostring(famille),a.memory['qualif|sec'].family,tostring(why))
end
return tests
