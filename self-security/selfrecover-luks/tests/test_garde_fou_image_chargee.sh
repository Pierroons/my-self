#!/usr/bin/env bash
# Le garde-fou post-update vise-t-il l'image que l'amorceur CHARGE ?
#
# 🔑 **L'invariant que ce banc fixe.** `zz-verifie-selfrecover` doit rendre son
# verdict sur l'image d'amorçage réelle, pas sur celle qu'`update-initramfs` vient
# de produire. Sur x86+GRUB les deux coïncident — c'est pourquoi le défaut a pu
# vivre sans être vu. Sur un Raspberry Pi l'amorceur lit `config.txt` dans la
# partition firmware et charge une autre copie.
#
# Le 13/09/2026 sur le RPi4 : l'image générée portait les trois pièces, l'image
# chargée n'en portait aucune, `raspi-firmware` avait promu une sauvegarde `.bak.*`
# du module en image d'amorçage — et le contrôle affichait « initramfs complet ».
# La machine n'était pas amorçable par la passphrase Recover.
#
# Un contrôle qui ne vise pas la bonne cible est pire qu'une absence de contrôle :
# il rassure. Ce banc existe pour que ce cas-là ROUGISSE.
#
# Ne demande PAS root, ne touche aucun volume, aucune image réelle : tout se passe
# dans un répertoire jetable, et `lsinitramfs` est remplacé par un bouchon dont ce
# banc contrôle la sortie — ce qui permet de fabriquer « image complète » et
# « image vide » sans construire d'initramfs.
#
# Usage  : bash tests/test_garde_fou_image_chargee.sh
# Sortie : 0 si chaque cas rend le verdict attendu, 1 sinon.

set -uo pipefail

HERE="$(cd "$(dirname "$0")" && pwd)"
MODULE="$(cd "$HERE/.." && pwd)"
# Surchargeable pour éprouver le banc lui-même : on le pointe vers une copie du
# garde-fou dont la résolution de l'image chargée a été neutralisée, et les cas
# 3 à 6 doivent alors passer au vert — c'est-à-dire que le banc doit rougir.
# Un banc qu'on n'a jamais fait échouer ne se distingue pas d'un banc qui ne
# mesure rien : les deux rendent vert.
GARDE="${GARDE:-$MODULE/initramfs-post-update-verifie-selfrecover}"

[ -x "$GARDE" ] || { echo "❌ garde-fou introuvable ou non exécutable : $GARDE"; exit 1; }

echec=0
total=0
SORTIE=""

verdict() {  # verdict <libellé> <attendu VERT|ROUGE> <motif attendu dans la sortie|-->
  local libelle="$1" attendu="$2" motif="$3"; shift 3
  local obtenu code
  total=$((total + 1))
  SORTIE="$("$@" 2>&1)"; code=$?
  if [ "$code" -eq 0 ]; then obtenu=VERT; else obtenu=ROUGE; fi
  if [ "$obtenu" != "$attendu" ]; then
    printf '  ❌ %-52s %s (attendu %s)\n' "$libelle" "$obtenu" "$attendu"
    printf '%s\n' "$SORTIE" | sed 's/^/        /'
    echec=1
    return
  fi
  if [ "$motif" != "--" ] && ! printf '%s' "$SORTIE" | grep -qi -- "$motif"; then
    printf '  ❌ %-52s %s mais le message ne dit pas « %s »\n' "$libelle" "$obtenu" "$motif"
    printf '%s\n' "$SORTIE" | sed 's/^/        /'
    echec=1
    return
  fi
  printf '  ✅ %-52s %s\n' "$libelle" "$obtenu"
}

BANC="$(mktemp -d)"
trap 'rm -rf "$BANC"' EXIT

# --- le bouchon lsinitramfs -------------------------------------------------
# Il rend la liste des pièces pour toute image dont le nom contient « complete »,
# et rien pour les autres. C'est ce qui permet de fabriquer l'écart du 13/09 :
# une image générée complète, une image chargée vide.
mkdir -p "$BANC/bin"
cat > "$BANC/bin/lsinitramfs" <<'STUB'
#!/bin/sh
case "$1" in
  *sans-secours*)   # dropbear embarqué, mais pas le script qu'il lance au boot
    echo "usr/sbin/dropbear"
    echo "etc/selfkeyguard/selfrecover_derive_c"
    echo "etc/selfkeyguard/selfrecover_salt"
    echo "etc/selfkeyguard/selfrecover-keyscript"
    echo "usr/lib/x86_64-linux-gnu/libargon2.so.1"
    echo "usr/lib/x86_64-linux-gnu/libgcc_s.so.1"
    echo "usr/sbin/cryptsetup"
    ;;
  *serveur*)        # serveur : dropbear et le script qu'il lance
    echo "usr/sbin/dropbear"
    echo "etc/selfkeyguard/selfrecover-secours.sh"
    echo "etc/selfkeyguard/selfrecover_derive_c"
    echo "etc/selfkeyguard/selfrecover_salt"
    echo "etc/selfkeyguard/selfrecover-keyscript"
    echo "usr/lib/x86_64-linux-gnu/libargon2.so.1"
    echo "usr/lib/x86_64-linux-gnu/libgcc_s.so.1"
    echo "usr/sbin/cryptsetup"
    ;;
  *poste*)          # poste au clavier : ni dropbear ni script de secours
    echo "etc/selfkeyguard/selfrecover_derive_c"
    echo "etc/selfkeyguard/selfrecover_salt"
    echo "etc/selfkeyguard/selfrecover-keyscript"
    echo "usr/lib/x86_64-linux-gnu/libargon2.so.1"
    echo "usr/lib/x86_64-linux-gnu/libgcc_s.so.1"
    echo "usr/sbin/cryptsetup"
    ;;
  *complete*)
    echo "etc/selfkeyguard/selfrecover_derive_c"
    echo "etc/selfkeyguard/selfrecover_salt"
    echo "etc/selfkeyguard/selfrecover-keyscript"
    echo "etc/selfkeyguard/selfrecover-secours.sh"
    echo "usr/lib/x86_64-linux-gnu/libargon2.so.1"
    echo "usr/lib/x86_64-linux-gnu/libgcc_s.so.1"
    echo "usr/sbin/cryptsetup"
    ;;
  *) : ;;   # image muette : aucune pièce
