#!/usr/bin/env bash
# SelfRecover-LUKS — installateur semi-automatique.
# Déverrouillage d'un serveur chiffré (LUKS2) par UNE passphrase de récupération,
# au clavier, ou à distance au boot (dropbear, parcours serveur), + cascade des
# volumes secondaires (keyfile).
#
# Chaque étape se juge avant de se faire. Relancé, le script ne fait que ce qui
# reste ; avec --verifier, il dit ce qui reste et n'écrit rien. Il ne dit TERMINÉ
# que si chaque étape, jugée une dernière fois, est en place.
#
# Sortie : 0 terminé (avec --verifier : rien ne reste) ; 1 refus ou erreur ;
#          3 incomplet (avec --verifier : il reste à faire), la liste à l'écran.
#
# ⚠️  Ce script MODIFIE le déverrouillage du disque. Lis INSTALL.md avant.
#     Filets non négociables : slot LUKS NATIF conservé sur chaque volume,
#     sauvegarde de l'initramfs avant régénération. À tester d'abord sur une
#     machine sans données critiques.  Licence : AGPL-3.0-or-later.
# shellcheck disable=SC2317  # les étapes s'appellent par leur nom : etat_<id>, faire_<id>
set -euo pipefail

SELFRECOVER_LUKS_VERSION=0.7.0

# Les paramètres de la pose. Ceux que l'appelant donne se notent AVANT que les défauts
# ne s'appliquent : une relance reprend les autres de $SKG/installe.conf, où la pose
# les a écrits. Sans eux, une relance sans SSH_PUBKEY passait un serveur en parcours
# poste, et un port ou un délai réglés revenaient aux défauts, sous un verdict TERMINÉ.
# SSH_PUBKEY n'en est pas : un chemin relu à chaque relance donnerait la clé d'amorçage
# à qui peut écrire ce fichier. La pose en garde une COPIE (étape 6).
PARAMS=(ROOT_DEV ROOT_NAME DATA_DEV DATA_NAME DATA_MOUNT NET_MODULE DROPBEAR
        DROPBEAR_PORT ROOTDELAY ENTETE_SAUVEGARDE SEL_SAUVEGARDE ENTETE_SAUVEGARDE_DONNEES)
DONNES=" "
for _p in "${PARAMS[@]}"; do
  if [ -n "${!_p+x}" ]; then DONNES="$DONNES$_p "; fi
done

# Le contrat des codes de sortie : 0, 1, ou 3 quand le verdict le dit. Sous set -e,
# une commande en échec ferait sortir avec SON code (2, 127, ou 3 qu'on lirait
# « incomplet »), sans un mot : le code est ramené à 1, et l'arrêt se dit.
TMP=""; VERDICT=""; DIT=""
fin() {
  local code=$?
  if [ -n "$TMP" ]; then rm -rf "$TMP"; fi
  case "$code:$VERDICT:$DIT" in
    0:*|*:*:oui|3:oui:*) ;;
    *) printf '\033[31m✗ arrêt sur l'"'"'échec d'"'"'une commande (code %s) : rien n'"'"'est garanti au-delà de la dernière étape affichée. Corrige, puis relance.\033[0m\n' "$code" >&2
       code=1 ;;
  esac
  exit "$code"
}
trap fin EXIT

# ============================ À ADAPTER ============================
ROOT_DEV="${ROOT_DEV:-}"            # OBLIGATOIRE — volume LUKS racine, ex. /dev/nvme0n1p3
ROOT_NAME="${ROOT_NAME:-}"          # nom mapper du / (auto-détecté depuis crypttab si vide)
DATA_DEV="${DATA_DEV:-}"            # optionnel — volume secondaire, ex. /dev/nvme0n1p4
DATA_NAME="${DATA_NAME:-data}"      # nom mapper du volume secondaire
DATA_MOUNT="${DATA_MOUNT:-/data}"   # point de montage du volume secondaire
NET_MODULE="${NET_MODULE:-}"        # module réseau, ex. r8169 (lspci -k | grep -A2 Ethernet)
SSH_PUBKEY="${SSH_PUBKEY:-}"        # chemin clé publique autorisée au boot — requis si dropbear
DROPBEAR_PORT="${DROPBEAR_PORT:-2222}"
# Le shell root que dropbear rend au boot, AVANT que la racine soit ouverte.
#   demander (défaut) | ferme | ouvert
# Le fermer est vivement conseillé et n'est jamais imposé : un défaut appliqué
# dans le dos de l'opérateur le priverait d'un choix qui lui appartient. Ce que
# la question coûte de chaque côté est énoncé à l'étape 0, où elle se pose.
SHELL_AMORCAGE="${SHELL_AMORCAGE:-demander}"
# Une pièce livrée retouchée à la main depuis sa pose (étape 3).
#   demander (défaut) | garder | remplacer
# Gardée, l'installation reste INCOMPLÈTE. Remplacée, la retouche est copiée dans
# /root/selfrecover-filets/ avant.
PIECES_RETOUCHEES="${PIECES_RETOUCHEES:-demander}"
DROPBEAR="${DROPBEAR:-auto}"        # auto | oui | non — SSH d'amorçage.
                                    # auto : oui si le paquet ET la clé sont là, non sinon.
                                    # Sur un poste, dropbear est un serveur SSH qui écoute
                                    # avant le déverrouillage : il n'apporte rien au clavier.
ROOTDELAY="${ROOTDELAY:-60}"
SKG="${SKG:-/etc/selfkeyguard}"
# Les deux secrets dont la perte est IRRÉVERSIBLE (§3 bis). Chemins de leurs copies,
# à donner explicitement : les chercher tout seul reviendrait à se satisfaire d'une
# copie posée sur le volume chiffré, ce qui est exactement le défaut à fermer.
ENTETE_SAUVEGARDE="${ENTETE_SAUVEGARDE:-}"   # sauvegarde de l'en-tête LUKS (§4)
SEL_SAUVEGARDE="${SEL_SAUVEGARDE:-}"         # copie de selfrecover_salt (§13)
ENTETE_SAUVEGARDE_DONNEES="${ENTETE_SAUVEGARDE_DONNEES:-}"  # en-tête de DATA_DEV, quand il y en a un
# ===================================================================

# Pour les bancs : une racine factice préfixe chaque chemin ÉCRIT, jamais un chemin
# INSCRIT dans un fichier (keyscript= de crypttab, command= de la clé d'amorçage) —
# ceux-là sont lus au démarrage, sur la vraie racine. Vide : la vraie racine.
SELFRECOVER_RACINE="${SELFRECOVER_RACINE:-}"

# Sur la vraie racine, un PATH fixé : sous `su` sans `-`, celui de l'appelant ferait
# passer ses propres outils (cryptsetup, python3, cc) devant ceux du système, et
# PYTHONPATH ses propres modules. Un banc, sur sa racine factice, garde le PATH de
# l'appelant et nomme ses doublures par SELFRECOVER_OUTILS, refusée sur la vraie racine.
if [ -z "$SELFRECOVER_RACINE" ]; then
  export PATH=/usr/sbin:/usr/bin:/sbin:/bin
  unset PYTHONPATH PYTHONHOME
else
  export PATH="${SELFRECOVER_OUTILS:+$SELFRECOVER_OUTILS:}/usr/sbin:/sbin:$PATH"
fi

