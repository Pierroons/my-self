#!/usr/bin/env bash
# La ligne de clé du dropbear d'amorçage est-elle posée lisible, et une ligne
# illisible est-elle refusée avant de remplacer le fichier ?
#
# 🔑 **L'invariant que ce banc fixe.** Jusqu'à la 0.6.2, `install.sh` et
# `INSTALL.md` (§8b) posaient une VIRGULE entre les options et la clé :
# `command="…",no-X11-forwarding,ssh-ed25519 AAAA…`. Le type de clé y est lu comme
# une option, la ligne ne désigne plus aucune clé, et la machine reste injoignable
# au démarrage — ce qui ne se voit qu'au redémarrage. Le contre-témoin d'`install.sh`
# comptait des motifs et la laissait passer ; aucun banc ne lisait la ligne produite.
#
# Ce banc éprouve `cle-amorcage.sh` (qui assemble la ligne, la fusionne au fichier en
# place et la relit), sa forme seule quand `ssh-keygen` manque, et le câblage
# d'`install.sh` et d'`INSTALL.md` sur lui.
# Aucun privilège : les clés sont jetables, tirées dans un répertoire temporaire.
#
# Usage  : bash tests/test_cle_amorcage.sh
# Sortie : 0 si chaque propriété tient, 1 sinon.
set -uo pipefail
# 🔑 Le banc joue sous SIGPIPE ignoré, la condition du runner de CI, dont chaque
# processus enfant hérite. Sans elle, un écrivain qui écrit dans un tube fermé meurt
# en silence sur un poste et écrit son erreur sur la CI : vert ici, rouge là-bas.
trap '' PIPE
HERE="$(cd "$(dirname "$0")" && pwd)"
MODULE="$(cd "$HERE/.." && pwd)"
CLE="${CLE:-$MODULE/cle-amorcage.sh}"
INSTALLSH="${INSTALLSH:-$MODULE/install.sh}"
INSTALLMD="${INSTALLMD:-$MODULE/INSTALL.md}"
[ -r "$CLE" ]       || { echo "❌ introuvable : $CLE"; exit 1; }
[ -r "$INSTALLSH" ] || { echo "❌ introuvable : $INSTALLSH"; exit 1; }
[ -r "$INSTALLMD" ] || { echo "❌ introuvable : $INSTALLMD"; exit 1; }
command -v ssh-keygen >/dev/null || { echo "❌ ssh-keygen absent : il tire les clés jetables du banc"; exit 1; }

T=$(mktemp -d)
nettoyer() { [ -n "${T:-}" ] && [ -d "$T" ] && find "$T" -mindepth 1 -delete && rmdir "$T"; }
trap nettoyer EXIT
echec=0; total=0
verifier() {  # verifier <libellé> <attendu> <obtenu>
  total=$((total+1))
  if [ "$2" = "$3" ]; then printf '  ✅ %-62s %s\n' "$1" "$3"
  else printf '  ❌ %-62s %s (attendu %s)\n' "$1" "$3" "$2"; echec=$((echec+1)); fi
}
rc() { "$@" >/dev/null 2>&1; echo $?; }
lue_par_openssh() { ssh-keygen -l -f "$1" >/dev/null 2>&1 && echo LUE || echo REFUSEE; }

O='command="/etc/selfkeyguard/selfrecover-secours.sh",no-port-forwarding,no-agent-forwarding,no-X11-forwarding'
ssh-keygen -q -t ed25519 -N '' -C banc-a -f "$T/a" || { echo "❌ ssh-keygen n'a pas tiré la clé a"; exit 1; }
ssh-keygen -q -t ed25519 -N '' -C banc-b -f "$T/b" || { echo "❌ ssh-keygen n'a pas tiré la clé b"; exit 1; }
A="$(cat "$T/a.pub")"; B="$(cat "$T/b.pub")"

# Sans ssh-keygen : bash par son chemin, et un PATH qui ne porte que ce que le
# script appelle d'autre. C'est la forme seule qui juge alors.
mkdir -p "$T/sans-keygen"
for outil in mktemp rm; do ln -s "$(command -v "$outil")" "$T/sans-keygen/$outil"; done
BASH_BIN="$(command -v bash)"
sans_keygen() { PATH="$T/sans-keygen" "$BASH_BIN" "$CLE" "$@"; }

