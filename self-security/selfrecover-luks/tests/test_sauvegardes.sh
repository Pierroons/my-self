#!/usr/bin/env bash
# `verifie-sauvegardes.sh` refuse-t-il vraiment ce qu'il prétend refuser ?
#
# 🔑 **L'invariant que ce banc fixe.** Les deux secrets irréversibles de
# SelfRecover-LUKS — l'en-tête LUKS et le sel de déploiement — doivent avoir une
# copie *utilisable*. « Un fichier existe » ne suffit pas : une copie posée sur le
# volume chiffré qu'elle sert à ouvrir est inatteignable au moment où elle sert, et
# une copie périmée d'un slot ressuscite une clé révoquée.
#
# Le 15/09/2026, une machine devenue production publique avait sa SEULE copie
# d'en-tête à l'intérieur du volume qu'elle ouvre. `INSTALL.md` §4 le proscrivait
# déjà, mot pour mot. Un avertissement qui ne déclenche rien ne vaut pas mieux qu'un
# avertissement absent : ce banc existe pour que le contrôle qui le remplace rougisse.
#
# Ne demande PAS root : conteneur LUKS2 de 32 Mo sur fichier, aucune activation
# device-mapper, aucun volume réel touché. Même forme que test_lecture_keyfile.sh.
#
# Usage  : bash tests/test_sauvegardes.sh
# Sortie : 0 si chaque cas rend le verdict attendu, 1 sinon.

set -uo pipefail
# cryptsetup vit dans /sbin, absent du PATH d'un shell non interactif.
export PATH="/usr/sbin:/sbin:$PATH"

HERE="$(cd "$(dirname "$0")" && pwd)"
MODULE="$(cd "$HERE/.." && pwd)"
VERIF="${VERIF:-$MODULE/verifie-sauvegardes.sh}"

[ -x "$VERIF" ] || { echo "❌ script introuvable ou non exécutable : $VERIF"; exit 1; }
command -v cryptsetup >/dev/null || { echo "❌ cryptsetup absent"; exit 1; }

echec=0; total=0
verdict() {  # verdict <libellé> <ACCEPTE|REFUSE> <motif attendu|--> -- <env...>
  local libelle="$1" attendu="$2" motif="$3"; shift 3
  local sortie obtenu
  total=$((total + 1))
  [ "${1:-}" = -- ] && shift
  sortie="$(env CRYPTTAB="$BANC/crypttab" "$@" "$VERIF" "$DISQUE" "$SKG" 2>&1)"
  if [ $? -eq 0 ]; then obtenu=ACCEPTE; else obtenu=REFUSE; fi
  if [ "$obtenu" != "$attendu" ]; then
    printf '  ❌ %-50s %s (attendu %s)\n' "$libelle" "$obtenu" "$attendu"
    printf '%s\n' "$sortie" | sed 's/^/        /' | head -4
    echec=1; return
  fi
  if [ "$motif" != "--" ] && ! printf '%s' "$sortie" | grep -qi -- "$motif"; then
    printf '  ❌ %-50s %s mais sans dire « %s »\n' "$libelle" "$obtenu" "$motif"
    printf '%s\n' "$sortie" | sed 's/^/        /' | head -4
    echec=1; return
  fi
  printf '  ✅ %-50s %s\n' "$libelle" "$obtenu"
}

# ⚠️ Le banc ne peut pas vivre sur un tmpfs : le contrôle refuse — à juste titre —
# toute copie en mémoire volatile, et TOUS les cas rendraient alors « REFUSE » pour
# la mauvaise raison. C'est exactement le motif qu'on cherche à éviter partout
# ailleurs : un banc qui rougit sans mesurer ce qu'il annonce.
BASE="${TMPDIR:-/tmp}"
if [ "$(findmnt -no FSTYPE --target "$BASE" 2>/dev/null)" = tmpfs ]; then BASE="$MODULE"; fi
BANC="$(mktemp -d -p "$BASE" banc-sauvegardes.XXXXXX)" || { echo "❌ mktemp"; exit 1; }
trap 'rm -rf "$BANC"' EXIT

echo
echo "▸ contrôle : $VERIF"
echo "▸ banc     : $BANC  (support : $(findmnt -no FSTYPE --target "$BANC" 2>/dev/null))"
echo

