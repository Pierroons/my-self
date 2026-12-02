#!/usr/bin/env bash
# La ligne de clé du dropbear d'amorçage, posée et relue comme le serveur SSH la lit.
#
# 🔑 **Pourquoi ce script existe.** Une ligne de `authorized_keys` porte ses options,
# puis UNE ESPACE, puis le type de clé :
#
#     command="…/selfrecover-secours.sh",no-port-forwarding ssh-ed25519 AAAA…
#
# Une virgule à la place de l'espace fait lire le type de clé comme une option : la
# ligne ne désigne plus aucune clé, et la machine reste injoignable au démarrage, ce
# qui ne se découvre qu'au redémarrage, sur une machine souvent sans écran.
# `install.sh` et `INSTALL.md` (§8b) ont posé cette virgule jusqu'à la 0.6.2, et le
# contre-témoin d'`install.sh`, qui comptait des motifs, la laissait passer. Un seul
# fichier assemble désormais la ligne, et rien ne la remplace sans l'avoir relue.
#
#   borner <authorized_keys> <options>
#       écrit sur la sortie le fichier avec <options> devant chaque clé : une espace
#       devant une clé nue, une virgule devant des options déjà présentes. Une clé qui
#       porte déjà un `command=` passe telle quelle : lui en ajouter un second ferait
#       rejeter la ligne par le serveur. Les commentaires et les lignes vides passent
#       tels quels.
#
#   fusionner <authorized_keys en place> <clés à poser> [<options>]
#       écrit sur la sortie le fichier en place, chaque ligne gardée, puis chaque clé à
#       poser qui n'y est pas encore. Une clé se reconnaît à son type et à sa partie
#       base64, pas à ses options ni à son commentaire. Avec <options>, chaque clé qui
#       n'a pas de `command=`, gardée ou ajoutée, reçoit <options> devant elle : une
#       seule clé sans `command=` rend un shell à qui la détient ; et `no-pty` est ôté
#       des lignes bornées sur la commande de <options>. Une ligne illisible qui porte la
#       partie base64 d'une clé à poser (la ligne à virgule de la 0.6.2) est remplacée
#       par la clé bien formée. Un fichier en place absent se lit vide. Le bilan va sur
#       la sortie d'erreur.
#
#   bornees-ailleurs <authorized_keys> <options>
#       liste les clés bornées sur une autre commande que celle de <options> : une
#       ligne par clé, son empreinte (16 caractères), une tabulation, sa commande.
#
#   verifier <authorized_keys> [--toutes-bornees]
#       chaque ligne de clé est-elle lisible ? Sa forme d'abord — des options sans
#       blanc hors guillemets, une espace, un type de clé connu, la clé en base64 —,
#       puis sa lecture par `ssh-keygen` quand il est installé. Refuse un fichier sans
#       aucune clé : personne n'entrerait au démarrage. Avec --toutes-bornees, refuse
#       aussi toute clé dont les options n'ont pas de `command=`.
#
# Les options se lisent comme le serveur SSH les lit : séparées par des virgules hors
# des guillemets, leur nom sans casse. `from="10.0.0.1,command=x"` n'a pas de commande.
#
# Sortie : 0 si conforme ; 1 si refusé (les lignes fautives sont nommées) ; 2 si mal appelé.
set -uo pipefail

refus() { printf '❌ %s\n' "$*" >&2; exit 1; }
usage() {
  echo "usage : $0 borner <authorized_keys> <options>" >&2
  echo "        $0 fusionner <authorized_keys en place> <clés à poser> [<options>]" >&2
  echo "        $0 bornees-ailleurs <authorized_keys> <options>" >&2
  echo "        $0 verifier <authorized_keys> [--toutes-bornees]" >&2
  exit 2
}

