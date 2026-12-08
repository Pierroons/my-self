#!/usr/bin/env bash
#
# Les portes de comptage de la CI disent-elles encore le total de leur banc ?
#
# Un banc qui gagne des cas laisse derrière lui le littéral qui le garde. La
# porte attend alors un chiffre que le banc ne rend plus, et chaque porte est
# suivie d'un `exit 1` : le job tombe sur la première, sur un banc VERT. C'est
# le défaut qu'aucune mesure de banc ne peut montrer — elle mesure le banc, pas
# ce qui le garde.
#
# 🔑 **L'appariement se fait PAR ÉTAPE**, jamais dans l'ordre d'apparition du
# fichier : les étapes qui lancent `bash` ou `node` décalent l'ordre global d'un
# cran, et un appariement global rend alors des faux rouges.
#
# Usage : scripts/check-portes.sh [chemin du workflow]
# Sortie : 0 si chaque porte dit le total de son banc, 1 sinon.

set -uo pipefail

WORKFLOW="${1:-.github/workflows/structure.yml}"
PHP="${PHP:-php}"
# Le plafond que les bancs attendent : `memory_limit = -1` en CLI laisse une
# récursion manger la machine au lieu de nommer sa ligne.
PLAFOND="${PLAFOND:-256M}"

cd "$(dirname "$0")/.." || exit 1

# Sans chemin, les portes sont celles de `structure.yml` AVEC les jobs de ses fichiers
# appelés, que `ci-vue.sh` remet à leur place : `structure.yml` seul n'en porte qu'une partie.
if [ -n "${1:-}" ]; then
  NOM="$WORKFLOW"
  if [ ! -f "$WORKFLOW" ]; then
    echo "✗ workflow introuvable : $WORKFLOW"
    exit 1
  fi
else
  NOM="$WORKFLOW et ses fichiers appelés"
  [ -f scripts/ci-vue.sh ] || { echo "✗ scripts/ci-vue.sh introuvable : la vue assemblée du workflow ne peut pas être lue"; exit 1; }
  WORKFLOW=$(mktemp) || exit 1
  trap 'rm -f "$WORKFLOW"' EXIT
  bash scripts/ci-vue.sh > "$WORKFLOW" || { echo "✗ la vue assemblée du workflow n'a pas pu être construite"; exit 1; }
fi

echo "▸ portes de comptage de $NOM"

