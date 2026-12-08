#!/usr/bin/env bash
# Les deux secrets irréversibles de SelfRecover-LUKS sont-ils réellement sauvegardés ?
#
# 🔑 **Pourquoi ce script existe.** `INSTALL.md` §4 dit depuis toujours qu'une
# sauvegarde d'en-tête rangée sur le volume chiffré ne sert à rien — « au moment où
# on en a besoin, on ne peut plus la lire ». Le 15/09/2026, une machine devenue
# production publique avait sa SEULE copie d'en-tête à l'intérieur du volume qu'elle
# sert à ouvrir. La consigne était juste ; rien ne la faisait respecter.
# Un avertissement écrit qui ne déclenche rien ne vaut pas mieux qu'un avertissement
# absent.
#
# ⚠️ **Ce qu'un script NE PEUT PAS mesurer, c'est « hors de la machine ».** Se
# contenter de « un fichier de sauvegarde existe » serait satisfait par une copie
# posée sur le volume chiffré — précisément le défaut. On aurait remplacé un
# avertissement juste par une FAUSSE ASSURANCE, ce qui est pire. Ce script vérifie
# donc seulement ce qui est mesurable ici :
#
#   1. la sauvegarde se lit, et c'est bien un en-tête LUKS ;
#   2. elle appartient à CE volume — même UUID ;
#   3. elle n'est pas périmée — mêmes slots, chacun avec le même sel. Le compte des
#      slots ne suffit pas : un changement de phrase le garde, et restaurer la copie
#      d'avant rend l'ancienne phrase (mesuré en LUKS2 et en LUKS1, cryptsetup 2.7.5) ;
#   4. son support est un disque qu'on sait nommer, qui n'est ni volatil, ni la
#      partition d'amorçage, ni un descendant d'un volume chiffré de cette machine, ni
#      le disque physique du volume lui-même.
#
# Emporter la copie hors du bâtiment reste un geste humain, que le §4 décrit.
#
# 🔑 **Il est séparé d'`install.sh` pour deux raisons.** D'abord pour être éprouvable
# hors d'une vraie machine : le banc `tests/test_sauvegardes.sh` l'exerce sur un
# conteneur LUKS de 32 Mo, sans root et sans device-mapper. Ensuite parce que le
# besoin ne s'arrête pas à l'installation — **chaque ajout de slot périme la
# sauvegarde**, et ce script se relance quand on veut, y compris depuis une tâche
# planifiée.
#
# Usage  : ENTETE_SAUVEGARDE=<fichier> SEL_SAUVEGARDE=<fichier> \
#            ./verifie-sauvegardes.sh <volume-luks> [répertoire-selfkeyguard]
#   VOLUMES_LOCAUX="<vol> …" : les autres volumes chiffrés de la machine, dont aucune
#                              copie ne doit descendre (install.sh y met DATA_DEV) ;
#                              chaque volume de la crypttab s'y ajoute ;
#   CRYPTTAB=<fichier>       : la crypttab lue (défaut : /etc/crypttab) ;
#   SANS_SEL=oui             : l'en-tête seul (un volume secondaire n'a pas de sel) ;
#   NOM_ENTETE=<nom>         : le nom de la variable de l'en-tête, dans les messages.
# Sortie : 0 si les sauvegardes tiennent, 1 sinon (avec la raison).
set -uo pipefail

# cryptsetup, findmnt et lsblk vivent dans /sbin — absent du PATH d'un shell non
# interactif. Sans cette ligne, `command -v cryptsetup` rend vide sur une machine
# où le binaire existe, et le script conclurait à une dépendance manquante. Ajouté
# en TÊTE, comme dans install.sh ; un banc nomme ses doublures par SELFRECOVER_OUTILS.
export PATH="${SELFRECOVER_OUTILS:+$SELFRECOVER_OUTILS:}/usr/sbin:/sbin:$PATH"

