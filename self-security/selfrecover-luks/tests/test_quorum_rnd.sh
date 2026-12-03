#!/usr/bin/env bash
# La piste quorum (quorum-rnd/, R&D non activée) tient-elle ce qu'elle annonce ?
#
# 🔑 **L'invariant que ce banc fixe.** add-slot-via-quorum.sh reconstitue la clé
# maîtresse d'un volume à partir des parts des témoins, puis s'en sert pour ajouter le
# slot SelfRecover. Il doit trouver le setup-add du module, ne dire « à blanc, OK » que
# si la clé ouvre le volume, sortir en non-zéro sur un refus, et ne jamais laisser la
# clé maîtresse dans /run, quelle que soit la sortie. Le script Python du quorum doit
# s'importer depuis le dépôt, où le dérivateur est un dossier au-dessus.
#
# Ne demande PAS root, ni cryptsetup, ni pycryptodome : volume simulé, Python simulé
# pour la reconstitution, Shamir remplacé par un module vide pour l'import.
#
# Usage  : bash tests/test_quorum_rnd.sh
#          AJOUT=<copie plantée> KG=<copie plantée> bash tests/test_quorum_rnd.sh   (canari)
# Sortie : 0 si chaque cas rend le verdict attendu, 1 sinon.
set -uo pipefail

HERE="$(cd "$(dirname "$0")" && pwd)"
MODULE="$(cd "$HERE/.." && pwd)"
AJOUT="${AJOUT:-$MODULE/quorum-rnd/add-slot-via-quorum.sh}"
KG="${KG:-$MODULE/quorum-rnd/keyguard-luks-unlock.py}"
for f in "$AJOUT" "$KG"; do [ -r "$f" ] || { echo "❌ introuvable : $f"; exit 1; }; done

T="$(mktemp -d)"
trap 'find "$T" -mindepth 1 -delete; rmdir "$T"' EXIT
mkdir -p "$T/bin" "$T/mod/quorum-rnd" "$T/skg" "$T/racine/run"
cp "$AJOUT" "$T/mod/quorum-rnd/add-slot-via-quorum.sh"; chmod +x "$T/mod/quorum-rnd/add-slot-via-quorum.sh"
printf 'sel-de-banc\n' > "$T/skg/selfrecover_salt"

# ---------- les doublures ----------
# Un volume : « FAUX-LUKS <uuid> », puis l'empreinte sha256 de chaque clé qui l'ouvre.
cat > "$T/bin/cryptsetup" <<'EOF'
#!/usr/bin/env bash
set -u
cmd="${1:-}"; shift || true
case "$cmd" in
  isLuks) [ -f "$1" ] && head -1 "$1" | grep -q '^FAUX-LUKS ' ;;
  luksDump) tail -n +2 "$1" | awk '{ print "  " NR - 1 ": luks2" }' ;;
  open|luksOpen)
    kf=""; dev=""
    while [ $# -gt 0 ]; do
      case "$1" in --key-file) kf="$2"; shift ;; --key-file=*) kf="${1#*=}" ;; -*) ;; *) dev="$1" ;; esac; shift
    done
    tail -n +2 "$dev" | grep -qx "$(sha256sum < "$kf" | cut -c1-64)" || exit 2 ;;
  *) echo "faux cryptsetup : « $cmd » non simulé" >&2; exit 1 ;;
esac
EOF
# Le Python de la reconstitution : il lit le programme sur l'entrée, puis écrit la clé
# maîtresse (FAUX_MASTER, 32 octets) à l'endroit que le script lui donne. FAUX_QUORUM=ko :
# un témoin ne répond pas.
cat > "$T/bin/python-quorum" <<'EOF'
#!/bin/sh
cat > /dev/null
[ "${FAUX_QUORUM:-}" != ko ] || { echo "témoin injoignable" >&2; exit 1; }
printf '%s' "$FAUX_MASTER" > "$3"
EOF
# setup-add, là où le module le pose : il note son appel et sort avec FAUX_SETUP_CODE.
cat > "$T/setup-add" <<'EOF'
#!/bin/sh
printf '%s\n' "$*" >> "$TRACE"
exit "${FAUX_SETUP_CODE:-0}"
EOF
chmod 0755 "$T/bin/cryptsetup" "$T/bin/python-quorum" "$T/setup-add"
cp "$T/setup-add" "$T/mod/setup-add-selfrecover-slot.sh"

MASTER='0123456789abcdef0123456789abcdef'   # 32 octets
AUTRE='fedcba9876543210fedcba9876543210'
printf 'FAUX-LUKS banc-quorum\n%s\n' "$(printf '%s' "$MASTER" | sha256sum | cut -c1-64)" > "$T/vol.img"
MKF="$T/racine/run/keyguard/master.bin"

