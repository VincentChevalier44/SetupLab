local D=require('src/datasource')
local CM=require('src/car_model')
local Sim=require('src/laptime_sim')
local Recorder=require('src/recorder')
local Ui=require('src/ui')
tests['MO01 une mise à jour des courbes moteur invalide la calibration'] = function()
  local h,a=ready()
  local d=a.discovery
  local lut=assert(d.car.luts['power.lut'])
  local function simuler()
    local base=CM.build(d.car,d.carState)
    local eff=assert(CM.configure(base,CM.defaultSetup(base),{airTemp=22}))
    return Sim.run(d.trackModel,eff,nil).time
  end
  local t=simuler()
  local avant=D.fingerprint(d.car)
  local base={}
  for i=1,lut.n do base[i]=lut.y[i];lut.y[i]=lut.y[i]*0.7 end
  local apres,t2=D.fingerprint(d.car),simuler()
  for i=1,lut.n do lut.y[i]=base[i] end
  assert(math.abs(t2-t)>0.1)
  return avant~=apres,fmt('couple ×0,7 dans power.lut seulement, chrono simulé %.3f → %.3f s, même empreinte=%s',t,t2,tostring(avant==apres))
end
tests['MO02 un composé plus rapide seul peut être proposé'] = function()
  local h,a=ready()
  a.settings.compoundChoice=0
  a.handleIntents({start={kind='quali',mode='mine'}})
  local r=assert(a.refine)
  -- État possible quand les variables de recherche sont toutes figées. Le composé et le carburant restent libres.
  for _,var in ipairs(a.discovery.space.vars) do
    for _,m in ipairs(var.members) do if var.key~='fuel' then a.pins.quali[m.name]={value=m.value} end end
  end
  wait(h,function() return a.quali and a.quali.state=='done' and r.phase~='calcul' end)
  local v=assert(a.quali.result)
  local gain=v.timeCurrent-v.timeProposed
  assert(gain>K.refineMinGain and #v.changes==0)
  return r.version>0,fmt('composé %d → %d, carburant %.0f → %.0f L, changement de châssis=%d, gain=%.3f s, version=%d, message=%s',
    a.discovery.compoundIndex,v.compound.index,v.fuel.from,v.fuel.liters,#v.changes,gain,r.version,r.waiting)
end
tests['MO03 gains par réglage exprimés en temps au tour'] = function()
  local Opt=require('src/optimizer')
  local orig=Opt.runQuali
  local problem
  -- La colle copie la fonction dans une table au chargement. Le capteur conserve uniquement son premier argument.
  Opt.runQuali=function(p,...) problem=p; return orig(p,...) end
  local h,a=ready()
  Opt.runQuali=orig
  a.settings.optBudgetEvalsQ=500
  a.handleIntents({qualiStart=true})
  wait(h,function() return a.quali and a.quali.state~='running' end)
  local res=assert(a.quali.result)
  local p=assert(problem)
  local ev
  for i=1,120 do local key,f=debug.getupvalue(orig,i); if key=='evaluateQuali' then ev=f end end
  assert(ev)
  local ctx={tick=function() end}
  p.simOpts.tick=ctx.tick
  local function reeval(skip)
    local x={}
    for i,v in ipairs(p.vars) do x[i]=v.key==skip and 0 or res.deltas[v.key] or 0 end
    p.setup.compound=res.compound.slot
    local j,t=ev(p,x,p.args.track,p.buf,res.factorsUsed,ctx)
    return j-p.gearPen,t.time
  end
  local j0,t0=reeval()
  assert(math.abs(t0-res.timeProposed)<1e-6)
  local pire,observation,n=0,'',0
  for _,c in ipairs(res.changes) do
    local j,t=reeval(c.var.key)
    local ecart=math.abs(c.contribution-(t-t0))
    -- 2.0.7 (correctif C04) : le score hors boîte est gardé à part (c.score) ; c.contribution est le temps au tour seul
    assert(math.abs((c.score or c.contribution)-(j-j0))<1e-6)
    if ecart>0.001 then n=n+1 end
    if ecart>pire then
      pire=ecart
      observation=fmt('%s, affiché=%.6f s, pénalités incluses hors boîte=%.6f s, chrono seul=%.6f s',c.var.key,c.contribution,j-j0,t-t0)
    end
  end
  return pire<=0.001,fmt('%d sur %d écarts >1 ms. %s',n,#res.changes,observation)
end
tests['MO04 distinguer incertitude sur le gain et signe opposé'] = function()
  local Cal=require('src/calibration')
  local ok,tol=Cal.verdict(0.06,-0.06)
  local text, status = Ui.validationText({ state = 'done', predicted = 0.06, measured = -0.06, conforming = ok, tolerance = tol })
  return status == 'pending' and text:find('non établi', 1, true) ~= nil and text:find('plus lent', 1, true) ~= nil, text
end
tests['MO05 aucun temps attribué à un sous-ensemble jamais roulé'] = function()
  local h,a,r,e=v1()
  essayer(h,a,e)
  wait(h,function() return not r.needsDiscovery and a.discoveryState=='done' end,true)
  local origine=e.family
  Recorder.keepFamily(a.recorder.laps,{family=origine,bucket='sec',time=93.4,acValid=true,valid=true})
  a.handleIntents({effect={version=e.version,key='wing2',keep=false}})
  juger(a,e,'valider')
  wait(h,function() return e.status=='validée' or e.selectionError end,true)
  assert(e.status=='validée' and e.family~=origine and e.trialFamily==origine)
  local direct=Ui.realLaps(a,e.family,'sec')
  local visible=Ui.realTime(Ui.versionLaps(a,e),'quali')
  return not visible,fmt('aucun tour de la version partielle=%s, temps attribué par versionLaps=%s s',tostring(direct==nil),tostring(visible))
end
tests['MO06 meilleure séance et cumul du lancement'] = function()
  local rec=Recorder.new()
  local function tour(t) Recorder.keepFamily(rec.laps,{family='A',bucket='sec',time=t,valid=true,acValid=true}) end
  tour(90)
  Recorder.newSession(rec)
  tour(96)
  local f=rec.laps.family.A
  return Ui.realTime(f,'quali') == 96 and f.best == 90 and Ui.realTime(f,'race') == 96,
    fmt('séance 1 à 90 s, séance 2 à 96 s, chrono qualif affiché=%.1f s, meilleur du lancement=%.1f s, moyenne course=%.1f s',
    Ui.realTime(f,'quali'),f.best,Ui.realTime(f,'race'))
end
tests['MO07 figer protège aussi contre une validation partielle de la même proposition'] = function()
  local _,_,_,ref=v1()
  local h,a=ready({skin=true})
  local m=reference(h,a,'essai','Ref.ini',ref.text,{best=91.23,gain=2.1,time=90.12,locked=false})
  local initial=m.signature
  a.handleIntents({start={kind='quali',mode='mine'}})
  local r=assert(a.refine)
  wait(h,function() return r.version>=1 and r.phase=='tours' end,true)
  local e=r.history[#r.history]
  assert(m.signature==e.signature)
  essayer(h,a,e)
  wait(h,function() return not r.needsDiscovery and a.discoveryState=='done' end,true)
  local function clic(tab,id)
    a.ui.tab=tab
    h.click=id
    frame(h,true)
    assert(h.click==nil,'clic absent '..id)
  end
  clic('Tour rapide','modify_quali_'..e.version)
  clic('Tour rapide','effect_quali_'..e.version..'_wing2')
  clic('Mémoire','memlock_essai_sec')
  assert(a.memory['essai|sec'].locked)
  a.ui.tab='Tour rapide'
  h.click='Valider v'..e.version
  frame(h,true)
  m=a.memory['essai|sec']
  return m.signature==initial and m.file=='Ref.ini',fmt('version=%d, bouton Valider traité=%s, référence figée changée=%s, verrou conservé=%s, fichier=%s, meilleur=%s',
    e.version,tostring(h.click==nil),tostring(m.signature~=initial),tostring(m.locked),m.file,tostring(m.best))
end
return tests
