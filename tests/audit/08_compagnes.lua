local C=require('src/companion')
tests['LI01 aucune annonce prête avant le retour aux stands'] = function()
  local h,a=ready()
  a.handleIntents({start={kind='quali',mode='mine'}})
  local r=assert(a.refine)
  h.car.isInPit,h.car.isInPitlane,h.car.speedMs=false,false,35
  wait(h,function() return r.version>=1 and r.phase=='tours' end)
  local e=r.history[#r.history]
  local s=a.companionState()
  assert(e.ready==false)
  h.car.isInPit,h.car.isInPitlane,h.car.speedMs=true,true,0
  wait(h, function() return e.ready end)
  local suivant=a.companionState()
  return s.tune~='ready' and s.readyN<suivant.readyN,
    fmt('sur la piste version provisoire, tune=%s et readyN=%s, au stand version prête, tune=%s et readyN=%s',s.tune,s.readyN,suivant.tune,suivant.readyN)
end
tests['LI02 deux séances avec le même verdict de tour neutralisé'] = function()
  local c=C.new()
  c.installed=true
  c.hello={heartbeat=1,bridgeVersion=2}
  c.data={enabled=true,ready=true}
  local message='v=1;session=E;lastLapId=1;lastLapClean=0;reason=neutral;drsAllowed=0'
  local h={ac={load=function() return message end}}
  C.step(c,h,0)
  assert(C.lapVerdict(c,1)==false)
  C.newSession(c)
  message='v=1;session=Q;lastLapId=-1;lastLapClean=1;drsAllowed=1'
  c.hello.heartbeat=2
  C.step(c,h,1)
  assert(c.session.lastLapId==-1)
  message='v=1;session=Q;lastLapId=1;lastLapClean=0;reason=neutral;drsAllowed=1'
  c.hello.heartbeat=3
  C.step(c,h,2)
  local lu=C.lapVerdict(c,1)
  return lu==false,fmt('nouvelle séance confirmée par une clé intermédiaire sans tour, lastLapClean=%s, verdict renvoyé=%s',
    tostring(c.session.lastLapClean),tostring(lu))
end
tests['LI03 état neutre au déchargement du script'] = function()
  local h,a=ready()
  local dernier
  h.ac.store=function(k,v) if k==C.STATE_KEY then dernier=v end end
  assert(C.publish(a.companion,h,C.stateText({kind='race',fpl=2.85,sess=0})))
  rawget(_G,'SETUPLAB').release()
  local lu=dernier:match(';kind=([^;]*)')
  return lu=='none','dernier état partagé après déchargement='..tostring(lu)
end
tests['LI04 conservation de la séance dans le cas long du test CP08'] = function()
  local text=C.stateText({kind='quali',ver=string.rep('9',30),compound=string.rep('X',30),pitc=string.rep('Y',30),
      fuel=999.9,fpl=99.99,stint=999,hotF=99.9,hotR=99.9,readyN=99999,stamp=9999999,stops=99,tlap=999,tdl=-99.99,
      tv='better',tch='alignment',tid=99999,tune='running',sess=99})
  return text:match(';sess=99$')~=nil,fmt('%d octets, fin du message=%s',#text,text:sub(-21))
end
tests['LI05 publication sur un point d’entrée CSP appelable sans type function'] = function()
  local ecrit=false
  local h={ac={store=setmetatable({},{__call=function() ecrit=true end})}}
  C.publish(C.new(),h,C.stateText({kind='quali',sess=0}))
  return ecrit,fmt('appel au simulacre de fonction C appelable=%s',tostring(ecrit))
end
tests['LI06 nom de gomme UTF-8 à la limite du champ de huit octets'] = function()
  local text=C.stateText({kind='race',compound='Intermé2',pitc='1234567é',sess=0})
  local name=text:match(';pitc=([^;]+)')
  return name:byte(-1)<192,fmt('longueur=%d, dernier octet=0x%X, premier octet d’un caractère multioctet=%s',
    #name,name:byte(-1),tostring(name:byte(-1)>=192))
end
return tests