HERE="$(cd "$(dirname "$0")" && pwd)"
say()  { printf '\n\033[1;34m=== %s\033[0m\n' "$*"; }
ok()   { printf '  \033[32m✓\033[0m %s\n' "$*"; }
warn() { printf '  \033[33m!\033[0m %s\n' "$*"; }
die()  { printf '\033[31m✗ %s\033[0m\n' "$*" >&2; DIT=oui; exit 1; }
confirm() { read -rp "  → $* [o/N] " r; [ "$r" = o ] || [ "$r" = O ] || die "Annulé."; }
demander() { read -rp "  → $* [o/N] " r; [ "$r" = o ] || [ "$r" = O ]; }
# La valeur qu'un fichier sourcé au démarrage laisse à une variable : la DERNIÈRE
# affectation, sur l'ensemble des fichiers dans l'ordre donné. Comme le shell la lit :
# entre guillemets, jusqu'au guillemet fermant ; sinon jusqu'au premier blanc — un
# commentaire de fin de ligne n'en fait pas partie.
valeur_effective() {  # valeur_effective <variable> <fichier>...
  local v="$1"; shift
  awk -v v="$v" '
    $0 ~ "^[[:space:]]*(export[[:space:]]+)?" v "=" { l = $0; vu = 1 }
    END { if (!vu) exit 1
          sub("^[[:space:]]*(export[[:space:]]+)?" v "=", "", l)
          q = substr(l, 1, 1)
          if (q == "\"" || q == "\047") { r = substr(l, 2); e = index(r, q); l = e ? substr(r, 1, e - 1) : r }
          else sub(/[[:space:]].*$/, "", l)
          print l }' "$@" 2>/dev/null
}
# Un fichier venu d'ailleurs que root va lire et recopier : ni à un autre compte que
# root ou celui qui lance l'installation, ni modifiable par un autre, ni dans un dossier
# où un autre pourrait le remplacer (sauf un dossier collant comme /tmp, où seul son
# propriétaire le peut).
source_sure() {  # source_sure <fichier>
  local f="$1" d u m dm
  [ -f "$f" ] && [ ! -L "$f" ] || return 1
  u="$(stat -c %u "$f")"; m="$(stat -c %a "$f")"
  case "$u" in 0|"$(id -u)"|"${SUDO_UID:-0}") ;; *) return 1 ;; esac
  [ $(( 8#$m & 8#022 )) -eq 0 ] || return 1
  d="$(dirname "$f")"; dm="$(stat -c %a "$d")"
  [ $(( 8#$dm & 8#022 )) -eq 0 ] || [ $(( 8#$dm & 8#1000 )) -ne 0 ]
}

MODE=faire
while [ $# -gt 0 ]; do
  case "$1" in
    --avec-dropbear) DROPBEAR=oui; DONNES="$DONNES""DROPBEAR " ;;
    --sans-dropbear) DROPBEAR=non; DONNES="$DONNES""DROPBEAR " ;;
    --verifier) MODE=verifier ;;
    -h|--help)
      printf 'usage: %s [--avec-dropbear|--sans-dropbear] [--verifier]\n' "$0"
      printf '  --verifier : dit ce qui reste à faire, sans rien écrire (0 rien ne reste, 3 il reste)\n'
      exit 0 ;;
    *) die "argument inconnu : $1" ;;
  esac
  shift
done

# ⚠️ Le keyscript et le hook initramfs lisent /etc/selfkeyguard en dur : ils
# tournent à l'amorçage, sans cette variable. Un autre SKG poserait les pièces là
# où le démarrage ne les cherche pas, et la machine resterait muette au boot.
[ "$SKG" = /etc/selfkeyguard ] \
  || die "SKG=$SKG : le démarrage ne lit que /etc/selfkeyguard (keyscript, hook initramfs). Rien n'est posé."

RACINE=""
if [ -n "$SELFRECOVER_RACINE" ]; then
  case "$SELFRECOVER_RACINE" in /*) ;; *) die "SELFRECOVER_RACINE doit être un chemin absolu : $SELFRECOVER_RACINE" ;; esac
  [ -d "$SELFRECOVER_RACINE" ] || die "SELFRECOVER_RACINE introuvable : $SELFRECOVER_RACINE"
  RACINE="$(cd "$SELFRECOVER_RACINE" && pwd -P)"
  # -ef et non une comparaison de texte : `pwd -P` rend `//` pour `//`.
  [ ! "$RACINE" -ef / ] || die "SELFRECOVER_RACINE=$SELFRECOVER_RACINE désigne la vraie racine : pour elle, laisse-la vide."
fi
[ -z "${SELFRECOVER_OUTILS:-}" ] || [ -n "$RACINE" ] \
  || die "SELFRECOVER_OUTILS est une variable de banc : refusée sur la vraie racine."

# Les chemins écrits. Les chemins inscrits restent $SKG/… et /etc/keys/….
S="$RACINE$SKG"

# Les paramètres que l'appelant ne donne pas sont repris de la pose précédente ; un
# paramètre donné l'emporte, et un écart avec la pose se dit.
CONF="$S/installe.conf"
if [ -f "$CONF" ]; then
  REPRIS=""
  while IFS=$'\t' read -r _k _v; do
    case " ${PARAMS[*]} " in *" $_k "*) ;; *) continue ;; esac
    case "$DONNES" in
      *" $_k "*) [ "${!_k}" = "$_v" ] || warn "$_k=${!_k} donné ; la pose précédente disait « $_v »" ;;
      *) printf -v "$_k" '%s' "$_v"; REPRIS="$REPRIS $_k" ;;
    esac
  done < "$CONF"
  [ -z "$REPRIS" ] || ok "repris de la pose précédente ($SKG/installe.conf) :$REPRIS"
fi

# Une machine posée avant la 0.7.0 n'a pas d'installe.conf : ce qu'elle porte déjà fait
# défaut, et non les valeurs du script — sinon une relance ramenait le port de dropbear
# et le délai du noyau à 2222 et 60, sous TERMINÉ.
if [ ! -f "$CONF" ]; then
  DE_LA_MACHINE=""
  case "$DONNES" in *" DROPBEAR_PORT "*) ;; *)
    # Seulement une ligne que SelfRecover a posée (la forme qu'ont écrite toutes ses
    # versions) : un « -p 22 » de l'opérateur n'est pas un port de dropbear d'amorçage.
    _v="$(valeur_effective DROPBEAR_OPTIONS "$RACINE/etc/dropbear/initramfs/dropbear.conf" || true)"
    if [[ "$_v" =~ ^-p[[:space:]]*([0-9]+)[[:space:]]+-s[[:space:]]+-j[[:space:]]+-k[[:space:]]+-I[[:space:]]+300$ ]] \
       && [ "${BASH_REMATCH[1]}" != "$DROPBEAR_PORT" ]; then
      DROPBEAR_PORT="${BASH_REMATCH[1]}"; DE_LA_MACHINE="$DE_LA_MACHINE DROPBEAR_PORT=$DROPBEAR_PORT"
    fi ;;
  esac
  case "$DONNES" in *" ROOTDELAY "*) ;; *)
    _v="$(valeur_effective GRUB_CMDLINE_LINUX_DEFAULT "$RACINE/etc/default/grub" || true) $(cat "$RACINE/etc/default/raspi-extra-cmdline" 2>/dev/null || true)"
    if [[ " $_v " =~ [[:space:]]rootdelay=([0-9]+)[[:space:]] ]] && [ "${BASH_REMATCH[1]}" != "$ROOTDELAY" ]; then
      ROOTDELAY="${BASH_REMATCH[1]}"; DE_LA_MACHINE="$DE_LA_MACHINE ROOTDELAY=$ROOTDELAY"
    fi ;;
  esac
  [ -z "$DE_LA_MACHINE" ] || ok "repris de la machine (pas de pose 0.7.0) :$DE_LA_MACHINE"
fi

# La clé d'amorçage : celle qu'on donne, ou la copie que la pose a gardée. Une clé
# donnée vient d'ailleurs : elle se refuse si un autre compte peut l'écrire.
COPIE_CLE="$S/cle-amorcage.pub"
if [ -z "$SSH_PUBKEY" ] && [ -s "$COPIE_CLE" ]; then
  SSH_PUBKEY="$COPIE_CLE"
  ok "clé d'amorçage : la copie gardée par la pose ($SKG/cle-amorcage.pub)"
elif [ -n "$SSH_PUBKEY" ] && [ -e "$SSH_PUBKEY" ] && ! source_sure "$SSH_PUBKEY"; then
  die "SSH_PUBKEY=$SSH_PUBKEY : un autre compte que root et toi peut l'écrire (propriétaire, droits, ou dossier).
     Copie la clé publique dans un dossier à root (ou au tien, non partagé), puis relance."
fi
CT="$RACINE/etc/crypttab"
FT="$RACINE/etc/fstab"
ITC="$RACINE/etc/initramfs-tools"
GARDE="$RACINE/etc/initramfs/post-update.d/zz-verifie-selfrecover"
HOOK="$ITC/hooks/selfrecover"
DBI="$RACINE/etc/dropbear/initramfs"
AK="$DBI/authorized_keys"
FILETS="$RACINE/root/selfrecover-filets"
KS_INSCRIT="$SKG/selfrecover-keyscript.sh"
KF="/etc/keys/${DATA_NAME}.key"
KF_ECRIT="$RACINE$KF"
SR_OPTS='command="'"$SKG"'/selfrecover-secours.sh",no-port-forwarding,no-agent-forwarding,no-X11-forwarding'
# Une ligne de clé sans option : les types que lit cle-amorcage.sh.
CLE_NUE='^(ssh-|ecdsa-|sk-)'

# ---------- 0. Vérifications ----------
say "0. Vérifications${RACINE:+ (racine factice : $RACINE)}"
if [ -z "$RACINE" ]; then [ "$(id -u)" = 0 ] || die "À lancer en root."; fi
[ -n "$ROOT_DEV" ] || die "ROOT_DEV non défini (édite l'en-tête du script)."
for f in selfrecover_derive.c selfrecover-keyscript.sh initramfs-hook-selfrecover \
         setup-add-selfrecover-slot.sh initramfs-post-update-verifie-selfrecover \
         verifie-sauvegardes.sh selfrecover-secours.sh format-slot.sh cle-amorcage.sh; do
  [ -f "$HERE/$f" ] || die "Fichier manquant dans le dépôt : $f"
done
command -v cryptsetup >/dev/null || die "cryptsetup absent."
cryptsetup isLuks "$ROOT_DEV" || die "$ROOT_DEV n'est pas un volume LUKS."
# Un volume secondaire nommé qui n'est pas LUKS était ignoré sans un mot : la cascade
# que l'opérateur attendait n'était jamais posée. Jugé ici, avant tout geste.
if [ -n "$DATA_DEV" ]; then
  cryptsetup isLuks "$DATA_DEV" 2>/dev/null \
    || die "DATA_DEV=$DATA_DEV n'est pas un volume LUKS. Rien n'est fait : corrige DATA_DEV, ou vide-le."
fi
command -v cc >/dev/null || die "cc absent (apt install build-essential)."
# Le chemin dépend de l'architecture : `ldconfig` d'abord, chemins connus ensuite.
# ⚠️ Deux chemins amd64 codés en dur refusaient l'installation sur arm64 alors que
# la bibliothèque était là — « libargon2.so.1 absent » sur une machine qui l'avait.
# C'est le même défaut que le hook d'initramfs avait déjà rencontré, et il échoue
# du mauvais côté : un faux négatif rend le module ininstallable, et aucune
# validation sur amd64 ne peut le voir.
_ARGON2=$(ldconfig -p 2>/dev/null | awk '/libargon2\.so\.1 /{print $NF; exit}')
if [ -z "$_ARGON2" ] || [ ! -e "$_ARGON2" ]; then
  for _C in /lib/*/libargon2.so.1 /usr/lib/*/libargon2.so.1 /lib/libargon2.so.1; do
    [ -e "$_C" ] && { _ARGON2="$_C"; break; }
  done
fi
[ -n "$_ARGON2" ] && [ -e "$_ARGON2" ] \
  || die "libargon2.so.1 absent (apt install libargon2-1)."
# L'étape 4 dérive la clé du slot par python3 + le module argon2. Sur une Debian
# minimale (debootstrap, image RPi Lite), ni l'un ni l'autre n'est là, et
# l'installation mourait à l'étape 4, machine à moitié configurée (RPi4, 13/09 :
# « python3 : commande introuvable »).
# Le module s'éprouve par son import réel et non par dpkg : un `pip install` par
# utilisateur, que ce script refuse (l'étape 4 tourne en root), passerait un test
# de paquet et échouerait quand même.
_PY="${PYTHON:-python3}"
command -v "$_PY" >/dev/null \
  || die "$_PY absent (apt install python3) — l'étape 4 en dépend."
# -I : ni le répertoire courant, ni PYTHONPATH, ni le site de l'utilisateur. Avec -c,
# le répertoire courant passe en tête des modules : un argon2/ posé là s'exécuterait
# en root.
"$_PY" -I -c 'from argon2.low_level import hash_secret_raw' 2>/dev/null \
  || die "module python argon2 absent ou incomplet (apt install python3-argon2) — l'étape 4 en dépend."
# Ce que l'opérateur a choisi (auto, oui, non) se garde tel quel : la valeur résolue
# ferait sauter, à la relance, la garde ci-dessous qui ne vit que sous « auto ».
DROPBEAR_CHOIX="$DROPBEAR"
# La clé que l'image embarquera, composée comme le crochet de dropbear-initramfs la
# compose (hooks/dropbear) : authorized_keys s'il existe, sinon chaque id_*.pub de son
# dossier. source_cle pose SOURCE_CLE, le fichier qui en porte une, vide sinon.
a_une_cle() { grep -q '^[[:space:]]*[^#[:space:]]' "$1" 2>/dev/null; }
source_cle() {
  local t
  SOURCE_CLE=""
  if [ -e "$AK" ]; then
    if a_une_cle "$AK"; then SOURCE_CLE="$AK"; fi
    return 0
  fi
  for t in dsa rsa ecdsa ed25519; do
    if a_une_cle "$DBI/id_$t.pub"; then SOURCE_CLE="$DBI/id_$t.pub"; return 0; fi
  done
}
# Un authorized_keys sans aucune clé : le garde-fou refuse chaque image tant qu'il est
# là. S'arrêter avant tout geste, en nommant la sortie, plutôt que régénérer en boucle.
ak_sans_cle() {
  die "${AK#"$RACINE"} existe mais ne porte aucune clé : personne n'entrerait par SSH au démarrage,
     et le garde-fou refuse chaque image tant qu'il est là.
     Sur un poste qui s'ouvre au clavier : supprime ce fichier vide. Sur un serveur : remets-y
     ta clé, et donne SSH_PUBKEY."
}
# dropbear-initramfs présent, son crochet avec lui. Retiré en gardant sa configuration
# (« config-files »), `dpkg -s` le dit encore là : son crochet est parti avec lui, et
# l'image n'embarque plus ni dropbear ni clé.
dropbear_installe() {
  case "$(dpkg-query -W -f='${db:Status-Status}' dropbear-initramfs 2>/dev/null)" in
    ''|not-installed|config-files) return 1 ;;
  esac
}
PAQUET_DROPBEAR=non
SOURCE_CLE=""
if dropbear_installe; then PAQUET_DROPBEAR=oui; source_cle; fi
case "$DROPBEAR" in
  oui)
    [ "$PAQUET_DROPBEAR" = oui ] || die "dropbear-initramfs absent (apt install dropbear-initramfs)."
    { [ -n "$SSH_PUBKEY" ] && [ -f "$SSH_PUBKEY" ]; } || die "SSH_PUBKEY introuvable (clé publique autorisée au boot)."
    ;;
  non)
    if [ "$PAQUET_DROPBEAR" = oui ]; then
      if [ -e "$AK" ] && [ -z "$SOURCE_CLE" ]; then ak_sans_cle; fi
      [ -z "$SOURCE_CLE" ] || warn "DROPBEAR=non, mais dropbear-initramfs reste installé : l'image embarque dropbear et la clé de ${SOURCE_CLE#"$RACINE"}, que ce parcours ne juge pas."
    fi
    ;;
  auto)
    # Sur un poste, ni le paquet ni la clé d'amorçage n'existent : leur absence
    # vaut choix du parcours poste, et non erreur de configuration à faire mourir.
    if [ "$PAQUET_DROPBEAR" = oui ] && [ -n "$SSH_PUBKEY" ] && [ -f "$SSH_PUBKEY" ]; then
      DROPBEAR=oui
    elif [ "$PAQUET_DROPBEAR" = oui ] && [ -e "$AK" ] && [ -z "$SOURCE_CLE" ]; then
      ak_sans_cle
    elif [ "$PAQUET_DROPBEAR" = oui ] && [ -n "$SOURCE_CLE" ]; then
      # Un serveur déjà posé, relancé sans sa clé, ou une clé déposée en id_*.pub : le
      # parcours poste ne jugerait rien de l'étape 6, alors que l'image embarque dropbear
      # et cette clé, qu'aucun command= ne borne.
      die "dropbear-initramfs est installé et ${SOURCE_CLE#"$RACINE"} porte une clé que l'image embarquera, mais SSH_PUBKEY manque.
     Redonne SSH_PUBKEY (parcours serveur) : authorized_keys portera ta clé, bornée sur le script de secours.
     Ou DROPBEAR=non pour le parcours poste, en connaissance de cause : l'image embarquera quand même
     dropbear et cette clé tant que dropbear-initramfs reste installé."
    else
      DROPBEAR=non
      warn "parcours poste : pas d'accès SSH au boot (dropbear-initramfs ou SSH_PUBKEY manquant)."
      warn "pour l'exiger sur un serveur : DROPBEAR=oui ou --avec-dropbear."
    fi
    ;;
  *) die "DROPBEAR doit valoir auto, oui ou non (reçu : $DROPBEAR)." ;;
esac
# Sans authorized_keys, le crochet embarque les id_*.pub ; l'étape 6 crée ce fichier, et
# l'image ne portera plus qu'eux : les clés des id_*.pub n'y seront plus.
if [ "$DROPBEAR" = oui ] && [ ! -e "$AK" ] && [ -n "$SOURCE_CLE" ]; then
  warn "authorized_keys sera créé : l'image n'embarquera plus que ses clés, et plus celles des id_*.pub de ${DBI#"$RACINE"} (dont ${SOURCE_CLE##*/})."
fi
case "$SHELL_AMORCAGE" in
  demander|ferme|ouvert) ;;
  *) die "SHELL_AMORCAGE invalide : $SHELL_AMORCAGE (demander|ferme|ouvert)" ;;
esac
case "$PIECES_RETOUCHEES" in
  demander|garder|remplacer) ;;
  *) die "PIECES_RETOUCHEES invalide : $PIECES_RETOUCHEES (demander|garder|remplacer)" ;;
