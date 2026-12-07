#!/bin/bash
# Garde-fou — les copies du journal pour le panneau de veille ne sortent pas son
# jeton, et rien ne les écrit en privilégié.
#
# 🔑 Le panneau s'ouvre par une URL qui porte son jeton. Une copie du journal
# lisible par tous le donnait à n'importe quel compte de la machine. Les cas
# vérifient les deux protections, parce qu'elles ne se valent pas : retirer les
# lignes empêche la fuite, fermer la copie la borne si une ligne passait.
#
# 🔑 Le cas qui mesure l'abaissement ne compte pas les appels à `runuser` : il
# trace l'identité apparente de chaque outil d'écriture et exige qu'AUCUNE
# écriture n'ait eu lieu en root. Un banc qui mesure qu'une commande est invoquée
# ne dit rien de ce qui passe dedans.
#
# ⚠️ Les codes attendus sont EXACTS, jamais « différent de 0 » : un script qui
# meurt pour une tout autre raison — `set -u` sur une variable neuve — rend un
# code non nul et passait alors tous les cas de refus à la fois.
#
# Usage : bash tests/test_admin_feed.sh
# Sortie : 0 si les cas se comportent comme attendu.

set -uo pipefail

ICI="$(cd "$(dirname "$0")" && pwd)"
SCRIPT="$ICI/../tools/admin_feed.sh"
[ -r "$SCRIPT" ] || { echo "admin_feed.sh introuvable : $SCRIPT" >&2; exit 1; }

# ⚠️ root lit et écrit malgré les droits : les cas « illisible » et « écriture
# refusée » seraient verts sans rien prouver. Le banc refuse de se jouer plutôt
# que de rendre un vert qui ne tient pas. La CI le lance sans conteneur, donc
# sans privilège (`structure.yml`, job `selfright`).
if [ "$(id -u)" -eq 0 ]; then
    echo "ÉCHEC — ce banc ne se joue pas en root : il mesure des refus de droits." >&2
    exit 1
fi

for outil in stat timeout mkfifo sha256sum; do
    command -v "$outil" >/dev/null 2>&1 || { echo "$outil est requis par ce banc" >&2; exit 1; }
done

# Les outils que les témoins remplacent, résolus avant tout détournement de PATH.
# ⚠️ La liste ne se limite pas à ce que le script appelle AUJOURD'HUI : mesurée
# sur les cinq outils en place, la propriété « rien en privilégié » laissait un
# `touch`, un `cp` ou un `tee` futur sans témoin, donc invisible.
OUTILS_SURVEILLES=""
for nom in cat chmod mv rm mkdir touch cp tee install ln truncate dd; do
    vrai=$(command -v "$nom" 2>/dev/null) || continue
    OUTILS_SURVEILLES="$OUTILS_SURVEILLES $nom:$vrai"
done

BAC=$(mktemp -d)
# Les cas posent des liens dans le bac : `find -delete` les retire sans les
# suivre, et le `chmod` d'abord parce qu'un cas ferme le répertoire des copies.
trap 'chmod -R u+rwX "$BAC" 2>/dev/null; find "$BAC" -mindepth 1 -delete 2>/dev/null; rmdir "$BAC" 2>/dev/null' EXIT

echecs=0
ok()  { echo "  ✓ $1"; }
nok() { echo "  ✗ $1" >&2; echecs=$((echecs + 1)); }

JETON=0123456789abcdef0123456789abcdef

corpus() {
    cat <<CORPUS
192.0.2.1 - - [04/Oct/2026:00:15:43 +0200] "GET / HTTP/1.1" 200 44551 "-" "lecteur"
192.0.2.2 - - [04/Oct/2026:00:16:01 +0200] "GET /w-$JETON/ HTTP/1.1" 200 9000 "-" "navigateur"
192.0.2.2 - - [04/Oct/2026:00:16:02 +0200] "GET /style.css HTTP/1.1" 200 120 "https://justice.example.org/w-$JETON/" "navigateur"
CORPUS
}

# Une empreinte qui ne confond pas « identiques » et « tous les deux absents » :
# `sha256sum < fichier-absent` laisse la variable VIDE, et deux vides se
# comparent égaux.
empreinte() { # empreinte <fichier>
    [ -s "$1" ] || { echo "ABSENT-OU-VIDE"; return 0; }
    sha256sum < "$1" | cut -d' ' -f1
}

