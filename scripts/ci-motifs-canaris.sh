#!/usr/bin/env bash
#
# Chaque motif que plante un canari existe-t-il encore dans le fichier qu'il
# vise — et une seule fois ?
#
# 🔑 **Un canari porte DEUX littéraux** : le motif qu'il plante et la ligne rouge
# qu'il exige. Les deux vieillissent quand le code avance, et un motif disparu
# fait rendre au canari un rouge qui ne prouve rien. `check-canaris.sh` le
# découvre en les REJOUANT — de quinze à cinquante minutes, et il s'arrête au
# premier défaut d'une étape. Ici, rien n'est lancé : on lit les motifs et on les
# cherche dans leur fichier, tous, d'un coup.
#
# 🔑 **Deux verdicts, pas un.** Zéro occurrence : le motif est mort, le canari ne
# plante plus rien. Plus d'une : la plantation est ambiguë, et les formes qui
# exigent l'unicité la refusent — c'est le cas de `canari()` elle-même.
#
# ⚠️ **Ce que cet outil NE mesure pas, et il le dit à chaque passage** : les
# motifs qui portent un saut de ligne. Dans le workflow ils arrivent avec
# l'indentation du YAML, qui n'est pas celle du code visé, et les chercher à
# l'identique rendrait 91 motifs « morts » qui vivent — mesuré le 04/12/2026 sur
# 118 motifs multilignes. Ils sont comptés, nommés avec `--multilignes`, et
# jamais jugés. Rejouer leur canari reste le seul moyen de les éprouver.
#
# C'est **bash** qui découpe les arguments de chaque appel, pas une imitation :
# `shlex` ne déséchappe pas `\$` dans des guillemets doubles, là où le shell rend
# un `$` littéral — 274 faux morts sur la même passe. La fonction `canari` est
# remplacée par un `printf` qui rend ses arguments ; rien n'est planté, rien
# n'est lancé, et une ligne qui porte une substitution de commande est refusée au
# lieu d'être évaluée.
#
# Usage : scripts/ci-motifs-canaris.sh [<workflow>] [--multilignes] [--tout]
#   <workflow>      défaut : la vue assemblée de `.github/workflows/structure.yml`
#   --multilignes   liste les motifs non mesurés, avec leur étape
#   --tout          liste aussi les motifs sains
# Sortie : 0 si aucun motif d'une ligne n'est mort ni en double · 1 si l'un l'est
#          · 2 si rien n'a pu être mesuré.
#
# Banc : scripts/tests/test_ci_motifs_canaris.sh

set -uo pipefail

# ⚠️ Pas de `cd` inconditionnel vers la racine du dépôt : les chemins des
# canaris sont relatifs au répertoire courant, et forcer celui du dépôt rendait
# l'outil intestable — son banc monte ses fichiers ailleurs. On ne se déplace que
# pour assembler la vue, c'est-à-dire quand aucun workflow n'est donné.
RACINE_OUTIL="$(cd "$(dirname "$0")/.." && pwd)"

WORKFLOW=""
MULTI=0
TOUT=0
while [ $# -gt 0 ]; do
  case "$1" in
    --multilignes) MULTI=1; shift ;;
    --tout)        TOUT=1; shift ;;
    -h|--help)     sed -n '2,37p' "$0" | sed 's/^# \{0,1\}//'; exit 0 ;;
    -*)            echo "✗ option inconnue : $1" >&2; exit 2 ;;
    *)             WORKFLOW="$1"; shift ;;
  esac
done

VUE=$(mktemp)
trap 'rm -f "$VUE"' EXIT
if [ -n "$WORKFLOW" ]; then
  [ -f "$WORKFLOW" ] || { echo "✗ workflow introuvable : $WORKFLOW" >&2; exit 2; }
  cp "$WORKFLOW" "$VUE"
else
  # La vue, et non `structure.yml` seul : les groupes sortis dans un fichier
  # appelé y reviennent, et leurs canaris avec. C'est le seul cas où le
  # répertoire du dépôt est nécessaire — les chemins des canaris y sont relatifs.
  cd "$RACINE_OUTIL" || exit 2
  bash scripts/ci-vue.sh > "$VUE" || { echo "✗ la vue assemblée a été refusée" >&2; exit 2; }
fi
[ -s "$VUE" ] || { echo "✗ vue vide — rien n'a été mesuré" >&2; exit 2; }

MULTI="$MULTI" TOUT="$TOUT" exec python3 - "$VUE" <<'PY'
import collections
import os
import re
import subprocess
import sys

montrer_multi = os.environ['MULTI'] == '1'
montrer_tout = os.environ['TOUT'] == '1'
lignes = open(sys.argv[1], encoding='utf-8').read().split('\n')

ETAPE = re.compile(r'^      - (name|uses|if):')
DEF = re.compile(r'^canari\(\)\s*\{\s*#\s*canari\s+(.*)$')
AFFECT = re.compile(r'^([A-Za-z_][A-Za-z0-9_]*)=(.*)$')
SUBSTITUTION = re.compile(r'\$\(|`')

cache = {}


def lire(chemin):
    if chemin not in cache:
        try:
            cache[chemin] = open(chemin, encoding='utf-8', errors='replace').read()
        except OSError:
            cache[chemin] = None
    return cache[chemin]


def resoudre(brut, etat):
    val = brut
    for _ in range(6):
        neuf = re.sub(r'\$\{?([A-Za-z_][A-Za-z0-9_]*)\}?',
                      lambda m: etat.get(m.group(1), '\0' + m.group(1)), val)
        if neuf == val:
            return val
        val = neuf
    return val