esac
STUB
chmod 0755 "$BANC/bin/lsinitramfs"
# Jusqu'au bouchon du sel (plus bas), l'extraction échoue : le vrai unmkinitramfs de la
# machine qui joue le banc ne répond jamais à sa place.
printf '#!/bin/sh\nexit 1\n' > "$BANC/bin/unmkinitramfs"
chmod 0755 "$BANC/bin/unmkinitramfs"

# --- le décor commun --------------------------------------------------------
VER=6.12.0-banc
mkdir -p "$BANC/skg" "$BANC/boot" "$BANC/firmware" "$BANC/itc-usr/conf.d"
printf 'sel-de-banc\n' > "$BANC/skg/selfrecover_salt"
printf 'cryptroot UUID=banc none luks,keyscript=/etc/selfkeyguard/selfrecover-keyscript.sh\n' \
  > "$BANC/crypttab"

# L'authorized_keys du disque est celui du banc, jamais celui du poste.
lancer() {  # lancer <image-generee> — les variables de décor viennent de l'appelant
  PATH="$BANC/bin:$PATH" \
  SKG="$BANC/skg" CRYPTTAB="$BANC/crypttab" FW="$BANC/firmware" AK="$BANC/authorized_keys" ITC="$BANC/itc" \
  ITC_USR="$BANC/itc-usr" "$GARDE" "$VER" "$1"
}
# Le même, consulté comme juge par install.sh ; JUGE_OUTILS : le répertoire des outils.
lancer_juge() {  # lancer_juge <image-generee>
  PATH="$BANC/bin:$PATH" \
  SKG="$BANC/skg" CRYPTTAB="$BANC/crypttab" FW="$BANC/firmware" AK="$BANC/authorized_keys" ITC="$BANC/itc" \
  ITC_USR="$BANC/itc-usr" SELFRECOVER_GARDE_JUGE=oui SELFRECOVER_JUGE_OUTILS="${JUGE_OUTILS:-}" \
    "$GARDE" "$VER" "$1"
}

echo
echo "▸ garde-fou : $GARDE"
echo "▸ banc      : $BANC"
echo

# ---------------------------------------------------------------------------
echo "▸ Cas verts — le contrôle ne doit pas crier sans raison"

# 1. Pas de config.txt : plateforme sans partition firmware (x86+GRUB).
GEN="$BANC/boot/initrd.img-$VER.complete"
: > "$GEN"
verdict "sans config.txt, image générée complète" VERT "cible d amorcage non resolue" \
  lancer "$GEN"

# 2. config.txt désigne exactement l'image qu'on vient de produire.
cp "$GEN" "$BANC/firmware/initrd.img-$VER.complete"
printf 'initramfs initrd.img-%s.complete\n' "$VER" > "$BANC/firmware/config.txt"
verdict "l'amorceur charge une image chargée complète" VERT "verifiee et concordante" \
  lancer "$GEN"

echo
echo "▸ Cas rouges — chacun est un défaut replanté, il DOIT crier"

# 3. LE CAS DU 13/09 : image générée complète, image chargée vide.
#    C'est exactement ce que l'ancien contrôle déclarait « complet ».
printf 'initramfs initrd.img-%s.vide\n' "$VER" > "$BANC/firmware/config.txt"
: > "$BANC/firmware/initrd.img-$VER.vide"
verdict "13/09 : générée complète, CHARGÉE vide" ROUGE "absentes de l'image CHARGEE" \
  lancer "$GEN"

# 4. Le filet promu en cible : config.txt désigne une sauvegarde du module.
printf 'initramfs initrd.img-%s.complete.bak.1789332878\n' "$VER" > "$BANC/firmware/config.txt"
: > "$BANC/firmware/initrd.img-$VER.complete.bak.1789332878"
verdict "l'amorceur charge un .bak.* du module" ROUGE "SAUVEGARDE" \
  lancer "$GEN"

# 4 bis. Sans le script de secours, une clé d'amorçage portant son `command=`
#        ne rend plus rien : la machine devient injoignable au boot.
SANS="$BANC/boot/initrd.img-$VER.sans-secours"
: > "$SANS"
cp "$SANS" "$BANC/firmware/initrd.img-$VER.sans-secours"
printf 'initramfs initrd.img-%s.sans-secours\n' "$VER" > "$BANC/firmware/config.txt"
verdict "dropbear embarqué sans le script de secours" ROUGE "script de secours" \
  lancer "$SANS"

# 4 ter. Sans dropbear, le script de secours n'a rien à faire dans l'image : le hook
#        ne l'embarque que s'il est posé, le garde-fou ne l'exige pas.
POSTE="$BANC/boot/initrd.img-$VER.poste"
: > "$POSTE"
cp "$POSTE" "$BANC/firmware/initrd.img-$VER.poste"
printf 'initramfs initrd.img-%s.poste\n' "$VER" > "$BANC/firmware/config.txt"
verdict "poste sans dropbear ni script de secours" VERT "--" \
  lancer "$POSTE"

# 4 quater. Un serveur complet : dropbear ET le script de secours.
SERVEUR="$BANC/boot/initrd.img-$VER.serveur"
: > "$SERVEUR"
cp "$SERVEUR" "$BANC/firmware/initrd.img-$VER.serveur"
printf 'initramfs initrd.img-%s.serveur\n' "$VER" > "$BANC/firmware/config.txt"
verdict "serveur avec dropbear et script de secours" VERT "--" \
  lancer "$SERVEUR"

