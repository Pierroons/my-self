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
# ===================================================================

# Pour les bancs : une racine factice préfixe chaque chemin ÉCRIT, jamais un chemin
# INSCRIT dans un fichier (keyscript= de crypttab, command= de la clé d'amorçage) —
# ceux-là sont lus au démarrage, sur la vraie racine. Vide : la vraie racine.
SELFRECOVER_RACINE="${SELFRECOVER_RACINE:-}"

# cryptsetup et update-initramfs vivent dans /sbin, absent du PATH d'un shell non
# interactif. Ajoutés en FIN : un banc pose ses doublures en tête du PATH.
export PATH="$PATH:/usr/sbin:/sbin"

HERE="$(cd "$(dirname "$0")" && pwd)"
say()  { printf '\n\033[1;34m=== %s\033[0m\n' "$*"; }
ok()   { printf '  \033[32m✓\033[0m %s\n' "$*"; }
warn() { printf '  \033[33m!\033[0m %s\n' "$*"; }
die()  { printf '\033[31m✗ %s\033[0m\n' "$*" >&2; exit 1; }
confirm() { read -rp "  → $* [o/N] " r; [ "$r" = o ] || [ "$r" = O ] || die "Annulé."; }
demander() { read -rp "  → $* [o/N] " r; [ "$r" = o ] || [ "$r" = O ]; }

MODE=faire
while [ $# -gt 0 ]; do
  case "$1" in
    --avec-dropbear) DROPBEAR=oui ;;
    --sans-dropbear) DROPBEAR=non ;;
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
  [ "$RACINE" != / ] || die "SELFRECOVER_RACINE=/ : pour la vraie racine, laisse-la vide."
fi

# Les chemins écrits. Les chemins inscrits restent $SKG/… et /etc/keys/….
S="$RACINE$SKG"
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
"$_PY" -c 'from argon2.low_level import hash_secret_raw' 2>/dev/null \
  || die "module python argon2 absent ou incomplet (apt install python3-argon2) — l'étape 4 en dépend."
case "$DROPBEAR" in
  oui)
    dpkg -s dropbear-initramfs >/dev/null 2>&1 || die "dropbear-initramfs absent (apt install dropbear-initramfs)."
    { [ -n "$SSH_PUBKEY" ] && [ -f "$SSH_PUBKEY" ]; } || die "SSH_PUBKEY introuvable (clé publique autorisée au boot)."
    ;;
  non) ;;
  auto)
    # Sur un poste, ni le paquet ni la clé d'amorçage n'existent : leur absence
    # vaut choix du parcours poste, et non erreur de configuration à faire mourir.
    if dpkg -s dropbear-initramfs >/dev/null 2>&1 && [ -n "$SSH_PUBKEY" ] && [ -f "$SSH_PUBKEY" ]; then
      DROPBEAR=oui
    else
      DROPBEAR=non
      warn "parcours poste : pas d'accès SSH au boot (dropbear-initramfs ou SSH_PUBKEY manquant)."
      warn "pour l'exiger sur un serveur : DROPBEAR=oui ou --avec-dropbear."
    fi
    ;;
  *) die "DROPBEAR doit valoir auto, oui ou non (reçu : $DROPBEAR)." ;;
esac
case "$SHELL_AMORCAGE" in
  demander|ferme|ouvert) ;;
  *) die "SHELL_AMORCAGE invalide : $SHELL_AMORCAGE (demander|ferme|ouvert)" ;;
esac
case "$PIECES_RETOUCHEES" in
  demander|garder|remplacer) ;;
  *) die "PIECES_RETOUCHEES invalide : $PIECES_RETOUCHEES (demander|garder|remplacer)" ;;
esac
# auto-détection ROOT_NAME depuis crypttab
if [ -z "$ROOT_NAME" ]; then
  ROOT_NAME="$(awk '$0!~/^#/ && $2!~/noauto/ && $4~/x-initrd.attach|luks/ {print $1; exit}' "$CT" 2>/dev/null || true)"
  [ -n "$ROOT_NAME" ] || die "ROOT_NAME introuvable — définis-le manuellement."
fi

