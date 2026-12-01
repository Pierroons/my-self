#!/usr/bin/env bash
# `install.sh` relancé ne fait-il que ce qui reste — et dit-il vrai sur ce qui reste ?
#
# 🔑 **L'invariant que ce banc fixe** (Debian Policy) : le second appel fait seulement
# ce qui restait à faire. Le 11/11/2026, mettre à jour trois machines équipées en
# septembre demandait huit gestes reconstitués à la main, parce qu'une relance
# d'`install.sh` ajoutait un slot à chaque passage, se bloquait sur son propre
# keyscript, et disait « TERMINÉ » sur une image incomplète.
#
# Ne demande PAS root et refuse de tourner en root : une racine factice
# (SELFRECOVER_RACINE) reçoit chaque écriture. Les volumes sont simulés par un faux
# cryptsetup qui garde ses slots par empreinte de clé ; update-initramfs,
# lsinitramfs, update-grub, dpkg et findmnt sont des doublures posées en tête du
# PATH. La dérivation est réelle : le binaire C qu'install.sh compile, et le Python
# de setup-add-selfrecover-slot.sh.
#
# Usage  : bash tests/test_installe_idempotent.sh
#          INSTALL=, FMT=, SETUP=<copie plantée> bash tests/test_installe_idempotent.sh  (canari)
# Sortie : 0 si chaque cas rend le verdict attendu, 1 sinon.
set -uo pipefail

HERE="$(cd "$(dirname "$0")" && pwd)"
MODULE="$(cd "$HERE/.." && pwd)"
INSTALL="${INSTALL:-$MODULE/install.sh}"
FMT="${FMT:-$MODULE/format-slot.sh}"
SETUP="${SETUP:-$MODULE/setup-add-selfrecover-slot.sh}"
sans_home() { printf '%s' "${1//$HOME/\~}"; }

[ "$(id -u)" != 0 ] || { echo "❌ ce banc ne se lance pas en root : une racine factice ratée écrirait dans /etc"; exit 1; }
[ -f "$INSTALL" ] || { echo "❌ script introuvable : $(sans_home "$INSTALL")"; exit 1; }
command -v cc >/dev/null || { echo "❌ cc absent : install.sh compile le dérivateur"; exit 1; }
python3 -c 'from argon2.low_level import hash_secret_raw' 2>/dev/null || { echo "❌ python3-argon2 absent"; exit 1; }
command -v ssh-keygen >/dev/null || { echo "❌ ssh-keygen absent : il tire la clé d'amorçage du banc"; exit 1; }

BANC="$(mktemp -d "${TMPDIR:-/tmp}/banc-installe.XXXXXX")" || { echo "❌ mktemp"; exit 1; }
trap 'rm -rf "$BANC"' EXIT
mkdir -p "$BANC/bin" "$BANC/tmp"

# Le module est recopié à l'écart, install.sh sous banc à sa place : install.sh
# trouve ses voisins à côté de lui.
ATELIER="$BANC/module"
cp -r "$MODULE" "$ATELIER" || { echo "❌ copie du module"; exit 1; }
cp "$INSTALL" "$ATELIER/install.sh" || { echo "❌ copie de install.sh"; exit 1; }
cp "$FMT" "$ATELIER/format-slot.sh" || { echo "❌ copie de format-slot.sh"; exit 1; }
cp "$SETUP" "$ATELIER/setup-add-selfrecover-slot.sh" || { echo "❌ copie de setup-add-selfrecover-slot.sh"; exit 1; }

KR="$(uname -r)"
JOURNAL="$BANC/journal"; : > "$JOURNAL"

