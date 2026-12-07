#!/usr/bin/env bash
#
# Ce que chaque étape de `structure` coûte en temps, d'après la forge.
#
# 🔑 **La mesure existe déjà, et elle est gratuite.** Rejouer un canari pour
# savoir ce qu'il coûte prend de quinze à cinquante minutes, et la forge a
# chronométré chaque étape de chaque job sans qu'on demande rien. Trois rejeux
# complets avaient été dépensés pour cette information le 29/10/2026 ; c'est de
# là que vient la demande.
#
# ⚠️ **Chaque job d'un run tourne sur SA machine, et elles varient d'un facteur
# 2,6.** Mesuré le 01/12/2026 dans une seule exécution : un job a pris 46
# minutes pendant qu'un autre, à côté, dépassait ses 90. Deux étapes du même run
# ne sont donc comparables qu'avec cette réserve, et un seuil sert à repérer ce
# qui FRÔLE un plafond, jamais à classer finement. Pour décider d'un plafond,
# lire plusieurs runs : c'est le pire relevé qui compte, pas le dernier.
#
# Le seuil par défaut est celui que `check-canaris.sh` applique à CHAQUE canari
# qu'il rejoue (900 s, `CHECK_CANARIS_DELAI`). Une étape au-dessus est verte en
# intégration — elle n'y est bornée que par le `timeout-minutes` de son job —
# mais elle sera **coupée** au rejeu, et son rouge ne dira rien de la qualité du
# canari. C'est exactement le cas qui échappait à tout le monde.
#
# Usage : scripts/ci-cout-etapes.sh [<run>] [--seuil <secondes>] [--toutes]
#   <run>        identifiant d'une exécution ; par défaut la dernière exécution
#                terminée de `structure` sur la branche courante
#   --seuil <s>  en secondes (défaut 900)
#   --toutes     lister toutes les étapes mesurées, pas seulement celles au seuil
# Sortie : 0 si aucune étape n'atteint le seuil · 1 si au moins une l'atteint ·
#          2 si rien n'a pu être mesuré — un outil de mesure ne rend pas vert
#          quand il n'a rien mesuré.
#
# Banc : scripts/tests/test_ci_cout_etapes.sh — il injecte un JSON par
# CI_COUT_SOURCE et n'appelle jamais la forge.

set -uo pipefail

SEUIL=900
TOUTES=0
RUN=""
DEPOT="${GITHUB_REPOSITORY:-}"

while [ $# -gt 0 ]; do
  case "$1" in
    --seuil)  SEUIL="${2:-}"; shift 2 ;;
    --toutes) TOUTES=1; shift ;;
    --depot)  DEPOT="${2:-}"; shift 2 ;;
    -h|--help) sed -n '2,36p' "$0" | sed 's/^# \{0,1\}//'; exit 0 ;;
    -*) echo "✗ option inconnue : $1" >&2; exit 2 ;;
    *)  RUN="$1"; shift ;;
  esac
done

case "$SEUIL" in
  ''|*[!0-9]*) echo "✗ seuil non numérique : « $SEUIL »" >&2; exit 2 ;;
esac

# ── La source : un fichier injecté, ou la forge ─────────────────────────────
# `CI_COUT_SOURCE` existe pour le banc : il porte le JSON des jobs tel que
# l'API le rend, et le banc n'a donc besoin ni de réseau ni de jeton. Sans lui,
# on interroge la forge — et on refuse de conclure si elle ne répond pas.
SOURCE="${CI_COUT_SOURCE:-}"
BAC=""
if [ -z "$SOURCE" ]; then
  command -v gh >/dev/null 2>&1 || { echo "✗ gh absent — rien n'a été mesuré" >&2; exit 2; }
  if [ -z "$DEPOT" ]; then
    ORIG=$(git remote get-url origin 2>/dev/null || true)
    case "$ORIG" in
      *github.com[:/]*) DEPOT=$(printf '%s' "$ORIG" | sed -E 's#^.*github\.com[:/]##; s#\.git$##') ;;
      *) echo "✗ pas de dépôt GitHub dérivable — rien n'a été mesuré" >&2; exit 2 ;;
    esac
  fi
  if [ -z "$RUN" ]; then
    RUN=$(gh run list --repo "$DEPOT" -w structure -L 1 --status completed \
            --json databaseId --jq '.[0].databaseId' 2>/dev/null) || RUN=""
    [ -n "$RUN" ] || { echo "✗ aucune exécution terminée de structure — rien n'a été mesuré" >&2; exit 2; }
  fi
  BAC=$(mktemp -d)
  trap 'rm -rf "$BAC"' EXIT
  SOURCE="$BAC/jobs.json"
  # ⚠️ `--paginate` ET `per_page=100` : l'API rend 30 lignes par défaut et ne le
  # dit pas. Un run de `structure` passe les 30 jobs depuis le découpage par
  # modules — mesuré le 30/11/2026, 59 check-runs lus là où une requête nue en
  # montrait 30.
  gh api --paginate "repos/$DEPOT/actions/runs/$RUN/jobs?per_page=100" > "$SOURCE" 2>/dev/null \
    || { echo "✗ la forge n'a pas répondu pour l'exécution $RUN — rien n'a été mesuré" >&2; exit 2; }