ROOT_DEV="${1:?volume LUKS attendu (ex. /dev/nvme0n1p3)}"
SKG="${2:-${SKG:-/etc/selfkeyguard}}"
ENTETE_SAUVEGARDE="${ENTETE_SAUVEGARDE:-}"
SEL_SAUVEGARDE="${SEL_SAUVEGARDE:-}"
NOM_ENTETE="${NOM_ENTETE:-ENTETE_SAUVEGARDE}"
VOLUMES_LOCAUX="${VOLUMES_LOCAUX:-}"
case " $VOLUMES_LOCAUX " in *" $ROOT_DEV "*) ;; *) VOLUMES_LOCAUX="$ROOT_DEV $VOLUMES_LOCAUX" ;; esac
# Chaque volume que la crypttab ouvre est un volume de cette machine : son nœud ouvert
# (/dev/mapper/<nom>) est l'ascendant de tout ce qu'on range dedans. Une ligne `noauto`
# ouverte par une phrase ne dépend de rien sur cette machine : c'est un disque de
# sauvegarde qu'on ouvre à part, et la copie peut y vivre. Une phrase, c'est une clé
# `none` ou `-`, sans option qui en apporte une autre (keyscript=, tpm2-device=,
# fido2-device=, pkcs11-uri=, tcrypt-keyfile=) ni en-tête détaché (header=), et sans fichier <nom>.key
# dans les dossiers où systemd cherche la clé d'une ligne `none` (crypttab(5)) :
# CLES_SYSTEMD, « /etc/cryptsetup-keys.d /run/cryptsetup-keys.d » par défaut.
CRYPTTAB="${CRYPTTAB:-/etc/crypttab}"
CLES_SYSTEMD="${CLES_SYSTEMD:-/etc/cryptsetup-keys.d /run/cryptsetup-keys.d}"
ouvert_par_phrase() {  # ouvert_par_phrase <nom> <clé> <options>
  local d
  case "$2" in none|-) ;; *) return 1 ;; esac
  case ",$3," in *,keyscript=*|*,tpm2-device=*|*,fido2-device=*|*,pkcs11-uri=*|*,tcrypt-keyfile=*|*,header=*) return 1 ;; esac
  for d in $CLES_SYSTEMD; do
    if [ -e "$d/$1.key" ]; then return 1; fi
  done
  return 0
}
if [ -r "$CRYPTTAB" ]; then
  while read -r _nom _src _cle _opts _; do
    case "$_nom" in ''|\#*) continue ;; esac
    case ",${_opts:-}," in *,noauto,*) ouvert_par_phrase "$_nom" "${_cle:-none}" "${_opts:-}" && continue ;; esac
    VOLUMES_LOCAUX="$VOLUMES_LOCAUX /dev/mapper/$_nom"
  done < "$CRYPTTAB"
fi

ok()  { printf '  \033[32m✓\033[0m %s\n' "$*"; }
ko()  { printf '\033[31m✗ %s\033[0m\n' "$*" >&2; exit 1; }
[ -z "${SELFRECOVER_OUTILS:-}" ] || [ "$(id -u)" != 0 ] || ko "SELFRECOVER_OUTILS est une variable de banc : refusée en root."

if [ "${SANS_SEL:-non}" = oui ]; then AIDE="Pose $NOM_ENTETE sur une copie hors de cette machine."
else AIDE="Pose $NOM_ENTETE et SEL_SAUVEGARDE sur des copies hors de cette machine."; fi

command -v cryptsetup >/dev/null || ko "cryptsetup absent."

