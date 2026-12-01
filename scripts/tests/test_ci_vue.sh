#!/bin/bash
# Banc de `ci-vue.sh` — la vue assemblée rend-elle les jobs appelés à leur place,
# et refuse-t-elle plutôt que de rendre un texte amputé ?
#
# 🔑 **Pourquoi ce banc existe.** `check-canaris.sh` et `check-portes.sh` lisent
# cette vue à la place de `structure.yml`. Une vue qui perdrait un job sans le
# dire leur ferait rendre vert sur un périmètre réduit : le défaut que le
# découpage du workflow aurait créé sans elle.
#
# Chaque refus est suivi de la propriété « aucune ligne de vue sur la sortie » :
# un lecteur qui ignorerait le code de sortie ne doit rien avoir à lire.
#
# Usage : bash scripts/tests/test_ci_vue.sh
#   CI_VUE_SOUS_TEST=<fichier> rejoue le banc contre une autre version du script.
# Sortie : 0 si toutes les propriétés tiennent.

set -uo pipefail

ICI="$(cd "$(dirname "$0")" && pwd)"
RACINE="$(cd "$ICI/../.." && pwd)"
SOUS_TEST="${CI_VUE_SOUS_TEST:-$RACINE/scripts/ci-vue.sh}"
[ -r "$SOUS_TEST" ] || { echo "script introuvable : $SOUS_TEST" >&2; exit 1; }

BAC=$(mktemp -d)
trap 'rm -rf "$BAC"' EXIT

echecs=0 reussites=0
ok()  { echo "  ✓ $1"; reussites=$((reussites + 1)); }
nok() { echo "  ✗ $1" >&2; echecs=$((echecs + 1)); }

depot() {  # <nom> : un dépôt jetable, le script posé à sa place
  D="$BAC/$1"
  mkdir -p "$D/scripts" "$D/.github/workflows"
  cp "$SOUS_TEST" "$D/scripts/ci-vue.sh"
}

appelant() {  # <dépôt> [lignes du job appelant] : structure.yml à un job appelant
  local corps="${2:-    needs: modules
    if: needs.modules.outputs.groupe == 'true'
    uses: ./.github/workflows/structure-groupe.yml}"
  cat > "$1/.github/workflows/structure.yml" <<YAML
name: structure
jobs:
  modules:
    runs-on: ubuntu-24.04
    steps:
      - run: echo modules

  groupe:
$corps

  structure:
    needs:
      - modules
      - groupe
    steps:
      - run: echo fin
YAML
}

appele() {  # <dépôt> [corps après « jobs: »]
  local corps="${2:-  groupe-1:
    runs-on: ubuntu-24.04
    steps:
      - name: Canari — premier
        run: |
          # @plante
          sed -i s/a/b/ src/m.php

  # Un commentaire entre deux jobs appelés.
  groupe-2:
    runs-on: ubuntu-24.04
    steps:
      - run: echo second}"
  cat > "$1/.github/workflows/structure-groupe.yml" <<YAML
# En-tête du fichier appelé : il ne passe pas dans la vue.
name: structure-groupe
on:
  workflow_call:
permissions:
  contents: read

jobs:
$corps
YAML
}

voir() {  # <dépôt> [arguments] : RC, SORTIE (la vue), ERREUR
  local d="$1"; shift
  RC=0
  SORTIE="$(cd "$d" && bash scripts/ci-vue.sh "$@" 2>"$BAC/erreur")" || RC=$?
  ERREUR="$(cat "$BAC/erreur")"
}

refus() {  # <libellé> <motif attendu dans la raison>
  if [ "$RC" != 0 ] && grep -q -- "$2" <<< "$ERREUR"; then
    ok "$1 : refusé, et la raison le nomme"
  else
    nok "$1 : attendu un refus nommant « $2 » (code $RC) — $ERREUR"
  fi
  if [ -z "$SORTIE" ]; then
    ok "$1 : aucune ligne de vue sur la sortie"
  else
    nok "$1 : $(wc -l <<< "$SORTIE") ligne(s) de vue rendue(s) malgré le refus"
  fi
}