esac
# La ligne de crypttab qui porte le keyscript doit désigner ROOT_DEV : posé sur la
# ligne d'un autre volume, le keyscript demande au démarrage une phrase qu'aucun slot
# de ce volume n'ouvre, et la borne tronque sa clé.
designe() {  # designe <source crypttab> <volume> : 0 oui, 1 non, 2 forme non lue
  local src="$1" u
  case "$src" in
    UUID=*) u="$(cryptsetup luksUUID "$2" 2>/dev/null)" || return 2
            [ "${src#UUID=}" = "$u" ] ;;
    PARTUUID=*) [ "$(readlink -f "/dev/disk/by-partuuid/${src#PARTUUID=}")" = "$(readlink -f "$2")" ] ;;
    LABEL=*)    [ "$(readlink -f "/dev/disk/by-label/${src#LABEL=}")" = "$(readlink -f "$2")" ] ;;
    /*)         [ "$(readlink -f "$src")" = "$(readlink -f "$2")" ] ;;
    *) return 2 ;;
  esac
}
if [ -z "$ROOT_NAME" ]; then
  while read -r _n _src _; do
    _e=0; designe "$_src" "$ROOT_DEV" || _e=$?
    if [ "$_e" = 0 ]; then ROOT_NAME="$_n"; break; fi
  done < <(awk '$0 !~ /^[[:space:]]*#/ && NF >= 2 { print $1, $2 }' "$CT" 2>/dev/null || true)
  [ -n "$ROOT_NAME" ] || die "aucune ligne de /etc/crypttab ne désigne $ROOT_DEV — définis ROOT_NAME, ou corrige crypttab."
else
  _l="$(n="$ROOT_NAME" awk '$0 !~ /^[[:space:]]*#/ && $1 == ENVIRON["n"] { print $2; exit }' "$CT" 2>/dev/null || true)"
  if [ -n "$_l" ]; then
    _e=0; designe "$_l" "$ROOT_DEV" || _e=$?
    case "$_e" in
      1) die "la ligne $ROOT_NAME de /etc/crypttab désigne « $_l », pas $ROOT_DEV : corrige ROOT_DEV ou ROOT_NAME." ;;
      2) die "la ligne $ROOT_NAME de /etc/crypttab désigne « $_l », une forme que ce script ne sait pas rapporter à $ROOT_DEV (UUID=, PARTUUID=, LABEL= ou un chemin)." ;;
    esac
  fi
fi
# Un nom présent deux fois : le démarrage ne lit que la première ligne, et les gestes
# d'ici agiraient peut-être sur l'autre.
for _n in "$ROOT_NAME" ${DATA_DEV:+"$DATA_NAME"}; do
  _c="$(n="$_n" awk '$0 !~ /^[[:space:]]*#/ && $1 == ENVIRON["n"] { c++ } END { print c + 0 }' "$CT" 2>/dev/null || echo 0)"
  [ "$_c" -le 1 ] || die "le nom $_n figure $_c fois dans /etc/crypttab : le démarrage ne lit que la première ligne. Corrige crypttab, puis relance."
done
# Le volume secondaire, s'il a déjà sa ligne, doit être celui qu'elle désigne : un
# chemin /dev/sdX repris d'une pose précédente peut désigner un autre volume, qui
# recevrait deux slots avant que rien ne le dise.
if [ -n "$DATA_DEV" ]; then
  _l="$(n="$DATA_NAME" awk '$0 !~ /^[[:space:]]*#/ && $1 == ENVIRON["n"] { print $2; exit }' "$CT" 2>/dev/null || true)"
  if [ -n "$_l" ]; then
    _e=0; designe "$_l" "$DATA_DEV" || _e=$?
    [ "$_e" = 0 ] || die "la ligne $DATA_NAME de /etc/crypttab désigne « $_l », pas DATA_DEV=$DATA_DEV : corrige DATA_DEV (par UUID de préférence), puis relance."
  fi
fi

TMP="$(mktemp -d)"   # effacé par fin(), à la sortie
# Le dérivateur se compile à l'écart, dans les deux modes : le binaire installé se
# juge en le comparant à celui que le source donne aujourd'hui.
cc -O2 -Wall -o "$TMP/selfrecover_derive" "$HERE/selfrecover_derive.c" -l:libargon2.so.1 \
  || die "selfrecover_derive.c ne compile pas."

# --- le shell root d'amorçage : la question, et pourquoi c'en est une ---
#
# Sans option, la clé d'amorçage donne un shell root busybox AVANT que la racine
# soit ouverte. Ce n'est pas une commodité, c'est un contournement du chiffrement :
# /boot n'est pas chiffré (le firmware doit le lire), le sel y voyage, et qui
# obtient ce shell y dépose un initrd modifié puis capture la passphrase à la
# saisie suivante. Rien ne le détecterait.
#
# 🔑 Mesuré sur quatre machines le 21/09/2026 : toutes portaient la clé NUE,
# et c'est la ligne d'installation qui les produisait — pas une négligence
# d'opérateur répétée quatre fois. La même clé ouvrant le pré-boot des quatre,
# un seul vol donnait le contournement sur tout le parc.
#
# Le fermer avec `command="cryptroot-unlock"` retirerait le filet anti-lockout
# documenté par le keyscript : cryptroot-unlock passe par le keyscript, donc la
# passphrase NATIVE deviendrait inatteignable à distance. selfrecover-secours.sh
# offre les deux voies sans rendre de shell — il n'y a donc pas d'arbitrage, et
# aucune clé de secours à générer, sortir et ranger.
#
# ⚠️ Ça ne ferme PAS la classe, seulement ce chemin : /boot reste modifiable par
# un accès physique et par root sur la machine en marche. Ce que ça rend visible
# est traité ailleurs, par l'empreinte consignée hors de /boot (post-update).
#
# La question se POSE, elle ne se décide pas à la place de l'opérateur (décision
# de Pierroons, 21/09/2026). Elle se pose ici, avant le premier geste : posée après
# l'ajout du slot, une réponse invalide laissait la machine à moitié configurée.
# Un choix déjà fait se lit dans l'état et ne se repose pas : chaque clé bornée
# (fermé), ou le renoncement inscrit (ouvert).
# Le choix du shell d'amorçage se journalise à chaque changement, et le DERNIER fait
# foi : un « laissé ouvert » ancien ne vaut plus après une fermeture.
dernier_choix_shell() {
  awk 'match($0, /shell-amorcage-(laisse-ouvert|ferme)/) { d = substr($0, RSTART, RLENGTH) } END { print d }' \
    "$S/renoncements.log" 2>/dev/null || true
}
inscrire_choix_shell() {  # inscrire_choix_shell laisse-ouvert|ferme
  [ "$(dernier_choix_shell)" != "shell-amorcage-$1" ] || return 0
  install -d -m 0755 "$S"
  ajouter_ligne "$S/renoncements.log" "$(date -Is)	shell-amorcage-$1"
}
choix_shell_etabli() {
  if [ -s "$AK" ] && ! grep -qE "$CLE_NUE" "$AK" && grep -qF "command=\"$SKG/selfrecover-secours.sh\"" "$AK"; then
    echo ferme
  elif [ "$(dernier_choix_shell)" = shell-amorcage-laisse-ouvert ]; then
    # Ambigu : le journal ne dit qu'« ouvert », jamais « fermé », et des clés sont
    # pourtant bornées sur le secours — une fermeture que la 0.6.x n'inscrivait pas.
    # Rien n'est établi : la question se repose.
    if ! grep -q 'shell-amorcage-ferme' "$S/renoncements.log" 2>/dev/null \
       && grep -qF "command=\"$SKG/selfrecover-secours.sh\"" "$AK" 2>/dev/null; then
      return 0
    fi
    echo ouvert
  elif [ "$(dernier_choix_shell)" = shell-amorcage-ferme ]; then
    echo ferme
  fi
}
REP_SHELL=""
if [ "$DROPBEAR" = oui ]; then
  case "$SHELL_AMORCAGE" in
    ferme|ouvert) REP_SHELL="$SHELL_AMORCAGE" ;;
    demander)
      REP_SHELL="$(choix_shell_etabli)"
      if [ -z "$REP_SHELL" ] && [ "$MODE" = faire ]; then
        printf '\n'
        printf '  Le shell root au démarrage (dropbear) — vivement conseillé de le fermer\n\n'
        printf '    FERMER  : le contournement du chiffrement par /boot se ferme.\n'
        printf '              Les DEUX passphrases restent utilisables à distance\n'
        printf '              (Recover, et native en secours) — le filet est conservé.\n\n'
        printf '    LAISSER : shell root busybox avant déverrouillage. Qui détient cette\n'
        printf '              clé peut déposer un initrd modifié et capturer la passphrase.\n\n'
        read -rp "  → Fermer le shell d'amorçage ? [O/n] " r
        case "$r" in n|N) REP_SHELL=ouvert ;; *) REP_SHELL=ferme ;; esac
      fi
      ;;
  esac
fi

if [ "$DROPBEAR" = oui ]; then DB_RECAP="dropbear:$DROPBEAR_PORT, shell ${REP_SHELL:-à choisir}"; else DB_RECAP="dropbear: non (clavier)"; fi
ok "SelfRecover-LUKS $SELFRECOVER_LUKS_VERSION — racine: $ROOT_DEV (mapper: $ROOT_NAME) | secondaire: ${DATA_DEV:-aucun} | $DB_RECAP"
[ "$MODE" = verifier ] || confirm "Ces paramètres sont corrects ?"

# ======================== outils des étapes ========================
# Chaque étape <id> a deux fonctions. etat_<id> JUGE sans rien écrire : 0 fait,
# 1 reste à faire, 2 ne peut pas juger — et pose RAISON. faire_<id> fait le geste ;
# un choix de l'opérateur qui laisse l'étape en l'état se dit par LAISSE.

COPIES=()
# Une copie datée avant chaque fichier modifié, et seulement quand il l'est. Le pid
# distingue deux copies de la même seconde.
copie_datee() {  # copie_datee <fichier> <motif>
  local c; c="$1.avant-$2.$(date +%s).$$"
  cp -p "$1" "$c"
  COPIES+=("${c#"$RACINE"}")
}
# Écrit à côté puis renomme : une coupure ne laisse jamais un fichier à moitié écrit.
# Le fichier d'attente est caché : update-initramfs ne liste pas les noms en point
# dans hooks/, et run-parts ne lance aucun nom à point. Un `selfrecover.nouveau` laissé
# par un renommage en échec, lui, tournerait à chaque régénération.
remplacer() {  # remplacer <destination> <contenu> <mode>
  local t; t="$(dirname "$1")/.$(basename "$1").nouveau"
  install -m "$3" "$2" "$t"
  mv "$t" "$1"
}
# Ajoute une ligne en fin de fichier. Un fichier dont la dernière ligne n'a pas de
# saut de ligne la verrait collée à la nôtre : la ligne de la racine dans crypttab ou
# fstab, ou le module réseau d'avant dans modules.
ajouter_ligne() {  # ajouter_ligne <fichier> <ligne>
  if [ -s "$1" ] && [ -n "$(tail -c 1 "$1")" ]; then printf '\n' >> "$1"; fi
  printf '%s\n' "$2" >> "$1"
}

# --- Les pièces livrées : ce que la pose a relevé, et ce que le dépôt a porté ---
# Version, chemin inscrit, somme : ce que cette installation a posé, relu par la suivante.
MANIFESTE="$S/installe.sha256"
# Les sommes de chaque version des pièces que le dépôt a portée avant le manifeste :
# sur une machine posée avant lui, elles distinguent une pièce d'origine d'une retouche.
ANTERIEURES="$HERE/pieces-avant-manifeste.sha256"
# Une pièce exécutable se copie dans les filets, sans le droit d'exécution, jamais à
# côté d'elle : update-initramfs exécute tout fichier exécutable du dossier hooks/
# dont le nom ne porte que des lettres, des chiffres, des points et des tirets.
copie_filet() {  # copie_filet <fichier>
  local c; c="$FILETS/$(basename "$1").avant-$SELFRECOVER_LUKS_VERSION.$(date +%s).$$"
  install -d -m 0700 "$FILETS"
  install -m 0600 "$1" "$c"
  COPIES+=("${c#"$RACINE"}")
}
# voie_piece <source> <destination> <chemin inscrit> : absente, a_jour, mode (le
# contenu du dépôt sans le droit d'exécution), posee (inchangée depuis sa pose) ou
# retouchee. Le manifeste fait foi quand il nomme la pièce ; sinon, la table des
# versions antérieures.
voie_piece() {
  local src="$1" dst="$2" inscrit="$3" somme releve
  [ -e "$dst" ] || { echo absente; return 0; }
  if cmp -s "$src" "$dst"; then
    if [ -x "$dst" ]; then echo a_jour; else echo mode; fi
    return 0
  fi
  somme="$(sha256sum < "$dst" | cut -d' ' -f1)"
  releve="$(c="$inscrit" awk -F'\t' '$2 == ENVIRON["c"] { print $3; exit }' "$MANIFESTE" 2>/dev/null || true)"
  if [ -n "$releve" ]; then
    if [ "$somme" = "$releve" ]; then echo posee; else echo retouchee; fi
  elif p="$(basename "$src")" s="$somme" \
       awk -F'\t' '$1 == ENVIRON["p"] && $2 == ENVIRON["s"] { t = 1 } END { exit !t }' "$ANTERIEURES"; then
    echo posee
  else
    echo retouchee
  fi
}
remplacer_retouchee() {  # remplacer_retouchee <chemin inscrit>
  # La réponse a pu être donnée avant le premier geste (le keyscript d'un autre format).
  if [ "$1" = "$KS_INSCRIT" ] && [ "${KEYSCRIPT_REMPLACE:-}" = oui ]; then return 0; fi
  case "$PIECES_RETOUCHEES" in
    remplacer) return 0 ;;
    garder) return 1 ;;
  esac
  demander "remplacer $1 par celle du dépôt (la retouche est d'abord copiée dans /root/selfrecover-filets/) ?"
}
# poser_piece <source> <destination> <chemin inscrit> : fait ce que voie_piece juge.
# Une pièce retouchée que l'opérateur garde s'ajoute à GARDEES.
poser_piece() {
  local src="$1" dst="$2" inscrit="$3"
  case "$(voie_piece "$src" "$dst" "$inscrit")" in
    a_jour) return 0 ;;
    mode) chmod 0755 "$dst"; return 0 ;;
    absente) ;;
    posee) copie_filet "$dst" ;;
    retouchee)
      warn "$inscrit a été retouchée depuis sa pose. Pour voir quoi : diff $inscrit $src"
      if ! remplacer_retouchee "$inscrit"; then GARDEES="$GARDEES $inscrit"; return 0; fi
      copie_filet "$dst" ;;
  esac
  install -d -m 0755 "$(dirname "$dst")"
  remplacer "$dst" "$src" 0755
  ecrire_manifeste
}
# Ce qui reste d'une pièce, pour RAISON ; vide si elle est à jour.
reste_piece() {  # reste_piece <voie>
  case "$1" in
    absente) echo "à poser" ;;
    mode|posee) echo "d'une version antérieure, à remplacer" ;;
    retouchee) echo "RETOUCHÉE à la main, gardée — PIECES_RETOUCHEES=remplacer la remplace" ;;
  esac
}
renonce() { grep -q -- "$1" "$S/renoncements.log" 2>/dev/null; }
renoncer() {  # un choix de l'opérateur s'inscrit, une fois
  renonce "$1" && return 0
  install -d -m 0755 "$S"
  ajouter_ligne "$S/renoncements.log" "$(date -Is)	$1"
}
# Une alternance et non une classe : sous une locale C, une classe lirait ces
# caractères multioctets octet par octet.
sans_couleur() { sed 's/\x1b\[[0-9;]*m//g; s/^\(✗\|❌\|❔\) //'; }
# La ligne active d'un nom de crypttab (le nom est la première colonne).
ligne_crypttab() { n="$1" awk '$0 !~ /^[[:space:]]*#/ && $1 == ENVIRON["n"] { print; exit }' "$CT" 2>/dev/null; }

# ---------- 1. Dérivateur de l'amorçage ----------
etat_binaire() {
  [ -e "$S/selfrecover_derive_c" ] || { RAISON="absent"; return 1; }
  { [ -x "$S/selfrecover_derive_c" ] && cmp -s "$TMP/selfrecover_derive" "$S/selfrecover_derive_c"; } \
    || { RAISON="différent de celui que le source compile"; return 1; }
  return 0
}
# Le binaire se juge à ce que le source compile, jamais au manifeste : un autre
# compilateur rend d'autres octets pour le même source, ce qui n'est pas une retouche.
faire_binaire() {
  install -d -m 0755 "$S"
  if [ -e "$S/selfrecover_derive_c" ]; then copie_filet "$S/selfrecover_derive_c"; fi
  remplacer "$S/selfrecover_derive_c" "$TMP/selfrecover_derive" 0755
  ecrire_manifeste
}

# ---------- 2. Sel de déploiement ----------
# Présent, il ne se remplace JAMAIS : il casserait chaque slot qu'il a dérivé.
etat_sel() {
  [ -s "$S/selfrecover_salt" ] && return 0
  RAISON="absent"; return 1
}
faire_sel() {
  # od et non xxd : depuis Debian 13, xxd est un paquet distinct, absent d'une
  # installation minimale comme d'un bureau. od vient de coreutils.
  #
  # Écriture dans un fichier temporaire, contrôlée, puis renommée : écrit
  # directement sous son nom définitif, un sel tronqué ou vide survivrait en 0644,
  # le chmod n'étant jamais atteint. Toute dérivation lirait ensuite ce sel-là et
  # produirait des clés qui n'ouvrent rien.
  local SALT_BYTES=16 TMP_SALT="$S/.selfrecover_salt.nouveau"
  install -d -m 0755 "$S"
  rm -f "$TMP_SALT"
  ( umask 077; head -c "$SALT_BYTES" /dev/urandom | od -An -tx1 | tr -d ' \n' > "$TMP_SALT" ) \
    || { rm -f "$TMP_SALT"; die "génération du sel échouée — aucun sel écrit."; }
  [ "$(wc -c < "$TMP_SALT")" -eq "$((SALT_BYTES * 2))" ] \
    || { rm -f "$TMP_SALT"; die "sel incomplet ($((SALT_BYTES * 2)) caractères hex attendus) — aucun sel écrit."; }
  chmod 0400 "$TMP_SALT"
  mv "$TMP_SALT" "$S/selfrecover_salt"
  ok "sel généré -> $SKG/selfrecover_salt (À SAUVEGARDER HORS-SITE)"
}

# ---------- 3. Pièces livrées ----------
# Le garde-fou et format-slot.sh AVANT le keyscript : toute image régénérée à partir
# d'ici — par cette installation, ou par une mise à jour de noyau tombée entre deux
# étapes — est jugée, borne keyfile-size comprise. post-update.d et non
# kernel/postinst.d : update-initramfs y passe à CHAQUE régénération. Le script de
# secours est posé avant l'image qui l'embarque : le hook ne peut embarquer que ce
# qui est déjà sur le disque.
#
# Chaque pièce se juge en trois voies (voie_piece). Identique au dépôt : rien.
# Inchangée depuis sa pose : copiée dans les filets, puis remplacée. Retouchée à la
# main : gardée, et l'installation reste INCOMPLÈTE, sauf si l'opérateur la fait
# remplacer (PIECES_RETOUCHEES).
PIECES=(
  "$HERE/format-slot.sh|$S/format-slot.sh|$SKG/format-slot.sh"
  "$HERE/initramfs-post-update-verifie-selfrecover|$GARDE|/etc/initramfs/post-update.d/zz-verifie-selfrecover"
  "$HERE/selfrecover-secours.sh|$S/selfrecover-secours.sh|$SKG/selfrecover-secours.sh"
  "$HERE/initramfs-hook-selfrecover|$HOOK|/etc/initramfs-tools/hooks/selfrecover"
  "$HERE/cle-amorcage.sh|$S/cle-amorcage.sh|$SKG/cle-amorcage.sh"
)
etat_pieces() {
  local p src dst inscrit r
  RAISON=""
  for p in "${PIECES[@]}"; do
    IFS='|' read -r src dst inscrit <<<"$p"
    r="$(reste_piece "$(voie_piece "$src" "$dst" "$inscrit")")"
    [ -z "$r" ] || RAISON="${RAISON:+$RAISON ; }$inscrit : $r"
  done
  [ -z "$RAISON" ] && return 0
  return 1
}
faire_pieces() {
  local p src dst inscrit
  GARDEES=""
  for p in "${PIECES[@]}"; do
    IFS='|' read -r src dst inscrit <<<"$p"
    poser_piece "$src" "$dst" "$inscrit"
  done
  if [ -n "$GARDEES" ]; then LAISSE="retouchée(s) à la main, gardée(s) :$GARDEES"; fi
}

# ---------- 3 bis. Les deux secrets irréversibles sont-ils hors de cette machine ? ----------
# 🔑 Ce contrôle existe parce que la consigne ne suffisait pas. INSTALL.md §4 dit
# depuis toujours qu'une sauvegarde d'en-tête rangée sur le volume chiffré ne sert à
# rien — « au moment où on en a besoin, on ne peut plus la lire ». Le 15/09/2026, une
# machine devenue production publique avait sa SEULE copie d'en-tête à l'intérieur du
# volume qu'elle sert à ouvrir. Un avertissement écrit qui ne déclenche rien ne vaut
# pas mieux qu'un avertissement absent.
#
# ⚠️ Ce qu'un script NE PEUT PAS mesurer, c'est « hors de la machine ». Le contrôle
# (verifie-sauvegardes.sh) porte sur ce qui est mesurable ici : la copie se lit,
# appartient à CE volume, n'est pas périmée, et son support ne descend pas du volume
# qu'on va ouvrir. Emporter la copie hors du bâtiment reste un geste humain (§4).
#
# Il bloque l'étape 4, le premier geste irréversible, tant que son slot reste à
# ajouter. Une fois le slot en place, l'ajout a lui-même périmé la sauvegarde : le
# contrôle ne bloque plus rien, il laisse l'installation INCOMPLÈTE jusqu'à ce que
# la copie soit refaite.
etat_sauvegardes() {
  if [ "${J_ACCEPTE_SANS_SAUVEGARDE:-non}" = oui ]; then
    RAISON="contrôle DÉSARMÉ par J_ACCEPTE_SANS_SAUVEGARDE=oui"; return 0
  fi
  ENTETE_SAUVEGARDE="$ENTETE_SAUVEGARDE" SEL_SAUVEGARDE="$SEL_SAUVEGARDE" VOLUMES_LOCAUX="$DATA_DEV" CRYPTTAB="$CT" \
    bash "$HERE/verifie-sauvegardes.sh" "$ROOT_DEV" "$S" > "$TMP/sauvegardes.txt" 2>&1 \
    && return 0
  RAISON="$(grep -m1 '✗' "$TMP/sauvegardes.txt" | sans_couleur)"
  [ -n "$RAISON" ] || RAISON="voir verifie-sauvegardes.sh"
  return 1
}
faire_sauvegardes() {
  local raison="$RAISON" e=0
  etat_slot "$ROOT_DEV" || e=$?
  sans_couleur < "$TMP/sauvegardes.txt" | sed 's/^/    /' >&2
  if [ "$e" != 0 ]; then
    die "sauvegardes des secrets irréversibles : voir ci-dessus. Le slot n'est pas ajouté : rien d'irréversible n'est fait.
     Corrige, ou assume le risque par J_ACCEPTE_SANS_SAUVEGARDE=oui (le choix est journalisé)."
  fi
  LAISSE="$raison — le slot est en place : refais la copie (INSTALL.md §4), puis relance pour le constater"
}
# Le volume secondaire a son propre en-tête : le perdre perd les données, quelle que
# soit la phrase. Ses deux slots (recover à l'étape 4, fichier-clé à l'étape 7)
# s'ajoutent sous le même contrôle que celui de la racine, jugé avant le premier geste
# irréversible ; une fois son slot recover en place, une copie périmée laisse
# l'installation INCOMPLÈTE sans rien arrêter.
etat_sauvegardes_donnees() {
  if [ "${J_ACCEPTE_SANS_SAUVEGARDE:-non}" = oui ]; then
    RAISON="contrôle DÉSARMÉ par J_ACCEPTE_SANS_SAUVEGARDE=oui"; return 0
  fi
  ENTETE_SAUVEGARDE="$ENTETE_SAUVEGARDE_DONNEES" NOM_ENTETE=ENTETE_SAUVEGARDE_DONNEES SANS_SEL=oui \
    VOLUMES_LOCAUX="$ROOT_DEV" CRYPTTAB="$CT" \
    bash "$HERE/verifie-sauvegardes.sh" "$DATA_DEV" "$S" > "$TMP/sauvegardes-donnees.txt" 2>&1 \
    && return 0
  RAISON="$(grep -m1 '✗' "$TMP/sauvegardes-donnees.txt" | sans_couleur)"
  [ -n "$RAISON" ] || RAISON="voir verifie-sauvegardes.sh"
  return 1
}
faire_sauvegardes_donnees() {
  local raison="$RAISON" e=0
  etat_slot "$DATA_DEV" || e=$?
  sans_couleur < "$TMP/sauvegardes-donnees.txt" | sed 's/^/    /' >&2
  if [ "$e" != 0 ]; then
    die "sauvegarde de l'en-tête de $DATA_DEV : voir ci-dessus. Aucun slot n'est ajouté : rien d'irréversible n'est fait.
     Corrige, ou assume le risque par J_ACCEPTE_SANS_SAUVEGARDE=oui (le choix est journalisé)."
  fi
  LAISSE="$raison — le slot de $DATA_DEV est en place : refais la copie de son en-tête (INSTALL.md §4), puis relance pour le constater"
}

# ---------- 4. Slots recover ----------
# Le marqueur format-slot n'est écrit qu'une fois le slot PROUVÉ ouvrant par le
# dérivateur de l'amorçage (setup-add-selfrecover-slot.sh) : sa ligne vaut preuve
# d'enrôlement. Que le slot ouvre encore aujourd'hui ne se juge qu'avec la phrase.
marqueur_de() {  # le format inscrit pour ce volume, vide s'il n'y en a pas ; 2 si UUID illisible
  local u
  u="$(cryptsetup luksUUID "$1" 2>/dev/null)" && [ -n "$u" ] || return 2
  [ -f "$S/format-slot" ] || return 0
  awk -v u="$u" '$1 == u { f = $2 } END { print f }' "$S/format-slot"
}
# Le keyscript du module est-il nommé par la ligne de la racine dans crypttab ?
ks_actif() {
  case ",$(ligne_crypttab "$ROOT_NAME" | awk '{ print $4 }')," in
    *",keyscript=$KS_INSCRIT,"*) return 0 ;;
  esac
  return 1
}
etat_slot() {
  local f actif depot
  f="$(marqueur_de "$1")" || { RAISON="UUID de $1 illisible"; return 2; }
  case "$f" in
    hex|raw) RAISON="enrôlé en $f"; return 0 ;;
    *[![:space:]]*) RAISON="marqueur illisible pour ce volume : « $f »"; return 2 ;;
  esac
  # Une racine sans marqueur dont le keyscript ACTIF rend un autre format que celui du
  # dépôt : une machine équipée avant le marqueur, dans l'autre format. Y ajouter un slot
  # puis poser le keyscript du dépôt, c'était la migration du §15 sans le redémarrage qui
  # la prouve — sous un verdict TERMINÉ. Elle se fait à la main.
  if [ "$1" = "$ROOT_DEV" ] && [ -e "$S/selfrecover-keyscript.sh" ] && ks_actif; then
    actif="$(bash "$HERE/format-slot.sh" format "$S/selfrecover-keyscript.sh" 2>/dev/null)" \
      || { RAISON="le keyscript actif de la racine ne dit pas quel format il produit, et aucun marqueur ne l'inscrit — INSTALL.md §15, étape 0 bis : inscris le format du slot (format-slot.sh inscrire), puis relance"; return 2; }
    depot="$(bash "$HERE/format-slot.sh" format "$HERE/selfrecover-keyscript.sh")"
    if [ "$actif" != "$depot" ]; then
      RAISON="la racine porte un keyscript actif en $actif et aucun marqueur : une machine équipée avant lui. install.sh ne fait pas la migration vers $depot — INSTALL.md §15 (étape 0 bis : inscris le format, puis suis la migration)"
      return 2
    fi
  fi
  RAISON="aucun slot recover inscrit pour ce volume ($SKG/format-slot)"; return 1
}
faire_slot() {
  confirm "Ajouter le slot recover sur $1 ?"
  if [ "${J_ACCEPTE_SANS_SAUVEGARDE:-non}" = oui ]; then
    # Une alarme sans porte de sortie se contourne en éditant le script, et ce
    # contournement-là ne laisse aucune trace. Celle-ci se nomme et s'inscrit, pour
    # chaque volume qui reçoit un slot sous elle.
    warn "CONTRÔLE DÉSARMÉ par J_ACCEPTE_SANS_SAUVEGARDE=oui ($1)."
    warn "Perdre l'en-tête LUKS (ou le sel, pour la racine) rend ce volume DÉFINITIVEMENT"
    warn "inouvrable, y compris avec la bonne passphrase. Aucune récupération n'existe."
    install -d -m 0755 "$S"
    ajouter_ligne "$S/renoncements.log" "$(date -Is)  install.sh  controle des sauvegardes desarme (J_ACCEPTE_SANS_SAUVEGARDE=oui) : $1"
    ok "choix inscrit dans $SKG/renoncements.log - trace, pas invisible"
  fi
  SKG="$S" SELFRECOVER_SALT="$(cat "$S/selfrecover_salt")" bash "$HERE/setup-add-selfrecover-slot.sh" "$1"
}
etat_slot_racine()   { etat_slot "$ROOT_DEV"; }
faire_slot_racine()  { faire_slot "$ROOT_DEV"; }
etat_slot_donnees()  { etat_slot "$DATA_DEV"; }
faire_slot_donnees() { faire_slot "$DATA_DEV"; }

# ---------- 5. Keyscript, crypttab, borne ----------
# Le keyscript n'est posé qu'APRÈS le slot et son marqueur. Posé avant, une
# installation arrêtée entre les deux laissait un keyscript sans marqueur, que la
# relance refusait ensuite elle-même (le poste, 17/11/2026). Un keyscript que
# crypttab ne nomme pas est orphelin et se reprend ; format-slot.sh ne refuse que
# celui qui est ACTIF sans marqueur. Un keyscript d'un autre format que le slot
# enrôlé rend la machine inamorçable, et seulement au redémarrage suivant :
# format-slot.sh le refuse (tests/test_format_slot.sh).
etat_keyscript() {
  local e=0
  etat_slot "$ROOT_DEV" || e=$?
  if [ "$e" != 0 ]; then RAISON="attend le slot recover de la racine et son marqueur (étape 4)"; return 1; fi
  if ! bash "$HERE/format-slot.sh" verifier "$ROOT_DEV" "$HERE/selfrecover-keyscript.sh" "$S" "$CT" \
       > "$TMP/format.txt" 2>&1; then
    RAISON="$(sans_couleur < "$TMP/format.txt")"; return 2
  fi
  RAISON="$(reste_piece "$(voie_piece "$HERE/selfrecover-keyscript.sh" "$S/selfrecover-keyscript.sh" "$KS_INSCRIT")")"
  [ -z "$RAISON" ] && return 0
  return 1
}
faire_keyscript() {
  GARDEES=""
  poser_piece "$HERE/selfrecover-keyscript.sh" "$S/selfrecover-keyscript.sh" "$KS_INSCRIT"
  [ -n "$GARDEES" ] || return 0
  # Gardé, c'est LUI que crypttab nommera et sur lui que la borne s'alignera : son
  # format se juge contre le slot enrôlé, comme celui du dépôt l'a été plus haut.
  bash "$HERE/format-slot.sh" verifier "$ROOT_DEV" "$S/selfrecover-keyscript.sh" "$S" "$CT" > "$TMP/format-garde.txt" 2>&1 \
    || die "le keyscript retouché et gardé ne va pas avec le slot enrôlé — crypttab n'est pas touchée :
$(sans_couleur < "$TMP/format-garde.txt" | sed 's/^/     /')
     Fais-le remplacer (réponds o, ou PIECES_RETOUCHEES=remplacer), puis relance."
  LAISSE="retouché à la main, gardé"
}

etat_crypttab() {
  local l o
  [ -r "$CT" ] || { RAISON="$CT illisible"; return 2; }
  l="$(ligne_crypttab "$ROOT_NAME")"
  [ -n "$l" ] || { RAISON="aucune ligne $ROOT_NAME dans /etc/crypttab"; return 2; }
  o="$(awk '{ print $4 }' <<<"$l")"
  [ -n "$o" ] || { RAISON="la ligne $ROOT_NAME n'a pas de colonne d'options"; return 2; }
  case ",$o," in
    *",keyscript=$KS_INSCRIT,"*) return 0 ;;
    *,keyscript=*)
      RAISON="la ligne $ROOT_NAME porte un autre keyscript ($(grep -o 'keyscript=[^,]*' <<<"$o")) :
     ce script ne le remplace pas. Retire-le toi-même, puis relance."
      return 2 ;;
  esac
  RAISON="keyscript= absent de la ligne $ROOT_NAME"; return 1
}
faire_crypttab() {
  confirm "Ajouter keyscript=$KS_INSCRIT à la ligne $ROOT_NAME de /etc/crypttab ?"
  copie_datee "$CT" keyscript
  n="$ROOT_NAME" k="$KS_INSCRIT" awk '
    $0 !~ /^[[:space:]]*#/ && $1 == ENVIRON["n"] && !fait { sub(/[ \t]*$/, ",keyscript=" ENVIRON["k"]); fait = 1 }
    { print }' "$CT" > "$TMP/crypttab"
  remplacer "$CT" "$TMP/crypttab" 0644
  ligne_crypttab "$ROOT_NAME" | sed 's/^/    /'
}

# keyfile-size borne la lecture de la clé : un \n final glissé un jour dans le
# keyscript ne changerait plus la clé présentée — sans dispenser du printf '%s'.
# cryptsetup lit EXACTEMENT la borne, donc elle vaut la longueur de la clé du
# keyscript posé, que format-slot.sh tient. Une borne déjà là n'est pas crue sur
# parole : une machine qui vient de migrer de raw à hex (§15) garde sa borne raw, qui
# tronquerait la clé. Mesure : docs/cryptsetup-lecture-cle.md §6.
etat_borne() {
  local rc=0
  [ -e "$S/selfrecover-keyscript.sh" ] || { RAISON="attend le keyscript"; return 1; }
  bash "$HERE/format-slot.sh" borne "$ROOT_NAME" "$S/selfrecover-keyscript.sh" "$CT" > "$TMP/borne.txt" 2>&1 || rc=$?
  case "$rc" in
    0) return 0 ;;
    3) if renonce borne-keyfile-size-laissee-absente; then
         RAISON="absente, laissée par choix (inscrit dans renoncements.log)"; return 0
       fi
       RAISON="absente : la clé ouvre, sans la ceinture contre un \\n final"; return 1 ;;
    1) RAISON="$(sans_couleur < "$TMP/borne.txt")"; return 1 ;;
    *) RAISON="$(sans_couleur < "$TMP/borne.txt")"; return 2 ;;
  esac
}
faire_borne() {
  local rc=0 taille ks="$S/selfrecover-keyscript.sh"
  bash "$HERE/format-slot.sh" borne "$ROOT_NAME" "$ks" "$CT" >/dev/null 2>&1 || rc=$?
  taille="$(bash "$HERE/format-slot.sh" taille "$ks")"
  case "$rc" in
    3)
      # Absente : la clé ouvre, il ne manque que la ceinture contre un \n final.
      if ! demander "Ajouter keyfile-size=$taille sur la ligne $ROOT_NAME (longueur de la clé du keyscript) ?"; then
        renoncer borne-keyfile-size-laissee-absente
        warn "borne absente laissée sur $ROOT_NAME, choix inscrit : la clé ouvre, sans la ceinture contre un \\n final."
        return 0
      fi ;;
    1)
      # Différente : la prochaine image tronquerait la clé.
      [ "${BORNE_ACCORDEE:-}" = oui ] \
        || demander "Corriger keyfile-size en $taille sur la ligne $ROOT_NAME (longueur de la clé du keyscript) ?" \
        || die "Borne NON alignée sur $ROOT_NAME : la prochaine image n'ouvrira pas la racine par la
     passphrase Recover, et le garde-fou refusera chaque image tant que la borne reste
     fausse. Correction : bash '$HERE/format-slot.sh' borne $ROOT_NAME $KS_INSCRIT /etc/crypttab --ecrire" ;;
  esac
  bash "$HERE/format-slot.sh" borne "$ROOT_NAME" "$ks" "$CT" --ecrire \
    || die "borne non posée sur $ROOT_NAME : voir ci-dessus."
  COPIES+=("/etc/crypttab.avant-borne.* (format-slot.sh)")
}

# ---------- 6. Accès distant au boot (dropbear) + délai d'attente ----------
# Une adresse déjà choisie (IP fixe, interface nommée) est gardée : la remplacer par
# dhcp rendait la machine injoignable à l'adresse que l'opérateur connaît.
# Le démarrage source initramfs.conf puis chaque fichier de conf.d/ : la dernière
# affectation d'IP gagne, guillemets ôtés. C'est elle qui se juge, pas la première.
FICHIERS_IP=()
fichiers_ip() {
  local f
  FICHIERS_IP=("$ITC/initramfs.conf")
  # Ceux que mkinitramfs met dans l'image (maybe_add_conf), par son filtre : un nom fait
  # de lettres (au sens de la locale), de chiffres, de « . _ - », qui commence par une
  # lettre ou un chiffre, sans « .dpkg- » — un .dpkg-old n'est jamais lu au démarrage.
  local n
  for f in "$ITC"/conf.d/*; do
    [ -f "$f" ] || continue
    n="${f##*/}"
    if [[ $n =~ ^[[:alnum:]][[:alnum:]._-]*$ ]] && [[ $n != *.dpkg-* ]]; then FICHIERS_IP+=("$f"); fi
  done
}
etat_ip() {
  local v
  [ -f "$ITC/initramfs.conf" ] || { RAISON="/etc/initramfs-tools/initramfs.conf absent (initramfs-tools ?)"; return 2; }
  fichiers_ip
  v="$(valeur_effective IP "${FICHIERS_IP[@]}")" \
    || { RAISON="aucune ligne IP= : le réseau ne se lève pas au démarrage"; return 1; }
  case "$v" in
    none|off|"") RAISON="IP=$v (la dernière affectation, celle que lit le démarrage) : le réseau ne se lève pas, dropbear serait injoignable. Ligne gardée — corrige-la toi-même."; return 1 ;;
  esac
  RAISON="IP=$v, gardée"; return 0
}
faire_ip() {
  fichiers_ip
  if valeur_effective IP "${FICHIERS_IP[@]}" >/dev/null; then LAISSE="$RAISON"; return 0; fi
  copie_datee "$ITC/initramfs.conf" ip
  ajouter_ligne "$ITC/initramfs.conf" 'IP=dhcp'
}