# Le mode est une BORNE, pas une égalité : 600 est plus fermé que 640, donc
# conforme. Exigé : rien pour « autres », au plus `r` pour le groupe, et le
# propriétaire peut lire. Testé en égalité, un durcissement du umask rougissait.
mode_ferme() { # mode_ferme <fichier>
    local m
    m=$(stat -c '%a' "$1" 2>/dev/null) || return 1
    [ -n "$m" ] || return 1
    m=$((8#$m))
    [ $((m & 8#037)) -eq 0 ] && [ $((m & 8#400)) -ne 0 ]
}

# Remet journaux et répertoire des copies dans l'état nominal, sans jamais sortir
# du bac : `find -delete` ne suit pas les liens que les cas y posent.
# Le répertoire des copies, lui, doit rester fermé aux « autres » : il porte les
# accès des visiteurs, et le panneau y entre par le compte de PHP. Aucune
# assertion ne lisait son mode.
repertoire_ferme() { # repertoire_ferme <répertoire>
    local m
    m=$(stat -c '%a' "$1" 2>/dev/null) || return 1
    [ -n "$m" ] || return 1
    [ $(( $((8#$m)) & 8#007 )) -eq 0 ]
}

reset() {
    chmod -R u+rwX "$BAC/nginx" "$BAC/admin" 2>/dev/null
    for d in "$BAC/nginx" "$BAC/admin"; do
        [ -d "$d" ] && find "$d" -mindepth 1 -delete
    done
    mkdir -p "$BAC/nginx" "$BAC/admin"
    corpus > "$BAC/nginx/access.log"
    cp "$BAC/nginx/access.log" "$BAC/nginx/access.log.1"
}

# `timeout` DEVANT : un journal remplacé par un tube nommé ferait bloquer `grep`
# sans fin, et le banc attendrait avec lui. 124 dit « il a bloqué ».
lancer() {
    timeout 20 env SELFJUSTICE_NGINX_LOG="$BAC/nginx/access.log" \
                   SELFJUSTICE_ADMIN_DIR="$BAC/admin" \
                   bash "$SCRIPT"
}

# ── 1 — ce que la copie garde, ce qu'elle retire, et comment elle est fermée ──
echo "▸ Ce que la copie garde, ce qu'elle retire"
reset
lancer; code=$?
if [ "$code" -eq 0 ]; then
    ok "code 0"
else
    nok "code $code, attendu 0"
fi
for f in access.log access.log.1; do
    c="$BAC/admin/$f"
    if [ -f "$c" ] && ! grep -q "$JETON" "$c" && grep -q '"GET / HTTP' "$c"; then
        ok "$f : jeton absent (chemin et Referer), ligne ordinaire gardée"
    else
        nok "$f : $(grep -c "$JETON" "$c" 2>/dev/null || echo 'copie absente') ligne(s) portent encore le jeton"
    fi
    if mode_ferme "$c"; then
        ok "$f : $(stat -c '%a' "$c") — rien pour « autres », groupe en lecture au plus"
    else
        nok "$f : mode $(stat -c '%a' "$c" 2>/dev/null) — une copie trop ouverte, ou absente"
    fi
done

# ── 2 — un journal absent reste nominal ──────────────────────────────────────
echo
echo "▸ Un journal absent n'est pas une erreur"
reset
rm -f "$BAC/nginx/access.log.1"
lancer; code=$?
if [ "$code" -eq 0 ] && [ ! -e "$BAC/admin/access.log.1" ]; then
    ok "pas de journal tourné → code 0, rien d'inventé"
else
    nok "journal tourné absent → code $code (attendu 0), copie $( [ -e "$BAC/admin/access.log.1" ] && echo inventée || echo absente)"
fi

# ── 3 — un journal vide est un succès, pas une panne ─────────────────────────
echo
echo "▸ Un journal vide reste un succès"
reset
: > "$BAC/nginx/access.log"
: > "$BAC/nginx/access.log.1"
lancer; code=$?
if [ "$code" -eq 0 ] && [ -f "$BAC/admin/access.log" ] && [ ! -s "$BAC/admin/access.log" ]; then
    ok "journal vide → code 0, copie vide en place (grep rend 1 sans que ce soit un échec)"
else
    nok "journal vide → code $code (attendu 0), copie $( [ -f "$BAC/admin/access.log" ] && echo "de $(wc -c < "$BAC/admin/access.log") o" || echo absente)"
fi

# ── 4 — une copie déjà là est RAFRAÎCHIE ─────────────────────────────────────
echo
echo "▸ Une copie en place est rafraîchie, pas laissée telle quelle"
reset
lancer >/dev/null 2>&1
{ corpus; echo '198.51.100.9 - - [05/Oct/2026:09:00:00 +0200] "GET /nouvelle HTTP/1.1" 200 10 "-" "second-passage"'; } > "$BAC/nginx/access.log"
lancer; code=$?
if [ "$code" -eq 0 ] && grep -q 'second-passage' "$BAC/admin/access.log"; then
    ok "la ligne apparue entre deux passages est dans la copie"
else
    nok "code $code — la copie n'a pas suivi la source (une copie figée est le défaut d'origine)"
fi

# ── 5 — un corpus long, le jeton au milieu ───────────────────────────────────
echo
echo "▸ Un corpus de 200 lignes, le jeton en son milieu"
reset
: > "$BAC/nginx/access.log"
for i in $(seq 1 200); do
    if [ "$i" -eq 100 ]; then
        echo "203.0.113.$((i % 250)) - - [04/Oct/2026:01:00:00 +0200] \"GET /w-$JETON/ HTTP/1.1\" 200 7 \"-\" \"ligne-$i\"" >> "$BAC/nginx/access.log"
    else
        echo "203.0.113.$((i % 250)) - - [04/Oct/2026:01:00:00 +0200] \"GET /p$i HTTP/1.1\" 200 7 \"-\" \"ligne-$i\"" >> "$BAC/nginx/access.log"
    fi
done
cp "$BAC/nginx/access.log" "$BAC/nginx/access.log.1"
lancer; code=$?
gardees=$(grep -c . "$BAC/admin/access.log" 2>/dev/null || echo 0)
if [ "$code" -eq 0 ] && [ "$gardees" -eq 199 ] && ! grep -q "$JETON" "$BAC/admin/access.log"; then
    ok "199 lignes sur 200 gardées, la centième retirée"
else
    nok "code $code — $gardees ligne(s) gardée(s) sur 199 attendues, jeton $(grep -c "$JETON" "$BAC/admin/access.log" 2>/dev/null || echo '?') fois"
fi

# ── 6 — un journal présent mais ILLISIBLE : code 1 exact, copie intacte ──────
echo
echo "▸ Un journal PRÉSENT mais illisible est une anomalie, pas un silence"
reset
lancer >/dev/null 2>&1
avant=$(empreinte "$BAC/admin/access.log")
chmod 000 "$BAC/nginx/access.log"
trace=$(lancer 2>&1 >/dev/null); code=$?
apres=$(empreinte "$BAC/admin/access.log")
chmod 644 "$BAC/nginx/access.log"
if [ "$code" -eq 1 ]; then
    ok "journal illisible → code 1 exact (la convention de lib_journal.sh)"
else
    nok "journal illisible → code $code, attendu 1"
fi
if printf '%s' "$trace" | grep -q "n'est pas lisible par $(id -un)" \
   && printf '%s' "$trace" | grep -qF "$BAC/nginx/access.log"; then
    ok "le message nomme le fichier ET le compte"
else
    nok "le message ne nomme pas les deux : [$trace]"
fi
if [ "$avant" = "ABSENT-OU-VIDE" ]; then
    nok "rien à comparer : la copie d'avant était absente ou vide, le cas ne mesure rien"
elif [ "$avant" = "$apres" ]; then
    ok "la copie d'avant est laissée intacte, pas vidée"
else
    nok "la copie a changé alors que la source était illisible"
fi

# ── 7 — la source n'est pas un fichier régulier : refus SANS blocage ─────────
echo
echo "▸ Un tube nommé à la place du journal : refus, et surtout pas d'attente"
reset
lancer >/dev/null 2>&1
avant=$(empreinte "$BAC/admin/access.log")
rm -f "$BAC/nginx/access.log"
mkfifo "$BAC/nginx/access.log"
trace=$(lancer 2>&1 >/dev/null); code=$?
apres=$(empreinte "$BAC/admin/access.log")
rm -f "$BAC/nginx/access.log"
if [ "$code" -eq 124 ]; then
    nok "le script a BLOQUÉ sur le tube : une instance de plus toutes les 2 minutes"
elif [ "$code" -eq 1 ] && printf '%s' "$trace" | grep -q "n'est pas un fichier régulier"; then
    ok "code 1 exact, message qui dit pourquoi, aucune attente"
else
    nok "code $code (attendu 1) — [$trace]"
fi
if [ "$avant" != "ABSENT-OU-VIDE" ] && [ "$avant" = "$apres" ]; then
    ok "la copie d'avant est intacte"
else
    nok "la copie a été touchée (avant=$avant après=$apres)"
fi

# ── 8 — la source est un LIEN : refus, et la cible n'est pas lue ─────────────
echo
echo "▸ Un lien symbolique à la place du journal"
reset
echo "SECRET-QUE-LE-LIEN-DESIGNE" > "$BAC/ailleurs.log"
rm -f "$BAC/nginx/access.log"
ln -s "$BAC/ailleurs.log" "$BAC/nginx/access.log"
trace=$(lancer 2>&1 >/dev/null); code=$?
if [ "$code" -eq 1 ] && printf '%s' "$trace" | grep -q "lien symbolique"; then
    ok "code 1 exact, message qui nomme le lien"
else
    nok "code $code (attendu 1) — [$trace]"
fi
if [ ! -e "$BAC/admin/access.log" ] || ! grep -q "SECRET-QUE-LE-LIEN-DESIGNE" "$BAC/admin/access.log"; then
    ok "le contenu désigné par le lien n'est pas recopié"
else
    nok "le lien a été suivi : la copie porte le fichier désigné"
fi
# Un lien CASSÉ ne doit pas passer pour une absence nominale : `-e` est faux
# dessus, et c'est pour cela que la garde `-L` passe en premier.
rm -f "$BAC/nginx/access.log"
ln -s "$BAC/nulle-part.log" "$BAC/nginx/access.log"
code=$(lancer >/dev/null 2>&1; echo $?)
if [ "$code" -eq 1 ]; then
    ok "un lien cassé rend 1, pas 0 (il n'est pas « absent »)"
else
    nok "lien cassé → code $code, attendu 1 : il passe pour une absence nominale"
fi
rm -f "$BAC/nginx/access.log"

# ── 9 — un lien posé à la place de la COPIE est remplacé, pas suivi ──────────
echo
echo "▸ Un lien posé par PHP à la place de la copie"
reset
: > "$BAC/cible-interdite"
ln -sfn "$BAC/cible-interdite" "$BAC/admin/access.log"
lancer; code=$?
if [ "$code" -eq 0 ] && [ ! -L "$BAC/admin/access.log" ] && [ -f "$BAC/admin/access.log" ]; then
    ok "le lien est remplacé par une copie régulière (mv ne suit pas un lien)"
else
    nok "code $code — la copie est $( [ -L "$BAC/admin/access.log" ] && echo 'restée un lien' || echo 'absente')"
fi
if [ ! -s "$BAC/cible-interdite" ]; then
    ok "le fichier désigné par le lien n'a rien reçu"
else
    nok "le journal a été écrit DANS la cible du lien ($(wc -c < "$BAC/cible-interdite") o)"
fi

# ── 10 — l'écriture échoue : code 2 exact, et aucun .tmp laissé ──────────────
echo
echo "▸ Quand la copie ne peut pas être écrite"
reset
lancer >/dev/null 2>&1
avant=$(empreinte "$BAC/admin/access.log")
chmod 500 "$BAC/admin"
trace=$(lancer 2>&1 >/dev/null); code=$?
chmod 700 "$BAC/admin"
apres=$(empreinte "$BAC/admin/access.log")
if [ "$code" -eq 2 ]; then
    ok "écriture refusée → code 2 exact (distinct du 1 d'une source illisible)"
else
    nok "écriture refusée → code $code, attendu 2"
fi
# ⚠️ La CAUSE est exigée, pas un « a échoué » quelconque : sans le test du statut
# d'écriture, c'est la bascule qui échoue ensuite — même code 2, mais un message
# qui envoie chercher la panne au mauvais endroit. Un défaut planté là restait
# muet tant que ce cas acceptait les deux messages.
if printf '%s' "$trace" | grep -q "l'écriture de" \
   && ! printf '%s' "$trace" | grep -q "la bascule"; then
    ok "le message nomme la bonne cause : l'écriture du temporaire, pas la bascule"
else
    nok "la cause nommée n'est pas la bonne : [$trace]"
fi
if [ "$avant" != "ABSENT-OU-VIDE" ] && [ "$avant" = "$apres" ]; then
    ok "la copie d'avant survit à l'échec"
else
    nok "la copie d'avant a été perdue (avant=$avant après=$apres)"
fi

# ── 11 — sous root sans compte nommé, et avec un compte inconnu ──────────────
echo
echo "▸ Sous root, un compte non nommé ou absent fait refuser"
reset
rm -f "$BAC/admin/access.log"
mkdir -p "$BAC/faux" "$BAC/faux-inconnu"
printf '#!/bin/sh\necho 0\n' > "$BAC/faux/id"
chmod +x "$BAC/faux/id"
trace=$(PATH="$BAC/faux:$PATH" lancer 2>&1 >/dev/null); sans=$?
if [ "$sans" -eq 3 ] && printf '%s' "$trace" | grep -q "SELFJUSTICE_ADMIN_USER"; then
    ok "uid 0 sans compte → code 3 exact, message qui nomme la variable"
else
    nok "uid 0 sans compte → code $sans (attendu 3) — [$trace]"
fi
cat > "$BAC/faux-inconnu/id" <<'IDF'
#!/bin/sh
case "$1" in
  -u) [ -n "${2:-}" ] && exit 1; echo 0 ;;
  -un) echo root ;;
  *) echo 0 ;;
esac
IDF
# Un faux `runuser` ici : sans lui, le cas dépendrait de la machine — sur une
# machine sans runuser, le script refuserait pour CETTE raison et le cas
# accuserait un message manquant au lieu de l'outil absent.
printf '#!/bin/sh\nshift 3\nexec "$@"\n' > "$BAC/faux-inconnu/runuser"
chmod +x "$BAC/faux-inconnu/id" "$BAC/faux-inconnu/runuser"
trace=$(PATH="$BAC/faux-inconnu:$PATH" SELFJUSTICE_ADMIN_USER=fantome lancer 2>&1 >/dev/null); inconnu=$?
if [ "$inconnu" -eq 3 ] && printf '%s' "$trace" | grep -q "fantome"; then
    ok "uid 0 + compte inexistant → code 3 exact, message qui le nomme"
else
    nok "uid 0 + compte inexistant → code $inconnu (attendu 3) — [$trace]"
fi
if [ ! -e "$BAC/admin/access.log" ]; then
    ok "aucune copie écrite dans les deux refus"
else
    nok "une copie a été écrite malgré le refus"
fi

# ── 12 — sous root, AUCUNE écriture n'a lieu en root ─────────────────────────
#
# 🔑 Chaque outil d'écriture est remplacé par un témoin qui note l'identité
# apparente — `runuser` exporte le compte, donc une ligne « root » signale un
# geste privilégié dans le répertoire de PHP — puis exécute le vrai outil, pour
# que le reste du cas reste mesurable. Compter les appels à `runuser` ne dirait
# pas si les écritures passent dedans.
echo
echo "▸ Sous root, l'écriture est abaissée — mesurée outil par outil"
reset
mkdir -p "$BAC/temoins"
cat > "$BAC/temoins/id" <<'IDR'
#!/bin/sh
case "$1" in
  -u) [ -n "${2:-}" ] && { echo 4242; exit 0; }; echo 0 ;;
  -un) echo root ;;
  *) echo 0 ;;
esac
IDR
cat > "$BAC/temoins/runuser" <<'RU'
#!/bin/sh
# runuser -u <compte> -- <commande…>
compte="$2"
shift 3
export SOUS_COMPTE="$compte"
exec "$@"
RU
for paire in $OUTILS_SURVEILLES; do
    nom=${paire%%:*}; vrai=${paire#*:}
    # Les apostrophes sont le point : `$SOUS_COMPTE`, `$JOURNAL_ECRITURES` et
    # `$@` doivent arriver LITTÉRALEMENT dans le témoin, qui les évaluera à son
    # tour. Seuls les deux `%s` sont substitués ici.
    #
    # Trois champs : l'outil, l'identité apparente, puis ses ARGUMENTS — l'ordre
    # des gestes sur un même chemin se lit dans le troisième.
    # shellcheck disable=SC2016
    printf '#!/bin/sh\nprintf "%%s %%s %%s\\n" "%s" "${SOUS_COMPTE:-root}" "$*" >> "$JOURNAL_ECRITURES"\nexec %s "$@"\n' \
        "$nom" "$vrai" > "$BAC/temoins/$nom"
done
chmod +x "$BAC/temoins"/*
: > "$BAC/ecritures"
rm -f "$BAC/admin/access.log" "$BAC/admin/access.log.1"
PATH="$BAC/temoins:$PATH" JOURNAL_ECRITURES="$BAC/ecritures" \
    SELFJUSTICE_ADMIN_USER=php-justice lancer >/dev/null 2>&1; code=$?
if [ "$code" -eq 0 ] && [ -s "$BAC/admin/access.log" ]; then
    ok "uid 0 + compte nommé → code 0, la copie est écrite"
else
    nok "uid 0 + compte nommé → code $code, copie $( [ -s "$BAC/admin/access.log" ] && echo écrite || echo vide)"
fi
en_root=$(awk '$2 == "root"' "$BAC/ecritures" 2>/dev/null | wc -l)
outils=$(cut -d' ' -f1 "$BAC/ecritures" 2>/dev/null | sort -u | tr '\n' ' ')
if [ ! -s "$BAC/ecritures" ]; then
    nok "aucune écriture tracée : les témoins n'ont pas été appelés, le cas ne mesure rien"
elif [ "$en_root" -eq 0 ]; then
    ok "$(grep -c . "$BAC/ecritures") écriture(s) tracée(s) [$outils], aucune en root"
else
    nok "$en_root écriture(s) en ROOT dans le répertoire de PHP : $(awk '$2 == "root" { print $1 }' "$BAC/ecritures" | sort -u | tr '\n' ' ')"
fi
for attendu in cat chmod mv; do
    if printf '%s' "$outils" | grep -qw "$attendu"; then
        ok "l'écriture passe bien par $attendu (le témoin l'a vu)"
    else
        nok "$attendu n'a pas été vu : la chaîne mesurée n'est pas celle du script"
    fi
done
if mode_ferme "$BAC/admin/access.log"; then
    ok "la copie écrite par le chemin abaissé est fermée elle aussi ($(stat -c '%a' "$BAC/admin/access.log"))"
else
    nok "mode $(stat -c '%a' "$BAC/admin/access.log" 2>/dev/null) par le chemin abaissé"
fi
if ! grep -q "$JETON" "$BAC/admin/access.log"; then
    ok "le filtrage du jeton tient aussi par ce chemin"
else
    nok "le jeton est sorti dans la copie écrite par le chemin abaissé"
fi

# ── 13 — le nettoyage du temporaire est abaissé lui aussi ────────────────────
#
echo
echo "▸ Sous root, l'échec d'écriture nettoie sans privilège"
reset
: > "$BAC/ecritures"
chmod 500 "$BAC/admin"
PATH="$BAC/temoins:$PATH" JOURNAL_ECRITURES="$BAC/ecritures" \
    SELFJUSTICE_ADMIN_USER=php-justice lancer >/dev/null 2>&1; code=$?
chmod 700 "$BAC/admin"
en_root=$(awk '$2 == "root"' "$BAC/ecritures" 2>/dev/null | wc -l)
if [ "$code" -eq 2 ]; then
    ok "écriture refusée sous root → code 2 exact"
else
    nok "écriture refusée sous root → code $code, attendu 2"
fi
if [ ! -s "$BAC/ecritures" ]; then
    nok "aucune écriture tracée : le cas ne mesure rien"
elif [ "$en_root" -eq 0 ]; then
    ok "le nettoyage du temporaire passe sous le compte, pas en root"
else
    nok "$en_root geste(s) en ROOT sur le chemin d'échec : $(awk '$2 == "root" { print $1 }' "$BAC/ecritures" | sort -u | tr '\n' ' ')"
fi

# ── 14 — rien dans le répertoire des copies ne porte le jeton ────────────────
#
# Le jeton pourrait sortir par un VOISIN : un `.tmp` oublié, une copie d'un autre
# nom — ce que deux assertions sur `access.log` et `access.log.1` ne voient pas.
echo
echo "▸ Le répertoire des copies, en entier"
reset
# ⚠️ DEUX passages, pas un : un voisin né au second — une copie de sauvegarde, un
# temporaire d'un nom neuf — est invisible à un répertoire qu'on vient de vider.
lancer >/dev/null 2>&1
lancer >/dev/null 2>&1
porteurs=$(grep -rlF "$JETON" "$BAC/admin" 2>/dev/null | tr '\n' ' ')
ouverts=""
for f in "$BAC/admin"/*; do
    [ -f "$f" ] || continue
    mode_ferme "$f" || ouverts="$ouverts $(basename "$f"):$(stat -c '%a' "$f")"
done
if [ -z "$porteurs" ]; then
    ok "aucun fichier du répertoire ne porte le jeton ($(find "$BAC/admin" -mindepth 1 -maxdepth 1 -printf '%f '))"
else
    nok "le jeton est lisible dans : $porteurs"
fi
if [ -z "$ouverts" ]; then
    ok "aucun fichier du répertoire n'est trop ouvert"
else
    nok "fichiers trop ouverts :$ouverts"
fi

# ── 15 — une lecture qui échoue APRÈS la garde ne vide pas la copie ─────────
#
# 🔑 Aucune garde de type n'attrape ce cas : au moment du test la source est
# régulière et lisible. logrotate retire le `.1` entre la garde et l'`open()` de
# `grep` — c'est son travail, pas une anomalie —, et basculer le temporaire sans
# avoir lu ce statut remplace une copie bonne par du vide. Un faux `grep`
# reproduit l'instant, dans ses deux formes : échouer sans rien émettre, et
# échouer en ayant déjà émis une partie des lignes.
echo
echo "▸ Une lecture qui échoue après la garde ne vide pas la copie"
mkdir -p "$BAC/grep-casse"
for forme in muet tronque; do
    reset
    lancer >/dev/null 2>&1
    avant=$(empreinte "$BAC/admin/access.log")
    if [ "$forme" = muet ]; then
        printf '#!/bin/sh\nexit 2\n' > "$BAC/grep-casse/grep"
    else
        printf '#!/bin/sh\necho "une ligne, puis la source disparait"\nexit 2\n' > "$BAC/grep-casse/grep"
    fi
    chmod +x "$BAC/grep-casse/grep"
    trace=$(PATH="$BAC/grep-casse:$PATH" lancer 2>&1 >/dev/null); code=$?
    apres=$(empreinte "$BAC/admin/access.log")
    restes=0
    for t in "$BAC/admin"/*.tmp*; do [ -e "$t" ] && restes=$((restes + 1)); done
    # Code 2, pas 1 : les DEUX sources échouent à la lecture, donc aucune copie
    # n'est posée — et le message doit tout de même nommer la lecture.
    if [ "$code" -eq 2 ] && printf '%s' "$trace" | grep -q "la lecture de"; then
        ok "$forme : code 2 exact (aucune copie posée), message qui nomme la lecture"
    else
        nok "$forme : code $code (attendu 2) — [$trace]"
    fi
    if [ "$avant" = "ABSENT-OU-VIDE" ]; then
        nok "$forme : pas de copie d'avant à juger, le cas ne mesure rien"
    elif [ "$avant" = "$apres" ]; then
        ok "$forme : la copie d'avant est intacte, ni vidée ni tronquée"
    else
        nok "$forme : la copie a été remplacée alors que la lecture avait échoué ($apres)"
    fi
    if [ "$restes" -eq 0 ]; then
        ok "$forme : aucun temporaire laissé derrière"
    else
        nok "$forme : $restes temporaire(s) .tmp laissé(s)"
    fi
done

# ── 16 — aucune copie posée n'est pas un succès ─────────────────────────────
#
# 🔑 Chaque absence est nominale prise seule, et deux absences faisaient donc un
# code 0 : le panneau servait sa dernière copie, figée, annoncée à jour. C'est le
# silence exact que `journal_contenu` ferme par son drapeau `lisible`, et le cas 2
# ne pouvait pas le voir puisqu'il ne retire qu'une des deux sources.
echo
echo "▸ Les deux sources indisponibles : ce n'est pas un succès"
reset
lancer >/dev/null 2>&1
avant=$(empreinte "$BAC/admin/access.log")
rm -f "$BAC/nginx/access.log" "$BAC/nginx/access.log.1"
trace=$(lancer 2>&1 >/dev/null); code=$?
apres=$(empreinte "$BAC/admin/access.log")
if [ "$code" -eq 2 ] && printf '%s' "$trace" | grep -q "aucune copie posée"; then
    ok "les deux journaux absents → code 2 exact, et il le dit"
else
    nok "les deux journaux absents → code $code (attendu 2) — [$trace]"
fi
if [ "$avant" != "ABSENT-OU-VIDE" ] && [ "$avant" = "$apres" ]; then
    ok "la copie d'avant est laissée en place, mais le code ne la déclare plus à jour"
else
    nok "la copie d'avant a bougé (avant=$avant après=$apres)"
fi

# ── 17 — un journal plus gros que le tube, et l'écriture refusée ─────────────
#
# 🔑 Le cas 10 ne pouvait pas voir ce défaut : son corpus fait trois lignes. Quand
# l'écriture est refusée, le lecteur du tube meurt ; au-delà de la capacité du
# tube (64 Kio), `grep` reste bloqué en écriture, prend SIGPIPE et rend 141. Jugé
# avant le statut d'écriture, ce 141 faisait rendre 1 en accusant le journal de
# nginx — donc chercher la panne du côté du groupe `adm`, où tout est normal.
echo
echo "▸ Un journal au-delà de la capacité du tube, écriture refusée"
reset
: > "$BAC/nginx/access.log"
for i in $(seq 1 2000); do
    echo "203.0.113.7 - - [04/Oct/2026:02:00:00 +0200] \"GET /chemin-assez-long-pour-remplir-le-tube-$i HTTP/1.1\" 200 4242 \"-\" \"un-agent-utilisateur-de-taille-ordinaire/1.0\"" >> "$BAC/nginx/access.log"
done
cp "$BAC/nginx/access.log" "$BAC/nginx/access.log.1"
taille=$(wc -c < "$BAC/nginx/access.log")
chmod 500 "$BAC/admin"
trace=$(lancer 2>&1 >/dev/null); code=$?
chmod 700 "$BAC/admin"
if [ "$taille" -le 65536 ]; then
    nok "corpus de $taille o : sous la capacité du tube, le cas ne mesure pas ce qu'il dit"
elif [ "$code" -eq 2 ]; then
    ok "corpus de $taille o, écriture refusée → code 2 exact (et non le 1 du SIGPIPE)"
else
    nok "corpus de $taille o, écriture refusée → code $code, attendu 2 — [$trace]"
fi
if printf '%s' "$trace" | grep -q "l'écriture de" \
   && ! printf '%s' "$trace" | grep -q "la lecture de"; then
    ok "la cause nommée est l'écriture, et le journal de nginx n'est pas accusé"
else
    nok "la cause nommée n'est pas la bonne : [$trace]"
fi

# ── 18 — `runuser` hors du PATH, mais présent sur la machine ────────────────
#
# 🔑 Le PATH que cron donne à une tâche de /etc/cron.d/ qui n'en déclare pas est
# `/usr/bin:/bin`, root compris, et `runuser` vit dans /usr/sbin : cherché par son
# nom seul, il est introuvable et le flux s'arrête toutes les deux minutes sur la
# ligne même que le README recommande.
echo
echo "▸ runuser introuvable par son nom seul, mais présent en /usr/sbin"
reset
if [ ! -x /usr/sbin/runuser ] && [ ! -x /sbin/runuser ]; then
    ok "cas sans objet sur cette machine : runuser n'est ni dans /usr/sbin ni dans /sbin"
else
    mkdir -p "$BAC/sans-runuser"
    cp "$BAC/temoins/id" "$BAC/sans-runuser/id"
    chmod +x "$BAC/sans-runuser/id"
    # Un PATH volontairement amputé de /usr/sbin, comme celui de cron.
    trace=$(PATH="$BAC/sans-runuser:/usr/bin:/bin" SELFJUSTICE_ADMIN_USER=php-justice \
            timeout 20 env SELFJUSTICE_NGINX_LOG="$BAC/nginx/access.log" \
                           SELFJUSTICE_ADMIN_DIR="$BAC/admin" \
                           bash "$SCRIPT" 2>&1 >/dev/null); code=$?
    if printf '%s' "$trace" | grep -q "runuser est absent"; then
        nok "le script refuse alors que runuser est sur la machine : la ligne de cron du README s'arrête"
    else
        ok "le repli sur les chemins absolus tient (code $code, aucun refus pour runuser)"
    fi
fi

# ── 19 — un lien posé sur le TEMPORAIRE n'est pas suivi ─────────────────────
#
# 🔑 Le cas 9 garde cette propriété pour `access.log`, que `mv` ne suit pas. Le
# temporaire est le seul nom que le script ouvre en ÉCRITURE, et une redirection,
# elle, suit un lien : le journal partait dans le fichier désigné — dont le mode
# s'élargissait à 640 — et le `mv` installait ensuite le lien comme copie, si bien
# que le panneau lisait hors de son répertoire.
echo
echo "▸ Le temporaire est retiré avant d'être écrit, et son nom change à chaque passage"
reset
: > "$BAC/ecritures"
PATH="$BAC/temoins:$PATH" JOURNAL_ECRITURES="$BAC/ecritures" \
    SELFJUSTICE_ADMIN_USER=php-justice lancer >/dev/null 2>&1
# Le `cat` du script n'a pas d'argument — c'est le shell qui redirige —, donc
# c'est l'ORDRE des lignes qui porte la propriété : un `rm` sur un temporaire
# doit précéder le premier `cat`.
rang_rm=$(awk '$1 == "rm" && /\.tmp/ { print NR; exit }' "$BAC/ecritures")
rang_cat=$(awk '$1 == "cat" { print NR; exit }' "$BAC/ecritures")
if [ -z "$rang_cat" ]; then
    nok "aucun cat tracé : le cas ne mesure rien"
elif [ -n "$rang_rm" ] && [ "$rang_rm" -lt "$rang_cat" ]; then
    ok "le temporaire est retiré (ligne $rang_rm) avant la redirection (ligne $rang_cat)"
else
    nok "la redirection ouvre le temporaire sans l'avoir retiré : un lien posé à ce nom serait suivi, et le mv installerait ce lien comme copie"
fi
# Deux passages, deux noms : un nom fixe rend l'attaque ciblable ET fait écrire le
# même fichier à deux passages qui se croisent.
noms1=$(awk '$1 == "mv" { for (i = 3; i <= NF; i++) if ($i ~ /\.tmp/) { print $i; exit } }' "$BAC/ecritures")
: > "$BAC/ecritures"
PATH="$BAC/temoins:$PATH" JOURNAL_ECRITURES="$BAC/ecritures" \
    SELFJUSTICE_ADMIN_USER=php-justice lancer >/dev/null 2>&1
noms2=$(awk '$1 == "mv" { for (i = 3; i <= NF; i++) if ($i ~ /\.tmp/) { print $i; exit } }' "$BAC/ecritures")
if [ -z "$noms1" ] || [ -z "$noms2" ]; then
    nok "le nom du temporaire n'a pas été tracé : le cas ne mesure rien"
elif [ "$noms1" != "$noms2" ]; then
    ok "le temporaire change de nom d'un passage à l'autre"
else
    nok "le temporaire porte un nom fixe ($noms1) : prévisible, et partagé par deux passages simultanés"
fi

# ── 20 — un compte d'uid 0 n'abaisse rien ───────────────────────────────────
echo
echo "▸ Sous root, SELFJUSTICE_ADMIN_USER d'uid 0 fait refuser"
reset
rm -f "$BAC/admin/access.log" "$BAC/admin/access.log.1"
mkdir -p "$BAC/faux-root"
# `$1` est celui du témoin, pas du banc : apostrophes voulues.
# shellcheck disable=SC2016
printf '#!/bin/sh\ncase "$1" in\n  -un) echo root ;;\n  *) echo 0 ;;\nesac\n' > "$BAC/faux-root/id"
printf '#!/bin/sh\nshift 3\nexec "$@"\n' > "$BAC/faux-root/runuser"
chmod +x "$BAC/faux-root/id" "$BAC/faux-root/runuser"
trace=$(PATH="$BAC/faux-root:$PATH" SELFJUSTICE_ADMIN_USER=root lancer 2>&1 >/dev/null); code=$?
if [ "$code" -eq 3 ] && printf '%s' "$trace" | grep -q "uid 0"; then
    ok "compte d'uid 0 → code 3 exact, message qui dit pourquoi"
else
    nok "compte d'uid 0 → code $code (attendu 3) — [$trace]"
fi
if [ ! -e "$BAC/admin/access.log" ]; then
    ok "aucune copie écrite : rien n'a tourné en root"
else
    nok "une copie a été écrite, donc en root"
fi

# ── 21 — un octet nul ne vide pas la copie ──────────────────────────────────
#
# 🔑 `grep` traite un fichier à octet nul comme binaire : il dit « fichiers
# binaires correspondent » sur la sortie d'ERREUR et n'émet rien sur la sortie
# standard. La copie publiée faisait zéro octet, avec le code 0. Déclencheur
# ordinaire : un journal tronqué ou complété de nuls après un arrêt brutal.
echo
echo "▸ Un octet nul dans le journal"
reset
printf '192.0.2.1 - - "GET /a HTTP/1.1" 200 1 "-" "avant"\n192.0.2.2 - - "GET /b\000x HTTP/1.1" 200 1 "-" "au-nul"\n192.0.2.3 - - "GET /c HTTP/1.1" 200 1 "-" "apres"\n' > "$BAC/nginx/access.log"
cp "$BAC/nginx/access.log" "$BAC/nginx/access.log.1"
lancer >/dev/null 2>&1; code=$?
if [ "$code" -eq 0 ] && [ -s "$BAC/admin/access.log" ] \
   && grep -aq 'avant' "$BAC/admin/access.log" && grep -aq 'apres' "$BAC/admin/access.log"; then
    ok "les lignes autour du nul sont dans la copie ($(wc -c < "$BAC/admin/access.log") o)"
else
    nok "code $code — copie de $(wc -c < "$BAC/admin/access.log" 2>/dev/null || echo 0) o : un nul la vide en silence"
fi

# ── 22 — deux passages qui se croisent ne mélangent pas leurs lectures ──────
#
# ⚠️ Ce cas est un filet, pas la garde : il ne force pas le chevauchement, donc il
# ne rougit pas à coup sûr sur un temporaire de nom fixe. La propriété — le nom
# change à chaque passage, donc deux passages n'écrivent pas le même fichier — est
# gardée de façon déterministe au cas 19. Ici on vérifie l'invariant sous
# concurrence réelle : la copie publiée est l'image d'un seul passage, jamais un
# mélange que personne n'a servi.
echo
echo "▸ Deux passages simultanés sur le même répertoire de copies"
reset
seq 1 5000 | awk '{printf "203.0.113.1 - - [04/Oct/2026:03:00:00 +0200] \"GET /a-%s HTTP/1.1\" 200 7 \"-\" \"MARQUE-ALPHA\"\n", $1}' > "$BAC/nginx/alpha.log"
seq 1 5000 | awk '{printf "198.51.100.2 - - [04/Oct/2026:03:00:00 +0200] \"GET /b-%s HTTP/1.1\" 200 7 \"-\" \"MARQUE-BETA\"\n", $1}' > "$BAC/nginx/beta.log"
for src in alpha beta; do
    timeout 60 env SELFJUSTICE_NGINX_LOG="$BAC/nginx/$src.log" \
                   SELFJUSTICE_ADMIN_DIR="$BAC/admin" bash "$SCRIPT" >/dev/null 2>&1 &
done
wait
alpha=$(grep -c 'MARQUE-ALPHA' "$BAC/admin/access.log" 2>/dev/null || echo 0)
beta=$(grep -c 'MARQUE-BETA' "$BAC/admin/access.log" 2>/dev/null || echo 0)
if [ "$((alpha + beta))" -eq 0 ]; then
    nok "aucune copie publiée : le cas ne mesure rien"
elif [ "$alpha" -eq 0 ] || [ "$beta" -eq 0 ]; then
    ok "la copie est l'image d'un seul passage ($alpha + $beta lignes)"
else
    nok "la copie publiée mélange les deux passages : $alpha lignes d'un, $beta de l'autre"
fi
restes=0
for t in "$BAC/admin"/*.tmp*; do [ -e "$t" ] && restes=$((restes + 1)); done
if [ "$restes" -eq 0 ]; then
    ok "aucun temporaire laissé par les deux passages"
else
    nok "$restes temporaire(s) laissé(s) après deux passages simultanés"
fi

# ── 23 — le jeton sans barre finale est filtré lui aussi ────────────────────
#
# 🔑 La route du panneau est `^/w-([a-f0-9]{32})/?$` : la barre est OPTIONNELLE,
# donc un navigateur ouvert sur `…/w-<jeton>` envoie un Referer sans barre. Le
# corpus des autres cas met toujours un `/` juste après le jeton, et un filtre
# rétréci à cette forme leur resterait invisible.
echo
echo "▸ Le jeton sans barre finale"
reset
cat > "$BAC/nginx/access.log" <<SANSBARRE
192.0.2.1 - - [04/Oct/2026:00:15:43 +0200] "GET / HTTP/1.1" 200 44551 "-" "lecteur"
192.0.2.9 - - [04/Oct/2026:00:17:00 +0200] "GET /w-$JETON HTTP/1.1" 200 9000 "-" "sans-barre"
192.0.2.9 - - [04/Oct/2026:00:17:01 +0200] "GET /style.css HTTP/1.1" 200 120 "https://justice.example.org/w-$JETON" "sans-barre"
SANSBARRE
cp "$BAC/nginx/access.log" "$BAC/nginx/access.log.1"
lancer >/dev/null 2>&1; code=$?
if [ "$code" -eq 0 ] && ! grep -q "$JETON" "$BAC/admin/access.log" && grep -q '"GET / HTTP' "$BAC/admin/access.log"; then
    ok "chemin et Referer sans barre finale : retirés, ligne ordinaire gardée"
else
    nok "code $code — $(grep -c "$JETON" "$BAC/admin/access.log" 2>/dev/null) ligne(s) au jeton sans barre"
fi

# ── 24 — une écriture interrompue EN COURS ne devient pas la copie ──────────
#
# Le cas 10 mesure une écriture REFUSÉE. Celle-ci commence, puis meurt — disque
# plein, quota atteint : le temporaire existe et il est tronqué.
echo
echo "▸ Une écriture qui meurt après avoir commencé"
reset
lancer >/dev/null 2>&1
avant=$(empreinte "$BAC/admin/access.log")
mkdir -p "$BAC/cat-mourant"
printf '#!/bin/sh\nhead -n 1\nexit 1\n' > "$BAC/cat-mourant/cat"
chmod +x "$BAC/cat-mourant/cat"
trace=$(PATH="$BAC/cat-mourant:$PATH" lancer 2>&1 >/dev/null); code=$?
apres=$(empreinte "$BAC/admin/access.log")
if [ "$code" -eq 2 ] && printf '%s' "$trace" | grep -q "l'écriture de"; then
    ok "écriture interrompue → code 2 exact, cause nommée"
else
    nok "écriture interrompue → code $code (attendu 2) — [$trace]"
fi
if [ "$avant" != "ABSENT-OU-VIDE" ] && [ "$avant" = "$apres" ]; then
    ok "la copie d'avant n'est pas remplacée par la version tronquée"
else
    nok "une copie tronquée a été publiée (avant=$avant après=$apres)"
fi

# ── 25 — les chemins de production ont un défaut, et il est nommé ───────────
#
# 🔑 Tous les cas ci-dessus passent `SELFJUSTICE_NGINX_LOG` et
# `SELFJUSTICE_ADMIN_DIR` : les deux chemins par défaut du script — ceux que la
# ligne de cron utilise, puisqu'elle ne nomme aucune variable — ne sont éprouvés
# par aucun d'eux. Au moins leur présence se mesure : sans défaut, `set -u` tue le
# script sur la vraie ligne de cron.
echo
echo "▸ Les chemins par défaut, ceux que la ligne de cron utilise"
manquants=""
for attendu in 'SELFJUSTICE_NGINX_LOG:-/var/log/nginx/selfjustice-access.log' \
               'SELFJUSTICE_ADMIN_DIR:-/var/lib/selfjustice/admin'; do
    grep -qF "\${$attendu}" "$SCRIPT" || manquants="$manquants ${attendu%%:*}"
done
if [ -z "$manquants" ]; then
    ok "les deux variables ont leur défaut de production, nommé dans le script"
else
    nok "sans défaut, set -u tue le script sous la ligne de cron :$manquants"
fi

# ── 26 — le répertoire des copies est créé, et il naît fermé ────────────────
#
# 🔑 Il préexistait dans tous les cas, parce que le décor le crée : ni son absence
# ni son MODE n'étaient mesurés. Un `mkdir` retiré ou un mode large y passaient
# sans bruit, et ce répertoire porte les accès des visiteurs.
echo
echo "▸ Le répertoire des copies absent"
reset
chmod -R u+rwX "$BAC/admin"
find "$BAC/admin" -mindepth 1 -delete
rmdir "$BAC/admin"
lancer >/dev/null 2>&1; code=$?
if [ "$code" -eq 0 ] && [ -f "$BAC/admin/access.log" ]; then
    ok "le répertoire est créé et les copies posées"
else
    nok "code $code — répertoire $( [ -d "$BAC/admin" ] && echo 'créé, copie absente' || echo 'non créé')"
fi
if repertoire_ferme "$BAC/admin"; then
    ok "il naît fermé aux autres ($(stat -c '%a' "$BAC/admin"))"
else
    nok "mode $(stat -c '%a' "$BAC/admin" 2>/dev/null) : le répertoire des copies est ouvert aux autres"
fi

# ── 27 — un umask large hérité du planificateur ne desserre rien ────────────
#
# cron ne donne pas l'umask d'un shell de connexion. Le script pose le sien ; sans
# cela, les copies et leur répertoire naissent au gré de l'appelant.
echo
echo "▸ Lancé avec un umask de 000"
reset
chmod -R u+rwX "$BAC/admin"
find "$BAC/admin" -mindepth 1 -delete
rmdir "$BAC/admin"
( umask 000; lancer >/dev/null 2>&1 ); code=$?
if [ "$code" -eq 0 ] && repertoire_ferme "$BAC/admin" && mode_ferme "$BAC/admin/access.log"; then
    ok "répertoire $(stat -c '%a' "$BAC/admin") et copie $(stat -c '%a' "$BAC/admin/access.log") malgré umask 000"
else
    nok "code $code — répertoire $(stat -c '%a' "$BAC/admin" 2>/dev/null), copie $(stat -c '%a' "$BAC/admin/access.log" 2>/dev/null)"
fi

# ── 28 — le journal TOURNÉ cassé seul ───────────────────────────────────────
#
# 🔑 Le décor fait `access.log.1` identique à la source courante, et tous les cas
# d'anomalie n'abîment que celle-ci : un échec sur la SECONDE source — avalé,
# silencieux, ou jamais rapporté — restait vert. Les deux sources ne se valent pas
# pour le panneau, mais elles se rapportent de la même façon.
echo
echo "▸ Le journal tourné illisible, la source courante intacte"
reset
chmod 000 "$BAC/nginx/access.log.1"
trace=$(lancer 2>&1 >/dev/null); code=$?
chmod 644 "$BAC/nginx/access.log.1"
if [ "$code" -eq 1 ]; then
    ok "code 1 exact : une source inutilisable, alors qu'une copie est posée"
else
    nok "code $code (attendu 1) : un échec sur le journal tourné est avalé"
fi
if printf '%s' "$trace" | grep -qF "$BAC/nginx/access.log.1"; then
    ok "le message nomme le journal tourné, pas la source courante"
else
    nok "le message ne nomme pas la source en cause : [$trace]"
fi
if [ -f "$BAC/admin/access.log" ] && ! grep -q "$JETON" "$BAC/admin/access.log"; then
    ok "la copie de la source courante est posée quand même"
else
    nok "l'échec sur le journal tourné a emporté la copie courante"
fi

# ── 29 — le jeton ne sort par aucune des deux sorties ───────────────────────
#
# 🔑 Aucune assertion ne regardait ce que le script ÉCRIT : sous cron, sa sortie
# part au courrier de root et au journal du système, deux surfaces de plus où une
# ligne de journal citant le jeton serait lisible.
echo
echo "▸ Les sorties du script, en nominal et en anomalie"
reset
sortie=$(lancer 2>&1)
if [ -z "$sortie" ]; then
    ok "en nominal, le script n'écrit rien du tout"
else
    nok "en nominal, le script parle : [$sortie]"
fi
chmod 000 "$BAC/nginx/access.log"
sortie=$(lancer 2>&1)
chmod 644 "$BAC/nginx/access.log"
if ! printf '%s' "$sortie" | grep -q "$JETON" && ! printf '%s' "$sortie" | grep -q 'GET /style.css'; then
    ok "en anomalie, le message nomme le fichier sans citer une ligne du journal"
else
    nok "une ligne du journal est partie dans la sortie : [$sortie]"
fi

# ── 30 — aucun temporaire laissé, sur TOUS les chemins d'échec ──────────────
#
# Deux chemins sur cinq étaient comptés. Un temporaire oublié dans le répertoire
# des copies est un porteur du jeton de plus — et le cas 14 ne le voit que s'il
# survit au passage suivant.
echo
echo "▸ Les restes de temporaire, sur chaque chemin d'échec"
for decor in illisible tube lien; do
    reset
    case "$decor" in
        illisible) chmod 000 "$BAC/nginx/access.log" ;;
        tube)      rm -f "$BAC/nginx/access.log"; mkfifo "$BAC/nginx/access.log" ;;
        lien)      rm -f "$BAC/nginx/access.log"; ln -s "$BAC/nginx/access.log.1" "$BAC/nginx/access.log" ;;
    esac
    lancer >/dev/null 2>&1
    case "$decor" in
        illisible) chmod 644 "$BAC/nginx/access.log" ;;
        *)         rm -f "$BAC/nginx/access.log" ;;
    esac
    restes=0
    for t in "$BAC/admin"/*.tmp*; do [ -e "$t" ] && restes=$((restes + 1)); done
    if [ "$restes" -eq 0 ]; then
        ok "$decor : aucun temporaire laissé"
    else
        nok "$decor : $restes temporaire(s) laissé(s) dans le répertoire des copies"
    fi
done

# ── 31 — le filtre ne colle pas aux traits du corpus ────────────────────────
#
# 🔑 Les autres cas n'ont qu'un jeton, toujours le même, dans une ligne GET qui
# rend 200. Un filtre rétréci à l'un de ces traits incidents — ce jeton-là, cette
# méthode-là — restait invisible, et le suivant sortait en clair.
echo
echo "▸ Un autre jeton, d'autres méthodes, d'autres codes"
reset
AUTRE=fedcba9876543210fedcba9876543210
cat > "$BAC/nginx/access.log" <<AUTRES
203.0.113.5 - - [05/Oct/2026:10:00:00 +0200] "POST /api/feedback HTTP/1.1" 201 12 "-" "envoi"
203.0.113.6 - - [05/Oct/2026:10:00:01 +0200] "GET /w-$AUTRE/ HTTP/1.1" 200 9000 "-" "second-jeton"
203.0.113.7 - - [05/Oct/2026:10:00:02 +0200] "DELETE /api/x HTTP/1.1" 500 0 "https://justice.example.org/w-$AUTRE" "second-jeton"
203.0.113.8 - - [05/Oct/2026:10:00:03 +0200] "HEAD /absent HTTP/1.1" 404 0 "-" "sonde"
AUTRES
cp "$BAC/nginx/access.log" "$BAC/nginx/access.log.1"
lancer >/dev/null 2>&1; code=$?
if [ "$code" -eq 0 ] && ! grep -q "$AUTRE" "$BAC/admin/access.log"; then
    ok "un jeton qui n'est pas celui des autres cas est retiré lui aussi"
else
    nok "code $code — $(grep -c "$AUTRE" "$BAC/admin/access.log" 2>/dev/null) ligne(s) portent le second jeton"
fi
gardees=0
for motif in '"POST /api/feedback' '"HEAD /absent'; do
    grep -qF "$motif" "$BAC/admin/access.log" && gardees=$((gardees + 1))
done
if [ "$gardees" -eq 2 ]; then
    ok "les lignes POST et HEAD, 201 et 404, sont gardées"
else
    nok "$gardees ligne(s) sur 2 gardées : le filtre mange des lignes ordinaires"
fi

echo
if [ "$echecs" -eq 0 ]; then
    echo "OK — les copies ne sortent pas le jeton, et rien ne les écrit en privilégié."
    exit 0
fi
echo "ÉCHEC — $echecs cas." >&2
exit 1
