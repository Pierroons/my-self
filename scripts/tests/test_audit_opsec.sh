#!/bin/bash
# Banc de `audit-opsec.sh` — ce qu'il attrape, et surtout ce qu'il laissait
# passer en rendant vert.
#
# 🔑 **Pourquoi ce banc existe.** L'audit tient les trois crochets de publication
# du dépôt. Il n'avait aucun banc versionné : son silence ne se distinguait donc
# pas d'une absence de défaut, et deux faux verts y ont vécu plusieurs mois.
#
#   · un motif que `grep` refuse — crochet non fermé, parenthèse non appairée —
#     passait pour « non trouvé », parce que le `exit 2` de `cherche` était
#     appelé en bout de tube et ne quittait que son sous-shell. Mesuré sur la
#     version d'avant : en `--worktree`, `--staged` et `--message`, un fichier
#     qui portait réellement la fuite rendait « ✓ Rien à signaler » et code 0.
#     Ce sont les trois modes des crochets ;
#   · `grep -q` sort à la première correspondance : au-delà de 64 Kio d'entrée,
#     le producteur du tube prenait SIGPIPE, `pipefail` rendait 141, et le `if`
#     lisait « pas trouvé » pendant que grep avait trouvé ;
#   · un périmètre vide (`--range HEAD..HEAD`) rendait sept coches vertes et un
#     « ✓ Rien à signaler » pour zéro commit lu.
#
# Chaque cas suit la même forme : le défaut redouté, puis un témoin qui prouve
# que l'audit voit encore ce qu'il doit voir. Sans le témoin, un audit cassé
# passerait le banc en n'attrapant plus rien.
#
# Usage : bash scripts/tests/test_audit_opsec.sh
# Sortie : 0 si toutes les propriétés tiennent. Leur nombre se compte à
#          l'exécution — l'écrire ici le ferait mentir au prochain ajout.

set -uo pipefail

ICI="$(cd "$(dirname "$0")" && pwd)"
RACINE="$(cd "$ICI/../.." && pwd)"
# 🔑 Le chemin se surcharge, pour pouvoir rejouer le banc contre une version
# antérieure de l'audit. C'est le seul moyen de vérifier qu'un cas rougit
# vraiment : posé sur du code déjà corrigé, il verdit sans rien prouver.
#   git show HEAD~1:scripts/audit-opsec.sh > /tmp/avant.sh
#   AUDIT_SOUS_TEST=/tmp/avant.sh bash scripts/tests/test_audit_opsec.sh
AUDIT="${AUDIT_SOUS_TEST:-$RACINE/scripts/audit-opsec.sh}"
[ -r "$AUDIT" ] || { echo "audit introuvable : $AUDIT" >&2; exit 1; }
[ -r "$RACINE/.gitleaks.toml" ] || { echo ".gitleaks.toml introuvable" >&2; exit 1; }

# Trois outils externes décident de codes que ce banc compare, et leur absence
# n'invalide pas un cas : elle en inverse le résultat. Sans `gitleaks` ou
# `exiftool`, l'étage concerné rend un `warn`, donc 1 — et les cas qui attendent
# 0 rougissent en accusant un périmètre qui n'a rien fait. Sans `gh`, le verdict
# devient « sans objet » et les assertions de sortie changent de sens. Refuser de
# conclure vaut mieux qu'un rouge qui envoie chercher au mauvais endroit.
#
# 🔑 Chaque outil se LANCE, il ne se cherche pas. `command -v` ne mesure que la
# présence du fichier, et un binaire présent peut refuser de démarrer : mesuré le
# 28/11/2026, sous un `ulimit -v` de 4 Go — le plafond mémoire que nos propres
# règles demandent de mettre devant un banc — `gitleaks` ne démarre pas, parce
# qu'un binaire Go réserve un grand espace d'adressage virtuel. La garde en
# `command -v` laissait alors passer, et **quatre cas rougissaient à tort, dont
# un témoin** : le banc accusait l'audit d'un défaut qu'il n'avait pas. Un faux
# rouge tue une sonde aussi sûrement qu'un faux vert.
for essai in "gitleaks version" "exiftool -ver" "gh --version"; do
  outil="${essai%% *}"
  if ! command -v "$outil" >/dev/null 2>&1; then
    echo "outil absent : $outil — ce banc ne peut pas conclure" >&2; exit 1
  fi
  if ! $essai >/dev/null 2>&1; then
    echo "outil présent mais il ne démarre pas : $essai — ce banc ne peut pas" >&2
    echo "conclure. Cause la plus fréquente : un plafond mémoire (ulimit -v) trop" >&2
    echo "bas pour un binaire Go. Relancer sans plafond, ou l'élargir." >&2
    exit 1
  fi
done

BAC=$(mktemp -d)
trap 'rm -rf "$BAC"' EXIT

echecs=0 reussites=0
ok()  { echo "  ✓ $1"; reussites=$((reussites + 1)); }
nok() { echo "  ✗ $1" >&2; echecs=$((echecs + 1)); }

# Le motif du banc n'a aucun sens hors du banc : le vrai fichier de motifs porte
# des données personnelles, il n'a rien à faire ici — et un dépôt public qui
# listerait les motifs publierait ce qu'ils protègent.
MOTIF_BANC='motif-banc-xyzzy'
# Crochet non fermé : `grep` sort en 2 là-dessus, mesuré. C'est la forme d'un
# nom composé ou d'une raison sociale mal échappée, pas un cas d'école.
MOTIF_CASSE='motif-banc[xyzzy'

# ── Un dépôt jetable, avec un distant local ────────────────────────────────
# Le distant est nécessaire : l'audit borne les plages à ce que le distant ne
# publie pas encore, et sans `origin` ce filtre ne s'applique pas du tout.
W="$BAC/w"
g() { git -C "$W" -c user.name=banc -c user.email=banc@example.org -c commit.gpgsign=false "$@"; }
monte_depot() {
  rm -rf "$W" "$BAC/distant.git"
  git init -q --bare "$BAC/distant.git"
  git init -q -b dev "$W"
  mkdir -p "$W/scripts"
  cp "$AUDIT" "$W/scripts/audit-opsec.sh"
  cp "$RACINE/.gitleaks.toml" "$W/.gitleaks.toml"
  g remote add origin "$BAC/distant.git"
}