PHRASE='phrase-de-banc-jamais-reelle'
DISQUE="$BANC/disque.img"
SKG="$BANC/skg"; mkdir -p "$SKG"
# La crypttab du banc, vide : celle du poste nommerait ses propres volumes.
: > "$BANC/crypttab"

truncate -s 32M "$DISQUE"
printf '%s' "$PHRASE" | cryptsetup luksFormat --type luks2 \
  --pbkdf pbkdf2 --pbkdf-force-iterations 1000 "$DISQUE" - >/dev/null 2>&1 \
  || { echo "❌ luksFormat"; exit 1; }
printf 'sel-de-banc-32-caracteres-exacts\n' > "$SKG/selfrecover_salt"

cryptsetup luksHeaderBackup "$DISQUE" --header-backup-file "$BANC/entete.img" >/dev/null 2>&1
cp "$SKG/selfrecover_salt" "$BANC/sel.copie"

E="ENTETE_SAUVEGARDE=$BANC/entete.img"
S="SEL_SAUVEGARDE=$BANC/sel.copie"

echo "▸ Le cas sain — le contrôle ne doit pas crier sans raison"
verdict "en-tête et sel valides, hors du volume" ACCEPTE "copie utilisable" -- "$E" "$S"

echo
echo "▸ Les défauts replantés — chacun DOIT être refusé"

verdict "ENTETE_SAUVEGARDE non défini" REFUSE "non défini" -- "ENTETE_SAUVEGARDE=" "$S"
verdict "sauvegarde d'en-tête inexistante" REFUSE "introuvable" -- "ENTETE_SAUVEGARDE=$BANC/rien.img" "$S"

printf 'ceci n est pas un en-tete LUKS' > "$BANC/faux.img"
verdict "fichier qui n'est pas un en-tête LUKS" REFUSE "ne se lit pas" -- "ENTETE_SAUVEGARDE=$BANC/faux.img" "$S"

# Un en-tête parfaitement valide… mais d'un AUTRE volume.
truncate -s 32M "$BANC/autre.img"
printf '%s' "$PHRASE" | cryptsetup luksFormat --type luks2 \
  --pbkdf pbkdf2 --pbkdf-force-iterations 1000 "$BANC/autre.img" - >/dev/null 2>&1
cryptsetup luksHeaderBackup "$BANC/autre.img" --header-backup-file "$BANC/entete-autre.img" >/dev/null 2>&1
verdict "en-tête valide mais d'un AUTRE volume" REFUSE "n'est pas celle de" -- "ENTETE_SAUVEGARDE=$BANC/entete-autre.img" "$S"

# LE CAS QUI COMPTE LE PLUS : la sauvegarde d'hier, après un ajout de slot.
printf '%s' "$PHRASE" > "$BANC/cle.actuelle"
printf '%s' 'seconde-phrase-de-banc' > "$BANC/cle.nouvelle"
cryptsetup luksAddKey "$DISQUE" "$BANC/cle.nouvelle" --key-file "$BANC/cle.actuelle" >/dev/null 2>&1 \
  || echo "  ⚠️  luksAddKey a échoué — le cas « périmée » n'est PAS éprouvé"
verdict "sauvegarde PÉRIMÉE (un slot ajouté depuis)" REFUSE "PÉRIMÉE" -- "$E" "$S"

# On la refait : le contrôle doit repasser au vert. Sans ce cas, « refuse toujours »
# passerait pour « refuse à bon escient ».
cryptsetup luksHeaderBackup "$DISQUE" --header-backup-file "$BANC/entete-neuve.img" >/dev/null 2>&1
verdict "sauvegarde refaite : le contrôle repasse au vert" ACCEPTE "copie utilisable" -- "ENTETE_SAUVEGARDE=$BANC/entete-neuve.img" "$S"
E="ENTETE_SAUVEGARDE=$BANC/entete-neuve.img"

echo
verdict "SEL_SAUVEGARDE non défini" REFUSE "non défini" -- "$E" "SEL_SAUVEGARDE="
verdict "copie du sel inexistante" REFUSE "introuvable" -- "$E" "SEL_SAUVEGARDE=$BANC/rien.txt"
printf 'un sel qui vient d ailleurs\n' > "$BANC/sel.etranger"
verdict "copie du sel d'un autre déploiement" REFUSE "ne correspond pas" -- "$E" "SEL_SAUVEGARDE=$BANC/sel.etranger"

