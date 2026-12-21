# Corrections de l'audit du 20-21/12/2026 (2.0.7) : nouveaux textes de l'interface.
EN = {
    'fichier illisible': 'file unreadable',
    'aucun réglage dans le fichier': 'no setting in the file',
    'valeur invalide (%s)': 'invalid value (%s)',
    'réglages absents pour cette voiture : %s': 'settings missing for this car: %s',
    'Référence %s non reprise : %s.': 'Reference %s not taken over: %s.',
    'setup actuel conservé : aucune modification à proposer': 'current setup kept: no change to propose',
    "votre setup actuel est déjà le meilleur trouvé (aucune modification à proposer) : je continue d'analyser vos tours":
        'your current setup is already the best found (no change to propose): I keep analysing your laps',
    '%s, réglages gardés': '%s, kept settings',
    "Mémoire de SetupLab repartie à vide (l'ancienne, illisible par cette version, est remplacée).":
        'SetupLab memory restarted empty (the old one, unreadable by this version, is replaced).',
    'Mémoire de SetupLab : rien à remettre à zéro.': 'SetupLab memory: nothing to reset.',
    "Repartir d'une mémoire vide": 'Start from an empty memory',
    "La mémoire de SetupLab vient d'une version plus récente ou est illisible : elle est gardée telle quelle et rien "
    "n'est enregistré. Ce bouton la remplace par une mémoire vide ; vos fichiers de setup ne sont pas touchés.":
        "SetupLab's memory comes from a newer version or is unreadable: it is kept as is and nothing is saved. This button "
        'replaces it with an empty memory; your setup files are not touched.',
    "lecture impossible : %s (rien n'est enregistré)": 'read failed: %s (nothing is saved)',
    "%s (rien n'est enregistré pour ne pas l'écraser)": '%s (nothing is saved so as not to overwrite it)',
    '%s : réessayez au stand, voiture arrêtée': '%s: try again in the pits, car stopped',
    'état de la séance illisible': 'session state unreadable',
    'replay en cours': 'replay running',
    'io.move : publication du fichier impossible': 'io.move: the file could not be published',
    "conflit : %s a été modifié par un autre programme juste après l'écriture, laissé tel quel":
        'conflict: %s was changed by another program just after writing, left as is',
    'Carburant : %s': 'Fuel: %s',
    'réservoir plein (%s L) sous la cible de %s L : marge réduite pour %s tours':
        'full tank (%s L) below the %s L target: reduced margin for %s laps',
    'réservoir plein (%s L) : %s tours demandent %s L, il manque %s L': 'full tank (%s L): %s laps need %s L, %s L short',
    'relais impossible : réservoir plein %s L pour %s L par tour, il manque %s L pour boucler un tour':
        'stint impossible: full tank %s L for %s L per lap, %s L short of one lap',
    'réserve réduite : %s L au départ, il manque %s L pour la réserve (%s tour et %s L)':
        'reduced reserve: %s L at the start, %s L short of the reserve (%s lap and %s L)',
    'réserve réduite : %s L au départ, il manque %s L pour la réserve (%s tour et %s L) ; %s tour(s) au plus réservoir plein':
        'reduced reserve: %s L at the start, %s L short of the reserve (%s lap and %s L); %s lap(s) at most with a full tank',
    'consommation de %s L par tour hors du domaine du modèle : bornée à %s L, carburant à vérifier':
        'fuel use of %s L per lap outside the model range: capped at %s L, check the fuel',
    '%s ; consommation de %s L par tour hors du domaine du modèle : bornée à %s L, carburant à vérifier':
        '%s; fuel use of %s L per lap outside the model range: capped at %s L, check the fuel',
    '%s bornée': '%s capped',
    'météo changeante pendant le tour (piste qui sèche ou se mouille)':
        'changing weather during the lap (track drying or getting wet)',
    'requis': 'required',
    'Sans ce réglage, le setup proposé ne serait plus valide (hauteur minimale…) : pas un gain au chrono.':
        'Without this setting the proposed setup would no longer be valid (minimum height…): not a lap-time gain.',
    'Effet non établi : %s (%s, tolérance de %s s : elle couvre le gain comme la perte)':
        'Effect not established: %s (%s, tolerance of %s s: it covers both gain and loss)',
    'Conforme au modèle mais de signe opposé : %s (tolérance de %s s) : effet non établi':
        'Matches the model but with the opposite sign: %s (tolerance of %s s): effect not established',
    "%s ; gain réel %s (prévu pour l'essai complet %s, à recalculer pour les réglages gardés)":
        '%s; real gain %s (predicted for the full trial %s, to be recomputed for the kept settings)',
    "Avec l'essai complet (réglages refusés compris) : %s": 'With the full trial (refused settings included): %s',
    "Gain prévu pour l'essai complet : à recalculer pour les seuls réglages gardés":
        'Gain predicted for the full trial: to be recomputed for the kept settings only',
    'Pressions avant gauche et droite différentes (%s / %s psi) : le modèle calcule avec leur moyenne (%s psi), '
    "l'écart est gardé dans le fichier ; surveiller la température de chaque pneu.":
        'Front left and right pressures differ (%s / %s psi): the model uses their mean (%s psi), the difference is kept '
        'in the file; watch the temperature of each tyre.',
    'Pressions arrière gauche et droite différentes (%s / %s psi) : le modèle calcule avec leur moyenne (%s psi), '
    "l'écart est gardé dans le fichier ; surveiller la température de chaque pneu.":
        'Rear left and right pressures differ (%s / %s psi): the model uses their mean (%s psi), the difference is kept '
        'in the file; watch the temperature of each tyre.',
    # temps d'avant (overlay) : 'Avant' seul est l'essieu (« Front »)
    'Avant %s': 'Before %s',
    'v%s non validée : %s.': 'v%s not validated: %s.',
    'setup proposé': 'proposed setup',
    'liste des fichiers du paquet illisible': 'package file list unreadable',
    'archive incomplète (%s absent)': 'incomplete archive (%s missing)',
    'fichier hors de la liste du paquet (%s)': 'file outside the package list (%s)',
    'archive illisible (%s)': 'unreadable archive (%s)',
    'archive incomplète (%s.lua absent)': 'incomplete archive (%s.lua missing)',
}
