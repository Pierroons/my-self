#!/usr/bin/env bash
# `verifie-slots.sh` dit-il vrai sur ce qui ouvre quoi ?
#
# 🔑 **L'invariant que ce banc fixe.** Le marqueur `format-slot` prouve un enrôlement le
# jour où il a eu lieu, pas aujourd'hui. Le seul autre témoin est un redémarrage, le geste
# qui enferme dehors s'il échoue : l'outil qui répond avant doit lire la configuration
# en service (label, format de chaque volume, longueur de clé), juger chaque volume
# enrôlé et lui seul, et prouver sur chacun qu'une phrase fausse est refusée.
#
# Ne demande PAS root ni cryptsetup : volumes simulés (un fichier, une empreinte par
# slot), dérivateur simulé qui dépend du label, du sel et du format comme le vrai.
#
# Usage  : bash tests/test_verifie_slots.sh
#          VS=<copie plantée> bash tests/test_verifie_slots.sh   (canari)
# Sortie : 0 si chaque cas rend le verdict attendu, 1 sinon.
set -uo pipefail

HERE="$(cd "$(dirname "$0")" && pwd)"
MODULE="$(cd "$HERE/.." && pwd)"
VS="${VS:-$MODULE/verifie-slots.sh}"
[ -r "$VS" ] || { echo "❌ script introuvable : $VS"; exit 1; }

BANC="$(mktemp -d)"
trap 'find "$BANC" -mindepth 1 -delete; rmdir "$BANC"' EXIT
mkdir -p "$BANC/bin" "$BANC/skg" "$BANC/outil"
# L'outil sous banc est posé à côté d'une copie de format-slot.sh, comme dans le module :
# une copie plantée hors du module (canari) se juge alors sur sa plantation, et non sur
# la table qu'elle ne trouverait pas à côté d'elle.
cp "$VS" "$BANC/outil/verifie-slots.sh" && cp "$MODULE/format-slot.sh" "$BANC/outil/format-slot.sh" \
  || { echo "❌ copie de l'outil sous banc"; exit 1; }

# ---------- les doublures ----------
# Un volume : « FAUX-LUKS <uuid> <luks1|luks2> », puis une ligne par slot — l'empreinte
# sha256 de la clé qui l'ouvre, ou « - » pour un slot vide. FAUX_TOUT_OUVRE=<nom de
# fichier> : ce volume accepte n'importe quelle clé (un test qui répond toujours oui).
# FAUX_OPEN_CODE=<n> : `open` sort en n, la clé lue (une panne, pas un refus).
cat > "$BANC/bin/cryptsetup" <<'EOF'
#!/usr/bin/env bash
set -u
est_luks() { [ -f "$1" ] && head -1 "$1" | grep -q '^FAUX-LUKS '; }
cmd="${1:-}"; shift || true
case "$cmd" in
  isLuks)   est_luks "$1" ;;
  luksUUID) est_luks "$1" || exit 1; head -1 "$1" | cut -d' ' -f2 ;;
  luksDump)
    est_luks "$1" || exit 1
    type="$(head -1 "$1" | cut -d' ' -f3)"; n=0
    echo "LUKS header information"
    [ "$type" = luks1 ] || echo "Keyslots:"
    while read -r e; do
      if [ "$type" = luks1 ]; then
        [ "$e" = - ] && echo "Key Slot $n: DISABLED" || echo "Key Slot $n: ENABLED"
      else
        [ "$e" = - ] || echo "  $n: luks2"
      fi
      n=$((n + 1))
    done < <(tail -n +2 "$1")
    [ "$type" = luks1 ] || { echo "Digests:"; echo "  0: pbkdf2"; } ;;
  open)
    essai=""; kf=""; kfs=""; slot=""; dev=""
    while [ $# -gt 0 ]; do
      case "$1" in
        --test-passphrase) essai=1 ;;
        --key-file=*) kf="${1#*=}" ;;
        --key-file) kf="$2"; shift ;;
        --keyfile-size=*) kfs="${1#*=}" ;;
        --key-slot) slot="$2"; shift ;;
        -*) ;;
        *) dev="$1" ;;
      esac; shift
    done
    [ -n "$essai" ] || exit 1
    est_luks "$dev" || exit 1
    # La clé se lit d'abord, comme le vrai la lit : sortir sans la lire laisse le
    # dérivateur écrire dans un tube fermé.
    if [ -z "$kf" ] || [ "$kf" = - ]; then src=/dev/stdin; else src="$kf"; fi
    if [ -n "$kfs" ]; then e="$(head -c "$kfs" "$src" | sha256sum | cut -c1-64)"
    else e="$(sha256sum < "$src" | cut -c1-64)"; fi
    [ -z "${FAUX_OPEN_CODE:-}" ] || exit "$FAUX_OPEN_CODE"
    [ "$(basename "$dev")" != "${FAUX_TOUT_OUVRE:-//}" ] || exit 0
    # Comme le vrai : 2 pour une phrase refusée, rien d'autre.
    if [ -n "$slot" ]; then [ "$(sed -n "$((slot + 2))p" "$dev")" = "$e" ] || exit 2
    else tail -n +2 "$dev" | grep -qx "$e" || exit 2; fi ;;
  *) echo "faux cryptsetup : « $cmd » non simulé" >&2; exit 1 ;;