# Le support volatil — une « sauvegarde » qui disparaît au redémarrage.
if [ -d /dev/shm ] && [ -w /dev/shm ]; then
  cp "$SKG/selfrecover_salt" /dev/shm/sel-banc-$$ 2>/dev/null
  verdict "copie du sel en mémoire volatile (/dev/shm)" REFUSE "mémoire" -- "$E" "SEL_SAUVEGARDE=/dev/shm/sel-banc-$$"
  rm -f /dev/shm/sel-banc-$$
else
  echo "  ⏭️  support volatil : NON ÉPROUVÉ ici (/dev/shm indisponible)"
fi

# ---------------------------------------------------------------------------
# Chaque cas ⭐ de la suite rougit sur le contrôle du lot 4 : il comptait les slots
# (LUKS2 seul), et un outil muet y valait « support utilisable ».
K=(--pbkdf pbkdf2 --pbkdf-force-iterations 1000)
refaire() { cryptsetup luksHeaderBackup "$DISQUE" --header-backup-file "$1" >/dev/null 2>&1 \
  || echo "  ⚠️  luksHeaderBackup a échoué : les cas qui suivent ne mesurent rien"; }
echo
echo "▸ Une copie périmée sans que le compte des slots change (mesuré au banc de l'Epoch, 03/12)"
refaire "$BANC/b1.img"
printf '%s' 'troisieme-phrase-de-banc' > "$BANC/cle.troisieme"
cryptsetup luksChangeKey "${K[@]}" --key-slot 0 --key-file "$BANC/cle.actuelle" "$DISQUE" "$BANC/cle.troisieme" >/dev/null 2>&1 \
  || echo "  ⚠️  luksChangeKey a échoué — le cas suivant n'est PAS éprouvé"
verdict "⭐ phrase du slot 0 changée depuis la copie" REFUSE "phrase changée depuis la copie : 0" -- "ENTETE_SAUVEGARDE=$BANC/b1.img" "$S"
refaire "$BANC/b2.img"
printf '%s' 'phrase-de-passage' > "$BANC/cle.passage"
cryptsetup luksAddKey "${K[@]}" "$DISQUE" "$BANC/cle.passage" --key-file "$BANC/cle.troisieme" >/dev/null 2>&1 \
  && cryptsetup luksRemoveKey "$DISQUE" "$BANC/cle.passage" >/dev/null 2>&1 \
  || echo "  ⚠️  ajout puis retrait : échec — le cas suivant n'est PAS éprouvé"
verdict "un slot ajouté puis retiré : la copie reste bonne" ACCEPTE "copie utilisable" -- "ENTETE_SAUVEGARDE=$BANC/b2.img" "$S"
printf '%s' 'phrase-remplacante' > "$BANC/cle.remplacante"
cryptsetup luksKillSlot --batch-mode --key-file "$BANC/cle.troisieme" "$DISQUE" 1 >/dev/null 2>&1 \
  && cryptsetup luksAddKey "${K[@]}" --key-slot 1 "$DISQUE" "$BANC/cle.remplacante" --key-file "$BANC/cle.troisieme" >/dev/null 2>&1 \
  || echo "  ⚠️  retrait puis remplacement : échec — le cas suivant n'est PAS éprouvé"
verdict "⭐ slot 1 retiré puis remplacé au même numéro" REFUSE "phrase changée depuis la copie : 1" -- "ENTETE_SAUVEGARDE=$BANC/b2.img" "$S"
refaire "$BANC/b3.img"
cryptsetup config --label banc-neuf "$DISQUE" >/dev/null 2>&1 || echo "  ⚠️  label : échec — le cas suivant n'est PAS éprouvé"
verdict "un label changé : la copie reste bonne" ACCEPTE "copie utilisable" -- "ENTETE_SAUVEGARDE=$BANC/b3.img" "$S"
refaire "$BANC/b4.img"
E="ENTETE_SAUVEGARDE=$BANC/b4.img"
verdict "le volume secondaire : l'en-tête seul (SANS_SEL=oui)" ACCEPTE "l'en-tête de .* a une copie utilisable" -- "$E" "SEL_SAUVEGARDE=" SANS_SEL=oui

