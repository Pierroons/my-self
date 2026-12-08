#!/usr/bin/env bash
# install.sh sur une vraie racine : le vrai cryptsetup, le vrai update-initramfs, deux passages.
#
# 🔑 **Ce que le banc sans root ne peut pas montrer.** `test_installe_idempotent.sh` joue
# install.sh sur une racine factice, avec des doublures de cryptsetup, update-initramfs et
# lsinitramfs : elles répondent ce que le banc leur fait répondre. Ici, un volume LUKS2
# reçoit un vrai slot, l'image d'amorçage du noyau en marche est régénérée par le vrai
# update-initramfs avec le hook du module, et le garde-fou post-update la juge pour de bon.
# Les deux passages sont ceux du banc sans root : le premier dit TERMINÉ, le second ne
# change rien.
#
# ⚠️ **Il écrit dans /etc et dans /boot de la machine qui le lance.** Il ne tourne qu'en
# root, sur une machine JETABLE — un runner de CI —, et seulement si on le dit
# (SELFRECOVER_BANC_JETABLE=oui). Le volume est un fichier attaché en boucle : aucun disque
# de la machine n'est formaté. Il refuse une machine qui porte déjà /etc/selfkeyguard.
#
# Usage  : sudo SELFRECOVER_BANC_JETABLE=oui bash tests/banc_root_install.sh
# Prérequis : cryptsetup-bin, cryptsetup-initramfs, initramfs-tools, python3-argon2,
#             libargon2-1, un compilateur C ; une image /boot/initrd.img-$(uname -r).
# Sortie : 0 les deux passages tiennent ; 1 un cas a échoué (la sortie d'install.sh
#          est affichée) ; 2 refus de tourner (pas root, pas déclaré jetable, prérequis
#          absent, machine déjà équipée).
# shellcheck disable=SC2317  # fin, dit et code_est s'appellent par trap ou par cas
set -uo pipefail

MODULE="$(cd "$(dirname "$0")/.." && pwd)"
refus() { echo "⛔ $*" >&2; exit 2; }

[ "$(id -u)" = 0 ] || refus "en root seulement : il régénère l'image d'amorçage de la machine."
[ "${SELFRECOVER_BANC_JETABLE:-}" = oui ] \
  || refus "il écrit dans /etc et /boot : SELFRECOVER_BANC_JETABLE=oui, sur une machine jetable seulement."
[ ! -e /etc/selfkeyguard ] || refus "/etc/selfkeyguard existe : cette machine porte peut-être SelfRecover-LUKS."
for o in cryptsetup update-initramfs lsinitramfs losetup cc python3 flock; do
  command -v "$o" >/dev/null || refus "$o absent."
done
dpkg -s cryptsetup-initramfs >/dev/null 2>&1 || refus "cryptsetup-initramfs absent."
python3 -I -c 'from argon2.low_level import hash_secret_raw' 2>/dev/null || refus "python3-argon2 absent."
KR="$(uname -r)"
IMAGE="/boot/initrd.img-$KR"
[ -f "$IMAGE" ] || refus "pas d'image $IMAGE à régénérer."

B="$(mktemp -d /var/tmp/banc-root.XXXXXX)" || refus "mktemp"
LOOP=""
fin() { if [ -n "$LOOP" ]; then losetup -d "$LOOP" 2>/dev/null || true; fi; }
trap fin EXIT

# Le volume : 64 Mio, LUKS2. La phrase native et la phrase Recover sont « o », comme dans
# le banc sans root : `yes o` répond à chaque question d'install.sh et de setup-add.
# PBKDF2 au minimum pour le slot natif : seul le slot Recover, posé par setup-add, est
# celui qu'on éprouve, avec le PBKDF que cryptsetup choisit.
truncate -s 64M "$B/racine.img"
printf 'o' | cryptsetup luksFormat --batch-mode --type luks2 --pbkdf pbkdf2 \
  --pbkdf-force-iterations 1000 --key-file=- "$B/racine.img" \
  || refus "le volume du banc ne se formate pas."
LOOP="$(losetup --find --show "$B/racine.img")" || refus "losetup"
UUID="$(cryptsetup luksUUID "$LOOP")" || refus "luksUUID"
# `initramfs` : sans elle, cryptsetup-initramfs n'embarque que les volumes dont dépend la
# racine, et le garde-fou dirait, à raison, que l'image n'a aucune ligne SelfRecover.
printf 'banc_crypt UUID=%s none luks,initramfs\n' "$UUID" >> /etc/crypttab