# Lance l'audit dans le dépôt jetable et écrit son code dans $RC, sa sortie
# (couleurs retirées) dans $BAC/sortie. Le fichier de motifs se passe par
# l'environnement, jamais par le vrai ~/.config.
RC=0
audit() {
  local pat="$1"; shift
  RC=0
  ( cd "$W" && SELFOPSEC_PATTERNS="$pat" bash scripts/audit-opsec.sh "$@" ) \
    > "$BAC/brut" 2>&1 || RC=$?
  sed 's/\x1b\[[0-9;]*m//g' "$BAC/brut" > "$BAC/sortie"
}
contient() { grep -qF "$1" "$BAC/sortie"; }
# Compte les coches vertes portées par les étages qui suivent `--range`.
# ⚠️ Cette liste s'accroche à la prose de l'audit, donc elle vieillit avec elle :
# toute coche d'un étage qui suit `--range` doit y figurer, y compris celle que
# l'étage 2 rend sur une plage NON vide — sans elle, retirer la garde sur le
# nombre de révisions ferait reverdir l'étage sans que ce banc le voie.
verts_des_etages_de_plage() {
  grep -cE '^  ✓ (aucun secret|aucun commit|aucun motif dans le contenu|aucun motif ni secret dans les messages|[0-9]+ orphelin)' \
    "$BAC/sortie" || true
}

# ════════════════════════════════════════════════════════════════════════════
# A. Un motif que grep refuse doit ARRÊTER l'audit, dans les quatre modes
# ════════════════════════════════════════════════════════════════════════════
# Le fichier audité porte RÉELLEMENT la fuite : c'est ce qui rend le cas coûteux,
# et ce qui interdit de « simplifier » la fixture en un fichier propre.
echo "▸ un motif inutilisable arrête l'audit, et la fuite ne passe pas"

printf '%s\n' "$MOTIF_CASSE" > "$BAC/pat-casse.txt"
printf '%s\n' "$MOTIF_BANC"  > "$BAC/pat-bon.txt"

monte_depot
printf 'une ligne avec %s dedans\n' "$MOTIF_BANC" > "$W/fuite.txt"
g add -A && g commit -q -m "socle du banc" && g push -q origin dev

for mode in --worktree --staged; do
  # --worktree lit le disque, --staged lit l'index : le fichier est donc écrit
  # puis indexé, pour que les deux modes aient quelque chose à lire.
  printf 'une ligne avec %s dedans\n' "$MOTIF_BANC" > "$W/encore.txt"
  g add encore.txt
  audit "$BAC/pat-casse.txt" "$mode"
  if [ "$RC" = "2" ] && ! contient "Rien à signaler"; then
    ok "$mode — code 2, et aucun « Rien à signaler »"
  else
    nok "$mode — code $RC, et la sortie dit « Rien à signaler » : la fuite passe"
  fi
  if contient "motif(s) inutilisable(s)"; then
    ok "$mode — le refus nomme le fichier de motifs, avant la première coche"
  else
    nok "$mode — le refus ne se lit pas dans la sortie"
  fi
  g rm -q -f --cached encore.txt && rm -f "$W/encore.txt"
done

printf 'retire %s de la demo\n' "$MOTIF_BANC" > "$BAC/message.txt"
audit "$BAC/pat-casse.txt" --message "$BAC/message.txt"
if [ "$RC" = "2" ]; then
  ok "--message — code 2 sur un message qui porte la fuite"
else
  nok "--message — code $RC : le commit partirait avec la fuite dans son message"
fi

# ⚠️ Ce cas-ci ne rougit pas sur la version d'avant le correctif, et ce n'est pas
# un défaut du banc : le mode plage était déjà couvert, par une autre garde — le
# `git grep` de l'étage 2 lit son code par `PIPESTATUS` au niveau principal, donc
# son `exit 2` quittait bien le script. Les trois modes atteints étaient les trois
# moins chers, c'est-à-dire ceux des crochets. Le cas reste ici pour la
# non-régression : c'est la seule garde qui tenait, elle doit continuer.
# Témoin positif du mode `--message`, et il manquait : le seul cas ci-dessus
# emploie un motif cassé, donc il sort à la validation sans entrer dans le mode.
# Supprimer le bloc `--message` entier laissait ce banc vert, alors que
# `commit-msg` est la seule lecture des messages de commit de tout le dépôt.
audit "$BAC/pat-bon.txt" --message "$BAC/message.txt"
if [ "$RC" = "1" ] && contient "$MOTIF_BANC"; then
  ok "témoin --message : un message qui porte la fuite est bloqué (code 1)"
else
  nok "témoin --message : la fuite du message passe (code $RC)"
fi
printf '# que des commentaires git\n#\n' > "$BAC/message-vide.txt"
audit "$BAC/pat-bon.txt" --message "$BAC/message-vide.txt"
if [ "$RC" = "0" ] && ! grep -q '^  ✓' "$BAC/sortie"; then
  ok "--message sans contenu — ne bloque pas, et n'annonce aucun succès"
else
  nok "--message sans contenu — code $RC, ou une coche verte sur rien"
fi

audit "$BAC/pat-casse.txt" --range "origin/dev..HEAD"
if [ "$RC" = "2" ]; then
  ok "--range — code 2 (déjà couvert avant le correctif, à ne pas perdre)"
else
  nok "--range — code $RC"
fi

# Témoin : le même audit, avec un motif valide, doit TROUVER la fuite. Sans ce
# témoin, un audit qui refuserait tout passerait les quatre cas ci-dessus.
printf 'une ligne avec %s dedans\n' "$MOTIF_BANC" > "$W/encore.txt"
g add encore.txt
audit "$BAC/pat-bon.txt" --staged
if [ "$RC" = "1" ] && contient "$MOTIF_BANC"; then
  ok "témoin : avec un motif valide, la même fuite est trouvée (code 1)"
else
  nok "témoin : la fuite n'est plus trouvée avec un motif valide (code $RC)"
fi
g rm -q -f --cached encore.txt && rm -f "$W/encore.txt"

# ════════════════════════════════════════════════════════════════════════════
# A bis. Un motif VALIDE, en tête d'une entrée qui dépasse la capacité d'un tube
# ════════════════════════════════════════════════════════════════════════════
# C'est le cas qui mesure la forme d'alimentation de `cherche`, et lui seul. Les
# cas ci-dessus sont tous tranchés par la validation des motifs, qui s'exécute
# avant tout aiguillage de mode : ils ne disent donc rien de la manière dont
# `cherche` est alimentée. Ici le motif est valide, la validation laisse passer,
# et le verdict ne dépend plus que d'une chose — qu'aucun tube ne sépare le
# producteur de `grep`.
#
# D'où les deux exigences du cas : l'entrée dépasse 64 Kio, et le motif est dans
# sa PREMIÈRE ligne. Un motif en fin d'entrée ne prouverait rien, parce que le
# producteur aurait fini d'écrire avant que `grep -q` ne sorte.
echo "▸ un motif valide en tête d'une grosse entrée est trouvé, pas avalé"

monte_depot
echo "socle" > "$W/socle.txt"
g add -A && g commit -q -m "socle" && g push -q origin dev
{ printf 'la fuite %s est ici, en premiere ligne\n' "$MOTIF_BANC"
  python3 -c "print('x'*200000)"; } > "$W/gros.txt"
