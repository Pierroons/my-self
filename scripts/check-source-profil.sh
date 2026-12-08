#!/bin/bash
# Le profil Argon2id du navigateur dit-il encore d'où il vient ?
#
# 🔑 **Pourquoi ce contrôle existe.** Trois profils Argon2id coexistent dans ce
# dépôt, et deux d'entre eux partagent leur mémoire :
#
#   navigateur   t=3, m=64 Mio, p=1   source : SelfDataGuard (`Primitives`)
#   serveur      t=4, m=64 Mio, p=2   source : SelfRecover (`Hashing::ARGON2`)
#   disque LUKS  t=3, m=64 Mio, p=4   source : SelfRecover-LUKS
#
# La valeur du navigateur est DÉFINIE par SelfDataGuard ; `client/sr-kdf.js` la
# reprend sans la définir, et `sanity_couplage_dataguard.php` tient l'égalité des
# valeurs partagées. Mais rien ne tenait la PHRASE qui nomme le propriétaire.
#
# Ce script ne juge que cette phrase ; les nombres ont leur garde ailleurs. Ceux du
# disque LUKS : le vecteur de référence que publie `INSTALL.md` de SelfRecover-LUKS,
# que `self-security/selfrecover-luks/tests/test_preuve_binaire_boot.sh` fait rendre
# au dérivateur C du démarrage et au Python de l'enrôlement — un t, un m ou un p
# changé d'un seul côté le fait rougir.
#
# Le 7 octobre 2026, `demo/lab/README.md` annonçait « Argon2id (m=64 Mo, t=4, p=2)
# pour tout » : vrai des seules empreintes serveur. Le 10 octobre, la page security
# du laboratoire annonçait encore « 64 Mio, le profil de SelfRecover » pour le
# chiffrement du navigateur, et les deux whitepapers disaient ce profil « écrit
# dans la bibliothèque » sans nommer laquelle. Le chiffre juste, la source fausse,
# à trois jours d'une campagne red team. Aucun banc, aucun des quatorze contrôles,
# aucun des vingt-sept canaris n'a rougi : ils tiennent l'égalité des nombres entre
# deux langages, pas la vérité de la phrase qui les attribue.
#
# ⚠️ **Ce que ça coûte quand c'est faux.** Un chercheur qui calibre son coût
# d'attaque sur `t=4, p=2` vise une porte qui n'existe pas ; et qui veut vérifier
# le profil va le chercher dans SelfRecover, où il n'est pas défini.
#
# 🔑 **Deux volets, et pourquoi pas un seul.** Une première version exigeait de
# TOUTE phrase énonçant ce profil qu'elle nomme sa source. Mesuré sur le dépôt :
# douze signalements, dont neuf faux — la section « pourquoi HMAC et pas Argon2 »
# d'un README, une règle de lissage nginx, un commentaire sur le coût d'une attaque
# Sybil. Juger toute prose automatiquement produit du bruit, et un contrôle qui
# crie partout cesse d'être lu. D'où deux volets étroits : une erreur **nommée**
# qui ne doit pas revenir, et une liste **explicite** de porteurs qui doivent dire
# la source — le motif de `check-versions.sh`, qui tient ses porteurs par une liste
# plutôt que par une heuristique.
#
# Usage  : bash scripts/check-source-profil.sh
# Sortie : 0 si aucune attribution fautive et si chaque porteur déclaré dit sa
#          source, 1 sinon.
set -uo pipefail
cd "$(git rev-parse --show-toplevel)" || exit 1

echec=0
ok() { printf '  \033[32m✓\033[0m %s\n' "$*"; }
ko() { printf '  \033[31m✗\033[0m %s\n' "$*"; echec=1; }

# ---------------------------------------------------------------------------
# 1. L'attribution fautive, nommée. Ces formulations attribuent à SelfRecover
#    seul un profil qu'il ne définit pas. Elles ont toutes été écrites pour de
#    bon : les deux premières sur la page security du laboratoire, les deux
#    suivantes dans les whitepapers.
#
# ⚠️ Le motif cherche la formulation, pas le voisinage d'un chiffre : « le profil
#    de SelfRecover » est faux partout où il désigne la dérivation du navigateur,
#    et il n'a aucun autre emploi légitime dans ce dépôt — SelfRecover a un profil,
#    celui de `Hashing::ARGON2`, que ses porteurs nomment par sa constante.
printf '\n▸ 1. Attributions fautives du profil du navigateur\n\n'