TMP="$(mktemp -d)"; trap 'rm -rf "$TMP"' EXIT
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
choix_shell_etabli() {
  if [ -s "$AK" ] && ! grep -qE "$CLE_NUE" "$AK" && grep -qF "command=\"$SKG/selfrecover-secours.sh\"" "$AK"; then
    echo ferme
  elif grep -q 'shell-amorcage-laisse-ouvert' "$S/renoncements.log" 2>/dev/null; then
    echo ouvert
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
remplacer() {  # remplacer <destination> <contenu> <mode>
  install -m "$3" "$2" "$1.nouveau"
  mv "$1.nouveau" "$1"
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
  printf '%s\t%s\n' "$(date -Is)" "$1" >> "$S/renoncements.log"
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
  ENTETE_SAUVEGARDE="$ENTETE_SAUVEGARDE" SEL_SAUVEGARDE="$SEL_SAUVEGARDE" \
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
etat_slot() {
  local f
  f="$(marqueur_de "$1")" || { RAISON="UUID de $1 illisible"; return 2; }
  case "$f" in
    hex|raw) RAISON="enrôlé en $f"; return 0 ;;
    "")      RAISON="aucun slot recover inscrit pour ce volume ($SKG/format-slot)"; return 1 ;;
    *)       RAISON="marqueur illisible pour ce volume : « $f »"; return 2 ;;
  esac
}
faire_slot() {
  confirm "Ajouter le slot recover sur $1 ?"
  if [ "$1" = "$ROOT_DEV" ] && [ "${J_ACCEPTE_SANS_SAUVEGARDE:-non}" = oui ]; then
    # Une alarme sans porte de sortie se contourne en éditant le script, et ce
    # contournement-là ne laisse aucune trace. Celle-ci se nomme et s'inscrit.
    warn "CONTRÔLE DÉSARMÉ par J_ACCEPTE_SANS_SAUVEGARDE=oui."
    warn "Perdre l'en-tête LUKS ou le sel rend ce volume DÉFINITIVEMENT inouvrable,"
    warn "y compris avec la bonne passphrase. Aucune récupération n'existe."
    install -d -m 0755 "$S"
    printf '%s  install.sh  controle des sauvegardes desarme (J_ACCEPTE_SANS_SAUVEGARDE=oui)\n' \
      "$(date -Is)" >> "$S/renoncements.log"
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
  if [ -n "$GARDEES" ]; then LAISSE="retouché à la main, gardé"; fi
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
      demander "Corriger keyfile-size en $taille sur la ligne $ROOT_NAME (longueur de la clé du keyscript) ?" \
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
etat_ip() {
  local l
  [ -f "$ITC/initramfs.conf" ] || { RAISON="/etc/initramfs-tools/initramfs.conf absent (initramfs-tools ?)"; return 2; }
  l="$(grep -m1 '^IP=' "$ITC/initramfs.conf" || true)"
  [ -n "$l" ] || { RAISON="aucune ligne IP= : le réseau ne se lève pas au démarrage"; return 1; }
  case "${l#IP=}" in
    none|off) RAISON="$l : le réseau ne se lève pas au démarrage, dropbear serait injoignable. Ligne gardée — corrige-la toi-même."; return 1 ;;
  esac
  RAISON="$l, gardée"; return 0
}
faire_ip() {
  if grep -q '^IP=' "$ITC/initramfs.conf"; then LAISSE="$RAISON"; return 0; fi
  copie_datee "$ITC/initramfs.conf" ip
  echo 'IP=dhcp' >> "$ITC/initramfs.conf"
}

etat_module() {
  grep -qx -- "$NET_MODULE" "$ITC/modules" 2>/dev/null && return 0
  RAISON="$NET_MODULE absent de /etc/initramfs-tools/modules"; return 1
}
faire_module() { echo "$NET_MODULE" >> "$ITC/modules"; }

# Le fichier que l'étape doit laisser (cle-amorcage.sh fusionner, qui sait où mettre
# l'espace) : chaque ligne en place gardée, la clé de SSH_PUBKEY ajoutée si elle
# manque. Shell fermé : chaque clé sans command= reçoit celui du script de secours —
# une seule clé sans lui rend un shell à qui la détient.
cle_voulue() {
  local options=()
  if [ "$REP_SHELL" = ferme ]; then options=("$SR_OPTS"); fi
  bash "$HERE/cle-amorcage.sh" fusionner "$AK" "$SSH_PUBKEY" "${options[@]}" > "$TMP/ak.voulu" 2> "$TMP/ak.bilan"
}
etat_cle() {
  [ -n "$REP_SHELL" ] || { RAISON="le choix du shell d'amorçage n'est pas fait (SHELL_AMORCAGE=ferme|ouvert)"; return 1; }
  cle_voulue || { RAISON="$(sans_couleur < "$TMP/ak.bilan")"; return 2; }
  [ -e "$AK" ] || { RAISON="absente"; return 1; }
  cmp -s "$TMP/ak.voulu" "$AK" || { RAISON="à compléter : $(cat "$TMP/ak.bilan") (shell $REP_SHELL)"; return 1; }
  if [ "$REP_SHELL" = ouvert ] && ! renonce shell-amorcage-laisse-ouvert; then
    RAISON="shell laissé ouvert sans que le choix soit inscrit"; return 1
  fi
  RAISON="shell d'amorçage $( [ "$REP_SHELL" = ferme ] && echo FERMÉ || echo 'LAISSÉ OUVERT (choix inscrit)')"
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
  if [ -e "$AK" ]; then copie_datee "$AK" cle; fi
  remplacer "$AK" "$TMP/ak.voulu" 0600
  ok "clé d'amorçage : $(cat "$TMP/ak.bilan"), les autres lignes gardées"
  if [ "$REP_SHELL" = ferme ]; then
    ok "shell d'amorçage FERMÉ — chaque clé bornée sur selfrecover-secours.sh ou sur sa propre commande"
    ok "les deux passphrases restent utilisables à distance (menu à la connexion)"
  else
    warn "shell d'amorçage LAISSÉ OUVERT — choix de l'opérateur, inscrit au journal"
    warn "qui détient cette clé peut modifier /boot et capturer la passphrase"
    renoncer shell-amorcage-laisse-ouvert
  fi
}

