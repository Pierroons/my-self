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
#          INSTALL=, FMT=, SETUP=, CLE=, GARDE_FOU=, SAUVEGARDES=<copie plantée> bash tests/test_installe_idempotent.sh  (canari)
# Sortie : 0 si chaque cas rend le verdict attendu, 1 sinon.
set -uo pipefail

HERE="$(cd "$(dirname "$0")" && pwd)"
MODULE="$(cd "$HERE/.." && pwd)"
INSTALL="${INSTALL:-$MODULE/install.sh}"
FMT="${FMT:-$MODULE/format-slot.sh}"
SETUP="${SETUP:-$MODULE/setup-add-selfrecover-slot.sh}"
CLE="${CLE:-$MODULE/cle-amorcage.sh}"
GARDE_FOU="${GARDE_FOU:-$MODULE/initramfs-post-update-verifie-selfrecover}"
SAUVEGARDES="${SAUVEGARDES:-$MODULE/verifie-sauvegardes.sh}"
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
cp "$CLE" "$ATELIER/cle-amorcage.sh" || { echo "❌ copie de cle-amorcage.sh"; exit 1; }
cp "$GARDE_FOU" "$ATELIER/initramfs-post-update-verifie-selfrecover" || { echo "❌ copie du garde-fou"; exit 1; }
cp "$SAUVEGARDES" "$ATELIER/verifie-sauvegardes.sh" || { echo "❌ copie de verifie-sauvegardes.sh"; exit 1; }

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
# FAUX_CS_FAUTE=<sous-commande>:<code>[:<motif du volume>] : la sous-commande sort avec
# ce code (un refus qui n'est pas « mauvaise clé »). FAUX_CS_LENT=<s> : luksAddKey attend.
if [ -n "${FAUX_CS_FAUTE:-}" ]; then
  IFS=: read -r f_cmd f_code f_vol <<<"$FAUX_CS_FAUTE"
  if [ "$f_cmd" = "$cmd" ] && { [ -z "$f_vol" ] || [[ "$*" == *"$f_vol"* ]]; }; then
    echo "faux cryptsetup : panne injectée ($f_code)" >&2; exit "$f_code"
  fi
fi
case "$cmd" in
  isLuks)   est_luks "$1" ;;
  luksUUID) est_luks "$1" || exit 1; head -1 "$1" | cut -d' ' -f2 ;;
  luksDump)
    est_luks "$1" || exit 1
    # Le sel d'un slot : l'empreinte de sa clé, sur 64 hexa. Une phrase changée change
    # le sel, comme un vrai luksChangeKey.
    echo "LUKS header information"; echo "Keyslots:"
    n=0; while read -r e; do printf '  %s: luks2\n\tSalt:       %s\n' "$n" "$e"; n=$((n + 1)); done < <(tail -n +2 "$1") ;;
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
    [ -z "${FAUX_CS_LENT:-}" ] || sleep "$FAUX_CS_LENT"
    empreinte < "$nouvelle" >> "$dev"
    printf 'luksAddKey %s\n' "$(basename "$dev")" >> "$FAUX_JOURNAL" ;;
  luksRemoveKey)
    dev="$1"; e="$(empreinte < "$2")"
    est_luks "$dev" || exit 1
    tail -n +2 "$dev" | grep -qx "$e" || { echo "No key available with this passphrase." >&2; exit 2; }
    awk -v e="$e" 'NR == 1 || $0 != e || fait { print; next } { fait = 1 }' "$dev" > "$dev.nouveau" && mv "$dev.nouveau" "$dev"
    printf 'luksRemoveKey %s\n' "$(basename "$dev")" >> "$FAUX_JOURNAL" ;;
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
    tail -n +2 "$dev" | grep -qx "$e" || { echo "No key available with this passphrase." >&2; exit 2; } ;;
  *) echo "faux cryptsetup : « $cmd » non simulé" >&2; exit 1 ;;
esac
EOF
# Une image est une archive tar : ce que le hook du module, cryptsetup-initramfs et
# dropbear-initramfs y mettraient, au contenu réel. La régénération lance ensuite,
# comme update-initramfs, chaque script de post-update.d — donc le VRAI garde-fou posé
# par install.sh — et échoue si l'un d'eux échoue. FAUX_INITRD_SANS ôte une pièce,
# FAUX_CONCURRENT ajoute un crochet de déverrouillage étranger, FAUX_RASPI joue
# raspi-firmware (l'image la plus récente par version part sur la partition d'amorçage).
cat > "$BANC/bin/update-initramfs" <<'EOF'
#!/usr/bin/env bash
set -u
v="$FAUX_NOYAU"
while [ $# -gt 0 ]; do case "$1" in -k) v="$2"; shift ;; esac; shift; done
R="$SELFRECOVER_RACINE"; img="$R/boot/initrd.img-$v"; S="$R/etc/selfkeyguard"
# FAUX_UPDATE_ECHEC=1 : la régénération échoue avant d'écrire l'image. Comme le vrai
# update-initramfs, un lien de sauvegarde est posé avant (ln -f … .dpkg-bak) et retiré
# après l'échec : l'image garde son contenu, son inode et sa date, mais pas son ctime
# (la seconde d'attente le fait changer de valeur).
if [ -n "${FAUX_UPDATE_ECHEC:-}" ]; then
  if [ -f "$img" ]; then sleep 1; ln -f "$img" "$img.dpkg-bak"; rm -f "$img.dpkg-bak"; fi
  echo "faux update-initramfs : échec avant d'écrire l'image" >&2; exit 1
fi
D="$(mktemp -d)"
mkdir -p "$D/usr/bin" "$D/usr/sbin" "$D/cryptroot"
: > "$D/usr/bin/busybox"
if [ -f "$R/etc/initramfs-tools/hooks/selfrecover" ]; then
  mkdir -p "$D/etc/selfkeyguard" "$D/usr/lib/x86_64-linux-gnu"
  for p in selfrecover_derive_c selfrecover-keyscript.sh selfrecover_salt; do
    if [ -f "$S/$p" ]; then cp -p "$S/$p" "$D/etc/selfkeyguard/$p"; fi
  done
  if [ -x "$S/selfrecover-secours.sh" ]; then cp -p "$S/selfrecover-secours.sh" "$D/etc/selfkeyguard/"; fi
  : > "$D/usr/lib/x86_64-linux-gnu/libargon2.so.1"; : > "$D/usr/lib/x86_64-linux-gnu/libgcc_s.so.1"
fi
: > "$D/usr/sbin/cryptsetup"
grep -E '^[[:space:]]*[^#[:space:]].*keyscript=' "$R/etc/crypttab" > "$D/cryptroot/crypttab" 2>/dev/null || true
# Comme mkinitramfs : initramfs.conf dans conf/, chaque fichier de conf.d au nom retenu
# (maybe_add_conf) dans conf/conf.d/, puis conf/conf.d/root réécrit en « ROOT=${ROOT} »
# dès qu'un fichier pose ROOT ; chaque module de modules nommé dans conf/modules
# (add_modules_from_file, force_load).
mkdir -p "$D/conf/conf.d"
cp -p "$R/etc/initramfs-tools/initramfs.conf" "$D/conf/" 2>/dev/null || true
# maybe_add_conf : le conf.d du paquet que /etc ne masque pas, puis celui de /etc, au nom
# retenu par le même filtre (la locale compte). copy_file : quand le fichier, ou un dossier
# au-dessus de lui, est un lien, l'image porte un lien relatif vers la copie du fichier
# visé, posée à son chemin réel.
confd=()
for f in "$R"/usr/share/initramfs-tools/conf.d/*; do
  [ -e "$R/etc/initramfs-tools/conf.d/${f##*/}" ] || confd+=("$f")
done
confd+=("$R"/etc/initramfs-tools/conf.d/*)
for f in "${confd[@]}"; do
  [ -f "$f" ] || continue
  n="${f##*/}"
  if ! [[ $n =~ ^[[:alnum:]][[:alnum:]._-]*$ ]] || [[ $n == *.dpkg-* ]]; then continue; fi
  reel="$(readlink -f "$f")"
  if [ "$reel" != "$(realpath -s "$f")" ]; then
    mkdir -p "$D$(dirname "$reel")"; cp -p "$reel" "$D$reel"
    ln -rs "$D$reel" "$D/conf/conf.d/${f##*/}"
  else
    cp -p "$f" "$D/conf/conf.d/"
  fi
done
( set +u; ROOT=""
  for f in "$R/etc/initramfs-tools/initramfs.conf" "${confd[@]}"; do
    if [ -f "$f" ]; then . "$f"; fi
  done
  if [ -n "$ROOT" ]; then echo "ROOT=${ROOT}" > "$D/conf/conf.d/root"; fi )
if [ -f "$R/etc/initramfs-tools/modules" ]; then
  grep '^[^#]' "$R/etc/initramfs-tools/modules" | while read -r m a; do
    if [ -n "$m" ]; then echo "$m $a"; fi
  done > "$D/conf/modules"
fi
# Comme le crochet de dropbear-initramfs de Debian 13 : dropbear.conf copié, et
# authorized_keys toujours écrit — sans fichier sur le disque, composé des id_*.pub du
# dossier, vide quand il n'y en a pas.
if [ -f "$R/etc/dropbear/initramfs/dropbear.conf" ] && [ -z "${FAUX_DPKG_ABSENT:-}${FAUX_DPKG_RESIDU:-}" ]; then
  : > "$D/usr/sbin/dropbear"
  mkdir -p "$D/etc/dropbear" "$D/root-banc/.ssh"
  cp -p "$R/etc/dropbear/initramfs/dropbear.conf" "$D/etc/dropbear/"
  if [ -f "$R/etc/dropbear/initramfs/authorized_keys" ]; then
    cp "$R/etc/dropbear/initramfs/authorized_keys" "$D/root-banc/.ssh/"
  else
    for t in dsa rsa ecdsa ed25519; do
      if [ -f "$R/etc/dropbear/initramfs/id_$t.pub" ]; then cat "$R/etc/dropbear/initramfs/id_$t.pub"; fi
    done > "$D/root-banc/.ssh/authorized_keys"
  fi
fi
if [ -n "${FAUX_CONCURRENT:-}" ]; then mkdir -p "$D/scripts/local-top"; : > "$D/scripts/local-top/$FAUX_CONCURRENT"; fi
if [ -n "${FAUX_INITRD_SANS:-}" ]; then find "$D" -path "*${FAUX_INITRD_SANS}*" -delete; fi
tar -C "$D" -cf "$img.nouveau" . && mv "$img.nouveau" "$img"
find "$D" -mindepth 1 -delete; rmdir "$D"
printf 'update-initramfs %s\n' "$v" >> "$FAUX_JOURNAL"
if [ -n "${FAUX_RASPI:-}" ]; then
  fw="$R/boot/firmware"; mkdir -p "$fw"
  # Comme z50-raspi-firmware : l'image la plus récente par version, hors .dpkg-bak et
  # .old-dkms (un .bak.* y entre), copiée sans garder sa date.
  cp "$(printf '%s\n' "$R"/boot/initrd.img-* | grep -Ev '\.(dpkg-bak|old-dkms)$' | sort -V -r | head -1)" "$fw/initramfs8"
  printf 'initramfs initramfs8 followkernel\n' > "$fw/config.txt"
  printf 'console=serial0,115200 root=/dev/mapper/racine_crypt %s\n' "$(cat "$R/etc/default/raspi-extra-cmdline" 2>/dev/null)" > "$fw/cmdline.txt"
fi
for h in "$R"/etc/initramfs/post-update.d/*; do
  [ -x "$h" ] || continue
  case "${h##*/}" in *[!A-Za-z0-9_-]*) continue ;; esac
  SKG="$S" CRYPTTAB="$R/etc/crypttab" FW="$R/boot/firmware" AK="$R/etc/dropbear/initramfs/authorized_keys" \
    ITC="$R/etc/initramfs-tools" ITC_USR="$R/usr/share/initramfs-tools" "$h" "$v" "$img" || exit 1