echo
echo "▸ Un volume LUKS1 : le contrôle qui comptait « N: luks2 » y voyait 0 = 0"
RACINE2="$DISQUE"; DISQUE="$BANC/disque1.img"
truncate -s 32M "$DISQUE"
printf '%s' "$PHRASE" | cryptsetup luksFormat --type luks1 "${K[@]}" "$DISQUE" - >/dev/null 2>&1 \
  || echo "  ⚠️  luksFormat luks1 a échoué — les deux cas suivants ne sont PAS éprouvés"
refaire "$BANC/l1.img"
verdict "LUKS1, copie à jour" ACCEPTE "copie utilisable" -- "ENTETE_SAUVEGARDE=$BANC/l1.img" "$S"
cryptsetup luksAddKey "${K[@]}" "$DISQUE" "$BANC/cle.nouvelle" --key-file "$BANC/cle.actuelle" >/dev/null 2>&1 \
  || echo "  ⚠️  luksAddKey luks1 a échoué — le cas suivant n'est PAS éprouvé"
verdict "⭐ LUKS1, un slot ajouté depuis la copie" REFUSE "ajouté(s) depuis la copie" -- "ENTETE_SAUVEGARDE=$BANC/l1.img" "$S"
DISQUE="$RACINE2"

# Le support, par des doublures de findmnt et lsblk : leur forme est celle mesurée sur
# un poste Debian 13 le 03/12 (`lsblk -nsr -o NAME,TYPE` : « nom type » par ascendant,
# jusqu'au disque ; un nom à crochet → « n'est pas un périphérique bloc », code 32).
# FAUX_FINDMNT="SOURCE|FSTYPE|TARGET", ou « echec ». La table de lsblk : « chemin|NAME TYPE
# [KNAME]|… », de l'appareil à son disque ; KNAME (dm-N pour un nœud device-mapper) vaut
# NAME quand il n'est pas écrit. `-d` : l'appareil seul.
mkdir -p "$BANC/outils"
cat > "$BANC/outils/findmnt" <<'DOUBLURE'
#!/bin/sh
[ "${FAUX_FINDMNT:-}" = echec ] && exit 1
champs=""; cible_demandee=""
while [ $# -gt 0 ]; do
  case "$1" in -no|-o|-n) [ "$1" = -n ] || { champs="$2"; shift; } ;; --target) cible_demandee="$2"; shift ;; esac; shift
done
# FAUX_FINDMNT_FICHIER="<fichier>|SOURCE|FSTYPE|TARGET[;…]" : la réponse pour ces
# fichiers-là (ceux qui portent une boucle) ; FAUX_FINDMNT pour tout le reste.
reponse="$FAUX_FINDMNT"
IFS=';'
for e in ${FAUX_FINDMNT_FICHIER:-}; do
  if [ "$cible_demandee" = "${e%%|*}" ]; then reponse="${e#*|}"; fi
done
unset IFS
src="$(printf '%s' "$reponse" | cut -d'|' -f1)"; fs="$(printf '%s' "$reponse" | cut -d'|' -f2)"
cible="$(printf '%s' "$reponse" | cut -d'|' -f3)"; out=""
for c in $(printf '%s' "$champs" | tr ',' ' '); do
  case "$c" in SOURCE) v="$src" ;; FSTYPE) v="$fs" ;; TARGET) v="$cible" ;; *) v="" ;; esac
  out="${out:+$out }$v"
done
printf '%s\n' "$out"
DOUBLURE
cat > "$BANC/outils/lsblk" <<'DOUBLURE'
#!/bin/sh
dev=""; cols=NAME; seul=non; attend=non
for a in "$@"; do
  if [ "$attend" = oui ]; then cols="$a"; attend=non; continue; fi
  case "$a" in
    -*) case "$a" in *d*) seul=oui ;; esac; case "$a" in *o) attend=oui ;; esac ;;
    *) dev="$a" ;;
  esac
done
ligne="$(grep -F -- "$dev|" "$FAUX_LSBLK_TABLE" | head -1)"
[ -n "$ligne" ] || { echo "lsblk: $dev : n'est pas un périphérique bloc" >&2; exit 32; }
printf '%s\n' "$ligne" | cut -d'|' -f2- | tr '|' '\n' | if [ "$seul" = oui ]; then head -1; else cat; fi \
  | awk -v c="$cols" '{ n = split(c, k, ","); o = ""
      for (i = 1; i <= n; i++) {
        v = (k[i] == "NAME") ? $1 : (k[i] == "TYPE") ? $2 : (k[i] == "KNAME") ? (NF >= 3 ? $3 : $1) : ""
        o = o (i > 1 ? " " : "") v
      }
      print o }'