etat_module() {
  grep -qx -- "$NET_MODULE" "$ITC/modules" 2>/dev/null && return 0
  RAISON="$NET_MODULE absent de /etc/initramfs-tools/modules"; return 1
}
faire_module() {
  if [ -e "$ITC/modules" ]; then copie_datee "$ITC/modules" module; fi
  ajouter_ligne "$ITC/modules" "$NET_MODULE"
}

# Le fichier que l'étape doit laisser (cle-amorcage.sh fusionner, qui sait où mettre
# l'espace) : chaque ligne en place gardée, la clé de SSH_PUBKEY ajoutée si elle
# manque. Shell fermé : chaque clé sans command= reçoit celui du script de secours —
# une seule clé sans lui rend un shell à qui la détient.
cle_voulue() {
  local options=()
  if [ "$REP_SHELL" = ferme ]; then options=("$SR_OPTS"); fi
  bash "$HERE/cle-amorcage.sh" fusionner "$AK" "$SSH_PUBKEY" "${options[@]}" > "$TMP/ak.voulu" 2> "$TMP/ak.bilan"
}
# Shell fermé : chaque clé est bornée sur le script de secours. Une clé bornée sur une
# autre commande (cryptroot-unlock, /bin/sh) n'est pas réécrite : elle se signale, et
# l'opérateur peut la garder par un choix inscrit, une ligne par clé.
# Le choix inscrit vaut pour la clé ET sa commande : une commande changée depuis
# (cryptroot-unlock devenu /bin/sh) se redemande.
choix_ailleurs() { printf 'cle-bornee-ailleurs:%s:%s' "$1" "$(printf '%s' "$2" | sha256sum | cut -c1-16)"; }
ailleurs_non_inscrites() {  # sur la sortie : empreinte<TAB>commande, pour chaque clé non inscrite
  local e c
  [ "$REP_SHELL" = ferme ] || return 0
  bash "$HERE/cle-amorcage.sh" bornees-ailleurs "$TMP/ak.voulu" "$SR_OPTS" 2>/dev/null \
    | while IFS=$'\t' read -r e c; do
        renonce "$(choix_ailleurs "$e" "$c")" || printf '%s\t%s\n' "$e" "$c"
      done
}
etat_cle() {
  local ailleurs n
  [ -n "$REP_SHELL" ] || { RAISON="le choix du shell d'amorçage n'est pas fait (SHELL_AMORCAGE=ferme|ouvert)"; return 1; }
  cle_voulue || { RAISON="$(sans_couleur < "$TMP/ak.bilan")"; return 2; }
  # Le juge relit le fichier comme le geste le relira : une ligne illisible gardée
  # telle quelle ne se dit pas « en place » pour être refusée au moment d'écrire.
  if ! bash "$HERE/cle-amorcage.sh" verifier "$TMP/ak.voulu" > "$TMP/ak.relu" 2>&1; then
    RAISON="$(sans_couleur < "$TMP/ak.relu" | sed "s|$TMP/ak.voulu|/etc/dropbear/initramfs/authorized_keys|g") — corrige authorized_keys toi-même, puis relance"; return 2
  fi
  [ -e "$AK" ] || { RAISON="absente"; return 1; }
  cmp -s "$TMP/ak.voulu" "$AK" || { RAISON="à compléter : $(cat "$TMP/ak.bilan") (shell $REP_SHELL)"; return 1; }
  case "$REP_SHELL:$(dernier_choix_shell)" in
    ouvert:shell-amorcage-laisse-ouvert|ferme:shell-amorcage-ferme) ;;
    ouvert:*) RAISON="shell laissé ouvert sans que le choix soit inscrit"; return 1 ;;
    ferme:*)  RAISON="shell fermé, mais le journal ne l'inscrit pas (un « laissé ouvert » plus ancien y fait encore foi)"; return 1 ;;
  esac
  ailleurs="$(ailleurs_non_inscrites)"
  if [ -n "$ailleurs" ]; then
    RAISON="clé(s) bornée(s) sur une autre commande que le secours : $(cut -f2 <<<"$ailleurs" | paste -sd, -)"; return 1
  fi
  if [ "$REP_SHELL" = ferme ]; then
    n="$(bash "$HERE/cle-amorcage.sh" bornees-ailleurs "$TMP/ak.voulu" "$SR_OPTS" 2>/dev/null | grep -c . || true)"
    RAISON="shell d'amorçage FERMÉ"
    [ "${n:-0}" = 0 ] || RAISON="$RAISON, sauf $n clé(s) bornée(s) sur une autre commande et gardée(s) par choix inscrit"
  else
    RAISON="shell d'amorçage LAISSÉ OUVERT (choix inscrit)"
  fi
  return 0
}
faire_cle() {
  local bornees=() k
  install -d -m 0755 "$DBI"
  # ⚠️ PAS de no-pty dans les options : `command=` suffit à interdire le shell
  # (dropbear exécute cette commande et ignore ce que le client demande), tandis que
  # sans PTY, `stty -echo` ne coupe rien et la passphrase native s'afficherait EN
  # CLAIR à la saisie. L'option qui ressemble à un durcissement ferait ici une fuite.
  #
  # Contre-témoin AVANT de remplacer : chaque clé de SSH_PUBKEY présente, chaque
  # ligne relue comme le serveur SSH la lira, et, shell fermé, aucune clé sans
  # command=. Un fichier tronqué ou illisible rendrait la machine injoignable au
  # prochain démarrage, et on ne le verrait qu'à ce moment-là.
  while read -r _ k; do
    grep -qF -- "$k" "$TMP/ak.voulu" \
      || die "la clé ${k:0:30}… de $SSH_PUBKEY manque au fichier fusionné — fichier laissé intact."
  done < <(grep -oE '(ssh|ecdsa|sk)-[^[:space:]]+[[:space:]]+[A-Za-z0-9+/]+={0,3}' "$SSH_PUBKEY")
  if [ "$REP_SHELL" = ferme ]; then bornees=(--toutes-bornees); fi
  bash "$HERE/cle-amorcage.sh" verifier "$TMP/ak.voulu" "${bornees[@]}" \
    || die "clé d'amorçage refusée après la fusion — fichier laissé intact."
  if ! cmp -s "$TMP/ak.voulu" "$AK" 2>/dev/null; then
    if [ -e "$AK" ]; then copie_datee "$AK" cle; fi
    remplacer "$AK" "$TMP/ak.voulu" 0600
    ok "clé d'amorçage : $(cat "$TMP/ak.bilan"), les autres lignes gardées"
  fi
  if [ "$REP_SHELL" = ferme ]; then
    inscrire_choix_shell ferme
    local e c gardees=""
    # La liste arrive par le descripteur 3 : la question lit l'entrée standard.
    while IFS=$'\t' read -r e c <&3; do
      [ -n "$e" ] || continue
      if demander "La clé $e est bornée sur « $c », pas sur le script de secours. La garder telle quelle (choix inscrit) ?"; then
        renoncer "$(choix_ailleurs "$e" "$c")"
      else
        gardees="$gardees $e"
      fi
    done 3<<<"$(ailleurs_non_inscrites)"
    if [ -n "$gardees" ]; then
      LAISSE="clé(s) bornée(s) sur une autre commande, non inscrites :$gardees — borne-les sur le secours, ou garde-les par la question"
    else
      ok "shell d'amorçage FERMÉ — chaque clé bornée sur selfrecover-secours.sh, ou sur une commande gardée par choix inscrit"
      ok "les deux passphrases restent utilisables à distance (menu à la connexion)"
    fi
  else
    inscrire_choix_shell laisse-ouvert
    warn "shell d'amorçage LAISSÉ OUVERT — choix de l'opérateur, inscrit au journal"
    warn "qui détient cette clé peut modifier /boot et capturer la passphrase"
  fi
}