echo "▸ la condition de la CI — SIGPIPE ignoré, pour le banc et ce qu'il lance"
sigign="$(awk '/^SigIgn:/ { print $2 }' /proc/self/status 2>/dev/null)"
verifier "⭐ SIGPIPE ignoré, hérité par ce que le banc lance" oui \
  "$([ -n "$sigign" ] && (( 0x$sigign & 0x1000 )) && echo oui || echo non)"

echo "▸ la ligne bien formée — les options, UNE espace, puis la clé"
printf '%s\n' "$A" > "$T/nue"
printf '%s %s\n' "$O" "$A" > "$T/bornee"
verifier "ligne à espace : lue par OpenSSH" LUE "$(lue_par_openssh "$T/bornee")"
verifier "ligne à espace : acceptée par verifier" 0 "$(rc bash "$CLE" verifier "$T/bornee")"

echo "▸ verifier — ce qui est refusé avant de remplacer le fichier"
printf '%s,%s\n' "$O" "$A" > "$T/virgule"
verifier "⭐ la ligne à virgule de la 0.6.2 : refusée par OpenSSH" REFUSEE "$(lue_par_openssh "$T/virgule")"
verifier "⭐ la ligne à virgule de la 0.6.2 : refusée par verifier" 1 "$(rc bash "$CLE" verifier "$T/virgule")"
verifier "⭐ la ligne à virgule, sans ssh-keygen : refusée par la forme" 1 "$(rc sans_keygen verifier "$T/virgule")"
verifier "la ligne à espace, sans ssh-keygen : acceptée par la forme" 0 "$(rc sans_keygen verifier "$T/bornee")"
printf '%s\n%s,%s\n' "$O $A" "$O" "$B" > "$T/seconde"
verifier "une seule ligne fautive suffit à refuser" 1 "$(rc bash "$CLE" verifier "$T/seconde")"
# Le message se capture avant d'être jugé : sous pipefail, un tube derrière un
# verifier qui sort en 1 rendrait « non » même quand le numéro y est.
message="$(bash "$CLE" verifier "$T/seconde" 2>&1)"
case "$message" in *'ligne(s) 2 '*) nomme=oui ;; *) nomme=non ;; esac
verifier "la ligne fautive est nommée par son numéro" oui "$nomme"
printf '%s %s\n' "$O" "${A%???????????}" > "$T/tronquee"
verifier "clé tronquée : refusée par la lecture OpenSSH" 1 "$(rc bash "$CLE" verifier "$T/tronquee")"
printf '# rien\n\n' > "$T/sans-cle"
verifier "fichier sans aucune clé : refusé" 1 "$(rc bash "$CLE" verifier "$T/sans-cle")"
verifier "mal appelé : code 2" 2 "$(rc bash "$CLE" fusionner "$T/nue")"

