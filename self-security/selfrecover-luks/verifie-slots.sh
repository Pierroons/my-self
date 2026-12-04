#!/usr/bin/env bash
# La phrase Recover ouvre-t-elle, aujourd'hui, chaque volume qui l'a enrôlée ? Et quel
# secret ouvre quel slot ?
#
# 🔑 **Pourquoi ce script existe.** install.sh dit un slot enrôlé quand le marqueur
# `format-slot` porte son volume : la ligne n'est écrite qu'après la preuve, le jour de
# l'enrôlement. Elle ne dit rien d'aujourd'hui — un slot retiré depuis, un en-tête
# restauré d'une copie antérieure, et le marqueur reste. La seule autre preuve est un
# redémarrage, et c'est précisément le geste qui enferme dehors s'il échoue. Ce script
# pose la question depuis le système en marche, sans rien ouvrir ni écrire.
#
#   --eprouve     (défaut) la phrase Recover ouvrirait-elle chaque volume enrôlé ? Une
#                 phrase fausse doit être refusée sur chacun : sans cette contre-épreuve,
#                 un « ouvre » ne se distingue pas d'un test qui répond toujours oui.
#   --inventaire  quel secret ouvre quel slot : une phrase native, la phrase Recover (au
#                 format inscrit, ou à l'autre — le résidu d'un enrôlement antérieur), le
#                 fichier-clé de la crypttab, ou rien de ce qu'on a donné.
#
# Le label et le format ne se supposent pas : le label est la déclaration
# LABEL_DERIVATION du keyscript en service, le format de chaque volume celui que
# format-slot.sh lit au marqueur (repli sur le format du keyscript, dit comme tel), la
# longueur de clé celle que format-slot.sh tient de cryptsetup.
#
# Usage  : bash verifie-slots.sh [--eprouve|--inventaire]   (en root ; les phrases sur
#          l'entrée standard, sans écho)
# Sortie : --eprouve    0 si chaque volume enrôlé ouvre et refuse la phrase fausse ;
#                       1 si un volume enrôlé refuse ; 2 si la contre-épreuve échoue ou si
#                       la configuration ne se lit pas.
#          --inventaire 0 si chaque slot a son secret ; 1 si un slot est inconnu ou un
#                       résidu ; 2 si la configuration ne se lit pas.
set -uo pipefail
# cryptsetup vit dans /sbin, absent du PATH d'un shell non interactif. Ajouté en
# TÊTE, comme dans format-slot.sh ; un banc nomme ses doublures par SELFRECOVER_OUTILS.
export PATH="${SELFRECOVER_OUTILS:+$SELFRECOVER_OUTILS:}/usr/sbin:/sbin:$PATH"
fin() { printf '%s\n' "$*" >&2; exit 2; }
[ -z "${SELFRECOVER_OUTILS:-}" ] || [ "$(id -u)" != 0 ] || fin "SELFRECOVER_OUTILS est une variable de banc : refusée en root."
[ "$(id -u)" = 0 ] || [ -n "${SELFRECOVER_OUTILS:-}" ] || fin "À lancer en root : lire un en-tête LUKS le demande."

HERE="$(cd "$(dirname "$0")" && pwd)"
SKG="${SKG:-/etc/selfkeyguard}"
CRYPTTAB="${CRYPTTAB:-/etc/crypttab}"
KEYSCRIPT="$SKG/selfrecover-keyscript.sh"
SALT="$SKG/selfrecover_salt"
BIN="$SKG/selfrecover_derive_c"
# La table des formats : celle qui accompagne cet outil, sinon celle de la machine.
# Celle qu'une version antérieure a posée dans $SKG ne connaît pas les verbes lus
# ici, et l'outil sortait en 2 sur la machine même où il sert avant une mise à jour.
FMT="$HERE/format-slot.sh"; [ -r "$FMT" ] || FMT="$SKG/format-slot.sh"
MODE="${1:---eprouve}"
case "$MODE" in --eprouve|--inventaire) ;; *) fin "usage : $0 [--eprouve|--inventaire]" ;; esac

for f in "$KEYSCRIPT" "$SALT" "$BIN" "$FMT" "$CRYPTTAB"; do
  [ -r "$f" ] || fin "absent ou illisible : $f — SelfRecover-LUKS n'est pas déployé ici, ou pas en entier."
