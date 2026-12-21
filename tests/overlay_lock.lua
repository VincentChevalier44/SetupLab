local resultat={}
local function infos(h,w,hh)
  local stats={textes=0,hors_vue=0,police_min=100,moins_de_10px=0,commandes=0,hauteur_min=1e5,
    conflits_logo=0,debordements_boutons=0,debordements_texte=0,conflits_boutons=0}
  local bt,txt,rects={},{},{}
  stats.conflits_texte,stats.erreurs=0,0
  local sous
  local preuves={}
  local function relever(k,s)
    stats[k]=stats[k]+1
    preuves[k]=preuves[k] or s
  end
  for _,r in ipairs(h.rec) do
    local typ=r[1]
    if typ=='P' then sous=true elseif typ=='p' then sous=nil end
    if typ=='b' then
      local x,y,x2,y2=r[3],r[4],r[5],r[6]
      bt[#bt+1]={x,y,x2,y2,r[2]}
      stats.commandes=stats.commandes+1
      if y2-y<stats.hauteur_min then
        stats.hauteur_min=y2-y
        stats.cible_min=r[2]
      end
      if x < -1 or x2>w+1 or (not sous and (y< -1 or y2>hh+1)) then
        relever('debordements_boutons',fmt('%s (%d,%d)→(%d,%d)',r[2],x,y,x2,y2))
      end
    elseif typ=='s' or typ=='S' then
      local x,y,taille=r[4],r[5],r[3]
      local tw,th=r[typ=='s' and 8 or 11],r[typ=='s' and 9 or 12]
      local x2,y2=x+tw,y+th
      stats.textes=stats.textes+1
      stats.police_min=math.min(stats.police_min,taille)
      if taille<10 then stats.moins_de_10px=stats.moins_de_10px+1 end
      if y>=hh or y2<0 then stats.hors_vue=stats.hors_vue+1 end
      if x< -1 or x2>w+1 or (not sous and (y< -1 or y2>hh+1)) then
        relever('debordements_texte',fmt('%s (%d,%d)→(%d,%d)',r[2],x,y,x2,y2))
      end
      local rx2,ry2=x2,y+math.max(th-taille*0.25,taille*0.9)
      if typ=='S' then rx2=math.min(rx2,r[6]);ry2=math.min(ry2,r[7]) end
      if y<hh then rects[#rects+1]={x,y,rx2,math.min(ry2,hh),r[2]} end
      if r[2]=='SETUP' or r[2]=='LAB' then txt[#txt+1]={x,y,x2,y2,r[2]} end
    end
  end
  local function conflits(a,b)
    return math.min(a[3],b[3])-math.max(a[1],b[1])>1 and math.min(a[4],b[4])-math.max(a[2],b[2])>1
  end
  for i,b in ipairs(bt) do
    if b[5]~='overlay_drag' and b[5]~='brand' then
      for _,t in ipairs(txt) do
        if conflits(t,b) then relever('conflits_logo',t[5]..' / '..b[5]) end
      end
    end
    for j=i+1,#bt do
      if conflits(b,bt[j]) then relever('conflits_boutons',b[5]..' / '..bt[j][5]) end
    end
  end
  for i,t in ipairs(rects) do
    for j=i+1,#rects do
      local t2=rects[j]
      local dx,dy=math.min(t[3],t2[3])-math.max(t[1],t2[1]),math.min(t[4],t2[4])-math.max(t[2],t2[2])
      if dx>2 and dy>2 and t[5]~=t2[5] then relever('conflits_texte',fmt('%s / %s (%.1f × %.1f)',t[5],t2[5],dx,dy)) end
    end
  end
  stats.details=preuves
  return stats
end

-- Test LOCK de la méthode v5.1 (clause « overlays très petits », convenue avec AdvancedIA le 21/12/2026) : la grille de
-- l'audit (140 à 520 × 85 à 220 px, 50 à 150 %, cinq états de l'overlay, deux langues : 2 250 cas) sans collision, sans
-- débordement, sans erreur de dessin, sans texte sous 10 px. Repris de profils/geometrie.txt du dossier d'audit.
local FRENCH = { 'é', 'è', 'ê', 'à', 'ç', 'ù', 'É', 'È', 'À', 'AVANT', 'Avant', 'IDENTIQUE', 'Identique', 'VEILLE', 'Un tour',
  'MEILLEUR', 'Meilleur', 'MOYENNE', 'tour propre', 'verdict sur' }
return function()
  local bilan = { cas = 0, incidents = {}, petits = 0 }
  local LARGEURS = { 140, 160, 185, 210, 270, 319, 350, 420, 520 }
  local HAUTEURS = { 85, 110, 150, 195, 220 }
  local TAILLES = { 0.5, 0.85, 1, 1.25, 1.5 }
  for _, lang in ipairs({ 'fr', 'en' }) do
    local h, a = ready({ skin = true, lang = lang, geometrie = true,
      stored = { ['setuplab:data'] = 'setuplab-store 1|settings#language=s:' .. lang } })
    local function dessiner(w, hh, s, nom)
      a.settings.overlayScale = s
      local erreurs = a.perf.errors
      local message
      local clip = h.ui.dwriteDrawTextClipped
      h.ui.dwriteDrawTextClipped = function(t, z, p, q, ...)
        if p.x > q.x then message = fmt('largeur invalide %d pour %s', q.x - p.x, t) end
        return clip(t, z, p, q, ...)
      end
      for _ = 1, 2 do
        h.ids, h.idScope = {}, ''
        h.geoBegin(w, hh)
        script.SETUPLAB__OVERLAY(1 / 60)
      end
      h.ui.dwriteDrawTextClipped = clip
      local st = infos(h, w, hh)
      -- en anglais : aucun texte français dessiné (accents, mots de l'overlay)
      if lang == 'en' then
        for _, r in ipairs(h.rec) do
          if r[1] == 's' or r[1] == 'S' then
            local s = tostring(r[2])
            for _, frag in ipairs(FRENCH) do
              if s:find(frag, 1, true) then message = message or ('texte français : ' .. s) end
            end
          end
        end
      end
      st.erreurs = a.perf.errors - erreurs
      bilan.cas = bilan.cas + 1
      bilan.textes = (bilan.textes or 0) + st.textes
      bilan.police = math.min(bilan.police or 100, st.police_min)
      if (bilan.textesMin or 1e9) > st.textes then bilan.textesMin, bilan.casMin = st.textes, nil end
      local cle = fmt('%s %s %dx%d %.2f', lang, nom, w, hh, s)
      local champs = { 'conflits_logo', 'conflits_texte', 'debordements_boutons', 'debordements_texte', 'conflits_boutons',
        'erreurs', 'moins_de_10px' }
      for _, k in ipairs(champs) do
        if (st[k] or 0) > 0 or message then
          bilan.incidents[#bilan.incidents + 1] = cle .. ' : ' .. k .. ' ' .. tostring(st.details[k] or message
            or (k == 'erreurs' and tostring(h.cspLog[#h.cspLog])) or st[k])
          break
        end
      end
      if st.commandes == 0 then bilan.incidents[#bilan.incidents + 1] = cle .. ' : aucune commande' end
    end
    local function grille(nom)
      for _, w in ipairs(LARGEURS) do
        for _, hh in ipairs(HAUTEURS) do
          for _, s in ipairs(TAILLES) do dessiner(w, hh, s, nom) end
        end
      end
    end
    a.settings.refineMinLaps, a.settings.refineMinMinutes = 0, 0
    a.handleIntents({ start = { kind = 'quali', mode = 'mine' } })
    local r = assert(a.refine)
    wait(h, function() return r.version >= 1 and r.phase == 'tours' end)
    local e = r.history[#r.history]
    grille('proposition')
    juger(a, e, 'essayer')
    wait(h, function() return not a.loadCheck and a.discoveryState == 'done' and not r.needsDiscovery end)
    grille('essai')
    a.recorder.laps.family[e.family] = { acBest = 93.4, count = 1, sum = 93.4 }
    a.recorder.laps.family[e.originFamily] = { acBest = 93.4, count = 1, sum = 93.4 }
    a.recorder.laps.last = { valid = true, time = 93.4 }
    grille('identique')
    a.recorder.laps.family[e.originFamily].acBest = 94.4
    grille('gain')
    a.settings.overlayMini = true
    grille('mini gain')
    a.settings.overlayMini = false
  end
  return bilan
end