echec=0; total=0
lancer() {  # lancer <entrée standard> [VAR=valeur…] [-- arguments]
  local entree="$1"; shift; local vars=() args=()
  while [ $# -gt 0 ] && [ "$1" != -- ]; do vars+=("$1"); shift; done
  [ "${1:-}" = -- ] && { shift; args=("$@"); }
  : > "$T/trace"
  # Une clé maîtresse laissée par le cas d'avant ne se compte pas contre celui-ci.
  find "$T/racine/run" -name master.bin -delete 2>/dev/null
  SORTIE="$(printf '%b' "$entree" | env PATH="$T/bin:$PATH" SELFRECOVER_OUTILS="$T/bin" SELFRECOVER_RACINE="$T/racine" \
    KEYGUARD_DIR="$T/skg" LUKS_DEVICE="$T/vol.img" PYTHON="$T/bin/python-quorum" TRACE="$T/trace" \
    FAUX_MASTER="$MASTER" "${vars[@]}" timeout 60 bash "$T/mod/quorum-rnd/add-slot-via-quorum.sh" "${args[@]}" 2>&1)"
  CODE=$?
}
cas() {  # cas <libellé> <condition…>
  local libelle="$1"; shift
  total=$((total + 1))
  if "$@"; then printf '  ✅ %s\n' "$libelle"
  else
    printf '  ❌ %s (code %s)\n' "$libelle" "$CODE"
    printf '%s\n' "$SORTIE" | tail -5 | sed 's/^/        /'
    echec=1
  fi
}
code_est() { [ "$CODE" = "$1" ]; }
dit() { grep -q -- "$1" <<<"$SORTIE"; }
sans_master() { [ ! -e "$MKF" ]; }
appels() { grep -c . "$T/trace"; }

echo
echo "▸ script : $AJOUT"
echo

# Un setup-add aussi à côté du script, là où l'ancien chemin le cherchait : chaque cas
# atteint ainsi la logique qu'il juge, et seul le cas du chemin le retire.
cp "$T/setup-add" "$T/mod/quorum-rnd/setup-add-selfrecover-slot.sh"
echo "▸ L'ajout du slot, autorisé par la clé maîtresse"
lancer 'OUI\n' FAUX_SETUP_CODE=1
cas "⭐ setup-add en échec : sortie non nulle, et la clé maîtresse ne reste pas" \
  bash -c '[ "$1" != 0 ] && [ ! -e "$2" ]' _ "$CODE" "$MKF"
lancer 'non\n'
cas "⭐ confirmation refusée : code 1" code_est 1
cas "… rien n'est fait (ni clé maîtresse, ni setup-add)" bash -c '[ ! -e "$1" ] && [ "$2" = 0 ]' _ "$MKF" "$(appels)"
lancer 'OUI\n' FAUX_QUORUM=ko
cas "quorum indisponible : code 1, aucune clé maîtresse" bash -c '[ "$1" = 1 ] && [ ! -e "$2" ]' _ "$CODE" "$MKF"

echo
echo "▸ Le mode à blanc"
lancer '' -- --dry-run
cas "clé maîtresse qui ouvre le volume : code 0" code_est 0
cas "… effacée ensuite, aucun slot ajouté" bash -c '[ ! -e "$1" ] && [ "$2" = 0 ]' _ "$MKF" "$(appels)"
lancer '' FAUX_MASTER="$AUTRE" -- --dry-run
cas "⭐ clé maîtresse qui n'ouvre rien : code 1" code_est 1
cas "… et il le dit" dit "n'ouvre AUCUN slot"
cas "… effacée quand même" sans_master

echo
echo "▸ Le setup-add du module, un dossier au-dessus"
find "$T/mod/quorum-rnd" -maxdepth 1 -name setup-add-selfrecover-slot.sh -delete
lancer 'OUI\n'
cas "⭐ setup-add du module trouvé et appelé avec la clé maîtresse : code 0" \
  bash -c '[ "$1" = 0 ] && grep -q -- "--existing-keyfile" "$2"' _ "$CODE" "$T/trace"
cas "… la clé maîtresse est effacée" sans_master

echo
echo "▸ Le script Python du quorum s'importe depuis le dépôt"
# Shamir n'est pas installé partout : un module vide suffit, l'import seul est jugé.
mkdir -p "$T/stub/Crypto/Protocol"
: > "$T/stub/Crypto/__init__.py"; : > "$T/stub/Crypto/Protocol/__init__.py"
printf 'class Shamir:\n    pass\n' > "$T/stub/Crypto/Protocol/SecretSharing.py"
mkdir -p "$T/depot/quorum-rnd"
cp "$KG" "$T/depot/quorum-rnd/keyguard-luks-unlock.py"
cp "$MODULE/selfrecover_derive.py" "$T/depot/selfrecover_derive.py"
SORTIE="$(cd "$T" && PYTHONPATH="$T/stub" timeout 60 python3 -c '
import importlib.util, sys
spec = importlib.util.spec_from_file_location("kg", sys.argv[1])
kg = importlib.util.module_from_spec(spec); spec.loader.exec_module(kg)
print("label", kg.LABEL_DERIVATION)' "$T/depot/quorum-rnd/keyguard-luks-unlock.py" 2>&1)"; CODE=$?
find "$T/depot" -name __pycache__ -type d -exec find {} -mindepth 1 -delete \; -prune 2>/dev/null
cas "⭐ keyguard-luks-unlock.py trouve le dérivateur un dossier au-dessus" bash -c '[ "$1" = 0 ] && grep -q "^label disk$" <<<"$2"' _ "$CODE" "$SORTIE"

echo
if [ "$echec" -eq 0 ]; then
  printf '✅ %d/%d — la piste quorum trouve ses pièces, dit son échec, et n efface jamais trop tard.\n' "$total" "$total"
  exit 0
fi
printf '❌ des cas ont rendu le mauvais verdict (%d cas joués).\n' "$total"
exit 1