done

# Le label que le keyscript déclare, une fois et une seule : celui sous lequel le
# démarrage dérive (tests/test_label_derivation.sh garde la même déclaration).
LABEL="$(sed -nE 's/^LABEL_DERIVATION=([A-Za-z0-9_-]+)$/\1/p' "$KEYSCRIPT")"
[ -n "$LABEL" ] && [ "$(grep -c . <<<"$LABEL")" = 1 ] \
  || fin "le keyscript $KEYSCRIPT ne déclare pas un label de dérivation, et un seul (LABEL_DERIVATION=)."
FORMAT_KS="$(bash "$FMT" format "$KEYSCRIPT" 2>&1)" || fin "$FORMAT_KS"

# Le format d'un volume : celui du marqueur, sinon celui du keyscript (dit comme tel).
format_de() {  # format_de <volume> : pose FMT_VOL et ORIGINE
  local f c=0
  f="$(bash "$FMT" enrole "$1" "$SKG" 2>/dev/null)" || c=$?
  if [ "$c" = 0 ]; then FMT_VOL="$f"; ORIGINE="marqueur"; return 0; fi
  [ "$c" = 3 ] || return 1
  FMT_VOL="$FORMAT_KS"; ORIGINE="pas au marqueur : format du keyscript"
}
autre_format() { [ "$1" = hex ] && echo raw || echo hex; }
enrole() { bash "$FMT" enrole "$1" "$SKG" >/dev/null 2>&1; }

lire_secret() {  # lire_secret <invite> : la saisie telle quelle, blancs de bord compris
  local r
  printf '%s : ' "$1" >&2
  stty -echo 2>/dev/null; IFS= read -r r || true; stty echo 2>/dev/null; printf '\n' >&2
  printf '%s' "$r"
}

# printf '%s' et jamais echo : un \n final ferait partie du keyfile et changerait la clé.
derive() { printf '%s' "$1" | "$BIN" --salt-file "$SALT" --label "$LABEL" --format "$2"; }
# Le code de cryptsetup distingue le refus d'une phrase (2) de tout le reste : un
# dérivateur, une table ou un cryptsetup en échec rend « l'épreuve n'a pas eu lieu »,
# jamais « refusée ». Confondus, une contre-épreuve qui n'a rien éprouvé passait pour
# un test qui discrimine.
REFUSEE=1; IMPOSSIBLE=3
ouvre() {  # ouvre <volume> <phrase> <format> [slot] : 0 ouvre, $REFUSEE, ou $IMPOSSIBLE
  local kfs etats
  kfs="$(bash "$FMT" taille "$3")" || return "$IMPOSSIBLE"
  derive "$2" "$3" | cryptsetup open --test-passphrase --key-file=- --keyfile-size="$kfs" \
    ${4:+--key-slot "$4"} "$1" >/dev/null 2>&1
  etats=("${PIPESTATUS[@]}")
  [ "${etats[0]}" = 0 ] || return "$IMPOSSIBLE"
  case "${etats[1]}" in 0) return 0 ;; 2) return "$REFUSEE" ;; *) return "$IMPOSSIBLE" ;; esac
}
cs_essai() {  # cs_essai <cryptsetup open --test-passphrase …> : même partage, sans dérivation
  local r=0
  cryptsetup open --test-passphrase "$@" >/dev/null 2>&1 || r=$?
  case "$r" in 0) return 0 ;; 2) return "$REFUSEE" ;; *) return "$IMPOSSIBLE" ;; esac
}