TYPES='ssh-ed25519|ssh-rsa|ssh-dss|ecdsa-sha2-nistp256|ecdsa-sha2-nistp384|ecdsa-sha2-nistp521|sk-ssh-ed25519@openssh\.com|sk-ecdsa-sha2-nistp256@openssh\.com'
CLE="($TYPES)[[:space:]]+[A-Za-z0-9+/]+={0,3}([[:space:]].*)?$"
CLE_NUE="^$CLE"
AVEC_OPTIONS="^([^[:space:]\"]|\"([^\"\\\\]|\\\\.)*\")+[[:space:]]+$CLE"
VIDE_OU_COMMENTAIRE='^[[:space:]]*(#|$)'
# Une valeur entre guillemets peut porter un guillemet échappé (\"), comme OpenSSH le lit.
OPTIONS_PUIS_RESTE='^(([^[:space:]"]|"([^"\\]|\\.)*")+)[[:space:]]+(.*)$'
TYPE_ET_BASE64="^($TYPES)[[:space:]]+([A-Za-z0-9+/]+={0,3})"

# decoupe <ligne> : pose OPTS (vide pour une clé nue), CLE (la ligne à partir du type de
# clé) et ID (le type et la partie base64, ce qui désigne la clé). Rend 1 pour une ligne
# qui ne se lit pas comme une clé.
decoupe() {
  local reste="$1"
  OPTS=""
  if ! [[ "$reste" =~ $CLE_NUE ]]; then
    [[ "$reste" =~ $OPTIONS_PUIS_RESTE ]] || return 1
    OPTS="${BASH_REMATCH[1]}"; reste="${BASH_REMATCH[4]}"
    [[ "$reste" =~ $CLE_NUE ]] || return 1
  fi
  CLE_PART="$reste"
  [[ "$reste" =~ $TYPE_ET_BASE64 ]] || return 1
  ID="${BASH_REMATCH[1]} ${BASH_REMATCH[2]}"
}
# Les options une par ligne : une virgule entre guillemets ne sépare rien.
UNE_OPTION='^(([^,"]|"([^"\\]|\\.)*")*)(,(.*))?$'
options_une_par_ligne() {  # options_une_par_ligne <options>
  local reste="$1"
  while [ -n "$reste" ]; do
    [[ "$reste" =~ $UNE_OPTION ]] || { printf '%s\n' "$reste"; return 0; }
    printf '%s\n' "${BASH_REMATCH[1]}"
    [ -n "${BASH_REMATCH[4]}" ] || return 0
    reste="${BASH_REMATCH[5]}"
  done
}
# La commande que porte une liste d'options, guillemets ôtés ; rend 1 s'il n'y en a pas.
commande_de() {  # commande_de <options>
  local o
  while IFS= read -r o; do
    if [[ "${o,,}" == command=* ]]; then
      o="${o#*=}"; o="${o#\"}"; o="${o%\"}"
      printf '%s\n' "$o"; return 0
    fi
  done < <(options_une_par_ligne "$1")
  return 1
}
a_commande() { commande_de "$OPTS" >/dev/null; }
# no-pty, ou restrict, qui l'implique. Un here-string et non un tube : sous pipefail,
# `grep -q` qui sort au premier motif fait échouer l'écrivain, et l'option présente se
# lirait absente.
a_no_pty() { grep -qixE 'no-pty|restrict' <<<"$(options_une_par_ligne "$OPTS")"; }
# Le nombre de command= d'une ligne : le serveur rejette une ligne qui en porte deux.
nb_commandes() { grep -ciE '^command=' <<<"$(options_une_par_ligne "$OPTS")" || true; }
# La ligne sans no-pty ni restrict : sans PTY, `stty -echo` ne coupe rien au menu du
# secours, et la passphrase native s'afficherait en clair à la saisie.
sans_no_pty() {  # sans_no_pty : la ligne courante (OPTS, CLE_PART) sans l'option no-pty
  local o garde=""
  while IFS= read -r o; do
    [[ "${o,,}" == no-pty || "${o,,}" == restrict ]] && continue
    garde="${garde:+$garde,}$o"
  done < <(options_une_par_ligne "$OPTS")
  if [ -n "$garde" ]; then printf '%s %s\n' "$garde" "$CLE_PART"; else printf '%s\n' "$CLE_PART"; fi
}
empreinte() { printf '%s' "$1" | sha256sum | cut -c1-16; }
# Une espace devant une clé nue, une virgule devant des options déjà présentes.
borne_ligne() {  # borne_ligne <ligne> <options>
  local ligne="$1" options="$2"
  if [[ "$ligne" =~ $CLE_NUE ]]; then
    printf '%s %s\n' "$options" "$ligne"
  else
    printf '%s,%s\n' "$options" "$ligne"
  fi
}

