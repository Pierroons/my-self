#!/bin/bash
# SelfJustice — copie le journal de nginx là où PHP peut le lire (watch.php)
#
# nginx écrit /var/log/nginx/selfjustice-access.log en 0640, groupe adm, et
# PHP-FPM a open_basedir = /var/www/:/tmp/:/var/lib/selfjustice/:… : il ne peut
# lire ni ce chemin ni ce groupe. La copie va dans
# /var/lib/selfjustice/admin/access.log.
#
# Deux lignes de cron possibles, selon qui peut lire le journal :
#   */2 * * * * www-data  <install>/admin_feed.sh
#   */2 * * * * root SELFJUSTICE_ADMIN_USER=<compte> <install>/admin_feed.sh
# La seconde sert quand le compte de PHP-FPM n'est pas dans le groupe adm —
# c'est le cas dès que les sites ont des identités séparées. root lit alors le
# journal, et TOUT ce qui touche au répertoire des copies est abaissé.
#
# ⚠️ Le compte de lancement décide aussi du PROPRIÉTAIRE des copies : la ligne de
# cron et le propriétaire du répertoire des copies se posent dans le même geste.
# self-right/selfjustice/admin/README.md porte les deux commandes.
#
# Codes rendus :
#   0  au moins une copie est posée et à jour
#   1  une source est là mais inutilisable : illisible, lien, ou pas un fichier
#   2  rien d'utilisable : aucune copie posée — sources toutes indisponibles, ou
#      écriture refusée
#   3  configuration refusée, le travail n'a pas commencé
# Le plus élevé gagne. Les codes 1 et 2 reprennent le sens que
# tools/lib_journal.sh (`journal_contenu`) donne aux siens — une source présente
# et illisible, puis rien de lisible du tout ; le 2 couvre ici une panne d'écriture
# en plus, que cette bibliothèque ne connaît pas puisqu'elle n'écrit rien.

set -u
# Les copies naissent fermées : le `chmod` plus bas ne laisse alors aucune fenêtre.
umask 027

SRC_CUR="${SELFJUSTICE_NGINX_LOG:-/var/log/nginx/selfjustice-access.log}"
SRC_OLD="$SRC_CUR.1"
DST_DIR="${SELFJUSTICE_ADMIN_DIR:-/var/lib/selfjustice/admin}"
DST_CUR="$DST_DIR/access.log"
DST_OLD="$DST_DIR/access.log.1"

# 🔑 Ce qui est interdit n'est pas « root », c'est une écriture PRIVILÉGIÉE dans
# un répertoire que PHP peut modifier : root y suivrait un lien symbolique posé à
# la place d'une copie et écrirait le journal dans n'importe quel fichier de la
# machine. root est donc admis pour LIRE, à condition de nommer le compte qui
# écrira.
ABAISSEMENT=""
RUNUSER=""
if [ "$(id -u)" -eq 0 ]; then
    ABAISSEMENT="${SELFJUSTICE_ADMIN_USER:-}"
    if [ -z "$ABAISSEMENT" ]; then
        echo "admin_feed.sh : sous root, SELFJUSTICE_ADMIN_USER doit nommer le compte de PHP-FPM" >&2
        exit 3
    fi
    # 🔑 `runuser` vit dans /usr/sbin, et le PATH que cron donne à une tâche de
    # /etc/cron.d/ qui n'en déclare pas est `/usr/bin:/bin` — y compris pour root.
    # Cherché par son nom seul, il est introuvable, et le flux s'arrête toutes les
    # deux minutes sur la ligne de cron que le README recommande. Les chemins
    # absolus sont donc essayés ensuite, comme le fait
    # self-security/selfrecover-luks/tests/test_lecture_keyfile.sh pour cryptsetup.
    for candidat in runuser /usr/sbin/runuser /sbin/runuser; do
        if RUNUSER=$(command -v "$candidat" 2>/dev/null) && [ -n "$RUNUSER" ]; then
            break
        fi
        RUNUSER=""
    done
    if [ -z "$RUNUSER" ]; then
        echo "admin_feed.sh : runuser est absent, l'écriture ne peut pas être abaissée" >&2
        exit 3
    fi
    if ! id -u "$ABAISSEMENT" >/dev/null 2>&1; then
        echo "admin_feed.sh : le compte $ABAISSEMENT n'existe pas" >&2
        exit 3
    fi
    # Un compte d'uid 0 passerait toutes les gardes ci-dessus et n'abaisserait
    # rien : `runuser -u root` écrit en root dans le répertoire que PHP modifie,
    # soit exactement ce que le nom du compte est là pour empêcher.
    if [ "$(id -u "$ABAISSEMENT")" -eq 0 ]; then
        echo "admin_feed.sh : SELFJUSTICE_ADMIN_USER doit nommer un compte non privilégié, et $ABAISSEMENT a l'uid 0" >&2
        exit 3
    fi
