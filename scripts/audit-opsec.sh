#!/usr/bin/env bash
# audit-opsec.sh — les six angles morts de gitleaks.
#
# gitleaks cherche des SECRETS (clés, tokens, mots de passe) et le fait bien.
# Il ne cherche pas les données PERSONNELLES, et surtout il ne regarde pas :
#
#   1. le contenu de l'historique complet   (il scanne, mais sans motifs perso)
#   2. les messages de commit                — aucun scanner ne les lit
#   3. les fichiers disparus du HEAD         — ils dorment dans l'historique
#   4. les métadonnées de documents          — DOCX et PDF portent un auteur
#   5. le CORPS d'un document bureautique    — `git grep -I` saute les binaires
#   6. les surfaces de la forge              — release, description : hors git
#
# Les quatre premiers sont les endroits où dormaient les fuites de l'audit du
# 28 juillet 2026 : un username système dans six fichiers d'historique, un
# brief privé orphelin, un code postal publié par le message qui le masquait,
# et un nom de domaine dans un corps de commit. Les deux derniers sont arrivés
# le 24/08/2026, avec leurs propres mesures — et l'en-tête ne les avait jamais
# vus : il annonçait quatre angles morts pour sept étages implémentés.
#
# ── Quatre modes, et pourquoi le plus précoce est le plus important ─────────
#
#   --worktree  ce qui est écrit sur le disque, pas encore indexé. Aucun hook
#               ne l'appelle : c'est le mode de la relecture avant commit.
#   --staged    fichiers indexés seulement. Appelé par le pre-commit.
#   --message F motifs dans le fichier de message. Appelé par le commit-msg.
#   (aucun)     audit complet — tout l'historique. Appelé par le pre-push.
#
# --worktree existe parce qu'un fichier écrit mais pas encore ajouté n'était vu
# par AUCUN des trois autres. Un agent de relecture a dû appliquer les motifs à
# la main sur onze fichiers le 14/08/2026 : ce qui marche une fois et ne marche
# plus le jour où personne n'y pense. Un contrôle qui dépend de la vigilance de
# celui qui le lance n'est pas un contrôle.
#
# L'écart de coût entre ces modes est le vrai sujet. Une donnée arrêtée au
# worktree se corrige d'un coup d'éditeur — elle n'est même pas indexée. Une
# donnée arrêtée au pre-commit se corrige en dix secondes : le fichier n'est
# même pas commité. La même donnée arrêtée au pre-push est déjà dans l'historique
# local — il faut un rebase. Et si elle est passée, il faut git-filter-repo,
# re-signer les tags, force-pusher, purger le registre d'images et demander
# à GitHub de collecter les objets orphelins. Le rapport est de un à mille.
#
# ── Où sont les motifs ──────────────────────────────────────────────────────
#
# Volontairement PAS dans ce fichier. Un script versionné dans un dépôt public
# qui listerait les noms, communes et adresses à traquer publierait exactement
# ce qu'il protège. Ce n'est pas une hypothèse : une allowlist gitleaks de ce
# projet a fini par contenir une adresse réelle, écrite là pour l'exclure.
#
#     ~/.config/selfopsec/patterns.txt      un motif par ligne, # = commentaire
#
# Le fichier est hors dépôt et partagé par tous les projets : une seule liste
# à tenir, et elle protège chaque dépôt le jour où on l'enrichit.
#
# ── Le bruit ────────────────────────────────────────────────────────────────
#
# Un audit qui crache toujours des alertes finit lu en diagonale — et c'est
# là qu'on rate la vraie. Chaque faux positif se qualifie UNE fois, dans
# scripts/opsec-allowlist.txt, avec sa raison écrite à côté.
#
# Sortie :  0 = rien à signaler · 1 = au moins une trouvaille · 2 = mal configuré

set -uo pipefail

ROOT="$(git rev-parse --show-toplevel)"
PATTERNS="${SELFOPSEC_PATTERNS:-$HOME/.config/selfopsec/patterns.txt}"
ALLOWLIST="$ROOT/scripts/opsec-allowlist.txt"
HISTORIQUE="$ROOT/scripts/opsec-historique-accepte.txt"
MOTIFS_EXCLUS="$ROOT/scripts/opsec-motifs-exclus.txt"

MODE="full"
MSGFILE=""
RANGE=""
VERBOSE=0
case "${1:-}" in
  --staged)   MODE="staged" ;;
  --worktree) MODE="worktree" ;;
  --message)  MODE="message"; MSGFILE="${2:-}" ;;
  --verbose)  VERBOSE=1 ;;
  # Borne les contrôles d'historique (2, 4, 5) aux commits d'une plage, au lieu
  # de tout le dépôt. Sans lui, le pre-push rougissait sur un passé DÉJÀ publié,
  # qu'aucun envoi ne peut ni aggraver ni corriger : l'audit bloquait chaque
  # envoi jusqu'à réécriture de l'historique, donc on le contournait.
  --range)    RANGE="${2:-}"
              [ -n "$RANGE" ] || { printf '\033[31m✗ --range attend une plage (ex. @{u}..HEAD)\033[0m\n' >&2; exit 2; } ;;
              # La validité de la plage est mesurée plus bas, une fois ROOT connu.
  "")         ;;
  # Sans ce refus, une faute de frappe tombait en mode complet et rendait un
  # vert : « ✓ Rien à signaler » sur un audit qui n'était pas celui demandé.
  # Mesuré le 14/08/2026 avec --worktree avant qu'il existe.
  # printf et non red() : les fonctions d'affichage sont définies plus bas.
  *)          printf '\033[31m✗ Argument inconnu : %s\033[0m\n' "$1" >&2
              echo "  Modes : --worktree | --staged | --message <fichier> | --range <plage> | (aucun)" >&2
              exit 2 ;;
esac

# ⚠️ Le `case` ci-dessus ne lit que `$1`, et rien ne refusait les suivants :
# `--range <plage> --staged` auditait la plage et ignorait l'index EN SILENCE,
# pendant que l'appelant croyait l'avoir audité. Un seul mode par appel.
case "${1:-}" in
  --message|--range) ATTENDUS=2 ;;
  "")                ATTENDUS=0 ;;
  *)                 ATTENDUS=1 ;;
esac
if [ $# -gt "$ATTENDUS" ]; then
  printf '\033[31m✗ Argument en trop : %s\033[0m\n' "${*:$((ATTENDUS + 1))}" >&2
  echo "  Un seul mode par appel. Deux modes à la suite n'en jouaient qu'un," >&2
  echo "  sans le dire : relance l'audit une fois par mode." >&2
  exit 2
fi

# 🔑 Une plage INVALIDE ne vaut pas une plage vide, et rien ne les distinguait.
#
# Après une réécriture d'historique, le SHA que porte le distant n'existe plus
# ici : `git rev-list <distant>..HEAD` sort en « Invalid revision range », la
# liste de commits reste vide, et les contrôles 2, 4 et 5 annonçaient alors
# « aucun commit dans le périmètre » suivi d'un vert. Autrement dit l'audit se
# taisait exactement au moment du force-push — le seul où TOUT est nouveau pour
# le distant et doit être relu en entier. Mesuré le 26/08/2026 sur ce dépôt.
#
# On mesure donc la plage avant de s'en servir. Invalide, on ne rend pas vert :
# on retombe sur l'historique complet, ce qui est précisément le bon périmètre
# quand le distant ne partage plus rien avec nous, et on le DIT.
if [ -n "$RANGE" ] && ! git -C "$ROOT" rev-list "$RANGE" >/dev/null 2>&1; then
  printf '\033[1;33m!\033[0m plage « %s » inutilisable ici — le distant ne la partage plus.\n' "$RANGE"
  echo "  Historique réécrit : tout est nouveau pour le distant. Audit COMPLET."
  echo
  RANGE=""
fi

# 🔑 Une plage de push n'est pas ce qu'un push REND PUBLIC.
#
# Le périmètre naturel — `<distant>..HEAD` — est « ce que cet envoi transporte ».
# Ce n'est pas la propriété qu'on veut établir : une branche qui rattrape `dev`
# transporte forcément des commits que la forge sert déjà. L'audit rougissait
# alors sur un motif entré dans l'historique public quinze jours plus tôt, par un
# commit que l'envoi ne fait que traverser — et il rougirait ainsi sur CHAQUE
# branche, à CHAQUE rattrapage, sans que personne ne publie rien de neuf.
#
# Un garde-fou qui crie sur un geste innocent finit par se faire contourner :
# c'est ainsi qu'on apprend à taper `--no-verify`. On retire donc du périmètre ce
# qui est déjà atteignable depuis une référence du distant. Ce qui reste est
# exactement ce que cet envoi ajoute à ce que le public peut lire.
#
# Ça ne pardonne rien : une fuite déjà publiée reste une fuite, et l'audit COMPLET
# — sans `--range`, celui du chantier de réécriture — continue de la voir. Ce
# contrôle-ci répond à « qu'est-ce que je publie maintenant », pas à « qu'y a-t-il
# dans le passé ». Mesuré le 11/09/2026.
RANGE_AFF="$RANGE"
PLAGE=("$RANGE")
if [ -n "$RANGE" ] && [ -n "$(git -C "$ROOT" for-each-ref --count=1 --format='%(refname)' refs/remotes/origin)" ]; then
  PLAGE=("$RANGE" --not --remotes=origin)
  RANGE_AFF="$RANGE, moins ce que le distant publie déjà"
fi

# Ce qui sépare vraiment les modes n'est pas leur nom : c'est de travailler sur
# une LISTE DE FICHIERS ou sur l'HISTORIQUE. Les contrôles 4 et 5 (messages,
# orphelins) n'ont de sens que dans le second cas.
case "$MODE" in staged|worktree) PAR_CIBLES=1 ;; *) PAR_CIBLES=0 ;; esac

# D'où vient le contenu d'une cible. En mode staged c'est l'index — ce qui est
# sur le disque n'y est pas forcément. Partout ailleurs, le disque.
contenu() {
  if [ "$MODE" = "staged" ]; then
    git -C "$ROOT" show ":$1" 2>/dev/null
  else
    cat "$ROOT/$1" 2>/dev/null
  fi
}

