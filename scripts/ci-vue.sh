#!/usr/bin/env bash
#
# Le texte de `structure.yml`, jobs appelés remis à leur place.
#
# La forge refuse de lancer un fichier de workflow de plus de 500 KB : un groupe
# de jobs vit donc dans un fichier appelé (`on: workflow_call`), et
# `structure.yml` n'en garde qu'un job appelant. Les contrôles qui lisent le
# TEXTE du workflow — `check-canaris.sh`, `check-portes.sh` — ne verraient plus
# ces jobs et rendraient vert sur un périmètre amputé. Ils lisent cette vue.
#
# 🔑 **Du texte, pas un YAML relu puis réécrit.** Chaque job appelant est
# remplacé par les lignes du fichier appelé, telles quelles ; le `needs:` et le
# `if:` de l'appelant sont réinsérés sous la clé de chacun de ses jobs, là où
# ils se trouvaient avant le découpage. Un commentaire du job appelant décrit
# l'appel : il ne passe pas dans la vue.
#
# Ce que la vue refuse, plutôt que de rendre un texte faux : un fichier appelé
# absent, sans `workflow_call`, sans job, ou qui appelle à son tour ; un job
# appelé qui porte déjà `needs:` ou `if:` ; un job appelant qui porte une autre
# clé que `needs`, `if` et `uses`.
#
# Usage : scripts/ci-vue.sh [chemin du workflow]   (défaut : structure.yml)
# Sortie : 0 et la vue sur la sortie standard ; 1 et la raison sur la sortie
#          d'erreur, sans une ligne de vue.

set -uo pipefail

WORKFLOW="${1:-.github/workflows/structure.yml}"
cd "$(dirname "$0")/.." || exit 1

[ -f "$WORKFLOW" ] || { echo "✗ workflow introuvable : $WORKFLOW" >&2; exit 1; }

exec python3 - "$WORKFLOW" <<'PY'
import os
import re
import sys

CLE_JOB = re.compile(r'^  ([A-Za-z0-9_][A-Za-z0-9_-]*):\s*$')
APPEL = re.compile(r'^    uses:\s*\./(\.github/workflows/[A-Za-z0-9_.-]+\.ya?ml)\s*(#.*)?$')
CLE = re.compile(r'^    ([A-Za-z0-9_-]+):')


def refuser(raison):
    print(f'✗ {raison}', file=sys.stderr)
    sys.exit(1)


def lire(chemin):
    return open(chemin, encoding='utf-8').read().split('\n')


def jobs_appeles(chemin, appelant, portes):
    """Les lignes des jobs de `chemin`, chacune avec les lignes `portes` sous sa clé."""
    if not os.path.isfile(chemin):
        refuser(f'`{appelant}` appelle {chemin}, qui n\'existe pas')
    lignes = lire(chemin)
    if 'jobs:' not in lignes:
        refuser(f'{chemin} ne porte pas de clé `jobs:`')
    debut = lignes.index('jobs:')
    if not any(re.match(r'^\s+workflow_call:', l) for l in lignes[:debut]):
        refuser(f'{chemin} ne se déclare pas `on: workflow_call`')
    corps = lignes[debut + 1:]
    while corps and not corps[0].strip():
        corps.pop(0)
    while corps and not corps[-1].strip():
        corps.pop()
    sortie, cour, nombre = [], None, 0
    for l in corps:
        m = CLE_JOB.match(l)
        if m:
            cour, nombre = m.group(1), nombre + 1
            sortie.append(l)
            sortie.extend(portes)
            continue
        if APPEL.match(l):
            refuser(f'{chemin} : le job `{cour}` appelle à son tour un workflow, la vue ne descend que d\'un niveau')
        c = CLE.match(l)
        if c and c.group(1) in ('needs', 'if'):
            refuser(f'{chemin} : le job `{cour}` porte déjà `{c.group(1)}:`, que `{appelant}` lui donne aussi')
        sortie.append(l)
    if not nombre:
        refuser(f'{chemin} ne porte aucun job')
    return sortie


lignes = lire(sys.argv[1])
if 'jobs:' not in lignes:
    refuser(f'{sys.argv[1]} ne porte pas de clé `jobs:`')
debut = lignes.index('jobs:')
vue = lignes[:debut + 1]
k = debut + 1
while k < len(lignes):
    m = CLE_JOB.match(lignes[k])
    if not m:
        vue.append(lignes[k])
        k += 1
        continue
    fin = k + 1
    while fin < len(lignes) and lignes[fin].startswith('    '):
        fin += 1
    tete = lignes[k + 1:fin]
    appels = [a.group(1) for a in map(APPEL.match, tete) if a]
    if not appels:
        vue.extend(lignes[k:fin])
        k = fin
        continue
    job = m.group(1)
    if len(appels) > 1:
        refuser(f'`{job}` porte deux `uses:`')
    portes = []
    for l in tete:
        if APPEL.match(l) or l.lstrip().startswith('#'):
            continue
        c = CLE.match(l)
        if c and c.group(1) not in ('needs', 'if'):
            refuser(f'`{job}` porte `{c.group(1)}:` — la vue ne sait reporter que `needs:` et `if:`')
        portes.append(l)
    vue.extend(jobs_appeles(appels[0], job, portes))
    k = fin

sys.stdout.write('\n'.join(vue))
PY