# ---------- les doublures ----------
# Un volume simulé est un fichier texte : « FAUX-LUKS <uuid> », puis l'empreinte
# sha256 de chaque clé enrôlée, une par slot.
cat > "$BANC/bin/cryptsetup" <<'EOF'
#!/usr/bin/env bash
set -u
empreinte() { sha256sum | cut -c1-64; }
est_luks() { [ -f "$1" ] && head -1 "$1" | grep -q '^FAUX-LUKS '; }
cmd="${1:-}"; shift || true
case "$cmd" in
  isLuks)   est_luks "$1" ;;
  luksUUID) est_luks "$1" || exit 1; head -1 "$1" | cut -d' ' -f2 ;;
  luksDump)
    est_luks "$1" || exit 1
    echo "LUKS header information"; echo "Keyslots:"
    n=0; while read -r _; do echo "  $n: luks2"; n=$((n + 1)); done < <(tail -n +2 "$1") ;;
  luksAddKey)
    dev="$1"; nouvelle="$2"; shift 2; existante=""
    while [ $# -gt 0 ]; do
      case "$1" in --key-file) existante="$2"; shift ;; --key-file=*) existante="${1#*=}" ;; esac; shift
    done
    est_luks "$dev" || exit 1
    # Sans fichier-clé, la phrase existante arrive par stdin, jusqu'à la fin de ligne.
    if [ -n "$existante" ]; then e="$(empreinte < "$existante")"
    else IFS= read -r p || true; e="$(printf '%s' "$p" | empreinte)"; fi
    tail -n +2 "$dev" | grep -qx "$e" || { echo "No key available with this passphrase." >&2; exit 2; }
    empreinte < "$nouvelle" >> "$dev"
    printf 'luksAddKey %s\n' "$(basename "$dev")" >> "$FAUX_JOURNAL" ;;
  open)
    essai=""; kf=""; dev=""
    while [ $# -gt 0 ]; do
      case "$1" in
        --test-passphrase) essai=1 ;;
        --key-file=*) kf="${1#*=}" ;;
        --key-file|-d) kf="$2"; shift ;;
        -*) ;;
        *) dev="$1" ;;
      esac; shift
    done
    [ -n "$essai" ] || { echo "faux cryptsetup : seul open --test-passphrase est simulé" >&2; exit 1; }
    est_luks "$dev" || exit 1
    if [ -z "$kf" ] || [ "$kf" = - ]; then e="$(empreinte)"; else e="$(empreinte < "$kf")"; fi
    tail -n +2 "$dev" | grep -qx "$e" ;;
  *) echo "faux cryptsetup : « $cmd » non simulé" >&2; exit 1 ;;