# La copie de la clé d'amorçage, que la relance reprend sans relire de fichier extérieur.
etat_cle_copie() {
  if [ -s "$COPIE_CLE" ] && { [ "$SSH_PUBKEY" -ef "$COPIE_CLE" ] || cmp -s "$SSH_PUBKEY" "$COPIE_CLE"; }; then return 0; fi
  RAISON="$SKG/cle-amorcage.pub absente, ou différente de SSH_PUBKEY"; return 1
}
faire_cle_copie() {
  install -d -m 0755 "$S"
  if [ -e "$COPIE_CLE" ]; then copie_datee "$COPIE_CLE" cle; fi
  remplacer "$COPIE_CLE" "$SSH_PUBKEY" 0600
}

# Seule la ligne DROPBEAR_OPTIONS est la nôtre ; le reste du fichier est gardé. Le
# fichier est sourcé au démarrage : c'est la DERNIÈRE affectation qui se juge, une ligne
# plus bas que la nôtre la remplacerait.
DB_VALEUR="-p $DROPBEAR_PORT -s -j -k -I 300"
DB_OPTIONS="DROPBEAR_OPTIONS=\"$DB_VALEUR\""
etat_dropbear_conf() {
  local v
  v="$(valeur_effective DROPBEAR_OPTIONS "$DBI/dropbear.conf")" \
    || { RAISON="$DB_OPTIONS absent de /etc/dropbear/initramfs/dropbear.conf"; return 1; }
  [ "$v" = "$DB_VALEUR" ] && return 0
  RAISON="DROPBEAR_OPTIONS vaut « $v » au démarrage (la dernière affectation), et non « $DB_VALEUR »"; return 1
}
faire_dropbear_conf() {
  install -d -m 0755 "$DBI"
  if [ -e "$DBI/dropbear.conf" ]; then
    copie_datee "$DBI/dropbear.conf" options
    l="$DB_OPTIONS" awk '/^[[:space:]]*(export[[:space:]]+)?DROPBEAR_OPTIONS=/ { if (!fait) print ENVIRON["l"]; fait = 1; next }
      { print } END { if (!fait) print ENVIRON["l"] }' "$DBI/dropbear.conf" > "$TMP/dropbear.conf"
  else
    printf '%s\n' "$DB_OPTIONS" > "$TMP/dropbear.conf"
  fi
  remplacer "$DBI/dropbear.conf" "$TMP/dropbear.conf" 0644
}

