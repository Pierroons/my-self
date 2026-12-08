#!/usr/bin/env bash
#
# Le tri de `check-portes.sh` : « porte périmée » ou « banc qui n'a pas pu
# rendre son compte » ?
#
# 🔑 **Pourquoi ce canari existe.** `check-portes.sh` est le contrôle qu'on lance
# AVANT un envoi, et le seul qui dise qu'une porte de comptage est périmée.
# Rouge à tort, il apprend à passer outre son rouge — et ce jour-là il n'y a plus
# rien pour voir une vraie porte périmée. Le 05/12/2026, la conv MCP a mesuré
# exactement ça : sur un poste sans la base du laboratoire, deux bancs PHP
# mouraient en exception (code 255) et le contrôle accusait leur littéral.
#
# Il ne mesure pas le dépôt : il se fabrique un bac avec ses propres bancs, dont
# chacun est un cas de la frontière. Le script éprouvé y est COPIÉ, pour qu'un
# `cd "$(dirname "$0")/.."` le place dans le bac et non dans le dépôt — sans
# quoi `git ls-files` ferait entrer les trente bancs réels dans la mesure.
#
# Usage : bash scripts/tests/test_check_portes.sh
#         PORTES_SOUS_TEST=/chemin/avant.sh bash scripts/tests/test_check_portes.sh
#
# La seconde forme est celle qui compte : un banc jamais rejoué contre l'avant
# d'un correctif ne dit pas que ses cas rougissent, il dit qu'ils passent sur du
# code déjà corrigé. Même poignée que `AUDIT_SOUS_TEST` et `ECART_SOUS_TEST`.

set -uo pipefail

cd "$(dirname "$0")/../.." || exit 1
SCRIPT="${PORTES_SOUS_TEST:-scripts/check-portes.sh}"
[ -f "$SCRIPT" ] || { echo "✗ script introuvable : $SCRIPT"; exit 1; }
command -v php >/dev/null 2>&1 || { echo "✗ php absent — ce canari ne peut pas mesurer"; exit 1; }

BAC=$(mktemp -d) || exit 1
[ -d "$BAC" ] || { echo "✗ répertoire temporaire impossible à créer"; exit 1; }
trap 'rm -r -- "$BAC"' EXIT
mkdir -p "$BAC/scripts" "$BAC/bancs"
cp "$SCRIPT" "$BAC/scripts/check-portes.sh"

# ── Les bancs du bac, un par cas de la frontière ────────────────────────────
printf '%s\n' '<?php echo "OK — 3/3 contrôles conformes.\n";' > "$BAC/bancs/sain.php"

# Le cas redouté : une exception non interceptée. PHP rend 255, et sa sortie ne
# porte aucun des mots que la première version cherchait.
printf '%s\n' '<?php throw new RuntimeException("la base du laboratoire ne répond pas");' \
  > "$BAC/bancs/exception.php"

# Un plantage MUET : le code de sortie est le seul témoin.
printf '%s\n' '<?php exit(255);' > "$BAC/bancs/muet.php"

# Le cas historique, qui ne doit pas régresser : un banc shell qui attrape son
# prérequis manquant et sort proprement en 1, en le disant.
{
  printf '%s\n' '#!/usr/bin/env bash'
  printf '%s\n' 'echo "❌ cryptsetup absent — le banc ne peut pas dériver"'
  printf '%s\n' 'exit 1'
} > "$BAC/bancs/prerequis.sh"

# Le témoin positif : le banc tourne, rend un total, et la porte en attend un
# autre. C'est le SEUL rouge légitime, et il doit rester rouge.
printf '%s\n' '<?php echo "OK — 3/3 contrôles conformes.\n";' > "$BAC/bancs/perime.php"

# Un banc qui annonce son total PUIS meurt : sa porte est juste, son code de
# sortie est un défaut du banc que la CI verra. Il doit rester ✓.
printf '%s\n' '<?php echo "OK — 4/4 contrôles conformes.\n"; exit(255);' \
  > "$BAC/bancs/total-puis-mort.php"

# 🔑 Un banc SAIN décrit ses cas, et ses mots ressemblent à ceux d'une panne.
# Celui-ci échoue en sortant 3 — ni délai, ni exécutable, ni erreur fatale — et
# sa sortie porte « absent » dans une ligne de SUCCÈS. La raison affichée ne doit
# pas citer cette ligne : le 08/12/2026 elle l'a fait, et le diagnostic d'une
# branche rouge a été envoyé sur un prérequis qui n'existait pas.
{
  printf '%s\n' '#!/usr/bin/env bash'
  printf '%s\n' 'echo "✅ fichier en place absent, shell ouvert : la clé seule"'
  printf '%s\n' 'echo "quelque chose a cédé plus loin"'
  printf '%s\n' 'exit 3'
} > "$BAC/bancs/mot-dans-un-succes.sh"

