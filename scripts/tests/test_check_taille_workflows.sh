#!/bin/bash
# Banc de `check-taille-workflows.sh` — le seuil a-t-il été vu rougir ?
#
# La garde rend vert tant que les fichiers sont petits, c'est-à-dire presque
# toujours : son vert ne prouve rien tant qu'un fichier trop gros ne l'a pas
# fait rougir. Chaque cas pose le défaut, puis un témoin.
#
# Usage : bash scripts/tests/test_check_taille_workflows.sh
#   TAILLE_SOUS_TEST=<fichier> rejoue le banc contre une autre version du script.
# Sortie : 0 si toutes les propriétés tiennent.

set -uo pipefail

ICI="$(cd "$(dirname "$0")" && pwd)"
RACINE="$(cd "$ICI/../.." && pwd)"
SOUS_TEST="${TAILLE_SOUS_TEST:-$RACINE/scripts/check-taille-workflows.sh}"
[ -r "$SOUS_TEST" ] || { echo "script introuvable : $SOUS_TEST" >&2; exit 1; }

BAC=$(mktemp -d)
trap 'rm -rf "$BAC"' EXIT

echecs=0 reussites=0
ok()  { echo "  ✓ $1"; reussites=$((reussites + 1)); }
nok() { echo "  ✗ $1" >&2; echecs=$((echecs + 1)); }

mesurer() {  # <dossier> : RC et SORTIE
  RC=0
  SORTIE="$(bash "$SOUS_TEST" "$1" 2>&1)" || RC=$?
}

poser() {  # <dossier> <nom> <octets>
  mkdir -p "$1"
  truncate -s "$3" "$1/$2"
}

echo "▸ un workflow au seuil rougit, et il est nommé"
poser "$BAC/gros" petit.yml 2000
poser "$BAC/gros" enorme.yml 450000
mesurer "$BAC/gros"
if [ "$RC" = 1 ] && grep -q '✗ enorme.yml' <<< "$SORTIE"; then
  ok "450 000 octets : rouge, sur le fichier fautif"
else
  nok "450 000 octets n'ont pas rougi sur leur fichier (code $RC)"
fi
if grep -q '✓ petit.yml' <<< "$SORTIE"; then
  ok "témoin : son voisin de 2 000 octets reste vert"
else
  nok "témoin : le voisin de 2 000 octets n'est pas annoncé vert"
fi

echo "▸ un octet sous le seuil ne rougit pas, mais alerte"
poser "$BAC/bord" limite.yml 449999
mesurer "$BAC/bord"
if [ "$RC" = 0 ] && grep -q '⚠ limite.yml' <<< "$SORTIE"; then
  ok "449 999 octets : code 0, et une alerte"
else
  nok "449 999 octets : attendu code 0 et une alerte (code $RC)"
fi

echo "▸ l'alerte commence à 400 000 octets, pas avant"
poser "$BAC/alerte" a.yml 400000
poser "$BAC/alerte" b.yml 399999
mesurer "$BAC/alerte"
if [ "$RC" = 0 ] && grep -q '⚠ a.yml' <<< "$SORTIE" && grep -q '✓ b.yml' <<< "$SORTIE"; then
  ok "400 000 alerte, 399 999 reste vert"
else
  nok "le seuil d'alerte n'est pas à 400 000 (code $RC)"
fi

echo "▸ l'extension .yaml est lue aussi"
poser "$BAC/yaml" enorme.yaml 500000
mesurer "$BAC/yaml"
if [ "$RC" = 1 ]; then ok "un .yaml trop gros rougit"; else nok "un .yaml de 500 000 octets passe (code $RC)"; fi

echo "▸ un dossier sans workflow ne rend pas vert"
mkdir -p "$BAC/vide"
: > "$BAC/vide/LISEZ-MOI.txt"
mesurer "$BAC/vide"
if [ "$RC" = 1 ]; then ok "aucun fichier lu : rouge"; else nok "aucun fichier lu, et pourtant code $RC"; fi
mesurer "$BAC/absent"
if [ "$RC" = 1 ]; then ok "dossier absent : rouge"; else nok "dossier absent, et pourtant code $RC"; fi

echo "▸ témoin : le dépôt réel"
if [ "$SOUS_TEST" != "$RACINE/scripts/check-taille-workflows.sh" ]; then
  ok "témoin sauté : le script sous test n'est pas celui du dépôt"
else
  RC=0
  SORTIE="$(bash "$SOUS_TEST" 2>&1)" || RC=$?
  if [ "$RC" = 0 ] && grep -q 'structure.yml' <<< "$SORTIE"; then
    ok "le dépôt réel est vert, et structure.yml est lu"
  else
    nok "le dépôt réel rougit ou ne lit pas structure.yml (code $RC)"
  fi
fi

echo
echo "$reussites propriété(s) tenue(s), $echecs en échec."
[ "$echecs" = 0 ]