echo "▸ fusionner — la clé ajoutée si elle manque, les autres lignes gardées"
printf '# réglage local\n%s\n' "$B" > "$T/en-place"
bash "$CLE" fusionner "$T/en-place" "$T/nue" "$O" > "$T/fusion" 2> "$T/fusion.bilan"
verifier "le commentaire local reste à sa place" "# réglage local" "$(sed -n 1p "$T/fusion")"
verifier "⭐ shell fermé : la clé déjà là, sans command=, est bornée" "$O $B" "$(sed -n 2p "$T/fusion")"
verifier "la clé à poser s'ajoute en fin, bornée" "$O $A" "$(sed -n 3p "$T/fusion")"
verifier "le bilan compte les deux gestes" "1 clé(s) ajoutée(s), 1 bornée(s)" "$(cat "$T/fusion.bilan")"
verifier "le résultat passe verifier --toutes-bornees" 0 "$(rc bash "$CLE" verifier "$T/fusion" --toutes-bornees)"
bash "$CLE" fusionner "$T/fusion" "$T/nue" "$O" > "$T/fusion2" 2>/dev/null
verifier "⭐ refusionné : rien ne change" identique "$(cmp -s "$T/fusion" "$T/fusion2" && echo identique || echo différent)"
printf 'command="/bin/autre" %s\n' "$A" > "$T/autre-commande"
bash "$CLE" fusionner "$T/autre-commande" "$T/nue" "$O" > "$T/f3" 2>/dev/null
verifier "la clé déjà bornée sur une autre commande : gardée telle quelle" "command=\"/bin/autre\" $A" "$(cat "$T/f3")"
printf '%s autre-commentaire\n' "${A% *}" > "$T/autre-com"
bash "$CLE" fusionner "$T/autre-com" "$T/nue" > "$T/f4" 2>/dev/null
verifier "même clé sous un autre commentaire : reconnue, pas doublée" 1 "$(grep -c . "$T/f4")"
bash "$CLE" fusionner "$T/absent" "$T/nue" > "$T/f5" 2>/dev/null
verifier "fichier en place absent, shell ouvert : la clé seule, telle quelle" "$A" "$(cat "$T/f5")"
bash "$CLE" fusionner "$T/nue" "$T/nue" "$O" > "$T/f6" 2>/dev/null
verifier "source et destination confondues : la clé une fois, bornée" "$O $A" "$(cat "$T/f6")"
printf 'pas une clé\n' > "$T/illisible"
verifier "une clé à poser illisible : refus, code 1" 1 "$(rc bash "$CLE" fusionner "$T/en-place" "$T/illisible" "$O")"
verifier "… sans rien écrire sur la sortie" 0 "$(bash "$CLE" fusionner "$T/en-place" "$T/illisible" "$O" 2>/dev/null | wc -c)"
verifier "verifier --toutes-bornees refuse une clé sans command=" 1 "$(rc bash "$CLE" verifier "$T/en-place" --toutes-bornees)"
printf 'from="10.0.0.0/8" %s\n' "$B" > "$T/from"
verifier "… même munie d'une autre option" 1 "$(rc bash "$CLE" verifier "$T/from" --toutes-bornees)"
printf 'from="10.0.0.1,command=x" %s\n' "$B" > "$T/virgule-guillemets"
verifier "⭐ ,command= entre guillemets n'est pas une commande : refusée" 1 \
  "$(rc bash "$CLE" verifier "$T/virgule-guillemets" --toutes-bornees)"
bash "$CLE" fusionner "$T/virgule-guillemets" "$T/nue" "$O" > "$T/f7" 2>/dev/null
verifier "… et la fusion la borne" "$O,from=\"10.0.0.1,command=x\" $B" "$(sed -n 1p "$T/f7")"
printf 'COMMAND="/etc/selfkeyguard/selfrecover-secours.sh" %s\n' "$B" > "$T/majuscules"
verifier "COMMAND= en majuscules est une commande, comme pour le serveur" 0 \
  "$(rc bash "$CLE" verifier "$T/majuscules" --toutes-bornees)"
printf 'no-pty %s\n' "$B" > "$T/no-pty"
bash "$CLE" fusionner "$T/no-pty" "$T/nue" "$O" > "$T/f8" 2>/dev/null
verifier "⭐ shell fermé : no-pty ôté de la clé qu'on borne" "$O $B" "$(sed -n 1p "$T/f8")"
printf '%s,no-pty %s\n' "$O" "$B" > "$T/notre-no-pty"
bash "$CLE" fusionner "$T/notre-no-pty" "$T/nue" "$O" > "$T/f9" 2> "$T/f9.bilan"
verifier "… et de la ligne déjà bornée sur le secours" "$O $B" "$(sed -n 1p "$T/f9")"
verifier "… le bilan le dit" oui "$(grep -q 'restrict ôté de 1 ligne' "$T/f9.bilan" && echo oui || echo non)"
printf 'command="/bin/sh" %s\n' "$B" > "$T/sh"
verifier "⭐ une clé bornée sur une autre commande est listée" \
  "$(printf '%s' "${B% *}" | sha256sum | cut -c1-16)	/bin/sh" "$(bash "$CLE" bornees-ailleurs "$T/sh" "$O" 2>&1)"
