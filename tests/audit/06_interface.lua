local Window=require('src/window')
tests['IH01 overlay à la largeur minimale avec un essai chargé'] = function()
  local h,a=ready({skin=true,geometrie=true})
  a.settings.refineMinLaps,a.settings.refineMinMinutes=0,0
  a.handleIntents({start={kind='quali',mode='mine'}})
  local r=assert(a.refine)
  wait(h,function() return r.version>=1 and r.phase=='tours' end)
  local e=r.history[#r.history]
  juger(a,e,'essayer')
  wait(h,function() return not a.loadCheck and a.discoveryState=='done' and not r.needsDiscovery end)
  assert(a.perf.errors==0)
  a.settings.overlayScale=1.5
  local negatif
  local clip=h.ui.dwriteDrawTextClipped
  h.ui.dwriteDrawTextClipped=function(t,z,p,q,...)
    if p.x>q.x then negatif=q.x-p.x end
    return clip(t,z,p,q,...)
  end
  for i=1,3 do
    h.ids,h.idScope={},''
    h.geoBegin(140,100)
    script.SETUPLAB__OVERLAY(1/60)
  end
  return a.perf.errors==0 and not negatif,fmt('140×100 à 150 %%, largeur rect.=%s px, erreurs de dessin simulé=%s en trois images',
    tostring(negatif),a.perf.errors)
end
tests['IH02 changement d’accès à la fenêtre CSP après invalidation'] = function()
  local h=boot({skin=true})
  local s={}
  local avant=assert(Window.find(h,s))
  avant.valid=function() return false end
  local apres={valid=function() return true end}
  h.ac.accessAppWindow=function() return apres end
  for i=1,Window.RETRY_FRAMES*3 do Window.find(h,s) end
  return s.accessor==apres,fmt('après %d images, accès valide=%s',Window.RETRY_FRAMES*3,tostring(s.accessor:valid()))
end
tests['IH03 verrouillage et taille minimale après changement de zoom'] = function()
  local h=boot({skin=true})
  local win=h.appWindow
  local s={}
  Window.find(h,s)
  win.w=150
  local resize=win.resize
  win.resize=function(self,size) return resize(self,{x=math.max(size.x,140),y=math.max(size.y,15)}) end
  local opts={locked=true,mini=false,barH=15}
  Window.frame(h,s,opts)
  Window.rescale(h,s,0.5/0.85,false)
  local nb=win.resizes
  for i=1,120 do Window.frame(h,s,opts) end
  return win.resizes-nb<3,fmt('largeur verrouillée=%d, borne appliquée par le faux hôte=%d, redimensionnements en 120 images=%d',
    s.lockSize.x,win.w,win.resizes-nb)
end
tests['IH04 garde de la pile de polices lors d’une erreur de dessin'] = function()
  local Skin=require('src/skin')
  local h=boot({skin=true})
  local depth=0
  h.ui.pushDWriteFont=function() depth=depth+1 end
  h.ui.popDWriteFont=function() depth=depth-1 end
  local s=Skin.new(h.ui,h.rgbm,h.vec2,function(t) return t end)
  local ok=pcall(s.call,'text',function() error('essai') end)
  return not ok and depth==0,fmt('erreur propagée=%s, profondeur après erreur=%d',tostring(not ok),depth)
end
return tests