# Un SEUL extracteur : la première ligne porte le compte des étapes écartées,
# les suivantes les paires. Deux appels auraient divergé au premier changement.
#
# Une étape va d'un `- name:` au suivant. On ne retient que celles qui lancent
# UN seul banc — php ou shell — et portent UNE seule porte chiffrée : au-delà,
# l'appariement serait une supposition, et le contrôle l'écarte en le disant.
#
# 🔑 **« Un seul banc » se compte en FICHIERS, pas en occurrences.** Une étape
# qui lance son banc puis le relance planté pour son canari le nomme deux fois ;
# compter les occurrences écarte donc les étapes dont le banc est le mieux
# gardé. L'étape écartée le dit dans le compte de sortie, avec sa raison.
#
# ⚠️ Les bancs de `selfrecover-luks` sont du shell. Ne chercher que `php` rend
# leurs portes invisibles, et une invisible ne se distingue pas d'une absente :
# le contrôle rendrait vert sur un périmètre qu'il ne dit pas.
SORTIE=$(python3 - "$WORKFLOW" <<'PY'
import re
import sys

lignes = open(sys.argv[1]).read().split('\n')
etapes, courante = [], []
for l in lignes:
    if re.match(r'\s*- name:', l):
        etapes.append(courante)
        courante = [l]
    else:
        courante.append(l)
etapes.append(courante)

MOTIF_BANC = r'\$\((php|bash) ([a-z0-9/_.-]+\.(?:php|sh))([^)|]*)'
MOTIF_PORTE = (
    r"""grep -q([A-Za-z]*) ['"]([^'"]*?"""
    r"""(?:[0-9]+/[0-9]+|[0-9]+ passés|[0-9]+ contrôle)"""
    r"""[^'"]*?)['"]"""
)

# Une porte existe dès qu'une étape teste la sortie de son banc ; si le motif
# chiffré ne la reconnaît pas, elle doit quand même se compter.
MOTIF_PORTE_BRUTE = r"""grep -q[A-Za-z]* ['"]"""

apparies, ecartees, illisibles, canaris, informes = [], 0, 0, 0, 0
for et in etapes:
    txt = '\n'.join(et)
    bancs = re.findall(MOTIF_BANC, txt)
    portes = re.findall(MOTIF_PORTE, txt)
    if not portes:
        # 🔑 Une porte dont la FORME n'est pas reconnue se compte aussi. Ce
        # `continue` était muet : l'étape disparaissait des deux totaux, et le
        # périmètre annoncé dépassait celui mesuré — le défaut que ce contrôle
        # nomme dix lignes plus bas. Cas connu : une porte chiffrée dans une
        # forme que le motif ne lit pas.
        if bancs and re.search(MOTIF_PORTE_BRUTE, txt):
            # 🔑 Deux familles, deux gardes. Un canari attend une LIGNE ROUGE,
            # pas un total : `check-canaris.sh` le lance, donc il est gardé
            # ailleurs et le dire ici évite d'annoncer un trou qui n'existe pas.
            # Le reste — total porté par une variable, ligne de sortie nommée —
            # n'est lu par personne, et c'est ce qu'il faut voir.
            # 🔑 Le marqueur, pas le libellé : dix canaris du workflow sont
            # nommés « Garde-fou », et ce `- name:\s*Canari` les rangeait parmi
            # les étapes que personne ne garde. Même critère que
            # `check-canaris.sh`, qui les rejoue — une notion, une source.
            if any(x.strip() == '# @plante' for x in et):
                canaris += 1
            else:
                informes += 1
        continue
    if not bancs:
        # 🔑 Une porte dont le banc n'est pas reconnaissable se COMPTE. Un
        # `continue` muet la faisait disparaître des deux totaux, et le contrôle
        # annonçait un périmètre plus large que le sien — le défaut qu'il combat
        # ailleurs. Cas connus : un banc lancé en tube plutôt qu'en `$(…)`.
        illisibles += len(portes)
        continue
    # `--profil` lance le même banc plusieurs fois, et son total dépend du
    # profil : la porte le gère elle-même, hors périmètre de ce contrôle.
    fichiers = {b[1] for b in bancs}
    if len(fichiers) == 1 and len(portes) == 1 and all('--profil' not in b[2] for b in bancs):
        apparies.append((bancs[0][0], bancs[0][1], portes[0][0],
                         portes[0][1].replace('\\$', '$')))
    else:
        ecartees += 1

print(f'{ecartees}\t{illisibles}\t{canaris}\t{informes}')
for interprete, banc, drapeau, motif in apparies:
    print(interprete + '\t' + banc + '\t' + drapeau + '\t' + motif)
PY
) || { echo "✗ l'extraction des portes a échoué"; exit 1; }

ECARTEES=$(printf '%s\n' "$SORTIE" | head -1 | cut -f1)
ILLISIBLES=$(printf '%s\n' "$SORTIE" | head -1 | cut -f2)
CANARIS=$(printf '%s\n' "$SORTIE" | head -1 | cut -f3)
INFORMES=$(printf '%s\n' "$SORTIE" | head -1 | cut -f4)
PAIRES=$(printf '%s\n' "$SORTIE" | tail -n +2)

NB=$(printf '%s\n' "$PAIRES" | grep -c . || true)
if [ "$NB" = 0 ]; then
  # Zéro paire n'est pas un succès : c'est un extracteur qui ne reconnaît plus
  # la forme des portes, et il rendrait vert sur un fichier entièrement cassé.
  echo "✗ aucune porte appariée — l'extracteur ne reconnaît plus la forme du workflow"
  exit 1
fi

# ⚠️ Le périmètre s'annonce en ENTIER, y compris ce qui n'a pas pu être lu : le
# motif prend tout drapeau de `grep -q` et rejoue chaque porte avec le sien,
# mais pas un total porté par une variable (`$attendu/$attendu`).
echo "▸ $NB porte(s) appariée(s) par étape · $ECARTEES écartée(s) (plusieurs bancs, ou un total par profil) · $ILLISIBLES porte(s) sans banc lisible · $CANARIS canari(s), gardés par check-canaris.sh · $INFORMES à ligne attendue non chiffrée"
echo