g add gros.txt
audit "$BAC/pat-bon.txt" --staged
if [ "$RC" = "1" ] && contient "gros.txt"; then
  ok "contenu indexé de 200 Ko, motif en 1re ligne — trouvé et nommé"
else
  nok "contenu indexé de 200 Ko, motif en 1re ligne — code $RC, la fuite passe"
fi
audit "$BAC/pat-bon.txt" --worktree
if [ "$RC" = "1" ] && contient "gros.txt"; then
  ok "contenu sur disque de 200 Ko, motif en 1re ligne — trouvé et nommé"
else
  nok "contenu sur disque de 200 Ko, motif en 1re ligne — code $RC, la fuite passe"
fi

# Même mécanisme, autre étage : la garde qui écarte les blobs non textuels de
# l'étage 5 sortait aussi en 141 sur un gros blob, et l'orphelin partait sans un
# mot. La propriété se mesure sur le NOM du fichier dans la sortie, pas sur le
# code : l'étage 2 trouve le même motif dans l'historique et rendrait 1 à lui
# seul, mais lui ne nomme que le motif. Seul l'étage 5 nomme le chemin.
g commit -q -m "le gros fichier entre dans l'historique"
g rm -q gros.txt && g commit -q -m "et il en sort : le voilà orphelin"
audit "$BAC/pat-bon.txt"
if contient "gros.txt"; then
  ok "orphelin de 200 Ko — l'étage 5 le lit et le nomme"
else
  nok "orphelin de 200 Ko — écarté en silence, son contenu n'est jamais grepé"
fi

# Témoin : un dépôt propre et un motif valide rendent un verdict, pas une erreur.
monte_depot
echo "rien de sensible ici" > "$W/propre.txt"
g add -A && g commit -q -m "dépôt propre" && g push -q origin dev
audit "$BAC/pat-bon.txt" --range "origin/dev..HEAD"
if [ "$RC" -le 1 ]; then
  ok "témoin : un dépôt propre rend un verdict lisible (code $RC)"
else
  nok "témoin : code inattendu sur un dépôt propre ($RC)"
fi

# ════════════════════════════════════════════════════════════════════════════
# B. Un périmètre vide ne doit pas porter de coche verte
# ════════════════════════════════════════════════════════════════════════════
# ⚠️ Le code de sortie ne mesure PAS cette propriété, et ne le mesurera pas :
# `SANS_OBJET` rend 0 délibérément, parce que les trois crochets traitent un
# code non nul comme un refus de publier, et qu'un périmètre vide n'est pas une
# fuite. Le faux vert se lit donc dans la SORTIE — quatre étages annonçaient ✓
# après n'avoir lu aucun commit.
echo "▸ une plage sans commit ne rend aucune coche verte"

# Un dépôt sans aucun commit traverse la même branche de l'étage 2, mais sans
# `--range` : la garde du périmètre vide ne le voit pas, et c'est l'étage qui doit
# poser « sans objet » lui-même. `monte_depot` laisse justement le dépôt
# fraîchement initialisé, sans un commit.
monte_depot
audit "$BAC/pat-bon.txt"
if contient "Rien à signaler"; then
  nok "dépôt sans commit — « Rien à signaler » sans qu'un commit ait été lu"
else
  ok "dépôt sans commit — le verdict dit qu'il n'a rien lu"
fi

monte_depot
echo "un commit pour la suite" > "$W/base.txt"
g add -A && g commit -q -m "base" && g push -q origin dev
audit "$BAC/pat-bon.txt" --range "HEAD..HEAD"
n=$(verts_des_etages_de_plage)
if [ "$n" = "0" ]; then
  ok "plage vide — aucun des quatre étages de plage n'annonce de succès"
else
  nok "plage vide — $n coche(s) verte(s) sur zéro commit lu"
fi
if contient "ne contient aucun commit"; then
  ok "plage vide — le verdict nomme la plage comme cause"
else
  nok "plage vide — le verdict n'explique pas pourquoi rien n'a été lu"
fi
if contient "Rien à signaler"; then
  nok "plage vide — « Rien à signaler » sur un audit qui n'a rien lu"
else
  ok "plage vide — pas de « Rien à signaler »"
fi

# Témoin : sur une plage qui porte des commits, les coches reviennent. Sans lui,
# un audit qui n'annoncerait plus jamais de succès passerait les trois cas.
echo "encore une ligne" >> "$W/base.txt"
g commit -q -am "un commit à auditer"
audit "$BAC/pat-bon.txt" --range "origin/dev..HEAD"
n=$(verts_des_etages_de_plage)
if [ "$n" -gt 0 ] && contient "Rien à signaler"; then
  ok "témoin : sur une plage non vide, les coches et le verdict vert reviennent"
else
  nok "témoin : une plage non vide ne rend plus de succès ($n coche(s))"
fi

# `--staged` sur un index vide : le même défaut, dans le mode qu'un crochet
# appelle réellement — `--worktree` n'est appelé par aucun des trois.
monte_depot
echo "rien" > "$W/y.txt"
g add -A && g commit -q -m "base" && g push -q origin dev
audit "$BAC/pat-bon.txt" --staged
if grep -q "^  ✓ rien d'indexé" "$BAC/sortie"; then
  nok "--staged sur un index vide — coche verte sans avoir lu un fichier"
elif grep -q "rien d'indexé" "$BAC/sortie"; then
  ok "--staged sur un index vide — le dit sans coche verte"
else
  nok "--staged sur un index vide — ne dit pas qu'il n'a rien lu"
fi

# Un arbre propre en --worktree n'est pas un audit réussi non plus : la même
# famille. L'audit doit dire qu'il n'a rien lu sans coche verte. La propriété se
# mesure sur le SIGNE de cette ligne : le script sort avant le verdict final.
monte_depot
echo "rien" > "$W/x.txt"
g add -A && g commit -q -m "base" && g push -q origin dev
audit "$BAC/pat-bon.txt" --worktree
if grep -q '^  ✓ aucun fichier modifié ni intracké' "$BAC/sortie"; then
  nok "--worktree sur un arbre propre — coche verte sans avoir lu un fichier"
elif grep -q 'aucun fichier modifié ni intracké' "$BAC/sortie"; then
  ok "--worktree sur un arbre propre — le dit sans coche verte"
else
  nok "--worktree sur un arbre propre — ne dit pas qu'il n'a rien lu"
fi
if contient "Rien à signaler"; then
  nok "--worktree sur un arbre propre — « Rien à signaler » sans avoir lu un fichier"
else
  ok "--worktree sur un arbre propre — pas de « Rien à signaler »"
fi

# ════════════════════════════════════════════════════════════════════════════
# C. Le périmètre d'une plage — ce qu'un commit de l'envoi INTRODUIT
# ════════════════════════════════════════════════════════════════════════════
# La propriété : sur une plage, seule la version qu'un commit de l'envoi introduit
# compte. Un héritage déjà publié ne doit pas rougir indéfiniment, un revert ou
# une recopie doivent rougir.
echo "▸ sur une plage, seule la version introduite par l'envoi compte"