# Une cible vit dans l'index en mode staged, sur le disque ailleurs.
lisible() {
  if [ "$MODE" = "staged" ]; then
    git -C "$ROOT" cat-file -e ":$1" 2>/dev/null
  else
    [ -r "$ROOT/$1" ]
  fi
}

# Un binaire n'a pas de contenu à greper — encore faut-il le dire de façon
# stable. `grep -I` sur un PIPE juge sur le premier bloc qu'il reçoit : une
# séquence UTF-8 coupée à la frontière du buffer suffit à lui faire déclarer
# binaire un fichier de texte, et le verdict change avec l'ordonnancement du
# producteur. Mesuré le 21 août 2026 sur les deux fichiers de langue du lab, les
# plus riches en accents : zéro, un ou deux fichiers sautés d'une exécution à
# l'autre, à contenu rigoureusement identique. Un audit qui écarte au hasard les
# fichiers les plus chargés en texte rédigé est un faux vert.
# On applique donc le critère de git lui-même, qui ne dépend d'aucun buffer :
# un octet NUL dans les huit premiers kilo-octets.
binaire() {
  local n
  # ⚠️ Une extension textuelle connue n'est jamais « binaire ». Un seul octet
  # NUL — collé d'un presse-papiers, laissé par un éditeur — faisait quitter un
  # `.md` ou un `.json` du contrôle de contenu, et c'est justement le texte
  # rédigé que les motifs cherchent. Le critère de git reste appliqué au reste.
  case "${1,,}" in
    *.md|*.txt|*.json|*.yml|*.yaml|*.sh|*.py|*.php|*.js|*.mjs|*.css|*.html|\
    *.xml|*.csv|*.toml|*.ini|*.cfg|*.conf|*.sql|*.rb|*.pl|*.lua|*.tsv)
      return 1 ;;
  esac
  n=$(contenu "$1" | head -c 8000 | tr -dc '\000' | wc -c)
  [ "${n:-0}" -gt 0 ]
}

FOUND=0
# `note` dit qu'un contrôle n'a rien pu mesurer. Ça ne vaut pas ✗ — ça
# interdirait de commiter ce que l'allowlist écarte volontairement — mais ça ne
# vaut pas ✓ non plus : le verdict final doit pouvoir le distinguer.
SANS_OBJET=0
# Vaut 1 quand `--range` nomme une plage sans commit. Déclarée ici, avec les
# autres drapeaux, et non à l'endroit où elle se calcule : `ok_si_lu` la lit, et
# sous `set -u` un appel ajouté en amont du calcul ferait sortir le script.
PLAGE_VIDE=0
red()  { printf '\033[31m%s\033[0m\n' "$1"; }
ok()   { printf '  \033[32m✓\033[0m %s\n' "$1"; }
warn() { printf '  \033[31m✗\033[0m %s\n' "$1"; FOUND=1; }
# Ni vert ni rouge : ce qui doit se voir sans faire échouer. Un audit sans objet
# n'est pas une fuite, mais il ne mérite pas la coche d'une passe complète — et
# le signaler en ✗ interdirait de commiter les fichiers que l'allowlist écarte.
note() { printf '  \033[33m•\033[0m %s\n' "$1"; }
# Étages 1, 4 et 5 : sur un périmètre vide ils n'ont rien lu, et une coche verte
# y serait indistinguable d'une coche obtenue sur des commits réellement lus.
# L'étage 2 porte son propre `note`.
ok_si_lu() { if [ "$PLAGE_VIDE" = "1" ]; then note "$2"; else ok "$1"; fi; }

# grep rend 0 s'il trouve, 1 s'il ne trouve pas, et 2 ou plus si le motif est
# invalide ou la lecture impossible. Tester « rc != 0 » confond donc « rien
# trouvé » avec « pas pu chercher », et un motif refusé rend le même vert qu'un
# dépôt propre. Une raison sociale avec une parenthèse, un nom terminé par une
# barre inverse, un crochet ouvert : trois formes qui font sortir grep en 2.
#
# 🔑 Ne JAMAIS l'appeler en bout de tube — `… | cherche "$m"`. Deux mécanismes
# distincts y perdent le verdict, et chacun seul suffit à rendre un faux vert :
#
#   · son `exit 2` ne quitte que le sous-shell du maillon. Le script continue, et
#     un motif que grep refuse passe pour « non trouvé » ;
#   · `grep -q` sort dès la PREMIÈRE correspondance. Le producteur prend alors
#     SIGPIPE et rend 141, que `set -o pipefail` fait porter au tube entier : le
#     `if` lit « pas trouvé » pendant que grep a trouvé.
#
#     ⚠️ C'est une COURSE entre le producteur et `grep -q`, pas un seuil net.
#     Courbe mesurée sur ce poste le 29/11/2026, 2 000 lancements par taille,
#     `echo` en producteur, motif en première ligne : aucune perte de 200
#     octets à 32 Ko ; puis environ 1 sur 1 000 entre 33 et 40 Ko, 1 sur 100 à
#     48 Ko, 1 sur 10 à 55 Ko, 8 sur 10 à 60 Ko, et toujours vers 200 Ko.
#     La borne basse est une observation, pas une garantie : elle suit sans
#     doute la taille de lecture de grep, ce qui n'a pas été vérifié ici. Deux
#     choses en découlent. À l'unité la course ne se voit pas — dix essais
#     passent là où un sur cent se perd. Et sans `pipefail` le tube rend le
#     code de grep : la course a lieu, mais rien ne la lit (0 perte sur 2 000
#     à 55 Ko), jusqu'au jour où quelqu'un ajoute `pipefail` à l'étape.
#
# Les deux formes qui ferment les deux, parce qu'elles n'engendrent aucun tube :
#
#     cherche "$m" <<< "$texte"        une chaîne déjà en mémoire
#     cherche "$m" < <(commande)       la sortie d'une commande
#
# ⚠️ `<<<` fournit une ligne vide là où un tube vide n'en fournit aucune : sur une
# entrée vide, un motif qui matche la chaîne vide passe de « rien trouvé » à
# « trouvé ». Les appels dont l'entrée peut être vide la gardent en amont.
cherche() {                       # cherche <motif> ; lit stdin ; 0 = trouvé
  local m="$1" rc
  grep -qi -e "$m"; rc=$?
  [ "$rc" -le 1 ] && return "$rc"
  echo >&2
  red "✗ Motif inutilisable : « $m » — grep sort en $rc." >&2
  echo "  Un motif que grep refuse ne protège rien. Corrige $PATTERNS." >&2
  exit 2
}

# ── Motifs ──────────────────────────────────────────────────────────────────
if [ ! -f "$PATTERNS" ]; then
  red "✗ Fichier de motifs introuvable : $PATTERNS"
  echo
  echo "  Crée-le avec un motif par ligne (noms, communes, IP internes,"
  echo "  usernames système, domaines privés). Il ne doit JAMAIS être versionné."
  echo
  echo "    mkdir -p \"$(dirname "$PATTERNS")\" && \$EDITOR \"$PATTERNS\""
  exit 2
fi
mapfile -t MOTIFS < <(grep -vE '^\s*(#|$)' "$PATTERNS")
[ ${#MOTIFS[@]} -eq 0 ] && { red "✗ Aucun motif dans $PATTERNS"; exit 2; }

# ⚠️ Un motif qui COMPILE peut ne rien pouvoir matcher, et il était compté parmi
# les motifs actifs : l'en-tête annonçait une protection qui n'existait pas. Un
# retour chariot laissé par un éditeur Windows, une marque d'ordre d'octets en
# tête, ne se rencontrent dans aucun fichier audité.
#
# 🔑 Reste NON couverte, et c'est délibéré : la forme décomposée d'un accent
# (« é » écrit « e » suivi d'un diacritique combinant), qui ne matcherait qu'un
# corpus lui-même décomposé. La détecter ici demanderait de juger des octets que
# le grec et le cyrillique partagent avec les diacritiques — un contrôle qui
# crie à tort coûte plus que le trou qu'il ferme.
for m in "${MOTIFS[@]}"; do
  case "$m" in
    *$'\r'*)
      red "✗ Motif inerte : « ${m//$'\r'/<CR>} » porte un retour chariot."
      echo "  Il ne peut matcher aucun fichier audité. Retire les fins de ligne" >&2
      echo "  Windows de $PATTERNS (dos2unix, ou :set ff=unix sous vim)." >&2
      exit 2 ;;
    $'\xef\xbb\xbf'*)
      red "✗ Motif inerte : une marque d'ordre d'octets précède « ${m#$'\xef\xbb\xbf'} »."
      echo "  Enregistre $PATTERNS en UTF-8 sans BOM." >&2
      exit 2 ;;
  esac
done

# La validité d'un motif est une propriété du FICHIER DE MOTIFS, pas du fichier
# audité : elle se mesure une fois, ici, et le refus arrive avant la première
# coche au lieu de se noyer au milieu d'un étage. C'est ce qui ferme la classe —
# aucun site d'appel futur ne peut plus laisser passer un motif refusé, quelle
# que soit la forme sous laquelle il appelle `cherche`.
#
# `/dev/null` est vide, donc grep y rend 1 pour tout motif valide : un code
# supérieur ne peut venir que du motif lui-même. Et pas de tube ici, pour la
# raison écrite au-dessus de `cherche`.
#
# ⚠️ Ce que ce bloc ne couvre pas, et que l'`exit 2` de `cherche` rattrape : un
# échec au moment du match, qu'une entrée vide ne peut pas provoquer. Il ne
# couvre pas non plus la classe voisine — un motif qui compile et ne matche
# rien, un accent mal encodé par exemple — qui rend 1 partout et ne protège
# rien. Et `git grep` n'est pas épinglé sur le même moteur : une configuration
# `grep.patternType = extended` le désaccorderait de `grep`.
MOTIFS_REFUSES=()
for m in "${MOTIFS[@]}"; do
  grep -qi -e "$m" /dev/null
  rc=$?
  # Le motif et son diagnostic se stockent séparés par une tabulation : ce qui
  # est entre les chevrons à l'affichage doit pouvoir se chercher tel quel dans
  # le fichier de motifs.
  [ "$rc" -le 1 ] || MOTIFS_REFUSES+=("$m	grep sort en $rc")