# Le support de ce fichier est-il inutilisable comme sauvegarde ?
# Rend 0 (vrai) quand il l'est, et renseigne $MOTIF. Un outil qui ne répond pas rend
# 0 aussi : « injugeable » n'est pas « utilisable ».
support_inutilisable() {
  MOTIF=""
  local src fs cible
  if ! src="$(findmnt -no SOURCE --target "$1" 2>/dev/null)" || [ -z "$src" ] \
     || ! fs="$(findmnt -no FSTYPE --target "$1" 2>/dev/null)" \
     || ! cible="$(findmnt -no TARGET --target "$1" 2>/dev/null)"; then
    MOTIF="findmnt ne dit pas sur quel support il vit — injugeable, donc refusé"
    return 0
  fi
  case "$fs" in
    tmpfs|ramfs|devtmpfs)
      MOTIF="il vit en mémoire ($fs) : il disparaît au redémarrage"
      return 0 ;;
  esac
  case "$cible" in
    /boot|/boot/efi|/boot/firmware)
      MOTIF="il vit sur $cible, la partition d'amorçage de cette machine : les mises à jour la réécrivent, et elle tombe avec elle"
      return 0 ;;
  esac
  # Un sous-volume btrfs se lit « /dev/X[/sous-volume] » : le périphérique est avant le
  # crochet. Avec lui, lsblk échoue, et l'échec passait pour « rien en commun ». Hors de
  # /dev, un crochet est celui d'une adresse IPv6 ([::1]:/srv) : il reste.
  case "$src" in /dev/*) source_inutilisable "${src%%\[*}"; return $? ;; esac
  # Hors de /dev : un partage réseau, ou un appareil branché, n'est pas notre volume —
  # sauf quand sa source désigne cette machine même (localhost, 127.x, ::1, son nom). Les
  # systèmes FUSE de cette sorte sont nommés un à un, et un FUSE sans nom de type (davfs)
  # l'est par sa source, une adresse http(s). Un système de fichiers qui empile ou
  # rassemble d'autres répertoires (overlay, eCryptfs, un FUSE local — rclone compris, dont
  # un « remote » peut chiffrer un dossier de cette machine) ne dit pas où vivent ses
  # données, ni un point de montage automatique pas encore monté (autofs), ni un pool ZFS
  # sans qu'on l'interroge.
  local hote hote_court
  hote="$(hostname 2>/dev/null)" || hote=""; hote_court="${hote%%.*}"
  case "$src" in
    localhost[:/]*|*@localhost[:/]*|*://localhost[:/]*|*://localhost|127.*|*@127.*|*://127.*|\[::1\]*|*@\[::1\]*|*://\[::1\]*)
      MOTIF="sa source ($src) désigne cette machine même : la copie vivrait sur elle"
      return 0 ;;
  esac
  if [ -n "$hote_court" ]; then
    case "$src" in
      "$hote":*|"$hote_court":*|*@"$hote":*|*@"$hote_court":*|*://"$hote"[:/]*|*://"$hote_court"[:/]*)
        MOTIF="sa source ($src) désigne cette machine même : la copie vivrait sur elle"
        return 0 ;;
    esac
  fi
  case "$fs" in
    fuse.sshfs|fuse.glusterfs|fuse.s3fs|fuse.jmtpfs|fuse.simple-mtpfs|fuse.go-mtpfs) return 1 ;;
    fuse) case "$src" in [Hh][Tt][Tt][Pp]://*|[Hh][Tt][Tt][Pp][Ss]://*) return 1 ;; esac ;;
  esac
  case "$fs" in
    zfs)
      MOTIF="il vit sur un pool ZFS, qui ne se juge pas sans l'interroger — injugeable, donc refusé : pose la copie sur un autre système de fichiers, ou un partage réseau"
      return 0 ;;
    overlay|aufs|ecryptfs|autofs|fuse|fuse.*)
      MOTIF="il vit sur un système de fichiers $fs, qui ne dit pas où sont ses données — injugeable, donc refusé : pose la copie sur un disque à part ou un partage réseau"
      return 0 ;;
  esac
  return 1
}

# Le support que forme ce périphérique bloc est-il inutilisable ? Même sortie.
source_inutilisable() {  # source_inutilisable <périphérique bloc>
  local src="$1" anc v rv d disques_vol boucles b fichier r
  # `-r` : une ligne « NOM TYPE » par ascendant, sans le dessin d'arbre de `-s`. Le nom
  # noyau (KNAME : dm-3, sda2), car c'est sous ce nom que readlink -f nomme un nœud
  # device-mapper : le nom d'affichage d'un volume LUKS sur LVM est « vg-lv », et la
  # comparaison ne le rapprochait jamais du volume de données nommé par son chemin.
  if ! anc="$(lsblk -nsr -o KNAME,TYPE "$src" 2>/dev/null)"; then
    MOTIF="lsblk ne dit pas d'où descend $src — injugeable, donc refusé"
    return 0
  fi
  for v in $VOLUMES_LOCAUX; do
    rv="$(lsblk -ndo KNAME "$v" 2>/dev/null)" || rv=""
    [ -n "$rv" ] || rv="$(basename "$(readlink -f "$v")")"
    if grep -qxF -- "$rv" <<<"$(awk '{ print $1 }' <<<"$anc")"; then
      MOTIF="son support descend de $v — un volume chiffré de cette machine, fermé quand on en a besoin"
      return 0
    fi
  done
  # Chaque boucle parmi les ascendants se juge par ce qui la porte — un fichier, peut-être
  # dans un volume chiffré de cette machine, ou un périphérique (losetup /dev/sdX) —, sur
  # un niveau : une boucle posée sur une boucle reste injugeable. Toutes, et non la
  # première : un miroir posé sur deux boucles dépend des deux fichiers.
  boucles="$(awk '$2 == "loop" { print $1 }' <<<"$anc")"
  if [ -n "$boucles" ] && [ -n "${DANS_BOUCLE:-}" ]; then
    MOTIF="$src descend d'une boucle posée sur une boucle — injugeable, donc refusé"
    return 0
  fi
  for b in $boucles; do
    if ! fichier="$(losetup -nO BACK-FILE "/dev/$b" 2>/dev/null)" || [ -z "$fichier" ]; then
      MOTIF="losetup ne dit pas ce qui porte la boucle /dev/$b (sous $src) — injugeable, donc refusé"
      return 0
    fi
    fichier="${fichier%"${fichier##*[![:space:]]}"}"
    # Sous /dev, c'est un périphérique (losetup /dev/sdX) : findmnt le dirait en mémoire
    # (devtmpfs), lsblk dit d'où il descend.
    r=1
    case "$fichier" in
      /dev/*) DANS_BOUCLE=oui source_inutilisable "$fichier" && r=0 ;;
      *)      DANS_BOUCLE=oui support_inutilisable "$fichier" && r=0 ;;
    esac
    if [ "$r" = 0 ]; then
      MOTIF="/dev/$b (sous $src) est une boucle sur $fichier, dont le support est refusé : $MOTIF"
      return 0
    fi
  done
  # Aucun disque parmi les ascendants (un disque optique en est un) : des boucles, jugées
  # ci-dessus, ou ce que lsblk ne rapporte à rien.
  if ! awk '$2 == "disk" || $2 == "rom" { d = 1 } END { exit !d }' <<<"$anc"; then
    [ -z "$boucles" ] || return 1
    MOTIF="aucun disque parmi les ascendants de $src : on ne sait pas où vit ce qui le porte — injugeable, donc refusé"
    return 0
  fi
  # Le même disque physique que le volume : une panne du disque emporte les deux. Un
  # volume en fichier (banc) n'a pas de disque à nommer ; un vrai volume, si.
  if disques_vol="$(lsblk -nsr -o KNAME,TYPE "$ROOT_DEV" 2>/dev/null)"; then
    for d in $(awk '$2 == "disk" { print $1 }' <<<"$disques_vol"); do
      if grep -qxF -- "$d" <<<"$(awk '$2 == "disk" { print $1 }' <<<"$anc")"; then
        MOTIF="il vit sur $d, le disque physique de $ROOT_DEV : une panne du disque emporte la copie avec le volume"
        return 0
      fi
    done
  elif [ -b "$ROOT_DEV" ]; then
    MOTIF="lsblk ne dit pas sur quel disque vit $ROOT_DEV — injugeable, donc refusé"
    return 0
  fi
  return 1
}

# Les slots actifs d'un en-tête et le sel de chacun, en « slot:sel » triés. luksDump
# écrit le sel sur plusieurs lignes ; LUKS2 nomme un slot « N: luks2 », LUKS1 « Key Slot
# N: ENABLED ». Toute autre ligne en colonne 0 ouvre une section : le Salt du condensé
# de la clé du volume (Digests:, MK salt) ne passe pas pour celui d'un slot.
sels() {
  cryptsetup luksDump "$1" 2>/dev/null | awk '
    /^  [0-9]+: luks2/           { s = $1; sub(":", "", s); g = 0; next }
    /^Key Slot [0-9]+: ENABLED/  { s = $3; sub(":", "", s); g = 0; next }
    /^[^[:space:]]/              { s = ""; g = 0; next }
    s != "" && /Salt:/           { l = $0; sub(/.*Salt:[[:space:]]*/, "", l); gsub(/[[:space:]]/, "", l); sel[s] = l; g = 1; next }
    g && /^[[:space:]]+([0-9a-f][0-9a-f] )+/ && !/:/ { l = $0; gsub(/[[:space:]]/, "", l); sel[s] = sel[s] l; next }
    { g = 0 }
    END { for (k in sel) print k ":" sel[k] }' | sort
}
nb_slots() { cryptsetup luksDump "$1" 2>/dev/null | grep -cE '^  [0-9]+: luks2|^Key Slot [0-9]+: ENABLED'; }
# Chaque slot a son sel, lisible : sinon la comparaison ne dirait rien.
sels_lisibles() {  # sels_lisibles <liste slot:sel> <nombre de slots>
  [ "$(grep -cE '^[0-9]+:[0-9a-f]{32,}$' <<<"$1")" = "$2" ]
}