export SELFOPSEC_PATTERNS="$BAC/pat-bon.txt"
plage() { RC=0; ( cd "$W" && bash scripts/audit-opsec.sh --range "$1" ) > "$BAC/brut" 2>&1 || RC=$?; \
          sed 's/\x1b\[[0-9;]*m//g' "$BAC/brut" > "$BAC/sortie"; }
cas() {
  local nom="$1" attendu="$3"
  if [ "$2" = "$attendu" ]; then ok "$nom (code $2)"; else nok "$nom — code $2, attendu $attendu"; fi
}

monte_depot
echo "ligne propre" > "$W/g.txt"
printf 'le %s publié\n' "$MOTIF_BANC" > "$W/f.txt"
g add -A && g commit -q -m "A : f porte le motif, publié" && g push -q origin dev
g push -q origin dev:main
g checkout -q -b conv/x
echo "travail local" >> "$W/g.txt" && g commit -q -am "C : touche g" && g push -q origin conv/x
echo "encore du travail" >> "$W/g.txt" && g commit -q -am "C2 : non publié"
g checkout -q dev && echo "le fichier nettoyé" > "$W/f.txt" && g commit -q -am "B : dev nettoie f" && g push -q origin dev
g checkout -q conv/x && g merge -q --no-edit dev
plage "origin/conv/x..HEAD"; cas "héritage publié amené par une fusion" "$RC" 0

printf 'nouveau %s\n' "$MOTIF_BANC" >> "$W/g.txt" && g commit -q -am "D : motif neuf"
plage "origin/conv/x..HEAD"; cas "motif neuf dans la série" "$RC" 1

g checkout -q -b conv/y origin/conv/x
printf 'le %s local\n' "$MOTIF_BANC" > "$W/h.txt" && g add h.txt && g commit -q -m "E : sali"
echo "propre" > "$W/h.txt" && g commit -q -am "F : nettoyé"
plage "origin/conv/x..HEAD"; cas "sali puis nettoyé dans la série" "$RC" 1

g checkout -q -b conv/z dev && g push -q origin conv/z
g revert --no-edit HEAD >/dev/null
plage "origin/conv/z..HEAD"; cas "revert qui ressuscite une version publiée" "$RC" 1

g checkout -q dev && printf 'repris %s\n' "$MOTIF_BANC" > "$W/k.txt" && g add k.txt \
  && g commit -q -m "K : publié sur dev" && g push -q origin dev
g checkout -q -b conv/w origin/conv/x && echo "w" > "$W/w.txt" && g add w.txt \
  && g commit -q -m "W : local" && g merge -q --no-edit dev
plage "origin/conv/x..HEAD"; cas "fusion qui reprend une version publiée sur dev" "$RC" 0

g checkout -q -b conv/v origin/conv/x && printf 'repris %s\n' "$MOTIF_BANC" > "$W/k.txt" \
  && g add k.txt && g commit -q -m "V : recopie"
plage "origin/conv/x..HEAD"; cas "recopie d'une version publiée par un commit de l'envoi" "$RC" 1

g checkout -q -b conv/u dev && g push -q origin conv/u
g merge -q --no-commit --no-ff origin/conv/x >/dev/null 2>&1
g checkout origin/conv/x -- f.txt
g commit -q --no-edit -m "M : fusion qui garde l'ancien f"
plage "origin/conv/u..HEAD"; cas "fusion qui garde une version publiée nettoyée" "$RC" 1

g checkout -q conv/z
printf '%s\tf.txt\tbanc\n' "$(g rev-parse HEAD:f.txt)" > "$W/scripts/opsec-historique-accepte.txt"
plage "origin/conv/z..HEAD"; cas "revert vers une version acceptée" "$RC" 1
rm -f "$W/scripts/opsec-historique-accepte.txt"

g checkout -q -b conv/t origin/conv/x
g merge -q --no-commit --no-ff dev >/dev/null 2>&1
g checkout HEAD -- f.txt
g commit -q --no-edit -m "T : fusion de dev qui garde l'ancien f"
plage "origin/dev..HEAD"; cas "vers dev, fusion de dev qui garde l'ancien f" "$RC" 1

g checkout -q dev && printf '# relevé 12345\n' > "$W/scripts/opsec-allowlist.txt" \
  && g add scripts/opsec-allowlist.txt && g commit -q -m "L : chiffres publiés" && g push -q origin dev
g checkout -q -b conv/r dev && g push -q origin conv/r
g checkout -q dev && printf '# relevé\n' > "$W/scripts/opsec-allowlist.txt" \
  && echo "autre" >> "$W/g.txt" && g commit -q -am "L2 : nettoyé, et g touché" && g push -q origin dev
g checkout -q conv/r && g merge -q --no-commit --no-ff dev >/dev/null 2>&1
g checkout HEAD -- scripts/opsec-allowlist.txt
g commit -q --no-edit -m "R : fusion qui garde l'ancienne liste"
plage "origin/dev..HEAD"; cas "vers dev, fusion qui garde une liste aux chiffres nettoyés" "$RC" 1

# ════════════════════════════════════════════════════════════════════════════
# H. Un motif écarté pour UN dépôt, et pour une raison écrite
# ════════════════════════════════════════════════════════════════════════════
# Pourquoi ce mécanisme existe : un motif peut être le NOM PUBLIC du dépôt où
# l'on publie, et le sujet même de la page qu'on y pose. L'étage 7 refusait alors
# tout envoi, parce que ce nom figure dans la description du dépôt, et une
# conversation est restée bloquée sans contourner (02/12/2026). Le projet n'est
# pas nommé ici : son nom est l'un des motifs que l'audit protège dans ce dépôt.
# Ce qu'il ne doit PAS devenir : un trou qui s'étend. Les six cas ci-dessous
# bornent l'exception — son dépôt, son seul motif, son annonce, et les deux
# refus qui valent mieux qu'un audit qui ne mesure rien.
echo "▸ un motif écarté ne l'est que pour son dépôt, et il se dit"

AUTRE_MOTIF='motif-banc-plugh'
printf '%s\n%s\n' "$MOTIF_BANC" "$AUTRE_MOTIF" > "$BAC/pat-deux.txt"
EXCLUS="scripts/opsec-motifs-exclus.txt"

monte_depot
# L'audit ne dérive un dépôt que d'une URL github.com : le distant local du banc
# n'en est pas un, et c'est justement l'avant-dernier cas de cette série.
g remote set-url origin git@github.com:banc/depot-jetable.git
# Un motif par fichier : l'étage 2 s'arrête au premier trouvé dans un fichier
# donné, donc deux motifs dans le même fichier ne feraient qu'une seule ligne et
# les deux assertions ne seraient plus indépendantes.
printf 'une ligne avec %s dedans\n' "$MOTIF_BANC"  > "$W/fuite.txt"
printf 'une ligne avec %s dedans\n' "$AUTRE_MOTIF" > "$W/autre.txt"
g add -A