verifier "… et pas celle bornée sur le secours" "" "$(bash "$CLE" bornees-ailleurs "$T/fusion" "$O" 2>&1)"
printf '# local\n%s,%s\n' "$O" "$A" > "$T/virgule-062"
bash "$CLE" fusionner "$T/virgule-062" "$T/nue" "$O" > "$T/f10" 2> "$T/f10.bilan"
verifier "⭐ la ligne à virgule de la 0.6.2 est remplacée par la clé bien formée" "# local|$O $A" \
  "$(sed -n 1p "$T/f10")|$(sed -n 2p "$T/f10")"
verifier "… le résultat passe la relecture" 0 "$(rc bash "$CLE" verifier "$T/f10" --toutes-bornees)"
printf 'restrict %s\n' "$B" > "$T/restrict"
bash "$CLE" fusionner "$T/restrict" "$T/nue" "$O" > "$T/f12" 2>/dev/null
verifier "⭐ restrict (qui coupe le PTY comme no-pty) ôté de la clé qu'on borne" "$O $B" "$(sed -n 1p "$T/f12")"
printf '%s,command="/bin/sh" %s\n' "$O" "$B" > "$T/deux-commandes"
verifier "⭐ deux command= sur une ligne : refusée (le serveur rejette la ligne)" 1 \
  "$(rc bash "$CLE" verifier "$T/deux-commandes" --toutes-bornees)"
printf 'command="echo \\"a b\\"" %s\n' "$B" > "$T/echappes"
verifier "⭐ une command= à guillemets échappés se lit, comme OpenSSH la lit" 0 \
  "$(rc bash "$CLE" verifier "$T/echappes" --toutes-bornees)"
printf '%s\n%s,%s\n' "$O $A" "$O" "$B" > "$T/etrangere"
bash "$CLE" fusionner "$T/etrangere" "$T/nue" "$O" > "$T/f11" 2>/dev/null
verifier "une ligne illisible d'une AUTRE clé reste telle quelle (refusée ensuite)" 1 \
  "$(rc bash "$CLE" verifier "$T/f11")"

echo "▸ le câblage — install.sh et INSTALL.md passent par cle-amorcage.sh"
verifier "install.sh exige cle-amorcage.sh parmi ses fichiers" oui \
  "$(grep -qE 'format-slot\.sh cle-amorcage\.sh; do' "$INSTALLSH" && echo oui || echo non)"
verifier "install.sh fusionne par cle-amorcage.sh" oui \
  "$(grep -qF 'cle-amorcage.sh" fusionner "$AK" "$SSH_PUBKEY"' "$INSTALLSH" && echo oui || echo non)"
verifier "install.sh relit la ligne avant de remplacer le fichier" oui \
  "$(grep -qF 'cle-amorcage.sh" verifier "$TMP/ak.voulu"' "$INSTALLSH" && echo oui || echo non)"
verifier "shell fermé : install.sh exige chaque clé bornée à la relecture" oui \
  "$(grep -qF 'bornees=(--toutes-bornees)' "$INSTALLSH" && echo oui || echo non)"
verifier "install.sh n'assemble plus la ligne lui-même" 0 "$(grep -cF 'print o ","' "$INSTALLSH")"
verifier "la vérification finale exige le script de secours" oui \
  "$(grep -qF 'sbin/dropbear selfkeyguard/selfrecover-secours' "$INSTALLSH" && echo oui || echo non)"
verifier "⭐ INSTALL.md §8b : la ligne s'assemble avec une espace" oui \
  "$(grep -qF "printf '%s %s\\n' \"\$O\"" "$INSTALLMD" && echo oui || echo non)"
verifier "⭐ INSTALL.md : plus aucune virgule entre options et clé" 0 "$(grep -cF "printf '%s,%s" "$INSTALLMD")"
verifier "INSTALL.md §8b : la ligne est relue avant la régénération" oui \
  "$(grep -qF 'bash cle-amorcage.sh verifier /etc/dropbear/initramfs/authorized_keys' "$INSTALLMD" && echo oui || echo non)"