# --- rien ne disait QUELLE passphrase l'invite attend ---
# Le keyscript pose « Passphrase Recover-LUKS (nom) : » sur /dev/console, que
# personne ne voit sur une machine sans écran. Par dropbear, cryptroot-unlock
# affiche sa propre invite générique « Please unlock disk … » : l'opérateur doit
# DEVINER laquelle des deux phrases taper, et un essai raté ressemble à une
# panne du module — alors que c'est une question d'étiquette.
#
# ⚠️ /usr/share/initramfs-tools/hooks/cryptroot-unlock REMPLACE le message par
# défaut quand ce fichier existe — c'est un if/else, pas un ajout (vérifié sur
# Debian 13 le 15/09). Ce message doit donc redire `cryptroot-unlock`, faute de
# quoi on gagnerait une précision en perdant l'instruction.
motd_voulu() {
  local filet
  if [ "$REP_SHELL" = ferme ]; then
    filet="  Filet : au menu, choisir 2 pour la passphrase LUKS NATIVE."
  else
    filet="  Filet : le slot natif est conservé et ouvre toujours le volume.
    cryptsetup open $ROOT_DEV $ROOT_NAME"
  fi
  cat > "$TMP/motd" <<MOTD

  SelfRecover-LUKS — ce disque attend la passphrase RECOVER.

  Pour ouvrir la racine (et les autres volumes) :  cryptroot-unlock
  À l'invite, saisis la passphrase RECOVER, pas la passphrase native du disque.

$filet

MOTD
}
etat_motd() {
  [ -n "$REP_SHELL" ] || { RAISON="attend le choix du shell d'amorçage"; return 1; }
  motd_voulu
  cmp -s "$TMP/motd" "$ITC/etc/motd" 2>/dev/null && return 0
  RAISON="absent ou différent"; return 1
}
faire_motd() {
  install -d -m 0755 "$ITC/etc"
  [ -e "$ITC/etc/motd" ] && copie_datee "$ITC/etc/motd" motd
  remplacer "$ITC/etc/motd" "$TMP/motd" 0644
  ok "message d'amorçage posé : il nomme la phrase attendue et redit cryptroot-unlock"
}

# --- rootdelay : le fichier qui porte les paramètres du noyau dépend de l'amorceur ---
#
# Ce bloc a d'abord supposé GRUB. Un RPi4 n'a ni /etc/default/grub ni update-grub :
# l'installation mourait là, après l'ajout du slot et la réécriture de crypttab —
# et ce rootdelay est justement ce qui laisse au réseau le temps de se lever, sur la
# seule voie d'entrée d'une machine sans écran.
PORTEUR=""
porteur_rootdelay() {
  if [ -f "$RACINE/etc/default/grub" ] && command -v update-grub >/dev/null; then PORTEUR=grub
  elif [ -f "$RACINE/boot/firmware/cmdline.txt" ]; then PORTEUR=rpi
  else PORTEUR=""; fi
}
etat_rootdelay() {
  local g="$RACINE/etc/default/grub" cfg="$RACINE/boot/grub/grub.cfg" rxc="$RACINE/etc/default/raspi-extra-cmdline"
  porteur_rootdelay
  case "$PORTEUR" in
    grub)
      # Ce qui se juge, c'est la ligne du noyau que GRUB rendra : la première entrée de
      # grub.cfg. Un fichier de /etc/default/grub.d/, lu après, peut redéfinir la ligne :
      # alors l'écrire dans /etc/default/grub ne servirait à rien, et cela se dit avant
      # tout geste.
      grubd=(); for f in "$RACINE"/etc/default/grub.d/*.cfg; do if [ -f "$f" ]; then grubd+=("$f"); fi; done
      if [ ${#grubd[@]} -gt 0 ] && valeur_effective GRUB_CMDLINE_LINUX_DEFAULT "${grubd[@]}" >/dev/null \
         && ! grep -qw "rootdelay=$ROOTDELAY" <<<"$(valeur_effective GRUB_CMDLINE_LINUX_DEFAULT "${grubd[@]}")"; then
        RAISON="un fichier de /etc/default/grub.d/ redéfinit GRUB_CMDLINE_LINUX_DEFAULT sans rootdelay=$ROOTDELAY :
     ce que ce script écrirait dans /etc/default/grub n'arriverait pas sur la ligne du noyau. Pose rootdelay=$ROOTDELAY dans ce fichier, puis relance."
        return 2
      fi
      grep -qw "rootdelay=$ROOTDELAY" <<<"$(valeur_effective GRUB_CMDLINE_LINUX_DEFAULT "$g") $(valeur_effective GRUB_CMDLINE_LINUX "$g")" \
        || { RAISON="rootdelay=$ROOTDELAY absent de GRUB_CMDLINE_LINUX_DEFAULT dans /etc/default/grub"; return 1; }
      { [ -f "$cfg" ] && ! [ "$g" -nt "$cfg" ]; } \
        || { RAISON="/etc/default/grub est plus récent que grub.cfg : update-grub reste à lancer"; return 1; }
      grep -qw "rootdelay=$ROOTDELAY" <<<"$(awk '$1 == "linux" { print; exit }' "$cfg")" \
        || { RAISON="rootdelay=$ROOTDELAY est dans /etc/default/grub mais pas sur la ligne du noyau de grub.cfg :
     un fichier de /etc/default/grub.d/ redéfinit-il GRUB_CMDLINE_LINUX_DEFAULT ? Pose rootdelay=$ROOTDELAY là, puis update-grub."; return 2; }
      RAISON="rootdelay=$ROOTDELAY sur la ligne du noyau de grub.cfg"; return 0 ;;
    rpi)
      grep -qw "rootdelay=$ROOTDELAY" "$rxc" 2>/dev/null \
        || { RAISON="rootdelay=$ROOTDELAY absent de /etc/default/raspi-extra-cmdline"; return 1; }
      RAISON="rootdelay=$ROOTDELAY dans raspi-extra-cmdline ; son effet se mesure après la régénération"; return 0 ;;
  esac
  if grep -qw "rootdelay=$ROOTDELAY" "$RACINE/proc/cmdline" 2>/dev/null; then
    RAISON="rootdelay=$ROOTDELAY sur la ligne de commande du noyau en marche"; return 0
  fi
  RAISON="aucun porteur de paramètres noyau reconnu : ni /etc/default/grub avec update-grub, ni /boot/firmware/cmdline.txt.
     Pose rootdelay=$ROOTDELAY toi-même dans la ligne de commande du noyau de cet amorceur,
     redémarre, puis relance ce script : il lit la ligne du noyau en marche (/proc/cmdline).
     Sans ce délai, dropbear peut démarrer avant que le réseau soit levé : la machine
     resterait injoignable au boot, et c'est la seule voie d'entrée sans écran."
  return 2
}
faire_rootdelay() {
  local g="$RACINE/etc/default/grub" rxc="$RACINE/etc/default/raspi-extra-cmdline" sortie extra
  if [ "$PORTEUR" = grub ]; then
    # La valeur effective, pas un mot du fichier : un rootdelay= dans un commentaire
    # ne compte pas.
    if ! grep -qw "rootdelay=$ROOTDELAY" <<<"$(valeur_effective GRUB_CMDLINE_LINUX_DEFAULT "$g")"; then
      copie_datee "$g" rootdelay
      if grep -qE '(^|[[:space:]])rootdelay=' <<<"$(valeur_effective GRUB_CMDLINE_LINUX_DEFAULT "$g")"; then
        sed -i "/^[[:space:]]*#/! s/rootdelay=[0-9]*/rootdelay=$ROOTDELAY/g" "$g"
      elif grep -q '^GRUB_CMDLINE_LINUX_DEFAULT="[^"]*"$' "$g"; then
        sed -i "s/^GRUB_CMDLINE_LINUX_DEFAULT=\"\(.*\)\"\$/GRUB_CMDLINE_LINUX_DEFAULT=\"\1 rootdelay=$ROOTDELAY\"/" "$g"
      else
        # Une ligne en retrait, exportée, à commentaire de fin, ou absente : une
        # affectation de plus, qui REPREND la valeur d'avant — en poser une neuve
        # effacerait les paramètres de l'opérateur (console=, nomodeset).
        ajouter_ligne "$g" "GRUB_CMDLINE_LINUX_DEFAULT=\"\$GRUB_CMDLINE_LINUX_DEFAULT rootdelay=$ROOTDELAY\""
      fi
    fi
    # `update-grub >/dev/null 2>&1 && ok` fait sortir le script sans un mot sous
    # set -e. La sortie de grub est donc capturée et rendue à l'écran avant d'arrêter.
    if ! sortie="$(update-grub 2>&1)"; then
      printf '%s\n' "$sortie" >&2
      die "update-grub a échoué — rootdelay écrit dans /etc/default/grub mais pas appliqué."
    fi
    ok "rootdelay=$ROOTDELAY appliqué (GRUB)"
  else
    # Parcours Raspberry Pi.
    # ⚠️ NE PAS écrire dans /boot/firmware/cmdline.txt : il est RÉGÉNÉRÉ par
    # raspi-firmware à chaque mise à jour de noyau et à chaque update-initramfs
    # (/etc/kernel/postinst.d/z50-raspi-firmware). Une modification à la main y
    # tient jusqu'au prochain noyau, puis disparaît — sans un mot, sur la seule
    # voie d'entrée d'une machine sans écran.
    # La source durable est documentée par le paquet lui-même, dans
    # /etc/default/raspi-firmware : « To pass extra arbitrary parameters to the
    # kernel at boot, you can specify them in /etc/default/raspi-extra-cmdline.
    # Keep in mind they should be all in a single line, no comments! »
    if [ -f "$rxc" ]; then copie_datee "$rxc" rootdelay; fi
    if [ -f "$rxc" ] && grep -q 'rootdelay=' "$rxc"; then
      sed -i "s/rootdelay=[0-9]*/rootdelay=$ROOTDELAY/g" "$rxc"
    else
      extra=""
      [ -f "$rxc" ] && extra="$(tr -d '\n' < "$rxc")"
      printf '%s rootdelay=%s\n' "$extra" "$ROOTDELAY" | sed 's/^[[:space:]]*//' > "$TMP/rxc"
      remplacer "$rxc" "$TMP/rxc" 0644
    fi
    ok "rootdelay=$ROOTDELAY écrit dans /etc/default/raspi-extra-cmdline (source durable du cmdline RPi)"
    warn "il ne sera EFFECTIF qu'après la régénération de l'étape 8 — vérifiée là-bas."
  fi
}

# ---------- 7. Volume secondaire : fichier-clé (cascade auto, post-pivot) ----------
# Un fichier-clé présent n'est dit en place que s'il OUVRE le volume.
etat_fichier_cle() {
  [ -s "$KF_ECRIT" ] || { RAISON="$KF absent"; return 1; }
  cryptsetup open --test-passphrase --key-file "$KF_ECRIT" "$DATA_DEV" >/dev/null 2>&1 \
    || { RAISON="$KF n'ouvre pas $DATA_DEV"; return 1; }
  return 0
}
# Un slot ne s'ajoute que si l'essai répond « mauvaise clé » (code 2 de cryptsetup) :
# tout autre refus ajoutait un slot de plus à chaque relance.
faire_fichier_cle() {
  local rc=0
  if [ -s "$KF_ECRIT" ]; then
    cryptsetup open --test-passphrase --key-file "$KF_ECRIT" "$DATA_DEV" >/dev/null 2>&1 || rc=$?
    case "$rc" in
      0) return 0 ;;
      2) ;;
      *) die "cryptsetup refuse d'éprouver $KF sur $DATA_DEV (code $rc) pour une autre raison qu'une mauvaise clé : aucun slot n'est ajouté." ;;
    esac
  fi
  confirm "Ajouter $KF comme slot sur $DATA_DEV (passphrase existante demandée) ?"
  install -d -m 0700 "$(dirname "$KF_ECRIT")"
  if [ ! -s "$KF_ECRIT" ]; then
    ( umask 077; dd if=/dev/urandom of="$KF_ECRIT.nouveau" bs=4096 count=1 status=none ) \
      || die "fichier-clé non généré."
    chmod 0400 "$KF_ECRIT.nouveau"
    mv "$KF_ECRIT.nouveau" "$KF_ECRIT"
  fi
  cryptsetup luksAddKey "$DATA_DEV" "$KF_ECRIT"
}

# Une ligne déjà là et différente n'est jamais réécrite : elle est signalée.
etat_crypttab_donnees() {
  local l src cle u
  l="$(ligne_crypttab "$DATA_NAME")"
  [ -n "$l" ] || { RAISON="aucune ligne $DATA_NAME dans /etc/crypttab"; return 1; }
  read -r _ src cle _ <<<"$l"
  u="$(cryptsetup luksUUID "$DATA_DEV" 2>/dev/null)"
  if [ "$cle" = "$KF" ] && { [ "$src" = "UUID=$u" ] || [ "$(readlink -f "$src")" = "$(readlink -f "$DATA_DEV")" ]; }; then
    return 0
  fi
  RAISON="la ligne $DATA_NAME existe et diffère (source $src, clé $cle ; attendu UUID=$u $KF) :
     elle n'est pas réécrite. Corrige-la toi-même, puis relance."
  return 1
}
faire_crypttab_donnees() {
  local u
  if [ -n "$(ligne_crypttab "$DATA_NAME")" ]; then LAISSE="$RAISON"; return 0; fi
  # Lu avant d'écrire : une ligne posée avec un UUID vide ne serait plus jamais corrigée.
  u="$(cryptsetup luksUUID "$DATA_DEV" 2>/dev/null)" && [ -n "$u" ] \
    || die "UUID de $DATA_DEV illisible : la ligne $DATA_NAME n'est pas écrite."
  copie_datee "$CT" donnees
  ajouter_ligne "$CT" "$DATA_NAME UUID=$u $KF luks,nofail"
}