# ---------------------------------------------------------------- l'en-tête LUKS
[ -n "$ENTETE_SAUVEGARDE" ] || ko "$NOM_ENTETE non défini.
   L'en-tête LUKS perdu, AUCUN slot n'ouvre plus rien — la passphrase ne sert à rien.
   Fais-la d'abord :
     cryptsetup luksHeaderBackup \"$ROOT_DEV\" --header-backup-file <fichier>
   $AIDE"
[ -f "$ENTETE_SAUVEGARDE" ] || ko "$NOM_ENTETE introuvable : $ENTETE_SAUVEGARDE"

# ⚠️ `luksDump --header <fichier>` N'EXISTE PAS : cryptsetup 2.7.5 rend une erreur
# d'usage. La forme qui lit une sauvegarde est `luksDump <fichier>`, tout court.
# INSTALL.md §4 portait la mauvaise — l'opérateur à qui on demandait de vérifier sa
# sauvegarde voyait une erreur, et passait.
cryptsetup luksDump "$ENTETE_SAUVEGARDE" >/dev/null 2>&1 \
  || ko "$ENTETE_SAUVEGARDE ne se lit pas comme un en-tête LUKS."

U_DISQUE="$(cryptsetup luksUUID "$ROOT_DEV" 2>/dev/null)"
U_SAUVE="$(cryptsetup luksUUID "$ENTETE_SAUVEGARDE" 2>/dev/null)"
{ [ -n "$U_DISQUE" ] && [ "$U_DISQUE" = "$U_SAUVE" ]; } \
  || ko "cette sauvegarde n'est pas celle de $ROOT_DEV.
   disque : ${U_DISQUE:-?}
   copie  : ${U_SAUVE:-?}
   Restaurer un en-tête étranger détruirait l'accès au volume."