# Et un banc qui échoue sans aucun mot reconnaissable : la seule chose qu'on
# sache est son code de sortie, et c'est ce qui doit s'écrire.
{
  printf '%s\n' '#!/usr/bin/env bash'
  printf '%s\n' 'echo "rien de comptable ici"'
  printf '%s\n' 'exit 4'
} > "$BAC/bancs/muet-non-nul.sh"

# 🔑 Le banc qui ne rougit QUE sous SIGPIPE ignoré — la condition du runner.
# Un lecteur qui rend dès la première ligne ferme le tube sous son écrivain :
# SIGPIPE par défaut le tue en silence, ignoré il écrit sur la sortie d'erreur.
# Sans le trap du contrôle, ce banc passe ; avec, il rougit, et c'est le défaut
# qu'un poste de développement ne voit jamais.
cat > "$BAC/bancs/sigpipe.sh" <<'BANC'
#!/usr/bin/env bash
# Le lecteur rend dès la première ligne ; l'écrivain a 20 000 lignes à écrire et
# trouve le tube fermé. SIGPIPE par défaut le tue sans un mot ; ignoré, il écrit
# sur la sortie d'erreur, et c'est ce bruit que le cas ci-dessous attrape.
premiere() {
  local l
  while IFS= read -r l; do printf '%s\n' "$l"; return 0; done \
    < <(for i in $(seq 1 20000); do printf 'ligne %s\n' "$i"; done)
}
bruit=$({ premiere >/dev/null; } 2>&1)
if [ -n "$bruit" ]; then
  echo "❌ 1 échec(s) sur 3 — bruit sur la sortie d'erreur de l'écrivain"
  exit 1
fi
echo "OK — 3/3 contrôles conformes."
BANC

# Le workflow du bac. Chaque étape porte un banc et sa porte, dans la forme que
# l'extracteur reconnaît : `$(php …)` ou `$(bash …)`, puis `grep -qx '…'`.
{
  printf '%s\n' 'jobs:'
  printf '%s\n' '  bac:'
  printf '%s\n' '    steps:'
  for cas in "sain.php:php:OK — 3/3 contrôles conformes." \
             "exception.php:php:OK — 7/7 contrôles conformes." \
             "muet.php:php:OK — 7/7 contrôles conformes." \
             "prerequis.sh:bash:OK — 7/7 contrôles conformes." \
             "perime.php:php:OK — 9/9 contrôles conformes." \
             "total-puis-mort.php:php:OK — 4/4 contrôles conformes." \
             "mot-dans-un-succes.sh:bash:OK — 7/7 contrôles conformes." \
             "muet-non-nul.sh:bash:OK — 7/7 contrôles conformes." \
             "sigpipe.sh:bash:OK — 3/3 contrôles conformes."; do
    banc="${cas%%:*}"; reste="${cas#*:}"
    interprete="${reste%%:*}"; porte="${reste#*:}"
    printf '      - name: %s\n' "${banc%.*}"
    printf '        run: |\n'
    # shellcheck disable=SC2016  # c'est du texte de workflow : la substitution
    # doit arriver littérale dans le YAML, c'est elle que l'extracteur lit
    printf '          sortie=$(%s bancs/%s)\n' "$interprete" "$banc"
    printf "          echo \"\$sortie\" | grep -qx '%s' || exit 1\n" "$porte"
  done
} > "$BAC/wf.yml"

SORTIE=$(bash "$BAC/scripts/check-portes.sh" "$BAC/wf.yml" 2>&1)
RC=$?

JUSTES=0
FAUX=0
# `$1` la propriété · `$2` le banc · `$3` le verdict attendu : ✓, • ou ✗
cas_porte() {
  local propriete="$1" banc="$2" attendu="$3" ligne verdict
  ligne=$(printf '%s\n' "$SORTIE" | grep -m1 -F "bancs/$banc")
  case "$ligne" in
    *"✓ "*) verdict="✓" ;;
    *"• "*) verdict="•" ;;
    *"✗ "*) verdict="✗" ;;
    *)      verdict="(aucune ligne)" ;;
  esac
  if [ "$verdict" = "$attendu" ]; then
    printf '  ✓ %s\n' "$propriete"
    JUSTES=$((JUSTES + 1))
  else
    printf '  ✗ %s\n     attendu « %s », rendu « %s »\n' "$propriete" "$attendu" "$verdict"
    [ -n "$ligne" ] && printf '     %s\n' "$ligne"
    FAUX=$((FAUX + 1))
  fi
}