# ── 1. La vue ────────────────────────────────────────────────────────────────
echo "▸ les jobs appelés reviennent à la place du job appelant"
depot vue; appelant "$D"; appele "$D"
voir "$D"
ATTENDU='name: structure
jobs:
  modules:
    runs-on: ubuntu-24.04
    steps:
      - run: echo modules

  groupe-1:
    needs: modules
    if: needs.modules.outputs.groupe == '"'"'true'"'"'
    runs-on: ubuntu-24.04
    steps:
      - name: Canari — premier
        run: |
          # @plante
          sed -i s/a/b/ src/m.php

  # Un commentaire entre deux jobs appelés.
  groupe-2:
    needs: modules
    if: needs.modules.outputs.groupe == '"'"'true'"'"'
    runs-on: ubuntu-24.04
    steps:
      - run: echo second

  structure:
    needs:
      - modules
      - groupe
    steps:
      - run: echo fin'
if [ "$RC" = 0 ] && [ "$SORTIE" = "$ATTENDU" ]; then
  ok "la vue est le texte attendu, ligne pour ligne"
else
  nok "la vue diffère du texte attendu (code $RC)"
  diff <(printf '%s\n' "$ATTENDU") <(printf '%s\n' "$SORTIE") >&2
fi

echo "▸ un commentaire du job appelant décrit l'appel : il reste hors de la vue"
depot commentaire
appelant "$D" "    # Pourquoi ce groupe est ailleurs.
    needs: modules
    if: needs.modules.outputs.groupe == 'true'
    uses: ./.github/workflows/structure-groupe.yml"
appele "$D"
voir "$D"
if [ "$RC" = 0 ] && [ "$SORTIE" = "$ATTENDU" ]; then
  ok "même vue qu'au cas précédent"
else
  nok "le commentaire du job appelant change la vue (code $RC)"
fi

echo "▸ un job appelant sans \`if:\` n'en donne aucun à ses jobs"
depot sans-if
appelant "$D" "    needs: modules
    uses: ./.github/workflows/structure-groupe.yml"
appele "$D"
voir "$D"
if [ "$RC" = 0 ] && ! grep -q '^    if:' <<< "$SORTIE" && [ "$(grep -c '^    needs: modules$' <<< "$SORTIE")" = 2 ]; then
  ok "la vue n'invente pas de \`if:\`, et reporte le \`needs:\` sur les deux jobs"
else
  nok "la vue d'un job appelant sans \`if:\` n'est pas fidèle (code $RC)"
fi

echo "▸ témoin : sans job appelant, la vue est le fichier, octet pour octet"
depot temoin
printf 'name: x\njobs:\n  seul:\n    runs-on: ubuntu-24.04\n    steps:\n      - uses: actions/checkout@v4\n      - run: echo ok\n' \
  > "$D/.github/workflows/structure.yml"
if (cd "$D" && bash scripts/ci-vue.sh | cmp -s - .github/workflows/structure.yml); then
  ok "un \`uses:\` d'étape n'est pas pris pour un appel de workflow"
else
  nok "la vue d'un workflow sans job appelant diffère de son fichier"
fi

echo "▸ deux fichiers appelés dans le même workflow : chacun donne SES portes"
# 🔑 Pourquoi ce cas. Les cas d'au-dessus n'éprouvent qu'un seul job appelant.
# La boucle de `ci-vue.sh` en traite autant qu'il y en a, mais tant qu'aucun banc
# ne le montre, « elle devrait marcher » n'est pas « elle marche » — et le jour
# où un second groupe sort, c'est la vue des deux qui sert de périmètre aux
# contrôles. Ce cas donne aux deux appelants des portes DIFFÉRENTES : une vue qui
# recopierait celles du premier sur les jobs du second passerait les cas d'au-dessus.
depot deux
cat > "$D/.github/workflows/structure.yml" <<'YAML'
name: structure
jobs:
  modules:
    runs-on: ubuntu-24.04
    steps:
      - run: echo modules

  groupe:
    needs: modules
    if: needs.modules.outputs.groupe == 'true'
    uses: ./.github/workflows/structure-groupe.yml

  autre:
    needs: [modules, groupe]
    if: needs.modules.outputs.autre == 'true'
    uses: ./.github/workflows/structure-autre.yml

  structure:
    needs:
      - modules
      - groupe
      - autre
    steps:
      - run: echo fin
YAML
appele "$D"
cat > "$D/.github/workflows/structure-autre.yml" <<'YAML'
# En-tête du second fichier appelé.
name: structure-autre
on:
  workflow_call:
permissions:
  contents: read