DOUBLURE
# FAUX_BOUCLE="<boucle>|<fichier>[;…]" : `losetup -nO BACK-FILE /dev/<boucle>` rend ce
# fichier ; une boucle qu'il ne nomme pas, losetup échoue.
cat > "$BANC/outils/losetup" <<'DOUBLURE'
#!/bin/sh
for a in "$@"; do dev="$a"; done
IFS=';'
for e in ${FAUX_BOUCLE:-}; do
  if [ "$dev" = "/dev/${e%%|*}" ]; then printf '%s\n' "${e#*|}"; exit 0; fi
done
exit 1
DOUBLURE
# Le nom de la machine, pour qu'une source qui la désigne soit reconnue.
printf '#!/bin/sh\necho banc-machine.lan\n' > "$BANC/outils/hostname"
chmod 0755 "$BANC/outils/findmnt" "$BANC/outils/lsblk" "$BANC/outils/losetup" "$BANC/outils/hostname"
cat > "$BANC/lsblk.table" <<TABLE
$DISQUE|disque.img part|nvme0n1 disk
/dev/sdb1|sdb1 part|sdb disk
/dev/sdc1|sdc1 part|sdc disk
/dev/nvme0n1p4|nvme0n1p4 part|nvme0n1 disk
/dev/mapper/racine|racine crypt|disque.img part|nvme0n1 disk
/dev/mapper/donnees|donnees crypt|donnees.img part|sda disk
/dev/mapper/vg-data_crypt|vg-data_crypt crypt dm-8|vg-data lvm dm-7|sdd1 part|sdd disk
/dev/loop0|loop0 loop
/dev/mapper/tiers|tiers crypt dm-9|sde1 part|sde disk
/dev/mapper/sauvegarde|sauvegarde crypt dm-10|sdf1 part|sdf disk
/dev/sr0|sr0 rom
/dev/loop1|loop1 loop
/dev/loop2|loop2 loop
/dev/md9|md9 raid1|loop1 loop|loop2 loop
TABLE
# Les dossiers où systemd cherche la clé d'une ligne `none` : ceux du banc, vides.
mkdir -p "$BANC/cles.d"
O=(SELFRECOVER_OUTILS="$BANC/outils" FAUX_LSBLK_TABLE="$BANC/lsblk.table" CLES_SYSTEMD="$BANC/cles.d")
echo
echo "▸ Le support de la copie (doublures de findmnt et lsblk)"
verdict "une clé USB, autre disque : utilisable" ACCEPTE "copie utilisable" -- "$E" "$S" "${O[@]}" "FAUX_FINDMNT=/dev/sdb1|ext4|/media/cle"
verdict "le support descend du volume racine" REFUSE "descend de" -- "$E" "$S" "${O[@]}" "FAUX_FINDMNT=/dev/mapper/racine|ext4|/"
verdict "⭐ findmnt ne répond pas : injugeable, refusé" REFUSE "injugeable" -- "$E" "$S" "${O[@]}" "FAUX_FINDMNT=echec"
verdict "⭐ lsblk ne connaît pas le support : refusé" REFUSE "injugeable" -- "$E" "$S" "${O[@]}" "FAUX_FINDMNT=/dev/sdz9|ext4|/mnt"
verdict "⭐ sous-volume btrfs du volume racine" REFUSE "descend de" -- "$E" "$S" "${O[@]}" "FAUX_FINDMNT=/dev/mapper/racine[/@home]|btrfs|/home"
verdict "⭐ la partition d'amorçage (/boot/efi)" REFUSE "amorçage" -- "$E" "$S" "${O[@]}" "FAUX_FINDMNT=/dev/sdc1|vfat|/boot/efi"
verdict "⭐ une autre partition du disque du volume" REFUSE "disque physique" -- "$E" "$S" "${O[@]}" "FAUX_FINDMNT=/dev/nvme0n1p4|ext4|/srv"
verdict "⭐ le support descend du volume de données" REFUSE "descend de" -- "$E" "$S" "${O[@]}" \
  "VOLUMES_LOCAUX=$BANC/donnees.img" "FAUX_FINDMNT=/dev/mapper/donnees|ext4|/srv"