fi

# Toute écriture dans DST_DIR passe par ici, abaissée si root nous a lancés.
sous_compte() { # sous_compte <commande…>
    if [ -n "$ABAISSEMENT" ]; then
        "$RUNUSER" -u "$ABAISSEMENT" -- "$@"
    else
        "$@"
    fi
}

# 🔑 Le temporaire porte le numéro du passage. Avec un nom fixe, deux passages qui
# se croisent — un journal de plusieurs Go, une contention disque, un chevauchement
# avec logrotate — écrivent le MÊME fichier, et la copie publiée est un mélange des
# deux lectures : un journal que personne n'a jamais servi, et le passage gagnant
# rend 0.
SUFFIXE=$$
TMP_EN_COURS=""

# Un passage interrompu laisserait son temporaire derrière, et il porte un nom que
# le suivant ne réutilise pas.
nettoyer_tmp() {
    [ -n "$TMP_EN_COURS" ] || return 0
    sous_compte rm -f -- "$TMP_EN_COURS"
    TMP_EN_COURS=""
}
trap 'nettoyer_tmp; exit 130' INT TERM HUP

# Lit l'entrée standard et la met dans le TEMPORAIRE de la copie. Rien de plus :
# le temporaire ne devient la copie qu'une fois les deux statuts du tube lus, par
# la bascule au bas de `copier`.
ecrire_tmp() { # ecrire_tmp <temporaire>
    # Les apostrophes sont le point : `$1` doit être évalué par le shell INTERNE,
    # qui reçoit le chemin en argument. Interpolé ici, un chemin à espace ou à
    # métacaractère deviendrait du code.
    #
    # 🔑 Le `rm` d'abord, et il n'est pas un nettoyage : une redirection SUIT un
    # lien symbolique. Un lien posé à ce nom par PHP envoyait le journal dans le
    # fichier désigné — mode élargi à 640 au passage — et le `mv` installait
    # ensuite le LIEN comme copie, si bien que le panneau lisait hors de son
    # répertoire. C'est le seul nom que le script ouvre en écriture ; `mv`, lui,
    # ne suit pas un lien.
    # shellcheck disable=SC2016
    sous_compte /bin/sh -c '
        umask 027
        rm -f "$1"
        cat > "$1" || exit 1
        chmod 640 "$1"
    ' _ "$1"
}

posees=0