# 4 quinquies. Image générée de serveur, image CHARGÉE sans dropbear ni secours :
#              l'exigence vient de la générée, la chargée doit la tenir.
cp "$POSTE" "$BANC/firmware/initrd.img-$VER.poste"
printf 'initramfs initrd.img-%s.poste\n' "$VER" > "$BANC/firmware/config.txt"
verdict "générée serveur, CHARGÉE sans script de secours" ROUGE "absentes de l'image CHARGEE" \
  lancer "$SERVEUR"

# 5. La copie vers la partition d'amorçage n'a pas eu lieu : image chargée
#    complète mais plus ancienne que celle qui vient d'être générée.
printf 'initramfs initrd.img-%s.complete\n' "$VER" > "$BANC/firmware/config.txt"
: > "$BANC/firmware/initrd.img-$VER.complete"
touch -d '2020-01-01 00:00:00' "$BANC/firmware/initrd.img-$VER.complete"
touch "$GEN"
verdict "image chargée PLUS ANCIENNE que la générée" ROUGE "PLUS ANCIENNE" \
  lancer "$GEN"

# 6. config.txt désigne un fichier qui n'existe pas.
printf 'initramfs initrd.img-%s.fantome\n' "$VER" > "$BANC/firmware/config.txt"
verdict "config.txt désigne une image absente" ROUGE "qui n'existe pas" \
  lancer "$GEN"

# 7. Contrôle du contrôle : l'image générée elle-même incomplète reste détectée
#    — la nouvelle logique ne doit pas avoir désarmé l'ancienne.
GEN_VIDE="$BANC/boot/initrd.img-$VER.muette"
: > "$GEN_VIDE"
printf 'initramfs initrd.img-%s.complete\n' "$VER" > "$BANC/firmware/config.txt"
touch "$BANC/firmware/initrd.img-$VER.complete"
verdict "image GÉNÉRÉE incomplète (contrôle d'origine)" ROUGE "Pieces absentes" \
  lancer "$GEN_VIDE"

# 8. Le module inactif ne déclenche rien, même avec une image cassée.
printf 'cryptroot UUID=banc none luks\n' > "$BANC/crypttab"
verdict "module non actif dans crypttab : silence" VERT "--" \
  lancer "$GEN_VIDE"

# ---------------------------------------------------------------------------
echo
echo "▸ Le sel, selon la forme de l'image — le trou du 15/09/2026"
#
# `unmkinitramfs` extrait à la racine une image d'un seul tenant, mais éclate en
# `early/` + `main/` celle qui porte un segment de microcode — c'est-à-dire
# l'image de toute machine Intel ou AMD. Le contrôle cherchait le sel à la
# racine : sur ces machines il ne le trouvait jamais, annonçait « sel absent de
# l'image extraite » et sortait en 0. Un sel périmé y passait en silence.
printf 'cryptroot UUID=banc none luks,keyscript=/etc/selfkeyguard/selfrecover-keyscript.sh\n' \
  > "$BANC/crypttab"
rm -f "$BANC/firmware/config.txt"          # on ne juge plus que le sel

cat > "$BANC/bin/unmkinitramfs" <<'STUB'
#!/bin/sh
# Reproduit les deux dispositions réelles de l'outil, choisies par le nom de
# l'image : « microcode » donne early/ + main/, sinon tout est à la racine.
# L'image porte aussi sa crypttab et le keyscript qu'elle désigne : hex sous
# keyfile-size=64 par défaut ; « raw » donne un keyscript raw sous 32, « borne32 »
# une borne 32, « sansborne » aucune borne, « deuxlignes » une seconde ligne sous 32,
# « sansligne » aucune ligne à keyscript, « sanscrypttab » pas de crypttab du tout.
case "$1" in *illisible*) exit 1 ;; esac
case "$1" in
  *microcode*) racine="$2/main"; mkdir -p "$2/early" ;;
  *)           racine="$2" ;;
esac
mkdir -p "$racine/etc/selfkeyguard" "$racine/cryptroot"
case "$1" in
  *selperime*) printf 'sel-etranger\n' ;;
  *)           printf 'sel-de-banc\n' ;;
esac > "$racine/etc/selfkeyguard/selfrecover_salt"
# « sanssel » : l'extraction ne rend pas le sel — rien ne dit qu'elle a rendu l'arbre.
case "$1" in *sanssel*) rm -f "$racine/etc/selfkeyguard/selfrecover_salt" ;; esac
case "$1" in
  *raw*) source_ks="$BANC_KS_RAW" ;;
  *)     source_ks="$BANC_KS_HEX" ;;
esac
cp "$source_ks" "$racine/etc/selfkeyguard/selfrecover-keyscript.sh"
case "$1" in
  *borne32*)   borne=",keyfile-size=32" ;;
  *sansborne*) borne="" ;;
  *raw*)       borne=",keyfile-size=32" ;;
  *)           borne=",keyfile-size=64" ;;
esac
# BANC_DROPBEAR=1 embarque dropbear ; BANC_AK_IMAGE=<fichier> copie la clé d'amorçage
# sous un dossier au nom quelconque, « vide » l'écrit vide (le crochet de
# dropbear-initramfs, sans clé sur le disque).
if [ -n "${BANC_DROPBEAR:-}" ]; then mkdir -p "$racine/usr/sbin"; : > "$racine/usr/sbin/dropbear"; fi
case "${BANC_AK_IMAGE:-}" in
  '') ;;
  vide) mkdir -p "$racine/root-x/.ssh"; : > "$racine/root-x/.ssh/authorized_keys" ;;
  *) mkdir -p "$racine/root-x/.ssh"; cp "$BANC_AK_IMAGE" "$racine/root-x/.ssh/authorized_keys" ;;
