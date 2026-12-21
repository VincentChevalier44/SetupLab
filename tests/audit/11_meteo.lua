local Model=require('src/car_model')
local Sim=require('src/laptime_sim')
local Recorder=require('src/recorder')
local function profile(a)
  local d=a.discovery
  local setup=a.physicalSetup(d,nil,nil)
  setup.fuel=30
  local c={airTemp=d.conditions.airTemp,roadGrip=d.conditions.roadGrip,surfaceGrip=d.conditions.surfaceGrip,
    factors={mu=0.97,power=0.99,drag=1.01,lift=1,brake=1}}
  local eff=assert(Model.configure(d.carBase,setup,c))
  local r,buf=Sim.run(d.trackModel,eff,nil)
  local p={p={},v={},time=r.time}
  for i=1,d.trackModel.n do p.p[i],p.v[i]=d.trackModel.p[i],buf.v[i] end
  p.p[#p.p+1],p.v[#p.v+1]=1,buf.v[1]
  return p
end
local function meteo(h,w)
  h.sim.rainWetness,h.sim.rainWater,h.sim.rainIntensity=w*0.9,w*0.5,w*0.2
  for i=0,3 do h.car.wheels[i].waterThickness=w*0.001 end
end
local function tour(versPluie,fixe)
  local h,a=ready()
  local p=profile(a)
  local t0=a.recorder.finished
  h.car.isInPit,h.car.isInPitlane=false,false
  local eaux=0
  local compteur=0
  local change,commence
  for i=1,30000 do
    local second=a.recorder.finished>=t0+1
    if second then
      commence=commence or i
      if (i-commence)/60>=p.time-27 then change=true end
    end
    local w=((change or false)==versPluie) and 1 or 0
    if fixe then w=versPluie and 1 or 0 end
    if second then compteur=compteur+1;eaux=eaux+w end
    meteo(h,w)
    Fake.drive(h,p,1/60)
    frame(h,false)
    if a.recorder.finished>=t0+2 then break end
  end
  local l=a.recorder.laps.last
  return h,a,l,eaux/compteur
end
local function control(pluie,fixe)
  local h,a,l,p=tour(pluie,fixe)
  assert(l and l.time and p>=0 and p<=1)
  local meilleur=Recorder.best(a.recorder,l.signature,l.bucket)==l
  local cal=a.calibration and a.calibration.bucket or 'aucune'
  local affiche=fmt('eau présente pendant %.1f %% du tour, moyenne échantillonnée %.3f mm, catégorie finale=%s, valide=%s, ce tour précis est le meilleur=%s, calibration=%s',
    p*100,l.waterMm,l.bucket,tostring(l.valid),tostring(meilleur),cal)
  if fixe then
    return Recorder.best(a.recorder,l.signature,l.bucket)~=nil and cal==l.bucket and l.bucket==(pluie and 'pluie' or 'sec') and l.valid,affiche
  end
  -- Critère proposé pour éviter que les tours de transition servent à identifier la physique.
  -- 2.0.7 (correctif R05) : le premier tour du scénario, entier dans l'autre état de piste, est un tour valide qui peut
  -- lancer sa propre calibration ; seul le tour de transition ne doit rien calibrer dans sa catégorie finale.
  return not meilleur and (cal=='aucune' or cal~=l.bucket),affiche
end
tests['MT01 séchage au dernier quart du tour']=function() return control(false,false) end
tests['MT02 pluie au dernier quart du tour']=function() return control(true,false) end
tests['MT03 sécheresse continue']=function() return control(false,true) end
tests['MT04 pluie continue']=function() return control(true,true) end
tests['MT05 ABS du tour mesuré lors d’une nouvelle calibration']=function()
  local h,a,l=tour(false,true)
  wait(h,function() return a.calibration and a.calibration.state~='running' end)
  local base=a.absActiveOf(a.discovery)
  local calibration=require('src/calibration')
  local originale=calibration.newRun
  local capture,actif=false,nil
  calibration.newRun=function(info)
    capture=true
    actif=info.conditions.absActive==true
    return originale(info)
  end
  h.car.absMode=0
  local suivant=a.absActiveOf(a.discovery)
  a.handleIntents({calibrate=true})
  wait(h,function() return capture end)
  assert(base==true and suivant==false)
  return actif==base,fmt('ABS du tour=%s, au recalcul=%s, appliqué au tour historique=%s',tostring(base),tostring(suivant),tostring(actif))
end
return tests