esac
EOF
# L'image ne liste que ce que le hook et la crypttab de la racine factice y mettraient.
# FAUX_INITRD_SANS retire une pièce : le cas d'une image incomplète.
cat > "$BANC/bin/update-initramfs" <<'EOF'
#!/usr/bin/env bash
set -u
v="$FAUX_NOYAU"
while [ $# -gt 0 ]; do case "$1" in -k) v="$2"; shift ;; esac; shift; done
R="$SELFRECOVER_RACINE"; img="$R/boot/initrd.img-$v"
{
  echo "usr/bin/busybox"
  if [ -f "$R/etc/initramfs-tools/hooks/selfrecover" ]; then
    echo "etc/selfkeyguard/selfrecover_derive_c"
    echo "usr/lib/x86_64-linux-gnu/libargon2.so.1"
    echo "usr/lib/x86_64-linux-gnu/libgcc_s.so.1"
    if [ -f "$R/etc/selfkeyguard/selfrecover-secours.sh" ]; then echo "etc/selfkeyguard/selfrecover-secours.sh"; fi
  fi
  if grep -q '^[^#]*keyscript=[^,]*selfrecover-keyscript' "$R/etc/crypttab" 2>/dev/null; then
    echo "usr/lib/cryptsetup/scripts/selfrecover-keyscript.sh"
  fi
  if [ -f "$R/etc/dropbear/initramfs/dropbear.conf" ]; then echo "usr/sbin/dropbear"; fi
  # La taille d'une vraie liste (plus de 64 Kio, ce que tient un tube) : un `grep -q`
  # en bout de tube y sort au premier motif, et sous pipefail l'écrivain échoue.
  seq 1 6000 | sed 's|^|usr/lib/modules/banc/kernel/drivers/module-|; s|$|.ko|'
} | grep -v -- "${FAUX_INITRD_SANS:-^\$}" > "$img.nouveau"
mv "$img.nouveau" "$img"
printf 'update-initramfs %s\n' "$v" >> "$FAUX_JOURNAL"
EOF
cat > "$BANC/bin/lsinitramfs" <<'EOF'
#!/bin/sh
[ -f "$1" ] || exit 1
cat "$1"
EOF
cat > "$BANC/bin/update-grub" <<'EOF'
#!/bin/sh
mkdir -p "$SELFRECOVER_RACINE/boot/grub"
grep '^GRUB_CMDLINE_LINUX_DEFAULT=' "$SELFRECOVER_RACINE/etc/default/grub" > "$SELFRECOVER_RACINE/boot/grub/grub.cfg"
echo update-grub >> "$FAUX_JOURNAL"
EOF
cat > "$BANC/bin/dpkg" <<'EOF'
#!/bin/sh
[ "$1" = -s ] && [ "$2" = dropbear-initramfs ]
EOF
# Les copies de sauvegarde vivent dans le banc, qui peut être sur un tmpfs : le
# support se dit disque, et le contrôle de verifie-sauvegardes.sh juge le reste.
cat > "$BANC/bin/findmnt" <<'EOF'
#!/bin/sh
echo "/dev/banc-sauvegardes ext4"
EOF
chmod +x "$BANC/bin/"*

# La phrase native des volumes simulés, et la phrase Recover saisie : « o », la seule
# réponse que donne `yes o` à chaque question. Le banc juge l'idempotence, pas la phrase.
volume() {  # volume <fichier> <uuid>
  printf 'FAUX-LUKS %s\n%s\n' "$2" "$(printf o | sha256sum | cut -c1-64)" > "$1"
}
ssh-keygen -q -t ed25519 -N '' -C banc-amorcage -f "$BANC/cle" || { echo "❌ ssh-keygen"; exit 1; }

nouvelle_racine() {  # nouvelle_racine <répertoire> <uuid racine>
  local r="$1"
  mkdir -p "$r/etc/initramfs-tools/hooks" "$r/etc/default" "$r/etc/dropbear/initramfs" "$r/boot" "$r/proc"
  printf 'MODULES=most\nBUSYBOX=auto\n' > "$r/etc/initramfs-tools/initramfs.conf"
  : > "$r/etc/initramfs-tools/modules"
  printf 'GRUB_DEFAULT=0\nGRUB_CMDLINE_LINUX_DEFAULT="quiet"\n' > "$r/etc/default/grub"
  printf '# <target> <source> <key> <options>\nracine_crypt UUID=%s none luks,discard\n' "$2" > "$r/etc/crypttab"
  printf 'UUID=0000-banc / ext4 errors=remount-ro 0 1\n' > "$r/etc/fstab"
  printf 'usr/bin/busybox\n' > "$r/boot/initrd.img-$KR"
  touch -d '2026-01-01 00:00' "$r/boot/initrd.img-$KR"
}

# La photo d'un arbre PAR CONTENU : noms, droits et sommes. Les dates n'y sont pas —
# une réécriture à l'identique ne se verrait pas, une copie datée neuve, si.
photo() {
  ( cd "$1" && find . -mindepth 1 | LC_ALL=C sort | while IFS= read -r f; do
      if [ -f "$f" ]; then printf '%s %s %s\n' "$(stat -c %a "$f")" "$(sha256sum < "$f" | cut -c1-64)" "$f"
      else printf '%s %s/\n' "$(stat -c %a "$f")" "$f"; fi
    done )
}

# lancer <racine> [VAR=valeur ...] [-- arguments d'install.sh] : SORTIE et CODE.
# Toute question reçoit « o ».
lancer() {
  local r="$1" vars=() args=(); shift
  while [ $# -gt 0 ] && [ "$1" != -- ]; do vars+=("$1"); shift; done
  [ "${1:-}" = -- ] && { shift; args=("$@"); }
  SORTIE="$(env PATH="$BANC/bin:$PATH" SELFRECOVER_RACINE="$r" SELFRECOVER_TMPDIR="$BANC/tmp" \
              FAUX_JOURNAL="$JOURNAL" FAUX_NOYAU="$KR" ROOT_NAME=racine_crypt "${vars[@]}" \
              timeout 120 bash "$ATELIER/install.sh" "${args[@]}" < <(yes o) 2>&1)"
  CODE=$?
}

echec=0; total=0
cas() {  # cas <libellé> <condition shell...>
  local libelle="$1"; shift
  total=$((total + 1))
  if "$@"; then printf '  ✅ %s\n' "$libelle"
  else
    printf '  ❌ %s\n' "$libelle"
    printf '%s\n' "$(sans_home "$SORTIE")" | sed 's/\x1b\[[0-9;]*m//g' | tail -8 | sed 's/^/        /'
    echec=1
  fi
}
code_est()   { [ "$CODE" = "$1" ]; }
dit()        { grep -qi -- "$1" <<<"$SORTIE"; }
journal_n()  { grep -c -- "$1" "$JOURNAL"; }

echo
echo "▸ script sous banc : $(sans_home "$INSTALL")"

# ======================================================================
echo
echo "▸ Le parcours serveur : dropbear, GRUB, volume secondaire"
R="$BANC/serveur"; mkdir -p "$R"
volume "$BANC/racine.img" 11111111-banc-0000-0000-000000000001
volume "$BANC/donnees.img" 22222222-banc-0000-0000-000000000002
nouvelle_racine "$R" 11111111-banc-0000-0000-000000000001
# Ce que l'opérateur a choisi avant nous, et que l'installation doit garder.
printf 'IP=10.0.0.5::10.0.0.1:255.255.255.0::eth0:off\n' >> "$R/etc/initramfs-tools/initramfs.conf"
printf '# réglage local\nDROPBEAR_OPTIONS="-p 22"\n' > "$R/etc/dropbear/initramfs/dropbear.conf"
cp "$BANC/racine.img" "$BANC/entete.img"
SERVEUR=(ROOT_DEV="$BANC/racine.img" DATA_DEV="$BANC/donnees.img" DROPBEAR=oui SSH_PUBKEY="$BANC/cle.pub"
         SHELL_AMORCAGE=ferme NET_MODULE=r8169 ENTETE_SAUVEGARDE="$BANC/entete.img")

AVANT="$(photo "$R")"
lancer "$R" "${SERVEUR[@]}" -- --verifier
cas "--verifier sur une racine neuve : il reste, code 3" code_est 3
cas "… il nomme ce qui reste (le slot de la racine)" dit "Slot recover sur la racine.*reste"
cas "… et n'écrit rien" test "$(photo "$R")" = "$AVANT"

lancer "$R" "${SERVEUR[@]}"
cas "sans copie du sel : arrêt à 3 bis, code 1" code_est 1
cas "… il nomme la copie qui manque" dit "SEL_SAUVEGARDE"
cas "… aucun slot ajouté" test "$(journal_n 'luksAddKey')" = 0
cp "$R/etc/selfkeyguard/selfrecover_salt" "$BANC/sel.copie"
SERVEUR+=(SEL_SAUVEGARDE="$BANC/sel.copie")

lancer "$R" "${SERVEUR[@]}"
cas "copie du sel donnée : le slot s'ajoute, puis INCOMPLET, code 3" code_est 3
cas "… la copie d'en-tête est dite périmée par l'ajout" dit "PÉRIMÉE"
cas "… un slot sur la racine, un slot et un fichier-clé sur le secondaire" \
  test "$(journal_n 'luksAddKey racine.img'):$(journal_n 'luksAddKey donnees.img')" = "1:2"
cas "… l'image est régénérée pour le noyau en marche" test "$(journal_n "update-initramfs $KR")" = 1
cas "… crypttab nomme le keyscript, borne posée" \
  grep -q '^racine_crypt .*keyscript=/etc/selfkeyguard/selfrecover-keyscript.sh.*keyfile-size=64\|^racine_crypt .*keyfile-size=64.*keyscript=/etc/selfkeyguard/selfrecover-keyscript.sh' "$R/etc/crypttab"
cas "… l'IP fixe de l'opérateur est gardée" \
  test "$(grep -c '^IP=' "$R/etc/initramfs-tools/initramfs.conf"):$(grep -c '^IP=10.0.0.5' "$R/etc/initramfs-tools/initramfs.conf")" = "1:1"
cas "… dropbear.conf garde sa ligne locale, et sa ligne d'options est la nôtre" \
  test "$(grep -c 'réglage local' "$R/etc/dropbear/initramfs/dropbear.conf"):$(grep -c '^DROPBEAR_OPTIONS="-p 2222' "$R/etc/dropbear/initramfs/dropbear.conf")" = "1:1"
cas "… la clé d'amorçage est bornée sur le script de secours" \
  grep -q '^command="/etc/selfkeyguard/selfrecover-secours.sh"' "$R/etc/dropbear/initramfs/authorized_keys"
cas "… le manifeste porte la version et les six pièces" \
  test "$(grep -c '^0\.7\.0	' "$R/etc/selfkeyguard/installe.sha256")" = 6

cp "$BANC/racine.img" "$BANC/entete.img"
APRES="$(photo "$R")"; : > "$JOURNAL"
lancer "$R" "${SERVEUR[@]}"
cas "la copie d'en-tête refaite, la relance : TERMINÉ, code 0" code_est 0
cas "… sans un geste" dit "rien n'était à faire"
cas "… aucun slot, aucune image, aucun update-grub" test "$(wc -l < "$JOURNAL")" = 0
cas "… l'arbre est identique, aucune copie datée neuve" test "$(photo "$R")" = "$APRES"

lancer "$R" "${SERVEUR[@]}" -- --verifier
cas "--verifier ensuite : rien ne reste, code 0" code_est 0
cas "… et n'écrit rien" test "$(photo "$R")" = "$APRES"

# ======================================================================
echo
echo "▸ Les pièces livrées : inchangées depuis leur pose, ou retouchées ; la clé fusionnée"
SKGR="$R/etc/selfkeyguard"
AKR="$R/etc/dropbear/initramfs/authorized_keys"
FILR="$R/root/selfrecover-filets"
# Une version suivante du dépôt change le hook ; celui de la machine est resté tel
# que l'installation l'a posé, et sa somme est au manifeste.
printf '# version suivante\n' >> "$ATELIER/initramfs-hook-selfrecover"
printf '# retouche locale\n' >> "$SKGR/selfrecover-secours.sh"
ssh-keygen -q -t ed25519 -N '' -C banc-autre -f "$BANC/autre" || { echo "❌ ssh-keygen"; exit 1; }
printf '# ajoutée à la main\n%s\n' "$(cat "$BANC/autre.pub")" >> "$AKR"
somme() { sha256sum < "$1" | cut -c1-64; }
base64_de() { cut -d' ' -f2 "$1"; }
AVANT="$(photo "$R")"
lancer "$R" "${SERVEUR[@]}" -- --verifier
cas "--verifier : il reste, code 3, rien n'est écrit" test "$CODE:$(photo "$R")" = "3:$AVANT"
cas "… le hook est d'une version antérieure" dit "hooks/selfrecover : d'une version antérieure"
cas "… le secours est dit retouché" dit "selfrecover-secours.sh : RETOUCHÉE"
cas "… la clé d'amorçage a une clé à borner" dit "0 clé(s) ajoutée(s), 1 bornée(s)"

: > "$JOURNAL"
lancer "$R" "${SERVEUR[@]}" PIECES_RETOUCHEES=garder
cas "retouche gardée : INCOMPLET, code 3" code_est 3
cas "… le verdict nomme la pièce retouchée" \
  bash -c 'sed -n "/INCOMPLET/,\$p" <<<"$1" | grep -q "selfrecover-secours.sh : RETOUCHÉE"' _ "$SORTIE"
cas "… le secours retouché est intact" grep -q '^# retouche locale' "$SKGR/selfrecover-secours.sh"
cas "… le manifeste garde pour lui la somme de sa pose" \
  grep -q "selfrecover-secours.sh	$(somme "$ATELIER/selfrecover-secours.sh")\$" "$SKGR/installe.sha256"
cas "… le hook est remplacé par celui du dépôt" cmp -s "$ATELIER/initramfs-hook-selfrecover" "$R/etc/initramfs-tools/hooks/selfrecover"
cas "… l'ancien est dans les filets, sans le droit d'exécution" \
  test "$(stat -c %a "$FILR"/selfrecover.avant-0.7.0.* 2>/dev/null)" = 600
cas "… aucune copie dans hooks/, qu'update-initramfs exécuterait" test "$(ls "$R/etc/initramfs-tools/hooks")" = selfrecover
cas "… l'image est régénérée une fois" test "$(journal_n "update-initramfs $KR")" = 1
cas "… la clé ajoutée à la main est gardée, bornée sur le secours" \
  grep -q "^command=\"/etc/selfkeyguard/selfrecover-secours.sh\".* $(base64_de "$BANC/autre.pub")" "$AKR"
cas "… son commentaire aussi" grep -q '^# ajoutée à la main$' "$AKR"
cas "… notre clé n'y est qu'une fois" test "$(grep -c -- "$(base64_de "$BANC/cle.pub")" "$AKR")" = 1

: > "$JOURNAL"
lancer "$R" "${SERVEUR[@]}"
cas "relancé, la question reçoit « o » : TERMINÉ, code 0" code_est 0
cas "… le secours est celui du dépôt" cmp -s "$ATELIER/selfrecover-secours.sh" "$SKGR/selfrecover-secours.sh"
cas "… la retouche est dans les filets" grep -q '^# retouche locale' "$FILR"/selfrecover-secours.sh.avant-0.7.0.*
APRES="$(photo "$R")"; : > "$JOURNAL"
lancer "$R" "${SERVEUR[@]}"
cas "relancé encore : TERMINÉ sans un geste, l'arbre identique" \
  test "$CODE:$(wc -l < "$JOURNAL"):$(photo "$R")" = "0:0:$APRES"
lancer "$R" "${SERVEUR[@]}" SSH_PUBKEY="$AKR"
cas "SSH_PUBKEY qui EST le fichier en place : code 0, rien d'écrit" test "$CODE:$(photo "$R")" = "0:$APRES"

echo
echo "▸ Une machine posée avant le manifeste : la table des versions que le dépôt a portées"
rm "$SKGR/installe.sha256"
# Une version que le dépôt a portée, simulée : sa somme entre dans la table de l'atelier.
printf '# version publiée antérieure\n' >> "$SKGR/format-slot.sh"
printf 'format-slot.sh\t%s\n' "$(somme "$SKGR/format-slot.sh")" >> "$ATELIER/pieces-avant-manifeste.sha256"
printf '# retouche\n' >> "$R/etc/initramfs/post-update.d/zz-verifie-selfrecover"
lancer "$R" "${SERVEUR[@]}" PIECES_RETOUCHEES=garder
cas "une version de la table est remplacée" cmp -s "$ATELIER/format-slot.sh" "$SKGR/format-slot.sh"
cas "… sa copie est nommée au récapitulatif" dit "selfrecover-filets/format-slot.sh.avant-0.7.0"
cas "… une pièce hors de la table est gardée : INCOMPLET, code 3" \
  test "$CODE:$(grep -c '^# retouche$' "$R/etc/initramfs/post-update.d/zz-verifie-selfrecover")" = "3:1"
cas "… le manifeste réécrit n'a pas de ligne pour la pièce gardée" \
  test "$(grep -c zz-verifie "$SKGR/installe.sha256"):$(grep -c format-slot "$SKGR/installe.sha256")" = "0:1"
# La table livrée : une pièce du module et une somme par ligne.
cas "la table du module : chaque ligne nomme une pièce livrée et une somme" \
  test "$(grep -v '^#' "$MODULE/pieces-avant-manifeste.sha256" | grep -cvP '^(format-slot\.sh|initramfs-post-update-verifie-selfrecover|selfrecover-secours\.sh|initramfs-hook-selfrecover|selfrecover-keyscript\.sh)\t[0-9a-f]{64}$')" = 0

# ======================================================================
echo
echo "▸ Une installation arrêtée entre le keyscript et le slot (la 0.6.x posait le keyscript d'abord)"
R="$BANC/interrompue"; mkdir -p "$R"
volume "$BANC/racine2.img" 33333333-banc-0000-0000-000000000003
nouvelle_racine "$R" 33333333-banc-0000-0000-000000000003
mkdir -p "$R/etc/selfkeyguard"
cp "$MODULE/selfrecover-keyscript.sh" "$R/etc/selfkeyguard/selfrecover-keyscript.sh"
: > "$JOURNAL"
lancer "$R" ROOT_DEV="$BANC/racine2.img" DROPBEAR=non J_ACCEPTE_SANS_SAUVEGARDE=oui
cas "le keyscript orphelin se reprend : TERMINÉ, code 0" code_est 0
cas "… le slot s'ajoute, puis crypttab nomme le keyscript" \
  test "$(journal_n 'luksAddKey racine2.img'):$(grep -c 'keyscript=/etc/selfkeyguard/selfrecover-keyscript.sh' "$R/etc/crypttab")" = "1:1"

# ======================================================================
echo
echo "▸ Une image régénérée sans une de ses pièces"
R="$BANC/image"; mkdir -p "$R"
volume "$BANC/racine3.img" 44444444-banc-0000-0000-000000000004
nouvelle_racine "$R" 44444444-banc-0000-0000-000000000004
lancer "$R" ROOT_DEV="$BANC/racine3.img" DROPBEAR=non J_ACCEPTE_SANS_SAUVEGARDE=oui FAUX_INITRD_SANS=libgcc
cas "image sans libgcc : INCOMPLET, code 3" code_est 3
cas "… la pièce absente est nommée" dit "absentes de l'image : libgcc"
cas "… et TERMINÉ n'est pas dit" bash -c '! grep -q "TERMINÉ" <<<"$1"' _ "$SORTIE"
: > "$JOURNAL"
lancer "$R" ROOT_DEV="$BANC/racine3.img" DROPBEAR=non J_ACCEPTE_SANS_SAUVEGARDE=oui
cas "relancé, il régénère l'image seule : TERMINÉ, code 0" code_est 0
cas "… une régénération, aucun slot" test "$(journal_n update-initramfs):$(journal_n luksAddKey)" = "1:0"

# ======================================================================
echo
echo "▸ L'enrôlement : la clé s'éprouve avant d'ajouter un slot"
SKGE="$BANC/skg-enrolement"; mkdir -p "$SKGE"
cp "$BANC/serveur/etc/selfkeyguard/selfrecover_derive_c" "$SKGE/" || { echo "❌ dérivateur du parcours serveur absent"; exit 1; }
SEL_E=0123456789abcdef0123456789abcdef
# enroler <volume> <phrase> : la phrase saisie deux fois, puis la phrase native « o ».
enroler() {
  SORTIE="$(printf '%s\n%s\no\n' "$2" "$2" \
    | env PATH="$BANC/bin:$PATH" SKG="$SKGE" SELFRECOVER_SALT="$SEL_E" SELFRECOVER_TMPDIR="$BANC/tmp" \
          FAUX_JOURNAL="$JOURNAL" timeout 60 bash "$ATELIER/setup-add-selfrecover-slot.sh" "$1" 2>&1)"
  CODE=$?
}
marque() { grep -c "^$1 hex\$" "$SKGE/format-slot" 2>/dev/null; }
volume "$BANC/enrole.img" 66666666-banc-0000-0000-000000000006
: > "$JOURNAL"
enroler "$BANC/enrole.img" "phrase de banc"
cas "premier enrôlement : un slot, le marqueur, code 0" \
  test "$CODE:$(journal_n luksAddKey):$(marque 66666666-banc-0000-0000-000000000006)" = "0:1:1"
enroler "$BANC/enrole.img" "phrase de banc"
cas "même phrase relancée : aucun slot de plus, code 0" test "$CODE:$(journal_n luksAddKey)" = "0:1"
cas "… et il le dit" dit "aucun slot ajout"
rm -f "$SKGE/format-slot"
enroler "$BANC/enrole.img" "phrase de banc"
cas "slot présent, marqueur absent (machine de la 0.6.x) : le marqueur seul" \
  test "$CODE:$(journal_n luksAddKey):$(marque 66666666-banc-0000-0000-000000000006)" = "0:1:1"
enroler "$BANC/enrole.img" " phrase de banc"
cas "blanc en tête : refusé, aucun slot" test "$CODE:$(journal_n luksAddKey)" = "1:1"
cas "… il dit pourquoi" dit "commence ou finit par un blanc"
enroler "$BANC/enrole.img" "phrase de banc	"
cas "tabulation en fin : refusée, aucun slot" test "$CODE:$(journal_n luksAddKey)" = "1:1"
enroler "$BANC/enrole.img" ""
cas "phrase vide : refusée, aucun slot" test "$CODE:$(journal_n luksAddKey)" = "1:1"
volume "$BANC/enrole2.img" 77777777-banc-0000-0000-000000000007
chmod a-w "$SKGE"
enroler "$BANC/enrole2.img" "phrase de banc"
chmod u+w "$SKGE"
cas "marqueur impossible à écrire : code 1, le slot est là" test "$CODE:$(journal_n 'luksAddKey enrole2')" = "1:1"
cas "… il nomme le marqueur" dit "marqueur n'est pas ecrit"
enroler "$BANC/enrole2.img" "phrase de banc"
cas "… la relance écrit le marqueur sans ajouter de slot" \
  test "$CODE:$(journal_n 'luksAddKey enrole2'):$(marque 77777777-banc-0000-0000-000000000007)" = "0:1:1"

# La machine équipée en septembre : sel, keyscript actif dans crypttab, slot Recover
# de la phrase « o » — et aucun marqueur. La relance d'install.sh ne doit rien ajouter.
R="$BANC/ancienne"; mkdir -p "$R"
volume "$BANC/racine5.img" 88888888-banc-0000-0000-000000000008
printf '%s' o | python3 "$MODULE/selfrecover_derive.py" --stdin --salt "$SEL_E" --label disk --format hex \
  | sha256sum | cut -c1-64 >> "$BANC/racine5.img"
nouvelle_racine "$R" 88888888-banc-0000-0000-000000000008
sed -i 's|^racine_crypt .*|&,keyscript=/etc/selfkeyguard/selfrecover-keyscript.sh|' "$R/etc/crypttab"
mkdir -p "$R/etc/selfkeyguard"
printf '%s' "$SEL_E" > "$R/etc/selfkeyguard/selfrecover_salt"
cp "$MODULE/selfrecover-keyscript.sh" "$R/etc/selfkeyguard/selfrecover-keyscript.sh"
: > "$JOURNAL"
lancer "$R" ROOT_DEV="$BANC/racine5.img" DROPBEAR=non J_ACCEPTE_SANS_SAUVEGARDE=oui
cas "machine de la 0.6.x relancée : TERMINÉ, code 0" code_est 0
cas "… aucun slot ajouté, le marqueur écrit" \
  test "$(journal_n luksAddKey):$(grep -c '^88888888-banc-0000-0000-000000000008 hex$' "$R/etc/selfkeyguard/format-slot")" = "0:1"

# ======================================================================
echo
echo "▸ Ce qui doit arrêter AVANT le premier geste"
R="$BANC/refus"; mkdir -p "$R"
volume "$BANC/racine4.img" 55555555-banc-0000-0000-000000000005
nouvelle_racine "$R" 55555555-banc-0000-0000-000000000005
printf 'pas un volume\n' > "$BANC/pas-luks.img"
AVANT="$(photo "$R")"
lancer "$R" ROOT_DEV="$BANC/racine4.img" DATA_DEV="$BANC/pas-luks.img" DROPBEAR=non J_ACCEPTE_SANS_SAUVEGARDE=oui
cas "DATA_DEV qui n'est pas LUKS : refus, code 1" code_est 1
cas "… dit pourquoi" dit "n'est pas un volume LUKS"
cas "… rien n'est écrit" test "$(photo "$R")" = "$AVANT"
lancer "$R" ROOT_DEV="$BANC/racine4.img" DROPBEAR=oui SSH_PUBKEY="$BANC/cle.pub" SHELL_AMORCAGE=peut-etre
cas "SHELL_AMORCAGE invalide : refus, code 1, rien n'est écrit" \
  test "$CODE:$(photo "$R")" = "1:$AVANT"
lancer "$R" ROOT_DEV="$BANC/racine4.img" DROPBEAR=non J_ACCEPTE_SANS_SAUVEGARDE=oui PIECES_RETOUCHEES=peut-etre
cas "PIECES_RETOUCHEES invalide : refus, code 1, rien n'est écrit" \
  test "$CODE:$(photo "$R")" = "1:$AVANT"

echo
if [ "$echec" -eq 0 ]; then
  printf '✅ %d/%d — relancé, install.sh ne refait rien, dit ce qui reste et ne s'"'"'arrête qu'"'"'avant le premier geste.\n' "$total" "$total"
  exit 0
fi
printf '❌ des cas ont rendu le mauvais verdict (%d cas joués).\n' "$total"
exit 1