# ⚠️ « écrit dans la bibliothèque » a été essayé ici, puis retiré : la phrase est
#    légitime ailleurs — un jalon de `README.fr.md` dit « Argon2id écrit dans la
#    bibliothèque » pour signifier « dans la bibliothèque, pas dans la démo », et
#    nomme `client/sr-kdf.js` juste après. Les whitepapers, où elle servait bien
#    d'attribution, sont tenus par le volet 2 : ils sont porteurs déclarés.
FAUTIFS=(
    'le profil de SelfRecover'
    'the SelfRecover profile'
    'profil SelfRecover'
)
# 🔑 Lu sur le DISQUE, pas dans l'index. `git grep` aurait été plus court, mais il
#    lit ce qui est indexé : un fichier modifié et non ajouté lui est invisible.
#    C'est la limite que `check-profil-unique.sh` porte et que son en-tête
#    signale ; ici elle rendrait le canari muet — il plante dans un fichier, pas
#    dans l'index — et ferait passer un envoi dont l'arbre de travail est fautif.
#    `git ls-files` donne le périmètre, `grep` lit le contenu réel.
# ⚠️ `*.html` est entré dans les trois volets le 18/11/2026 : `web/` était hors
#    de portée des deux recherches ET de la liste de porteurs, et c'est là que la
#    faute s'est produite — `web/selfrecover.fr/comprendre/index.html` attribuait
#    le profil à `client/sr-kdf.js` pendant que ce contrôle rendait vert. Un
#    contrôle juste qui ne regarde pas la surface servie ne mesure rien de ce qui
#    est publié. Mesuré avant l'ajout : 18 fichiers HTML suivis, aucune
#    formulation fautive, aucune mémoire en unité décimale.
trouve_fautif=0
for motif in "${FAUTIFS[@]}"; do
    lignes=$(git ls-files -z -- '*.php' '*.md' '*.js' '*.txt' '*.html' \
             | xargs -0 -r grep -nF "$motif" /dev/null 2>/dev/null \
             | grep -v '^scripts/check-source-profil.sh:')
    if [ -n "$lignes" ]; then
        while IFS= read -r l; do
            [ -n "$l" ] || continue
            trouve_fautif=1
            ko "$(printf '%s' "$l" | cut -d: -f1,2) — « $motif »"
        done <<< "$lignes"
    fi
done
[ "$trouve_fautif" -eq 0 ] && ok "aucune des ${#FAUTIFS[@]} formulations fautives connues"

# ---------------------------------------------------------------------------
# 2. Les porteurs qui DOIVENT nommer la source.
#
# Chacun décrit le chiffrement du navigateur à un lecteur — un chercheur, un
# auditeur, un intégrateur — et chacun a porté l'erreur ou son voisinage. La liste
# est explicite exprès : une heuristique sur la prose rendait neuf faux sur douze.
#
# ⚠️ Un porteur retiré de cette liste doit l'être pour une raison écrite. Un
# porteur dont le fichier disparaît fait échouer ce contrôle au lieu de le rendre
# muet : un contrôle qui perd sa cible en silence est le défaut qu'il mesure.
PORTEURS=(
    'demo/lab/lang/fr.php'
    'demo/lab/lang/en.php'
    'demo/lab/README.md'
    'demo/lab/docs/PENTEST-MISSION-ctf.md'
    'bi-self/selfrecover/docs/whitepaper-fr.md'
    'bi-self/selfrecover/docs/whitepaper-en.md'
    # Ajoutés par la conv Recover le 10/10 à 14:30, après c3455f6 : leur cellule du
    # tableau des rôles disait « Argon2id, 64 Mio » sans `t`, sans `p` et sans source,
    # donc elle attribuait par le contexte ce qu'elle n'affirmait pas. Éprouvé au canari :
    # l'énoncé d'avant replanté, ce contrôle rend 1.
    'bi-self/selfrecover/README.fr.md'
    'bi-self/selfrecover/README.md'
    # Ajoutée par la conv Projet perso le 18/11/2026 : cette page décrit le profil
    # du navigateur à un lecteur public, et elle l'attribuait à `client/sr-kdf.js`
    # — la faute même que ce contrôle nomme. Éprouvé au canari : l'attribution
    # d'avant replantée, ce contrôle rend 1.
    'web/selfrecover.fr/comprendre/index.html'
)
printf '\n▸ 2. Porteurs déclarés : chaque énoncé nomme-t-il SelfDataGuard ?\n\n'