etat_fstab_donnees() {
  local l
  l="$(d="/dev/mapper/$DATA_NAME" m="$DATA_MOUNT" awk '$0 !~ /^[[:space:]]*#/ && ($1 == ENVIRON["d"] || $2 == ENVIRON["m"]) { print; exit }' "$FT" 2>/dev/null)"
  [ -n "$l" ] || { RAISON="aucune ligne de montage pour /dev/mapper/$DATA_NAME ni pour $DATA_MOUNT"; return 1; }
  read -r src pt _ <<<"$l"
  if [ "$src" = "/dev/mapper/$DATA_NAME" ] && [ "$pt" = "$DATA_MOUNT" ]; then return 0; fi
  RAISON="la ligne « $src $pt » de /etc/fstab ne monte pas /dev/mapper/$DATA_NAME sur $DATA_MOUNT :
     elle n'est pas réécrite. Corrige-la toi-même, puis relance."
  return 1
}
faire_fstab_donnees() {
  local l
  l="$(d="/dev/mapper/$DATA_NAME" m="$DATA_MOUNT" awk '$0 !~ /^[[:space:]]*#/ && ($1 == ENVIRON["d"] || $2 == ENVIRON["m"]) { print; exit }' "$FT" 2>/dev/null)"
  if [ -n "$l" ]; then LAISSE="$RAISON"; return 0; fi
  copie_datee "$FT" donnees
  ajouter_ligne "$FT" "/dev/mapper/$DATA_NAME $DATA_MOUNT ext4 defaults,nofail 0 2"
  warn "fstab : ext4 supposé pour /dev/mapper/$DATA_NAME — corrige le type s'il diffère (nofail : pas bloquant)."
}

# ---------- 8. Images d'amorçage ----------
# L'amorceur peut démarrer sur chaque noyau installé, pas seulement sur celui qui
# tourne : une image d'un noyau installé sans le hook n'aurait aucune pièce. Sont
# jugées l'image du noyau en marche et chaque image de /boot dont le noyau a ses
# modules ; une sauvegarde (.bak, .dpkg-*) n'est jamais une cible.
KR="$(uname -r)"
VERSIONS="$KR"
for _i in "$RACINE"/boot/initrd.img-*; do
  [ -f "$_i" ] || continue
  _v="${_i##*/initrd.img-}"
  case "$_v" in *.bak*|*.dpkg-*|*.old|*~) continue ;; esac
  [ -d "$RACINE/lib/modules/$_v" ] || continue
  case " $VERSIONS " in *" $_v "*) ;; *) VERSIONS="$VERSIONS $_v" ;; esac
done
MOTIFS="selfrecover-keyscript selfrecover_derive_c selfrecover_salt libargon2 libgcc usr/sbin/cryptsetup"
# Le script de secours n'a de sens que comme command= de la clé dropbear : sans lui
# dans une image qui embarque dropbear, cette clé ne rendrait plus rien et la machine
# serait injoignable au démarrage. Le hook post-update l'exige de la même façon.
[ "$DROPBEAR" = oui ] && MOTIFS="$MOTIFS sbin/dropbear selfkeyguard/selfrecover-secours"
# Ce que l'image embarque : un seul de ces fichiers plus récent qu'elle, et elle est
# à régénérer. Les dates ne suffisent pas (horloge reculée, chmod seul) : le
# garde-fou compare le contenu des pièces, du port de dropbear, d'IP= (initramfs.conf
# et conf.d/) et des modules ; et ce passage régénère toute image dont une entrée a
# changé depuis son début. Le message d'amorçage et raspi-extra-cmdline ne se jugent
# qu'à leur date — rootdelay, lui, se lit à l'arrivée dans cmdline.txt.
# entrees_image pose ENTREES_IMAGE à chaque appel : un fichier de conf.d ajouté ou
# retiré pendant le passage change la liste, donc l'empreinte.
entrees_image() {
  fichiers_ip
  ENTREES_IMAGE=("$CT" "$S/selfrecover-keyscript.sh" "$S/selfrecover_derive_c" "$S/selfrecover_salt"
    "$S/selfrecover-secours.sh" "$HOOK" "$AK" "$DBI/dropbear.conf" "${FICHIERS_IP[@]}"
    "$ITC/modules" "$ITC/etc/motd" "$RACINE/etc/default/raspi-extra-cmdline")
}
contenu_entrees() {
  local f
  entrees_image
  for f in "${ENTREES_IMAGE[@]}"; do
    if [ -e "$f" ]; then printf '%s %s\n' "$(sha256sum < "$f" | cut -c1-64)" "$f"; else printf 'absent %s\n' "$f"; fi
  done | sha256sum | cut -c1-64
}
ENTREES_AU_DEBUT="$(contenu_entrees)"
declare -A ENTREES_A_LA_GENERATION=()
# juge_image <version> : pose RAISON ; 0 si l'image est à jour et que le garde-fou
# l'accepte. Le garde-fou est consulté comme juge (il n'écrit rien) : c'est lui qui
# voit ce que la liste des pièces ne dit pas — le contenu de chaque pièce contre le
# disque, le sel, la borne, la clé d'amorçage embarquée, et l'image que l'amorceur
# charge vraiment (Raspberry Pi). Sans lui, une relance disait TERMINÉ sur l'image
# qu'il venait de refuser. C'est celui du dépôt, avec les outils du dépôt : celui
# qu'une version antérieure a posé ne connaît pas le mode juge, et consignerait
# l'empreinte de l'image à chaque --verifier — celle-là même qui témoigne d'une
# altération de /boot.
juge_image() {
  local v="$1" img="$RACINE/boot/initrd.img-$1" f contenu m manquent="" rc=0
  [ -f "$img" ] || { RAISON="initrd.img-$v absente"; return 1; }
  if [ "$(contenu_entrees)" != "${ENTREES_A_LA_GENERATION[$v]:-$ENTREES_AU_DEBUT}" ]; then
    RAISON="une entrée de l'image a changé pendant ce passage : à régénérer"; return 1
  fi
  entrees_image
  for f in "${ENTREES_IMAGE[@]}"; do
    if [ -e "$f" ] && [ "$f" -nt "$img" ]; then RAISON="plus ancienne que ${f#"$RACINE"} : à régénérer"; return 1; fi
  done
  contenu="$(lsinitramfs "$img" 2>/dev/null)" || { RAISON="lsinitramfs ne la lit pas"; return 1; }
  # Chaque pièce se juge seule : une seule présente ne dit rien des autres. Un
  # here-string et non un tube : sous pipefail, `grep -q` qui sort au premier motif
  # fait échouer l'écrivain, et la pièce présente se lisait absente.
  for m in $MOTIFS; do
    grep -q -- "$m" <<<"$contenu" || manquent="$manquent $m"
  done
  [ -z "$manquent" ] || { RAISON="pièces absentes de l'image :$manquent — NE PAS redémarrer avant de comprendre"; return 1; }
  SKG="$S" CRYPTTAB="$CT" FW="$RACINE/boot/firmware" AK="$AK" ITC="$ITC" \
    ITC_USR="$RACINE/usr/share/initramfs-tools" SELFRECOVER_GARDE_JUGE=oui \
    SELFRECOVER_JUGE_OUTILS="$HERE" sh "$HERE/initramfs-post-update-verifie-selfrecover" "$v" "$img" \
    > "$TMP/garde.txt" 2>&1 || rc=$?
  case "$rc" in
    0) return 0 ;;
    3) RAISON="NON JUGÉE : le garde-fou n'a pas pu la comparer au disque — $(grep 'NON VERIFIE' "$TMP/garde.txt" \
         | sed 's/^ *//' | paste -sd' ' | cut -c1-500)"
       return 3 ;;
    *) RAISON="le garde-fou la refuse — $(awk '/Image concernee/ { f = 1; next } /Le keyscript est actif/ { f = 0 } f && NF' "$TMP/garde.txt" \
         | sed 's/^ *//' | paste -sd' ' | cut -c1-500)" ;;
  esac
  return 1
}
rootdelay_manque() {
  porteur_rootdelay
  [ "$DROPBEAR" = oui ] && [ "$PORTEUR" = rpi ] \
    && ! grep -qw "rootdelay=$ROOTDELAY" "$RACINE/boot/firmware/cmdline.txt"
}
etat_image() {
  local v reste=""
  for v in $VERSIONS; do
    RAISON=""
    juge_image "$v" || reste="$reste ; $v : $RAISON"
  done
  # Parcours RPi : le rootdelay se mesure À L'ARRIVÉE, dans le fichier que
  # l'amorceur lit réellement — pas dans celui qu'on a écrit.
  if rootdelay_manque; then
    reste="$reste ; rootdelay=$ROOTDELAY absent de /boot/firmware/cmdline.txt après régénération. NE REDÉMARRE PAS :
     dropbear peut démarrer avant que le réseau soit levé, seule voie d'entrée sans écran."
  fi
  if [ -z "$reste" ]; then RAISON="à jour, garde-fou d'accord ($VERSIONS)"; return 0; fi
  RAISON="${reste# ; }"; return 1
}
faire_image() {
  local v img img_avant aregen="" nonjugees="" n rc
  for v in $VERSIONS; do
    RAISON=""; rc=0; juge_image "$v" || rc=$?
    case "$rc" in 0) ;; 3) nonjugees="$nonjugees $v" ;; *) aregen="$aregen $v" ;; esac
  done
  # Une image que le garde-fou n'a pas pu comparer au disque ne se juge pas mieux une
  # fois régénérée : la cause est l'outil qui manque, pas l'image.
  if [ -z "$aregen" ] && [ -n "$nonjugees" ] && ! rootdelay_manque; then
    LAISSE="image(s) NON JUGÉE(S) :$nonjugees — le garde-fou n'a pas pu les comparer au disque (voir sa sortie : un outil manque, ou l'image ne s'extrait pas) ; régénérée, elle ne deviendrait pas jugeable. Si tu la sais périmée, régénère-la toi-même : update-initramfs -u -k <version>"
    return 0
  fi
  [ -n "$aregen" ] || aregen=" $KR"
  # Du noyau le plus récent au plus ancien : sur un Raspberry Pi, raspi-firmware copie
  # l'image la plus récente vers la partition d'amorçage après CHAQUE régénération.
  # Le noyau en marche d'abord, c'était l'image neuve, encore sans pièces, que le
  # garde-fou trouvait chargée — une ALERTE en chemin sur une machine qui finissait saine.
  aregen=" $(printf '%s\n' $aregen | sort -V -r | paste -sd' ')"
  # ⚠️ Le filet ne reste PAS dans /boot. Sur un Raspberry Pi, raspi-firmware balaie
  # /boot et copie les images vers la partition d'amorçage : le 13/09 il a promu une
  # de ces sauvegardes .bak.* en IMAGE D'AMORÇAGE, et la machine a démarré sur un
  # initrd sans aucune pièce SelfRecover. Le filet était devenu la cible.
  for v in $aregen; do
    img="$RACINE/boot/initrd.img-$v"
    [ -f "$img" ] || continue
    copie_filet "$img"
    n="$(find "$FILETS" -maxdepth 1 -name "initrd.img-$v.*" | wc -l)"
    [ "$n" -le 5 ] || warn "$n copies de l'image $v dans /root/selfrecover-filets/ : supprime les plus anciennes, une fois le démarrage éprouvé."
  done
  ok "FILET : image(s) sauvegardée(s) dans ${FILETS#"$RACINE"}/ (hors du chemin de l'amorceur)"
  confirm "Lancer update-initramfs pour le(s) noyau(x)$aregen maintenant ?"
  for v in $aregen; do
    # Un refus du garde-fou fait échouer update-initramfs, l'image déjà en place : le
    # verdict le dira (INCOMPLET), avec ce que le garde-fou a vu. L'état des entrées
    # s'inscrit donc dès que l'image est réécrite (un autre fichier en place), refusée ou
    # non ; une régénération qui échoue avant de l'écrire laisse l'image d'avant, et rien
    # ne s'inscrit. Réécrite se lit à l'inode, à la date du contenu et à la taille, pas
    # au ctime : update-initramfs pose un lien de sauvegarde (ln -f … .dpkg-bak) avant de
    # générer et le retire après un échec, ce qui change le ctime d'une image intacte.
    img="$RACINE/boot/initrd.img-$v"
    img_avant="$(stat -c '%i:%Y:%s' "$img" 2>/dev/null || true)"
    if ! update-initramfs -u -k "$v"; then
      warn "update-initramfs -k $v a échoué — le garde-fou l'a peut-être refusée : voir ci-dessus."
    fi
    [ "$(stat -c '%i:%Y:%s' "$img" 2>/dev/null || true)" = "$img_avant" ] \
      || ENTREES_A_LA_GENERATION[$v]="$(contenu_entrees)"
  done
}

# ---------- 9. Manifeste des pièces installées ----------
MANIFESTE_PIECES=(
  "$TMP/selfrecover_derive|$S/selfrecover_derive_c|$SKG/selfrecover_derive_c"
  "${PIECES[@]}"
  "$HERE/selfrecover-keyscript.sh|$S/selfrecover-keyscript.sh|$KS_INSCRIT"
)
manifeste_voulu() {
  local p src dst inscrit
  : > "$TMP/manifeste"
  for p in "${MANIFESTE_PIECES[@]}"; do
    IFS='|' read -r src dst inscrit <<<"$p"
    if [ -f "$dst" ] && cmp -s "$src" "$dst"; then
      printf '%s\t%s\t%s\n' "$SELFRECOVER_LUKS_VERSION" "$inscrit" "$(sha256sum < "$src" | cut -d' ' -f1)"
    elif [ -f "$MANIFESTE" ]; then
      # Une pièce qui n'est pas celle du dépôt garde la ligne de sa pose.
      c="$inscrit" awk -F'\t' '$2 == ENVIRON["c"]' "$MANIFESTE"
    fi
  done >> "$TMP/manifeste"
}
etat_manifeste() {
  manifeste_voulu
  [ -s "$TMP/manifeste" ] || { RAISON="aucune pièce posée"; return 1; }
  cmp -s "$TMP/manifeste" "$MANIFESTE" 2>/dev/null && return 0
  RAISON="$SKG/installe.sha256 absent ou en retard sur les pièces posées"; return 1
}
# Réécrit après chaque pièce posée, et non à la seule dernière étape : une
# installation arrêtée en chemin laisserait sinon des pièces 0.7.0 sans leur somme,
# que la version suivante dirait retouchées.
ecrire_manifeste() {
  manifeste_voulu
  install -d -m 0755 "$S"
  remplacer "$MANIFESTE" "$TMP/manifeste" 0644
}
faire_manifeste() { ecrire_manifeste; }