# 🔑 Une copie ne sort ni le jeton d'administration ni l'accès de quiconque. Le
# panneau s'ouvre par une URL qui porte son jeton (`/w-<jeton>`), et une copie
# lisible par tous le donnait à n'importe quel compte de la machine. Les lignes
# qui le citent — chemin demandé ou Referer — sont retirées, et la copie est en
# 640, comme le journal de nginx.
copier() { # copier <journal de nginx> <copie>
    # 🔑 Absent, inutilisable et illisible ne se valent pas. `.1` n'existe pas
    # avant la première rotation : son absence est nominale. Un journal PRÉSENT
    # dont on ne peut rien tirer est une anomalie — droits changés par logrotate,
    # compte de lancement qui n'est plus dans adm, ou entrée de répertoire qui
    # n'est plus un journal. Rendue 0, elle figeait la copie et le panneau
    # affichait des accès périmés sans un mot.
    #
    # L'ordre des trois gardes compte : `-L` passe d'abord, parce qu'un lien
    # CASSÉ rend `-e` faux et passerait pour une absence nominale. Et un tube
    # nommé à la place du journal ferait bloquer `grep` sans fin : une instance de
    # plus toutes les deux minutes, jusqu'à la machine.
    if [ -L "$1" ]; then
        echo "admin_feed.sh : $1 est un lien symbolique, pas un journal — copie NON mise à jour" >&2
        return 1
    fi
    [ -e "$1" ] || return 0
    if [ ! -f "$1" ]; then
        echo "admin_feed.sh : $1 n'est pas un fichier régulier — copie NON mise à jour" >&2
        return 1
    fi
    if [ ! -r "$1" ]; then
        echo "admin_feed.sh : $1 existe mais n'est pas lisible par $(id -un) — copie NON mise à jour" >&2
        return 1
    fi

    local tmp="$2.tmp.$SUFFIXE"
    TMP_EN_COURS="$tmp"

    # 🔑 `-a` : un seul octet nul dans le journal — arrêt brutal, disque plein,
    # écriture tronquée — faisait traiter le fichier comme binaire. `grep` émettait
    # alors « fichiers binaires correspondent » sur la sortie d'erreur et RIEN sur
    # la sortie standard : la copie publiée faisait zéro octet, avec le code 0.
    grep -a -v -E '/w-[0-9a-f]{32}' "$1" | ecrire_tmp "$tmp"
    local etats=("${PIPESTATUS[@]}")

    # 🔑 L'ÉCRITURE se juge avant la lecture, et l'ordre inverse coûtait la cause.
    # Quand l'écriture est refusée, le lecteur du tube meurt : au-delà de la
    # capacité du tube — 64 Kio, quelques centaines de lignes de journal — `grep`
    # reste bloqué en écriture, prend SIGPIPE et rend 141. Jugé en premier, ce 141
    # faisait rendre 1 en accusant le journal de nginx, alors que le refus venait
    # du répertoire des copies ; sur un petit journal, le même échec rendait 2.
    # Le statut de `grep` ne vaut donc qu'une fois l'écriture connue bonne.
    if [ "${etats[1]}" -ne 0 ]; then
        echo "admin_feed.sh : l'écriture de $tmp a échoué — copie NON mise à jour" >&2
        nettoyer_tmp
        return 2
    fi
    # grep rend 1 quand il ne garde aucune ligne (journal vide, ou tout filtré) :
    # ce n'est pas un échec. Au-delà, c'en est un, et il arrive sans faute de
    # personne : logrotate peut retirer le `.1` entre la garde ci-dessus et
    # l'`open()` de grep.
    if [ "${etats[0]}" -gt 1 ]; then
        echo "admin_feed.sh : la lecture de $1 a échoué (grep ${etats[0]}) — copie NON mise à jour" >&2
        nettoyer_tmp
        return 1
    fi

    # 🔑 La bascule n'arrive qu'ICI, les deux statuts lus : le `mv` dans le shell
    # d'écriture installait un temporaire dont personne n'avait encore jugé la
    # provenance. Il remplace l'entrée de répertoire sans suivre un lien, et il est
    # atomique : le panneau ne lit jamais une copie à moitié écrite.
    if ! sous_compte mv -f -- "$tmp" "$2"; then
        echo "admin_feed.sh : la bascule de $2 a échoué — copie NON mise à jour" >&2
        nettoyer_tmp
        return 2
    fi
    TMP_EN_COURS=""
    posees=$((posees + 1))
}

sous_compte mkdir -p "$DST_DIR" 2>/dev/null || true

# Les deux appels restent écrits en clair : passer les paires dans une boucle à
# séparateur casserait sur un chemin de journal qui porte un « : ».
code=0
noter() { # noter <code rendu par copier>
    [ "$1" -gt "$code" ] && code="$1"
    return 0
}
copier "$SRC_CUR" "$DST_CUR" || noter "$?"
copier "$SRC_OLD" "$DST_OLD" || noter "$?"

# 🔑 Aucune copie posée n'est pas un succès, même sans anomalie nommée : un
# journal renommé par un déploiement rend les deux sources absentes, cas nominal
# une fois chacun, et le panneau servait alors sa dernière copie — figée, annoncée
# à jour. C'est la propriété que `journal_contenu` garde par son drapeau
# `lisible`, et le silence qu'elle a été écrite pour fermer.
if [ "$posees" -eq 0 ]; then
    echo "admin_feed.sh : aucune copie posée — $SRC_CUR et $SRC_OLD sont indisponibles" >&2
    noter 2
fi
exit "$code"