esac
# BANC_DBCONF_IMAGE=<fichier> : le dropbear.conf embarqué ; BANC_ITC_IMAGE=<dossier> : ce
# que mkinitramfs copie dans conf/ (initramfs.conf, conf.d/).
if [ -n "${BANC_DBCONF_IMAGE:-}" ]; then mkdir -p "$racine/etc/dropbear"; cp "$BANC_DBCONF_IMAGE" "$racine/etc/dropbear/dropbear.conf"; fi
if [ -n "${BANC_ITC_IMAGE:-}" ]; then mkdir -p "$racine/conf"; cp -r "$BANC_ITC_IMAGE"/. "$racine/conf/"; fi
# BANC_IMAGE_EXTRA=<dossier> : copié à la racine de l'image (la cible d'un lien que copy_file pose).
if [ -n "${BANC_IMAGE_EXTRA:-}" ]; then cp -r "$BANC_IMAGE_EXTRA"/. "$racine/"; fi
# BANC_LIEN_HORS="<nom>|<cible>|abs|rel" : conf/conf.d/<nom> devient un lien qui mène hors de
# l'image, absolu ou relatif — ce que copy_file ne pose jamais.
if [ -n "${BANC_LIEN_HORS:-}" ]; then
  n="${BANC_LIEN_HORS%%|*}"; r="${BANC_LIEN_HORS#*|}"; c="${r%%|*}"; m="${r#*|}"
  mkdir -p "$racine/conf/conf.d"; rm -f "$racine/conf/conf.d/$n"
  if [ "$m" = abs ]; then ln -s "$c" "$racine/conf/conf.d/$n"
  else ln -s "$(realpath -m --relative-to="$racine/conf/conf.d" "$c")" "$racine/conf/conf.d/$n"; fi
fi
[ -z "${1##*sanscrypttab*}" ] && exit 0
case "$1" in
  *sansligne*)
    printf 'cryptroot UUID=banc none luks\n' ;;
  *deuxlignes*)
    printf 'cryptroot UUID=banc none luks,keyscript=/etc/selfkeyguard/selfrecover-keyscript.sh%s\n' "$borne"
    printf 'reprise UUID=banc2 none luks,keyscript=/etc/selfkeyguard/selfrecover-keyscript.sh,keyfile-size=32\n' ;;
  *)
    printf 'cryptroot UUID=banc none luks,keyscript=/etc/selfkeyguard/selfrecover-keyscript.sh%s\n' "$borne" ;;
esac > "$racine/cryptroot/crypttab"
STUB
chmod 0755 "$BANC/bin/unmkinitramfs"

# Le garde-fou lit format-slot.sh dans $SKG, où install.sh le pose.
cp "$MODULE/format-slot.sh" "$BANC/skg/format-slot.sh"
export BANC_KS_HEX="$MODULE/selfrecover-keyscript.sh"
export BANC_KS_RAW="$BANC/keyscript-raw.sh"
sed '$ s/--format hex/--format raw/' "$BANC_KS_HEX" > "$BANC_KS_RAW"

# 9. Image d'un seul tenant, sel concordant — le cas qui marchait déjà.
GEN_PLAT="$BANC/boot/initrd.img-$VER.complete.plat"
: > "$GEN_PLAT"
verdict "image plate, sel concordant" VERT "complet" \
  lancer "$GEN_PLAT"

# 10. Image à microcode, sel concordant. Avant le correctif : « SEL NON VERIFIE ».
GEN_UCODE="$BANC/boot/initrd.img-$VER.complete.microcode"
: > "$GEN_UCODE"
verdict "image à microcode, sel concordant" VERT "complet" \
  lancer "$GEN_UCODE"

# 11. LE DÉFAUT QUI TUE : image à microcode, sel périmé. Avant le correctif, le
#     contrôle sortait en 0 — et le volume ne se serait pas ouvert au redémarrage.
GEN_UCODE_KO="$BANC/boot/initrd.img-$VER.complete.microcode.selperime"
: > "$GEN_UCODE_KO"
verdict "image à microcode, SEL PÉRIMÉ" ROUGE "sel embarque DIFFERE" \
  lancer "$GEN_UCODE_KO"

# 12. Le même sel périmé dans une image plate : déjà attrapé, ne doit pas régresser.
GEN_PLAT_KO="$BANC/boot/initrd.img-$VER.complete.plat.selperime"
: > "$GEN_PLAT_KO"
verdict "image plate, SEL PÉRIMÉ (non-régression)" ROUGE "sel embarque DIFFERE" \
  lancer "$GEN_PLAT_KO"

# ---------------------------------------------------------------------------
echo
echo "▸ La borne keyfile-size de l'image — celle que l'amorçage lit"
#
# Une machine passée de raw à hex garde sa borne raw si personne ne la corrige :
# l'image porte alors un keyscript hex sous keyfile-size=32, cryptsetup lit 32 des
# 64 caractères, et le volume ne s'ouvre plus au démarrage.

# 13. Keyscript raw sous sa borne 32 : l'état d'une machine équipée en raw.
GEN_RAW="$BANC/boot/initrd.img-$VER.complete.raw"
: > "$GEN_RAW"
verdict "keyscript raw sous keyfile-size=32" VERT "complet" \
  lancer "$GEN_RAW"

# 14. Pas de borne : cryptsetup lit tout le flux, la clé ouvre.
GEN_SANS="$BANC/boot/initrd.img-$VER.complete.sansborne"
: > "$GEN_SANS"
verdict "keyscript hex sans borne" VERT "complet" \
  lancer "$GEN_SANS"

# 15. LE CAS DE LA MIGRATION : keyscript hex sous la borne raw.
GEN_B32="$BANC/boot/initrd.img-$VER.complete.borne32"
: > "$GEN_B32"
verdict "keyscript hex sous keyfile-size=32" ROUGE "BORNE keyfile-size" \
  lancer "$GEN_B32"