jobs:
  autre-1:
    runs-on: ubuntu-24.04
    steps:
      - run: echo autre
YAML
voir "$D"
ATTENDU_DEUX='name: structure
jobs:
  modules:
    runs-on: ubuntu-24.04
    steps:
      - run: echo modules

  groupe-1:
    needs: modules
    if: needs.modules.outputs.groupe == '"'"'true'"'"'
    runs-on: ubuntu-24.04
    steps:
      - name: Canari — premier
        run: |
          # @plante
          sed -i s/a/b/ src/m.php

  # Un commentaire entre deux jobs appelés.
  groupe-2:
    needs: modules
    if: needs.modules.outputs.groupe == '"'"'true'"'"'
    runs-on: ubuntu-24.04
    steps:
      - run: echo second

  autre-1:
    needs: [modules, groupe]
    if: needs.modules.outputs.autre == '"'"'true'"'"'
    runs-on: ubuntu-24.04
    steps:
      - run: echo autre

  structure:
    needs:
      - modules
      - groupe
      - autre
    steps:
      - run: echo fin'
if [ "$RC" = 0 ] && [ "$SORTIE" = "$ATTENDU_DEUX" ]; then
  ok "les deux fichiers appelés reviennent, chacun avec les portes de son appelant"
else
  nok "la vue à deux fichiers appelés diffère du texte attendu (code $RC)"
  diff <(printf '%s\n' "$ATTENDU_DEUX") <(printf '%s\n' "$SORTIE") >&2
fi
if ! grep -q '^    uses: \./\.github/workflows/' <<< "$SORTIE"; then
  ok "aucun job appelant ne reste dans la vue"
else
  nok "un \`uses:\` de workflow survit dans la vue"
fi

# ── 2. Les refus ─────────────────────────────────────────────────────────────
echo "▸ ce que la vue refuse"
depot absent; appelant "$D"
voir "$D"; refus "fichier appelé absent" "n'existe pas"

depot sans-job; appelant "$D"; appele "$D" "  # plus aucun job ici"
voir "$D"; refus "fichier appelé sans job" "aucun job"

depot sans-call; appelant "$D"
printf 'name: x\non:\n  push:\njobs:\n  groupe-1:\n    runs-on: ubuntu-24.04\n    steps:\n      - run: echo ok\n' \
  > "$D/.github/workflows/structure-groupe.yml"
voir "$D"; refus "fichier appelé sans workflow_call" "workflow_call"

depot collision; appelant "$D"
appele "$D" "  groupe-1:
    if: github.ref == 'refs/heads/main'
    runs-on: ubuntu-24.04
    steps:
      - run: echo ok"
voir "$D"; refus "job appelé qui porte déjà son \`if:\`" "porte déjà"

depot cle-inconnue
appelant "$D" "    needs: modules
    uses: ./.github/workflows/structure-groupe.yml
    with:
      cible: prod"
appele "$D"
voir "$D"; refus "job appelant avec \`with:\`" "with"

depot cascade; appelant "$D"
appele "$D" "  groupe-1:
    uses: ./.github/workflows/autre.yml"
voir "$D"; refus "fichier appelé qui appelle à son tour" "à son tour"

depot introuvable
voir "$D"; refus "workflow de départ absent" "introuvable"

# ── 3. Le dépôt réel ─────────────────────────────────────────────────────────
echo "▸ témoin : le dépôt réel"
if [ "$SOUS_TEST" != "$RACINE/scripts/ci-vue.sh" ]; then
  ok "témoin sauté : le script sous test n'est pas celui du dépôt"
else
  RC=0
  VUE="$(bash "$SOUS_TEST" 2>&1)" || RC=$?
  appeles=$(grep -cE '^    uses: \./\.github/workflows/' "$RACINE/.github/workflows/structure.yml" || true)
  restes=$(grep -cE '^    uses: \./\.github/workflows/' <<< "$VUE" || true)
  if [ "$RC" = 0 ] && [ "$restes" = 0 ]; then
    ok "la vue se construit, et ses $appeles job(s) appelant(s) y sont remplacés"
  else
    nok "la vue du dépôt réel échoue ou garde $restes job(s) appelant(s) (code $RC)"
  fi
fi

echo
echo "$reussites propriété(s) tenue(s), $echecs en échec."
[ "$echecs" = 0 ]