for f in "${PORTEURS[@]}"; do
    if [ ! -r "$f" ]; then
        ko "$f — porteur déclaré introuvable : la liste de ce contrôle est périmée"
        continue
    fi
    resultat=$(FICHIER="$f" python3 -I - <<'PY'
import os, re

f = os.environ['FICHIER']
texte = open(f, encoding='utf-8', errors='replace').read()

# L'énoncé se juge dans sa fenêtre, pas dans son fichier. C'est la leçon du
# 10 octobre : `demo/lab/lang/fr.php` nommait la source à la ligne 62 et portait
# la même valeur sans source à la ligne 171. Une règle par fichier aurait rendu
# vert sur un fichier qui mentait en son milieu.
AMONT, AVAL = 240, 320
ARGON = re.compile(r"Argon2id", re.I)
MEM = re.compile(r"65536|67108864|64\D{0,2}(Mio|MiB|Mo|MB)", re.I)
# Le profil du navigateur, reconnu par son parallélisme : p=1. Le serveur porte
# p=2 ou `threads`, le disque p=4 — chacun a sa propre source, ailleurs.
P1 = re.compile(r"\bp\s*[=:]\s*1\b|parallelism\D{0,12}1\b", re.I)
SRC = re.compile(r"SelfDataGuard|Primitives", re.I)

for m in ARGON.finditer(texte):
    fen = re.sub(r"\s+", " ", texte[max(0, m.start() - AMONT):m.end() + AVAL])
    if not (MEM.search(fen) and P1.search(fen)):
        continue
    ligne = texte.count('\n', 0, m.start()) + 1
    print('%s %d %s' % ('SOURCE' if SRC.search(fen) else 'NUE', ligne, fen[:110]))
PY
    )
    if [ -z "$resultat" ]; then
        # Zéro énoncé dans un porteur déclaré : soit il a cessé de décrire ce
        # profil — alors il sort de la liste, par une décision écrite —, soit le
        # motif ne le voit plus. Les deux demandent un regard.
        ko "$f — aucun énoncé du profil du navigateur trouvé : porteur à retirer de la liste, ou motif à reprendre"
        continue
    fi
    while read -r etat ligne extrait; do
        [ -n "$etat" ] || continue
        case "$etat" in
            SOURCE) ok "$f:$ligne" ;;
            NUE)    ko "$f:$ligne — énoncé sans source : $extrait" ;;
        esac
    done <<< "$resultat"
done

# ---------------------------------------------------------------------------
# 3. L'unité de la mémoire. `memory_cost` se compte en Kio : 65536 Kio valent
#    64 Mio, soit 67,1 Mo. Annoncer des Mo sous-estime le coût de 5 %, et `MB`
#    est doublement faux puisqu'il est décimal.
#
# 🔑 Ce volet existe parce qu'AUCUNE recherche ordinaire ne trouve ces lignes.
#    Dans un catalogue de langue le nombre n'est pas dans le fichier — c'est un
#    `%3$d` — et l'unité est collée par `&nbsp;`, que `[[:space:]]` ne matche
#    pas : ni « 64 Mo », ni « 64 », ni un `64.{0,8}(Mo|MB)` tolérant ne les
#    atteignent. Il faut chercher l'unité SANS le nombre. Constat de la conv
#    Recover, 10/10/2026 ; deux des quatre lignes étaient servies en production.
#
# ⚠️ Et le volet 2 ne peut pas les voir, par construction : il ne retient que
#    les énoncés en `p=1`, le profil du navigateur, alors que ces lignes portent
#    le profil serveur. Deux volets, deux propriétés.
printf '\n▸ 3. Unité de la mémoire : Mio / MiB, jamais Mo / MB\n\n'

# `git grep` lit l'index : ni la récursion d'ugrep (qui honore `.gitignore` et
# sauterait les arbres assemblés), ni `xargs` (qui ne sait pas lancer un
# builtin, et rend alors un zéro silencieux — mesuré le 10/10/2026).
# ⚠️ `\b` DEVANT le 64, sinon le motif attrape le « 664 » de « 5 664 Mo » — une
# mémoire de machine, qui n'a rien à voir avec un profil de hachage. Entre deux
# chiffres il n'y a pas de frontière de mot, donc `\b64` ne voit que le 64 qui
# commence un nombre.
mauvaises=$(git grep -nE '(\b64|%[0-9$]*d)(&nbsp;| )(Mo|MB)\b' \
            -- '*.php' '*.md' '*.js' '*.sql' '*.conf' '*.txt' '*.yml' '*.html' 2>/dev/null \
            | grep -vE '^(CHANGELOG\.md|scripts/check-source-profil\.sh):' || true)
if [ -z "$mauvaises" ]; then
    ok "aucune mention de la mémoire en unité décimale"
else
    while IFS= read -r l; do
        [ -n "$l" ] || continue
        ko "$(printf '%s' "$l" | cut -d: -f1,2) — mémoire en Mo/MB : $(printf '%s' "$l" | cut -d: -f3- | cut -c1-70)"
    done <<< "$mauvaises"
fi

# ---------------------------------------------------------------------------
printf '\n'
if [ "$echec" -eq 0 ]; then
    printf '\033[32m✓ aucune attribution fautive, et les %s porteurs déclarés nomment leur source.\033[0m\n\n' "${#PORTEURS[@]}"
    exit 0
fi
printf '\033[31m✗ voir ci-dessus.\033[0m\n'
printf '  Le chiffre peut être juste et la phrase fausse : cette valeur est définie\n'
printf '  par SelfDataGuard, SelfRecover la reprend. Qui veut la vérifier doit\n'
printf '  savoir où regarder.\n\n'
exit 1