# 16. Le même dans une image à microcode : la crypttab vit sous main/.
GEN_B32_UCODE="$BANC/boot/initrd.img-$VER.complete.microcode.borne32"
: > "$GEN_B32_UCODE"
verdict "image à microcode, keyscript hex sous 32" ROUGE "BORNE keyfile-size" \
  lancer "$GEN_B32_UCODE"

# 17. Sans format-slot.sh, la borne n'est pas jugée — et le contrôle le dit au
#     lieu d'annoncer « complet ».
mv "$BANC/skg/format-slot.sh" "$BANC/skg/format-slot.sh.retire"
verdict "format-slot.sh absent : borne NON vérifiée, dit" VERT "BORNE NON VERIFIEE" \
  lancer "$GEN_B32"
total=$((total + 1))
if printf '%s' "$SORTIE" | grep -q 'complet'; then
  printf '  ❌ %-52s %s\n' "… sans annoncer « complet »" "il l'annonce"; echec=1
else
  printf '  ✅ %-52s %s\n' "… sans annoncer « complet »" "VERT"
fi
mv "$BANC/skg/format-slot.sh.retire" "$BANC/skg/format-slot.sh"

# 18. Une seconde ligne à keyscript dans l'image, sous la borne raw : elle aussi
#     tournera, elle aussi est jugée.
GEN_DEUX="$BANC/boot/initrd.img-$VER.complete.deuxlignes"
: > "$GEN_DEUX"
verdict "seconde ligne de l'image sous keyfile-size=32" ROUGE "reprise" \
  lancer "$GEN_DEUX"

# 19. L'image ne porte plus la ligne : cryptsetup-initramfs l'a écartée (option
#     invalide). Le volume ne s'ouvrira pas, et ce n'est pas un « non vérifié ».
GEN_SANS_LIGNE="$BANC/boot/initrd.img-$VER.complete.sansligne"
: > "$GEN_SANS_LIGNE"
verdict "aucune ligne à keyscript dans l'image" ROUGE "AUCUNE ligne" \
  lancer "$GEN_SANS_LIGNE"

# 20. Le sel est extrait mais l'image n'a pas de crypttab : même verdict, ce n'est pas
#     une extraction ratée.
GEN_SANS_CT="$BANC/boot/initrd.img-$VER.complete.sanscrypttab"
: > "$GEN_SANS_CT"
verdict "sel extrait, image sans crypttab" ROUGE "AUCUNE ligne" \
  lancer "$GEN_SANS_CT"

# 21. Une ligne à keyscript COMMENTÉE dans /etc/crypttab n'active pas le module : le
#     contrôle de la crypttab embarquée ne doit pas exiger de ligne.
cp "$BANC/crypttab" "$BANC/crypttab.actif"
printf '# cryptroot UUID=banc none luks,keyscript=/etc/selfkeyguard/selfrecover-keyscript.sh\n' \
  > "$BANC/crypttab"
verdict "ligne à keyscript commentée : module inactif" VERT "--" \
  lancer "$GEN_SANS_LIGNE"
mv "$BANC/crypttab.actif" "$BANC/crypttab"

# ---------------------------------------------------------------------------
echo
echo "▸ La clé d'amorçage embarquée, et le juge qui n'a pas pu juger"
GEN_AK="$BANC/boot/initrd.img-$VER.complete.plat.ak"
: > "$GEN_AK"
cp "$MODULE/cle-amorcage.sh" "$BANC/skg/cle-amorcage.sh"
ssh-keygen -q -t ed25519 -N '' -C banc-gf -f "$BANC/k" || { echo "❌ ssh-keygen"; exit 1; }
rm -f "$BANC/authorized_keys"
export BANC_DROPBEAR=1 BANC_AK_IMAGE=vide
verdict "⭐ un poste : dropbear embarqué, authorized_keys vide, aucun sur le disque" VERT "complet" \
  lancer "$GEN_AK"
cp "$BANC/k.pub" "$BANC/authorized_keys"
export BANC_AK_IMAGE=''
verdict "⭐ dropbear embarqué sans authorized_keys, le disque en porte une" ROUGE "authorized_keys" \
  lancer "$GEN_AK"
rm -f "$BANC/authorized_keys"
export BANC_AK_IMAGE="$BANC/k.pub"
verdict "⭐ une clé embarquée que le disque ne porte plus : image périmée" ROUGE "authorized_keys" \
  lancer "$GEN_AK"
cp "$BANC/k.pub" "$BANC/authorized_keys"
verdict "la clé embarquée est celle du disque : complet" VERT "complet" \
  lancer "$GEN_AK"
mv "$BANC/skg/cle-amorcage.sh" "$BANC/cle-amorcage.sh.ecarte"
verdict "⭐ sans cle-amorcage.sh dans SKG : la clé embarquée n'est pas dite lue" VERT "CLE D AMORCAGE NON VERIFIEE" \
  lancer "$GEN_AK"
verdict "⭐ … consulté en juge : il n'est pas d'accord (code 3)" ROUGE "CLE D AMORCAGE NON VERIFIEE" \
  lancer_juge "$GEN_AK"
mv "$BANC/skg/format-slot.sh" "$BANC/format-slot.sh.ecarte"
JUGE_OUTILS="$MODULE" verdict "⭐ juge : les outils du dépôt servent quand SKG ne les a pas" VERT "complet" \
  lancer_juge "$GEN_AK"
mv "$BANC/cle-amorcage.sh.ecarte" "$BANC/skg/cle-amorcage.sh"
mv "$BANC/format-slot.sh.ecarte" "$BANC/skg/format-slot.sh"
export BANC_DROPBEAR='' BANC_AK_IMAGE=''

# La clé du disque se compose comme le crochet de dropbear-initramfs la compose :
# authorized_keys s'il existe, sinon les id_*.pub de son dossier.
rm -f "$BANC/authorized_keys"; cp "$BANC/k.pub" "$BANC/id_ed25519.pub"
export BANC_DROPBEAR=1 BANC_AK_IMAGE="$BANC/k.pub"
verdict "⭐ sans authorized_keys, la clé d'id_ed25519.pub embarquée : complet" VERT "complet" \
  lancer "$GEN_AK"