audit "$BAC/pat-deux.txt" --staged
if contient "fuite.txt — contient « $MOTIF_BANC »"; then
  ok "témoin : sans exclusion, le motif est trouvé"
else
  nok "témoin : le motif devrait être trouvé sans exclusion (code $RC)"
fi

printf '%s\tbanc/depot-jetable\tnom public du projet\n' "$MOTIF_BANC" > "$W/$EXCLUS"
g add -A
audit "$BAC/pat-deux.txt" --staged
if contient "motif écarté pour banc/depot-jetable" && contient "nom public du projet"; then
  ok "l'exception est annoncée avant les étages, avec sa raison"
else
  nok "l'exception n'est pas annoncée, ou sans sa raison"
fi
if ! contient "fuite.txt — contient « $MOTIF_BANC »"; then
  ok "le motif écarté ne rougit plus dans ce dépôt"
else
  nok "le motif écarté rougit encore"
fi
if contient "autre.txt — contient « $AUTRE_MOTIF »"; then
  ok "l'autre motif rougit toujours — l'exception n'écarte que le sien"
else
  nok "l'exception a écarté un motif qu'elle ne nomme pas"
fi

printf '%s\tautre/depot\tnom public du projet\n' "$MOTIF_BANC" > "$W/$EXCLUS"
g add -A
audit "$BAC/pat-deux.txt" --staged
if contient "fuite.txt — contient « $MOTIF_BANC »"; then
  ok "une exclusion qui nomme un autre dépôt ne s'applique pas ici"
else
  nok "une exclusion a fui d'un dépôt à l'autre"
fi

g remote set-url origin "$BAC/distant.git"
printf '%s\tbanc/depot-jetable\tnom public du projet\n' "$MOTIF_BANC" > "$W/$EXCLUS"
g add -A
audit "$BAC/pat-deux.txt" --staged
if contient "fuite.txt — contient « $MOTIF_BANC »"; then
  ok "sans dépôt GitHub dérivable, aucune exclusion ne s'applique"
else
  nok "une exclusion s'est appliquée alors qu'aucun dépôt n'est dérivé"
fi
g remote set-url origin git@github.com:banc/depot-jetable.git

printf '%s\tsans-raison\n' "$MOTIF_BANC" > "$W/$EXCLUS"
g add -A
audit "$BAC/pat-deux.txt" --staged
if [ "$RC" = 2 ] && contient "Format attendu"; then
  ok "une exclusion sans raison arrête l'audit en 2, et le format est nommé"
else
  nok "une exclusion sans raison devrait arrêter l'audit en 2 (code $RC)"
fi

printf '%s\tbanc/depot-jetable\traison a\n%s\tbanc/depot-jetable\traison b\n' \
  "$MOTIF_BANC" "$AUTRE_MOTIF" > "$W/$EXCLUS"
g add -A
audit "$BAC/pat-deux.txt" --staged
if [ "$RC" = 2 ] && contient "ne laissent aucun motif"; then
  ok "des exclusions qui ne laissent aucun motif arrêtent l'audit en 2"
else
  nok "un audit sans motif devrait refuser de conclure (code $RC)"
fi

# ════════════════════════════════════════════════════════════════════════════
# I. L'étage 3 (métadonnées) : ce qu'il écarte, ce qu'il lit, et son refus
# ════════════════════════════════════════════════════════════════════════════
# Les trois défauts éprouvés ici ont été relevés au canari le 28/11/2026 et
# mesurés dans le code le 04/12/2026 :
#   · l'allowlist n'était honorée que dans la branche qui parcourt l'historique.
#     En `--staged` — le mode du `pre-commit` — une exception qualifiée était
#     ignorée : un faux ROUGE à chaque commit, dont la seule issue était de
#     sauter les crochets ;
#   · la liste de balises passée à `exiftool` ignorait `Description`, que l'outil
#     rend sans aucun filtre, et qui est le champ où un appareil photo ou une
#     suite bureautique écrivent un commentaire d'auteur ;
#   · `mktemp -d` n'était pas testé : vide, le script basculait dans la branche
#     qui lit les fichiers du HEAD alors que la liste portait des
#     « blob<TAB>chemin », chaque entrée tombait sur un `continue`, et l'étage
#     affichait « ✓ aucune métadonnée identifiante » sans avoir lu un fichier.
#
# La fixture est un PNG de 1×1 engendré ici, et non un binaire versionné : son
# CRC doit être juste, sinon `exiftool` refuse d'écrire — mesuré, un PNG bricolé
# à la main rend « Bad CRC for IDAT chunk » et le cas ne prouverait rien.
echo "▸ l'étage 3 lit ce qu'exiftool montre, honore son allowlist et refuse de conclure"

png_11() {
  python3 - "$1" <<'PY'
import struct, sys, zlib
def chunk(t, d):
    c = t + d
    return struct.pack('>I', len(d)) + c + struct.pack('>I', zlib.crc32(c) & 0xffffffff)
png = (b'\x89PNG\r\n\x1a\n'
       + chunk(b'IHDR', struct.pack('>IIBBBBB', 1, 1, 8, 2, 0, 0, 0))
       + chunk(b'IDAT', zlib.compress(b'\x00\xff\xff\xff'))
       + chunk(b'IEND', b''))
open(sys.argv[1], 'wb').write(png)
PY
}