# Seule la ligne DROPBEAR_OPTIONS est la nôtre ; le reste du fichier est gardé.
DB_OPTIONS="DROPBEAR_OPTIONS=\"-p $DROPBEAR_PORT -s -j -k -I 300\""
etat_dropbear_conf() {
  grep -qxF -- "$DB_OPTIONS" "$DBI/dropbear.conf" 2>/dev/null && return 0
  RAISON="$DB_OPTIONS absent de /etc/dropbear/initramfs/dropbear.conf"; return 1
}
faire_dropbear_conf() {
  install -d -m 0755 "$DBI"
  if [ -e "$DBI/dropbear.conf" ]; then
    copie_datee "$DBI/dropbear.conf" options
    l="$DB_OPTIONS" awk '/^DROPBEAR_OPTIONS=/ { if (!fait) print ENVIRON["l"]; fait = 1; next }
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
      grep -qw "rootdelay=$ROOTDELAY" "$g" || { RAISON="rootdelay=$ROOTDELAY absent de /etc/default/grub"; return 1; }
      { [ -f "$cfg" ] && ! [ "$g" -nt "$cfg" ]; } \
        || { RAISON="/etc/default/grub est plus récent que grub.cfg : update-grub reste à lancer"; return 1; }
      RAISON="rootdelay=$ROOTDELAY (GRUB)"; return 0 ;;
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
    if ! grep -qw "rootdelay=$ROOTDELAY" "$g"; then
      copie_datee "$g" rootdelay
      if grep -q 'rootdelay=' "$g"; then
        sed -i "s/rootdelay=[0-9]*/rootdelay=$ROOTDELAY/g" "$g"
      else
        sed -i "s/^GRUB_CMDLINE_LINUX_DEFAULT=\"\(.*\)\"\$/GRUB_CMDLINE_LINUX_DEFAULT=\"\1 rootdelay=$ROOTDELAY\"/" "$g"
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
faire_fichier_cle() {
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
  if [ -n "$(ligne_crypttab "$DATA_NAME")" ]; then LAISSE="$RAISON"; return 0; fi
  copie_datee "$CT" donnees
  printf '%s UUID=%s %s luks,nofail\n' "$DATA_NAME" "$(cryptsetup luksUUID "$DATA_DEV")" "$KF" >> "$CT"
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
  printf '/dev/mapper/%s %s ext4 defaults,nofail 0 2\n' "$DATA_NAME" "$DATA_MOUNT" >> "$FT"
  warn "fstab : ext4 supposé pour /dev/mapper/$DATA_NAME — corrige le type s'il diffère (nofail : pas bloquant)."
}

# ---------- 8. Image d'amorçage ----------
KR="$(uname -r)"
IMG="$RACINE/boot/initrd.img-$KR"
MOTIFS="selfrecover-keyscript selfrecover_derive_c libargon2 libgcc"
# Le script de secours n'a de sens que comme command= de la clé dropbear : sans lui
# dans une image qui embarque dropbear, cette clé ne rendrait plus rien et la machine
# serait injoignable au démarrage. Le hook post-update l'exige de la même façon.
[ "$DROPBEAR" = oui ] && MOTIFS="$MOTIFS sbin/dropbear selfkeyguard/selfrecover-secours"
# Ce que l'image embarque : un seul de ces fichiers plus récent qu'elle, et elle est
# à régénérer.
ENTREES_IMAGE=("$CT" "$S/selfrecover-keyscript.sh" "$S/selfrecover_derive_c" "$S/selfrecover_salt"
  "$S/selfrecover-secours.sh" "$HOOK" "$AK" "$DBI/dropbear.conf" "$ITC/initramfs.conf"
  "$ITC/modules" "$ITC/etc/motd" "$RACINE/etc/default/raspi-extra-cmdline")
etat_image() {
  local f contenu m manquent=""
  [ -f "$IMG" ] || { RAISON="/boot/initrd.img-$KR absente"; return 1; }
  for f in "${ENTREES_IMAGE[@]}"; do
    if [ -e "$f" ] && [ "$f" -nt "$IMG" ]; then RAISON="plus ancienne que ${f#"$RACINE"} : à régénérer"; return 1; fi
  done
  contenu="$(lsinitramfs "$IMG" 2>/dev/null)" || { RAISON="lsinitramfs ne lit pas /boot/initrd.img-$KR"; return 1; }
  # Chaque pièce se juge seule : une seule présente ne dit rien des autres. Un
  # here-string et non un tube : sous pipefail, `grep -q` qui sort au premier motif
  # fait échouer l'écrivain, et la pièce présente se lisait absente.
  for m in $MOTIFS; do
    grep -q -- "$m" <<<"$contenu" || manquent="$manquent $m"
  done
  [ -z "$manquent" ] || { RAISON="pièces absentes de l'image :$manquent — NE PAS redémarrer avant de comprendre"; return 1; }
  # Parcours RPi : le rootdelay se mesure À L'ARRIVÉE, dans le fichier que
  # l'amorceur lit réellement — pas dans celui qu'on a écrit.
  porteur_rootdelay
  if [ "$DROPBEAR" = oui ] && [ "$PORTEUR" = rpi ] \
     && ! grep -qw "rootdelay=$ROOTDELAY" "$RACINE/boot/firmware/cmdline.txt"; then
    RAISON="rootdelay=$ROOTDELAY absent de /boot/firmware/cmdline.txt après régénération. NE REDÉMARRE PAS :
     dropbear peut démarrer avant que le réseau soit levé, seule voie d'entrée sans écran."
    return 1
  fi
  RAISON="à jour, pièces présentes ($KR)"; return 0
}
faire_image() {
  # ⚠️ Le filet ne reste PAS dans /boot. Sur un Raspberry Pi, raspi-firmware balaie
  # /boot et copie les images vers la partition d'amorçage : le 13/09 il a promu une
  # de ces sauvegardes .bak.* en IMAGE D'AMORÇAGE, et la machine a démarré sur un
  # initrd sans aucune pièce SelfRecover. Le filet était devenu la cible.
  install -d -m 0700 "$FILETS"
  if [ -f "$IMG" ]; then
    cp -a "$IMG" "$FILETS/initrd.img-$KR.bak.$(date +%s)"
    ok "FILET : initrd sauvegardé dans ${FILETS#"$RACINE"}/ (hors du chemin de l'amorceur)"
  fi
  confirm "Lancer update-initramfs pour le noyau $KR maintenant ?"
  update-initramfs -u -k "$KR"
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
faire_manifeste() {
  install -d -m 0755 "$S"
  remplacer "$MANIFESTE" "$TMP/manifeste" 0644
}

# ======================== le parcours ========================
ETAPES=(
  "binaire|1. Dérivateur de l'amorçage ($SKG/selfrecover_derive_c)"
  "sel|2. Sel de déploiement"
  "pieces|3. Pièces livrées : garde-fou, format-slot, secours, hook initramfs"
  "sauvegardes|3 bis. Sauvegardes des secrets irréversibles"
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
  "image|8. Image d'amorçage du noyau $KR"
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

if [ "$NB_GESTES" -gt 0 ]; then
  say "Ce que cette exécution a fait — à faire MAINTENANT"
  if [ "$DROPBEAR" = oui ]; then
cat <<EOF
  1) TESTER par redémarrage AVANT de te fier au système :
       reboot ; puis depuis un autre poste, dès que le port $DROPBEAR_PORT répond :
       ssh -p $DROPBEAR_PORT root@<IP> ; choix 1 du script de secours (passphrase RECOVER)
     Filet si pépin : même connexion, choix 2 (passphrase NATIVE). Aucun shell n'est rendu.
EOF
  else
cat <<EOF
  1) TESTER par redémarrage AVANT de te fier au système :
       reboot ; la passphrase RECOVER est demandée au clavier.
     Filet si pépin : au shell de secours de l'initramfs,
       'cryptsetup open $ROOT_DEV $ROOT_NAME' ouvre le volume par le slot NATIF.
EOF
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
exit 3
