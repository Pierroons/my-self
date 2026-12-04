#!/bin/sh
# SelfRecover keyscript — déverrouillage de / au boot par la Passphrase Recover-LUKS.
#
# Dérive la passphrase (Argon2id, label=disk) avec selfrecover_derive_c et écrit la clé
# en hexadécimal sur stdout, lue par cryptsetup comme un keyfile. Appelé par crypttab
# (keyscript=), dont la borne keyfile-size est celle que `format-slot.sh taille` rend
# pour ce keyscript, ou absente.
#
# NB cascade : /data n'utilise PAS ce keyscript — systemd-cryptsetup gère les volumes
# non-root et IGNORE le champ keyscript. /data s'ouvre via un keyfile (/etc/keys/data.key)
# stocké sur / (chiffré) : une fois / déverrouillé par recover, systemd lit le keyfile et
# ouvre /data tout seul. Une saisie recover -> / + /data.
#
# Filet anti-lockout : la passphrase LUKS native (slot 0) reste ouvrable par
#   `cryptsetup open <dev> <name>`, qui NE passe PAS par ce script.
#   A distance, ce chemin est offert par selfrecover-secours.sh (choix 2), appele
#   comme `command=` de la cle dropbear. Ce commentaire disait « shell dropbear » :
#   c'etait vrai, et c'etait le probleme — ce shell tourne AVANT que la racine soit
#   ouverte, et /boot n'etant pas chiffre, qui l'obtient y depose un initrd modifie
#   et capture la passphrase suivante. Le filet reste, la porte ferme.
SALT=/etc/selfkeyguard/selfrecover_salt
BIN=/etc/selfkeyguard/selfrecover_derive_c
# Label de derivation : l'enrôlement, le demarrage et le secours doivent deriver
# sous le MÊME. Change d'un seul côte, le slot ne s'ouvre plus au boot.
# Garde : tests/test_label_derivation.sh.
LABEL_DERIVATION=disk
NAME="${CRYPTTAB_NAME:-disque}"
# CRYPTTAB_TRIED : les essais deja faits sur ce volume, exporte par cryptroot (0 au
# premier). Apres un echec, cryptroot ecrit « cryptsetup failed, bad password or
# options? » puis redemande : l'invite dit alors laquelle des deux phrases elle attend,
# la native ne passant pas par ici. En ASCII, comme tout texte de cette console.
ESSAI=""
# Seul un entier sans zero en tete et de quatre chiffres au plus entre dans le calcul :
# `08` (octal invalide) ou un nombre au-dela de 2^63 arretaient dash ici, avant
# l'invite, et la voie Recover se taisait.
case "${CRYPTTAB_TRIED:-0}" in
  ''|*[!0-9]*|0*|?????*) ;;
  *) ESSAI=" - essai $((CRYPTTAB_TRIED + 1)) : la precedente n'a pas ouvert, c'est la phrase Recover qui est demandee" ;;
esac
INVITE="Passphrase Recover-LUKS ($NAME)$ESSAI : "

if [ -x /lib/cryptsetup/askpass ]; then
  PASS=$(/lib/cryptsetup/askpass "$INVITE")
else
  # Sans coupure de l'echo, la passphrase de recuperation s'afficherait EN CLAIR
  # sur la console d'amorcage. Ce repli sert quand askpass manque (initramfs non
  # usrmerge, image minimale).
  #
  # stty et non `read -rs` : l'option -s de read est une extension bash, et ce
  # script tourne sous /bin/sh, donc dash dans un initramfs Debian. `read -rs` y
  # rend « Illegal option -s » et laisse PASS vide. `dash -n` ne le voit pas : la
  # ligne est syntaxiquement valide, elle n'echoue qu'a l'execution.
  printf '%s' "$INVITE" >&2
  # Si stty manque (image minimale sans son applet busybox), l'echo reste actif et
  # la passphrase s'affiche. Le dire : un secret expose en silence est pire qu'un
  # secret expose avec un avertissement.
  stty -echo 2>/dev/null || printf 'ATTENTION : echo non coupe, la saisie sera visible.\n' >&2
  # IFS= : les blancs de bord restent, comme askpass les garde.
  IFS= read -r PASS
  stty echo 2>/dev/null
  printf '\n' >&2
fi

# --format hex, pour la PORTABILITE. Le demarrage Debian passe toujours par
# --key-file=-, qui est une lecture de keyfile : le flux est lu en entier, sauts de
# ligne compris. Une cle brute y passe donc sans dommage. Mais une cle lue en tant
# que PASSPHRASE — sans --key-file — s'arrete au premier 0x0A, et 11,8 % des cles
# brutes de 32 octets en contiennent un. L'hex survit aux deux lectures : secours
# tape a la main, cryptsetup open sans --key-file, amorceur non Debian.
# Mesure et matrice : docs/cryptsetup-lecture-cle.md
#
# printf '%s' et non echo, ici comme dans le derivateur : un \n FINAL ferait partie
# du keyfile et changerait la cle. C'est le seul mode de defaillance, et il vaut
# pour l'hex autant que pour le brut. Garde par tests/test_lecture_keyfile.sh.
printf '%s' "$PASS" | "$BIN" --salt-file "$SALT" --label "$LABEL_DERIVATION" --format hex