esac
EOF
# Le dérivateur : une clé qui dépend du format, du label, du sel et de la phrase.
# FAUX_DERIVE_ECHEC=<motif> : il échoue sur une phrase qui contient ce motif.
cat > "$BANC/bin/derive" <<'EOF'
#!/bin/sh
sel=""; label=""; fmt=""
while [ $# -gt 0 ]; do
  case "$1" in --salt-file) sel="$(cat "$2")"; shift ;; --label) label="$2"; shift ;; --format) fmt="$2"; shift ;; esac
  shift
done
p="$(cat)"
case "$p" in *"${FAUX_DERIVE_ECHEC:-//jamais//}"*) exit 1 ;; esac
h="$(printf '%s|%s|%s|%s' "$fmt" "$label" "$sel" "$p" | sha256sum | cut -c1-64)"
case "$fmt" in hex) printf '%s' "$h" ;; raw) printf '%s' "$h" | cut -c1-32 | tr -d '\n' ;; *) exit 2 ;; esac
EOF
chmod 0755 "$BANC/bin/cryptsetup" "$BANC/bin/derive"

# ---------- le décor ----------
S="$BANC/skg"
printf 'sel-de-banc\n' > "$S/selfrecover_salt"
cp "$BANC/bin/derive" "$S/selfrecover_derive_c"
cp "$MODULE/selfrecover-keyscript.sh" "$S/selfrecover-keyscript.sh"
cp "$MODULE/format-slot.sh" "$S/format-slot.sh"
RECOVER='phrase recover de banc'; NATIVE='phrase native de banc'

empreinte() { sha256sum | cut -c1-64; }
cle_recover() {  # cle_recover <phrase> <format> [label] : l'empreinte du slot qu'elle ouvre
  printf '%s' "$1" | "$BANC/bin/derive" --salt-file "$S/selfrecover_salt" --label "${3:-disk}" --format "$2" | empreinte
}
volume() {  # volume <fichier> <uuid> <type> <empreinte de slot…>
  local f="$1" u="$2" t="$3"; shift 3
  { printf 'FAUX-LUKS %s %s\n' "$u" "$t"; printf '%s\n' "$@"; } > "$f"
}
N0="$(printf '%s' "$NATIVE" | empreinte)"

echec=0; total=0
lancer() {  # lancer <mode> <entrée standard> [VAR=valeur…]
  local mode="$1" entree="$2"; shift 2
  SORTIE="$(printf '%b' "$entree" | env PATH="$BANC/bin:$PATH" SELFRECOVER_OUTILS="$BANC/bin" \
    SKG="$S" CRYPTTAB="$BANC/crypttab" "$@" timeout 60 bash "$BANC/outil/verifie-slots.sh" "$mode" 2>&1)"
  CODE=$?
}
cas() {  # cas <libellé> <code attendu> <motif attendu|-->
  total=$((total + 1))
  if [ "$CODE" = "$2" ] && { [ "$3" = -- ] || grep -q -- "$3" <<<"$SORTIE"; }; then
    printf '  ✅ %s\n' "$1"
  else
    printf '  ❌ %s (code %s, attendu %s)\n' "$1" "$CODE" "$2"
    printf '%s\n' "$SORTIE" | tail -6 | sed 's/^/        /'
    echec=1
  fi
}

echo
echo "▸ outil : $VS"
echo

# ---------------------------------------------------------------------------
echo "▸ Le cas sain, et la phrase fausse"
volume "$BANC/racine.img" aaaa-racine luks2 "$N0" "$(cle_recover "$RECOVER" hex)"
printf 'aaaa-racine hex\n' > "$S/format-slot"
printf 'racine UUID=aaaa-racine none luks,keyscript=/etc/selfkeyguard/selfrecover-keyscript.sh\n' > "$BANC/crypttab"
# La source UUID= se résout par /dev/disk/by-uuid ; le banc nomme le fichier directement.
sed -i "s|UUID=aaaa-racine|$BANC/racine.img|" "$BANC/crypttab"
lancer --eprouve "$RECOVER\n"
cas "phrase Recover juste : OUVRE, code 0" 0 "racine : OUVRE"
lancer --eprouve "pas la bonne\n"
cas "phrase fausse : refuse, code 1" 1 "racine : refuse"

