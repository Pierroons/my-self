#!/usr/bin/env bash
#
# Banc de `ci-cout-etapes.sh` — l'outil lit-il toutes les étapes, et refuse-t-il
# de conclure quand il n'a rien mesuré ?
#
# 🔑 **Pourquoi ce banc existe.** L'outil sert à décider d'un plafond de durée
# sans rejouer un canari pendant cinquante minutes. S'il lit une page sur deux,
# ou s'il compte une étape non jouée comme instantanée, il rend un « pire
# relevé » plus bas que la réalité — et un plafond calculé dessus coupera en
# production ce qu'il croyait large. Le silence est le mode de panne à craindre,
# pas l'erreur bruyante.
#
# Aucun appel à la forge : chaque cas injecte son JSON par `CI_COUT_SOURCE`.
#
# Usage : bash scripts/tests/test_ci_cout_etapes.sh
#   CI_COUT_SOUS_TEST=<fichier> rejoue le banc contre une autre version de l'outil.
# Sortie : 0 si toutes les propriétés tiennent.

set -uo pipefail

RACINE="$(cd "$(dirname "$0")/../.." && pwd)"
SOUS_TEST="${CI_COUT_SOUS_TEST:-$RACINE/scripts/ci-cout-etapes.sh}"
[ -r "$SOUS_TEST" ] || { echo "outil introuvable : $SOUS_TEST" >&2; exit 1; }

BAC=$(mktemp -d)
trap 'rm -rf "$BAC"' EXIT

echecs=0 reussites=0
ok()  { echo "  ✓ $1"; reussites=$((reussites + 1)); }
nok() { echo "  ✗ $1" >&2; echecs=$((echecs + 1)); }

RC=0
lance() {
  RC=0
  CI_COUT_SOURCE="$1" bash "$SOUS_TEST" "${@:2}" > "$BAC/sortie" 2>"$BAC/erreur" || RC=$?
}
contient() { grep -qF "$1" "$BAC/sortie" || grep -qF "$1" "$BAC/erreur"; }

# Une étape : nom, début, fin, conclusion. Les dates sont au format de l'API.
etape() { printf '{"name":"%s","started_at":"2026-12-03T10:%02d:%02dZ","completed_at":"2026-12-03T10:%02d:%02dZ","conclusion":"success"}' "$1" "$(( $2 / 60 ))" "$(( $2 % 60 ))" "$(( $3 / 60 ))" "$(( $3 % 60 ))"; }

# ── 1. Une étape au seuil est nommée, et le code vaut 1 ─────────────────────
echo "▸ ce qui atteint le seuil est nommé, et l'outil le dit par son code"
cat > "$BAC/un.json" <<JSON
{"jobs":[{"name":"lab-3","steps":[
  $(etape "Canari — lourd" 0 1000),
  $(etape "Garde-fou — léger" 1000 1060)
]}]}
JSON
lance "$BAC/un.json"
if [ "$RC" = 1 ] && contient "Canari — lourd"; then
  ok "l'étape au seuil est listée, et le code vaut 1"
else
  nok "attendu code 1 et l'étape nommée (code $RC)"
fi
if ! contient "Garde-fou — léger"; then
  ok "ce qui est sous le seuil ne fait pas de bruit"
else
  nok "une étape sous le seuil est listée sans --toutes"
fi
lance "$BAC/un.json" --toutes
if contient "Garde-fou — léger" && contient "Canari — lourd"; then
  ok "--toutes montre aussi ce qui est sous le seuil"
else
  nok "--toutes ne montre pas tout"
fi
lance "$BAC/un.json" --seuil 2000
if [ "$RC" = 0 ] && contient "le pire relevé est 1000 s"; then
  ok "un seuil plus haut rend 0, en nommant le pire relevé"
else
  nok "attendu code 0 et le pire relevé nommé (code $RC)"
fi

# ── 2. Le piège de la pagination ────────────────────────────────────────────
# `gh api --paginate` colle un objet par page, chacun avec sa clé `jobs`. Un
# dépouillement naïf ne lirait que la première page et rendrait un « pire
# relevé » tiré de la moitié des jobs — sans que rien ne le dise. Mesuré sur ce
# dépôt : 59 check-runs là où une requête nue en montrait 30.
echo "▸ toutes les pages sont lues, pas seulement la première"
cat > "$BAC/pages.json" <<JSON
{"jobs":[{"name":"page-1","steps":[$(etape "Canari — page 1" 0 100)]}]}
{"jobs":[{"name":"page-2","steps":[$(etape "Canari — page 2" 0 1500)]}]}
JSON
lance "$BAC/pages.json" --toutes
if contient "Canari — page 1" && contient "Canari — page 2"; then
  ok "les jobs des deux pages sont lus"
else
  nok "une page a été perdue — le pire relevé serait faux"
fi
if [ "$RC" = 1 ] && contient "1500 s"; then
  ok "le pire relevé vient de la seconde page"
else
  nok "le pire relevé ignore la seconde page (code $RC)"
fi

# ── 3. Ce qui n'est pas du travail du dépôt ─────────────────────────────────
echo "▸ l'intendance de la forge est écartée, et une étape non jouée n'est pas 0 s"
cat > "$BAC/intendance.json" <<JSON
{"jobs":[{"name":"lab-1","steps":[
  $(etape "Set up job" 0 30),
  $(etape "Post Run actions/checkout@v4" 0 30),
  $(etape "Canari — réel" 0 120),
  {"name":"Canari — jamais joué","conclusion":"skipped"}
]}]}
JSON
lance "$BAC/intendance.json" --toutes
if ! contient "Set up job" && ! contient "Post Run"; then
  ok "les étapes d'intendance ne sont pas comptées"
else
  nok "l'intendance de la forge est listée comme du travail du dépôt"
fi
if contient "1 étape(s) mesurée(s)" && contient "1 sans date"; then
  ok "une étape non jouée est comptée à part, jamais comme 0 s"
else
  nok "une étape sans date est confondue avec une étape instantanée"
fi

# ── 4. Refuser de conclure vaut mieux qu'un vert ────────────────────────────
echo "▸ sans mesure, l'outil sort en 2 — il ne rend pas vert"
printf '{"jobs":[]}\n' > "$BAC/vide.json"
lance "$BAC/vide.json"
if [ "$RC" = 2 ]; then ok "une source sans job sort en 2"; else nok "source sans job : code $RC, attendu 2"; fi

printf '{"jobs":[{"name":"x","steps":[{"name":"rien","conclusion":"skipped"}]}]}\n' > "$BAC/sansdate.json"
lance "$BAC/sansdate.json"
if [ "$RC" = 2 ]; then ok "une source sans étape datée sort en 2"; else nok "aucune étape datée : code $RC, attendu 2"; fi

: > "$BAC/zero.json"
lance "$BAC/zero.json"
if [ "$RC" = 2 ]; then ok "une source vide sort en 2"; else nok "source vide : code $RC, attendu 2"; fi

lance "$BAC/un.json" --seuil douze
if [ "$RC" = 2 ]; then ok "un seuil non numérique sort en 2"; else nok "seuil non numérique : code $RC, attendu 2"; fi

# ── Verdict ─────────────────────────────────────────────────────────────────
echo
echo "$reussites propriété(s) tiennent, $echecs en échec."
[ "$echecs" -eq 0 ] || exit 1
