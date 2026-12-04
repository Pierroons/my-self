#!/usr/bin/env bash
#
# Banc de `ci-motifs-canaris.sh` — juge-t-il un motif sur ce qu'il est, et
# refuse-t-il de juger ce qu'il ne sait pas lire ?
#
# 🔑 **Les trois propriétés du milieu ont chacune coûté une passe de faux
# verdicts**, le 04/12/2026, et c'est pour ça qu'elles sont au banc :
#   — un motif MULTILIGNE arrive avec l'indentation du YAML, pas celle du code
#     visé : le chercher à l'identique rendait 91 motifs « morts » qui vivaient ;
#   — la variable qui porte le fichier CHANGE au fil d'une étape : prendre sa
#     dernière valeur rapportait tous les appels au dernier fichier, 21 faux
#     morts d'un coup ;
#   — `\$` dans des guillemets doubles est un `$` littéral pour le shell : une
#     imitation par `shlex` laissait l'antislash et rendait 274 faux morts.
# Un outil de mesure qui ment est pire que pas d'outil : ces trois cas valent
# plus que tous les autres réunis.
#
# Usage : bash scripts/tests/test_ci_motifs_canaris.sh
#   CI_MOTIFS_SOUS_TEST=<fichier> rejoue le banc contre une autre version.
# Sortie : 0 si toutes les propriétés tiennent.

set -uo pipefail

RACINE="$(cd "$(dirname "$0")/../.." && pwd)"
SOUS_TEST="${CI_MOTIFS_SOUS_TEST:-$RACINE/scripts/ci-motifs-canaris.sh}"
[ -r "$SOUS_TEST" ] || { echo "outil introuvable : $SOUS_TEST" >&2; exit 1; }

BAC=$(mktemp -d)
trap 'rm -rf "$BAC"' EXIT

echecs=0 reussites=0
ok()  { echo "  ✓ $1"; reussites=$((reussites + 1)); }
nok() { echo "  ✗ $1" >&2; echecs=$((echecs + 1)); }

RC=0
# L'outil se lance DEPUIS le bac : les chemins des canaris y sont relatifs,
# comme ils le sont dans le dépôt.
lance() {
  RC=0
  ( cd "$BAC" && bash "$SOUS_TEST" "$@" ) > "$BAC/sortie" 2>"$BAC/erreur" || RC=$?
}
contient() { grep -qF "$1" "$BAC/sortie" || grep -qF "$1" "$BAC/erreur"; }

mkdir -p "$BAC/src"

# ── 1. Un motif présent une fois ne fait pas de bruit ───────────────────────
echo "▸ un motif sain est mesuré sans bruit ; un mort et un double sont nommés"
printf 'ligne A\nle motif vivant ici\nligne C\nle double\nencore le double\n' > "$BAC/src/cible.php"
cat > "$BAC/vue-base.yml" <<'YAML'
jobs:
  essai:
    steps:
      - name: Canari — un motif sain
        run: |
          canari() {  # canari <fichier> <avant> <après> <ligne rouge attendue>
            # @plante
            echo "$1 $2 $3 $4"
          }
          canari src/cible.php 'le motif vivant ici' 'remplacé' 'la ligne rouge'
YAML
lance "$BAC/vue-base.yml"
if [ "$RC" = 0 ] && contient "1 motif(s) d'une ligne existent"; then
  ok "un motif présent une fois rend 0"
else
  nok "un motif sain devrait rendre 0 (code $RC)"
fi

cat > "$BAC/vue-mort.yml" <<'YAML'
jobs:
  essai:
    steps:
      - name: Canari — un motif disparu
        run: |
          canari() {  # canari <fichier> <avant> <après> <ligne rouge attendue>
            # @plante
            echo "$1 $2 $3 $4"
          }
          canari src/cible.php 'ce motif a disparu du code' 'x' 'la ligne rouge'
YAML
lance "$BAC/vue-mort.yml"
if [ "$RC" = 1 ] && contient "MORT" && contient "ce motif a disparu du code"; then
  ok "un motif absent est nommé MORT, et le code vaut 1"
else
  nok "un motif absent devrait rendre 1 et être nommé (code $RC)"
fi

cat > "$BAC/vue-double.yml" <<'YAML'
jobs:
  essai:
    steps:
      - name: Canari — un motif ambigu
        run: |
          canari() {  # canari <fichier> <avant> <après> <ligne rouge attendue>
            # @plante
            echo "$1 $2 $3 $4"
          }
          canari src/cible.php 'le double' 'x' 'la ligne rouge'