echo "▸ un banc qui n'a pas pu rendre son compte n'est pas une porte périmée"
cas_porte "une exception PHP non interceptée (code 255) rend NON CONTRÔLÉE" exception.php "•"
cas_porte "un plantage muet est vu par son seul code de sortie" muet.php "•"
cas_porte "un prérequis dit en clair, sorti en 1, reste NON CONTRÔLÉE" prerequis.sh "•"

echo "▸ et le rouge légitime reste rouge"
cas_porte "témoin : un banc qui tourne et dont la porte attend un autre total" perime.php "✗"
cas_porte "témoin : un banc qui rend son total est vert" sain.php "✓"
cas_porte "un total annoncé AVANT la mort garde sa porte juste" total-puis-mort.php "✓"

echo "▸ la raison affichée ne se prend jamais sur une ligne de succès"
cas_porte "un banc qui échoue en 3 reste NON CONTRÔLÉE" mot-dans-un-succes.sh "•"
cas_porte "un banc qui échoue en 4 sans mot reconnu, aussi" muet-non-nul.sh "•"
ligne=$(printf '%s\n' "$SORTIE" | grep -m1 -F 'bancs/mot-dans-un-succes.sh')
case "$ligne" in
  *"fichier en place absent"*)
    printf '  ✗ la raison cite une ligne de SUCCÈS du banc\n     %s\n' "$ligne"
    FAUX=$((FAUX + 1)) ;;
  *)
    printf '  ✓ la raison ne cite pas la ligne de succès qui porte « absent »\n'
    JUSTES=$((JUSTES + 1)) ;;
esac
ligne=$(printf '%s\n' "$SORTIE" | grep -m1 -F 'bancs/muet-non-nul.sh')
case "$ligne" in
  *"code de sortie 4"*)
    printf '  ✓ sans ligne d'"'"'échec lisible, le code de sortie est annoncé\n'
    JUSTES=$((JUSTES + 1)) ;;
  *)
    printf '  ✗ aucune cause annoncée pour un échec muet\n     %s\n' "$ligne"
    FAUX=$((FAUX + 1)) ;;
esac

echo "▸ les bancs se rejouent sous la condition du runner (SIGPIPE ignoré)"
cas_porte "un banc qui ne cède que sous SIGPIPE ignoré est VU" sigpipe.sh "•"
ligne=$(printf '%s\n' "$SORTIE" | grep -m1 -F 'bancs/sigpipe.sh')
case "$ligne" in
  *"échec(s) sur 3"*)
    printf '  ✓ la raison cite la ligne que le banc marque en échec\n'
    JUSTES=$((JUSTES + 1)) ;;
  *)
    printf '  ✗ la raison ne cite pas la ligne d'"'"'échec du banc\n     %s\n' "$ligne"
    FAUX=$((FAUX + 1)) ;;
esac
# Témoin du témoin : sans le trap, ce banc rend 3/3 et serait ✓. S'il passe au
# vert ici, le contrôle a cessé de porter la condition du runner.
if printf '%s\n' "$SORTIE" | grep -qE '^  ✓ .*bancs/sigpipe\.sh'; then
  printf '  ✗ le banc SIGPIPE est vert : le trap du contrôle ne joue plus\n'
  FAUX=$((FAUX + 1))
else
  printf '  ✓ il ne passe pas au vert : le trap joue bien\n'
  JUSTES=$((JUSTES + 1))
fi

echo "▸ le verdict global"
if printf '%s\n' "$SORTIE" | grep -q 'NON CONTRÔLÉE'; then
  printf '  ✓ les portes non contrôlées sont DITES dans le verdict\n'
  JUSTES=$((JUSTES + 1))
else
  printf '  ✗ le verdict ne dit pas les portes non contrôlées\n'
  FAUX=$((FAUX + 1))
fi
if [ "$RC" != 0 ]; then
  printf '  ✓ un périmètre partiel vaut le rouge (code %s)\n' "$RC"
  JUSTES=$((JUSTES + 1))
else
  printf '  ✗ code 0 sur un périmètre partiel\n'
  FAUX=$((FAUX + 1))
fi

echo
if [ "$FAUX" = 0 ]; then
  echo "OK — $JUSTES/$JUSTES propriétés du tri tiennent."
  exit 0
fi
echo "ÉCHEC — $FAUX/$((JUSTES + FAUX)) propriété(s) du tri ne tiennent pas."
exit 1