ROUGES=0
ABSENTS=0
while IFS=$'\t' read -r interprete banc drapeau motif; do
  [ -n "$banc" ] || continue
  if [ ! -f "$banc" ]; then
    printf '  ✗ %-50s banc introuvable\n' "$banc"
    ROUGES=$((ROUGES + 1))
    continue
  fi
  # Le plafond ne concerne que PHP : c'est son `memory_limit = -1` en CLI qui
  # laisse une récursion manger la machine au lieu de nommer sa ligne.
  # 🔑 **Les bancs se rejouent sous SIGPIPE IGNORÉ, parce que c'est la condition
  # du runner** : la CI tourne dans un processus Node qui ignore SIGPIPE, et
  # chaque enfant hérite de la disposition. Un banc dont un écrivain écrit dans
  # un tube déjà fermé meurt en silence quand SIGPIPE tue, et écrit « Relais
  # brisé » sur sa sortie d'erreur quand il est ignoré : il passe en local et
  # rougit en CI. Mesuré le 08/12/2026 par la conv Recover sur
  # `test_cle_amorcage.sh` — 70/70 sans le trap, « ❌ 3 échec(s) sur 70 » avec.
  # Sa suggestion, et elle est juste : ce contrôle doit mesurer ce que la CI va
  # faire, pas ce que ce poste-ci fait.
  #
  # ⚠️ Le trap est posé dans le SOUS-SHELL du banc, jamais au niveau du script :
  # les tubes de ce script recevraient EPIPE au lieu d'être tués, et ses propres
  # `grep -m1` écriraient des erreurs parasites dans les verdicts.
  if [ "$interprete" = bash ]; then
    sortie=$(trap '' PIPE; timeout 300 bash "$banc" 2>&1); rc_banc=$?
  else
    sortie=$(trap '' PIPE; timeout 300 "$PHP" -d memory_limit="$PLAFOND" "$banc" 2>&1); rc_banc=$?
  fi
  # 🔑 Chaque porte se rejoue avec SON drapeau. `-qx` exige la ligne entière là
  # où `-qE` cherche un motif : tout rejouer en `-qE` rendrait ce contrôle plus
  # permissif que la CI, et son vert ne dirait plus que la CI passe.
  if printf '%s\n' "$sortie" | grep -q"$drapeau" -- "$motif"; then
    printf '  ✓ %-50s -q%-2s %s\n' "$banc" "$drapeau" "$motif"
    continue
  fi
  # 🔑 **Un banc qui n'a pas pu rendre son compte n'est pas une porte périmée.**
  # Deux témoins, et il suffit d'un :
  #  · un code de sortie de PLANTAGE — `timeout` rend 124, un shell 126 ou 127
  #    quand l'exécutable manque, PHP 255 sur une erreur fatale ou une exception
  #    non interceptée ;
  #  · un mot de la sortie qui nomme le prérequis manquant, pour les bancs qui
  #    l'attrapent et sortent proprement en 1 — les bancs shell de
  #    `selfrecover-luks` quand `cryptsetup` ou le dérivateur compilé manquent.
  #
  # ⚠️ Ce tri vient APRÈS la recherche du motif, et c'est voulu : un banc qui
  # annonce son total puis meurt garde une porte JUSTE. Son code de sortie est
  # un défaut du banc, que la CI verra de toute façon, pas un littéral à
  # corriger ici — placer le tri avant ferait disparaître cette porte du
  # périmètre mesuré, et c'est exactement le trou que ce contrôle combat.
  #
  # Le premier jet ne lisait que les mots, donc ne couvrait que les bancs SHELL :
  # un banc PHP mort en exception tombait dans le verdict qui accuse le littéral.
  # Mesuré par la conv MCP le 05/12/2026 sur deux bancs du laboratoire, depuis un
  # poste sans leur base. Un faux rouge sur le contrôle qu'on lance avant
  # d'envoyer apprend à passer outre son rouge, et c'est le seul qui dirait
  # qu'une porte est vraiment périmée.
  raison=""
  case "$rc_banc" in
    124)     raison="dépassement du délai de 300 s (code 124)" ;;
    126|127) raison="exécutable absent ou non exécutable (code $rc_banc)" ;;
    255)     raison="erreur fatale ou exception non interceptée (code 255)" ;;
  esac
  # 🔑 La cause se cherche dans les lignes qui disent l'ÉCHEC, jamais dans toute
  # la sortie. Le 08/12/2026, « absent » a été lu dans une ligne de SUCCÈS d'un
  # banc — « ✅ fichier en place absent, shell ouvert » — et la raison affichée a
  # envoyé le lecteur sur un prérequis manquant qui n'existait pas, masquant le
  # vrai diagnostic pendant que la branche restait rouge. Un banc sain décrit ses
  # cas, et ses mots ressemblent à ceux d'une panne : seules les lignes qui ne
  # portent pas de marque de succès peuvent nommer une cause.
  if [ -z "$raison" ] && [ "$rc_banc" != 0 ]; then
    # 🔑 Une ligne que le banc MARQUE en échec vaut mieux qu'un mot deviné : elle
    # dit ce qui a cédé, là où le code de sortie ne dit que « quelque chose ».
    # Suggestion de la conv Recover le 08/12/2026, après un rouge où « code de
    # sortie 1, sans ligne d'échec lisible » était honnête mais s'arrêtait juste
    # avant d'être utile — « ❌ 3 échec(s) sur 70 » nommait le défaut.
    raison=$(printf '%s\n' "$sortie" | grep -m1 -E '(❌|✗|ÉCHEC|échec\(s\))' | cut -c1-60) || true
    [ -n "$raison" ] || raison=$(printf '%s\n' "$sortie" | grep -v -e '✓' -e '✅' \
             | grep -m1 -E '(absent|introuvable|command not found|No such file|Uncaught|Fatal error|Parse error)' \
             | cut -c1-60) || true
    # Sans ligne d'échec lisible, le code de sortie est tout ce qu'on sait, et
    # c'est ce qui s'écrit : une raison inventée coûte plus cher qu'une raison
    # vide. ⚠️ Ce défaut fait donc entrer dans « non contrôlée » tout banc qui
    # sort non nul sans rendre son motif, là où il tombait avant dans « porte
    # périmée ». C'est le fond de ce tri : un banc qui n'a pas conclu ne prouve
    # rien sur son littéral. Les deux classes rougissent, seul le message change
    # — et une porte vraiment périmée se voit encore, par un banc qui RÉUSSIT en
    # rendant un autre total.
    [ -n "$raison" ] || raison="code de sortie $rc_banc, sans ligne d'échec lisible"
  fi
  if [ -n "$raison" ]; then
    printf '  • %-50s non contrôlée — %s\n' "$banc" "$raison"
    # Les trois premières lignes marquées en échec, sous le verdict : le lecteur
    # a le défaut sous les yeux au premier passage, sans rejouer le banc à la
    # main — et la ligne de verdict reste d'une seule ligne, lisible en liste.
    printf '%s\n' "$sortie" | grep -m3 -E '(❌|✗|ÉCHEC|échec\(s\))' | sed 's/^/       /' || true
    ABSENTS=$((ABSENTS + 1))
    continue
  fi
  rendu=$(printf '%s\n' "$sortie" | grep -oE '(OK|ÉCHEC) — [0-9]+/[0-9]+|✅ [0-9]+/[0-9]+|[0-9]+ passés|✅ [0-9]+ contrôle[^,]*' | tail -1)
  printf '  ✗ %-50s attend -q%s « %s » · rend « %s »\n' "$banc" "$drapeau" "$motif" "${rendu:-rien de comptable}"
  ROUGES=$((ROUGES + 1))