N_DISQUE="$(nb_slots "$ROOT_DEV")"; N_SAUVE="$(nb_slots "$ENTETE_SAUVEGARDE")"
S_DISQUE="$(sels "$ROOT_DEV")"; S_SAUVE="$(sels "$ENTETE_SAUVEGARDE")"
{ sels_lisibles "$S_DISQUE" "$N_DISQUE" && sels_lisibles "$S_SAUVE" "$N_SAUVE"; } \
  || ko "les sels des slots ne se lisent pas (luksDump de $ROOT_DEV ou de la copie) :
   impossible de dire si la copie est à jour. « illisible » n'est pas « à jour »."
if [ "$S_DISQUE" != "$S_SAUVE" ]; then
  declare -A SD=() SC=()
  while IFS=: read -r n s; do [ -n "$n" ] && SD[$n]="$s"; done <<<"$S_DISQUE"
  while IFS=: read -r n s; do [ -n "$n" ] && SC[$n]="$s"; done <<<"$S_SAUVE"
  CHANGES=""; RETIRES=""; AJOUTES=""
  for n in "${!SC[@]}"; do
    if [ -z "${SD[$n]:-}" ]; then RETIRES="$RETIRES $n"
    elif [ "${SD[$n]}" != "${SC[$n]}" ]; then CHANGES="$CHANGES $n"; fi
  done
  for n in "${!SD[@]}"; do [ -n "${SC[$n]:-}" ] || AJOUTES="$AJOUTES $n"; done
  # Le détail sur la première ligne : install.sh n'en reprend qu'une dans son verdict.
  DETAIL="${CHANGES:+ ; phrase changée depuis la copie :$CHANGES}${RETIRES:+ ; slot(s) retiré(s) depuis la copie :$RETIRES}${AJOUTES:+ ; slot(s) ajouté(s) depuis la copie :$AJOUTES}"
  ko "sauvegarde PÉRIMÉE : ses slots ne sont plus ceux du disque${DETAIL}.
   Restaurer cette copie rendrait les phrases qu'elle porte — y compris une phrase
   remplacée ou retirée, parfois parce qu'elle avait fui. Refais-la, et détruis l'ancienne."