# Un volume de données en LUKS sur LVM, nommé par son chemin : readlink -f le rend dm-7,
# lsblk l'affiche « vg-data ». Les deux se comparent par le nom noyau.
mkdir -p "$BANC/vg"; ln -sf ../dm-7 "$BANC/vg/data"
verdict "⭐ le support descend d'un volume de données en LUKS sur LVM (nœud dm)" REFUSE "descend de" -- "$E" "$S" "${O[@]}" \
  "VOLUMES_LOCAUX=$BANC/vg/data" "FAUX_FINDMNT=/dev/mapper/vg-data_crypt|ext4|/data"
verdict "⭐ une image montée en boucle que losetup ne nomme pas : refusée" REFUSE "injugeable" -- "$E" "$S" "${O[@]}" \
  "FAUX_FINDMNT=/dev/loop0|ext4|/mnt/image"
printf '# <nom> <source> <clé> <options>\ntiers UUID=0000 /etc/cle-tiers luks\n' > "$BANC/crypttab-tiers"
verdict "⭐ un troisième volume chiffré de la crypttab : refusé" REFUSE "descend de /dev/mapper/tiers" -- "$E" "$S" "${O[@]}" \
  "CRYPTTAB=$BANC/crypttab-tiers" "FAUX_FINDMNT=/dev/mapper/tiers|ext4|/archives"
# Un disque de sauvegarde chiffré, déclaré `noauto` et ouvert par sa propre phrase : il
# ne dépend de rien sur cette machine. Ouvert par un fichier-clé de la machine, si.
printf 'sauvegarde UUID=0001 none luks,noauto\n' > "$BANC/crypttab-noauto"
verdict "⭐ un disque de sauvegarde à sa propre phrase, noauto dans la crypttab : utilisable" ACCEPTE "copie utilisable" -- \
  "$E" "$S" "${O[@]}" "CRYPTTAB=$BANC/crypttab-noauto" "FAUX_FINDMNT=/dev/mapper/sauvegarde|ext4|/media/sauvegarde"
printf 'sauvegarde UUID=0001 /etc/cle-sauvegarde luks,noauto\n' > "$BANC/crypttab-noauto-cle"
verdict "le même, ouvert par un fichier-clé de la machine : refusé" REFUSE "descend de /dev/mapper/sauvegarde" -- \
  "$E" "$S" "${O[@]}" "CRYPTTAB=$BANC/crypttab-noauto-cle" "FAUX_FINDMNT=/dev/mapper/sauvegarde|ext4|/media/sauvegarde"
# Une clé `none` n'est pas toujours une phrase : une option en apporte une autre, ou un
# en-tête détaché vit sur cette machine, ou systemd charge <nom>.key de ses dossiers.
SAUV="FAUX_FINDMNT=/dev/mapper/sauvegarde|ext4|/media/sauvegarde"
for o in "keyscript=/etc/selfkeyguard/selfrecover-keyscript.sh" "tpm2-device=auto" "header=/etc/entete-sauvegarde.img" \
         "fido2-device=auto" "pkcs11-uri=auto" "tcrypt-keyfile=/etc/cle-tcrypt"; do
  printf 'sauvegarde UUID=0001 none luks,noauto,%s\n' "$o" > "$BANC/crypttab-noauto-opt"
  verdict "⭐ noauto à clé none, mais ${o%%=*}= : refusé" REFUSE "descend de /dev/mapper/sauvegarde" -- \
    "$E" "$S" "${O[@]}" "CRYPTTAB=$BANC/crypttab-noauto-opt" "$SAUV"
done
: > "$BANC/cles.d/sauvegarde.key"
verdict "⭐ noauto à clé none, une clé sauvegarde.key où systemd la cherche : refusé" REFUSE "descend de /dev/mapper/sauvegarde" -- \
  "$E" "$S" "${O[@]}" "CRYPTTAB=$BANC/crypttab-noauto" "$SAUV"
rm "$BANC/cles.d/sauvegarde.key"
printf 'sauvegarde UUID=0001 - luks,noauto\n' > "$BANC/crypttab-noauto-tiret"
verdict "⭐ noauto à clé « - » (aucune, pour systemd) : utilisable" ACCEPTE "copie utilisable" -- \
  "$E" "$S" "${O[@]}" "CRYPTTAB=$BANC/crypttab-noauto-tiret" "$SAUV"