fi
[ -s "$SOURCE" ] || { echo "✗ source vide — rien n'a été mesuré" >&2; exit 2; }

echo "▸ coût des étapes — exécution ${RUN:-<source injectée>}, seuil $SEUIL s"

# ── Le dépouillement ────────────────────────────────────────────────────────
# `--paginate` concatène un objet par page : chaque page porte sa clé `jobs`.
# Un `jq` naïf sur `.jobs[]` ne lirait que la première.
SEUIL="$SEUIL" TOUTES="$TOUTES" python3 - "$SOURCE" <<'PY'
import json
import os
import re
import sys

seuil = int(os.environ['SEUIL'])
toutes = os.environ['TOUTES'] == '1'
brut = open(sys.argv[1], encoding='utf-8').read()

# Plusieurs objets JSON collés : les pages de `--paginate`.
pages, tampon = [], ''
dec = json.JSONDecoder()
i = 0
while i < len(brut):
    if brut[i].isspace():
        i += 1
        continue
    obj, j = dec.raw_decode(brut, i)
    pages.append(obj)
    i = j

jobs = []
for p in pages:
    if isinstance(p, dict):
        jobs.extend(p.get('jobs') or [])
    elif isinstance(p, list):
        jobs.extend(p)

if not jobs:
    print("✗ aucun job dans la source — rien n'a été mesuré", file=sys.stderr)
    sys.exit(2)


def secondes(e):
    a, b = e.get('started_at'), e.get('completed_at')
    if not a or not b:
        return None
    fmt = '%Y-%m-%dT%H:%M:%SZ'
    from datetime import datetime
    try:
        return int((datetime.strptime(b, fmt) - datetime.strptime(a, fmt)).total_seconds())
    except ValueError:
        return None


# Les étapes d'intendance de la forge ne sont pas du travail du dépôt : les
# nommer ferait du bruit en tête de classement sans rien apprendre.
INTENDANCE = re.compile(r'^(Set up job|Complete job|Post |Run actions/checkout|Checkout)')

mesurees, sans_duree, etapes = 0, 0, []
for j in jobs:
    for e in j.get('steps') or []:
        nom = e.get('name') or '(sans nom)'
        if INTENDANCE.match(nom):
            continue
        d = secondes(e)
        if d is None:
            sans_duree += 1
            continue
        mesurees += 1
        etapes.append((d, j.get('name') or '(job sans nom)', nom, e.get('conclusion') or '?'))

if not mesurees:
    print("✗ aucune étape datée dans la source — rien n'a été mesuré", file=sys.stderr)
    sys.exit(2)

etapes.sort(reverse=True)
au_seuil = [e for e in etapes if e[0] >= seuil]
montrees = etapes if toutes else au_seuil

for d, job, nom, concl in montrees:
    marque = '⚠' if d >= seuil else ' '
    coupe = '' if d < seuil else f'   ← coupée au rejeu ({d - seuil} s de trop)'
    print(f'  {marque} {d:5d} s  {job[:28]:28s}  {nom[:72]}{coupe}')

total = sum(e[0] for e in etapes)
print(f'  · {mesurees} étape(s) mesurée(s), {total} s en tout'
      + (f", {sans_duree} sans date (non jouée(s))" if sans_duree else ''))
if au_seuil:
    print(f'✗ {len(au_seuil)} étape(s) au seuil de {seuil} s : un rejeu les couperait.')
    sys.exit(1)
print(f'✓ aucune étape n\'atteint {seuil} s — le pire relevé est {etapes[0][0]} s'
      f' ({etapes[0][2][:60]}).')
PY