monte_depot
mkdir -p "$W/assets"
png_11 "$W/assets/cap-ecran.png"
png_11 "$W/assets/photo.png"
# Un champ par fichier : l'étage s'arrête à la première ligne suspecte d'un
# fichier donné, donc deux champs dans la même image ne feraient qu'un constat
# et les deux assertions ne seraient plus indépendantes.
exiftool -q -overwrite_original -Artist="$MOTIF_BANC" "$W/assets/cap-ecran.png"
exiftool -q -overwrite_original -Description="$MOTIF_BANC" "$W/assets/photo.png"
# Le banc refuse de conclure si sa propre fixture ne porte pas ce qu'il croit :
# `exiftool` peut échouer en silence, et le cas verdirait pour la mauvaise raison.
for champ in Artist:cap-ecran Description:photo; do
  if [ "$(exiftool -s -S -"${champ%%:*}" "$W/assets/${champ##*:}.png")" != "$MOTIF_BANC" ]; then
    echo "  ✗ fixture inutilisable : ${champ%%:*} n'a pas été écrit dans ${champ##*:}.png" >&2
    exit 1
  fi
done
g add -A

audit "$BAC/pat-bon.txt" --staged
if [ "$RC" = "1" ] && contient "cap-ecran.png : $MOTIF_BANC"; then
  ok "témoin : une balise de la liste historique est lue en --staged"
else
  nok "témoin : Artist devrait rougir en --staged (code $RC)"
fi
if contient "photo.png : $MOTIF_BANC"; then
  ok "Description est lue — exiftool la montre sans filtre"
else
  nok "Description n'est pas lue : le champ passe (code $RC)"
fi

# L'entrée est ancrée aux deux bouts, la seule forme que le chargement accepte :
# non ancrée à gauche, elle écarterait aussi `assets/faux-cap-ecran.png`.
printf '^(.*/)?cap-ecran\.png$\tcapture d un ecran du banc\n' > "$W/scripts/opsec-allowlist.txt"
g add -A
audit "$BAC/pat-bon.txt" --staged
if ! contient "cap-ecran.png : $MOTIF_BANC"; then
  ok "l'allowlist est honorée en --staged, pas seulement sur l'historique"
else
  nok "l'exception qualifiée est ignorée en --staged : faux rouge à chaque commit"
fi
if contient "photo.png : $MOTIF_BANC"; then
  ok "témoin : l'exclusion ne couvre que son fichier"
else
  nok "témoin : photo.png devrait rougir malgré l'exclusion de cap-ecran.png"
fi

# Mode complet, répertoire temporaire impossible : l'étage extrait les binaires
# de l'historique, il ne peut donc rien lire. Le seul verdict acceptable est un
# refus — un « ✓ aucune métadonnée identifiante » serait un faux vert.
rm -f "$W/scripts/opsec-allowlist.txt"
g add -A
g commit -q -m "banc : deux images porteuses"
RC=0
( cd "$W" && SELFOPSEC_PATTERNS="$BAC/pat-bon.txt" \
    TMPDIR="$BAC/repertoire-qui-n-existe-pas" bash scripts/audit-opsec.sh ) \
  > "$BAC/brut" 2>&1 || RC=$?
sed 's/\x1b\[[0-9;]*m//g' "$BAC/brut" > "$BAC/sortie"
if [ "$RC" = "2" ] && ! contient "aucune métadonnée identifiante"; then
  ok "un répertoire temporaire impossible fait REFUSER l'étage, pas verdir"
else
  nok "TMPDIR cassé : code $RC, et l'étage conclut quand même"
fi

# ════════════════════════════════════════════════════════════════════════════
# J. Ce que l'audit lit de son entrée : les arguments, et le message entier
# ════════════════════════════════════════════════════════════════════════════
# Trois défauts relevés au canari le 28/11/2026 :
#   · seul le premier argument était lu. `--range <plage> --staged` auditait la
#     plage et ignorait l'index, EN SILENCE, pendant que l'appelant croyait
#     avoir audité l'index ;
#   · `[ -f "$MSGFILE" ] || exit 0` rendait 0 et une sortie vide sur un fichier
#     absent, illisible, un répertoire ou un argument manquant — le seul étage
#     qui ne distinguait pas « rien trouvé » de « rien lu », sur la seule
#     surface qu'aucun scanner de secrets ne lit ;
#   · les lignes `#` du message étaient écartées, alors que le `cleanup` par
#     défaut de git est `whitespace` et non `strip` : avec `-m` ou `-F`, git les
#     CONSERVE. Un motif écrit sur une ligne `#` était donc commité, code 0.
#
# 🔑 Le dernier cas porte son propre témoin, et c'est lui qui a permis de
# trancher : le gabarit que git écrit quand l'éditeur s'ouvre ne contient que
# des chemins RELATIFS du dépôt, un nom de branche et des phrases fixes. Passé
# aux 36 motifs du socle avec les 775 chemins suivis et les 21 branches du
# dépôt, il rend zéro déclenchement (mesuré le 04/12/2026). Auditer tout le
# fichier ne coûte donc aucun faux positif, et le témoin ci-dessous l'ancre.
echo "▸ l'audit lit TOUS ses arguments, et tout le fichier de message"

monte_depot
printf 'une ligne avec %s dedans\n' "$MOTIF_BANC" > "$W/fuite.txt"
g add -A

audit "$BAC/pat-bon.txt" --range "HEAD..HEAD" --staged
if [ "$RC" = "2" ] && contient "en trop"; then
  ok "un argument au-delà du mode est REFUSÉ, pas ignoré"
else
  nok "« --range X --staged » passe en silence : code $RC"
fi

audit "$BAC/pat-bon.txt" --message "$BAC/message-qui-n-existe-pas"
if [ "$RC" = "2" ]; then
  ok "un fichier de message absent fait refuser, pas verdir"
else
  nok "message absent : code $RC, attendu 2"
fi

mkdir -p "$BAC/un-repertoire"
audit "$BAC/pat-bon.txt" --message "$BAC/un-repertoire"
if [ "$RC" = "2" ]; then
  ok "un répertoire passé pour un message fait refuser"
else
  nok "message = répertoire : code $RC, attendu 2"
fi

# `git commit -m` conserve les lignes `#`. Le motif est donc publié pour de bon,
# et c'est le seul contrôle des messages de tout le dépôt.
{ printf 'corrige la demo\n'
  printf '#\n'
  printf '# au passage, retire %s\n' "$MOTIF_BANC"
} > "$BAC/msg-diese.txt"
audit "$BAC/pat-bon.txt" --message "$BAC/msg-diese.txt"
if [ "$RC" = "1" ] && contient "$MOTIF_BANC"; then
  ok "un motif sur une ligne « # » bloque — git la conserve avec -m"
else
  nok "une ligne « # » porteuse passe : code $RC"
fi

# Témoin : le gabarit réel de git, tel qu'il l'écrit quand l'éditeur s'ouvre.
# Sans ce cas, lire les lignes « # » serait un pari ; avec lui, c'est mesuré.
{ printf 'un message honnete\n'
  printf '\n'
  printf '# Veuillez saisir le message de validation pour vos modifications. Les lignes\n'
  printf "# commençant par '#' seront ignorées, et un message vide abandonne la validation.\n"
  printf '#\n'
  printf '# Sur la branche dev\n'
  printf '#\n'
  printf '# Modifications qui seront validées :\n'
  printf '#\tmodifié :         scripts/audit-opsec.sh\n'
  printf '#\n'
} > "$BAC/msg-gabarit.txt"
audit "$BAC/pat-bon.txt" --message "$BAC/msg-gabarit.txt"
if [ "$RC" = "0" ]; then
  ok "témoin : le gabarit de git ne déclenche aucun motif"
else
  nok "le gabarit de git fait rougir l'audit (code $RC) — la décision tombe"
fi

# ════════════════════════════════════════════════════════════════════════════
# K. L'allowlist : une exception se NOMME, elle ne s'ouvre pas par la fin
# ════════════════════════════════════════════════════════════════════════════
# Défaut VIVANT au 28/11/2026, et le seul du lot qui l'était : `exclu()` compare
# par `[[ "$f" =~ $e ]]`, sans ancre de début. Les onze entrées réelles étaient
# toutes ancrées à DROITE seulement (`zxcvbn\.js$`), donc tout chemin finissant
# par l'un de ces suffixes quittait le grep de contenu, où qu'il soit — mesuré :
# `vendor/faux-zxcvbn.js` était écarté par `zxcvbn\.js$`.
#
# 🔑 Le correctif n'est pas d'ancrer dans la comparaison : l'audit relit TOUT
# l'historique, et quatre des onze raisons disent « nom d'avant le rangement du
# 17/08 » — un chemin complet perdrait les versions anciennes. On exige donc que
# l'intention soit ÉCRITE : `^(.*/)?zxcvbn\.js$` dit « ce nom de base, où qu'il
# soit » et refuse `faux-zxcvbn.js`.
echo "▸ une entrée d'allowlist est ancrée aux deux bouts, ou l'audit refuse"

monte_depot
mkdir -p "$W/vendor"
printf 'une ligne avec %s dedans\n' "$MOTIF_BANC" > "$W/vendor/liste-connue.js"
printf 'une ligne avec %s dedans\n' "$MOTIF_BANC" > "$W/vendor/faux-liste-connue.js"
g add -A

printf '^(.*/)?liste-connue\.js$\tbibliotheque tierce du banc\n' > "$W/scripts/opsec-allowlist.txt"
g add -A
audit "$BAC/pat-bon.txt" --staged
if ! contient "vendor/liste-connue.js — contient"; then
  ok "témoin : l'entrée ancrée écarte bien le fichier qu'elle nomme"
else
  nok "témoin : liste-connue.js devrait être écarté (code $RC)"
fi
if contient "vendor/faux-liste-connue.js — contient"; then
  ok "et elle n'écarte PAS un nom qui finit pareil"
else
  nok "faux-liste-connue.js est écarté à tort : l'exception s'ouvre par la fin"
fi

# C'est la forme des onze entrées réelles d'avant ce lot. Elle est désormais
# refusée au chargement, parce qu'elle ne dit pas ce qu'elle écarte.
printf 'liste-connue\.js$\tsans ancre a gauche\n' > "$W/scripts/opsec-allowlist.txt"
g add -A
audit "$BAC/pat-bon.txt" --staged
if [ "$RC" = "2" ] && contient "ancrée" && contient '^(.*/)?'; then
  ok "une entrée sans ancre à gauche fait REFUSER, et la forme à écrire est dite"
else
  nok "une entrée non ancrée à gauche est acceptée (code $RC)"
fi

printf '^vendor/liste-connue\.js\tsans ancre a droite\n' > "$W/scripts/opsec-allowlist.txt"
g add -A
audit "$BAC/pat-bon.txt" --staged
if [ "$RC" = "2" ] && contient "ancrée"; then
  ok "une entrée sans ancre à droite fait REFUSER aussi"
else
  nok "une entrée non ancrée à droite est acceptée (code $RC)"
fi

# ════════════════════════════════════════════════════════════════════════════
# L. Deux zéros qui portaient sur autre chose : la longueur, et le NUL
# ════════════════════════════════════════════════════════════════════════════
#   · le contrôle des chaînes hexadécimales des messages ne voyait que 32 et 64
#     caractères EXACTEMENT. 33, 36, 40, 48 et 65 passaient, et 40 est la
#     largeur d'une clé d'API courante autant que celle d'un SHA-1 ;
#   · un seul octet NUL dans les huit premiers kilo-octets faisait écarter un
#     fichier comme binaire, y compris un `.md` ou un `.json` — collé d'un
#     presse-papiers, sorti d'un éditeur. Et le renvoi « voir contrôle 3 »
#     était faux : ce contrôle filtre par extension, et ne regarde jamais un
#     `.md`.
#
# 🔑 L'extension de la plage ne coûte rien, et c'est mesuré, pas supposé : le
# contrôle demande déjà à git si la chaîne est un objet qu'il connaît. Sur les
# messages de tout le dépôt, les 1 492 chaînes distinctes de 40 caractères sont
# TOUTES des objets git (04/12/2026), donc déjà écartées. Aucune exclusion n'est
# nécessaire — une première lecture en annonçait deux, sur un corpus de fichiers
# qui n'est pas celui que cet étage lit.
echo "▸ la longueur d'un secret ne se devine pas, et un .md n'est pas un binaire"

monte_depot
printf 'du texte sain\n' > "$W/socle.txt"
g add -A && g commit -q -m "socle du cas"
SHA_CONNU=$(g rev-parse HEAD)
FAUX_JETON='a3f1c0de9b8724615d0fa2bc3e4d5968af017b2c'   # 40 hex, inconnu de git
printf 'autre fichier\n' > "$W/suite.txt"
g add -A && g commit -q -m "mise a jour, jeton $FAUX_JETON"

audit "$BAC/pat-bon.txt"
if [ "$RC" = "1" ] && contient "40 caractères hexadécimaux"; then
  ok "une chaîne de 40 caractères inconnue de git est signalée"
else
  nok "une chaîne de 40 hex inconnue de git passe (code $RC)"
fi

monte_depot
printf 'du texte sain\n' > "$W/socle.txt"
g add -A && g commit -q -m "socle du temoin"
g commit -q --allow-empty -m "renvoi au commit $(g rev-parse HEAD)"
audit "$BAC/pat-bon.txt"
if ! contient "caractères hexadécimaux"; then
  ok "témoin : un identifiant d'objet git cité dans un message ne rougit pas"
else
  nok "témoin : un SHA légitime est signalé comme secret (code $RC)"
fi

# Un NUL isolé dans un document : le fichier doit rester lu, parce qu'aucun
# autre étage ne le lirait.
monte_depot
printf 'une note avec %s dedans\n\000\net la suite\n' "$MOTIF_BANC" > "$W/notes.md"
png_11 "$W/vrai-binaire.png"
g add -A
audit "$BAC/pat-bon.txt" --staged
if [ "$RC" = "1" ] && contient "notes.md — contient"; then
  ok "un .md porteur d'un NUL reste lu — aucun autre étage ne le lirait"
else
  nok "un .md avec un NUL quitte le contrôle de contenu (code $RC)"
fi
if contient "vrai-binaire.png" && ! contient "vrai-binaire.png — contient"; then
  ok "témoin : un vrai binaire est toujours sauté, et le saut se dit"
else
  nok "témoin : le saut d'un vrai binaire n'est plus annoncé"
fi
if contient "métadonnées : contrôle 3" || ! contient "voir contrôle 3"; then
  ok "le renvoi ne promet le contrôle 3 que pour les extensions qu'il lit"
else
  nok "le renvoi « voir contrôle 3 » est encore donné sans condition"
fi

# ════════════════════════════════════════════════════════════════════════════
# M. Un compte annonce ce qui a été LU, jamais la longueur d'une liste
# ════════════════════════════════════════════════════════════════════════════
# Trois coches annonçaient un nombre pris AVANT les `continue` qui suivent :
#   · « aucun secret dans les N fichier(s) en cours » comptait la liste des
#     cibles, alors qu'une cible absente du disque — un `git rm --cached`, un
#     renommage en cours — tombe dans un `continue` sans être scannée ;
#   · « N orphelin(s), aucun ne porte de motif » comptait avant l'exclusion et
#     avant le saut des chemins sans blob ;
#   · « N document(s) lu(s) » comptait avant l'exclusion : 120 annoncés pour 74
#     lus sur ce dépôt, relevé le 28/11/2026.
#
# Un compte juste n'est pas un détail de prose : c'est ce qui distingue un vert
# qui a tout lu d'un vert qui n'a rien lu.
echo "▸ chaque compte dit ce qui a été lu, et nomme l'écart s'il y en a un"

docx_motif() {
  python3 - "$1" "$2" <<'PY'
import sys, zipfile
with zipfile.ZipFile(sys.argv[1], 'w') as z:
    z.writestr('word/document.xml',
               '<?xml version="1.0"?><w:document xmlns:w="x"><w:body><w:p><w:r>'
               '<w:t>note %s ici</w:t></w:r></w:p></w:body></w:document>' % sys.argv[2])
PY
}

# 1. Une cible indexée mais absente du disque n'est pas scannée par gitleaks.
monte_depot
printf 'du texte\n' > "$W/present.txt"
printf 'du texte\n' > "$W/parti.txt"
g add -A
rm -f "$W/parti.txt"
# `--worktree`, et non `--staged` : en mode indexé, gitleaks scanne l'index d'un
# seul appel et la coche ne porte aucun compte de fichiers. C'est le parcours
# un-par-un du travail en cours qui portait le compte faux.
audit "$BAC/pat-bon.txt" --worktree
# L'assertion ne fixe pas les deux nombres : `monte_depot` indexe aussi l'audit
# et sa configuration, et un cas qui compte les fichiers du montage casserait au
# prochain fichier ajouté là-bas. Ce qui se mesure, c'est que l'écart soit DIT.
if contient "fichier(s) lu(s) sur"; then
  ok "le compte des secrets nomme l'écart entre la liste et ce qui est lu"
else
  nok "le compte des secrets annonce la longueur de la liste"
fi

# 2. Un orphelin écarté par l'allowlist ne compte pas parmi les lus.
monte_depot
mkdir -p "$W/vendor"
printf 'une liste tierce\n' > "$W/vendor/liste-connue.js"
printf 'un vrai orphelin\n' > "$W/ancien.txt"
printf '^(.*/)?liste-connue\.js$\tbibliotheque tierce du banc\n' > "$W/scripts/opsec-allowlist.txt"
g add -A && g commit -q -m "socle avec deux fichiers"
rm -f "$W/vendor/liste-connue.js" "$W/ancien.txt"
g add -A && g commit -q -m "suppression des deux"
audit "$BAC/pat-bon.txt"
if contient "1 orphelin(s) lu(s) sur 2"; then
  ok "le compte des orphelins nomme ce que l'allowlist a écarté"
else
  nok "le compte des orphelins annonce le total d'avant exclusion"
fi

# 3. Un document écarté par l'allowlist ne compte pas parmi les lus.
monte_depot
mkdir -p "$W/docs"
docx_motif "$W/docs/rapport.docx" "texte sain"
docx_motif "$W/docs/diceware-method-fr.pdf" "texte sain aussi"
printf '^(.*/)?diceware-method-(en|fr)\.pdf$\twordlist imprimee\n' > "$W/scripts/opsec-allowlist.txt"
g add -A && g commit -q -m "deux documents"
audit "$BAC/pat-bon.txt"
if contient "1 document(s) lu(s) sur 2"; then
  ok "le compte des documents nomme ce que l'allowlist a écarté"
else
  nok "le compte des documents annonce le total d'avant exclusion"
fi

# ════════════════════════════════════════════════════════════════════════════
# N. Un motif qui ne peut rien matcher, et une promesse qui se borne
# ════════════════════════════════════════════════════════════════════════════
# Un motif inerte COMPILE, donc la validation l'acceptait et l'en-tête le
# comptait parmi les motifs actifs : l'audit annonçait une protection qui
# n'existait pas. Les deux formes éprouvées ici sont celles qu'un éditeur pose
# sans qu'on le voie.
echo "▸ un motif qui ne peut rien matcher est refusé, et l'étage 6 dit ce qu'il lit"

monte_depot
printf 'une ligne avec %s dedans\n' "$MOTIF_BANC" > "$W/fuite.txt"
g add -A

printf '%s\r\n' "$MOTIF_BANC" > "$BAC/pat-cr.txt"
audit "$BAC/pat-cr.txt" --staged
if [ "$RC" = "2" ] && contient "inerte"; then
  ok "un motif qui porte un retour chariot est refusé, pas compté"
else
  nok "un motif à retour chariot est accepté et compté actif (code $RC)"
fi

printf '\xef\xbb\xbf%s\n' "$MOTIF_BANC" > "$BAC/pat-bom.txt"
audit "$BAC/pat-bom.txt" --staged
if [ "$RC" = "2" ] && contient "inerte"; then
  ok "un motif précédé d'une marque d'ordre d'octets est refusé"
else
  nok "un motif à BOM est accepté et compté actif (code $RC)"
fi

# Témoin : le refus ne mord pas sur un fichier de motifs sain — sans lui, un
# refus trop large passerait ce banc en bloquant tout.
audit "$BAC/pat-bon.txt" --staged
if [ "$RC" = "1" ] && contient "fuite.txt — contient"; then
  ok "témoin : un fichier de motifs sain travaille toujours"
else
  nok "témoin : un fichier de motifs sain est refusé (code $RC)"
fi

# L'étage 6 nomme les extensions qu'il lit : un .doc, un .rtf ou un .epub
# portant le motif en clair ne sont pas lus, et le vert ne le disait pas.
monte_depot
mkdir -p "$W/docs"
docx_motif "$W/docs/rapport.docx" "texte sain"
g add -A && g commit -q -m "un document"
audit "$BAC/pat-bon.txt"
if contient "(docx odt pptx xlsx pdf)"; then
  ok "le vert de l'étage 6 borne sa promesse aux extensions qu'il lit"
else
  nok "le vert de l'étage 6 ne dit pas quelles extensions il lit"
fi

# ── Verdict ─────────────────────────────────────────────────────────────────
echo
echo "$reussites propriété(s) tiennent, $echecs en échec."
[ "$echecs" -eq 0 ] || exit 1