# La source d'une ligne de crypttab, rendue en chemin ; vide si elle ne se résout pas.
resout() {
  case "$1" in
    UUID=*)     echo "/dev/disk/by-uuid/${1#UUID=}" ;;
    PARTUUID=*) echo "/dev/disk/by-partuuid/${1#PARTUUID=}" ;;
    LABEL=*)    echo "/dev/disk/by-label/${1#LABEL=}" ;;
    /*)         echo "$1" ;;
    *)          echo "" ;;
  esac
}

# Les volumes LUKS de la crypttab : nom, chemin, fichier-clé. Les autres lignes (swap
# chiffré à la volée, source introuvable) sont nommées, jamais comptées.
VOLUMES=()
while read -r nom src kf _; do
  [ -n "$nom" ] && [ "${nom:0:1}" != "#" ] || continue
  dev="$(resout "$src")"
  if [ -z "$dev" ] || ! cryptsetup isLuks "$dev" >/dev/null 2>&1; then
    echo "  ignoré : $nom ($src) — pas un volume LUKS lisible ici"
    continue
  fi
  VOLUMES+=("$nom|$dev|${kf:-none}")
  UUIDS_VUS="${UUIDS_VUS:-} $(cryptsetup luksUUID "$dev" 2>/dev/null)"
done < "$CRYPTTAB"
[ "${#VOLUMES[@]}" -gt 0 ] || fin "aucun volume LUKS lisible dans $CRYPTTAB."

echo "label de dérivation : $LABEL · keyscript : format $FORMAT_KS · table : $FMT"
# Un volume inscrit au marqueur qu'aucune ligne lisible de la crypttab ne désigne ici
# (sans ligne, ou son support débranché) n'est pas visité : il se nomme, pour qu'aucun
# verdict ne parle de lui.
if [ -r "$SKG/format-slot" ]; then
  while read -r u _; do
    [ -n "$u" ] || continue
    case " ${UUIDS_VUS:-} " in *" $u "*) ;; *) echo "  NON VISITÉ : le volume UUID=$u est inscrit au marqueur, et aucune ligne lisible de $CRYPTTAB ne le désigne ici (absente, ou son support débranché)" ;; esac
  done < "$SKG/format-slot"
fi
echo

# ---------------------------------------------------------------- --eprouve
if [ "$MODE" = --eprouve ]; then
  PASS="$(lire_secret "Passphrase Recover-LUKS à éprouver")"
  ok=0; total=0; faux_ouvre=""; sans_epreuve=""
  echo "=== la phrase Recover ouvre-t-elle chaque volume enrôlé de la crypttab ? ==="
  for v in "${VOLUMES[@]}"; do
    IFS='|' read -r nom dev _ <<<"$v"
    # Un volume se juge s'il est au marqueur, ou si une ligne de la crypttab le donne
    # au keyscript (une pose antérieure au marqueur).
    if ! enrole "$dev" && [ -z "$(awk -v n="$nom" '$1 == n && /keyscript=[^,]*selfrecover-keyscript/' "$CRYPTTAB")" ]; then
      echo "  $nom : pas de slot Recover inscrit — non éprouvé"
      continue
    fi
    format_de "$dev" || { echo "  $nom : marqueur illisible — non éprouvé"; total=$((total + 1)); continue; }
    total=$((total + 1))
    r=0; ouvre "$dev" "$PASS" "$FMT_VOL" || r=$?
    case "$r" in
      0) echo "  $nom : OUVRE   (format $FMT_VOL, $ORIGINE)"; ok=$((ok + 1)) ;;
      "$REFUSEE") echo "  $nom : refuse  (format $FMT_VOL, $ORIGINE)" ;;
      *) echo "  $nom : ÉPREUVE IMPOSSIBLE — le dérivateur ou cryptsetup a échoué"; sans_epreuve="$sans_epreuve $nom" ;;
    esac
    # La contre-épreuve, sur CE volume : une phrase fausse doit y être refusée.
    r=0; ouvre "$dev" "$PASS-temoin-faux-$$" "$FMT_VOL" || r=$?
    case "$r" in
      0) faux_ouvre="$faux_ouvre $nom" ;;
      "$REFUSEE") ;;
      *) sans_epreuve="$sans_epreuve $nom(contre-épreuve)" ;;
    esac
  done
  echo
  echo "=== contre-épreuve : une phrase fausse doit être refusée sur chaque volume éprouvé ==="
  if [ -n "$faux_ouvre" ]; then
    echo "  🔴 une phrase fausse est acceptée sur :$faux_ouvre — ce test ne vaut rien."
    exit 2
  fi
  if [ -n "$sans_epreuve" ]; then
    echo "  🔴 l'épreuve n'a pas eu lieu sur :$sans_epreuve — un outil a échoué, rien n'est prouvé."
    exit 2
  fi
  echo "  refusée partout : le test discrimine."
  echo
  if [ "$total" -gt 0 ] && [ "$ok" = "$total" ]; then
    echo "RÉSULTAT : $ok/$total — la phrase Recover ouvre chaque volume enrôlé de la crypttab."
    exit 0
  fi
  echo "RÉSULTAT : $ok/$total — NE PAS se fier au redémarrage en l'état."
  exit 1
fi

# ---------------------------------------------------------------- --inventaire
RECOVER="$(lire_secret "Passphrase Recover-LUKS")"
echo "Phrases natives, une par ligne, ligne vide pour finir :" >&2
NATIVES=()
while :; do
  n="$(lire_secret "  native ${#NATIVES[@]}")"
  [ -n "$n" ] || break
  NATIVES+=("$n")
done
a_signaler=0; sans_epreuve=""
for v in "${VOLUMES[@]}"; do
  IFS='|' read -r nom dev kf <<<"$v"
  format_de "$dev" || { FMT_VOL="$FORMAT_KS"; ORIGINE="marqueur illisible : format du keyscript"; }
  autre="$(autre_format "$FMT_VOL")"
  echo; echo "=== $nom ($dev) — format Recover attendu : $FMT_VOL ($ORIGINE) ==="
  # Les slots actifs, LUKS2 (« N: luks2 ») comme LUKS1 (« Key Slot N: ENABLED ») ; luksDump
  # numérote aussi ses segments et ses condensés, qui ne sont pas des slots.
  recover_vus=0
  for s in $(cryptsetup luksDump "$dev" 2>/dev/null \
             | sed -nE 's/^  ([0-9]+): luks2$/\1/p; s/^Key Slot ([0-9]+): ENABLED$/\1/p'); do
    quoi=""
    for i in "${!NATIVES[@]}"; do
      r=0; cs_essai --key-slot "$s" --key-file=- "$dev" < <(printf '%s' "${NATIVES[$i]}") || r=$?
      [ "$r" != "$IMPOSSIBLE" ] || sans_epreuve=1
      [ "$r" != 0 ] || { quoi="NATIVE n°$i"; break; }
    done
    r=0; [ -n "$quoi" ] || ouvre "$dev" "$RECOVER" "$FMT_VOL" "$s" || r=$?
    [ "$r" != "$IMPOSSIBLE" ] || sans_epreuve=1
    if [ -z "$quoi" ] && [ "$r" = 0 ]; then
      recover_vus=$((recover_vus + 1))
      quoi="RECOVER ($FMT_VOL)"
      [ "$recover_vus" -le 1 ] || { quoi="$quoi — DOUBLON, résidu d'une relance : à retirer après preuve de l'autre"; a_signaler=1; }
    fi
    r=0; [ -n "$quoi" ] || ouvre "$dev" "$RECOVER" "$autre" "$s" || r=$?
    [ "$r" != "$IMPOSSIBLE" ] || sans_epreuve=1
    if [ -z "$quoi" ] && [ "$r" = 0 ]; then
      quoi="RECOVER ($autre) — RÉSIDU d'un enrôlement antérieur : le démarrage dérive en $FMT_VOL, ce slot ne sert plus"
      a_signaler=1
    fi
    if [ -z "$quoi" ] && [ "$kf" != none ] && [ -r "$kf" ]; then
      r=0; cs_essai --key-slot "$s" --key-file "$kf" "$dev" || r=$?
      [ "$r" != "$IMPOSSIBLE" ] || sans_epreuve=1
      [ "$r" != 0 ] || quoi="FICHIER-CLÉ ($kf)"
    fi
    [ -n "$quoi" ] || { quoi="🔴 INCONNU — aucun secret donné ne l'ouvre"; a_signaler=1; }
    printf '  slot %s : %s\n' "$s" "$quoi"
  done
done
echo
echo "Attendu : une NATIVE et une RECOVER par volume enrôlé, plus un FICHIER-CLÉ sur un volume"
echo "secondaire. Un INCONNU est un secret qui ouvre le disque sans que personne sache lequel :"
echo "celui-là se révoque. Un résidu se retire, une fois la RECOVER au bon format éprouvée."
if [ -n "$sans_epreuve" ]; then
  echo "🔴 au moins une épreuve n'a pas eu lieu (dérivateur ou cryptsetup en échec) : un INCONNU peut n'en être pas un."
  exit 2
fi
exit "$a_signaler"
