#!/usr/bin/env bash
#
# Chaque fichier de workflow tient-il sous la taille que la forge accepte de lancer ?
#
# Au-delà de 500 KB, un fichier de `.github/workflows/` ne déclenche plus aucune
# exécution : la forge le refuse au chargement, sans lancer un seul job. Aucun
# contrôle logé DANS ce fichier ne peut donc le dire. Mesuré le 29/11/2026 :
# `structure.yml` à 534 964 octets, le contrôle exigé sur `main` muet sur `dev`.
#
# 🔑 **Le seuil est sous la limite, pas dessus.** La documentation dit « 500 KB »
# sans dire si le kilo vaut 1 000 ou 1 024 octets : le rouge se place à 450 000,
# sous la lecture la plus stricte, et l'alerte à 400 000 — c'est le moment de
# sortir un groupe de jobs dans un fichier appelé (`scripts/ci-vue.sh`).
#
# Usage : scripts/check-taille-workflows.sh [dossier]   (défaut : .github/workflows)
# Sortie : 0 si chaque fichier est sous le seuil rouge, 1 sinon — et 1 si le
#          dossier ne porte aucun workflow, pour ne pas rendre vert sans avoir lu.

set -uo pipefail

ROUGE=450000
ALERTE=400000

if [ -n "${1:-}" ]; then
  DOSSIER="$1"
else
  cd "$(dirname "$0")/.." || exit 1
  DOSSIER=.github/workflows
fi

[ -d "$DOSSIER" ] || { echo "✗ dossier introuvable : $DOSSIER"; exit 1; }

echo "▸ taille des workflows de $DOSSIER (rouge à $ROUGE octets, alerte à $ALERTE)"

lus=0 rouges=0 alertes=0
for f in "$DOSSIER"/*.yml "$DOSSIER"/*.yaml; do
  [ -f "$f" ] || continue
  octets=$(wc -c < "$f") || { echo "  ✗ $(basename "$f") : illisible"; rouges=$((rouges + 1)); continue; }
  lus=$((lus + 1))
  if [ "$octets" -ge "$ROUGE" ]; then
    printf '  ✗ %-34s %7d octets — la forge refuse un fichier de plus de 500 KB\n' "$(basename "$f")" "$octets"
    rouges=$((rouges + 1))
  elif [ "$octets" -ge "$ALERTE" ]; then
    printf '  ⚠ %-34s %7d octets — à découper avant le prochain ajout\n' "$(basename "$f")" "$octets"
    [ -n "${GITHUB_ACTIONS:-}" ] && echo "::warning file=$f::$octets octets : ce workflow approche la taille que la forge refuse de lancer (500 KB)"
    alertes=$((alertes + 1))
  else
    printf '  ✓ %-34s %7d octets\n' "$(basename "$f")" "$octets"
  fi
done

if [ "$lus" = 0 ]; then
  echo "✗ aucun workflow lu dans $DOSSIER : rien n'a été mesuré."
  exit 1
fi
if [ "$rouges" -gt 0 ]; then
  echo "✗ $rouges workflow(s) au-delà du seuil sur $lus."
  exit 1
fi
suite=""
[ "$alertes" -gt 0 ] && suite=" — $alertes en alerte"
echo "✓ les $lus workflow(s) tiennent sous le seuil$suite."