done
if [ ${#MOTIFS_REFUSES[@]} -ne 0 ]; then
  red "✗ ${#MOTIFS_REFUSES[@]} motif(s) inutilisable(s) dans $PATTERNS"
  for m in "${MOTIFS_REFUSES[@]}"; do
    printf '    « %s » — %s\n' "${m%%	*}" "${m#*	}"
  done
  echo
  echo "  Un motif que grep refuse ne protège rien : l'audit rendrait propre"
  echo "  ce qu'il devait trouver. Corrige-les avant de publier."
  echo "  Les formes qui font sortir grep en 2 : crochet non fermé, parenthèse"
  echo "  non appairée, barre inverse finale."
  exit 2
fi

# ── Le dépôt audité, dérivé une fois ────────────────────────────────────────
# L'étage 7 le dérivait pour lui seul. Les exclusions de motifs ci-dessous en ont
# besoin aussi, et une exclusion qui ne sait pas dans quel dépôt elle s'applique
# ne protège plus rien. Ne dériver QUE d'une URL github.com : un remote local
# produirait un « dépôt » qui est un chemin disque.
ORIG_DEPOT=$(git -C "$ROOT" remote get-url origin 2>/dev/null || true)
case "$ORIG_DEPOT" in
  *github.com[:/]*) DEPOT=$(printf '%s' "$ORIG_DEPOT" | sed -E 's#^.*github\.com[:/]##; s#\.git$##') ;;
  *) DEPOT="" ;;
esac