# Deux id_*.pub : le crochet les compose dans l'ordre dsa, rsa, ecdsa, ed25519.
ssh-keygen -q -t ecdsa -N '' -C banc-gf2 -f "$BANC/k2" || { echo "❌ ssh-keygen"; exit 1; }
cp "$BANC/k2.pub" "$BANC/id_ecdsa.pub"
cat "$BANC/k2.pub" "$BANC/k.pub" > "$BANC/ak-ordre"
export BANC_AK_IMAGE="$BANC/ak-ordre"
verdict "deux id_*.pub, embarqués dans l'ordre du crochet : complet" VERT "complet" \
  lancer "$GEN_AK"
cat "$BANC/k.pub" "$BANC/k2.pub" > "$BANC/ak-ordre"
verdict "… dans l'ordre inverse : ce n'est pas ce que le crochet compose, image périmée" ROUGE "authorized_keys" \
  lancer "$GEN_AK"
rm -f "$BANC/id_ed25519.pub" "$BANC/id_ecdsa.pub"
# Un authorized_keys présent se relit toujours : vidé, ou tout en commentaires,
# personne n'entrerait au démarrage.
: > "$BANC/authorized_keys"
export BANC_AK_IMAGE=vide
verdict "⭐ authorized_keys vide, embarqué vide : refusé, les deux sorties nommées" ROUGE "poste qui s ouvre au clavier : supprimer ce fichier vide" \
  lancer "$GEN_AK"
printf '# plus aucune clé\n' > "$BANC/authorized_keys"
export BANC_AK_IMAGE="$BANC/authorized_keys"
verdict "⭐ … tout en commentaires : refusé, sans le dire illisible" ROUGE "AUCUNE CLE" \
  lancer "$GEN_AK"
cp "$BANC/k.pub" "$BANC/authorized_keys"
export BANC_AK_IMAGE="$BANC/k.pub"

# Le port de dropbear et la ligne IP= : leurs fichiers, comparés par leur contenu.
mkdir -p "$BANC/itc/conf.d" "$BANC/itc-image/conf.d"
printf 'DROPBEAR_OPTIONS="-p 4748 -s -j -k -I 300"\n' > "$BANC/dropbear.conf"
printf 'DROPBEAR_OPTIONS="-p 2222 -s -j -k -I 300"\n' > "$BANC/dropbear.conf.image"
printf 'MODULES=most\nIP=192.0.2.10::192.0.2.1:255.255.255.0::eth0:off\n' > "$BANC/itc/initramfs.conf"
cp "$BANC/itc/initramfs.conf" "$BANC/itc-image/initramfs.conf"
export BANC_DBCONF_IMAGE="$BANC/dropbear.conf.image" BANC_ITC_IMAGE="$BANC/itc-image"
verdict "⭐ dropbear.conf embarqué d'un autre port que le disque : image périmée" ROUGE "dropbear.conf" \
  lancer "$GEN_AK"
export BANC_DBCONF_IMAGE="$BANC/dropbear.conf"
verdict "dropbear.conf et initramfs.conf identiques : complet" VERT "complet" \
  lancer "$GEN_AK"
printf 'MODULES=most\nIP=dhcp\n' > "$BANC/itc-image/initramfs.conf"
verdict "⭐ initramfs.conf embarqué d'une autre ligne IP= : image périmée" ROUGE "initramfs.conf" \
  lancer "$GEN_AK"
cp "$BANC/itc/initramfs.conf" "$BANC/itc-image/initramfs.conf"
printf 'IP=192.0.2.10\n' > "$BANC/itc/conf.d/reseau"; printf 'IP=dhcp\n' > "$BANC/itc-image/conf.d/reseau"
verdict "⭐ un fichier de conf.d embarqué différent : image périmée" ROUGE "reseau" \
  lancer "$GEN_AK"
rm -f "$BANC/itc-image/conf.d/reseau"
verdict "⭐ un fichier de conf.d du disque absent de l'image : image périmée" ROUGE "reseau(absent-de-l-image)" \
  lancer "$GEN_AK"
GEN_SANSSEL="$BANC/boot/initrd.img-$VER.complete.plat.ak.sanssel"
: > "$GEN_SANSSEL"
verdict "… pas quand l'extraction n'a pas rendu l'arbre de l'image (sel absent)" VERT "SEL NON VERIFIE" \
  lancer "$GEN_SANSSEL"
cp "$BANC/itc/conf.d/reseau" "$BANC/itc-image/conf.d/reseau"
# Un lien du disque, ou un fichier sous un dossier en lien : copy_file pose dans l'image un
# lien relatif vers la copie du fichier visé.
ln -s reseau "$BANC/itc/conf.d/lien"; ln -s reseau "$BANC/itc-image/conf.d/lien"
verdict "un lien de conf.d, posé en lien dans l'image : complet" VERT "complet" \
  lancer "$GEN_AK"
rm -f "$BANC/itc/conf.d/lien" "$BANC/itc-image/conf.d/lien"
mv "$BANC/itc/conf.d" "$BANC/itc/conf.d.reel"; ln -s conf.d.reel "$BANC/itc/conf.d"
mkdir -p "$BANC/extra/reel"; cp "$BANC/itc/conf.d.reel/reseau" "$BANC/extra/reel/reseau"
rm "$BANC/itc-image/conf.d/reseau"; ln -s ../../reel/reseau "$BANC/itc-image/conf.d/reseau"
export BANC_IMAGE_EXTRA="$BANC/extra"
verdict "⭐ un dossier conf.d en lien : chaque fichier posé en lien dans l'image, complet" VERT "complet" \
  lancer "$GEN_AK"