done
EOF
# La taille d'une vraie liste (plus de 64 Kio, ce que tient un tube) : un `grep -q` en
# bout de tube y sort au premier motif, et sous pipefail l'écrivain échoue.
cat > "$BANC/bin/lsinitramfs" <<'EOF'
#!/bin/sh
[ -z "${FAUX_LSINITRAMFS_ECHEC:-}" ] || exit 1
[ -f "$1" ] || exit 1
l="$(tar -tf "$1" 2>/dev/null)" || exit 1
printf '%s\n' "$l" | sed 's|^\./||'
seq 1 6000 | sed 's|^|usr/lib/modules/banc/kernel/drivers/module-|; s|$|.ko|'
EOF
# FAUX_UNMK_ECHEC=1 : l'image ne s'extrait pas.
cat > "$BANC/bin/unmkinitramfs" <<'EOF'
#!/bin/sh
[ -z "${FAUX_UNMK_ECHEC:-}" ] || exit 1
mkdir -p "$2" && tar -xf "$1" -C "$2"
EOF
# Comme grub-mkconfig : /etc/default/grub, puis chaque grub.d/*.cfg, sourcés ; la ligne
# du noyau de la première entrée porte ce qu'ils laissent.
cat > "$BANC/bin/update-grub" <<'EOF'
#!/bin/sh
R="$SELFRECOVER_RACINE"
mkdir -p "$R/boot/grub"
(
  GRUB_CMDLINE_LINUX=""; GRUB_CMDLINE_LINUX_DEFAULT=""
  . "$R/etc/default/grub"
  for f in "$R"/etc/default/grub.d/*.cfg; do [ -f "$f" ] && . "$f"; done
  printf 'menuentry "Debian" {\n\tlinux\t/boot/vmlinuz root=/dev/mapper/racine_crypt ro %s %s\n}\n' \
    "$GRUB_CMDLINE_LINUX" "$GRUB_CMDLINE_LINUX_DEFAULT"
) > "$R/boot/grub/grub.cfg"
echo update-grub >> "$FAUX_JOURNAL"
EOF
# FAUX_DPKG_ABSENT=1 : dropbear-initramfs n'est pas installé (un poste) ; FAUX_DPKG_RESIDU=1 :
# il a été retiré sans purge, sa configuration restée — comme le vrai, `dpkg -s` le dit
# encore là, `dpkg-query` dit « config-files ».
cat > "$BANC/bin/dpkg" <<'EOF'
#!/bin/sh
[ -z "${FAUX_DPKG_ABSENT:-}" ] && [ "$1" = -s ] && [ "$2" = dropbear-initramfs ]
EOF
cat > "$BANC/bin/dpkg-query" <<'EOF'
#!/bin/sh
for a in "$@"; do p="$a"; done
[ "$p" = dropbear-initramfs ] && [ -z "${FAUX_DPKG_ABSENT:-}" ] || { echo "dpkg-query: no packages found matching $p" >&2; exit 1; }
if [ -n "${FAUX_DPKG_RESIDU:-}" ]; then printf 'config-files'; else printf 'installed'; fi
EOF
# Les copies de sauvegarde vivent dans le banc, qui peut être sur un tmpfs : le
# support se dit disque, et le contrôle de verifie-sauvegardes.sh juge le reste.
cat > "$BANC/bin/findmnt" <<'EOF'
#!/bin/sh
champs=""
while [ $# -gt 0 ]; do case "$1" in -no|-o) champs="$2"; shift ;; esac; shift; done
out=""
for c in $(printf '%s' "$champs" | tr ',' ' '); do
  case "$c" in SOURCE) v=/dev/banc-sauvegardes ;; FSTYPE) v=ext4 ;; TARGET) v=/srv/banc ;; *) v="" ;; esac
  out="${out:+$out }$v"
done
printf '%s\n' "$out"
EOF
# Le support des copies est un disque à lui ; un volume simulé (un fichier) n'est pas
# un périphérique bloc, comme le vrai lsblk le dit.
cat > "$BANC/bin/lsblk" <<'EOF'
#!/bin/sh
for a in "$@"; do dev="$a"; done
[ "$dev" = /dev/banc-sauvegardes ] || { echo "lsblk: $dev : n'est pas un périphérique bloc" >&2; exit 32; }
# FAUX_LSBLK_PARENT=<nom> : le support des copies descend de ce volume.
printf 'banc-sauvegardes part\n'
[ -z "${FAUX_LSBLK_PARENT:-}" ] || printf '%s crypt\n' "$FAUX_LSBLK_PARENT"
printf 'banc disk\n'
EOF
# FAUX_MV_REFUSE=<fin de chemin> : le renommage vers cette destination échoue.
VRAI_MV="$(command -v mv)"
cat > "$BANC/bin/mv" <<EOF
#!/bin/sh
eval "dernier=\\\${\$#}"
case "\$dernier" in *"\${FAUX_MV_REFUSE:-//jamais//}") echo "faux mv : renommage refusé" >&2; exit 1 ;; esac
exec "$VRAI_MV" "\$@"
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
  mkdir -p "$r/lib/modules/$KR" "$BANC/image-nue/usr/bin"
  : > "$BANC/image-nue/usr/bin/busybox"
  tar -C "$BANC/image-nue" -cf "$r/boot/initrd.img-$KR" .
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
  SORTIE="$(env PATH="$BANC/bin:$PATH" SELFRECOVER_OUTILS="$BANC/bin" SELFRECOVER_RACINE="$r" \
              SELFRECOVER_TMPDIR="$BANC/tmp" FAUX_JOURNAL="$JOURNAL" FAUX_NOYAU="$KR" ROOT_NAME=racine_crypt \
              "${vars[@]}" timeout 120 bash "$ATELIER/install.sh" "${args[@]}" < <(if [ -n "${REPONSES:-}" ]; then printf '%s\n' $REPONSES; else yes o; fi 2>/dev/null) 2>&1)"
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
cp "$BANC/donnees.img" "$BANC/entete-donnees.img"
SERVEUR=(ROOT_DEV="$BANC/racine.img" DATA_DEV="$BANC/donnees.img" DROPBEAR=oui SSH_PUBKEY="$BANC/cle.pub"
         SHELL_AMORCAGE=ferme NET_MODULE=r8169 ENTETE_SAUVEGARDE="$BANC/entete.img"
         ENTETE_SAUVEGARDE_DONNEES="$BANC/entete-donnees.img")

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
cas "… celle du volume secondaire aussi" dit "Sauvegarde de l'en-tête de $BANC/donnees.img — .*PÉRIMÉE"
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
cas "… le manifeste porte la version et les sept pièces" \
  test "$(grep -c '^0\.7\.0	' "$R/etc/selfkeyguard/installe.sha256")" = 7
cas "… le vrai garde-fou a tourné à la régénération, et dit l'image complète" dit "initramfs $KR complet"

cp "$BANC/racine.img" "$BANC/entete.img"; cp "$BANC/donnees.img" "$BANC/entete-donnees.img"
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
AK_AVANT="$(somme "$AKR")"
lancer "$R" "${SERVEUR[@]}" SSH_PUBKEY="$AKR"
cas "SSH_PUBKEY qui EST le fichier en place : code 0, authorized_keys intact" test "$CODE:$(somme "$AKR")" = "0:$AK_AVANT"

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
cas "… et TERMINÉ n'est pas dit" bash -c '! grep -q "=== TERMINÉ" <<<"$1"' _ "$SORTIE"
cas "… ni le test par redémarrage proposé : NE REDÉMARRE PAS" \
  bash -c '! grep -q "TESTER par redémarrage" <<<"$1" && grep -q "NE REDÉMARRE PAS" <<<"$1"' _ "$SORTIE"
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
    | env PATH="$BANC/bin:$PATH" SELFRECOVER_OUTILS="$BANC/bin" SKG="$SKGE" SELFRECOVER_SALT="$SEL_E" SELFRECOVER_TMPDIR="$BANC/tmp" \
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

# La même machine, équipée en raw : slot raw, keyscript raw actif, borne de 32, aucun
# marqueur. La clé hex n'ouvre rien : sans refus, install.sh ajoutait un slot hex et
# remplaçait le keyscript actif — la migration du §15, sans le redémarrage qui la prouve.
R="$BANC/ancienne-raw"; mkdir -p "$R"
volume "$BANC/racine-raw.img" 41414141-banc-0000-0000-000000000041
printf '%s' o | python3 "$MODULE/selfrecover_derive.py" --stdin --salt "$SEL_E" --label disk --format raw \
  | sha256sum | cut -c1-64 >> "$BANC/racine-raw.img"
nouvelle_racine "$R" 41414141-banc-0000-0000-000000000041
sed -i 's|^racine_crypt .*|&,keyscript=/etc/selfkeyguard/selfrecover-keyscript.sh,keyfile-size=32|' "$R/etc/crypttab"
mkdir -p "$R/etc/selfkeyguard"
printf '%s' "$SEL_E" > "$R/etc/selfkeyguard/selfrecover_salt"
sed 's/--format hex$/--format raw/' "$MODULE/selfrecover-keyscript.sh" > "$R/etc/selfkeyguard/selfrecover-keyscript.sh"
chmod 0755 "$R/etc/selfkeyguard/selfrecover-keyscript.sh"
# /etc photographié, et non la racine : le verrou de /run se pose avant les préalables.
AVANT="$(photo "$R/etc")"; : > "$JOURNAL"
lancer "$R" ROOT_DEV="$BANC/racine-raw.img" DROPBEAR=non J_ACCEPTE_SANS_SAUVEGARDE=oui
cas "⭐ machine équipée en raw avant le marqueur : refus, code 1" code_est 1
cas "⭐ … AVANT tout geste : aucun slot, rien d'écrit dans /etc, aucun filet" \
  test "$(journal_n luksAddKey):$(photo "$R/etc"):$([ -e "$R/root" ] && echo filets)" = "0:$AVANT:"
cas "… il renvoie à la migration du §15" dit "§15"
lancer "$R" ROOT_DEV="$BANC/racine-raw.img" DROPBEAR=non J_ACCEPTE_SANS_SAUVEGARDE=oui -- --verifier
cas "… --verifier le dit non jugeable, code 3" test "$CODE:$(grep -c 'NON JUGEABLE.*§15' <<<"$SORTIE")" = "3:1"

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

# ======================================================================
# Chaque cas ⭐ de cette section vient de l'audit à deux visions des lots 1 à 3, et
# rougit sur l'install.sh d'avant le correctif.
echo
echo "▸ Les paramètres de la pose, et ce que le démarrage lira vraiment"
R="$BANC/l3b"; mkdir -p "$R"
volume "$BANC/l3b.img" aaaaaaaa-banc-0000-0000-00000000000a
nouvelle_racine "$R" aaaaaaaa-banc-0000-0000-00000000000a
cp "$BANC/l3b.img" "$BANC/l3b-entete.img"
AKB="$R/etc/dropbear/initramfs/authorized_keys"
O_BANC='command="/etc/selfkeyguard/selfrecover-secours.sh",no-port-forwarding,no-agent-forwarding,no-X11-forwarding'
L3B=(ROOT_DEV="$BANC/l3b.img" DROPBEAR=oui SSH_PUBKEY="$BANC/cle.pub" SHELL_AMORCAGE=ferme NET_MODULE=r8169
     DROPBEAR_PORT=4748 ROOTDELAY=120 ENTETE_SAUVEGARDE="$BANC/l3b-entete.img")
lancer "$R" "${L3B[@]}"
cas "pose sans copie du sel : arrêt à 3 bis, code 1" code_est 1
cas "⭐ … le manifeste porte déjà les pièces posées avant l'arrêt" \
  test "$(grep -c '^0\.7\.0	' "$R/etc/selfkeyguard/installe.sha256" 2>/dev/null)" -ge 5
cp "$R/etc/selfkeyguard/selfrecover_salt" "$BANC/l3b-sel"
lancer "$R" "${L3B[@]}" SEL_SAUVEGARDE="$BANC/l3b-sel"
cas "copie du sel donnée : slot ajouté, INCOMPLET (copie d'en-tête périmée)" code_est 3
cp "$BANC/l3b.img" "$BANC/l3b-entete.img"
APRES="$(photo "$R")"; : > "$JOURNAL"
lancer "$R"
cas "⭐ relancé SANS AUCUN paramètre : repris de la pose, TERMINÉ, code 0" code_est 0
cas "… il dit ce qu'il a repris" dit "repris de la pose précédente"
cas "… sans un geste, l'arbre identique" test "$(wc -l < "$JOURNAL"):$(photo "$R")" = "0:$APRES"
cas "… le port et le délai de la pose sont gardés" \
  test "$(grep -c '^DROPBEAR_OPTIONS="-p 4748 ' "$R/etc/dropbear/initramfs/dropbear.conf"):$(awk '$1 == "linux"' "$R/boot/grub/grub.cfg" | grep -c 'rootdelay=120')" = "1:1"
# Une machine d'avant la 0.7.0 : ni installe.conf, ni copie de la clé.
mv "$R/etc/selfkeyguard/installe.conf" "$BANC/l3b.conf"
mv "$R/etc/selfkeyguard/cle-amorcage.pub" "$BANC/l3b-cle.pub"
AVANT="$(photo "$R")"
lancer "$R" ROOT_DEV="$BANC/l3b.img" ENTETE_SAUVEGARDE="$BANC/l3b-entete.img" SEL_SAUVEGARDE="$BANC/l3b-sel"
cas "⭐ sans installe.conf ni SSH_PUBKEY, dropbear posé : refus, code 1, rien d'écrit" \
  test "$CODE:$(photo "$R")" = "1:$AVANT"
cas "… il dit ce qui manque" dit "SSH_PUBKEY manque"
mv "$BANC/l3b.conf" "$R/etc/selfkeyguard/installe.conf"
mv "$BANC/l3b-cle.pub" "$R/etc/selfkeyguard/cle-amorcage.pub"
# Ce qui suit redonne ses paramètres à chaque relance : chaque cas mesure son défaut,
# et non la reprise de la pose, déjà jugée au-dessus.
L3B_TOUT=("${L3B[@]}" SEL_SAUVEGARDE="$BANC/l3b-sel")

ssh-keygen -q -t ed25519 -N '' -C banc-sh -f "$BANC/cle-sh" || { echo "❌ ssh-keygen"; exit 1; }
ssh-keygen -q -t ed25519 -N '' -C banc-pty -f "$BANC/cle-pty" || { echo "❌ ssh-keygen"; exit 1; }
ssh-keygen -q -t ed25519 -N '' -C banc-nue -f "$BANC/cle-nue" || { echo "❌ ssh-keygen"; exit 1; }
printf 'command="/bin/sh" %s\n' "$(cat "$BANC/cle-sh.pub")" >> "$AKB"
lancer "$R" "${L3B_TOUT[@]}" -- --verifier
cas "⭐ une clé bornée sur /bin/sh n'est pas « fermé » : --verifier la nomme" \
  dit "bornée(s) sur une autre commande que le secours : /bin/sh"
lancer "$R" "${L3B_TOUT[@]}"
cas "… relancé, gardée telle quelle par la question, choix inscrit, TERMINÉ" \
  test "$CODE:$(grep -c '^command="/bin/sh" ' "$AKB"):$(grep -c 'cle-bornee-ailleurs:' "$R/etc/selfkeyguard/renoncements.log")" = "0:1:1"
cas "⭐ … et le verdict ne dit pas « FERMÉ » tout court : il compte la clé gardée" \
  dit "FERMÉ, sauf 1 clé(s) bornée(s) sur une autre commande"
printf 'no-pty %s\n' "$(cat "$BANC/cle-pty.pub")" >> "$AKB"
lancer "$R" "${L3B_TOUT[@]}"
cas "⭐ une clé no-pty ajoutée à la main : bornée sur le secours, no-pty ôté" \
  grep -qF "$O_BANC $(cut -d' ' -f1,2 "$BANC/cle-pty.pub")" "$AKB"
# Une machine de la 0.6.x : « laissé ouvert » au journal, puis fermée sans que rien ne
# l'inscrive. Une clé nue ajoutée plus tard ne doit pas passer pour un choix.
{ grep -v 'shell-amorcage-' "$R/etc/selfkeyguard/renoncements.log"
  printf '2026-09-21T10:00:00+02:00\tshell-amorcage-laisse-ouvert\n'; } > "$BANC/renon"
cp "$BANC/renon" "$R/etc/selfkeyguard/renoncements.log"
lancer "$R" "${L3B_TOUT[@]}" SHELL_AMORCAGE=demander
cas "un « laissé ouvert » ancien sous des clés toutes bornées : la fermeture s'inscrit" \
  test "$(awk 'match($0, /shell-amorcage-[a-z-]+/) { d = substr($0, RSTART, RLENGTH) } END { print d }' "$R/etc/selfkeyguard/renoncements.log")" = shell-amorcage-ferme
cat "$BANC/cle-nue.pub" >> "$AKB"
lancer "$R" "${L3B_TOUT[@]}" SHELL_AMORCAGE=demander
cas "⭐ une clé nue ajoutée ensuite : bornée, l'ancien « ouvert » ne vaut plus" \
  test "$CODE:$(grep -c "^ssh-ed25519 $(base64_de "$BANC/cle-nue.pub")" "$AKB")" = "0:0"

printf 'DROPBEAR_OPTIONS="-p 22"\n' >> "$R/etc/dropbear/initramfs/dropbear.conf"
lancer "$R" "${L3B_TOUT[@]}" -- --verifier
cas "⭐ une ligne DROPBEAR_OPTIONS plus bas que la nôtre : --verifier la voit" dit "DROPBEAR_OPTIONS vaut « -p 22 »"
lancer "$R" "${L3B_TOUT[@]}"
cas "… relancé : la nôtre seule, TERMINÉ" \
  test "$CODE:$(grep -c '^DROPBEAR_OPTIONS=' "$R/etc/dropbear/initramfs/dropbear.conf")" = "0:1"
printf 'IP=none\n' >> "$R/etc/initramfs-tools/initramfs.conf"
lancer "$R" "${L3B_TOUT[@]}"
cas "⭐ IP=dhcp puis IP=none : la dernière se juge, INCOMPLET, code 3" code_est 3
cas "… il la nomme" dit "IP=none (la dernière affectation"
sed -i '$d' "$R/etc/initramfs-tools/initramfs.conf"

mkdir -p "$R/etc/default/grub.d"
printf 'GRUB_CMDLINE_LINUX_DEFAULT="console=ttyS0"\n' > "$R/etc/default/grub.d/50-hebergeur.cfg"
env SELFRECOVER_RACINE="$R" FAUX_JOURNAL="$BANC/journal-grub" "$BANC/bin/update-grub"
: > "$JOURNAL"
lancer "$R" "${L3B_TOUT[@]}"
cas "⭐ un grub.d qui redéfinit la ligne du noyau : arrêt avant tout geste, code 1" \
  test "$CODE:$(wc -l < "$JOURNAL")" = "1:0"
cas "… il nomme grub.d" dit "grub.d"
rm "$R/etc/default/grub.d/50-hebergeur.cfg"
env SELFRECOVER_RACINE="$R" FAUX_JOURNAL="$BANC/journal-grub" "$BANC/bin/update-grub"
sed -i 's/ rootdelay=120//' "$R/etc/default/grub"
printf '# rootdelay=120 essayé à la main\n' >> "$R/etc/default/grub"
lancer "$R" "${L3B_TOUT[@]}"
# Ce qui se juge : la ligne effective de /etc/default/grub, que la prochaine mise à
# jour de noyau relira ; grub.cfg peut encore porter le délai de sa génération d'avant.
cas "⭐ rootdelay= dans un commentaire seul : posé sur la ligne effective, TERMINÉ" \
  test "$CODE:$( (. "$R/etc/default/grub"; printf '%s\n' "$GRUB_CMDLINE_LINUX_DEFAULT") | grep -c 'rootdelay=120')" = "0:1"

{ grep -v -- "$(base64_de "$BANC/cle.pub")" "$AKB"; printf '%s,%s\n' "$O_BANC" "$(cat "$BANC/cle.pub")"; } > "$BANC/ak-virgule"
cp "$BANC/ak-virgule" "$AKB"
lancer "$R" "${L3B_TOUT[@]}"
cas "⭐ la ligne à virgule de la 0.6.2 : remplacée par la clé bien formée, TERMINÉ" \
  test "$CODE:$(grep -cF "$O_BANC $(cut -d' ' -f1,2 "$BANC/cle.pub")" "$AKB")" = "0:1"
# Un fichier propre d'abord : le cas mesure la ligne d'une AUTRE clé, et non ce que le
# cas précédent aurait laissé.
printf '%s %s\n%s,%s\n' "$O_BANC" "$(cat "$BANC/cle.pub")" "$O_BANC" "$(cat "$BANC/autre.pub")" > "$AKB"
AK_AV="$(somme "$AKB")"; : > "$JOURNAL"
lancer "$R" "${L3B_TOUT[@]}"
cas "⭐ la ligne illisible d'une autre clé : arrêt avant tout geste, code 1" test "$CODE:$(wc -l < "$JOURNAL")" = "1:0"
cas "… authorized_keys intact" test "$(somme "$AKB")" = "$AK_AV"
sed -i '$d' "$AKB"

printf '# version d après\n' >> "$ATELIER/initramfs-hook-selfrecover"
lancer "$R" "${L3B_TOUT[@]}" FAUX_MV_REFUSE=/etc/initramfs-tools/hooks/selfrecover
cas "renommage du hook refusé : arrêt, code 1" code_est 1
cas "⭐ … aucun fichier de plus que le hook dans hooks/ (update-initramfs l'exécuterait)" \
  test "$(ls "$R/etc/initramfs-tools/hooks")" = selfrecover
cas "⭐ … le code de la commande en échec ramené à 1, et dit" dit "échec d'une commande"
lancer "$R" "${L3B_TOUT[@]}"
cas "… relancé : le hook neuf posé, TERMINÉ" \
  test "$CODE:$(cmp -s "$ATELIER/initramfs-hook-selfrecover" "$R/etc/initramfs-tools/hooks/selfrecover" && echo pareil)" = "0:pareil"

# ======================================================================
echo
echo "▸ La ligne de crypttab, les fins de ligne, ce qui doit arrêter avant le slot"
R="$BANC/l3b-ct"; mkdir -p "$R"
volume "$BANC/l3b-ct.img" bbbbbbbb-banc-0000-0000-00000000000b
nouvelle_racine "$R" bbbbbbbb-banc-0000-0000-00000000000b
{ printf '# <target> <source> <key> <options>\nautre_crypt UUID=cccccccc-banc-0000-0000-00000000000c /etc/keys/autre.key luks\n'
  grep -v '^#' "$R/etc/crypttab"; } > "$BANC/ct"
cp "$BANC/ct" "$R/etc/crypttab"
AVANT="$(photo "$R")"
lancer "$R" ROOT_DEV="$BANC/l3b-ct.img" ROOT_NAME=autre_crypt DROPBEAR=non J_ACCEPTE_SANS_SAUVEGARDE=oui
cas "⭐ ROOT_NAME qui désigne un autre volume que ROOT_DEV : refus, code 1, rien d'écrit" \
  test "$CODE:$(photo "$R")" = "1:$AVANT"
lancer "$R" ROOT_DEV="$BANC/l3b-ct.img" ROOT_NAME= DROPBEAR=non J_ACCEPTE_SANS_SAUVEGARDE=oui
cas "⭐ ROOT_NAME à deviner, une autre ligne LUKS en tête : la bonne ligne, TERMINÉ" \
  test "$CODE:$(grep -c '^autre_crypt .*keyscript' "$R/etc/crypttab"):$(grep -c '^racine_crypt .*keyscript=/etc/selfkeyguard/selfrecover-keyscript.sh' "$R/etc/crypttab")" = "0:0:1"

R="$BANC/l3b-fins"; mkdir -p "$R"
volume "$BANC/fins.img" dddddddd-banc-0000-0000-00000000000d
volume "$BANC/fins-donnees.img" eeeeeeee-banc-0000-0000-00000000000e
nouvelle_racine "$R" dddddddd-banc-0000-0000-00000000000d
for f in etc/crypttab etc/fstab etc/initramfs-tools/initramfs.conf; do
  printf '%s' "$(cat "$R/$f")" > "$BANC/sans-fin" && cp "$BANC/sans-fin" "$R/$f"
done
printf 'e1000e' > "$R/etc/initramfs-tools/modules"
lancer "$R" ROOT_DEV="$BANC/fins.img" DATA_DEV="$BANC/fins-donnees.img" DROPBEAR=oui SSH_PUBKEY="$BANC/cle.pub" \
  SHELL_AMORCAGE=ferme NET_MODULE=r8169 J_ACCEPTE_SANS_SAUVEGARDE=oui
cas "⭐ fichiers sans saut de ligne final : TERMINÉ, code 0" code_est 0
cas "… la ligne racine de crypttab garde ses quatre colonnes" \
  test "$(awk '$1 == "racine_crypt" { print NF }' "$R/etc/crypttab")" = 4
cas "… la ligne / de fstab garde ses six colonnes" test "$(awk '$2 == "/" { print NF }' "$R/etc/fstab")" = 6
cas "… modules : e1000e et r8169, chacun sur sa ligne" test "$(grep -cx 'e1000e\|r8169' "$R/etc/initramfs-tools/modules")" = 2
cas "⭐ … modules copié avant d'être modifié" \
  test "$(find "$R/etc/initramfs-tools" -name 'modules.avant-module.*' | wc -l)" = 1
cas "… IP=dhcp sur sa propre ligne" grep -qx 'IP=dhcp' "$R/etc/initramfs-tools/initramfs.conf"
# Sur une racine à elle, posée sans défaut : le cas mesure l'essai du fichier-clé, et
# non ce qu'un autre cas aurait laissé.
R="$BANC/l3b-fk"; mkdir -p "$R"
volume "$BANC/fk.img" 16161616-banc-0000-0000-000000000016
volume "$BANC/fk-donnees.img" 17171717-banc-0000-0000-000000000017
nouvelle_racine "$R" 16161616-banc-0000-0000-000000000016
FK=(ROOT_DEV="$BANC/fk.img" DATA_DEV="$BANC/fk-donnees.img" DROPBEAR=non J_ACCEPTE_SANS_SAUVEGARDE=oui)
lancer "$R" "${FK[@]}"
cas "volume secondaire posé : TERMINÉ" code_est 0
: > "$JOURNAL"
lancer "$R" "${FK[@]}" FAUX_CS_FAUTE=open:3:fk-donnees
cas "⭐ essai du fichier-clé en panne (code 3) : arrêt, aucun slot ajouté" test "$CODE:$(journal_n luksAddKey)" = "1:0"

R="$BANC/l3b-code"; mkdir -p "$R"
volume "$BANC/code.img" ffffffff-banc-0000-0000-00000000000f
nouvelle_racine "$R" ffffffff-banc-0000-0000-00000000000f
lancer "$R" ROOT_DEV="$BANC/code.img" DROPBEAR=non J_ACCEPTE_SANS_SAUVEGARDE=oui FAUX_CS_FAUTE=luksAddKey:2
cas "⭐ luksAddKey refusé (code 2) : install.sh sort en 1, pas en 2" code_est 1
cas "… et le dit" dit "échec d'une commande (code 2)"
# La garde se joue d'abord SEULE, extraite du script : une copie qui accepterait `//`
# (une copie d'avant, sous canari) ne se lance jamais contre la vraie racine du poste.
GARDE_RACINE="$(sed -n '/^RACINE=""$/,/^fi$/p' "$ATELIER/install.sh")"
if [ -n "$GARDE_RACINE" ] && ! bash -c 'die() { exit 1; }; SELFRECOVER_RACINE=//; '"$GARDE_RACINE"'; exit 0' >/dev/null 2>&1; then
  lancer "//" ROOT_DEV="$BANC/code.img" DROPBEAR=non
else
  CODE=0; SORTIE="la garde extraite accepte // : le script n'est pas lancé contre la vraie racine"
fi
cas "SELFRECOVER_RACINE=// : refusée, code 1" test "$CODE" = 1
cas "⭐ … elle désigne la vraie racine, et c'est dit" dit "désigne la vraie racine"

R="$BANC/l3b-pre"; mkdir -p "$R"
volume "$BANC/pre.img" 12121212-banc-0000-0000-000000000012
nouvelle_racine "$R" 12121212-banc-0000-0000-000000000012
sed -i 's|^racine_crypt .*|&,keyscript=/lib/cryptsetup/scripts/passdev|' "$R/etc/crypttab"
: > "$JOURNAL"
lancer "$R" ROOT_DEV="$BANC/pre.img" DROPBEAR=non J_ACCEPTE_SANS_SAUVEGARDE=oui
cas "⭐ keyscript étranger sur la ligne racine : arrêt AVANT le slot, code 1" test "$CODE:$(journal_n luksAddKey)" = "1:0"
cas "… il dit qu'aucun geste n'est fait" dit "aucun geste n'est fait"
cas "⭐ … sans même créer /etc/selfkeyguard (le verrou vit sous /run)" test ! -e "$R/etc/selfkeyguard"
sed -i 's|,keyscript=/lib/cryptsetup/scripts/passdev|,keyfile-size=32|' "$R/etc/crypttab"
: > "$JOURNAL"
REPONSES="o n" lancer "$R" ROOT_DEV="$BANC/pre.img" DROPBEAR=non J_ACCEPTE_SANS_SAUVEGARDE=oui
cas "borne de 32 sous un keyscript hex à poser, « non » : arrêt AVANT le slot, code 1" \
  test "$CODE:$(journal_n luksAddKey)" = "1:0"
# Ce qui distingue : la question de la borne est celle qui reçoit le « non », avant
# tout geste. Sans elle, le « non » tombe sur l'ajout du slot, qui arrête aussi.
cas "⭐ … le « non » répond à la borne : keyscript et borne ne s'accorderaient pas" dit "ne s'accorderaient pas"
lancer "$R" ROOT_DEV="$BANC/pre.img" DROPBEAR=non J_ACCEPTE_SANS_SAUVEGARDE=oui
cas "… « oui » : TERMINÉ, borne alignée sur 64" test "$CODE:$(grep -c 'keyfile-size=64' "$R/etc/crypttab")" = "0:1"

R="$BANC/l3b-ks"; mkdir -p "$R"
volume "$BANC/ks.img" 13131313-banc-0000-0000-000000000013
nouvelle_racine "$R" 13131313-banc-0000-0000-000000000013
mkdir -p "$R/etc/selfkeyguard"
sed 's/--format hex$/--format raw/' "$MODULE/selfrecover-keyscript.sh" > "$R/etc/selfkeyguard/selfrecover-keyscript.sh"
chmod 0755 "$R/etc/selfkeyguard/selfrecover-keyscript.sh"
lancer "$R" ROOT_DEV="$BANC/ks.img" DROPBEAR=non J_ACCEPTE_SANS_SAUVEGARDE=oui PIECES_RETOUCHEES=garder
cas "⭐ keyscript retouché en raw et gardé : arrêt, code 1" code_est 1
cas "⭐ … AVANT le slot : la question se pose avant le premier geste" test "$(journal_n 'luksAddKey ks')" = 0
cas "… crypttab n'est pas touchée" test "$(grep -c 'keyscript=' "$R/etc/crypttab")" = 0

mkdir -p "$BANC/piege/argon2"
: > "$BANC/piege/argon2/__init__.py"
printf 'open(%s, "w").write("x")\ndef hash_secret_raw(*a, **k):\n    return b""\n' "'$BANC/piege-execute'" \
  > "$BANC/piege/argon2/low_level.py"
( cd "$BANC/piege" && lancer "$BANC/l3b-ks" ROOT_DEV="$BANC/ks.img" DROPBEAR=non -- --verifier )
cas "⭐ un module argon2 posé dans le répertoire courant n'est pas exécuté" test ! -e "$BANC/piege-execute"

# ======================================================================
echo
echo "▸ Un passage à la fois, et un slot qui ne se prouve pas"
R="$BANC/l3b-verrou"; mkdir -p "$R"
volume "$BANC/verrou.img" 14141414-banc-0000-0000-000000000014
nouvelle_racine "$R" 14141414-banc-0000-0000-000000000014
: > "$JOURNAL"
( env PATH="$BANC/bin:$PATH" SELFRECOVER_OUTILS="$BANC/bin" SELFRECOVER_RACINE="$R" SELFRECOVER_TMPDIR="$BANC/tmp" \
    FAUX_JOURNAL="$JOURNAL" FAUX_NOYAU="$KR" ROOT_NAME=racine_crypt ROOT_DEV="$BANC/verrou.img" DROPBEAR=non \
    J_ACCEPTE_SANS_SAUVEGARDE=oui FAUX_CS_LENT=8 timeout 120 bash "$ATELIER/install.sh" < <(yes o 2>/dev/null) > "$BANC/verrou-a.out" 2>&1 ) &
PREMIER=$!
sleep 3
lancer "$R" ROOT_DEV="$BANC/verrou.img" DROPBEAR=non J_ACCEPTE_SANS_SAUVEGARDE=oui
cas "⭐ un second passage pendant le premier : refus, code 1" code_est 1
# Le message du verrou d'installation lui-même : sans lui, le second passage échoue
# quand même, plus tard et pour une autre raison (une course sur la borne).
cas "⭐ … refusé par le verrou d'installation, et c'est dit" dit "le verrou /run/selfrecover-install.verrou est tenu"
wait "$PREMIER"
cas "… le premier finit : TERMINÉ, un seul slot ajouté" \
  test "$(grep -c '=== TERMINÉ' "$BANC/verrou-a.out"):$(journal_n 'luksAddKey verrou')" = "1:1"

SKGX="$BANC/skg-course"; mkdir -p "$SKGX"
for i in 1 2 3 4 5 6 7 8; do volume "$BANC/course$i.img" "99999999-banc-0000-0000-00000000000$i"; done
for i in 1 2 3 4 5 6 7 8; do
  env PATH="$BANC/bin:$PATH" SELFRECOVER_OUTILS="$BANC/bin" \
    bash "$ATELIER/format-slot.sh" inscrire "$BANC/course$i.img" hex "$SKGX" >/dev/null 2>&1 &
done
wait
cas "⭐ huit inscriptions simultanées au marqueur : huit lignes" test "$(wc -l < "$SKGX/format-slot")" = 8

SKGD="$BANC/skg-divergent"; mkdir -p "$SKGD"
printf '#!/bin/sh\ncat >/dev/null\nprintf divergent\n' > "$SKGD/selfrecover_derive_c"; chmod +x "$SKGD/selfrecover_derive_c"
volume "$BANC/enrole3.img" 15151515-banc-0000-0000-000000000015
slots_de() { echo $(($(wc -l < "$1") - 1)); }
: > "$JOURNAL"
SKGE_SAUVE="$SKGE"; SKGE="$SKGD"
enroler "$BANC/enrole3.img" "phrase de banc"
cas "⭐ dérivateur de l'amorçage divergent : le slot ajouté est retiré, code 1" \
  test "$CODE:$(journal_n 'luksAddKey enrole3'):$(journal_n 'luksRemoveKey enrole3'):$(slots_de "$BANC/enrole3.img")" = "1:1:1:1"
enroler "$BANC/enrole3.img" "phrase de banc"
cas "… relancé : toujours un seul slot, rien ne s'accumule" test "$(slots_de "$BANC/enrole3.img")" = 1
SKGE="$SKGE_SAUVE"
export FAUX_CS_FAUTE=open:3
enroler "$BANC/enrole3.img" "phrase de banc"
unset FAUX_CS_FAUTE
cas "⭐ l'essai refusé pour une autre raison (code 3) : aucun slot ajouté, code 1" \
  test "$CODE:$(journal_n 'luksAddKey enrole3')" = "1:2"

# ======================================================================
# Chaque cas ⭐ de cette section vient de la passe de confirmation du correctif 3b, et
# rougit sur l'install.sh de ce correctif.
echo
echo "▸ La passe de confirmation : ce que la reprise de la pose ouvrait, et le reste"
racine_l3c() {  # racine_l3c <nom> <uuid> : une racine neuve et son volume
  R="$BANC/$1"; mkdir -p "$R"; volume "$BANC/$1.img" "$2"; nouvelle_racine "$R" "$2"
}
cas "⭐ le verrou d'inscription du marqueur est à son seul propriétaire (0600)" \
  test "$(stat -c %a "$SKGX/.format-slot.verrou" 2>/dev/null)" = 600
volume "$BANC/enrole4.img" 18181818-banc-0000-0000-000000000018
export FAUX_CS_LENT=4
( enroler "$BANC/enrole4.img" "phrase de banc" ) &
DEUX=$!
sleep 1
enroler "$BANC/enrole4.img" "phrase de banc"
wait "$DEUX"
unset FAUX_CS_LENT
cas "⭐ deux enrôlements lancés seuls, en même temps : un seul slot ajouté" test "$(slots_de "$BANC/enrole4.img")" = 2

# La clé d'amorçage se reprend de la copie gardée par la pose, jamais de son chemin.
racine_l3c l3c-cle 20202020-banc-0000-0000-000000000020
ssh-keygen -q -t ed25519 -N '' -C banc-k1 -f "$BANC/k1" || { echo "❌ ssh-keygen"; exit 1; }
lancer "$R" ROOT_DEV="$BANC/l3c-cle.img" DROPBEAR=oui SSH_PUBKEY="$BANC/k1.pub" SHELL_AMORCAGE=ferme J_ACCEPTE_SANS_SAUVEGARDE=oui
cas "pose avec la clé k1 : TERMINÉ" code_est 0
cas "⭐ … la clé est gardée en copie, à root seul" test "$(stat -c %a "$R/etc/selfkeyguard/cle-amorcage.pub" 2>/dev/null)" = 600
cas "⭐ … le verrou d'installation est sous /run, à son seul propriétaire" \
  test "$(stat -c %a "$R/run/selfrecover-install.verrou" 2>/dev/null)" = 600
cp "$BANC/autre.pub" "$BANC/k1.pub"
lancer "$R" J_ACCEPTE_SANS_SAUVEGARDE=oui
cas "⭐ la clé du fichier d'origine remplacée par un tiers : la relance sans paramètre ne la pose pas" \
  test "$CODE:$(grep -c -- "$(base64_de "$BANC/autre.pub")" "$R/etc/dropbear/initramfs/authorized_keys")" = "0:0"
cas "… elle dit d'où vient la clé" dit "la copie gardée par la pose"
: > "$JOURNAL"
lancer "$R" J_ACCEPTE_SANS_SAUVEGARDE=oui
cas "⭐ TERMINÉ sans un geste : la procédure de test par redémarrage est affichée" \
  bash -c '[ "$2" = 0 ] && grep -q "TESTER par redémarrage" <<<"$1"' _ "$SORTIE" "$(wc -l < "$JOURNAL")"
# Le marqueur prouve l'enrôlement d'hier ; l'épreuve sans redémarrage, celui d'aujourd'hui.
cas "⭐ … précédée de l'épreuve sans redémarrage (verifie-slots.sh --eprouve)" dit "verifie-slots.sh --eprouve"
mkdir -p "$BANC/partage"; chmod 0777 "$BANC/partage"
cp "$BANC/cle.pub" "$BANC/partage/cle.pub"
AVANT="$(photo "$R")"
lancer "$R" SSH_PUBKEY="$BANC/partage/cle.pub" J_ACCEPTE_SANS_SAUVEGARDE=oui
cas "⭐ SSH_PUBKEY dans un dossier que tout compte peut écrire : refus, code 1, rien d'écrit" \
  test "$CODE:$(photo "$R")" = "1:$AVANT"

# Le choix « auto » se garde tel quel : un poste devenu serveur se configure.
racine_l3c l3c-poste 21212121-banc-0000-0000-000000000021
lancer "$R" ROOT_DEV="$BANC/l3c-poste.img" J_ACCEPTE_SANS_SAUVEGARDE=oui FAUX_DPKG_ABSENT=1
cas "pose en parcours poste (dropbear-initramfs absent) : TERMINÉ" code_est 0
lancer "$R" SSH_PUBKEY="$BANC/cle.pub" SHELL_AMORCAGE=ferme J_ACCEPTE_SANS_SAUVEGARDE=oui
cas "⭐ dropbear-initramfs installé ensuite, relance avec SSH_PUBKEY : le serveur se configure" \
  grep -q '^command="/etc/selfkeyguard/selfrecover-secours.sh"' "$R/etc/dropbear/initramfs/authorized_keys"

# Une machine posée avant la 0.7.0 : ce qu'elle porte fait défaut.
racine_l3c l3c-machine 22222222-banc-0000-0000-000000000022
printf 'DROPBEAR_OPTIONS="-p 4748 -s -j -k -I 300"\n' > "$R/etc/dropbear/initramfs/dropbear.conf"
sed -i 's/^GRUB_CMDLINE_LINUX_DEFAULT=.*/GRUB_CMDLINE_LINUX_DEFAULT="quiet rootdelay=120"/' "$R/etc/default/grub"
lancer "$R" ROOT_DEV="$BANC/l3c-machine.img" DROPBEAR=oui SSH_PUBKEY="$BANC/cle.pub" SHELL_AMORCAGE=ferme J_ACCEPTE_SANS_SAUVEGARDE=oui
cas "⭐ sans installe.conf, port et délai non donnés : ceux de la machine gardés (4748, 120)" \
  test "$CODE:$(grep -c '^DROPBEAR_OPTIONS="-p 4748 ' "$R/etc/dropbear/initramfs/dropbear.conf"):$(awk '$1 == "linux"' "$R/boot/grub/grub.cfg" | grep -c 'rootdelay=120')" = "0:1:1"
cas "… et c'est dit" dit "repris de la machine"

# GRUB : une ligne en retrait garde ses paramètres ; un grub.d qui redéfinit arrête avant tout geste.
racine_l3c l3c-grub 23232323-banc-0000-0000-000000000023
sed -i 's/^GRUB_CMDLINE_LINUX_DEFAULT=.*/  GRUB_CMDLINE_LINUX_DEFAULT="quiet console=ttyS0"/' "$R/etc/default/grub"
lancer "$R" ROOT_DEV="$BANC/l3c-grub.img" DROPBEAR=oui SSH_PUBKEY="$BANC/cle.pub" SHELL_AMORCAGE=ferme J_ACCEPTE_SANS_SAUVEGARDE=oui
cas "⭐ ligne GRUB en retrait : console=ttyS0 garde sa place à côté de rootdelay=60" \
  test "$CODE:$(awk '$1 == "linux"' "$R/boot/grub/grub.cfg" | grep -c 'console=ttyS0.*rootdelay=60')" = "0:1"
# Ce que seul le jugement de l'arrivée voit : la source porte le délai, la ligne du
# noyau de grub.cfg, régénérée depuis, ne le porte pas.
printf 'menuentry "Debian" {\n\tlinux\t/boot/vmlinuz root=/dev/mapper/racine_crypt ro quiet\n}\n' > "$R/boot/grub/grub.cfg"
: > "$JOURNAL"
lancer "$R" J_ACCEPTE_SANS_SAUVEGARDE=oui
cas "grub.cfg régénéré sans le délai que la source porte : arrêt avant tout geste" test "$CODE:$(wc -l < "$JOURNAL")" = "1:0"
racine_l3c l3c-grubd 24242424-banc-0000-0000-000000000024
mkdir -p "$R/etc/default/grub.d"
printf 'GRUB_CMDLINE_LINUX_DEFAULT="console=ttyS0"\n' > "$R/etc/default/grub.d/50-hebergeur.cfg"
: > "$JOURNAL"
lancer "$R" ROOT_DEV="$BANC/l3c-grubd.img" DROPBEAR=oui SSH_PUBKEY="$BANC/cle.pub" SHELL_AMORCAGE=ferme J_ACCEPTE_SANS_SAUVEGARDE=oui
cas "⭐ grub.d qui redéfinit la ligne, à la première pose : arrêt AVANT le slot" test "$CODE:$(journal_n luksAddKey)" = "1:0"

# Ce qui doit arrêter avant le premier geste, encore.
racine_l3c l3c-raw 25252525-banc-0000-0000-000000000025
volume "$BANC/l3c-raw-donnees.img" 26262626-banc-0000-0000-000000000026
mkdir -p "$R/etc/selfkeyguard"
printf '25252525-banc-0000-0000-000000000025 raw\n' > "$R/etc/selfkeyguard/format-slot"
: > "$JOURNAL"
lancer "$R" ROOT_DEV="$BANC/l3c-raw.img" DATA_DEV="$BANC/l3c-raw-donnees.img" DROPBEAR=non J_ACCEPTE_SANS_SAUVEGARDE=oui
cas "⭐ racine enrôlée en raw, keyscript hex à poser, secondaire neuf : arrêt AVANT tout slot" \
  test "$CODE:$(journal_n luksAddKey)" = "1:0"
racine_l3c l3c-double 27272727-banc-0000-0000-000000000027
printf 'racine_crypt UUID=99999999-banc-0000-0000-000000000099 none luks\n' >> "$R/etc/crypttab"
AVANT="$(photo "$R")"
lancer "$R" ROOT_DEV="$BANC/l3c-double.img" DROPBEAR=non J_ACCEPTE_SANS_SAUVEGARDE=oui
cas "⭐ le nom de la racine deux fois dans crypttab : refus, code 1, rien d'écrit" test "$CODE:$(photo "$R")" = "1:$AVANT"
racine_l3c l3c-data 28282828-banc-0000-0000-000000000028
volume "$BANC/l3c-d1.img" 29292929-banc-0000-0000-000000000029
volume "$BANC/l3c-d2.img" 30303030-banc-0000-0000-000000000030
lancer "$R" ROOT_DEV="$BANC/l3c-data.img" DATA_DEV="$BANC/l3c-d1.img" DROPBEAR=non J_ACCEPTE_SANS_SAUVEGARDE=oui
cas "volume secondaire d1 posé : TERMINÉ" code_est 0
: > "$JOURNAL"
lancer "$R" DATA_DEV="$BANC/l3c-d2.img" J_ACCEPTE_SANS_SAUVEGARDE=oui
cas "⭐ DATA_DEV qui désigne un autre volume que la ligne de crypttab : refus AVANT tout slot" \
  test "$CODE:$(journal_n luksAddKey)" = "1:0"

# Le réseau : un commentaire de fin de ligne, un .dpkg-old.
racine_l3c l3c-ip 31313131-banc-0000-0000-000000000031
mkdir -p "$R/etc/initramfs-tools/conf.d"
printf 'IP=none\n' > "$R/etc/initramfs-tools/conf.d/10-net"
printf 'IP=dhcp\n' > "$R/etc/initramfs-tools/conf.d/10-net.dpkg-old"
lancer "$R" ROOT_DEV="$BANC/l3c-ip.img" DROPBEAR=oui SSH_PUBKEY="$BANC/cle.pub" SHELL_AMORCAGE=ferme J_ACCEPTE_SANS_SAUVEGARDE=oui
cas "⭐ conf.d/10-net dit none, un .dpkg-old dit dhcp : le démarrage lit none, INCOMPLET" \
  test "$CODE" = 3
rm "$R/etc/initramfs-tools/conf.d/10-net"
printf 'IP=none # coupé pour essai\n' >> "$R/etc/initramfs-tools/initramfs.conf"
lancer "$R" J_ACCEPTE_SANS_SAUVEGARDE=oui
cas "⭐ IP=none suivi d'un commentaire : jugé none, INCOMPLET" test "$CODE" = 3

# Le journal du shell, dropbear.conf, les clés bornées ailleurs, sur une pose fermée.
racine_l3c l3c-shell 32323232-banc-0000-0000-000000000032
AKS="$R/etc/dropbear/initramfs/authorized_keys"; RENON="$R/etc/selfkeyguard/renoncements.log"
lancer "$R" ROOT_DEV="$BANC/l3c-shell.img" DROPBEAR=oui SSH_PUBKEY="$BANC/cle.pub" SHELL_AMORCAGE=ferme J_ACCEPTE_SANS_SAUVEGARDE=oui
cas "pose fermée : TERMINÉ" code_est 0
printf '2026-09-21T10:00:00+02:00\tshell-amorcage-laisse-ouvert' > "$RENON"
lancer "$R" SHELL_AMORCAGE=ferme J_ACCEPTE_SANS_SAUVEGARDE=oui
cas "⭐ renoncements.log sans saut de ligne final : la fermeture s'inscrit sans arrêt" \
  test "$CODE:$(tail -1 "$RENON" | grep -c 'shell-amorcage-ferme$')" = "0:1"
# Un état propre pour la suite : chaque cas mesure son défaut, pas ce que le précédent laisse.
printf '2026-12-01T00:00:00+01:00\tshell-amorcage-ferme\n' > "$RENON"
printf '  DROPBEAR_OPTIONS="-p 23"\n' >> "$R/etc/dropbear/initramfs/dropbear.conf"
lancer "$R" J_ACCEPTE_SANS_SAUVEGARDE=oui
cas "⭐ une ligne DROPBEAR_OPTIONS en retrait plus bas : remplacée, TERMINÉ" \
  test "$CODE:$(grep -c 'DROPBEAR_OPTIONS=' "$R/etc/dropbear/initramfs/dropbear.conf")" = "0:1"
sed -i '/^  DROPBEAR_OPTIONS=/d' "$R/etc/dropbear/initramfs/dropbear.conf"
printf 'command="cryptroot-unlock" %s\n' "$(cat "$BANC/cle-sh.pub")" >> "$AKS"
lancer "$R" J_ACCEPTE_SANS_SAUVEGARDE=oui
cas "une clé bornée sur cryptroot-unlock, gardée par la question : TERMINÉ" code_est 0
sed -i 's|^command="cryptroot-unlock" |command="/bin/sh" |' "$AKS"
lancer "$R" J_ACCEPTE_SANS_SAUVEGARDE=oui -- --verifier
cas "⭐ sa commande devenue /bin/sh : le choix inscrit ne vaut plus, --verifier la nomme" \
  dit "bornée(s) sur une autre commande que le secours : /bin/sh"
sed -i '/cryptroot-unlock\|"\/bin\/sh"/d' "$AKS"
printf '%s,command="/bin/sh" %s\n' "$O_BANC" "$(cat "$BANC/cle-pty.pub")" >> "$AKS"
: > "$JOURNAL"
lancer "$R" J_ACCEPTE_SANS_SAUVEGARDE=oui
cas "⭐ une ligne à deux command= : arrêt avant tout geste, code 1" test "$CODE:$(wc -l < "$JOURNAL")" = "1:0"
sed -i '$d' "$AKS"
# Une machine 0.6.x : « laissé ouvert » au journal, fermée sans trace, puis une clé nue.
printf '2026-09-21T10:00:00+02:00\tshell-amorcage-laisse-ouvert\n' > "$RENON"
cat "$BANC/cle-nue.pub" >> "$AKS"
lancer "$R" J_ACCEPTE_SANS_SAUVEGARDE=oui
cas "⭐ journal « ouvert » seul et clés bornées : la question se repose, la clé nue est bornée" \
  test "$CODE:$(grep -c "^ssh-ed25519 $(base64_de "$BANC/cle-nue.pub")" "$AKS")" = "0:0"

# ======================================================================
# Chaque cas ⭐ de cette section rougit sur l'install.sh du lot 3c : l'image y était
# jugée sur des dates et une liste, jamais par le garde-fou.
echo
echo "▸ L'image d'amorçage, jugée comme le garde-fou la juge"
cas "⭐ une copie d'image dans les filets porte la seconde et le processus (pas d'écrasement)" \
  test "$(find "$BANC/l3c-shell/root/selfrecover-filets" -name 'initrd.img-*.avant-0.7.0.*.*' 2>/dev/null | wc -l)" -ge 1

# Le 13/09 rejoué : un Raspberry Pi, une sauvegarde .bak de l'image laissée dans /boot,
# que raspi-firmware promeut en image d'amorçage.
racine_l3c l4-rpi 33333333-banc-0000-0000-000000000033
rm "$R/etc/default/grub"
mkdir -p "$R/boot/firmware"; printf 'console=serial0,115200\n' > "$R/boot/firmware/cmdline.txt"
cp -p "$R/boot/initrd.img-$KR" "$R/boot/initrd.img-$KR.bak.1757700000"
RPI=(ROOT_DEV="$BANC/l4-rpi.img" DROPBEAR=oui SSH_PUBKEY="$BANC/cle.pub" SHELL_AMORCAGE=ferme
     J_ACCEPTE_SANS_SAUVEGARDE=oui FAUX_RASPI=1)
lancer "$R" "${RPI[@]}"
cas "⭐ Raspberry Pi, une sauvegarde .bak promue en image d'amorçage : INCOMPLET, code 3" code_est 3
cas "… le verdict dit ce que le garde-fou a vu dans l'image chargée" dit "IMAGE D AMORCAGE"
lancer "$R" "${RPI[@]}"
cas "⭐ relancé, la sauvegarde toujours là : toujours pas TERMINÉ (code 3)" code_est 3
rm "$R/boot/initrd.img-$KR.bak.1757700000"
lancer "$R" "${RPI[@]}"
cas "la sauvegarde ôtée de /boot : TERMINÉ" code_est 0

# L'horloge en avance : l'image paraît plus récente que la clé qu'on vient de poser.
racine_l3c l4-horloge 34343434-banc-0000-0000-000000000034
HOR=(ROOT_DEV="$BANC/l4-horloge.img" DROPBEAR=oui SHELL_AMORCAGE=ferme J_ACCEPTE_SANS_SAUVEGARDE=oui)
lancer "$R" "${HOR[@]}" SSH_PUBKEY="$BANC/cle.pub"
cas "pose : TERMINÉ" code_est 0
touch -d '+2 hours' "$R/boot/initrd.img-$KR"
cat "$BANC/cle.pub" "$BANC/autre.pub" > "$BANC/deux-cles.pub"
chmod 0644 "$BANC/deux-cles.pub"   # sous un umask 002, cat la laisserait écrivable par le groupe
: > "$JOURNAL"
lancer "$R" "${HOR[@]}" SSH_PUBKEY="$BANC/deux-cles.pub"
cas "⭐ image datée dans le futur, clé ajoutée : régénérée quand même (le contenu, pas la date)" \
  test "$CODE:$(journal_n "update-initramfs $KR")" = "0:1"
# Le port changé par la relance, l'image toujours datée dans le futur : le garde-fou ne
# compare pas dropbear.conf, et la date ne dit rien. Le passage qui l'écrit, si.
touch -d '+2 hours' "$R/boot/initrd.img-$KR"
: > "$JOURNAL"
lancer "$R" "${HOR[@]}" SSH_PUBKEY="$BANC/deux-cles.pub" DROPBEAR_PORT=4748
cas "⭐ port changé par la relance, image datée dans le futur : régénérée, et l'image porte le port" \
  test "$CODE:$(journal_n "update-initramfs $KR"):$(tar -xOf "$R/boot/initrd.img-$KR" ./etc/dropbear/dropbear.conf 2>/dev/null | grep -c -- '-p 4748')" = "0:1:1"
# Le même changement, quand la régénération échoue avant d'écrire l'image : l'empreinte
# des entrées ne s'inscrit pas, et la relance suivante — qui part d'un disque déjà changé —
# voit l'écart par le contenu de dropbear.conf, quelle que soit la date.
touch -d '+2 hours' "$R/boot/initrd.img-$KR"
lancer "$R" "${HOR[@]}" SSH_PUBKEY="$BANC/deux-cles.pub" DROPBEAR_PORT=5000 FAUX_UPDATE_ECHEC=1
cas "⭐ régénération en échec après un changement de port : INCOMPLET (code 3)" code_est 3
lancer "$R" "${HOR[@]}" SSH_PUBKEY="$BANC/deux-cles.pub" DROPBEAR_PORT=5000
cas "⭐ … relancé : l'image est régénérée et porte le nouveau port, TERMINÉ" \
  test "$CODE:$(tar -xOf "$R/boot/initrd.img-$KR" ./etc/dropbear/dropbear.conf 2>/dev/null | grep -c -- '-p 5000')" = "0:1"

# Deux noyaux installés : chaque image se juge et se régénère.
racine_l3c l4-noyaux 35353535-banc-0000-0000-000000000035
mkdir -p "$R/lib/modules/6.1.0-ancien"
cp -p "$R/boot/initrd.img-$KR" "$R/boot/initrd.img-6.1.0-ancien"
: > "$JOURNAL"
lancer "$R" ROOT_DEV="$BANC/l4-noyaux.img" DROPBEAR=non J_ACCEPTE_SANS_SAUVEGARDE=oui
cas "⭐ deux noyaux installés : les deux images régénérées, TERMINÉ" \
  test "$CODE:$(journal_n "update-initramfs $KR"):$(journal_n 'update-initramfs 6.1.0-ancien')" = "0:1:1"
# --verifier consulte le garde-fou sur chaque image : il ne lui laisse rien écrire.
EMP="$R/etc/selfkeyguard/initramfs.sha256"
cas "la régénération a consigné l'empreinte des images" test -s "$EMP"
mv "$EMP" "$BANC/l4-empreinte"
lancer "$R" ROOT_DEV="$BANC/l4-noyaux.img" DROPBEAR=non J_ACCEPTE_SANS_SAUVEGARDE=oui -- --verifier
cas "--verifier, garde-fou consulté en juge : rien à faire, et l'empreinte n'est pas réécrite" \
  test "$CODE" = 0 -a ! -e "$EMP"
mv "$BANC/l4-empreinte" "$EMP"
lancer "$R" ROOT_DEV="$BANC/l4-noyaux.img" DROPBEAR=non J_ACCEPTE_SANS_SAUVEGARDE=oui FAUX_LSINITRAMFS_ECHEC=1 -- --verifier
cas "lsinitramfs en échec : l'image n'est pas dite à jour (code 3)" code_est 3
cas "… et le verdict dit que lsinitramfs ne la lit pas" dit "lsinitramfs ne la lit pas"
# Un garde-fou posé par une version antérieure ignore le mode juge : consulté par
# --verifier, il consignait l'empreinte de chaque image, et une image altérée dans /boot
# redevenait « concordante ». Le juge est celui du dépôt.
GF="$R/etc/initramfs/post-update.d/zz-verifie-selfrecover"
cp -p "$GF" "$BANC/l4-gf"
sed 's/^JUGE=.*/JUGE=non/' "$BANC/l4-gf" > "$GF"
EMP_AVANT="$(sha256sum < "$EMP")"
lancer "$R" ROOT_DEV="$BANC/l4-noyaux.img" DROPBEAR=non J_ACCEPTE_SANS_SAUVEGARDE=oui -- --verifier
cas "⭐ --verifier sur une machine au garde-fou antérieur : l'empreinte des images n'est pas réécrite" \
  test "$(sha256sum < "$EMP")" = "$EMP_AVANT"
cp -p "$BANC/l4-gf" "$GF"
# L'image qui ne s'extrait pas : le garde-fou n'a rien comparé, le juge n'est pas d'accord.
lancer "$R" ROOT_DEV="$BANC/l4-noyaux.img" DROPBEAR=non J_ACCEPTE_SANS_SAUVEGARDE=oui FAUX_UNMK_ECHEC=1 -- --verifier
cas "⭐ image qui ne s'extrait pas : NON JUGÉE, pas « d'accord » (code 3)" \
  test "$CODE:$(dit 'NON JUGÉE' && echo dit)" = "3:dit"
: > "$JOURNAL"
lancer "$R" ROOT_DEV="$BANC/l4-noyaux.img" DROPBEAR=non J_ACCEPTE_SANS_SAUVEGARDE=oui FAUX_UNMK_ECHEC=1
cas "⭐ … en pose : INCOMPLET, et aucune régénération qui n'y changerait rien" \
  test "$CODE:$(journal_n update-initramfs)" = "3:0"

# Une pièce du disque que l'image ne porte pas : la date de l'image ne le dit pas,
# son contenu si.
GF="$R/etc/initramfs/post-update.d/zz-verifie-selfrecover"
printf '# retouche après la génération\n' >> "$R/etc/selfkeyguard/selfrecover-keyscript.sh"
touch -d '+2 hours' "$R/boot/initrd.img-$KR"
SORTIE="$(env PATH="$BANC/bin:$PATH" SKG="$R/etc/selfkeyguard" CRYPTTAB="$R/etc/crypttab" FW="$R/boot/firmware" \
  AK="$R/etc/dropbear/initramfs/authorized_keys" ITC="$R/etc/initramfs-tools" ITC_USR="$R/usr/share/initramfs-tools" \
  SELFRECOVER_GARDE_JUGE=oui \
  timeout 60 sh "$GF" "$KR" "$R/boot/initrd.img-$KR" 2>&1)"; CODE=$?
cas "⭐ une pièce du disque différente de celle de l'image (datée dans le futur) : le garde-fou refuse" \
  test "$CODE" = 1
cas "… et nomme la pièce" dit "DIFFERENTES de celles du disque : selfrecover-keyscript.sh"

# Un crochet de déverrouillage étranger dans l'image, et une clé embarquée illisible.
racine_l3c l4-crochet 36363636-banc-0000-0000-000000000036
lancer "$R" ROOT_DEV="$BANC/l4-crochet.img" DROPBEAR=oui SSH_PUBKEY="$BANC/cle.pub" SHELL_AMORCAGE=ferme \
  J_ACCEPTE_SANS_SAUVEGARDE=oui FAUX_CONCURRENT=clevis
cas "⭐ un crochet clevis dans l'image : le garde-fou le signale" dit "un autre crochet de deverrouillage"
printf 'command="/bin/sh",ssh-ed25519 AAAA-illisible\n' >> "$R/etc/dropbear/initramfs/authorized_keys"
SORTIE="$(env PATH="$BANC/bin:$PATH" SELFRECOVER_RACINE="$R" FAUX_JOURNAL="$JOURNAL" FAUX_NOYAU="$KR" \
  timeout 60 "$BANC/bin/update-initramfs" -u -k "$KR" 2>&1)"; CODE=$?
cas "⭐ une régénération hors d'install.sh avec une clé embarquée illisible : le garde-fou refuse" \
  test "$CODE" = 1
cas "… et dit pourquoi" dit "ILLISIBLE"

# Un keyscript retouché hors d'install.sh, qui porte deux formats : la clé présentée
# au démarrage est indéterminée.
racine_l3c l4-format 37373737-banc-0000-0000-000000000037
lancer "$R" ROOT_DEV="$BANC/l4-format.img" DROPBEAR=non J_ACCEPTE_SANS_SAUVEGARDE=oui
cas "pose : TERMINÉ" code_est 0
# La ligne raw AVANT la ligne hex du dépôt : lu sur le dernier --format, il passait.
sed -i '1a printf x | "$BIN" --format raw' "$R/etc/selfkeyguard/selfrecover-keyscript.sh"
SORTIE="$(env PATH="$BANC/bin:$PATH" SELFRECOVER_RACINE="$R" FAUX_JOURNAL="$JOURNAL" FAUX_NOYAU="$KR" \
  timeout 60 "$BANC/bin/update-initramfs" -u -k "$KR" 2>&1)"; CODE=$?
cas "⭐ un keyscript embarqué à deux formats : le garde-fou refuse la régénération" test "$CODE" = 1
cas "… et dit pourquoi" dit "deux formats"

# Un poste où dropbear-initramfs est installé sans clé : son crochet embarque un
# authorized_keys vide. Vide sur le disque comme dans l'image, rien n'y est à relire.
racine_l3c l4-poste 39393939-banc-0000-0000-000000000039
printf '#DROPBEAR_OPTIONS=\n' > "$R/etc/dropbear/initramfs/dropbear.conf"
lancer "$R" ROOT_DEV="$BANC/l4-poste.img" J_ACCEPTE_SANS_SAUVEGARDE=oui
cas "⭐ poste avec dropbear-initramfs et sans clé : parcours poste, TERMINÉ" \
  test "$CODE:$(dit 'parcours poste' && echo poste)" = "0:poste"

# Une clé dans id_ed25519.pub et pas d'authorized_keys : le crochet de dropbear-initramfs
# l'embarque, sans command= qui la borne. Sans SSH_PUBKEY, ce n'est pas un poste.
racine_l3c l4-poste-id 3b3b3b3b-banc-0000-0000-00000000003b
printf '#DROPBEAR_OPTIONS=\n' > "$R/etc/dropbear/initramfs/dropbear.conf"
cp "$BANC/cle.pub" "$R/etc/dropbear/initramfs/id_ed25519.pub"
AVANT="$(photo "$R")"
: > "$JOURNAL"
lancer "$R" ROOT_DEV="$BANC/l4-poste-id.img" J_ACCEPTE_SANS_SAUVEGARDE=oui
cas "⭐ clé dans id_ed25519.pub, sans authorized_keys ni SSH_PUBKEY : refus (code 1), la clé nommée" \
  test "$CODE:$(dit 'id_ed25519.pub porte une clé que l.image embarquera' && echo dit)" = "1:dit"
cas "⭐ … avant tout geste : rien d'écrit, aucun slot" test "$(photo "$R"):$(wc -l < "$JOURNAL")" = "$AVANT:0"
lancer "$R" ROOT_DEV="$BANC/l4-poste-id.img" DROPBEAR=non J_ACCEPTE_SANS_SAUVEGARDE=oui
cas "⭐ … DROPBEAR=non : TERMINÉ, et il dit que l'image embarque cette clé" \
  test "$CODE:$(dit 'reste installé : l.image embarque dropbear et la clé de .*id_ed25519.pub' && echo dit)" = "0:dit"
lancer "$R" ROOT_DEV="$BANC/l4-poste-id.img" DROPBEAR=auto SSH_PUBKEY="$BANC/cle.pub" SHELL_AMORCAGE=ferme \
  J_ACCEPTE_SANS_SAUVEGARDE=oui
cas "… SSH_PUBKEY donnée : parcours serveur, la clé bornée, TERMINÉ" \
  test "$CODE:$(grep -c 'command=' "$R/etc/dropbear/initramfs/authorized_keys")" = "0:1"

# Un poste où dropbear-initramfs est installé et authorized_keys est vide : le garde-fou
# refuserait chaque image. L'installation s'arrête avant tout geste, et nomme la sortie.
racine_l3c l11d-ak-vide 3c3c3c3c-banc-0000-0000-00000000003c
printf '#DROPBEAR_OPTIONS=\n' > "$R/etc/dropbear/initramfs/dropbear.conf"
: > "$R/etc/dropbear/initramfs/authorized_keys"
AVANT="$(photo "$R")"
: > "$JOURNAL"
lancer "$R" ROOT_DEV="$BANC/l11d-ak-vide.img" J_ACCEPTE_SANS_SAUVEGARDE=oui
cas "⭐ poste à authorized_keys vide : refus (code 1), la sortie nommée" \
  test "$CODE:$(dit 'supprime ce fichier vide' && echo dit)" = "1:dit"
cas "⭐ … avant tout geste : rien d'écrit, aucune régénération" test "$(photo "$R"):$(wc -l < "$JOURNAL")" = "$AVANT:0"
lancer "$R" ROOT_DEV="$BANC/l11d-ak-vide.img" DROPBEAR=non J_ACCEPTE_SANS_SAUVEGARDE=oui
cas "⭐ … DROPBEAR=non n'y change rien : refus (code 1)" code_est 1
rm "$R/etc/dropbear/initramfs/authorized_keys"
lancer "$R" ROOT_DEV="$BANC/l11d-ak-vide.img" DROPBEAR=auto J_ACCEPTE_SANS_SAUVEGARDE=oui
cas "… le fichier vide retiré : parcours poste, TERMINÉ" \
  test "$CODE:$(dit 'parcours poste' && echo poste)" = "0:poste"

# Un Raspberry Pi à deux noyaux, le plus récent pas encore démarré : raspi-firmware
# recopie l'image la plus récente après chaque régénération.
racine_l3c l4-rpi2 3a3a3a3a-banc-0000-0000-00000000003a
rm "$R/etc/default/grub"
mkdir -p "$R/boot/firmware" "$R/lib/modules/99.9.9-neuf"
cp -p "$R/boot/initrd.img-$KR" "$R/boot/initrd.img-99.9.9-neuf"
lancer "$R" ROOT_DEV="$BANC/l4-rpi2.img" DROPBEAR=non J_ACCEPTE_SANS_SAUVEGARDE=oui FAUX_RASPI=1
cas "⭐ Raspberry Pi, noyau neuf pas encore démarré : aucune ALERTE en chemin, TERMINÉ" \
  test "$CODE:$(dit 'ALERTE SelfRecover-LUKS' && echo alerte)" = "0:"

# Un keyscript actif qui ne nomme aucun format, sans marqueur : le refus dit le geste
# qui en sort.
R="$BANC/ancienne-muette"; mkdir -p "$R"
volume "$BANC/racine-muette.img" 42424242-banc-0000-0000-000000000042
nouvelle_racine "$R" 42424242-banc-0000-0000-000000000042
sed -i 's|^racine_crypt .*|&,keyscript=/etc/selfkeyguard/selfrecover-keyscript.sh|' "$R/etc/crypttab"
mkdir -p "$R/etc/selfkeyguard"
printf '%s' "$SEL_E" > "$R/etc/selfkeyguard/selfrecover_salt"
sed 's/ --format hex$//' "$MODULE/selfrecover-keyscript.sh" > "$R/etc/selfkeyguard/selfrecover-keyscript.sh"
lancer "$R" ROOT_DEV="$BANC/racine-muette.img" DROPBEAR=non J_ACCEPTE_SANS_SAUVEGARDE=oui
cas "⭐ keyscript actif qui ne nomme aucun format : refus (code 1), le geste nommé (§15, étape 0 bis)" \
  test "$CODE:$(dit 'étape 0 bis' && echo dit)" = "1:dit"

# ======================================================================
# Chaque cas ⭐ de cette section rougit sur l'install.sh du lot 4 : 3 bis n'y jugeait
# que la racine, et le volume secondaire recevait ses slots sans copie de son en-tête.
echo
echo "▸ Les sauvegardes d'en-tête, racine et volume secondaire"
racine_l3c l5 51515151-banc-0000-0000-000000000051
volume "$BANC/l5-donnees.img" 52525252-banc-0000-0000-000000000052
cp "$BANC/l5.img" "$BANC/l5-entete.img"; cp "$R/etc/selfkeyguard/selfrecover_salt" "$BANC/l5-sel" 2>/dev/null
L5=(ROOT_DEV="$BANC/l5.img" DROPBEAR=non ENTETE_SAUVEGARDE="$BANC/l5-entete.img" SEL_SAUVEGARDE="$BANC/l5-sel")
# Le sel n'existe qu'après la première pose : une passe sans copie du sel le crée.
lancer "$R" "${L5[@]}"
cp "$R/etc/selfkeyguard/selfrecover_salt" "$BANC/l5-sel"
lancer "$R" "${L5[@]}"
cas "racine seule : le slot s'ajoute, la copie d'en-tête périmée laisse INCOMPLET" code_est 3
cp "$BANC/l5.img" "$BANC/l5-entete.img"
lancer "$R" "${L5[@]}"
cas "copie de la racine refaite : TERMINÉ" code_est 0
# Le scénario R2 de l'audit : le volume secondaire nommé ensuite, sans copie de son en-tête.
: > "$JOURNAL"
lancer "$R" "${L5[@]}" DATA_DEV="$BANC/l5-donnees.img"
cas "⭐ volume secondaire sans copie de son en-tête : arrêt avant son slot, code 1" code_est 1
cas "… il nomme la copie qui manque" dit "ENTETE_SAUVEGARDE_DONNEES non défini"
cas "⭐ … aucun slot ajouté sur le volume secondaire" test "$(journal_n 'luksAddKey l5-donnees.img')" = 0
cp "$BANC/l5-donnees.img" "$BANC/l5-entete-donnees.img"
lancer "$R" "${L5[@]}" DATA_DEV="$BANC/l5-donnees.img" ENTETE_SAUVEGARDE_DONNEES="$BANC/l5-entete-donnees.img"
cas "copie donnée : ses slots s'ajoutent, puis INCOMPLET (copie du secondaire périmée), code 3" \
  test "$CODE:$(journal_n 'luksAddKey l5-donnees.img')" = "3:2"
cas "… le verdict nomme la copie du secondaire" dit "Sauvegarde de l'en-tête de $BANC/l5-donnees.img — .*PÉRIMÉE"
cp "$BANC/l5-donnees.img" "$BANC/l5-entete-donnees.img"
lancer "$R" "${L5[@]}"
cas "copie du secondaire refaite, paramètres repris d'installe.conf : TERMINÉ" code_est 0
lancer "$R" "${L5[@]}" FAUX_LSBLK_PARENT=l5-donnees.img -- --verifier
cas "copies posées sur le volume secondaire : INCOMPLET (code 3)" code_est 3
# Le code seul ne dit rien de la racine : la copie du secondaire, sur lui-même, suffit à
# le donner. C'est la ligne de la racine qui prouve qu'elle connaît le secondaire.
cas "⭐ la copie de la racine posée sur le volume secondaire : refusée, et dite" \
  dit "Sauvegardes des secrets irréversibles — .*descend de $BANC/l5-donnees.img"
# Une phrase changée sur la racine : même nombre de slots, la copie d'avant la rendrait.
printf 'autre phrase' | sha256sum | cut -c1-64 > "$BANC/l5-autre"
sed -i "2s/.*/$(cat "$BANC/l5-autre")/" "$BANC/l5.img"
lancer "$R" "${L5[@]}" -- --verifier
cas "⭐ phrase changée sur la racine, même compte de slots : la copie est dite périmée (code 3)" code_est 3
cas "… et le slot nommé dans le verdict" dit "phrase changée depuis la copie : 0"
# Le contrôle désarmé : chaque volume qui reçoit un slot sous lui s'inscrit au journal.
racine_l3c l5-renonce 53535353-banc-0000-0000-000000000053
volume "$BANC/l5-renonce-donnees.img" 54545454-banc-0000-0000-000000000054
lancer "$R" ROOT_DEV="$BANC/l5-renonce.img" DATA_DEV="$BANC/l5-renonce-donnees.img" DROPBEAR=non J_ACCEPTE_SANS_SAUVEGARDE=oui
cas "⭐ contrôle désarmé : le volume secondaire s'inscrit au journal, comme la racine" \
  test "$(grep -c "desarme.*: $BANC/l5-renonce-donnees.img\$" "$R/etc/selfkeyguard/renoncements.log"):$(grep -c "desarme.*: $BANC/l5-renonce.img\$" "$R/etc/selfkeyguard/renoncements.log")" = "1:1"

# ======================================================================
# Chaque cas ⭐ de cette section rougit sur l'install.sh et le garde-fou de c4a10c02
# (correctif L11c) ; les autres tiennent un geste qu'aucun banc ne gardait.
echo
echo "▸ Ce que l'image doit porter : conf.d, root, modules, et l'état des entrées"
SRV=(DROPBEAR=oui SSH_PUBKEY="$BANC/cle.pub" SHELL_AMORCAGE=ferme J_ACCEPTE_SANS_SAUVEGARDE=oui)
# Un fichier de conf.d ajouté après la pose (une IP= statique) : l'image ne le porte pas.
racine_l3c l11d-confd 3d3d3d3d-banc-0000-0000-00000000003d
lancer "$R" ROOT_DEV="$BANC/l11d-confd.img" "${SRV[@]}"
cas "pose : TERMINÉ" code_est 0
mkdir -p "$R/etc/initramfs-tools/conf.d"
printf 'IP=192.0.2.77::192.0.2.1:255.255.255.0::eth0:off\n' > "$R/etc/initramfs-tools/conf.d/reseau"
lancer "$R" ROOT_DEV="$BANC/l11d-confd.img" "${SRV[@]}" -- --verifier
cas "⭐ un fichier de conf.d ajouté : --verifier ne le dit pas à jour (code 3)" code_est 3
: > "$JOURNAL"
lancer "$R" ROOT_DEV="$BANC/l11d-confd.img" "${SRV[@]}"
cas "⭐ … relancé : l'image est régénérée, porte le fichier, TERMINÉ" \
  test "$CODE:$(journal_n "update-initramfs $KR"):$(tar -tf "$R/boot/initrd.img-$KR" | grep -c 'conf/conf.d/reseau$')" = "0:1:1"
# Le même fichier changé, l'image datée dans le futur : le garde-fou le voit par son contenu.
printf 'IP=192.0.2.78::192.0.2.1:255.255.255.0::eth0:off\n' > "$R/etc/initramfs-tools/conf.d/reseau"
touch -d '+2 hours' "$R/boot/initrd.img-$KR"
: > "$JOURNAL"
lancer "$R" ROOT_DEV="$BANC/l11d-confd.img" "${SRV[@]}"
cas "⭐ … changé sous une image datée dans le futur : régénérée, l'image porte la nouvelle IP=" \
  test "$CODE:$(journal_n "update-initramfs $KR"):$(tar -xOf "$R/boot/initrd.img-$KR" ./conf/conf.d/reseau | grep -c 192.0.2.78)" = "0:1:1"
# Une image que le garde-fou ne sait pas juger : un fichier de conf.d plus récent qu'elle
# suffit à la régénérer, comme initramfs.conf.
# L'image plus récente que toute autre entrée, le fichier de conf.d plus récent qu'elle.
touch "$R/boot/initrd.img-$KR"; sleep 1
printf 'IP=192.0.2.79::192.0.2.1:255.255.255.0::eth0:off\n' > "$R/etc/initramfs-tools/conf.d/reseau"
: > "$JOURNAL"
lancer "$R" ROOT_DEV="$BANC/l11d-confd.img" "${SRV[@]}" FAUX_UNMK_ECHEC=1
cas "⭐ … changé, image non jugée : régénérée à sa date, l'image porte la nouvelle IP=" \
  test "$(journal_n "update-initramfs $KR"):$(tar -xOf "$R/boot/initrd.img-$KR" ./conf/conf.d/reseau | grep -c 192.0.2.79)" = "1:1"

# conf.d/root : mkinitramfs le réécrit dans l'image, guillemets ôtés.
racine_l3c l11d-root 3e3e3e3e-banc-0000-0000-00000000003e
mkdir -p "$R/etc/initramfs-tools/conf.d"
printf '# la racine\nROOT="/dev/mapper/racine_crypt"\n' > "$R/etc/initramfs-tools/conf.d/root"
lancer "$R" ROOT_DEV="$BANC/l11d-root.img" DROPBEAR=non J_ACCEPTE_SANS_SAUVEGARDE=oui
cas "⭐ un conf.d/root que mkinitramfs réécrit : TERMINÉ" code_est 0
cas "… l'image porte bien la ligne réécrite" \
  test "$(tar -xOf "$R/boot/initrd.img-$KR" ./conf/conf.d/root)" = "ROOT=/dev/mapper/racine_crypt"

# Un module ajouté à modules sous une image datée dans le futur : ni la date ni le passage
# ne le voient, le garde-fou si.
racine_l3c l11d-mod 3f3f3f3f-banc-0000-0000-00000000003f
lancer "$R" ROOT_DEV="$BANC/l11d-mod.img" "${SRV[@]}" NET_MODULE=r8169
cas "pose avec le module réseau : TERMINÉ" code_est 0
printf 'e1000e\n' >> "$R/etc/initramfs-tools/modules"
touch -d '+2 hours' "$R/boot/initrd.img-$KR"
lancer "$R" ROOT_DEV="$BANC/l11d-mod.img" "${SRV[@]}" NET_MODULE=r8169 -- --verifier
cas "⭐ un module ajouté, image datée dans le futur : --verifier le nomme (code 3)" \
  test "$CODE:$(dit 'modules(e1000e)' && echo dit)" = "3:dit"
: > "$JOURNAL"
lancer "$R" ROOT_DEV="$BANC/l11d-mod.img" "${SRV[@]}" NET_MODULE=r8169
cas "⭐ … relancé : l'image est régénérée et nomme le module, TERMINÉ" \
  test "$CODE:$(journal_n "update-initramfs $KR"):$(tar -xOf "$R/boot/initrd.img-$KR" ./conf/modules | grep -c '^e1000e')" = "0:1:1"

# Une régénération qui échoue sur une entrée encore jugée à sa date (le message
# d'amorçage), sous une image datée dans le futur : le lien de sauvegarde que pose
# update-initramfs change le ctime de l'image, pas l'image.
racine_l3c l11d-motd 40404040-banc-0000-0000-000000000040
lancer "$R" ROOT_DEV="$BANC/l11d-motd.img" "${SRV[@]}"
cas "pose : TERMINÉ" code_est 0
printf 'retouche\n' > "$R/etc/initramfs-tools/etc/motd"
touch -d '+2 hours' "$R/boot/initrd.img-$KR"
lancer "$R" ROOT_DEV="$BANC/l11d-motd.img" "${SRV[@]}" FAUX_UPDATE_ECHEC=1
cas "⭐ message réécrit par le passage, régénération en échec : INCOMPLET (code 3)" code_est 3

# Raspberry Pi : rootdelay ôté de cmdline.txt, et une image que le garde-fou ne sait pas
# juger. La régénération remet rootdelay : on ne la laisse pas.
racine_l3c l11d-rpi 41414141-banc-0000-0000-000000000041
rm "$R/etc/default/grub"
mkdir -p "$R/boot/firmware"; printf 'console=serial0,115200\n' > "$R/boot/firmware/cmdline.txt"
RPI=(ROOT_DEV="$BANC/l11d-rpi.img" "${SRV[@]}" FAUX_RASPI=1)
lancer "$R" "${RPI[@]}"
cas "Raspberry Pi : TERMINÉ" code_est 0
sed -i 's/ *rootdelay=[0-9]*//' "$R/boot/firmware/cmdline.txt"
: > "$JOURNAL"
lancer "$R" "${RPI[@]}" FAUX_UNMK_ECHEC=1
cas "rootdelay ôté, image non jugée : une régénération, et rootdelay revenu dans cmdline.txt" \
  test "$(journal_n "update-initramfs $KR"):$(grep -c 'rootdelay=' "$R/boot/firmware/cmdline.txt")" = "1:1"

# ======================================================================
# Chaque cas ⭐ de cette section rougit sur l'install.sh et le garde-fou de 04843076
# (correctif L11d).
echo
echo "▸ Un paquet retiré sans purge, une configuration en lien, une IP= retirée du disque"
# dropbear-initramfs retiré sans purge : son crochet est parti, l'image n'embarque rien.
racine_l3c l11e-residu 42424242-banc-0000-0000-000000000142
: > "$R/etc/dropbear/initramfs/authorized_keys"
lancer "$R" ROOT_DEV="$BANC/l11e-residu.img" J_ACCEPTE_SANS_SAUVEGARDE=oui FAUX_DPKG_RESIDU=1
cas "⭐ paquet retiré sans purge, authorized_keys vide resté : parcours poste, TERMINÉ" \
  test "$CODE:$(dit 'parcours poste' && echo poste)" = "0:poste"
rm "$R/etc/dropbear/initramfs/authorized_keys"; cp "$BANC/cle.pub" "$R/etc/dropbear/initramfs/id_ed25519.pub"
lancer "$R" ROOT_DEV="$BANC/l11e-residu.img" DROPBEAR=auto J_ACCEPTE_SANS_SAUVEGARDE=oui FAUX_DPKG_RESIDU=1
cas "⭐ … une clé restée dans id_ed25519.pub : TERMINÉ, l'image sans dropbear" \
  test "$CODE:$(tar -tf "$R/boot/initrd.img-$KR" | grep -c 'sbin/dropbear$')" = "0:0"
lancer "$R" ROOT_DEV="$BANC/l11e-residu.img" DROPBEAR=non J_ACCEPTE_SANS_SAUVEGARDE=oui FAUX_DPKG_RESIDU=1
cas "⭐ … sous DROPBEAR=non : TERMINÉ, sans dire que l'image embarque dropbear" \
  test "$CODE:$(dit 'reste installé' && echo dit)" = "0:"
# Une clé en id_*.pub, SSH_PUBKEY donnée : authorized_keys créé remplace les id_*.pub.
racine_l3c l11e-id 43434343-banc-0000-0000-000000000143
cp "$BANC/autre.pub" "$R/etc/dropbear/initramfs/id_ed25519.pub"
lancer "$R" ROOT_DEV="$BANC/l11e-id.img" "${SRV[@]}"
cas "⭐ clé en id_ed25519.pub, une autre SSH_PUBKEY : TERMINÉ, et il dit que l'image ne l'embarque plus" \
  test "$CODE:$(dit "plus celles des id_\*.pub.*id_ed25519.pub" && echo dit)" = "0:dit"
# Un dossier conf.d en lien : chaque fichier arrive en lien dans l'image.
racine_l3c l11e-lien 44444444-banc-0000-0000-000000000144
mkdir -p "$R/etc/initramfs-tools/conf.d.reel"; ln -s conf.d.reel "$R/etc/initramfs-tools/conf.d"
printf 'IP=192.0.2.80::192.0.2.1:255.255.255.0::eth0:off\n' > "$R/etc/initramfs-tools/conf.d.reel/reseau"
: > "$JOURNAL"
lancer "$R" ROOT_DEV="$BANC/l11e-lien.img" "${SRV[@]}"
cas "⭐ un dossier conf.d en lien : TERMINÉ, l'image porte le fichier en lien" \
  test "$CODE:$(tar -tvf "$R/boot/initrd.img-$KR" | grep -c 'conf/conf.d/reseau -> ')" = "0:1"
lancer "$R" ROOT_DEV="$BANC/l11e-lien.img" "${SRV[@]}"
cas "⭐ … relancé : rien n'était à faire" test "$CODE:$(dit "rien n'était à faire" && echo dit)" = "0:dit"
# Une IP= retirée du disque, restée dans l'image.
racine_l3c l11e-ip 45454545-banc-0000-0000-000000000145
# initramfs.conf a sa propre ligne : retirer celle de conf.d ne laisse pas la machine sans IP=.
printf 'IP=dhcp\n' >> "$R/etc/initramfs-tools/initramfs.conf"
mkdir -p "$R/etc/initramfs-tools/conf.d"
printf 'IP=192.0.2.81::192.0.2.1:255.255.255.0::eth0:off\n' > "$R/etc/initramfs-tools/conf.d/reseau"
lancer "$R" ROOT_DEV="$BANC/l11e-ip.img" "${SRV[@]}"
cas "pose avec une IP= dans conf.d : TERMINÉ" code_est 0
rm "$R/etc/initramfs-tools/conf.d/reseau"
lancer "$R" ROOT_DEV="$BANC/l11e-ip.img" "${SRV[@]}" -- --verifier
cas "⭐ l'IP= retirée du disque, restée dans l'image : --verifier la nomme (code 3)" \
  test "$CODE:$(dit 'IP=(image:192.0.2.81' && echo dit)" = "3:dit"
: > "$JOURNAL"
lancer "$R" ROOT_DEV="$BANC/l11e-ip.img" "${SRV[@]}"
cas "⭐ … relancé : régénérée, l'image ne la porte plus, TERMINÉ" \
  test "$CODE:$(journal_n "update-initramfs $KR"):$(tar -tf "$R/boot/initrd.img-$KR" | grep -c 'conf/conf.d/reseau$')" = "0:1:0"
# Le conf.d du paquet (/usr/share/initramfs-tools/conf.d) : mkinitramfs le copie, et le
# juge le lit sous la racine posée, jamais sur la machine qui joue le banc.
racine_l3c l11f-paquet 46464646-banc-0000-0000-000000000146
mkdir -p "$R/usr/share/initramfs-tools/conf.d"
printf 'IP=192.0.2.82::192.0.2.1:255.255.255.0::eth0:off\n' > "$R/usr/share/initramfs-tools/conf.d/reseau-paquet"
lancer "$R" ROOT_DEV="$BANC/l11f-paquet.img" "${SRV[@]}"
cas "⭐ une IP= dans le conf.d du paquet : TERMINÉ, l'image la porte" \
  test "$CODE:$(tar -xOf "$R/boot/initrd.img-$KR" ./conf/conf.d/reseau-paquet 2>/dev/null | grep -c 192.0.2.82)" = "0:1"
# Un nom accentué dans conf.d : mkinitramfs le copie sous une locale UTF-8, et le juge aussi.
racine_l3c l11f-accent 47474747-banc-0000-0000-000000000147
mkdir -p "$R/etc/initramfs-tools/conf.d"
printf 'IP=192.0.2.83::192.0.2.1:255.255.255.0::eth0:off\n' > "$R/etc/initramfs-tools/conf.d/réseau"
LC_ALL=C.UTF-8 lancer "$R" ROOT_DEV="$BANC/l11f-accent.img" "${SRV[@]}"
cas "⭐ un nom de conf.d accentué qui porte l'IP= : TERMINÉ, l'IP= gardée, aucune ajoutée à initramfs.conf" \
  test "$CODE:$(grep -c '^IP=' "$R/etc/initramfs-tools/initramfs.conf")" = "0:0"

echo
if [ "$echec" -eq 0 ]; then
  printf '✅ %d/%d — relancé, install.sh ne refait rien, dit ce qui reste et ne s'"'"'arrête qu'"'"'avant le premier geste.\n' "$total" "$total"
  exit 0
fi
printf '❌ des cas ont rendu le mauvais verdict (%d cas joués).\n' "$total"
exit 1