def decouper(ligne, etat):
    """Les arguments tels que bash les passerait, ou None s'il refuse."""
    if SUBSTITUTION.search(ligne):
        return None
    pre = ''.join('%s=%s; ' % (k, "'" + v.replace("'", "'\\''") + "'")
                  for k, v in etat.items())
    script = ('canari() { for a in "$@"; do printf "%s\\0" "$a"; done; }; ' + pre + ligne)
    try:
        r = subprocess.run(['bash', '-c', script], capture_output=True, timeout=10)
    except (subprocess.TimeoutExpired, OSError):
        return None
    if r.returncode != 0:
        return None
    args = r.stdout.decode('utf-8', 'replace').split('\0')[:-1]
    return args or None


idx = [i for i, l in enumerate(lignes) if ETAPE.match(l)] + [len(lignes)]
c = collections.Counter()
morts, doubles, multis = [], [], []

for a, b in zip(idx, idx[1:]):
    bloc = lignes[a:b]
    if not any(l.strip() == '# @plante' for l in bloc):
        continue
    nom = next((l.split('name:', 1)[1].strip() for l in bloc if 'name:' in l), '?')
    c['étapes'] += 1

    # Le script se lit DÉDENTÉ, comme le shell le reçoit.
    corps = [l for l in bloc if l.strip()]
    marge = min((len(l) - len(l.lstrip()) for l in corps[1:]), default=0)
    dedente = [l[marge:] if len(l) >= marge else l.lstrip() for l in bloc]
    toutes = re.sub(r'\\\n\s*', ' ', '\n'.join(dedente)).split('\n')

    sig, etat = None, {}
    for i, ligne in enumerate(toutes):
        s = ligne.strip()
        m = DEF.match(s)
        if m:
            sig = re.findall(r'<([^>]+)>', m.group(1))
            continue
        # Une affectation simple met l'état à jour À CETTE LIGNE : dans une étape
        # où `F` change cinq fois, prendre sa dernière valeur rapporterait tous
        # les appels au dernier fichier.
        m = AFFECT.match(s)
        if m and ';' not in m.group(2) and ' ' not in m.group(2).strip('"\''):
            etat[m.group(1)] = resoudre(m.group(2).strip().strip('"\''), etat)
            continue
        if not s.startswith('canari '):
            continue
        c['appels'] += 1
        if sig is None or 'avant' not in sig:
            c['appel sans signature lisible'] += 1
            continue
        # Un motif peut porter des sauts de ligne : l'appel s'étend alors sans
        # continuation `\`, et bash refuse la première ligne seule.
        args, suite = decouper(s, etat), s
        for k in range(1, 25):
            if args is not None or i + k >= len(toutes):
                break
            suite += '\n' + toutes[i + k]
            args = decouper(suite, etat)
        if args is None:
            c['appel que bash refuse de découper'] += 1
            continue
        if len(args) < len(sig):
            c['appel qui ne suit pas sa signature'] += 1
            continue
        motif = args[sig.index('avant')]
        chemin = args[sig.index('fichier')] if 'fichier' in sig else etat.get('F', '')
        if not motif:
            c['motif vide'] += 1
            continue
        if not chemin:
            c['fichier inconnu à cette ligne'] += 1
            continue
        if '\0' in chemin:
            c['chemin à variable non résolue'] += 1
            continue
        if '\n' in motif:
            c['motif multiligne — NON MESURÉ'] += 1
            multis.append((chemin, motif, nom))
            continue
        contenu = lire(chemin)
        if contenu is None:
            c['fichier illisible'] += 1
            continue
        n = contenu.count(motif)
        c['motifs mesurés'] += 1
        if n == 0:
            morts.append((chemin, motif, nom))
        elif n > 1:
            doubles.append((chemin, motif, nom, n))
        elif montrer_tout:
            print(f'  ✓ {chemin} :: {motif[:70]}')

if not c['motifs mesurés']:
    print("✗ aucun motif d'une ligne n'a pu être mesuré", file=sys.stderr)
    sys.exit(2)

for chemin, motif, nom in morts:
    print(f'  ✗ MORT       {chemin} :: {motif[:66]}')
    print(f'               étape « {nom[:70]} »')
for chemin, motif, nom, n in doubles:
    print(f'  ✗ {n}× PRÉSENT {chemin} :: {motif[:66]}')
    print(f'               étape « {nom[:70]} » — une plantation ambiguë')
if montrer_multi:
    for chemin, motif, nom in multis:
        print(f'  · non mesuré {chemin} :: {motif.splitlines()[0][:60]}…')

print(f"  · {c['étapes']} étape(s), {c['appels']} appel(s) : "
      f"{c['motifs mesurés']} motif(s) mesuré(s), "
      f"{c['motif multiligne — NON MESURÉ']} multiligne(s) non mesuré(s)")
reste = {k: v for k, v in c.items()
         if k not in ('étapes', 'appels', 'motifs mesurés', 'motif multiligne — NON MESURÉ')}
for k, v in sorted(reste.items()):
    print(f'  · {v} {k}')

if morts or doubles:
    print(f'✗ {len(morts)} motif(s) mort(s) et {len(doubles)} ambigu(s) : '
          f'leurs canaris ne prouvent plus ce qu\'ils annoncent.')
    sys.exit(1)
print(f"✓ les {c['motifs mesurés']} motif(s) d'une ligne existent, chacun une seule fois."
      + (f" {c['motif multiligne — NON MESURÉ']} multiligne(s) restent à éprouver par un rejeu."
         if c['motif multiligne — NON MESURÉ'] else ''))
PY