printf 'IP=dhcp\n' > "$BANC/extra/reel/reseau"
verdict "… le lien de l'image mène à une autre copie : image périmée" ROUGE "reseau" \
  lancer "$GEN_AK"
export BANC_IMAGE_EXTRA=''
rm "$BANC/itc/conf.d" "$BANC/itc-image/conf.d/reseau"; mv "$BANC/itc/conf.d.reel" "$BANC/itc/conf.d"
cp "$BANC/itc/conf.d/reseau" "$BANC/itc-image/conf.d/reseau"
printf 'IP=dhcp\n' > "$BANC/itc/conf.d/reseau.dpkg-old"; printf 'IP=dhcp\n' > "$BANC/itc/conf.d/reseau~"
verdict "les noms que mkinitramfs écarte (.dpkg-old, ~) ne sont pas exigés" VERT "complet" \
  lancer "$GEN_AK"
rm -f "$BANC/itc/conf.d/reseau.dpkg-old" "$BANC/itc/conf.d/reseau~"
# mkinitramfs réécrit conf/conf.d/root en « ROOT=${ROOT} » dès qu'un fichier pose ROOT.
printf '# la racine\nROOT="/dev/mapper/vg-racine"\n' > "$BANC/itc/conf.d/root"
printf 'ROOT=/dev/mapper/vg-racine\n' > "$BANC/itc-image/conf.d/root"
verdict "⭐ conf.d/root réécrit par mkinitramfs : complet" VERT "complet" \
  lancer "$GEN_AK"
rm -f "$BANC/itc/conf.d/root" "$BANC/itc-image/conf.d/root"
# dropbear.conf : le crochet de dropbear-initramfs le copie dans toute image qui embarque dropbear.
export BANC_DBCONF_IMAGE=''
verdict "⭐ dropbear embarqué sans le dropbear.conf du disque : image périmée" ROUGE "dropbear.conf(absent-de-l-image)" \
  lancer "$GEN_AK"
export BANC_DROPBEAR='' BANC_AK_IMAGE=''
mv "$BANC/authorized_keys" "$BANC/authorized_keys.ecarte"
verdict "paquet retiré, son dropbear.conf resté sur le disque : complet" VERT "complet" \
  lancer "$GEN_AK"
mv "$BANC/authorized_keys.ecarte" "$BANC/authorized_keys"
export BANC_DROPBEAR=1 BANC_AK_IMAGE="$BANC/k.pub" BANC_DBCONF_IMAGE="$BANC/dropbear.conf"
rm -f "$BANC/itc-image/initramfs.conf"
verdict "⭐ initramfs.conf absent de l'image : image périmée" ROUGE "initramfs.conf(absent-de-l-image)" \
  lancer "$GEN_AK"
cp "$BANC/itc/initramfs.conf" "$BANC/itc-image/initramfs.conf"
# Les modules du disque : chacun nommé dans conf/modules, comme force_load l'y écrit.
printf '# le pilote de la carte\ne1000e\n\n  r8169 option=1\n' > "$BANC/itc/modules"
printf 'e1000e \nr8169 option=1\nvirtio_net \n' > "$BANC/itc-image/modules"
verdict "les modules du disque nommés dans l'image (et d'autres) : complet" VERT "complet" \
  lancer "$GEN_AK"
printf 'r8169 option=1\n' > "$BANC/itc-image/modules"
verdict "⭐ un module du disque absent de l'image : image périmée" ROUGE "modules(e1000e)" \
  lancer "$GEN_AK"
rm -f "$BANC/itc-image/modules"
verdict "⭐ l'image sans conf/modules, le disque en nomme : image périmée" ROUGE "modules(e1000e r8169)" \
  lancer "$GEN_AK"
printf '# aucun\n' > "$BANC/itc/modules"
verdict "un fichier modules sans module : rien n'est exigé" VERT "complet" \
  lancer "$GEN_AK"
# Les arguments d'un module font partie de sa ligne.
printf 'r8169 option=1\n' > "$BANC/itc/modules"; printf 'r8169 option=2\n' > "$BANC/itc-image/modules"
verdict "⭐ un module embarqué avec d'autres arguments : image périmée" ROUGE "modules(r8169)" \
  lancer "$GEN_AK"
printf '  r8169\toption=1  \n' > "$BANC/itc/modules"; printf 'r8169 option=1\n' > "$BANC/itc-image/modules"
verdict "… les mêmes arguments, des blancs autour : complet" VERT "complet" \
  lancer "$GEN_AK"
rm -f "$BANC/itc/modules" "$BANC/itc-image/modules"
# L'IP= que le démarrage lit : la dernière de conf/initramfs.conf puis de conf/conf.d/*.
rm "$BANC/itc/conf.d/reseau"; printf 'IP=192.0.2.77\n' > "$BANC/itc-image/conf.d/reseau"
verdict "⭐ une IP= retirée du disque, restée dans l'image : image périmée" ROUGE "IP=(image:192.0.2.77" \
  lancer "$GEN_AK"
rm "$BANC/itc-image/conf.d/reseau"; printf 'RESUME=UUID=0000-banc\n' > "$BANC/itc-image/conf.d/zz-resume-auto"
verdict "un fichier d'un crochet, sans IP=, dans l'image seule : complet" VERT "complet" \
  lancer "$GEN_AK"
rm "$BANC/itc-image/conf.d/zz-resume-auto"
printf 'IP=dhcp\n' > "$BANC/itc-usr/conf.d/reseau-paquet"
verdict "⭐ une IP= d'un conf.d du paquet que l'image ne porte pas : image périmée" ROUGE "IP=(image:" \
  lancer "$GEN_AK"
cp "$BANC/itc-usr/conf.d/reseau-paquet" "$BANC/itc-image/conf.d/reseau-paquet"
verdict "… l'image la porte : complet" VERT "complet" \
  lancer "$GEN_AK"