verdict "⭐ un disque optique : utilisable" ACCEPTE "copie utilisable" -- "$E" "$S" "${O[@]}" "FAUX_FINDMNT=/dev/sr0|iso9660|/media/cdrom"
# Une boucle se juge par le support du fichier qui la porte.
verdict "⭐ une boucle dont le fichier vit sur une clé USB : utilisable" ACCEPTE "copie utilisable" -- "$E" "$S" "${O[@]}" \
  "FAUX_FINDMNT=/dev/loop1|ext4|/mnt/conteneur" "FAUX_BOUCLE=loop1|/media/cle/conteneur.img" \
  "FAUX_FINDMNT_FICHIER=/media/cle/conteneur.img|/dev/sdb1|ext4|/media/cle"
verdict "⭐ une boucle dont le fichier vit dans le volume racine : refusée, et le fichier nommé" REFUSE "boucle sur /media/racine/conteneur.img" -- \
  "$E" "$S" "${O[@]}" "FAUX_FINDMNT=/dev/loop1|ext4|/mnt/conteneur" "FAUX_BOUCLE=loop1|/media/racine/conteneur.img" \
  "FAUX_FINDMNT_FICHIER=/media/racine/conteneur.img|/dev/mapper/racine|ext4|/"
# Un miroir posé sur deux boucles dépend des deux fichiers : chacun se juge.
FICHIERS_MIROIR="/media/cle/a.img|/dev/sdb1|ext4|/media/cle;/media/racine/b.img|/dev/mapper/racine|ext4|/"
verdict "⭐ un miroir sur deux boucles, la seconde dans le volume racine : refusé, la boucle nommée" REFUSE "/dev/loop2 (sous /dev/md9)" -- \
  "$E" "$S" "${O[@]}" "FAUX_FINDMNT=/dev/md9|ext4|/mnt/miroir" "FAUX_BOUCLE=loop1|/media/cle/a.img;loop2|/media/racine/b.img" \
  "FAUX_FINDMNT_FICHIER=$FICHIERS_MIROIR"
verdict "… les deux fichiers sur la clé USB : utilisable" ACCEPTE "copie utilisable" -- \
  "$E" "$S" "${O[@]}" "FAUX_FINDMNT=/dev/md9|ext4|/mnt/miroir" "FAUX_BOUCLE=loop1|/media/cle/a.img;loop2|/media/cle/b.img" \
  "FAUX_FINDMNT_FICHIER=/media/cle/a.img|/dev/sdb1|ext4|/media/cle;/media/cle/b.img|/dev/sdb1|ext4|/media/cle"
# Une boucle posée sur un périphérique (losetup /dev/sdb1) : findmnt le dit sur devtmpfs,
# comme le vrai ; c'est le périphérique qui se juge.
verdict "⭐ une boucle posée sur une partition d'une clé USB : utilisable" ACCEPTE "copie utilisable" -- \
  "$E" "$S" "${O[@]}" "FAUX_FINDMNT=/dev/loop1|ext4|/mnt/conteneur" "FAUX_BOUCLE=loop1|/dev/sdb1" \
  "FAUX_FINDMNT_FICHIER=/dev/sdb1|udev|devtmpfs|/dev"
verdict "⭐ … sur une partition du disque du volume : refusée, au motif du disque" REFUSE "disque physique" -- \
  "$E" "$S" "${O[@]}" "FAUX_FINDMNT=/dev/loop1|ext4|/mnt/conteneur" "FAUX_BOUCLE=loop1|/dev/nvme0n1p4" \
  "FAUX_FINDMNT_FICHIER=/dev/nvme0n1p4|udev|devtmpfs|/dev"
# Une boucle posée sur une boucle : injugeable, même quand la seconde vit sur une clé USB.
verdict "⭐ une boucle sur une boucle : refusée, et dite (un seul niveau se juge)" REFUSE "boucle posée sur une boucle" -- \
  "$E" "$S" "${O[@]}" "FAUX_FINDMNT=/dev/loop1|ext4|/mnt/haut" "FAUX_BOUCLE=loop1|/mnt/bas/haut.img;loop0|/media/cle/bas.img" \
  "FAUX_FINDMNT_FICHIER=/mnt/bas/haut.img|/dev/loop0|ext4|/mnt/bas;/media/cle/bas.img|/dev/sdb1|ext4|/media/cle"
