local Space = require('src/setup_space')
local Ui = require('src/ui')
local function calc(h,a,kind)
  if kind=='race' then Fake.raceReady(h,a,10) end
  a.handleIntents({[kind..'Start']=true})
  wait(h,function() return a[kind] and a[kind].state~='running' end,false,110000)
  return assert(a[kind].result,a[kind].error)
end
local function bilan(circuit,mode)
  local h,a=ready({id='urd_px1_aura',circuit=circuit,kers=true})
  local r=calc(h,a,mode)
  local m=assert(r.ers.proposed)
  local ecart=m.socStart-m.deployed+m.recovered-m.socEnd
  local plausible=math.abs(ecart)<0.001 and m.socMin>=-0.001 and m.socEnd<=m.capacity+0.001 and m.deployed<=m.maxPerLap+0.001
  return plausible,fmt('départ %.3f, déployé %.3f, récupéré %.3f, fin %.3f kJ. Écart %.3f kJ, capacité %.3f kJ, repli=%s',
    m.socStart,m.deployed,m.recovered,m.socEnd,ecart,m.capacity,tostring(m.fallbackDefault))
end
tests['PH01 bilan électrique en course sur Monza']=function()
  return bilan('monza','race')
end
tests['PH02 bilan électrique en course sur la Nordschleife']=function()
  return bilan('ks_nordschleife-nordschleife','race')
end
tests['PH03 bilan électrique en qualification sur Monza']=function()
  return bilan('monza','quali')
end
tests['PH04 comparaison du même setup avec et sans DRS']=function()
  local h,a=boot({id='whk_dtm_2026',circuit='spa'})
  h.car.drsPresent=true
  wait(h,function() return a.discoveryState=='done' and a.report end)
  a.settings.compoundChoice=a.discovery.compoundIndex
  local r=calc(h,a,'quali')
  local d=assert(r.drs)
  local g=r.timeCurrent-r.timeProposed
  return d.openTime>0 and d.openTime<=r.timeProposed and math.abs(g-d.gainNoDrs-d.share)<0.00001
     and (d.gainNoDrs>=0 or d.warning~=nil),
    fmt('temps ouvert=%.3f s, gain avec DRS=%.3f s, sans DRS=%.3f s, différence=%.3f s',d.openTime,g,d.gainNoDrs,d.share)
end
tests['PH05 pressions symétriques et asymétriques à moyenne identique']=function()
  local function relever(delta)
    local h,a=boot()
    spinner(h,'PRESSURE_LF').value=31-delta
    spinner(h,'PRESSURE_RF').value=31+delta
    wait(h,function() return a.discoveryState=='done' and a.report end)
    a.settings.compoundChoice=a.discovery.compoundIndex
    local v=a.discovery.space.byKey.pressureF
    local sorties,erreurs=Space.values(a.discovery.space,{pressureF=-1})
    assert(#erreurs==0)
    return Space.physical(v,0), calc(h,a,'quali').timeCurrent,sorties
  end
  local m1,t1=relever(0)
  local m2,t2,out=relever(2)
  return nil,fmt('31/31 et 29/33 psi deviennent %.1f et %.1f psi dans le modèle, temps %.6f et %.6f s. Fichier à −1 cran pour le second cas %s/%s',
    m1,m2,t1,t2,out.PRESSURE_LF,out.PRESSURE_RF)
end
tests['PH06 visibilité de la mise en garde de hauteur minimale']=function()
  local h,a=ready({id='whk_dtm_2026',circuit='ks_nordschleife-nordschleife'})
  local r=calc(h,a,'race')
  local notes=Ui.resultNotes('race','sec',r)
  local trouve=false
  for _,n in ipairs(notes) do if n.text==r.minHeightWarning then trouve=true end end
  return not r.minHeightWarning or trouve,fmt('calcul avec alerte=%s, présente dans les messages communs aux deux interfaces=%s',
    tostring(r.minHeightWarning~=nil),tostring(trouve))
end
tests['PH07 conservation de chaque tour ERS et origine du décalage']=function()
  local Ers=require('src/ers')
  local originale=Ers.replay
  local rec,err={},0
  Ers.replay=function(n,start,mask,p,dt,recup,opts,out)
    local bilan=originale(n,start,mask,p,dt,recup,opts,out)
    rec[#rec+1]={bilan=bilan,debut=opts.soc0}
    err=math.max(err,math.abs(opts.soc0-bilan.deployed+bilan.recovered-bilan.socEnd))
    return bilan
  end
  local h,a=ready({id='urd_px1_aura',circuit='monza',kers=true})
  local r=calc(h,a,'race').ers.proposed
  local associe
  for _,v in ipairs(rec) do
    local b=v.bilan
    if r.socEnd==b.socEnd and r.deployed==b.deployed and r.recovered==b.recovered then associe=v end
  end
  assert(associe,'bilan introuvable')
  return err<1e-6,fmt('%d bilans ERS internes, écart maximal %.9f kJ. Dernier tour associé, début réel %.3f kJ, affiché %.3f kJ, dérive %.3f kJ, seuil %.1f kJ',
    #rec,err,associe.debut,r.socStart,r.socEnd-associe.debut,K.ersSteadyTolerance)
end
return tests