echo
echo "▸ La configuration se lit, elle ne se suppose pas"
# Un label autre que celui du dépôt, déclaré par le keyscript en service.
sed -i 's/^LABEL_DERIVATION=disk$/LABEL_DERIVATION=autre/' "$S/selfrecover-keyscript.sh"
volume "$BANC/racine.img" aaaa-racine luks2 "$N0" "$(cle_recover "$RECOVER" hex autre)"
lancer --eprouve "$RECOVER\n"
cas "⭐ label déclaré LABEL_DERIVATION=autre : la dérivation le suit" 0 "racine : OUVRE"
cp "$MODULE/selfrecover-keyscript.sh" "$S/selfrecover-keyscript.sh"
volume "$BANC/racine.img" aaaa-racine luks2 "$N0" "$(cle_recover "$RECOVER" hex)"
# Un commentaire qui cite --format raw AVANT la ligne exécutée : seule celle-ci compte.
sed -i '2i # ancienne forme : --format raw' "$S/selfrecover-keyscript.sh"
: > "$S/format-slot"
lancer --eprouve "$RECOVER\n"
cas "⭐ format du keyscript : le commentaire « --format raw » ne compte pas" 0 "racine : OUVRE   (format hex, pas au marqueur"
cp "$MODULE/selfrecover-keyscript.sh" "$S/selfrecover-keyscript.sh"
# Une migration raw → hex : le marqueur porte deux lignes, la dernière fait foi.
printf 'aaaa-racine raw\naaaa-racine hex\n' > "$S/format-slot"
lancer --eprouve "$RECOVER\n"
cas "⭐ marqueur à deux lignes (raw puis hex) : la dernière fait foi" 0 "racine : OUVRE   (format hex, marqueur)"
printf 'aaaa-racine hex\n' > "$S/format-slot"
sed -i '/^LABEL_DERIVATION=/d' "$S/selfrecover-keyscript.sh"
lancer --eprouve "$RECOVER\n"
cas "keyscript sans LABEL_DERIVATION : la configuration ne se lit pas, code 2" 2 "label de dérivation"
cp "$MODULE/selfrecover-keyscript.sh" "$S/selfrecover-keyscript.sh"

echo
echo "▸ Chaque volume enrôlé, et lui seul ; la contre-épreuve sur chacun"
# Un swap chiffré à la volée en tête de crypttab, puis la racine, qui accepte tout.
{ printf 'swap /dev/urandom /dev/urandom swap,cipher=aes-xts-plain64\n'; cat "$BANC/crypttab"; } > "$BANC/crypttab.2"
mv "$BANC/crypttab.2" "$BANC/crypttab"
lancer --eprouve "$RECOVER\n" FAUX_TOUT_OUVRE=racine.img
cas "⭐ la racine accepte une phrase fausse : la contre-épreuve la voit, code 2" 2 "acceptée sur : racine"
lancer --eprouve "$RECOVER\n"
cas "le swap à la volée est nommé, non compté" 0 "ignoré : swap"
# Le dérivateur échoue sur la phrase fausse : la contre-épreuve n'a rien éprouvé.
lancer --eprouve "$RECOVER\n" FAUX_DERIVE_ECHEC=temoin-faux
cas "⭐ dérivateur en échec sur la contre-épreuve : rien n'est prouvé, code 2" 2 "l'épreuve n'a pas eu lieu sur : racine(contre-épreuve)"
# Un volume secondaire ouvert par son seul fichier-clé : pas de slot Recover inscrit.
printf 'contenu du fichier-cle' > "$BANC/data.key"
volume "$BANC/donnees.img" bbbb-donnees luks2 "$N0" "$(empreinte < "$BANC/data.key")"
printf 'donnees %s %s luks\n' "$BANC/donnees.img" "$BANC/data.key" >> "$BANC/crypttab"
lancer --eprouve "$RECOVER\n"
cas "⭐ volume sans slot Recover inscrit : non éprouvé, la racine décide (code 0)" 0 "donnees : pas de slot Recover inscrit"
# Le même volume, inscrit au marqueur avec un slot Recover : il compte.
volume "$BANC/donnees.img" bbbb-donnees luks2 "$N0" "$(empreinte < "$BANC/data.key")" "$(cle_recover "$RECOVER" hex)"
printf 'bbbb-donnees hex\n' >> "$S/format-slot"
lancer --eprouve "$RECOVER\n"
cas "volume secondaire enrôlé : éprouvé, 2/2" 0 "RÉSULTAT : 2/2"
# Son slot Recover retiré depuis : le marqueur le dit encore, la phrase ne l'ouvre plus.
volume "$BANC/donnees.img" bbbb-donnees luks2 "$N0" "$(empreinte < "$BANC/data.key")" -
lancer --eprouve "$RECOVER\n"
cas "slot retiré depuis l'enrôlement : le marqueur reste, l'épreuve refuse (code 1)" 1 "donnees : refuse"
volume "$BANC/donnees.img" bbbb-donnees luks2 "$N0" "$(empreinte < "$BANC/data.key")" "$(cle_recover "$RECOVER" hex)"
# Une épreuve que cryptsetup n'a pas pu faire (1 : un argument, la mémoire ; 3 : le
# périphérique) n'est pas un refus : seul le code 2 en est un.
for _c in 1 3; do
  lancer --eprouve "$RECOVER\n" FAUX_OPEN_CODE=$_c
  cas "cryptsetup open en $_c : ÉPREUVE IMPOSSIBLE, jamais « refuse » (code 2)" 2 "ÉPREUVE IMPOSSIBLE"