rm "$BANC/itc-usr/conf.d/reseau-paquet" "$BANC/itc-image/conf.d/reseau-paquet"
printf 'ROOT=/dev/mapper/racine\nIP=192.0.2.99\n' > "$BANC/itc/conf.d/root"
printf 'ROOT=/dev/mapper/racine\n' > "$BANC/itc-image/conf.d/root"
verdict "une IP= dans conf.d/root, que mkinitramfs réécrit : elle n'est lue d'aucun côté, complet" VERT "complet" \
  lancer "$GEN_AK"
rm "$BANC/itc/conf.d/root" "$BANC/itc-image/conf.d/root"
printf 'IP=192.0.2.10\n' > "$BANC/itc/conf.d/reseau"; cp "$BANC/itc/conf.d/reseau" "$BANC/itc-image/conf.d/reseau"
rm -f "$BANC/itc/modules"
# Sans conf.d dans le paquet : celui de /etc se lit quand même.
ITC_USR_BANC="$BANC/itc-usr"; mv "$BANC/itc-usr" "$BANC/itc-usr.ecarte"
verdict "⭐ aucun conf.d dans le paquet : celui de /etc porte l'IP=, complet" VERT "complet" \
  lancer "$GEN_AK"
mv "$BANC/itc-usr.ecarte" "$ITC_USR_BANC"
# Un nom accentué : le filtre de mkinitramfs le retient sous UTF-8, celui du garde-fou aussi.
printf 'IP=192.0.2.44\n' > "$BANC/itc/conf.d/réseau-fixe"; cp "$BANC/itc/conf.d/réseau-fixe" "$BANC/itc-image/conf.d/"
LC_ALL=C.UTF-8 verdict "⭐ un nom de conf.d accentué qui porte l'IP=, des deux côtés : complet" VERT "complet" \
  lancer "$GEN_AK"
rm "$BANC/itc/conf.d/réseau-fixe" "$BANC/itc-image/conf.d/réseau-fixe"
# Un lien de l'image qui mène hors d'elle : vers le fichier du disque lui-même.
export BANC_LIEN_HORS="reseau|$BANC/itc/conf.d/reseau|abs"
verdict "⭐ un lien absolu de l'image vers le disque de la machine : refusé" ROUGE "reseau(lien-hors-image)" \
  lancer "$GEN_AK"
export BANC_LIEN_HORS="reseau|$BANC/itc/conf.d/reseau|rel"
verdict "⭐ un lien relatif qui remonte hors de l'image : refusé" ROUGE "reseau(lien-hors-image)" \
  lancer "$GEN_AK"
export BANC_LIEN_HORS="zz-ip|$BANC/itc/conf.d/reseau|abs"
verdict "⭐ … un fichier de l'image seule, en lien hors d'elle : refusé, sans être lu" ROUGE "zz-ip(lien-hors-image)" \
  lancer "$GEN_AK"
export BANC_LIEN_HORS=''
# L'echo de force_load interprète \t : la ligne se juge à son nom.
printf 'pilote option=a\\tb\n' > "$BANC/itc/modules"; printf 'pilote option=a\tb \n' > "$BANC/itc-image/modules"
verdict "⭐ un argument de module à barre oblique inverse, réécrit par echo : complet" VERT "complet" \
  lancer "$GEN_AK"
rm -f "$BANC/itc/modules" "$BANC/itc-image/modules"
# L'IP= effective : root écarté côté image, export lu, l'ordre de lecture tenu.
printf 'ROOT=/dev/mapper/racine\nIP=192.0.2.66\n' > "$BANC/itc-image/conf.d/root"
verdict "une IP= dans le conf.d/root de l'image seule : écartée, complet" VERT "complet" \
  lancer "$GEN_AK"
rm "$BANC/itc-image/conf.d/root"
printf 'export IP=192.0.2.67\n' > "$BANC/itc-image/conf.d/zz-ip"
verdict "une IP= écrite « export IP= » dans un fichier de l'image seule : refusée" ROUGE "IP=(image:192.0.2.67" \
  lancer "$GEN_AK"
rm "$BANC/itc-image/conf.d/zz-ip"
printf 'IP=192.0.2.70\n' > "$BANC/itc/conf.d/a-ip"; printf 'IP=192.0.2.71\n' > "$BANC/itc/conf.d/z-ip"
cp "$BANC/itc/conf.d/a-ip" "$BANC/itc/conf.d/z-ip" "$BANC/itc-image/conf.d/"
verdict "deux fichiers à IP= : le dernier dans l'ordre de lecture, le même des deux côtés, complet" VERT "complet" \
  lancer "$GEN_AK"
rm "$BANC/itc/conf.d/a-ip" "$BANC/itc/conf.d/z-ip" "$BANC/itc-image/conf.d/a-ip" "$BANC/itc-image/conf.d/z-ip"
rm -f "$BANC/itc/conf.d/reseau" "$BANC/itc-image/conf.d/reseau" "$BANC/dropbear.conf"
export BANC_DROPBEAR='' BANC_AK_IMAGE='' BANC_DBCONF_IMAGE='' BANC_ITC_IMAGE=''
GEN_ILL="$BANC/boot/initrd.img-$VER.complete.illisible"
: > "$GEN_ILL"
verdict "image qui ne s'extrait pas : le crochet le dit, sans faire échouer la génération" VERT "SEL NON VERIFIE" \
  lancer "$GEN_ILL"
verdict "⭐ … consulté en juge : il n'est pas d'accord (code 3)" ROUGE "SEL NON VERIFIE" \
  lancer_juge "$GEN_ILL"

echo
if [ "$echec" -eq 0 ]; then
  printf '✅ %d/%d — le garde-fou vise l image chargée, et il rougit sur chaque défaut replanté.\n' \
    "$total" "$total"
  exit 0
fi
printf '❌ des cas ont rendu le mauvais verdict (%d cas joués).\n' "$total"
exit 1