# ── Motifs écartés pour UN dépôt, et pour une raison écrite ─────────────────
# Un motif peut être le NOM PUBLIC du dépôt où l'on publie, et le sujet même de
# la page qu'on y pose. L'étage 7 refusait alors tout envoi, parce que ce nom
# figure dans la description du dépôt — et une conversation est restée bloquée
# plusieurs heures sans contourner (02/12/2026).
#
# 🔑 **L'exception porte sur le couple motif × dépôt** — décision de Pierroons du
# 02/12/2026. Écarter le motif seul ne protégerait plus rien : les autres dépôts
# sont publics eux aussi, et ce nom n'a rien à y faire.
#
# ⚠️ Ce commentaire ne nomme aucun projet, et ce n'est pas une pudeur : le motif
# qui a motivé ce mécanisme est l'un de ceux que l'audit protège ici. Le nommer
# dans ce dépôt-ci ferait rougir l'audit sur son propre code — mesuré, à l'écriture.
#
# Format : <motif, tel quel dans le fichier de motifs> TAB <dépôt> TAB <raison>
# Le fichier vit dans le dépôt AUDITÉ, comme l'allowlist : chaque dépôt porte ses
# exceptions sous les yeux de qui le relit, et un fichier recopié ailleurs
# n'ouvre rien puisque son dépôt ne correspondra plus.
#
# ⚠️ Trois gardes, parce qu'une exception est un trou qu'on ouvre exprès :
#   — une ligne sans dépôt ou sans raison est REFUSÉE, jamais ignorée en silence ;
#   — rien n'est écarté si le dépôt audité n'a pas pu être dérivé ;
#   — les exceptions actives sont ANNONCÉES avant le premier étage. Un audit qui
#     écarte un motif sans le dire rend un vert dont personne ne sait la portée.
MOTIFS_ECARTES=()
if [ -f "$MOTIFS_EXCLUS" ]; then
  MAL_FORMEES=()
  while IFS=$'\t' read -r motif depot raison; do
    [ -z "${motif:-}" ] && continue
    case "$motif" in \#*) continue ;; esac
    if [ -z "${depot:-}" ] || [ -z "${raison:-}" ]; then
      MAL_FORMEES+=("$motif")
      continue
    fi
    if [ -n "$DEPOT" ] && [ "$depot" = "$DEPOT" ]; then
      MOTIFS_ECARTES+=("$motif	$raison")
    fi
  done < <(grep -vE '^\s*(#|$)' "$MOTIFS_EXCLUS")
  if [ ${#MAL_FORMEES[@]} -ne 0 ]; then
    red "✗ ${#MAL_FORMEES[@]} exclusion(s) de motif sans dépôt ni raison dans $MOTIFS_EXCLUS"
    for m in "${MAL_FORMEES[@]}"; do printf '    « %s »\n' "$m"; done
    echo
    echo "  Format attendu : <motif> TAB <dépôt> TAB <raison>"
    echo "  Une exclusion qui ne dit ni où ni pourquoi est un trou sans trace."
    exit 2
  fi
fi
if [ ${#MOTIFS_ECARTES[@]} -ne 0 ]; then
  GARDES=()
  for m in "${MOTIFS[@]}"; do
    ecarte=0
    for e in "${MOTIFS_ECARTES[@]}"; do
      if [ "$m" = "${e%%	*}" ]; then ecarte=1; break; fi
    done
    [ "$ecarte" = "0" ] && GARDES+=("$m")
  done
  MOTIFS=("${GARDES[@]:-}")
  if [ ${#MOTIFS[@]} -eq 0 ] || [ -z "${MOTIFS[0]}" ]; then
    red "✗ les exclusions de $MOTIFS_EXCLUS ne laissent aucun motif pour $DEPOT"
    echo "  Un audit sans motif ne mesure rien : il rendrait propre n'importe quoi."
    exit 2
  fi
fi

# ── Allowlist : chemins écartés du grep de contenu ──────────────────────────
EXCLUDES=()
if [ -f "$ALLOWLIST" ]; then
  while IFS=$'\t' read -r glob _raison; do
    [ -z "${glob:-}" ] && continue
    case "$glob" in \#*) continue ;; esac
    # 🔑 L'ancrage est EXIGÉ, et c'était un défaut vivant : `exclu()` compare
    # sans ancre de début, donc une entrée `zxcvbn\.js$` écartait aussi
    # `vendor/faux-zxcvbn.js` du grep de contenu, où qu'il soit — et les onze
    # entrées réelles étaient toutes dans ce cas. Ancrer dans la comparaison
    # aurait cassé leur usage légitime : l'audit relit tout l'historique, et un
    # même fichier y a porté plusieurs chemins. On exige donc que l'intention
    # soit écrite.
    if [[ "$glob" != '^'* || "$glob" != *'$' ]]; then
      red "✗ $ALLOWLIST : « $glob » n'est pas ancrée aux deux bouts."
      echo "  Sans ancre, une entrée écarte tout chemin qui finit par elle :" >&2
      echo "  « zxcvbn\\.js\$ » couvrait aussi « vendor/faux-zxcvbn.js »." >&2
      echo "  Écris « ^(.*/)?zxcvbn\\.js\$ » pour ce nom de base où qu'il soit," >&2
      echo "  ou « ^chemin/exact\$ » pour un seul fichier." >&2
      exit 2
    fi
    EXCLUDES+=("$glob")
  done < <(grep -vE '^\s*(#|$)' "$ALLOWLIST")
fi
exclu() {
  local f="$1"
  for e in "${EXCLUDES[@]:-}"; do
    [ -n "$e" ] && [[ "$f" =~ $e ]] && return 0
  done
  return 1
}

# ── Versions historiques acceptées ──────────────────────────────────────────
# Clé « <blob> <chemin> » : une version précise d'un fichier précis. Une
# exclusion par chemin écarte aussi ce qu'on y écrira demain ; une empreinte
# ne couvre que le contenu déjà publié.
declare -A ACCEPTES=()
if [ -f "$HISTORIQUE" ]; then
  while IFS=$'\t' read -r blob chemin _raison; do
    [ -z "${blob:-}" ] && continue
    case "$blob" in \#*) continue ;; esac
    ACCEPTES["$blob $chemin"]=1
  done < <(grep -vE '^\s*(#|$)' "$HISTORIQUE")
fi
# Lit des lignes « <commit>:<chemin> », rend celles dont le contenu n'est pas
# une version acceptée. Une ligne que git ne résout pas est rendue : elle n'a
# pas été vérifiée.
hors_historique_accepte() {
  local -a lignes
  local ligne objet i=0
  mapfile -t lignes
  [ "${#lignes[@]}" = "0" ] && return 0
  while IFS= read -r objet; do
    ligne="${lignes[$i]}"; i=$((i + 1))
    [ -n "${ACCEPTES["${objet%% *} ${ligne#*:}"]:-}" ] || printf '%s\n' "$ligne"
  done < <(printf '%s\n' "${lignes[@]}" | git -C "$ROOT" cat-file --batch-check='%(objectname)')
}
# Sur une plage, rend les lignes « <commit>:<chemin> » dont la version est
# INTRODUITE par ce commit : différente, à ce chemin, de celle de chacun de ses
# parents. Une version reprise telle quelle d'un parent ne compte pas ici : ce
# parent est dans la plage, et sa propre ligne la compte, ou il est déjà publié.
# Un revert, un cherry-pick, une résolution de conflit introduisent leur version :
# elle compte, même si le distant l'a portée un jour — sauf si elle est acceptée,
# et c'est alors la lecture du sommet qui la voit revenir. Hors plage, tout est
# rendu.
hors_herite() {
  local ligne c p objet par herite
  local -a famille
  if [ -z "$RANGE" ]; then cat; return 0; fi
  while IFS= read -r ligne; do
    [ -z "$ligne" ] && continue
    c="${ligne%%:*}"; p="${ligne#*:}"
    objet=$(git -C "$ROOT" rev-parse -q --verify "$c:$p") || { printf '%s\n' "$ligne"; continue; }
    herite=0
    read -r -a famille <<< "$(git -C "$ROOT" rev-list --parents -n1 "$c")"
    for par in "${famille[@]:1}"; do
      [ "$(git -C "$ROOT" rev-parse -q --verify "$par:$p")" = "$objet" ] && { herite=1; break; }
    done
    [ "$herite" = "1" ] || printf '%s\n' "$ligne"
  done
}
# Rend les lignes « <rev>:<chemin> » dont la version n'est pas celle que porte
# aujourd'hui origin/dev au même chemin : celle-là, l'envoi ne la change pas sur
# dev. origin/main n'en dispense pas : main suit dev avec retard, et une version
# que main porte encore quand dev l'a remplacée est un nettoyage défait.
hors_courant() {
  local ligne p objet b
  while IFS= read -r ligne; do
    [ -z "$ligne" ] && continue
    p="${ligne#*:}"
    objet=$(git -C "$ROOT" rev-parse -q --verify "$ligne") || { printf '%s\n' "$ligne"; continue; }
    b=$(git -C "$ROOT" rev-parse -q --verify "refs/remotes/origin/dev:$p") && [ "$b" = "$objet" ] && continue
    printf '%s\n' "$ligne"
  done
}
# Lit des messages séparés par NUL, chacun précédé de son commit en première
# ligne ; rend sujet et corps de ceux qui ne sont pas acceptés. L'empreinte
# d'un commit couvre son message : le reformuler produit un autre commit.
messages_hors_acceptes() {
  local rec
  while IFS= read -r -d '' rec || [ -n "$rec" ]; do
    [ -n "${ACCEPTES["${rec%%$'\n'*} (message)"]:-}" ] && continue
    printf '%s\n' "${rec#*$'\n'}"
  done
}

# Ces deux fichiers parlent du bruit des AUTRES fichiers : une suite de cinq
# chiffres dans un commentaire ou une raison y cite ce qui a été trouvé. Un
# motif à bornes ne voit pas un code postal noyé dans un nombre plus long ;
# ce contrôle-ci, si. Le premier champ — chemin, empreinte — n'est pas lu.
FICHIERS_AUDIT=(scripts/opsec-allowlist.txt scripts/opsec-historique-accepte.txt scripts/opsec-motifs-exclus.txt)
CHIFFRES=$'(^[[:space:]]*#|\t).*[0-9]{5}'

# Une valeur qui porte un chemin absolu ou des coordonnées est une fuite quoi
# qu'il arrive, même si aucun motif connu n'y figure.
suspecte() {
  grep -qE '(/home/|/Users/|[A-Z]:\\|[0-9]+ deg [0-9]+)' <<< "$1" && return 0
  local m
  for m in "${MOTIFS[@]}"; do
    cherche "$m" <<< "$1" && return 0
  done
  return 1
}

# ════════════════════════════════════════════════════════════════════════════
# MODE --message : le fichier de message, avant qu'il devienne un commit
# ════════════════════════════════════════════════════════════════════════════
# C'est le contrôle le plus rentable du lot, parce que le message est le seul
# endroit qu'AUCUN outil ne scanne — et le seul où l'on écrit spontanément ce
# qu'on vient de masquer. « retire le nom X de la démo » publie X pour de bon.
if [ "$MODE" = "message" ]; then
  # ⚠️ Un fichier absent, illisible, un répertoire ou un argument manquant
  # rendaient 0 et une sortie VIDE : c'était le seul étage qui ne distinguait
  # pas « rien trouvé » de « rien lu », sur la seule surface qu'aucun scanner
  # de secrets ne lit.
  if [ -z "$MSGFILE" ]; then
    red "✗ --message attend un fichier."
    exit 2
  fi
  if [ ! -f "$MSGFILE" ] || [ ! -r "$MSGFILE" ]; then
    red "✗ Message illisible : $MSGFILE"
    echo "  Le message de commit est la seule surface qu'aucun scanner ne lit :" >&2
    echo "  l'audit ne conclut pas sans l'avoir lue." >&2
    exit 2
  fi
  # 🔑 Les lignes `#` SE LISENT, et c'est l'inverse de ce que faisait ce script.
  # Le `cleanup` par défaut de git est `whitespace`, non `strip` : avec `-m` ou
  # `-F`, git les CONSERVE, et un motif écrit sur une ligne `#` était commité en
  # rendant 0. Ce qui retenait la correction, c'était la crainte de crier sur le
  # gabarit que git ajoute quand l'éditeur s'ouvre. Mesuré : ce gabarit ne porte
  # que des chemins RELATIFS du dépôt, un nom de branche et des phrases fixes —
  # passé aux 36 motifs avec les 775 chemins suivis et les 21 branches, il rend
  # zéro déclenchement. Le banc en garde le témoin.
  CORPS=$(cat "$MSGFILE" 2>/dev/null || true)
  # Un message sans une ligne de contenu ne se greppe pas. Le dire plutôt que
  # rendre un vert, comme partout ailleurs — et ça ferme au passage le seul
  # endroit où la ligne vide que `<<<` ajoute atteindrait un motif : celui qui
  # matche la chaîne vide bloquerait un message légitime.
  if [ -z "$CORPS" ]; then
    note "message sans contenu — rien à auditer"
    exit 0
  fi
  for m in "${MOTIFS[@]}"; do
    if cherche "$m" <<< "$CORPS"; then
      echo ""
      red "❌ COMMIT BLOQUÉ — le message contient « $m »."
      printf '%s' "$CORPS" | grep -i -e "$m" | head -3 | sed 's/^/     /'
      echo ""
      echo "   Décris ce que tu as FAIT, jamais ce que tu as RETIRÉ."
      echo "   Aucun outil ne scanne les messages de commit, et ils survivent"
      echo "   à toutes les corrections de contenu."
      exit 1
    fi
  done
  exit 0
fi

# ════════════════════════════════════════════════════════════════════════════
# Périmètre des modes full et staged
# ════════════════════════════════════════════════════════════════════════════
if [ "$MODE" = "staged" ]; then
  echo "▸ Audit OPSEC (fichiers indexés) — ${#MOTIFS[@]} motifs"
  mapfile -t CIBLES < <(git -c core.quotepath=false -C "$ROOT" diff --cached --name-only --diff-filter=ACMR)
  # Un index vide n'est pas un audit réussi, exactement comme un arbre propre
  # plus bas. Et c'est ici que ça compte le plus : `--staged` est le mode du
  # crochet `pre-commit`, là où `--worktree` n'est appelé par aucun crochet.
  if [ ${#CIBLES[@]} -eq 0 ]; then
    note "rien d'indexé — aucun fichier à auditer"
    echo
    printf '\033[33m• Audit sans objet — aucun fichier n'"'"'a été lu.\033[0m\n'
    exit 0
  fi
elif [ "$MODE" = "worktree" ]; then
  echo "▸ Audit OPSEC (travail en cours) — ${#MOTIFS[@]} motifs"
  # Tout ce qui n'est pas encore poussé : modifié, indexé, ou jamais tracké.
  # Un fichier peut figurer dans deux listes — un ajout partiel diffère de sa
  # version disque — d'où le sort -u.
  mapfile -t CIBLES < <(
    {
      git -c core.quotepath=false -C "$ROOT" diff --name-only --diff-filter=ACMR
      git -c core.quotepath=false -C "$ROOT" diff --cached --name-only --diff-filter=ACMR
      git -c core.quotepath=false -C "$ROOT" ls-files --others --exclude-standard
    } | sort -u | grep .
  )
  # Un working tree propre n'est pas un audit réussi : c'est un audit sans
  # objet. Le dire, plutôt que rendre un vert obtenu sur une liste vide.
  if [ ${#CIBLES[@]} -eq 0 ]; then
    note "aucun fichier modifié ni intracké — rien à auditer"
    echo
    printf '\033[33m• Audit sans objet — aucun fichier n'"'"'a été lu.\033[0m\n'
    exit 0
  fi
else
  echo "▸ Audit OPSEC — ${#MOTIFS[@]} motifs, ${#EXCLUDES[@]} exclusions"
fi
# Une exception se lit avant le premier étage, avec sa raison : c'est elle qui
# borne la portée du vert que les étages vont rendre.
for e in "${MOTIFS_ECARTES[@]:-}"; do
  [ -n "$e" ] && printf '▸ motif écarté pour %s : « %s » — %s\n' "$DEPOT" "${e%%	*}" "${e#*	}"
done
echo

# ── Périmètre vide : à dire une fois, avant les étages ──────────────────────
# Une plage sans commit ne se mesure pas : les étages qui suivent `--range` n'ont
# rien lu, et leur coche verte ne se distinguerait pas d'une coche obtenue sur des
# commits réellement lus (mesuré le 26/11/2026 avec `--range HEAD..HEAD`). Les
# étages 3, 6 et 7 lisent le HEAD, l'historique et la forge : ils ont bel et bien
# lu quelque chose, et ne sont pas concernés.
#
# Le code de sortie reste 0, comme pour tout `SANS_OBJET` : un périmètre vide
# n'est pas une fuite, et les trois crochets traitent un code non nul comme un
# refus de publier. C'est le VERDICT qui change, et il se lit.
if [ -n "$RANGE" ] && [ -z "$(git -C "$ROOT" rev-list "${PLAGE[@]}" 2>/dev/null)" ]; then
  PLAGE_VIDE=1
  SANS_OBJET=1
fi

# ── 1. Secrets ──────────────────────────────────────────────────────────────
echo "1. Secrets (gitleaks)"
if ! command -v gitleaks >/dev/null 2>&1; then
  warn "gitleaks absent (le paquet Debian est figé sur une version ancienne"
  echo "      qui n'interprète pas les allowlists pareil — prends le binaire"
  echo "      officiel : https://github.com/gitleaks/gitleaks/releases)"
elif [ "$MODE" = "staged" ]; then
  if gitleaks protect --staged --source "$ROOT" -c "$ROOT/.gitleaks.toml" \
       --no-banner --redact >/dev/null 2>&1; then
    ok "aucun secret dans l'index"
  else
    warn "secret dans l'index — détail : gitleaks protect --staged -v"
  fi
elif [ "$MODE" = "worktree" ]; then
  # `protect --staged` ne lit que l'index : sur un fichier jamais indexé il
  # rendrait un vert alors qu'il n'a rien regardé — l'alarme morte, dans le
  # script écrit pour la traquer. `detect --no-git` est le seul mode qui
  # regarde un fichier tel qu'il est sur le disque, d'où le passage un par un.
  SEC=0
  SCANNES=0
  for f in "${CIBLES[@]}"; do
    [ -f "$ROOT/$f" ] || continue
    SCANNES=$((SCANNES + 1))
    gitleaks detect --no-git --source "$ROOT/$f" -c "$ROOT/.gitleaks.toml" \
      --no-banner --redact >/dev/null 2>&1 || { warn "$f — secret détecté"; SEC=1; }
  done
  # ⚠️ Le compte annonçait la longueur de la LISTE, pas les fichiers lus : une
  # cible absente du disque — un `git rm --cached`, un renommage en cours —
  # tombe dans le `continue` ci-dessus et comptait quand même.
  if [ "$SEC" = "0" ]; then
    if [ "$SCANNES" = "${#CIBLES[@]}" ]; then
      ok "aucun secret dans les $SCANNES fichier(s) en cours"
    else
      ok "aucun secret dans les $SCANNES fichier(s) lu(s) sur ${#CIBLES[@]} en cours"
    fi
  fi
else
  # Le périmètre de ce contrôle suit --range, comme les contrôles 2, 4 et 5.
  # Sans --log-opts, `detect` scanne l'historique COMPLET pendant que le reste du
  # rapport annonce une plage : il rendait rouge sur une plage propre, à cause de
  # secrets antérieurs déjà publiés. Un contrôle bloquant qui crie pour autre chose
  # que ce qu'il annonce s'apprend par cœur, puis se contourne. Mesuré le 23/08/2026
  # sur origin/main..dev — gitleaks disait « no leaks found », le rapport disait
  # « secret détecté ».
  GL_PORTEE=()
  [ -n "$RANGE" ] && GL_PORTEE=(--log-opts "${PLAGE[*]}")
  if gitleaks detect --source "$ROOT" -c "$ROOT/.gitleaks.toml" \
       "${GL_PORTEE[@]}" --no-banner --redact >/dev/null 2>&1; then
    ok_si_lu "aucun secret${RANGE:+ dans les commits à publier ($RANGE_AFF)}" \
             "aucun commit dans le périmètre — aucun secret n'a été cherché"
  else
    warn "secret détecté — détail : gitleaks detect${RANGE:+ --log-opts \"$RANGE\"} -v"
  fi
fi

# ── 2. Données personnelles dans le contenu ────────────────────────────────
echo
if [ "$PAR_CIBLES" = "1" ]; then
  if [ "$MODE" = "staged" ]; then
    echo "2. Données personnelles — contenu indexé"
  else
    echo "2. Données personnelles — contenu sur le disque"
  fi
  C2=0
  EXAMINES=0
  for f in "${CIBLES[@]}"; do
    # L'exclusion se dit, comme le saut d'un binaire : une cible qui quitte le
    # compte en silence ne se distingue pas d'une cible lue et propre.
    if exclu "$f"; then
      echo "       ↷ $f — écarté par l'allowlist"
      continue
    fi
    # Un fichier qu'on ne peut pas ouvrir n'est pas un fichier propre. Sans ce
    # test, une cible illisible tombait dans le `continue` du binaire et
    # rejoignait le compte des examinés sans avoir été lue une seule fois.
    if ! lisible "$f"; then
      warn "$f — illisible, NON audité"
      C2=1
      continue
    fi
    # Binaire : le grep n'a pas de sens. Le saut se dit — un fichier qui
    # disparaît du compte sans être nommé ne se distingue pas d'un fichier lu et
    # propre.
    #
    # ⚠️ Le renvoi vers le contrôle 3 était donné sans condition, et il était
    # faux pour tout le reste : ce contrôle filtre par extension, et ne
    # regarderait jamais un `.bin` ou un `.dat`. Le lecteur croyait une surface
    # couverte alors qu'aucun étage ne la lit.
    if binaire "$f"; then
      case "${f,,}" in
        *.png|*.jpg|*.jpeg|*.webp|*.tif|*.tiff|*.pdf|*.docx|*.xlsx|*.odt)
          echo "       ↷ $f — binaire, contenu non grepé (métadonnées : contrôle 3)" ;;
        *)
          echo "       ↷ $f — binaire, contenu non grepé, et aucun autre étage ne le lit" ;;
      esac
      continue
    fi
    EXAMINES=$((EXAMINES + 1))
    if [[ " ${FICHIERS_AUDIT[*]} " == *" $f "* ]]; then
      l=$(contenu "$f" | grep -nE -e "$CHIFFRES" | cut -d: -f1 | paste -sd, -)
      [ -n "$l" ] && { warn "$f — suite de cinq chiffres citée, ligne(s) $l"; C2=1; }
    fi
    for m in "${MOTIFS[@]}"; do
      if cherche "$m" < <(contenu "$f"); then
        warn "$f — contient « $m »"
        contenu "$f" | grep -in -e "$m" | head -2 | sed 's/^/       /'
        C2=1
        break
      fi
    done
  done
  # Le compte est celui des lectures réussies, jamais celui de la liste. Et zéro
  # lecture n'est pas un audit réussi : c'est un audit sans objet, qui doit se
  # lire comme tel plutôt que sous la même coche verte qu'une passe complète.
  if [ "$C2" = "0" ]; then
    if [ "$EXAMINES" = "0" ]; then
      note "aucun fichier lu — toutes les cibles ont été écartées ou sont binaires"
      SANS_OBJET=1
    else
      ok "aucun motif dans les $EXAMINES fichier(s) réellement lus"
    fi
  fi
else
  # On scanne TOUS les commits, pas le HEAD : corriger un fichier ne retire
  # pas ce qu'il contenait hier. C'est ce qui distingue ce contrôle de gitleaks.
  # 🔑 Sur une plage, on borne aussi les CHEMINS, pas seulement les commits.
  #
  # `git grep <rev>` lit l'arbre ENTIER de ce commit, y compris les fichiers qu'il
  # n'a pas touchés. Un motif présent depuis des semaines dans un fichier hérité
  # rougissait donc sur tout envoi, indéfiniment — mesuré le 11/09/2026 sur un nom
  # que `.gitleaks.toml` portait depuis le 26/08 : aucune plage ne pouvait plus
  # passer. On restreint aux chemins que ces commits modifient.
  #
  # La propriété du contrôle est préservée : on lit toujours le CONTENU à chaque
  # commit, pas au HEAD, donc un fichier sali puis nettoyé dans la même série est
  # toujours attrapé. Ce qui disparaît, c'est seulement l'héritage qu'on ne
  # publie pas. L'audit complet, lui, lit tout, sans restriction de chemin.
  CHEMINS=()
  POINTE=""
  BASE=""
  CHEMINS_SOMMET=()
  if [ -n "$RANGE" ]; then
    echo "2. Données personnelles — contenu des commits à publier ($RANGE_AFF)"
    mapfile -t REVS < <(git -C "$ROOT" rev-list "${PLAGE[@]}")
    # ⚠️ `--diff-merges=first-parent` n'est pas un détail : sans lui, `git log`
    # ne montre AUCUN fichier pour un commit de fusion. Un envoi qui ne contient
    # qu'une fusion — le cas de toute branche qui rattrape `dev` — rendait alors
    # une liste de chemins vide, donc un vert qui ne reposait sur rien, et un
    # motif introduit par une résolution de conflit y serait passé invisible.
    mapfile -t CHEMINS < <(git -C "$ROOT" log "${PLAGE[@]}" --diff-merges=first-parent \
                             --name-only --format='' | sort -u | grep . || true)
    # 🔑 Borner les chemins ne suffit pas : on ne compte que les versions qu'un
    # commit de la plage INTRODUIT (hors_herite). Une fusion de `dev` met dans
    # CHEMINS un fichier que `dev` vient de nettoyer, et l'arbre des commits non
    # publiés, partis d'avant le nettoyage, porte encore l'ancienne version, qu'ils
    # n'ont pas écrite. Mesuré le 04/10/2026 : deux envois bloqués ainsi. Écarter
    # plutôt « ce que le distant a déjà vu » laissait passer un revert qui
    # ressuscite une fuite nettoyée : c'est l'introduction qui compte, pas la
    # nouveauté de la version.
    #
    # 🔑 Le SOMMET de la plage est lu en plus, sans acceptation ni hors_herite,
    # sur ce que l'envoi change à sa cible : les chemins qui diffèrent entre la
    # base de la plage (la pointe que la forge donne au pre-push) et son sommet.
    # Une version peut revenir à la pointe sans qu'aucun commit de la plage ne
    # l'introduise : fusion qui garde l'ancienne version d'une branche publiée
    # avant le nettoyage, dans un sens ou dans l'autre, version acceptée remise
    # en place. Elle y est lue, sauf si origin/dev la porte déjà au même chemin
    # (hors_courant). Le cas du 04/10 n'y rougit pas : la pointe porte la version
    # nettoyée.
    POINTE=$(git -C "$ROOT" rev-parse -q --verify "${RANGE##*..}^{commit}" || true)
    [ -z "${RANGE##*..}" ] && POINTE=$(git -C "$ROOT" rev-parse -q --verify HEAD || true)
    case "$RANGE" in *..*) BASE=$(git -C "$ROOT" rev-parse -q --verify "${RANGE%%..*}^{commit}" || true) ;; esac
    if [ -n "$POINTE" ] && [ -n "$BASE" ]; then
      mapfile -t CHEMINS_SOMMET < <(git -C "$ROOT" -c core.quotepath=false diff --name-only \
                                      "$BASE" "$POINTE" | grep . || true)
    else
      CHEMINS_SOMMET=("${CHEMINS[@]}")
    fi
  else
    echo "2. Données personnelles — contenu de l'historique complet"
    mapfile -t REVS < <(git -C "$ROOT" rev-list --all)
  fi
  # Une plage vide ne se mesure pas : le dire, plutôt que rendre un vert que
  # rien ne distingue d'un vert obtenu sur des commits réellement lus.
  if [ "${#REVS[@]}" = "0" ]; then
    note "aucun commit dans le périmètre — aucun contenu n'a été lu"
    # `SANS_OBJET` se pose ici et pas seulement dans la garde de `--range` :
    # cette branche se traverse aussi sans plage, quand le dépôt n'a encore
    # aucun commit. Sans cette ligne le verdict final restait « Rien à
    # signaler » sur un audit qui n'avait pas lu un seul commit.
    SANS_OBJET=1
    REVS=()
  fi
  C2=0
  for m in "${MOTIFS[@]}"; do
    [ "${#REVS[@]}" = "0" ] && break
    if [ "${#CHEMINS[@]}" != "0" ]; then
      hits=$(git -C "$ROOT" grep -Iil -e "$m" "${REVS[@]}" -- "${CHEMINS[@]}" | hors_historique_accepte | hors_herite | cut -d: -f2- | sort -u)
    else
      hits=$(git -C "$ROOT" grep -Iil -e "$m" "${REVS[@]}" | hors_historique_accepte | cut -d: -f2- | sort -u)
    fi
    rc=${PIPESTATUS[0]}
    if [ "$rc" -gt 1 ]; then
      echo
      red "✗ Motif inutilisable : « $m » — git grep sort en $rc."
      echo "  Un motif que git grep refuse ne protège rien. Corrige $PATTERNS." >&2
      exit 2
    fi
    if [ -n "$POINTE" ] && [ "${#CHEMINS_SOMMET[@]}" != "0" ]; then
      sommet=$(git -C "$ROOT" grep -Iil -e "$m" "$POINTE" -- "${CHEMINS_SOMMET[@]}" | hors_courant | cut -d: -f2-)
      hits=$(printf '%s\n%s\n' "$hits" "$sommet" | grep . | sort -u || true)
    fi
    [ -z "$hits" ] && continue
    reste=""
    while IFS= read -r f; do
      [ -z "$f" ] && continue
      exclu "$f" || reste="${reste}${f}"$'\n'
    done <<< "$hits"
    n=$(printf '%s' "$reste" | grep -c . || true)
    [ "${n:-0}" != "0" ] && { warn "« $m » — $n fichier(s)"; C2=1; }
  done
  if [ "${#REVS[@]}" != "0" ]; then
    hits=$(git -C "$ROOT" grep -Il -E -e "$CHIFFRES" "${REVS[@]}" -- "${FICHIERS_AUDIT[@]}" | hors_historique_accepte | hors_herite | cut -d: -f2- | sort -u)
    # Même lecture du sommet que pour les motifs, sur ceux de ces deux fichiers que l'envoi change.
    if [ -n "$POINTE" ] && [ "${#CHEMINS_SOMMET[@]}" != "0" ]; then
      sommet=$(git -C "$ROOT" grep -Il -E -e "$CHIFFRES" "$POINTE" -- "${FICHIERS_AUDIT[@]}" | hors_courant | cut -d: -f2- \
                 | grep -Fx -f <(printf '%s\n' "${CHEMINS_SOMMET[@]}") || true)
      hits=$(printf '%s\n%s\n' "$hits" "$sommet" | grep . | sort -u || true)
    fi
    while IFS= read -r f; do
      [ -n "$f" ] && { warn "$f — suite de cinq chiffres citée dans une version du périmètre"; C2=1; }
    done <<< "$hits"
  fi
  # Muet si la plage est vide : le « rien n'a été lu » plus haut suffit, et
  # deux verts de suite dont l'un affirme plus que l'autre finissent mal lus.
  [ "$C2" = "0" ] && [ "${#REVS[@]}" != "0" ] && ok "aucun motif dans le contenu"
fi

# ── 3. Métadonnées des binaires ────────────────────────────────────────────
# Un PNG porte parfois un nom d'utilisateur ou des coordonnées GPS. Un DOCX
# porte un auteur et une société. Aucun scanner de secrets ne les lit.
echo
echo "3. Métadonnées des fichiers binaires"
if ! command -v exiftool >/dev/null 2>&1; then
  warn "exiftool absent — sudo apt install libimage-exiftool-perl"
else
  if [ "$PAR_CIBLES" = "1" ]; then
    mapfile -t BINS < <(printf '%s\n' "${CIBLES[@]}" | grep -iE '\.(png|jpe?g|webp|tiff?|pdf|docx|xlsx|odt)$' || true)
  else
    mapfile -t BINS < <(git -C "$ROOT" ls-files -- \
      '*.png' '*.jpg' '*.jpeg' '*.webp' '*.tif' '*.tiff' \
      '*.pdf' '*.docx' '*.xlsx' '*.odt' 2>/dev/null)
  fi
  # `ls-files` ne voit que le HEAD. Un binaire retiré il y a six mois garde ses
  # métadonnées dans l'historique, et c'est justement là que dorment les
  # captures d'écran et les documents de travail. En mode complet on parcourt
  # donc les blobs de l'historique, dédoublonnés, extraits en temporaire.
  TMPMETA=""
  if [ "$PAR_CIBLES" = "0" ]; then
    # ⚠️ Un `mktemp -d` dont on ne lit pas le résultat rendait cet étage
    # SILENCIEUSEMENT vert : `TMPMETA` vide faisait prendre la branche qui lit
    # les fichiers du sommet, alors que `BINS` porte des « blob<TAB>chemin » —
    # chaque entrée tombait sur le `continue`, et l'étage annonçait « aucune
    # métadonnée identifiante » sans avoir ouvert un seul fichier. Mesuré au
    # banc avec un TMPDIR inexistant : code 0 et la coche verte.
    if ! TMPMETA=$(mktemp -d 2>/dev/null) || [ ! -d "$TMPMETA" ]; then
      red "✗ Répertoire temporaire impossible à créer (TMPDIR=${TMPDIR:-/tmp})."
      echo "  Cet étage extrait les binaires de l'historique : sans temporaire" >&2
      echo "  il ne lit rien, donc il ne conclut pas." >&2
      exit 2
    fi
    trap 'rm -rf "$TMPMETA"' EXIT
    mapfile -t BINS < <(
      git -C "$ROOT" rev-list --objects --all 2>/dev/null \
        | awk 'NF>=2 {sha=$1; $1=""; sub(/^ /,""); print sha"\t"$0}' \
        | grep -iE '\.(png|jpe?g|webp|tiff?|pdf|docx|xlsx|odt)$' \
        | sort -u -t$'\t' -k1,1)
  fi
  META=""
  for f in "${BINS[@]:-}"; do
    [ -n "${f:-}" ] || continue
    if [ -n "$TMPMETA" ]; then
      blob="${f%%$'\t'*}"; chemin="${f#*$'\t'}"
      exclu "$chemin" && continue
      cible="$TMPMETA/${blob}.${chemin##*.}"
      git -C "$ROOT" cat-file blob "$blob" > "$cible" 2>/dev/null || continue
      f="$chemin"
    else
      # L'allowlist vaut dans les DEUX branches. Elle n'était honorée que pour
      # l'historique : en `--staged`, le mode du `pre-commit`, une exception
      # qualifiée était ignorée, donc un faux positif déjà jugé bloquait chaque
      # commit et sauter les crochets devenait la seule issue.
      exclu "$f" && continue
      [ -f "$ROOT/$f" ] || continue
      cible="$ROOT/$f"
    fi
    # `Title`, `Description`, `ImageDescription`, `Keywords` et `Make` sont
    # rendues par l'outil sans aucun filtre, et `Description` est le champ où une
    # suite bureautique ou un appareil écrivent un commentaire d'auteur.
    brut=$(exiftool -s -S -Artist -Creator -Author -LastModifiedBy -Company \
             -Software -Comment -UserComment -XPAuthor -Copyright \
             -GPSPosition -HostComputer -OwnerName -SerialNumber \
             -Title -Description -ImageDescription -Keywords -Make \
             "$cible" 2>/dev/null | grep -v '^$' || true)
    while IFS= read -r ligne; do
      [ -z "$ligne" ] && continue
      suspecte "$ligne" && META="${META}  $f : ${ligne}"$'\n'
    done <<< "$brut"
  done
  if [ -n "$META" ]; then
    warn "métadonnées identifiantes :"
    printf '%s' "$META" | sed 's/^/     /'
    echo "       Purge : exiftool -all= <fichier>"
  else
    ok "aucune métadonnée identifiante"
  fi
fi

# ── 4 et 5 : historique seulement ──────────────────────────────────────────
if [ "$PAR_CIBLES" = "0" ]; then
  echo
  if [ -n "$RANGE" ]; then
    echo "4. Messages de commit à publier ($RANGE_AFF)"
    MESSAGES=$(git -C "$ROOT" log "${PLAGE[@]}" -z --format='%H%n%s%n%b' | messages_hors_acceptes)
  else
    echo "4. Messages de commit (sujets et corps)"
    MESSAGES=$(git -C "$ROOT" log --all -z --format='%H%n%s%n%b' | messages_hors_acceptes)
  fi
  C4=0
  for m in "${MOTIFS[@]}"; do
    n=$(printf '%s' "$MESSAGES" | grep -ic -e "$m"); rc=$?
    if [ "$rc" -gt 1 ]; then
      echo
      red "✗ Motif inutilisable : « $m » — grep sort en $rc."
      echo "  Un motif que grep refuse ne protège rien. Corrige $PATTERNS." >&2
      exit 2
    fi
    if [ "${n:-0}" != "0" ]; then
      warn "« $m » — $n ligne(s)"
      C4=1
      [ "$VERBOSE" = "1" ] && printf '%s' "$MESSAGES" | grep -i -e "$m" | head -3 | sed 's/^/       /'
    fi
  done
  # Les motifs ci-dessus cherchent des données NOMINATIVES. Un secret, lui,
  # n'a aucune forme reconnaissable — sauf sa longueur. Le 17/04/2026, un jeton
  # de 32 hex est parti dans un sujet de commit ; il y est resté quatre mois,
  # actif sur le serveur, pendant que gitleaks rendait vert : il lit les
  # patchs, jamais les messages. Personne ne regardait cette surface.
  #
  # Une chaîne hexadécimale d'au moins 32 caractères est soit un identifiant
  # d'objet git — parfaitement légitime dans un message — soit un secret. Git
  # sait dire lequel : on lui demande.
  #
  # ⚠️ Les longueurs étaient 32 et 64 EXACTEMENT : 33, 36, 40, 48, 65 et au-delà
  # passaient, et 40 est la largeur d'une clé d'API courante autant que celle
  # d'un SHA-1. L'extension ne coûte rien ici, et c'est mesuré : sur les
  # messages de tout le dépôt, les 1 492 chaînes distinctes de 40 caractères
  # sont toutes des objets git, donc déjà écartées par la question ci-dessous.
  while read -r cand; do
    [ -z "$cand" ] && continue
    git -C "$ROOT" cat-file -e "$cand" 2>/dev/null && continue   # objet git connu
    warn "chaîne de ${#cand} caractères hexadécimaux dans un message, inconnue de git"
    echo "       ${cand:0:6}… — si c'est un secret, il est publié : tourne-le."
    echo "       Le message ne se corrige que par réécriture d'historique."
    C4=1
  done < <(printf '%s' "$MESSAGES" | grep -ioE '\b[0-9a-f]{32,}\b' | sort -u)

  [ "$C4" = "0" ] && ok_si_lu "aucun motif ni secret dans les messages" \
                              "aucun commit dans le périmètre — aucun message n'a été lu"

  # Le filtre le plus utile de tous : c'est là que dorment les documents de
  # travail, briefs privés et captures qu'on a « rangés » d'un git rm.
  echo
  # Le périmètre de ce contrôle suit --range comme les contrôles 2 et 4. Sans
  # lui, le pre-push rougissait sur des blobs publiés depuis des mois, qu'aucun
  # envoi ne peut ni aggraver ni corriger : il bloquait TOUT jusqu'à la
  # réécriture de l'historique, donc il se contournait — et un garde-fou qu'on
  # contourne par habitude ne garde plus rien. Le commentaire de --range
  # annonçait déjà ce bornage ; le code ne l'appliquait pas (mesuré le 21/08).
  #
  # Borné, il attrape ce qu'un envoi AJOUTE vraiment : un fichier sali puis
  # supprimé dans la même série de commits laisse son blob dans l'historique
  # poussé. L'audit complet, sans --range, continue de voir tout le passé —
  # c'est lui qui sert au chantier de réécriture, et c'est sa place.
  if [ -n "$RANGE" ]; then
    echo "5. Fichiers orphelins supprimés par les commits à publier ($RANGE_AFF)"
    PORTEE=("${PLAGE[@]}")
  else
    echo "5. Fichiers orphelins (dans l'historique, absents du HEAD)"
    PORTEE=(--all)
  fi
  # `ls-files` ne lit que l'index de la branche courante : sur un dépôt à
  # plusieurs branches, un fichier vivant sur `develop` était compté orphelin —
  # et surtout l'inverse, un vrai orphelin passait pour vivant. On compare à
  # l'union de toutes les refs locales, seule définition juste de « encore là ».
  ORPH=$(comm -23 \
    <(git -C "$ROOT" log "${PORTEE[@]}" --diff-filter=D --name-only --format='' | sort -u | grep . ) \
    <(git -C "$ROOT" for-each-ref --format='%(refname)' refs/heads refs/remotes \
        | while IFS= read -r r; do git -C "$ROOT" ls-tree -r --name-only "$r"; done \
        | sort -u) || true)
  ORPH_N=$(printf '%s' "$ORPH" | grep -c . || true)
  C5=0
  # ⚠️ Le compte était pris AVANT l'exclusion et avant le saut des chemins sans
  # blob : il annonçait un nombre d'orphelins « sans motif » dont une part
  # n'avait jamais été ouverte.
  ORPH_LUS=0
  if [ "${ORPH_N:-0}" != "0" ]; then
    while IFS= read -r f; do
      [ -z "$f" ] && continue
      exclu "$f" && continue
      # TOUS les blobs de ce chemin. Un fichier sali, nettoyé, puis supprimé
      # garde son blob sale dans l'historique : `head -1` n'en retenait qu'un,
      # souvent le propre. Et la comparaison porte sur le chemin ENTIER — un
      # `grep -F " brief.md"` non ancré matche « mon brief.md » et fait juger
      # l'orphelin sur le contenu d'un autre fichier.
      mapfile -t BLOBS < <(git -C "$ROOT" rev-list "${PORTEE[@]}" --objects \
        | awk -v p="$f" 'index($0, " ") > 0 && substr($0, index($0, " ") + 1) == p { print $1 }' \
        | sort -u)
      [ ${#BLOBS[@]} -eq 0 ] && continue
      ORPH_LUS=$((ORPH_LUS + 1))
      for blob in "${BLOBS[@]}"; do
        # Sans la redirection, `grep -qI` sort à la première ligne et le
        # `cat-file` prend SIGPIPE : `pipefail` rendait 141, le `|| continue`
        # écartait le blob en silence, et un orphelin de plus de 64 Kio n'était
        # jamais grepé. Mesuré sur ce dépôt : un JSON orphelin de 619 Ko sauté.
        grep -qI . < <(git -C "$ROOT" cat-file -p "$blob" 2>/dev/null) || continue
        for m in "${MOTIFS[@]}"; do
          if cherche "$m" < <(git -C "$ROOT" cat-file -p "$blob" 2>/dev/null); then
            warn "$f — contient « $m » (blob ${blob:0:8})"; C5=1; break 2
          fi
        done
      done
    done <<< "$ORPH"
  fi
  if [ "$ORPH_LUS" = "$ORPH_N" ]; then
    LIBELLE_ORPH="$ORPH_N orphelin(s), aucun ne porte de motif"
  else
    LIBELLE_ORPH="$ORPH_LUS orphelin(s) lu(s) sur $ORPH_N, aucun ne porte de motif"
  fi
  [ "$C5" = "0" ] && ok_si_lu "$LIBELLE_ORPH" \
                              "aucun commit dans le périmètre — aucune suppression n'a été lue"
fi

# ── 6 : le TEXTE des documents, sur tout l'historique ──────────────────────
#
# L'étape 2 lit le contenu avec `git grep -I`, qui saute les binaires par
# construction. L'étape 3 lit les métadonnées, et seulement celles des fichiers
# du HEAD. Entre les deux, un trou : le CORPS d'un document bureautique, dans
# l'historique. Mesuré le 24/08/2026 sur un dépôt privé — deux DOCX y portaient
# un nom de domaine d'infrastructure et un chemin serveur, invisibles aux cinq
# étages. Un « ✓ métadonnées » ne dit rien de ce qui est écrit dans la page.
#
# Dédoublonné par blob : un document présent dans quarante commits s'extrait
# une fois.
# 🔑 **Un document se lit par son TEXTE, dans l'historique ET sur le disque.**
# Un document modifie non commite echappait a tout : l'etage 2 le saute comme
# binaire, l'etage 3 ne lit que ses metadonnees, et celui-ci ne tournait qu'en
# mode complet — donc sur la version COMMITEE. Releve le 10/10/2026 par un
# audit de publication, sur deux whitepapers edites hors commit.
texte_document() {
  python3 -c '
import sys, zipfile, io, re, subprocess
brut = sys.stdin.buffer.read()
try:
    if brut[:4] == b"%PDF":
        p = subprocess.run(["pdftotext", "-", "-"], input=brut,
                           capture_output=True, timeout=30)
        sys.stdout.write(p.stdout.decode("utf-8", "ignore"))
    else:
        z = zipfile.ZipFile(io.BytesIO(brut))
        out = []
        for n in z.namelist():
            if n.endswith(".xml") or n.endswith(".rels"):
                out.append(re.sub(r"<[^>]+>", " ", z.read(n).decode("utf-8", "ignore")))
        sys.stdout.write(" ".join(out))
except Exception:
    pass
' 2>/dev/null || true
}

# Un motif trouve dans le texte d'un document : meme verdict dans les deux modes.
motifs_du_texte() {
  local quoi="$1" texte="$2" m
  if [ -z "$texte" ]; then
    warn "$quoi — texte non extractible, NON controle"
    return 1
  fi
  # `cherche` plutôt que `grep -qi` : l'étage lisait un motif refusé par grep
  # comme « rien trouvé ». Les deux autres étages de motifs l'employaient déjà.
  for m in "${MOTIFS[@]}"; do
    if cherche "$m" <<< "$texte"; then
      warn "$quoi — contient « $m »"
      return 1
    fi
  done
  return 0
}

echo
C6=0
if [ "$PAR_CIBLES" = "1" ]; then
  echo "6. Texte des documents bureautiques (cibles, sur disque)"
  mapfile -t DOCS_C < <(printf '%s\n' "${CIBLES[@]:-}" \
    | grep -iE '\.(docx|odt|pptx|xlsx|pdf)$' || true)
  DOC_N=0
  for chemin in "${DOCS_C[@]:-}"; do
    [ -n "${chemin:-}" ] || continue
    exclu "$chemin" && continue
    # Le fichier peut avoir ete supprime dans l'arbre : son absence n'est pas
    # une fuite, mais elle ne merite pas la coche.
    if [ ! -f "$ROOT/$chemin" ]; then
      warn "$chemin — cible absente du disque, NON controlee"
      C6=1; continue
    fi
    DOC_N=$((DOC_N + 1))
    motifs_du_texte "$chemin" "$(texte_document < "$ROOT/$chemin")" || C6=1
  done
  if [ "$DOC_N" = 0 ] && [ "$C6" = 0 ]; then
    note "aucun document bureautique parmi les cibles"
  elif [ "$C6" = 0 ]; then
    ok "$DOC_N document(s) du disque lu(s), aucun ne porte de motif"
  fi
else
  echo "6. Texte des documents bureautiques (historique complet)"
  # Dedoublonne par blob : un document present dans quarante commits s'extrait
  # une fois.
  DOCS=$(git -C "$ROOT" rev-list --objects "${PORTEE[@]}" 2>/dev/null \
         | awk 'NF>=2 {sha=$1; $1=""; sub(/^ /,""); print sha"\t"$0}' \
         | grep -iE '\.(docx|odt|pptx|xlsx|pdf)$' | sort -u -t$'\t' -k1,1 || true)
  DOC_N=$(printf '%s' "$DOCS" | grep -c . || true)
  if [ "${DOC_N:-0}" = "0" ]; then
    ok "aucun document bureautique dans l'historique"
  else
    # ⚠️ Le compte était pris AVANT l'exclusion : 120 documents annoncés pour
    # 74 réellement lus sur ce dépôt, relevé le 28/11/2026. Le lecteur croyait
    # la surface couverte à un tiers près.
    DOC_LUS=0
    while IFS=$'\t' read -r blob chemin; do
      [ -z "$blob" ] && continue
      exclu "$chemin" && continue
      DOC_LUS=$((DOC_LUS + 1))
      motifs_du_texte "$chemin (blob ${blob:0:8})" \
        "$(git -C "$ROOT" cat-file blob "$blob" 2>/dev/null | texte_document)" || C6=1
    done <<< "$DOCS"
    # 🔑 Les extensions se disent avec le compte : un `.doc`, un `.rtf`, un
    # `.odp` ou un `.epub` portant le motif en clair ne sont pas lus, et le vert
    # ne le laissait pas deviner. Élargir la liste est une refonte de
    # l'extraction, inscrite au registre ; borner la promesse coûte une ligne.
    if [ "$C6" = "0" ]; then
      if [ "$DOC_LUS" = "$DOC_N" ]; then
        ok "$DOC_N document(s) lu(s) (docx odt pptx xlsx pdf), aucun ne porte de motif"
      else
        ok "$DOC_LUS document(s) lu(s) sur $DOC_N (docx odt pptx xlsx pdf), aucun ne porte de motif"
      fi
    fi
  fi
fi

# ── 7 : les surfaces de la forge, hors de git ───────────────────────────────
#
# Un corps de release, un titre, une description de dépôt : du texte libre,
# publié, indexé, et dans AUCUN dépôt. Aucun étage ci-dessus ne peut le voir —
# ils lisent tous des objets git. Mesuré le 24/08/2026 : un corps de release
# nommait un répertoire d'infrastructure, un autre décrivait le métier de
# l'auteur avec assez de précision pour réduire l'ensemble d'anonymat.
#
# Étage réseau : sans `gh` ou sans accès, il le DIT plutôt que de rendre vert.
if [ "$PAR_CIBLES" = "0" ]; then
  echo
  echo "7. Surfaces de la forge (releases, description, topics)"
  # `$DEPOT` est dérivé tout en haut depuis le 02/12/2026 : les exclusions de
  # motifs en ont besoin avant les étages, et deux dérivations du même nom
  # auraient fini par divergir.
  if ! command -v gh >/dev/null 2>&1; then
    note "gh absent — surfaces de la forge NON contrôlées"
    SANS_OBJET=1
  elif [ -z "$DEPOT" ]; then
    note "pas de remote GitHub — cet étage ne s'applique pas ici"
  else
    # ⚠️ `gh api` en échec écrit son JSON d'erreur sur STDOUT. Sans tester le
    # code de retour, l'étage comptait « 13 lignes de texte libre » qui étaient
    # treize lignes de « Not Found » — un vert obtenu sur une erreur. Chaque
    # appel est donc gardé, et un seul échec rend l'étage sans objet.
    # ⚠️ `--paginate`, et ce n'est pas du zèle : sans lui l'API rend sa PREMIÈRE
    # page et rien ne le dit. Mesuré le 28/11/2026 sur ce dépôt — 30 releases
    # rendues sur 64, donc 34 corps de release jamais lus, c'est-à-dire
    # exactement la surface pour laquelle cet étage a été écrit. `per_page=100`
    # borne le nombre de requêtes ; sur `repos/<dépôt>`, qui rend un objet seul
    # et non une liste, les deux options sont sans effet et sans risque.
    LIBRE=""
    APPELS_OK=0
    APPELS_TOTAL=0
    for req in "repos/$DEPOT/releases?per_page=100|.[] | .name, .body, (.assets[]?.name)" \
               "repos/$DEPOT|.description, .homepage, (.topics[]?)" \
               "repos/$DEPOT/issues?state=all&per_page=100|.[] | .title, .body"; do
      chemin="${req%%|*}"; filtre="${req#*|}"
      APPELS_TOTAL=$((APPELS_TOTAL + 1))
      if out=$(gh api --paginate "$chemin" --jq "$filtre" 2>/dev/null); then
        LIBRE="${LIBRE}${out}"$'\n'
        APPELS_OK=$((APPELS_OK + 1))
      fi
    done
    # La garde testait « aucun appel n'a réussi », là où le commentaire ci-dessus
    # promet « un seul échec rend l'étage sans objet ». Avec deux réussites sur
    # trois, l'étage rendait sa coche verte sans avoir lu la description, les
    # sujets ou les tickets — et rien ne le disait. Le code suit sa promesse.
    if [ "$APPELS_OK" = "0" ]; then
      LIBRE=""
    elif [ "$APPELS_OK" -lt "$APPELS_TOTAL" ]; then
      note "$((APPELS_TOTAL - APPELS_OK)) interrogation(s) de la forge sur $APPELS_TOTAL en échec — surfaces partiellement lues"
      SANS_OBJET=1
    fi
    if [ -z "$LIBRE" ]; then
      note "aucun texte libre récupéré — vérifie l'accès réseau et gh auth"
      SANS_OBJET=1
    else
      C7=0
      # `cherche` et non `grep -qi` en bout de tube : `$LIBRE` dépasse la
      # capacité d'un tube dès que la forge a quelques releases — 100 467 octets
      # sur ce dépôt, mesuré le 26/11/2026 — et un motif situé dans ses premiers
      # 64 Kio y était perdu. C'est-à-dire dans les releases et la description,
      # ce pour quoi cet étage existe.
      for m in "${MOTIFS[@]}"; do
        if cherche "$m" <<< "$LIBRE"; then
          warn "« $m » dans une release, une issue ou la description de $DEPOT"
          warn "  → ces textes s'éditent sans réécriture : gh release edit / gh repo edit"
          C7=1
        fi
      done
      # 🔑 Ce que ce vert NE couvre pas se dit avec lui. Les surfaces lues sont
      # les releases, la description, la page d'accueil, les sujets et les
      # titres et corps de ticket. Restent dehors, et aucun autre étage ne les
      # lit : les commentaires de ticket, de demande de fusion et de revue, le
      # wiki et les discussions. Mesuré le 04/12/2026 sur ce dépôt — wiki et
      # discussions activés, 0 commentaire de ticket, 0 commentaire de revue —
      # donc la surface est ouverte et vide : la fermer coûte moins que de
      # l'auditer, et c'est une décision de vitrine, inscrite au registre.
      if [ "$C7" = "0" ]; then
        ok "$(printf '%s' "$LIBRE" | grep -c .) ligne(s) de texte libre, aucun motif"
        echo "       ↷ non lus : commentaires (ticket, fusion, revue), wiki, discussions"
      fi
    fi
  fi
fi

# ── Verdict ─────────────────────────────────────────────────────────────────
echo
if [ "$FOUND" = "0" ] && [ "$SANS_OBJET" = "0" ]; then
  printf '\033[32m✓ Rien à signaler.\033[0m\n'
  exit 0
fi
if [ "$FOUND" = "0" ]; then
  printf '\033[33m• Audit sans objet — aucun contenu n'"'"'a été lu.\033[0m\n'
  if [ "${PLAGE_VIDE:-0}" = "1" ]; then
    echo "  La plage « $RANGE » ne contient aucun commit : rien n'a été audité."
    echo "  Ce n'est pas un dépôt propre, c'est un périmètre vide — vérifie la"
    echo "  plage avant de conclure quoi que ce soit de cette passe."
  else
    echo "  Les coches ci-dessus ne portent sur rien : vérifie les lignes ↷ et, si"
    echo "  une entrée d'allowlist écarte plus large que sa raison, resserre-la."
  fi
  exit 0
fi
red "✗ Audit en échec — voir ci-dessus."
echo
if [ "$MODE" = "worktree" ]; then
  echo "  Rien n'est indexé ni commité : corrige le fichier, c'est tout."
  echo "  C'est le moment le moins cher de toute la chaîne."
elif [ "$MODE" = "staged" ]; then
  echo "  Rien n'est encore commité : corrige le fichier et refais git add."
  echo "  ⚠ --staged lit l'index : après correction, refais git add."
elif [ -n "$RANGE" ] && { [ "${C2:-0}" = "1" ] || [ "${C4:-0}" = "1" ]; }; then
  echo "  Introduit par un commit de l'envoi (revert et cherry-pick compris) :"
  echo "  corrige-le dans ce commit (git commit --amend, ou un rebase), puis renvoie."
  echo "  Rien n'est encore publié, pas besoin de git-filter-repo."
  echo "  Présent au sommet d'un fichier que l'envoi change : corrige-le au sommet —"
  echo "  l'acceptation n'y vaut pas, une version acceptée qui revient compte."
  echo "  Si la ligne vient de l'historique déjà publié, ses versions passées y"
  echo "  restent : à accepter dans scripts/opsec-historique-accepte.txt, ou à réécrire."
else
  echo "  Un motif trouvé dans le CONTENU ou les MESSAGES ne se corrige pas"
  echo "  au HEAD : il faut réécrire l'historique (git-filter-repo), re-signer"
  echo "  les tags et demander à GitHub de collecter les objets orphelins."
  echo "  Si la décision est de ne pas le réécrire, ajoute l'empreinte de chaque"
  echo "  version publiée — ou de chaque commit — à scripts/opsec-historique-accepte.txt."
fi
echo "  Si c'est un faux positif, ajoute-le à scripts/opsec-allowlist.txt"
echo "  AVEC sa raison — une exclusion sans justification est une dette."
exit 1