done <<< "$PAIRES"

# ── Un banc que le workflow ne nomme pas ──────────────────────────────────────
#
# 🔑 Ce contrôle appariait les portes aux bancs CITÉS. Il ne voyait donc pas un
# banc que personne ne cite — et celui-là ne rend ni vert ni rouge : il ne tourne
# pas. Mesuré le 10/10/2026 : un banc neuf écrit l'après-midi même a été commité
# sans son étape, et rien dans le dispositif ne l'a dit. Le motif est exactement
# celui que ce banc-là corrigeait dans le simulateur d'attaques — nommer un
# élément au lieu de parcourir la liste —, un cran au-dessus.
#
# ⚠️ Le workflow nomme ses bancs un par un, et c'est délibéré : chaque étape porte
# sa propre porte de comptage. Ce qui manquait n'est donc pas une boucle là-bas,
# c'est le contrôle que la liste écrite couvre la liste réelle.
# ⚠️ Deux conventions coexistent, et un contrôle qui n'en connaît qu'une crie
# faux. Le laboratoire et SelfRecover NOMMENT chaque banc, pour que chacun porte
# sa porte de comptage ; SelfDataGuard les PARCOURT (`for t in …/sanity_*.php`).
# La propriété à mesurer est donc « lancé », pas « cité » — la première version
# de ce volet signalait les cinq bancs de SelfDataGuard, qui tournent tous.
GLOBS=$(grep -oE 'for [a-z]+ in [A-Za-z0-9_./*-]+\.php' "$WORKFLOW" \
        | sed -E 's/^for [a-z]+ in //' | sort -u)