borner() {
  local fichier="$1" options="$2" ligne
  [ -r "$fichier" ] || refus "illisible : $fichier"
  [ -n "$options" ] || refus "options vides : rien à poser."
  while IFS= read -r ligne || [ -n "$ligne" ]; do
    if [[ "$ligne" =~ $VIDE_OU_COMMENTAIRE ]] || { decoupe "$ligne" && a_commande; }; then
      printf '%s\n' "$ligne"
    else
      borne_ligne "$ligne" "$options"
    fi
  done < "$fichier"
}

fusionner() {
  local en_place="$1" a_poser="$2" options="${3:-}" notre="" ligne n=0 vues="|" blobs="|" b
  local ajoutees=0 bornees=0 reparees=0 sans_pty=0 cles=0 bilan
  [ -r "$a_poser" ] || refus "illisible : $a_poser"
  if [ -n "$options" ]; then
    notre="$(commande_de "$options")" || refus "options sans command= : rien à borner."
  fi
  # Les clés à poser sont lues avant que rien ne s'écrive : un refus à mi-chemin
  # laisserait une sortie tronquée.
  while IFS= read -r ligne || [ -n "$ligne" ]; do
    n=$((n + 1))
    [[ "$ligne" =~ $VIDE_OU_COMMENTAIRE ]] && continue
    decoupe "$ligne" || refus "ligne $n de $a_poser illisible : aucune clé n'y est désignée."
    blobs="$blobs${ID#* }|"; cles=$((cles + 1))
  done < "$a_poser"
  [ "$cles" -gt 0 ] || refus "aucune clé dans $a_poser : rien à poser."
  if [ -e "$en_place" ]; then
    [ -r "$en_place" ] || refus "illisible : $en_place"
    while IFS= read -r ligne || [ -n "$ligne" ]; do
      if decoupe "$ligne"; then
        vues="$vues$ID|"
        if [ -n "$options" ] && ! a_commande; then
          ligne="$(borne_ligne "$(sans_no_pty)" "$options")"; bornees=$((bornees + 1))
        elif [ -n "$options" ] && [ "$(commande_de "$OPTS")" = "$notre" ] && a_no_pty; then
          ligne="$(sans_no_pty)"; sans_pty=$((sans_pty + 1))
        fi
      elif ! [[ "$ligne" =~ $VIDE_OU_COMMENTAIRE ]]; then
        # Illisible, mais elle porte une clé à poser : c'est cette clé mal formée (la
        # virgule de la 0.6.2). Elle est retirée, et la clé bien formée s'ajoute plus bas.
        for b in ${blobs//|/ }; do
          if [[ "$ligne" == *"$b"* ]]; then reparees=$((reparees + 1)); continue 2; fi
        done
      fi
      printf '%s\n' "$ligne"
    done < "$en_place"
  fi
  while IFS= read -r ligne || [ -n "$ligne" ]; do
    decoupe "$ligne" || continue
    case "$vues" in *"|$ID|"*) continue ;; esac
    vues="$vues$ID|"
    if [ -n "$options" ] && ! a_commande; then ligne="$(borne_ligne "$(sans_no_pty)" "$options")"; fi
    printf '%s\n' "$ligne"; ajoutees=$((ajoutees + 1))
  done < "$a_poser"
  bilan="$ajoutees clé(s) ajoutée(s), $bornees bornée(s)"
  [ "$reparees" -eq 0 ] || bilan="$bilan, $reparees ligne(s) illisible(s) remplacée(s)"
  [ "$sans_pty" -eq 0 ] || bilan="$bilan, no-pty ou restrict ôté de $sans_pty ligne(s)"
  printf '%s\n' "$bilan" >&2
}