# ---------- 0 bis. Paramètres de la pose ----------
# Relus par la relance (en tête du script) : la relance n'a pas à les redonner.
parametres_voulus() {
  local p
  { printf '# Paramètres de la pose SelfRecover-LUKS, relus par install.sh à la relance.\n'
    printf '# Un paramètre donné à la relance l emporte. Une ligne : le nom, une tabulation, la valeur.\n'
    for p in "${PARAMS[@]}"; do
      if [ "$p" = DROPBEAR ]; then printf '%s\t%s\n' "$p" "$DROPBEAR_CHOIX"; else printf '%s\t%s\n' "$p" "${!p}"; fi
    done
  } > "$TMP/installe.conf"
}
etat_parametres() {
  parametres_voulus
  cmp -s "$TMP/installe.conf" "$CONF" 2>/dev/null && return 0
  RAISON="$SKG/installe.conf absent, ou différent des paramètres de cette exécution"; return 1
}
faire_parametres() {
  install -d -m 0755 "$S"
  if [ -e "$CONF" ]; then copie_datee "$CONF" parametres; fi
  remplacer "$CONF" "$TMP/installe.conf" 0600
}

# ======================== le parcours ========================
ETAPES=(
  "parametres|0 bis. Paramètres de la pose ($SKG/installe.conf)"
  "binaire|1. Dérivateur de l'amorçage ($SKG/selfrecover_derive_c)"
  "sel|2. Sel de déploiement"
  "pieces|3. Pièces livrées : garde-fou, format-slot, secours, hook initramfs, cle-amorcage"
  "sauvegardes|3 bis. Sauvegardes des secrets irréversibles"
)
[ -n "$DATA_DEV" ] && ETAPES+=("sauvegardes_donnees|3 bis. Sauvegarde de l'en-tête de $DATA_DEV")
ETAPES+=(
  "slot_racine|4. Slot recover sur la racine $ROOT_DEV"
)
[ -n "$DATA_DEV" ] && ETAPES+=("slot_donnees|4. Slot recover sur $DATA_DEV")
ETAPES+=(
  "keyscript|5. Keyscript ($KS_INSCRIT)"
  "crypttab|5. keyscript= sur la ligne $ROOT_NAME de crypttab"
  "borne|5. Borne keyfile-size sur la ligne $ROOT_NAME"
)
if [ "$DROPBEAR" = oui ]; then
  ETAPES+=("ip|6. Réseau au démarrage (IP= d'initramfs.conf)")
  [ -n "$NET_MODULE" ] && ETAPES+=("module|6. Module réseau $NET_MODULE")
  ETAPES+=(
    "cle_copie|6. Copie de la clé d'amorçage ($SKG/cle-amorcage.pub)"
    "cle|6. Clé d'amorçage (dropbear, port $DROPBEAR_PORT)"
    "dropbear_conf|6. Options de dropbear"
    "motd|6. Message d'amorçage"
    "rootdelay|6. rootdelay=$ROOTDELAY"
  )
fi
if [ -n "$DATA_DEV" ]; then
  ETAPES+=(
    "fichier_cle|7. Fichier-clé de $DATA_NAME ($KF)"
    "crypttab_donnees|7. Ligne $DATA_NAME de crypttab"
    "fstab_donnees|7. Montage de $DATA_NAME sur $DATA_MOUNT"
  )
fi
ETAPES+=(
  "image|8. Images d'amorçage ($VERSIONS)"
  "manifeste|9. Manifeste des pièces ($SKG/installe.sha256)"
)

RESTE=()
NB_GESTES=0
note_reste() { RESTE+=("$1 — $2"); }

# Une étape : la juger ; en mode verifier, s'arrêter là. Sinon, faire ce qui reste,
# puis la juger de nouveau : les étapes suivantes en dépendent, et l'ordre est
# encodé ici — une étape qui ne se juge pas faite après son geste arrête tout, sauf
# si l'opérateur a choisi de la laisser (LAISSE).
etape() {
  local id="$1" lib="$2" e=0
  RAISON=""
  "etat_$id" || e=$?
  if [ "$e" = 0 ]; then ok "$lib${RAISON:+ — $RAISON}"; return 0; fi
  if [ "$MODE" = verifier ]; then
    if [ "$e" = 1 ]; then warn "$lib — reste : $RAISON"; note_reste "$lib" "$RAISON"
    else warn "$lib — NON JUGEABLE : $RAISON"; note_reste "$lib" "non jugeable : $RAISON"; fi
    return 0
  fi
  [ "$e" = 1 ] || die "$lib — non jugeable : $RAISON"
  say "$lib"
  LAISSE=""
  "faire_$id"
  if [ -n "$LAISSE" ]; then warn "$lib — laissé : $LAISSE"; note_reste "$lib" "$LAISSE"; return 0; fi
  NB_GESTES=$((NB_GESTES + 1))
  RAISON=""; e=0
  "etat_$id" || e=$?
  if [ "$e" = 0 ]; then ok "$lib — fait${RAISON:+ ($RAISON)}"; return 0; fi
  case "$id" in
    image|manifeste)
      # Le dernier geste : rien n'en dépend, ce qui manque se dit dans le verdict.
      warn "$lib — après le geste : $RAISON"; note_reste "$lib" "$RAISON"; return 0 ;;
  esac
  die "$lib — le geste est fait et l'étape ne se juge toujours pas en place : $RAISON
     Les étapes suivantes en dépendent : arrêt. Corrige, puis relance."
}

if [ "$MODE" = faire ]; then
  # Un passage à la fois : deux passages concurrents ajoutaient chacun leur slot. Le
  # verrou vit sous /run, à root seul et en 0600 : lisible par un autre compte, il
  # suffisait d'y poser un `flock` pour bloquer l'installateur. Il passe aux processus
  # que ce passage lance : l'un d'eux qui survivrait le tiendrait encore.
  install -d -m 0755 "$RACINE/run"
  VERROU="$RACINE/run/selfrecover-install.verrou"
  if [ ! -e "$VERROU" ]; then install -m 0600 /dev/null "$VERROU"; fi
  chmod 0600 "$VERROU"
  exec 9< "$VERROU"
  flock -n 9 || die "le verrou /run/selfrecover-install.verrou est tenu : une autre exécution d'install.sh, ou un processus
     qu'elle a lancé et qui lui survit (fuser /run/selfrecover-install.verrou le nomme). Attends, puis relance."
  # Ce qui ne peut pas se juger se dit AVANT le premier geste : découvert à l'étape 5
  # ou 6, il arrêtait l'installation après l'ajout du slot. Le keyscript en est : un
  # slot enrôlé dans un format que le keyscript du dépôt ne rend pas se refuse ici.
  PREALABLES=" crypttab keyscript cle ip rootdelay slot_racine slot_donnees "
  INJUGEABLES=()
  for _e in "${ETAPES[@]}"; do
    case "$PREALABLES" in *" ${_e%%|*} "*) ;; *) continue ;; esac
    RAISON=""; _r=0
    "etat_${_e%%|*}" || _r=$?
    [ "$_r" != 2 ] || INJUGEABLES+=("${_e#*|} — $RAISON")
  done
  if [ ${#INJUGEABLES[@]} -gt 0 ]; then
    say "Ce qui ne peut pas se juger — aucun geste n'est fait"
    printf '  • %s\n' "${INJUGEABLES[@]}"
    die "corrige ces points, puis relance."
  fi
  # Une borne qui ne va pas avec la clé du keyscript à poser (une machine qui change de
  # format) : la question se pose ici. Posée après le remplacement du keyscript, un
  # « non » laissait un keyscript et une borne qui ne vont pas ensemble.
  _rb=0
  bash "$HERE/format-slot.sh" borne "$ROOT_NAME" "$HERE/selfrecover-keyscript.sh" "$CT" >/dev/null 2>&1 || _rb=$?
  if [ "$_rb" = 1 ]; then
    demander "La borne keyfile-size de la ligne $ROOT_NAME ne va pas avec la clé du keyscript à poser : la corriger en $(bash "$HERE/format-slot.sh" taille "$HERE/selfrecover-keyscript.sh") quand il sera posé ?" \
      || die "Rien n'est fait : le keyscript posé et la borne laissée ne s'accorderaient pas, et la prochaine image n'ouvrirait pas la racine par la passphrase Recover."
    BORNE_ACCORDEE=oui
  fi
  # Un keyscript retouché d'un autre format que le slot, enrôlé ou à enrôler : gardé,
  # il n'ouvrirait pas la racine. La question de son remplacement se pose ici, et non
  # à l'étape 5, après l'ajout du slot.
  if [ "$(voie_piece "$HERE/selfrecover-keyscript.sh" "$S/selfrecover-keyscript.sh" "$KS_INSCRIT")" = retouchee ]; then
    case "$(marqueur_de "$ROOT_DEV" 2>/dev/null || true)" in
      raw) _attendu=32 ;;
      *)   _attendu="$(bash "$HERE/format-slot.sh" taille "$HERE/selfrecover-keyscript.sh")" ;;
    esac
    if [ "$(bash "$HERE/format-slot.sh" taille "$S/selfrecover-keyscript.sh" 2>/dev/null || true)" != "$_attendu" ]; then
      remplacer_retouchee "$KS_INSCRIT" \
        || die "Rien n'est fait : le keyscript retouché ($KS_INSCRIT) rend une clé d'une autre longueur que le slot ;
     gardé, il n'ouvrirait pas la racine. Fais-le remplacer (réponds o, ou PIECES_RETOUCHEES=remplacer), puis relance."
      KEYSCRIPT_REMPLACE=oui
    fi
  fi
fi

[ "$MODE" = verifier ] && say "Ce qui est en place, et ce qui reste (rien n'est écrit)"
for _e in "${ETAPES[@]}"; do
  etape "${_e%%|*}" "${_e#*|}"
done

if [ "$MODE" = verifier ]; then
  if [ ${#RESTE[@]} -eq 0 ]; then
    say "Rien ne reste — SelfRecover-LUKS $SELFRECOVER_LUKS_VERSION est en place"
    exit 0
  fi
  say "Il reste ${#RESTE[@]} point(s) — install.sh les fera, et seulement eux"
  printf '  • %s\n' "${RESTE[@]}"
  VERDICT=oui
  exit 3
fi

# ---------- Verdict : chaque étape jugée une dernière fois ----------
# Un geste peut en défaire un autre : l'ajout du slot périme la sauvegarde d'en-tête
# que l'étape 3 bis venait d'accepter. Le verdict ne croit donc pas le parcours ; il
# rejuge tout.
BILAN=()
for _e in "${ETAPES[@]}"; do
  RAISON=""; _r=0
  "etat_${_e%%|*}" || _r=$?
  [ "$_r" = 0 ] || BILAN+=("${_e#*|} — $RAISON")
done

# Sur une installation TERMINÉE, la procédure de test et le filet s'affichent même sans
# geste : la pose finit souvent INCOMPLÈTE (l'ajout du slot périme la copie d'en-tête),
# et c'est la relance d'après, sans geste, qui dit TERMINÉ.
if [ "$NB_GESTES" -gt 0 ] || [ ${#BILAN[@]} -eq 0 ]; then
  if [ "$NB_GESTES" -gt 0 ]; then say "Ce que cette exécution a fait — à faire MAINTENANT"
  else say "Avant de te fier au système"; fi
  if [ ${#BILAN[@]} -gt 0 ]; then
    # Le test de redémarrage ne s'annonce que sur une installation TERMINÉE : à côté
    # d'un « NE PAS redémarrer », il désignait le mauvais geste.
cat <<EOF
  1) NE REDÉMARRE PAS pour tester : l'installation est INCOMPLÈTE (liste plus bas).
     Corrige ce qui reste, relance install.sh, et teste par redémarrage quand il dit TERMINÉ.
EOF
  else
    # TERMINÉ dit chaque slot prouvé le jour de son enrôlement (le marqueur), pas
    # aujourd'hui : un slot retiré, un en-tête restauré depuis, et il le dirait encore.
cat <<EOF
  1) ÉPROUVER sans redémarrer, puis TESTER par redémarrage, AVANT de te fier au système :
       bash $HERE/verifie-slots.sh --eprouve
     (phrase RECOVER ; rien n'est ouvert ni écrit — TERMINÉ dit chaque slot prouvé le jour
     de son enrôlement, ceci dit s'il ouvre aujourd'hui), puis :
EOF
    if [ "$DROPBEAR" = oui ]; then
cat <<EOF
       reboot ; puis depuis un autre poste, dès que le port $DROPBEAR_PORT répond :
       ssh -p $DROPBEAR_PORT root@<IP> ; choix 1 du script de secours (passphrase RECOVER)
     Filet si pépin : même connexion, choix 2 (passphrase NATIVE). Aucun shell n'est rendu.
EOF
    else
cat <<EOF
       reboot ; la passphrase RECOVER est demandée au clavier.
     Filet si pépin : au shell de secours de l'initramfs,
       'cryptsetup open $ROOT_DEV $ROOT_NAME' ouvre le volume par le slot NATIF.
EOF
    fi
  fi
cat <<EOF

  2) SAUVEGARDER HORS-SITE (gestionnaire de mots de passe) :
       - la passphrase de récupération
       - le sel : $SKG/selfrecover_salt
       - les secrets de sauvegarde (accès dépôt + passphrase dépôt)

  3) Filets en place : slot natif conservé, initrd sauvegardé dans /root/selfrecover-filets/
     (hors du chemin de l'amorceur — un .bak.* laissé dans /boot peut être promu
     en image d'amorçage par raspi-firmware), garde-fou
     /etc/initramfs/post-update.d/zz-verifie-selfrecover à chaque régénération.
EOF
fi
# Hors du bloc précédent : une étape laissée en l'état ne compte pas comme un geste,
# et peut pourtant avoir copié puis remplacé d'autres pièces.
if [ ${#COPIES[@]} -gt 0 ]; then
  printf '\n  Copies datées faites par cette exécution :\n'
  printf '    %s\n' "${COPIES[@]}"
fi

if [ ${#BILAN[@]} -eq 0 ]; then
  if [ "$NB_GESTES" -eq 0 ]; then
    say "TERMINÉ — rien n'était à faire : SelfRecover-LUKS $SELFRECOVER_LUKS_VERSION est en place"
  else
    say "TERMINÉ — SelfRecover-LUKS $SELFRECOVER_LUKS_VERSION est en place"
  fi
  exit 0
fi
say "INCOMPLET — ${#BILAN[@]} point(s) restent"
printf '  • %s\n' "${BILAN[@]}"
printf '\n  Corrige ce qui est dit, puis relance install.sh : il ne refera que ce qui manque.\n'
VERDICT=oui
exit 3