ORPHELINS=0
for banc in $(git ls-files 'demo/lab/tests/*.php' 'bi-self/*/tests/sanity_*.php' \
                           'bi-self/*/tests/banc_*.php' 'self-security/*/tests/sanity_*.php' 2>/dev/null); do
  grep -qF "$(basename "$banc")" "$WORKFLOW" && continue
  couvert=0
  while IFS= read -r motif; do
    [ -n "$motif" ] || continue
    # shellcheck disable=SC2254  # le motif EST un glob, c'est son rôle ici
    case "$banc" in $motif) couvert=1; break ;; esac
  done <<< "$GLOBS"
  [ "$couvert" = 1 ] && continue
  printf '  ✗ %-50s ni nommé, ni couvert par une boucle\n' "$banc"
  ORPHELINS=$((ORPHELINS + 1))
done
if [ "$ORPHELINS" = 0 ]; then
  echo "  ✓ tout banc du dépôt est appelé par au moins une étape."
else
  echo "  ✗ $ORPHELINS banc(s) que rien ne lance : ils ne rendent ni vert ni rouge."
  ROUGES=$((ROUGES + ORPHELINS))
fi

echo
# Une porte non contrôlée se DIT, dans les deux verdicts : « rendre vert sur un
# périmètre qu'on ne nomme pas » est le défaut que ce contrôle combat ailleurs.
#
# 🔑 Et elle ROUGIT, depuis le 10/10/2026. Ce contrôle tournait alors avant
# l'autoload du lab : huit de ses bancs ne démarraient pas, il les a nommés —
# puis il a rendu 0. Personne ne lit la sortie d'une étape verte, et le job est
# tombé 107 étapes plus loin sur la porte même qu'il gardait. Un périmètre
# partiel vaut le rouge. Le message dit le prérequis manquant, jamais que le
# littéral est faux : il n'a pas été mesuré, c'est tout ce qu'on en sait.
if [ "$ABSENTS" != 0 ]; then
  echo "✗ $ABSENTS porte(s) NON CONTRÔLÉE(S) : leur banc n'a pas rendu de compte —"
  echo "  prérequis absent, plantage, ou délai dépassé ; la ligne de chacune le dit."
  echo "  Leur littéral n'est pas en cause — il n'a pas été mesuré. Lever la cause,"
  echo "  puis relancer : un vert ici couvre les $NB portes, pas $((NB - ABSENTS))."
fi

if [ "$ROUGES" = 0 ] && [ "$ABSENTS" = 0 ]; then
  echo "✓ les $NB porte(s) disent le total de leur banc."
  exit 0
fi

if [ "$ROUGES" != 0 ]; then
  echo "✗ $ROUGES porte(s) sur $((NB - ABSENTS)) mesurée(s) attendent un total que leur banc ne rend plus."
  echo "  La CI tomberait sur la première, sur un banc vert."
fi
exit 1