echo "▸ le port du §8b — la ligne d'INSTALL.md, rejouée sur chaque forme de dropbear.conf"
LIGNE_PORT="$(grep -m1 '^PORT="\$(sed -n ' "$INSTALLMD")"
port_lu() {  # port_lu <contenu de dropbear.conf> : le port que le bloc garde
  printf '%s\n' "$1" > "$T/dropbear.conf"
  # shellcheck disable=SC2034  # DB : lu par la ligne d'INSTALL.md que l'eval rejoue
  ( DB="$T/dropbear.conf"; PORT=""; eval "$LIGNE_PORT"; printf '%s' "${PORT:-2222}" )
}
verifier "la ligne du port est dans INSTALL.md" oui "$([ -n "$LIGNE_PORT" ] && echo oui || echo non)"
verifier "-p 4748 entre guillemets doubles" 4748 "$(port_lu 'DROPBEAR_OPTIONS="-p 4748 -s -j -k -I 300"')"
verifier "-p4748 collé" 4748 "$(port_lu 'DROPBEAR_OPTIONS="-p4748 -s -j"')"
verifier "guillemets simples, -p en dernier" 4748 "$(port_lu "DROPBEAR_OPTIONS='-s -j -p 4748'")"
verifier "derrière export" 4748 "$(port_lu 'export DROPBEAR_OPTIONS="-p 4748 -s"')"
verifier "ligne en retrait" 4748 "$(port_lu '  DROPBEAR_OPTIONS="-p 4748 -s"')"
verifier "adresse et port" 0.0.0.0:4748 "$(port_lu 'DROPBEAR_OPTIONS="-p 0.0.0.0:4748 -s"')"
verifier "valeur sans guillemets" 4748 "$(port_lu 'DROPBEAR_OPTIONS=-p4748')"
verifier "ligne commentée : le port par défaut" 2222 "$(port_lu '#DROPBEAR_OPTIONS="-p 9999"')"
verifier "aucun -p : le port par défaut" 2222 "$(port_lu 'DROPBEAR_OPTIONS="-s -j -k"')"
verifier "⭐ -b banner-prod après le port : le port, pas « rod »" 4748 \
  "$(port_lu 'DROPBEAR_OPTIONS="-p 4748 -b /etc/dropbear/banner-prod"')"
verifier "⭐ -P …/dropbear-pre.pid après le port : le port" 4748 \
  "$(port_lu 'DROPBEAR_OPTIONS="-p 4748 -P /run/dropbear-pre.pid"')"
verifier "⭐ banner-prod sans aucun port : le port par défaut" 2222 \
  "$(port_lu 'DROPBEAR_OPTIONS="-s -b /etc/dropbear/banner-prod"')"
verifier "⭐ un port en variable : gardé tel quel" '${PORT_SECOURS}' "$(port_lu 'DROPBEAR_OPTIONS="-p ${PORT_SECOURS} -s"')"
verifier "⭐ un port en nom de service : gardé" ssh "$(port_lu 'DROPBEAR_OPTIONS="-s -p ssh"')"
verifier "⭐ -p au bout d'un groupe d'options" 4748 "$(port_lu 'DROPBEAR_OPTIONS="-jksp 4748 -I 300"')"
verifier "adresse IPv6 entre crochets et port" '[::]:4748' "$(port_lu 'DROPBEAR_OPTIONS="-p [::]:4748"')"
verifier "-P (fichier de PID) n'est pas -p" 2222 "$(port_lu 'DROPBEAR_OPTIONS="-P /run/dropbear.pid"')"
verifier "⭐ un commentaire en fin de ligne qui cite un ancien port : le port de la ligne" 4748 \
  "$(port_lu 'DROPBEAR_OPTIONS="-p 4748" # ancien : -sjkp 22')"
verifier "⭐ un -p dans la commande forcée : pas un port" 4748 \
  "$(port_lu "DROPBEAR_OPTIONS=\"-p 4748 -s -c 'mkdir -p /run/secours'\"")"
verifier "⭐ -Ip 300 : -I prend une valeur, ce n'est pas un port" 4748 "$(port_lu 'DROPBEAR_OPTIONS="-p 4748 -Ip 300"')"
verifier "la commande forcée courante : le port gardé" 2222 "$(port_lu 'DROPBEAR_OPTIONS="-p 2222 -s -c cryptroot-unlock"')"

echo
if [ "$echec" -eq 0 ]; then
  echo "✅ $total/$total — la ligne d'amorçage se pose lisible, et une ligne illisible est refusée."
  exit 0
else
  echo "❌ $echec échec(s) sur $total"
  exit 1
fi