done
# Une table de formats d'avant la 0.7.0 dans SKG ne connaît pas les verbes lus ici :
# l'outil prend celle qui l'accompagne.
cp "$S/format-slot.sh" "$BANC/format-slot.machine"
printf '#!/bin/sh\necho "usage : format-slot.sh verifier|borne|taille" >&2\nexit 2\n' > "$S/format-slot.sh"
lancer --eprouve "$RECOVER\n"
cas "⭐ une table de formats antérieure dans SKG : celle du dépôt sert, 2/2" 0 "RÉSULTAT : 2/2"
cp "$BANC/format-slot.machine" "$S/format-slot.sh"
# Un volume inscrit au marqueur, absent de la crypttab : ni ouvert au démarrage, ni visité.
printf 'cccc-ailleurs hex\n' >> "$S/format-slot"
lancer --eprouve "$RECOVER\n"
cas "⭐ un volume inscrit au marqueur, absent de la crypttab : nommé NON VISITÉ" 0 "NON VISITÉ : le volume UUID=cccc-ailleurs"
sed -i '/^cccc-ailleurs /d' "$S/format-slot"

echo
echo "▸ L'inventaire : quel secret ouvre quel slot"
lancer --inventaire "$RECOVER\n$NATIVE\n\n"
cas "inventaire sain : chaque slot nommé, code 0" 0 "slot 2 : RECOVER (hex)"
cas "… le fichier-clé du secondaire est reconnu" 0 "slot 1 : FICHIER-CLÉ"
# La racine enrôlée en raw avant le marqueur, puis un slot hex : le raw reste.
volume "$BANC/racine.img" aaaa-racine luks2 "$N0" "$(cle_recover "$RECOVER" raw)" "$(cle_recover "$RECOVER" hex)"
lancer --inventaire "$RECOVER\n$NATIVE\n\n"
cas "⭐ un slot Recover raw sous un marqueur hex : nommé résidu, code 1" 1 "slot 1 : RECOVER (raw) — RÉSIDU"
volume "$BANC/racine.img" aaaa-racine luks2 "$N0" "$(printf 'secret oublie' | empreinte)" "$(cle_recover "$RECOVER" hex)"
lancer --inventaire "$RECOVER\n$NATIVE\n\n"
cas "un slot que rien de donné n'ouvre : INCONNU, code 1" 1 "slot 1 : 🔴 INCONNU"
# Un volume LUKS1 : ses slots se lisent « Key Slot N: ENABLED ».
volume "$BANC/racine.img" aaaa-racine luks1 - "$N0" "$(cle_recover "$RECOVER" hex)"
lancer --inventaire "$RECOVER\n$NATIVE\n\n"
# Le bloc de la racine seul : celui du secondaire porte lui aussi un « slot 2 : RECOVER ».
SORTIE="$(sed -n '/^=== racine /,/^=== donnees /p' <<<"$SORTIE")"
cas "⭐ volume LUKS1 : ses slots sont inventoriés (le vide sauté)" 0 "slot 1 : NATIVE n°0"
cas "… le slot Recover aussi" 0 "slot 2 : RECOVER (hex)"

# Aucun nom de machine dans l'outil publié : l'audit OPSEC du crochet de commit le
# garde, avec ses motifs tenus hors du dépôt. Les lister ici les publierait.

echo
if [ "$echec" -eq 0 ]; then
  printf '✅ %d/%d — l outil lit la configuration en service et ne juge que ce qui est enrôlé.\n' "$total" "$total"
  exit 0
fi
printf '❌ des cas ont rendu le mauvais verdict (%d cas joués).\n' "$total"
exit 1
