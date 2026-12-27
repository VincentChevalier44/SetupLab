local Opt=require('src/optimizer')
local function calc(h,a,kind)
  a.handleIntents({[kind..'Start']=true})
  wait(h,function()return a[kind] and a[kind].state~='running'end,false,30000)
  return assert(a[kind].result,a[kind].error)
end
local function limite()
  local h,a=boot()
  local sp=spinner(h,'FUEL')
  sp.max,sp.value=7,6
  wait(h,function() return a.discoveryState=='done' and a.report end)
  return h,a
end
tests['RB01 estimation de consommation réactualisée au départ de la qualification'] = function()
  local h,a=ready()
  h.car.fuelPerLap=8
  local q=calc(h,a,'quali')
  local litres=q.fuel.liters
  return q.fuel.perLap>=8 and litres>=24,fmt('lecture découverte=%.1f L/tour, CSP actuel=%.1f, retenu=%.3f (%s), réservoir proposé=%.1f L pour %s tours',
    a.discovery.carState.values.fuelPerLap,h.car.fuelPerLap,q.fuel.perLap,q.fuel.source,litres,K.qualiFuelLaps)
end
tests['RB02 course avec réservoir plus petit qu’un seul tour'] = function()
  local h,a=limite()
  h.car.fuelPerLap=8
  Fake.raceReady(h,a,5)
  local q=calc(h,a,'race')
  local i=q.race
  return i.fuelStart>=i.fuelPerLap or i.fuelNote~=nil,
    fmt('capacité 7 L, besoin de %.1f L par tour, départ %.1f L, fin %.1f L, relais %d tour, arrêts %d, chrono %.3f s, alerte=%s',
    i.fuelPerLap,i.fuelStart,q.stintProposed.fuelEnd,i.stintLaps,i.stops,q.timeProposed,tostring(i.fuelNote))
end
tests['RB03 cible de qualification plafonnée par le réservoir'] = function()
  local h,a=limite()
  local q=calc(h,a,'quali')
  return q.fuel.target<=q.fuel.liters or q.fuel.note~=nil,
    fmt('cible=%.3f L, départ=%.1f L, consommation modèle pour 3 tours=%.3f L, avertissement carburant=%s',
      q.fuel.target,q.fuel.liters,q.fuel.perLap*K.qualiFuelLaps,tostring(q.fuel.note))
end
tests['RB04 forte consommation CSP sur circuit long ou multiplicateur élevé'] = function()
  local h,a=ready()
  h.car.fuelPerLap=50
  Fake.raceReady(h,a,2)
  local i=calc(h,a,'race').race
  return i.fuelStart>=i.stintLaps*h.car.fuelPerLap or i.fuelNote~=nil,
    fmt('valeur CSP forcée=50 L/tour, modèle retient %.1f L/tour, %s tours à %.1f L embarqués, source=%s, avertissement=%s',
      i.fuelPerLap,i.stintLaps,i.fuelStart,i.fuelSource,tostring(i.fuelNote))
end
tests['RB05 course normale, réserve et arrondi au cran supérieur'] = function()
  local h,a=ready()
  h.car.fuelPerLap=3.1
  Fake.raceReady(h,a,10)
  local i=calc(h,a,'race').race
  local besoin=(10+K.raceFuelReserveLaps)*3.1*(1+i.margin)+K.raceFuelSafetyLiters
  return i.stintLaps==10 and i.fuelStart==math.ceil(besoin),fmt('besoin=%.3f, départ=%.1f, tours=%s',besoin,i.fuelStart,i.stintLaps)
end
tests['RB06 impossibilité de respecter une durée maximale de relais'] = function()
  local tours,regles=Opt.ruleStintCap(6,{ruleMaxStintMin=1},110)
  return tours == 1 and regles.impossible == true and Opt.strategyBlocker({ race = { rules = regles } }) ~= nil,
    fmt('limite=%.0f s, tour prévu=110 s, diagnostic=%s', regles.maxStintMin*60, tostring(regles.problem))
end
return tests