echec=0; total=0
cas() {  # cas <libellé> <condition shell...>
  local libelle="$1"; shift
  total=$((total + 1))
  if "$@"; then printf '  ✅ %s\n' "$libelle"
  else printf '  ❌ %s\n' "$libelle"; echec=$((echec + 1)); fi
}
SORTIE=""; CODE=0
lancer() {  # lancer [arguments d'install.sh]
  SORTIE="$(env ROOT_DEV="$LOOP" ROOT_NAME=banc_crypt DROPBEAR=non J_ACCEPTE_SANS_SAUVEGARDE=oui \
              timeout 1200 bash "$MODULE/install.sh" "$@" < <(yes o 2>/dev/null) 2>&1)"
  CODE=$?
}
dit() { grep -qF -- "$1" <<<"$SORTIE"; }
code_est() { [ "$CODE" = "$1" ]; }
slots() { cryptsetup luksDump "$LOOP" | grep -cE '^[[:space:]]+[0-9]+: luks2'; }
# La photo PAR CONTENU de ce qu'install.sh écrit : les dates n'y sont pas.
photo() {
  { find /etc/selfkeyguard /etc/initramfs-tools /etc/initramfs /root/selfrecover-filets \
         -type f -exec sha256sum {} + 2>/dev/null
    sha256sum /etc/crypttab "$IMAGE"; } | sort
}
montrer() { printf '%s\n' "$SORTIE" | sed 's/^/    | /'; }

echo "▸ banc root : volume $LOOP ($UUID), noyau $KR"

echo "▸ --verifier sur la machine neuve"
AVANT="$(photo)"
lancer --verifier
cas "il reste à faire : code 3" code_est 3
cas "… rien n'est écrit" test "$(photo)" = "$AVANT"
[ "$echec" = 0 ] || montrer

echo "▸ premier passage"
lancer
cas "TERMINÉ, code 0" code_est 0
cas "… le volume porte deux slots : le natif et le Recover" test "$(slots)" = 2
cas "… le marqueur inscrit le slot en hex" grep -qx "$UUID hex" /etc/selfkeyguard/format-slot
cas "… la ligne banc_crypt porte le keyscript et sa borne" \
  grep -qE '^banc_crypt .*keyscript=/etc/selfkeyguard/selfrecover-keyscript\.sh.*keyfile-size=64' /etc/crypttab
CONTENU="$(lsinitramfs "$IMAGE" 2>/dev/null)"
for p in selfrecover-keyscript.sh selfrecover_derive_c selfrecover_salt libargon2.so.1; do
  cas "… l'image régénérée embarque $p" grep -qF -- "$p" <<<"$CONTENU"
done
cas "… le garde-fou, consulté comme juge, accepte l'image" \
  env SELFRECOVER_GARDE_JUGE=oui /etc/initramfs/post-update.d/zz-verifie-selfrecover "$KR" "$IMAGE"
# shellcheck disable=SC2016  # $1 se lit dans le bash -c, qui le reçoit en argument
cas "… la phrase Recover ouvre le volume, et une fausse est refusée (verifie-slots.sh --eprouve)" \
  bash -c 'printf "o\n" | bash "$1/verifie-slots.sh" --eprouve' _ "$MODULE"
[ "$echec" = 0 ] || montrer

echo "▸ second passage"
APRES1="$(photo)"
lancer
cas "TERMINÉ sans rien faire, code 0" code_est 0
cas "… il le dit" dit "rien n'était à faire"
cas "… aucun slot de plus" test "$(slots)" = 2
cas "… rien n'a changé, image d'amorçage comprise" test "$(photo)" = "$APRES1"
lancer --verifier
cas "--verifier : rien ne reste, code 0" code_est 0
[ "$echec" = 0 ] || montrer

echo
if [ "$echec" = 0 ]; then
  echo "✅ $total/$total — sur une vraie racine, install.sh finit au premier passage et ne change rien au second."
  exit 0
fi
echo "❌ $echec cas sur $total — banc root SelfRecover-LUKS."
exit 1