fi

if support_inutilisable "$ENTETE_SAUVEGARDE"; then
  ko "la sauvegarde d'en-tête ne protège rien : $MOTIF.
   $AIDE"
fi
ok "en-tête : lisible, même UUID, $N_SAUVE slot(s) au même sel que le disque, support hors de ce volume et de son disque"

# ------------------------------------------------------------- le sel de déploiement
if [ "${SANS_SEL:-non}" = oui ]; then
  printf '\n\033[32m✓ l'"'"'en-tête de %s a une copie utilisable.\033[0m\n' "$ROOT_DEV"
  printf '  Ce script ne sait pas si elle est hors du bâtiment — ça, c'"'"'est à toi (§4, §13).\n\n'
  exit 0
fi
SEL_DISQUE="$SKG/selfrecover_salt"
[ -n "$SEL_SAUVEGARDE" ] || ko "SEL_SAUVEGARDE non défini.
   Sans le sel, la passphrase Recover ne dérive plus rien : le slot devient inouvrable
   même avec la bonne phrase. Copie $SEL_DISQUE hors de cette machine.
   $AIDE"
[ -f "$SEL_SAUVEGARDE" ] || ko "SEL_SAUVEGARDE introuvable : $SEL_SAUVEGARDE"
[ -r "$SEL_DISQUE" ] || ko "$SEL_DISQUE illisible — impossible de comparer la copie.
   « illisible » n'est pas « conforme » : ce contrôle refuse plutôt que de supposer."
cmp -s "$SEL_SAUVEGARDE" "$SEL_DISQUE" \
  || ko "la copie du sel ne correspond pas à $SEL_DISQUE.
   Une copie d'un autre déploiement ne dérivera pas la clé de celui-ci."

if support_inutilisable "$SEL_SAUVEGARDE"; then
  ko "la copie du sel ne protège rien : $MOTIF.
   $AIDE"
fi
ok "sel : identique à celui du disque, hors du volume racine"

printf '\n\033[32m✓ les deux secrets irréversibles ont une copie utilisable.\033[0m\n'
printf '  Ce script ne sait pas si elle est hors du bâtiment — ça, c'"'"'est à toi (§4, §13).\n\n'