# Hors de /dev : un partage réseau est utilisable ; ce qui empile ou rassemble d'autres
# répertoires ne dit pas où vivent ses données.
verdict "un partage NFS : utilisable" ACCEPTE "copie utilisable" -- "$E" "$S" "${O[@]}" "FAUX_FINDMNT=nas:/sauvegardes|nfs4|/mnt/nas"
verdict "un montage sshfs : utilisable" ACCEPTE "copie utilisable" -- "$E" "$S" "${O[@]}" "FAUX_FINDMNT=moi@nas:/sauvegardes|fuse.sshfs|/mnt/nas"
for fs in overlay fuse.gocryptfs autofs fuse.gvfsd-fuse; do
  verdict "⭐ un système de fichiers $fs : injugeable, refusé" REFUSE "système de fichiers $fs" -- "$E" "$S" "${O[@]}" \
    "FAUX_FINDMNT=reservoir/sauvegardes|$fs|/srv/sauvegardes"
done
verdict "⭐ eCryptfs, empilé sur un dossier local : injugeable, refusé, la sortie nommée" REFUSE "un disque à part ou un partage réseau" -- \
  "$E" "$S" "${O[@]}" "FAUX_FINDMNT=/srv/coffre/.Private|ecryptfs|/srv/coffre/Private"
for fs in fuse.glusterfs fuse.s3fs fuse.jmtpfs fuse.simple-mtpfs fuse.go-mtpfs; do
  verdict "⭐ un montage $fs, hors de la machine : utilisable" ACCEPTE "copie utilisable" -- "$E" "$S" "${O[@]}" \
    "FAUX_FINDMNT=distant:sauvegardes|$fs|/mnt/distant"
done
verdict "⭐ un montage WebDAV (FUSE, source https://) : utilisable" ACCEPTE "copie utilisable" -- "$E" "$S" "${O[@]}" \
  "FAUX_FINDMNT=https://nuage.example/dav|fuse|/mnt/dav"
verdict "un FUSE sans nom de type ni adresse : injugeable, refusé" REFUSE "système de fichiers fuse" -- "$E" "$S" "${O[@]}" \
  "FAUX_FINDMNT=/srv/coffre/chiffre|fuse|/mnt/clair"
verdict "⭐ un pool ZFS : refusé, au motif du pool" REFUSE "pool ZFS" -- "$E" "$S" "${O[@]}" \
  "FAUX_FINDMNT=reservoir/sauvegardes|zfs|/srv/sauvegardes"
verdict "⭐ rclone : un remote peut chiffrer un dossier de la machine, injugeable, refusé" REFUSE "système de fichiers fuse.rclone" -- \
  "$E" "$S" "${O[@]}" "FAUX_FINDMNT=coffre:|fuse.rclone|/mnt/coffre"
verdict "⭐ un WebDAV dont l'adresse est en majuscules : utilisable" ACCEPTE "copie utilisable" -- "$E" "$S" "${O[@]}" \
  "FAUX_FINDMNT=HTTPS://nuage.example/dav|fuse|/mnt/dav"
# Une source « réseau » qui désigne cette machine même : la copie vivrait sur elle.
for src in "http://localhost/dav|fuse" "https://127.0.0.1:8443/dav|fuse" "localhost:/srv/sauvegardes|nfs4" \
           "moi@127.0.0.1:/srv|fuse.sshfs" "[::1]:/srv/sauvegardes|nfs4" "banc-machine:/srv/sauvegardes|nfs4" \
           "moi@banc-machine.lan:/srv|fuse.sshfs"; do
  verdict "⭐ une source qui désigne la machine même (${src%%|*}) : refusée" REFUSE "désigne cette machine même" -- \
    "$E" "$S" "${O[@]}" "FAUX_FINDMNT=$src|/mnt/distant"
done

echo
echo "▸ Ce que ce banc N'ÉPROUVE PAS, et qui doit se savoir"
echo "  Les branches du support passent par des doublures de findmnt et lsblk, à la forme"
echo "  mesurée sur un poste : l'ascendance d'un vrai mapper reste à voir sur une machine"
echo "  réelle — c'est la branche que le défaut du 15/09/2026 aurait déclenchée."

echo
if [ "$echec" -eq 0 ]; then
  printf '✅ %d/%d — le contrôle accepte le cas sain et refuse chaque défaut replanté.\n' "$total" "$total"
  exit 0
fi
printf '❌ des cas ont rendu le mauvais verdict (%d cas joués).\n' "$total"
exit 1