bornees_ailleurs() {
  local fichier="$1" options="$2" notre ligne c
  [ -r "$fichier" ] || refus "illisible : $fichier"
  notre="$(commande_de "$options")" || refus "options sans command= : rien à comparer."
  while IFS= read -r ligne || [ -n "$ligne" ]; do
    decoupe "$ligne" || continue
    c="$(commande_de "$OPTS")" || continue
    [ "$c" = "$notre" ] || printf '%s\t%s\n' "$(empreinte "$ID")" "$c"
  done < "$fichier"
}

verifier() {
  local fichier="$1" bornees="${2:-}" ligne n=0 cles=0 fautives="" nues="" doubles="" keygen="" essai
  [ -r "$fichier" ] || refus "illisible : $fichier"
  command -v ssh-keygen >/dev/null 2>&1 && keygen=oui
  essai="$(mktemp)" || refus "mktemp a échoué."
  while IFS= read -r ligne || [ -n "$ligne" ]; do
    n=$((n+1))
    [[ "$ligne" =~ $VIDE_OU_COMMENTAIRE ]] && continue
    cles=$((cles+1))
    if ! [[ "$ligne" =~ $CLE_NUE || "$ligne" =~ $AVEC_OPTIONS ]]; then
      fautives="$fautives $n"
      continue
    fi
    if [ -n "$bornees" ] && { ! decoupe "$ligne" || ! a_commande; }; then nues="$nues $n"; fi
    if decoupe "$ligne" && [ "$(nb_commandes)" -gt 1 ]; then doubles="$doubles $n"; fi
    if [ -n "$keygen" ]; then
      printf '%s\n' "$ligne" > "$essai"
      ssh-keygen -l -f "$essai" >/dev/null 2>&1 || fautives="$fautives $n"
    fi
  done < "$fichier"
  rm -f "$essai"
  [ "$cles" -gt 0 ] || refus "aucune clé dans $fichier : personne n'entrerait au démarrage."
  [ -z "$fautives" ] || refus "ligne(s)$fautives illisible(s) dans $fichier : la clé n'ouvrirait pas, et la machine serait injoignable au démarrage."
  [ -z "$nues" ] || refus "ligne(s)$nues sans command= dans $fichier : la clé rendrait un shell au démarrage."
  [ -z "$doubles" ] || refus "ligne(s)$doubles à plusieurs command= dans $fichier : le serveur rejette la ligne, la clé n'ouvrirait rien."
  if [ -n "$keygen" ]; then
    printf '✓ %d clé(s) lisible(s) dans %s (forme, et lecture par ssh-keygen)\n' "$cles" "$fichier"
  else
    printf '✓ %d clé(s) de forme lisible dans %s (ssh-keygen absent : forme seule)\n' "$cles" "$fichier"
  fi
}

VERBE="${1:-}"
[ $# -ge 1 ] && shift
case "$VERBE" in
  borner)    [ $# -eq 2 ] || usage; borner "$1" "$2" ;;
  fusionner) [ $# -eq 2 ] || [ $# -eq 3 ] || usage; fusionner "$@" ;;
  bornees-ailleurs) [ $# -eq 2 ] || usage; bornees_ailleurs "$1" "$2" ;;
  verifier)
    case "$#:${2:-}" in
      1:) verifier "$1" ;;
      2:--toutes-bornees) verifier "$1" oui ;;
      *) usage ;;
    esac ;;
  *) usage ;;
esac