YAML
lance "$BAC/vue-double.yml"
if [ "$RC" = 1 ] && contient "2× PRÉSENT"; then
  ok "un motif présent deux fois est nommé ambigu"
else
  nok "un motif en double devrait être signalé (code $RC)"
fi

# ── 2. Ce que l'outil ne sait pas lire, il ne le juge pas ───────────────────
echo "▸ un motif multiligne est compté non mesuré, jamais déclaré mort"
printf 'if (quelque_chose) {\n    faire();\n}\n' > "$BAC/src/multi.php"
cat > "$BAC/vue-multi.yml" <<'YAML'
jobs:
  essai:
    steps:
      - name: Canari — un motif sur deux lignes
        run: |
          canari() {  # canari <fichier> <avant> <après> <ligne rouge attendue>
            # @plante
            echo "$1 $2 $3 $4"
          }
          canari src/multi.php 'if (quelque_chose) {
    faire();' 'x' 'la ligne rouge'
YAML
lance "$BAC/vue-multi.yml"
if [ "$RC" = 2 ] || { [ "$RC" = 0 ] && contient "multiligne(s) non mesuré"; }; then
  ok "un motif multiligne est compté non mesuré"
else
  nok "un motif multiligne ne doit pas être jugé (code $RC)"
fi
if ! contient "MORT"; then
  ok "et il n'est PAS déclaré mort — c'est le faux verdict qui a coûté 91 motifs"
else
  nok "un motif multiligne a été déclaré mort"
fi

# ── 3. La variable du fichier change au fil de l'étape ─────────────────────
echo "▸ chaque appel voit le fichier de SA ligne, pas le dernier de l'étape"
printf 'présent dans le premier\n' > "$BAC/src/un.php"
printf 'présent dans le second\n' > "$BAC/src/deux.php"
cat > "$BAC/vue-etat.yml" <<'YAML'
jobs:
  essai:
    steps:
      - name: Canari — deux fichiers dans une étape
        run: |
          canari() {  # canari <avant> <après> <ligne rouge attendue>
            # @plante
            echo "$F $1 $2 $3"
          }
          F=src/un.php
          canari 'présent dans le premier' 'x' 'rouge un'
          F=src/deux.php
          canari 'présent dans le second' 'x' 'rouge deux'
YAML
lance "$BAC/vue-etat.yml"
if [ "$RC" = 0 ] && contient "2 motif(s) d'une ligne existent"; then
  ok "les deux appels sont rapportés chacun à son fichier"
else
  nok "la valeur de F n'est pas suivie ligne à ligne (code $RC)"
fi

# ── 4. L'échappement du shell, pas une imitation ───────────────────────────
echo "▸ \`\\\$\` dans des guillemets doubles est un \$ littéral, comme pour le shell"
# shellcheck disable=SC2016  # `$var` est du PHP littéral : c'est l'objet du cas
printf 'if ($var === null) {\n' > "$BAC/src/dollar.php"
cat > "$BAC/vue-dollar.yml" <<'YAML'
jobs:
  essai:
    steps:
      - name: Canari — un motif à dollar
        run: |
          canari() {  # canari <fichier> <avant> <après> <ligne rouge attendue>
            # @plante
            echo "$1 $2 $3 $4"
          }
          canari src/dollar.php "if (\$var === null) {" "x" 'la ligne rouge'
YAML
lance "$BAC/vue-dollar.yml"
if [ "$RC" = 0 ]; then
  ok "le motif à dollar est trouvé — l'antislash ne reste pas dans le motif"
else
  nok "un motif à \$ échappé n'est pas déséchappé comme le shell le fait (code $RC)"
fi

# ── 5. Refuser de conclure ─────────────────────────────────────────────────
echo "▸ sans rien de mesurable, l'outil sort en 2"
cat > "$BAC/vue-rien.yml" <<'YAML'
jobs:
  essai:
    steps:
      - name: Une étape sans canari
        run: |
          echo "rien à planter ici"
YAML
lance "$BAC/vue-rien.yml"
if [ "$RC" = 2 ]; then ok "une vue sans canari sort en 2"; else nok "vue sans canari : code $RC, attendu 2"; fi

lance "$BAC/vue-absente.yml"
if [ "$RC" = 2 ]; then ok "un workflow introuvable sort en 2"; else nok "workflow absent : code $RC, attendu 2"; fi

# ── Verdict ─────────────────────────────────────────────────────────────────
echo
echo "$reussites propriété(s) tiennent, $echecs en échec."
[ "$echecs" -eq 0 ] || exit 1
