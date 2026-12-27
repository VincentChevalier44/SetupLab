local function stockage(ancien, panne)
  local brut = ancien
  local h = {ac={storage=function()
    return {get=function() if panne then error('lecture indisponible') end return brut end,
      set=function(_, s) brut = s end}
  end}}
  local s = Store.open(h)
  assert(Store.put(s, 'settings', {language='fr'}))
  local fait = Store.flush(s, true)
  return brut == ancien, fmt('état=%s, motif=%s, écrit=%s, valeur finale=%s',
    s.status, tostring(s.reason), tostring(fait), brut)
end
tests['ST01 préservation après erreur de lecture'] = function()
  return stockage('setuplab-store 1|mem:voiture:piste:layout:essai:sec#file=s:v1.ini', true)
end
tests['ST02 préservation du format plus récent'] = function()
  return stockage('setuplab-store ' .. (Store.VERSION + 1) .. '|settings#language=s:en|autre#info=s:futur')
end
-- Adapté le 21/12/2026 (correctif F08) : l'écriture passe par un fichier temporaire publié sans remplacement ; l'autre
-- programme écrit donc sous le nom final, entre la recherche du nom libre et la publication.
tests['ST03 sauvegarde protégée quand un nom est pris entre vérification et écriture'] = function()
  local h = boot()
  local save = h.io.save
  local cible = dossier(h) .. '/Copie.ini'
  h.io.save = function(path, ...)
    if h.written[cible] == nil then h.written[cible] = 'autre sauvegarde' end
    return save(path, ...)
  end
  local w = Exporter.writeNew(h, 'Copie', '[FUEL]\nVALUE=40')
  return h.written[cible] == 'autre sauvegarde' and w.ok and w.name ~= 'Copie.ini',
    fmt('résultat=%s, nom=%s, contenu simulé=%s', tostring(w.ok), tostring(w.name), tostring(h.written[cible]))
end
tests['ST04 relecture différente après écriture'] = function()
  local h = boot()
  local save = h.io.save
  local p
  h.io.save = function(path, ...)
    p = path
    local ok = save(path, ...)
    h.written[path] = 'autre sauvegarde'
    return ok
  end
  local w = Exporter.writeNew(h, 'Copie', '[FUEL]\nVALUE=40')
  return h.written[p] == 'autre sauvegarde', fmt('résultat=%s, Corbeille=%d, contenu simulé=%s',
    tostring(w.ok), #h.recycled, tostring(h.written[p]))
end
tests['ST05 portée de la file de rangement après changement de circuit'] = function()
  local h, a = ready()
  local nom, texte = 'SetupLab_Qualif_v1_essai.ini', a.currentSetupText()
  local path = dossier(h) .. '/' .. nom
  local w = assert(Exporter.writeNew(h, nom:sub(1,-5), texte))
  assert(w.ok and w.path == path)
  a.written[nom] = U.hashString(texte)
  a.queueFileOp({op='corbeille',name=nom,hash=a.written[nom],expected=texte,why='essai abandonné'})
  local ancien = a.contextKey
  h.ac.getTrackID = function() return 'piste_B' end
  h.ac.getTrackFullID = h.ac.getTrackID
  local copie = dossier(h) .. '/' .. nom
  h.written[copie] = texte
  a.nextContextAt = 0
  frame(h)
  assert(a.contextKey ~= ancien)
  frame(h)
  return h.written[copie] == texte, fmt('ancien fichier présent=%s, copie autre circuit présente=%s, Corbeille=%d',
    tostring(h.written[path] ~= nil),tostring(h.written[copie] ~= nil),#h.recycled)
end
tests['ST06 restauration exacte après changement de carburant et de répartition de freinage'] = function()
  local h, a, r, e = v1()
  local m = reference(h, a, 'essai', 'Ancienne.ini')
  local fuel, bias = spinner(h,'FUEL'), spinner(h,'FRONT_BIAS')
  local f,b = bouger(fuel),bouger(bias)
  essayer(h,a,e)
  juger(a,e,'écarter')
  wait(h, function() return not a.loadCheck end,true)
  return fuel.value == f and bias.value == b, fmt('avant essai=%s L et %s, après Recommencer=%s L et %s, copies=%d, précédente=%s',
    f,b,fuel.value,bias.value,#a.backups,tostring(e.before and e.before.file))
end
tests['ST07 sauvegarde exacte du setup courant avant chargement'] = function()
  local h, a = ready()
  local m = reference(h,a,'essai','Ancienne.ini')
  local f = spinner(h,'FUEL')
  local avant = bouger(f)
  a.handleIntents({memoryLoad='essai|sec'})
  assert(#h.loadCalls == 1, a.ui.message)
  return #a.backups == 1 and a.backups[1].values.FUEL == avant, fmt('carburant %s → %s L, copies=%d, motif=%s',
    avant,f.value,#a.backups,tostring(a.loadCheck and a.loadCheck.backup))
end
tests['ST08 préservation de la dernière référence si son fichier a disparu avant validation'] = function()
  local h, a, r, e = v1()
  a.handleIntents({qualiSave=true})
  assert(e.file and h.written[e.path], a.ui.message)
  h.written[e.path] = nil
  juger(a,e,'valider')
  return e.status ~= 'validée' or h.written[e.path] ~= nil, fmt('état=%s, fichier présent=%s, message=%s',tostring(e.status),
    tostring(h.written[e.path] ~= nil),tostring(a.ui.message))
end
tests['ST09 clés de stockage de deux mods différents'] = function()
  local k1, k2 = Store.entryKey('mem',"auto'22",'piste'), Store.entryKey('mem','auto_22','piste')
  return k1 ~= k2, tostring(k1) .. ' / ' .. tostring(k2)
end
return tests
