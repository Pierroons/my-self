# SelfRecover-LUKS — Guide d'installation

> Déverrouillage d'un serveur entièrement chiffré (LUKS2) par **une seule passphrase de
> récupération**, à distance dès le démarrage, sans cloud ni tiers de confiance.
> Pilier **Self-Security** de l'écosystème MySelf — Licence **AGPL-3.0-or-later**.

Ce guide reproduit une installation **validée sur serveur LNMP Debian 13 Trixie**, puis sur
une racine en **LVM chiffré** — un seul volume LUKS contenant le groupe de volumes, ce que
l'installateur Debian produit en mode assisté. Dans ce cas `ROOT_DEV` est la **partition
LUKS** (ex. `/dev/nvme0n1p3`), jamais le volume logique qui porte `/`. Il n'invente aucune
cryptographie : il assemble LUKS2, Argon2id et un SSH d'amorçage (dropbear) en un protocole
cohérent et auto-hébergé.

---

## ⚠️ Avant de commencer — lis ceci

- Tu manipules le **déverrouillage du disque**. Une erreur peut rendre la machine non
  amorçable. **Garde toujours deux filets** : (1) le slot LUKS **natif** (passphrase classique)
  sur chaque volume — on ne le supprime **jamais** ; (2) une **sauvegarde de l'image d'amorçage**
  avant chaque `update-initramfs`.
- **Teste sur une machine sans données critiques** d'abord (ou avec sauvegardes à jour).
- Toutes les commandes sont à lancer en **root**. Adapte les **variables** ci-dessous à ta machine.

```bash
# --- À ADAPTER À TA MACHINE ---
ROOT_DEV=/dev/nvme0n1p3        # volume LUKS racine (/)
ROOT_NAME=nvme0n1p3_crypt      # son nom dans /etc/crypttab (première colonne)
DATA_DEV=/dev/nvme0n1p4        # volume LUKS secondaire (optionnel, ex. /data)
NET_MODULE=r8169               # module noyau de ta carte réseau (lspci -k | grep -A2 Ethernet)

# --- IMPOSÉ, NE PAS CHANGER ---
SKG=/etc/selfkeyguard          # le keyscript et le hook initramfs lisent ce chemin en dur
```

## Prérequis

- Système déjà installé en **chiffrement intégral** (volume racine LUKS2 + initramfs-tools).
- Paquets :

```bash
apt update
apt install -y cryptsetup cryptsetup-initramfs dropbear-initramfs build-essential \
               libargon2-1 python3-argon2
# libargon2-1 = runtime. Le binaire se lie au runtime : pas besoin de libargon2-dev.
# python3-argon2 = argon2-cffi, dont dépend selfrecover_derive.py (§5). Sans lui,
# l'ajout de slot échoue en ModuleNotFoundError sur une Debian fraîche.
# Sur un poste de travail sans accès distant au démarrage, dropbear-initramfs est inutile.
```

---

## Le chemin court — `install.sh`

`install.sh` fait les §1 à §11, pour les deux parcours. Les sections numérotées décrivent
chaque geste, pour le comprendre ou le faire à la main. Il se lance en root, depuis ce
dossier :

```bash
ROOT_DEV=/dev/nvme0n1p3 \
ENTETE_SAUVEGARDE=/media/cle-usb/entete-racine.img \
SEL_SAUVEGARDE=/media/cle-usb/selfrecover_salt \
  bash install.sh
```

Pour le parcours serveur, ajoute `SSH_PUBKEY` (la clé publique autorisée au démarrage), et
`NET_MODULE` si ta carte réseau demande un module ; pour un volume secondaire, `DATA_DEV` et
`ENTETE_SAUVEGARDE_DONNEES`, la copie de son propre en-tête. Les copies d'en-tête et de sel
sont celles du §4. Sans `SSH_PUBKEY`, `dropbear-initramfs` installé, une clé que l'image
embarquerait (`authorized_keys`, sinon un `id_*.pub` de son dossier) arrête l'installation
avant tout geste : rien ne la bornerait sur le script de secours. Un `authorized_keys` sans
aucune clé l'arrête aussi : sur un poste, supprime-le.

### Chaque étape se juge avant de se faire

Relancé, `install.sh` ne fait que ce qui reste. C'est aussi la voie de mise à jour :
récupère la nouvelle version du dépôt, puis

```bash
bash install.sh --verifier   # ce qui reste à faire ; rien n'est écrit
bash install.sh              # le fait, et seulement cela
```

| Code | `install.sh` | `install.sh --verifier` |
|---|---|---|
| 0 | TERMINÉ : chaque étape, jugée une dernière fois, est en place | rien ne reste |
| 1 | refus ou erreur, avec la raison | refus ou erreur, avec la raison |
| 3 | INCOMPLET, avec la liste de ce qui reste | il reste à faire, avec la liste |

La première pose finit d'ordinaire **INCOMPLÈTE** : l'ajout du slot recover périme la
sauvegarde d'en-tête que le contrôle venait d'accepter (§4). Refais la copie, puis
relance : il le constate et dit TERMINÉ. Un seul passage tourne à la fois (verrou
`/run/selfrecover-install.verrou`).

### Ce qu'une relance garde

- **Les paramètres de la pose.** La pose les écrit dans `$SKG/installe.conf` ; une
  relance reprend ceux que tu ne redonnes pas, et un paramètre redonné l'emporte, l'écart
  étant signalé. Une machine posée avant la 0.7.0 n'a pas ce fichier : le port de dropbear
  et `rootdelay` sont alors repris de sa configuration.
- **La clé d'amorçage.** La pose en garde une copie, `$SKG/cle-amorcage.pub` : la relance
  n'a pas à redonner `SSH_PUBKEY`. Une clé donnée qu'un autre compte que root et toi peut
  modifier est refusée.
- **Les fichiers de la machine.** Dans l'`authorized_keys` d'amorçage, la clé s'ajoute si
  elle manque et les autres lignes restent. Dans `dropbear.conf`, seule la ligne
  `DROPBEAR_OPTIONS` est retouchée. Une ligne `IP=` existante est gardée. Une ligne
  `crypttab` ou `fstab` du volume secondaire qui existe et diffère est signalée, jamais
  réécrite.
- **Les slots.** Si la clé dérivée ouvre déjà le volume, aucun slot n'est ajouté (§5).
- **Le choix du shell d'amorçage** (§8b) : il se lit dans ce qui est posé et ne se repose
  pas.

### Les pièces livrées, et une retouche à la main

Les pièces que la pose installe — keyscript, hook, garde-fou, script de secours,
`format-slot.sh`, `cle-amorcage.sh` — sont relevées dans un manifeste,
`$SKG/installe.sha256` : version, chemin, somme. À la relance, chacune suit l'une de trois
voies :

| La pièce sur la machine | Ce que fait `install.sh` |
|---|---|
| identique à celle du dépôt | rien |
| inchangée depuis sa pose (somme du manifeste) | une copie dans `/root/selfrecover-filets/`, puis le remplacement |
| retouchée à la main | elle est gardée ; l'installation reste INCOMPLÈTE et la nomme |

`PIECES_RETOUCHEES=remplacer` remplace une pièce retouchée après l'avoir copiée dans les
filets ; `PIECES_RETOUCHEES=garder` la garde sans poser la question. Une machine posée
avant la 0.7.0 n'a pas de manifeste : `pieces-avant-manifeste.sha256` porte la somme de
chaque version publiée de chaque pièce. Une copie datée n'est faite que pour un fichier qui
change, et le récapitulatif nomme chacune.

### Les images d'amorçage

Chaque noyau sur lequel la machine peut démarrer — celui qui tourne, et chaque image de
`/boot` dont le noyau a ses modules — est régénéré et jugé à part
(`update-initramfs -u -k <version>`), après une copie de son image dans
`/root/selfrecover-filets/`, du noyau le plus récent au plus ancien. Le juge est le
garde-fou du §11 tel que le dépôt le livre, consulté sans qu'il écrive rien : celui qu'une
version antérieure a posé sur la machine ne connaît pas le mode juge. Une image qu'il n'a
pas pu comparer au disque (elle ne s'extrait pas, un outil manque) est dite NON JUGÉE : le
verdict reste INCOMPLET, et elle n'est pas régénérée, puisque la cause est l'outil qui
manque. Le port de dropbear, `IP=` (avec chaque fichier de `conf.d/`) et les modules se
comparent entre l'image et le disque par leur contenu ; une image dont une autre entrée (le
message) a changé pendant le passage est régénérée, quelle que soit sa date.

### Avant de te fier au système

TERMINÉ dit chaque slot **prouvé le jour de son enrôlement** : il ne dit pas qu'il ouvre
aujourd'hui. Avant de redémarrer :

```bash
bash verifie-slots.sh --eprouve      # la phrase Recover ouvre-t-elle chaque volume enrôlé de la crypttab ?
```

Il demande la phrase Recover sans écho, n'ouvre rien et n'écrit rien ; une phrase fausse
doit être refusée sur chaque volume, sans quoi il dit que le test ne vaut rien.
`bash verifie-slots.sh --inventaire` dit quel secret ouvre quel slot (§6). Un volume inscrit
au marqueur sans ligne dans la crypttab n'est pas visité : l'outil le nomme « NON VISITÉ ».

---

## 1. Compiler la fonction de dérivation

`selfrecover_derive.c` reproduit la dérivation : `clé = Argon2id(passphrase, SHA256(sel:label)[:16], t=3, m=64 MiB, p=4, 32 o)`.
Il lit la passphrase sur **stdin** (jamais en argument) et se lie au **runtime** `libargon2.so.1`.

```bash
cc -O2 -Wall -o selfrecover_derive selfrecover_derive.c -l:libargon2.so.1
install -d -m 0755 "$SKG"
install -m 0755 selfrecover_derive "$SKG/selfrecover_derive_c"
```

Vérifie l'unique dépendance :

```bash
ldd "$SKG/selfrecover_derive_c" | grep argon2     # -> libargon2.so.1
```

### Vecteur de référence — le C et le Python doivent s'accorder

Deux implémentations dérivent la même clé : le C, qui tourne dans l'initramfs, et le
Python, qui ajoute le slot. Si elles divergent, le slot enrôlé par l'un ne s'ouvrira
jamais par l'autre — et on ne s'en aperçoit qu'au redémarrage.

Valeurs de test publiques, sans rapport avec un déploiement réel :

```bash
printf '0011223344556677\n' > /tmp/sel-test
printf '%s' 'correct horse battery staple' \
  | "$SKG/selfrecover_derive_c" --salt-file /tmp/sel-test --label disk --format hex
printf '%s' 'correct horse battery staple' \
  | python3 selfrecover_derive.py --stdin --salt-file /tmp/sel-test --label disk --format hex
```

Les deux doivent afficher :

```
5c32c300f2af84d83bd4db0dd668692f44b692143cdb2cd909a688c49a60a5d6
```

Une différence signale une divergence d'implémentation — paramètres Argon2, encodage
du sel, ou traitement de la fin de ligne. **Ne va pas plus loin tant qu'elles ne
s'accordent pas.**

> [`tests/test_preuve_binaire_boot.sh`](tests/test_preuve_binaire_boot.sh) rejoue ce
> vecteur à chaque intégration continue, en le lisant **dans cette page** plutôt qu'en
> le recopiant : une valeur qui changerait d'un seul côté ferait rougir le banc.

## 2. Générer le sel de déploiement

Sel **unique** à ta machine, indispensable à toute dérivation (à **sauvegarder hors-site**, cf. §13).

```bash
# od et non xxd : depuis Debian 13, xxd est un paquet distinct, absent aussi bien
# d'une installation minimale que d'un bureau GNOME. od vient de coreutils.
# Un sel déjà là ne se remplace JAMAIS : chaque slot qu'il a dérivé cesserait d'ouvrir.
[ -s "$SKG/selfrecover_salt" ] \
  || { head -c 16 /dev/urandom | od -An -tx1 | tr -d ' \n' > "$SKG/selfrecover_salt" \
       && chmod 0400 "$SKG/selfrecover_salt"; }
```

## 3. Déployer le keyscript et le hook initramfs

Copie `selfrecover-keyscript.sh` et `initramfs-hook-selfrecover` (fournis dans ce dépôt),
`selfrecover-secours.sh`, que le hook embarque et que la clé dropbear lance (§8b),
`format-slot.sh`, que le garde-fou du §11 appelle pour juger la borne `keyfile-size`
(§8a) de chaque image, et `cle-amorcage.sh`, avec lequel il relit la clé d'amorçage
embarquée :

```bash
install -m 0755 selfrecover-keyscript.sh        "$SKG/selfrecover-keyscript.sh"
install -m 0755 selfrecover-secours.sh          "$SKG/selfrecover-secours.sh"
install -m 0755 initramfs-hook-selfrecover      /etc/initramfs-tools/hooks/selfrecover
install -m 0755 format-slot.sh                  "$SKG/format-slot.sh"
install -m 0755 cle-amorcage.sh                 "$SKG/cle-amorcage.sh"
```

Les deux parcours le posent : dès que `dropbear-initramfs` est installé, l'image embarque
dropbear, et le garde-fou exige alors le script de secours.

`install -m` remplace sans copie : sur une machine déjà équipée, copie d'abord chaque
pièce en place dans `/root/selfrecover-filets/`, et compare-la (`diff`) à celle du dépôt
— une retouche locale serait perdue. `install.sh` fait ce tri seul (le chemin court, plus
haut). Sur une machine équipée en `raw`, le keyscript du dépôt (hex) ne se pose qu'au
terme de la migration du §15.

> **Piège n°1 — `libgcc_s.so.1`.** Argon2id est multi-thread → le binaire a besoin de
> `libgcc_s.so.1` au démarrage. Cette bibliothèque est chargée **dynamiquement** et reste
> **invisible à `ldd`** : `copy_exec` ne la copie donc pas. Le hook fourni la **force
> explicitement**. Sans elle : `libgcc_s.so.1 must be installed for pthread_exit to work`
> → `Aborted` → `bad password` au démarrage. (Déjà géré dans le hook.)

## 4. Sauvegarder l'en-tête LUKS — **avant** de toucher aux slots

L'étape suivante écrit dans l'en-tête du volume. Une sauvegarde de l'initramfs ou
du `crypttab` ne protège pas de ça : elles couvrent l'**amorçage**, pas la
**corruption de l'en-tête**. En-tête perdu, aucun slot n'ouvre plus rien, quel que
soit l'initrd sur lequel on démarre.

```bash
cryptsetup luksHeaderBackup "$ROOT_DEV" --header-backup-file entete-luks-$(date +%Y%m%d).img
chmod 400 entete-luks-*.img
```

Un volume secondaire a son propre en-tête, et le perdre perd ses données quelle que soit
la phrase : sauvegarde-le de la même façon, dans un fichier à part
(`entete-donnees-<date>.img`).

Vérifie que la sauvegarde porte bien les slots attendus :

```bash
cryptsetup luksDump entete-luks-*.img | grep -cE "^\s+[0-9]+: luks2"
```

> ⚠️ **`luksDump --header <fichier>` n'existe pas.** cryptsetup 2.7.5 rend une erreur
> d'usage : l'option `--header` désigne un en-tête *détaché* accompagnant un périphérique,
> pas un fichier à lire seul. La forme qui lit une sauvegarde est `luksDump <fichier>`,
> tout court. Ce guide portait la mauvaise pendant des mois — l'opérateur à qui on
> demandait de vérifier sa sauvegarde voyait une erreur, et passait.

Trois choses à savoir, et elles comptent autant que la commande :

1. **Rangée sur le volume chiffré, cette sauvegarde ne sert à rien** — au moment où
   on en a besoin, on ne peut plus la lire. Support externe, hors de la machine.
2. **Elle contient les slots.** Quiconque l'obtient peut attaquer les passphrases
   hors ligne, **sans disposer du disque**. À protéger comme le disque lui-même :
   jamais dans une archive, jamais dans un dépôt, jamais en pièce jointe.
3. **Restaurer une sauvegarde ressuscite les slots révoqués depuis.** Une sauvegarde
   antérieure à un `luksKillSlot` réintroduit la clé qu'on croyait supprimée.
   Refaire la sauvegarde après chaque changement de slot, et détruire l'ancienne.

---

### Ces trois règles sont désormais vérifiées, pas seulement écrites

Elles étaient déjà là, et une machine passée en production les a quand même violées :
sa seule copie d'en-tête vivait **dans le volume qu'elle sert à ouvrir**. Un
avertissement écrit qui ne déclenche rien ne vaut pas mieux qu'un avertissement absent.

```bash
ENTETE_SAUVEGARDE=/media/cle-usb/entete-luks-20260916.img \
SEL_SAUVEGARDE=/media/cle-usb/selfrecover_salt \
VOLUMES_LOCAUX="$DATA_DEV" \
  ./verifie-sauvegardes.sh "$ROOT_DEV"

# le volume secondaire : son en-tête seul (il n'a pas de sel)
ENTETE_SAUVEGARDE=/media/cle-usb/entete-donnees-20260916.img SANS_SEL=oui \
VOLUMES_LOCAUX="$ROOT_DEV" \
  ./verifie-sauvegardes.sh "$DATA_DEV"
```

Il vérifie ce qui est mesurable :

- la sauvegarde se lit, et c'est un en-tête LUKS ;
- elle appartient à **ce** volume (même UUID) ;
- elle n'est **pas périmée** : mêmes slots qu'au disque, chacun avec le même sel. Un slot
  changé, retiré ou ajouté depuis la copie la périme, et le refus nomme lequel. Le nombre
  de slots ne suffirait pas : un changement de phrase le garde, et restaurer la copie
  d'avant rendrait l'ancienne phrase ;
- son support est un disque qu'il sait nommer, et ce n'est ni une mémoire volatile, ni la
  partition d'amorçage (`/boot`, `/boot/efi`, `/boot/firmware`), ni le disque physique du
  volume, ni un support qui descend d'un volume chiffré de la machine : chaque volume que la
  crypttab ouvre, et ceux que `VOLUMES_LOCAUX` nomme. Un disque `noauto` ouvert par sa propre
  phrase n'en est pas : clé `none` ou `-`, sans `keyscript=`, `tpm2-device=`, `fido2-device=`,
  `pkcs11-uri=`, `tcrypt-keyfile=` ni `header=`, et sans fichier `<nom>.key` dans `/etc/cryptsetup-keys.d/` ou
  `/run/cryptsetup-keys.d/`, où systemd chercherait sa clé. Une image montée en boucle se
  juge par ce qui la porte — le support de son fichier, ou le périphérique où elle est
  posée —, chaque boucle d'un support qui en a plusieurs, sur un seul niveau. Un support
  qu'il ne sait rapporter ni à un disque ni à un disque optique est refusé, comme un système
  de fichiers qui ne dit pas où sont ses données (overlay, eCryptfs, un pool ZFS, autofs, un
  FUSE local, rclone compris : un « remote » peut chiffrer un dossier de la machine) ; un
  partage réseau est accepté, et les FUSE qui en sont un ou mènent à un appareil branché
  (sshfs, glusterfs, s3fs, un téléphone en MTP, un WebDAV par son adresse) — sauf quand sa
  source désigne la machine même (`localhost`, `127.x`, `::1`, son nom).

`install.sh` le lance pour la racine, et pour le volume secondaire avec
`ENTETE_SAUVEGARDE_DONNEES`, **avant l'ajout de leur slot** — le premier geste
irréversible — et refuse d'aller plus loin s'il échoue. Une fois le slot ajouté, cet ajout
a lui-même périmé la copie : l'installation reste INCOMPLÈTE, sans rien arrêter, jusqu'à
ce que la copie soit refaite.

> ⚠️ **Ce qu'aucun script ne peut mesurer : « hors du bâtiment ».** Se contenter de
> « un fichier existe » serait satisfait par une copie posée sur le volume chiffré —
> précisément le défaut. Le contrôle ne remplace donc pas le geste, il empêche
> seulement de croire qu'on l'a fait.

**Refais la copie après chaque changement de slot**, et garde-n'en qu'une par volume : le
contrôle ne juge que celle que tu lui nommes, et une copie plus ancienne laissée ailleurs
ressusciterait, restaurée, les slots retirés depuis (règle 3). `install.sh --verifier` dit
quand une copie est périmée. Si tu assumes le risque, `J_ACCEPTE_SANS_SAUVEGARDE=oui`
laisse passer — et inscrit ce choix dans `$SKG/renoncements.log`, parce qu'une alarme
sans porte de sortie se contourne en éditant le script, sans laisser de trace.

## 5. Ajouter le slot « récupération » sur chaque volume

`setup-add-selfrecover-slot.sh` ajoute un slot LUKS dont la clé = dérivation (label `disk`)
de la passphrase recover. **Autorisé par une passphrase existante** (le slot natif).
Utilise **la même passphrase recover** pour tous les volumes (c'est le secret unifié).

Pour tirer la passphrase :

```bash
python3 genere-passphrase.py        # 7 mots par défaut ; passe un nombre pour en avoir plus
```

Il affiche les deux formes — avec et sans espaces — et **la longueur en caractères de
chacune**. À lancer dans un vrai terminal : la passphrase s'affiche à l'écran et
n'est écrite nulle part.

> **⚠️ Fixe la convention d'espacement AVANT d'enrôler, et note-la.** La dérivation
> ne normalise rien : `sept mots separes` et `septmotssepares` donnent deux clés
> différentes. Une hésitation sur ce point rend le slot inouvrable **sans que rien ne
> le signale** — la double saisie ne valide que la répétition, pas l'exactitude.
>
> Le déploiement de référence enrôle les mots **concaténés, sans séparateur**. Note
> la **longueur en caractères** à côté de la passphrase sur son support : c'est ce
> qui permet de vérifier, au moment de l'enrôlement, qu'on saisit bien ce qu'on a
> écrit.
>
> **Les blancs de bord** : la *dérivation* ne normalise rien, et les chemins de saisie
> non plus — `/lib/cryptsetup/askpass` transmet la frappe telle quelle, et le repli du
> keyscript comme le script de secours lisent par `IFS= read -r`, qui garde les blancs.
> Un blanc en tête ou en fin ne se voit pas à la frappe et ferait partie de la clé :
> `setup-add-selfrecover-slot.sh` refuse donc une phrase qui en porte, ainsi qu'une
> phrase vide.
>
> Et surtout : **ne normalise jamais les espaces dans la dérivation** pour corriger
> une hésitation. Ce serait le correctif évident, et il romprait tout slot déjà
> enrôlé — y compris ceux des machines qu'on n'a pas sous la main.

```bash
SELFRECOVER_SALT="$(cat $SKG/selfrecover_salt)" ./setup-add-selfrecover-slot.sh "$ROOT_DEV"
SELFRECOVER_SALT="$(cat $SKG/selfrecover_salt)" ./setup-add-selfrecover-slot.sh "$DATA_DEV"   # si volume secondaire
```

Relancé, il n'ajoute pas un slot de plus : si la clé dérivée ouvre déjà le volume, il
n'assure que le marqueur de format (§15). Si le dérivateur de l'amorçage n'ouvre pas le
slot qu'il vient d'ajouter (§6), un slot qu'ouvre cette clé est retiré aussitôt — le volume
en garde autant qu'avant — et le script sort en erreur.

Vérifie (le nouveau slot apparaît) :

```bash
cryptsetup luksDump "$ROOT_DEV" | grep -E "^\s+[0-9]+: luks2"
```

## 6. Vérifier le slot **avant** d'en dépendre pour démarrer

Le slot vient d'être créé, mais rien ne prouve encore que la dérivation le
reproduira. Le vérifier maintenant coûte dix secondes ; le découvrir au
redémarrage coûte une session de secours.

Il faut le vérifier **par le chemin qu'empruntera le démarrage**, et pas par un
chemin voisin — voir l'encadré plus bas.

> **`setup-add-selfrecover-slot.sh` le fait déjà** : il enrôle avec le dérivateur
> Python et prouve avec `selfrecover_derive_c`, celui de l'amorçage. Sans ce binaire
> il refuse, avant d'écrire dans l'en-tête. Les commandes ci-dessous restent celles
> d'une machine dont le slot a été posé par un outillage plus ancien, ou d'une seconde
> lecture avant un geste sur une machine en service. Le comportement est gardé par
> [`tests/test_preuve_binaire_boot.sh`](tests/test_preuve_binaire_boot.sh).
>
> **`verifie-slots.sh` fait cette seconde lecture sur tous les volumes à la fois**, avec
> le label et le format que la machine porte (le keyscript en service, le marqueur du
> §15) :
>
> ```bash
> bash verifie-slots.sh --eprouve      # 0 chaque volume enrôlé de la crypttab ouvre · 1 l'un refuse · 2 rien n'est prouvé (test sans valeur, outil en échec, configuration illisible)
> bash verifie-slots.sh --inventaire   # quel secret ouvre quel slot : native, Recover, fichier-clé, ou rien de connu
> ```
>
> `--eprouve` présente aussi une phrase fausse à chaque volume : si elle est acceptée, il le
> dit, car un test qui répond toujours oui ne prouve rien. Un outil qui échoue (dérivateur,
> `cryptsetup` en panne) donne « épreuve impossible », jamais « refusée ». `--inventaire`
> nomme aussi un slot Recover de l'autre format, résidu d'un enrôlement antérieur (§15).
> Garde : [`tests/test_verifie_slots.sh`](tests/test_verifie_slots.sh).

```bash
read -rs -p "Passphrase recover : " P; echo        # jamais en argv, jamais dans l'historique

# 1. LE contrôle qui compte : par STDIN, exactement comme au démarrage
printf '%s' "$P" \
  | "$SKG/selfrecover_derive_c" --salt-file "$SKG/selfrecover_salt" --label disk --format hex \
  | cryptsetup open --test-passphrase --key-file=- "$ROOT_DEV" \
  && echo "✅ le slot ouvre le volume PAR LE CHEMIN DU BOOT"

# 2. Par fichier, comme l'enrôlement — utile seulement pour comparer les deux
printf '%s' "$P" \
  | "$SKG/selfrecover_derive_c" --salt-file "$SKG/selfrecover_salt" --label disk --format hex \
  > /run/sr-test.key
cryptsetup open --test-passphrase --key-file /run/sr-test.key "$ROOT_DEV" \
  && echo "   (par fichier : ouvre aussi)"
rm -f /run/sr-test.key; unset P
```

`--test-passphrase` ne monte rien et ne modifie rien : il répond seulement « cette
clé ouvre-t-elle ce volume ». Tant que **le contrôle n° 1** n'a pas répondu oui,
**ne branche pas le keyscript** : l'amorçage dépendrait d'une dérivation non prouvée.

### 🔑 Pourquoi le n° 1 passe par un tube

Les deux lectures rendent aujourd'hui le même verdict, y compris en cas d'échec. Le
n° 1 reste le contrôle qui compte parce qu'il emprunte le chemin de l'amorçage,
dérivateur compris, au lieu d'un chemin qui lui ressemble.

Le démarrage passe **toujours** par `--key-file=-` : sous Debian,
`unlock_mapping()` reçoit la sortie du keyscript par un tube et n'a pas d'autre mode.
La section « from stdin » de `cryptsetup(8)` vise un autre cas : ici, ce n'est pas la
lecture d'une *passphrase* mais celle d'un *keyfile* dont la source est stdin, et le
flux y est lu **en entier**, sauts de ligne compris. Une clé binaire contenant un `0x0A` y passe donc
intacte.

Ce qui casse, en revanche, c'est un saut de ligne **final** : un `echo` au lieu d'un
`printf '%s'` fait 65 caractères au lieu de 64, et la clé présentée n'est plus celle
qui a été enrôlée. Le n° 1 le voit, le n° 2 aussi — mais seul le n° 1 reproduit la
chaîne complète, dérivateur compris, telle que l'amorçage la rejouera.

> **La matrice complète est mesurée dans [`docs/cryptsetup-lecture-cle.md`](docs/cryptsetup-lecture-cle.md)**,
> et gardée par [`tests/test_lecture_keyfile.sh`](tests/test_lecture_keyfile.sh). Ce
> document existe parce que le guide a affirmé le contraire, le 22 août 2026 :
> que `cryptsetup` tronquait au premier `0x0A` sur ce chemin, et qu'une installation
> sur huit devenait non amorçable. La mesure l'a démenti.

Vérifie aussi les paramètres du nouveau slot :

```bash
cryptsetup luksDump "$ROOT_DEV" | grep -A6 "^  1: luks2"
```

`cryptsetup` **recalibre le PBKDF à chaque `luksAddKey`**, selon la mémoire libre du
moment : deux slots du même volume peuvent afficher des `Memory` très différents —
209 MiB et 155 MiB sur le déploiement de référence, sans aucune intention. Ce n'est
pas un défaut, mais retiens que **le déverrouillage exige la mémoire inscrite dans le
slot** : un slot créé sur une machine au repos peut devenir difficile à ouvrir dans
un environnement plus contraint. Ne fige pas `--pbkdf-memory` pour autant : le faire
à la baisse affaiblit le slot, et c'est le geste d'« optimisation » qui coûte le plus.

---

## 7. Deux parcours — choisis le tien

Tout ce qui précède est commun : la dérivation, le sel, le slot recover et sa
vérification ne dépendent pas de la machine. **Ce qui suit diverge.**

| | **Parcours SERVEUR** | **Parcours POSTE DE TRAVAIL** |
|---|---|---|
| Qui tape la passphrase | personne sur place → **SSH d'amorçage** | toi, au clavier |
| Volumes secondaires | fréquents → **cascade par fichier-clé** | souvent aucun |
| Paquet `dropbear-initramfs` | requis | **inutile** |
| Surface exposée au démarrage | un serveur SSH dans l'initramfs | aucune |
| Sections à suivre | **§8 en entier**, puis §9 | **§8a seulement**, puis saute §9 |

Le parcours poste est le plus court : le clavier étant devant la machine, tout
l'appareillage d'accès distant disparaît — et avec lui deux des trois pièges que ce
guide documente.

> **Ne monte pas dropbear « au cas où » sur un poste.** C'est un serveur SSH qui
> écoute avant que le disque soit déverrouillé, avec sa propre clé d'hôte et sa
> propre surface. Sur une machine dont tu tapes la passphrase au clavier, il
> n'apporte rien et ajoute tout.

---

## 8. Volume racine — le keyscript, et l'accès distant si tu en as besoin

### 8a. Référencer le keyscript dans `/etc/crypttab` — **les deux parcours**

Ajoute `keyscript=` et `keyfile-size=64` aux options de la ligne du volume racine
(garde `x-initrd.attach`) :

```
# /etc/crypttab  (exemple — adapte le nom et l'UUID)
<root_name> UUID=<UUID-ROOT> none luks,discard,x-initrd.attach,keyscript=/etc/selfkeyguard/selfrecover-keyscript.sh,keyfile-size=64
```

`keyfile-size=64` borne la lecture à la longueur exacte de la clé hex. C'est une
ceinture : si un jour un `echo` remplaçait un `printf '%s'` dans le keyscript, le `\n`
final serait ignoré au lieu de rendre la machine non amorçable. L'option est honorée
pour un keyfile — `-` compris — et ignorée seulement pour du plain dm-crypt
([`crypttab(5)`](https://manpages.debian.org/crypttab.5), et la mesure dans
[`docs/cryptsetup-lecture-cle.md`](docs/cryptsetup-lecture-cle.md)).

⚠️ **cryptsetup lit exactement le nombre d'octets que fixe la borne.** Elle doit donc valoir
la longueur de la clé que présente le keyscript :

| clé du keyscript | `keyfile-size=64` | `keyfile-size=32` | sans borne |
|---|---|---|---|
| hex, 64 caractères | **OUVRE** | ÉCHOUE — clé tronquée | OUVRE |
| raw, 32 octets | ÉCHOUE — octets manquants | **OUVRE** | OUVRE |

Une borne posée pour un format ne survit donc pas à un changement de format (§15).
`format-slot.sh taille` rend la valeur qui va avec un keyscript, et `format-slot.sh borne`
la compare à la ligne de crypttab ou la corrige ; `install.sh` passe par lui.

```bash
bash format-slot.sh borne "$ROOT_NAME" "$SKG/selfrecover-keyscript.sh" /etc/crypttab          # compare
bash format-slot.sh borne "$ROOT_NAME" "$SKG/selfrecover-keyscript.sh" /etc/crypttab --ecrire # corrige
```

### 8b. Accès SSH au démarrage (dropbear) — **parcours SERVEUR uniquement**

```bash
# réseau dans l'initramfs. Une ligne IP= déjà là (IP fixe, interface nommée) se garde :
# la remplacer par dhcp rendrait la machine injoignable à l'adresse que tu connais.
# Si elle vaut none ou off, le réseau ne se lève pas : corrige-la toi-même.
grep -q '^IP=' /etc/initramfs-tools/initramfs.conf \
  || echo 'IP=dhcp' >> /etc/initramfs-tools/initramfs.conf

# module réseau (adapte NET_MODULE)
grep -qx "$NET_MODULE" /etc/initramfs-tools/modules || echo "$NET_MODULE" >> /etc/initramfs-tools/modules

# clé publique autorisée au boot (mets TA clé)
# ⚠️ Le `command=` n'est pas décoratif — voir juste en dessous pourquoi.
install -d -m 0755 /etc/dropbear/initramfs
O='command="/etc/selfkeyguard/selfrecover-secours.sh",no-port-forwarding,no-agent-forwarding,no-X11-forwarding'
AK=/etc/dropbear/initramfs/authorized_keys
if [ -s "$AK" ]; then
  # Un fichier déjà là : chaque ligne est gardée, la clé s'ajoute si elle manque, et
  # chaque clé sans command= reçoit celui du secours. Une copie d'abord.
  install -d -m 0700 /root/selfrecover-filets
  cp -p "$AK" "/root/selfrecover-filets/authorized_keys.avant.$(date +%s)"
  bash cle-amorcage.sh fusionner "$AK" ~/.ssh/id_ed25519.pub "$O" > /root/ak.nouveau \
    && install -m 0600 /root/ak.nouveau "$AK" && rm -f /root/ak.nouveau
else
  # Une ESPACE entre les options et la clé : une virgule ferait lire le type de clé
  # comme une option, et la machine serait injoignable au démarrage.
  printf '%s %s\n' "$O" "$(cat ~/.ssh/id_ed25519.pub)" > "$AK"   # adapte
fi
chmod 0600 /etc/dropbear/initramfs/authorized_keys
# relis la ligne comme le serveur SSH la lira, avant de régénérer l'initramfs
bash cle-amorcage.sh verifier /etc/dropbear/initramfs/authorized_keys

# dropbear sur un port dédié : seule la ligne DROPBEAR_OPTIONS est la nôtre, le reste du
# fichier se garde. Le port que la machine emploie déjà se garde aussi — `-p 4748`,
# `-p4748`, `-p 0.0.0.0:4748`, `-p ${PORT}`, `-p ssh`, au bout d'un groupe d'options sans
# valeur (`-jksp 4748`), entre guillemets doubles ou simples, derrière `export` : relancé,
# ce bloc ne la remet pas sur 2222. Ne sont pas un port : un « -p » au milieu d'un mot
# (`-b /etc/dropbear/banner-prod`), dans un commentaire en fin de ligne, dans la commande
# forcée (`-c 'mkdir -p /run/x'`), ni après une option qui prend une valeur (`-Ip 300`).
DB=/etc/dropbear/initramfs/dropbear.conf
PORT="$(sed -n -e "s/[[:space:]]#.*$//" -e "s/-c[[:space:]]*'[^']*'//g" -e "s/-c[[:space:]]*\"[^\"]*\"//g" -e "s/^[[:space:]]*\(export[[:space:]]\{1,\}\)\{0,1\}DROPBEAR_OPTIONS=\(.*[[:space:]\"']\)\{0,1\}-[aEFgijkmRsw]*p[[:space:]]*\([^-[:space:]\"'][^[:space:]\"']*\).*/\3/p" "$DB" 2>/dev/null | tail -1)"
PORT="${PORT:-2222}"
if grep -Eq '^[[:space:]]*(export[[:space:]]+)?DROPBEAR_OPTIONS=' "$DB" 2>/dev/null; then
  sed -Ei "s/^[[:space:]]*(export[[:space:]]+)?DROPBEAR_OPTIONS=.*/DROPBEAR_OPTIONS=\"-p $PORT -s -j -k -I 300\"/" "$DB"
else
  echo "DROPBEAR_OPTIONS=\"-p $PORT -s -j -k -I 300\"" >> "$DB"
fi
```

#### 🔴 Le shell d'amorçage — la question que l'installateur te pose

Une clé posée **sans `command=`** te donne un **shell root** quand tu te connectes au
démarrage. Ça paraît pratique. C'est un **contournement complet du chiffrement du disque** :

1. `/boot` et la partition EFI ne sont pas chiffrés — ils ne peuvent pas l'être, le firmware
   doit les lire avant qu'aucune clé n'existe ;
2. le sel SelfRecover y voyage, dans l'initramfs ;
3. qui obtient ce shell monte `/boot` en écriture, y dépose un initrd modifié, et **capture ta
   passphrase à la saisie suivante**. Rien ne le détecterait.

> **Ce n'est pas théorique.** Le 21/09/2026, les **quatre** machines chiffrées d'un même parc
> portaient la clé nue — et c'est la ligne d'installation ci-dessus, dans sa forme d'avant, qui
> les produisait. La même clé ouvrant le pré-boot des quatre, un seul vol donnait le
> contournement sur tout le parc.

**Le remède évident coûterait ton filet.** Poser `command="cryptroot-unlock"` ferme bien le
shell — mais `cryptroot-unlock` passe par le keyscript, donc la **passphrase LUKS native
deviendrait inatteignable à distance**, et une machine dont le module Recover est cassé n'aurait
plus que sa console physique.

`selfrecover-secours.sh` tient les deux : à la connexion, il propose

```
    1) Passphrase RECOVER      — la voie normale
    2) Passphrase LUKS NATIVE  — si le module Recover est cassé
```

et **rien d'autre** — pas de shell, aucun argument accepté du client. Le filet reste, la porte
ferme, et il n'y a **aucune clé de secours** à générer, sortir de la machine et ranger : une clé
de secours partagée par le parc recréerait exactement le défaut qu'on vient de fermer.

`install.sh` **pose la question** avant son premier geste, et recommande de fermer. Il ne
l'impose pas : un défaut appliqué dans le dos de l'opérateur le priverait d'un choix qui lui
appartient. Pour répondre d'avance, sans interaction : `SHELL_AMORCAGE=ferme` ou `=ouvert`.
Le choix est inscrit dans `/etc/selfkeyguard/renoncements.log` — tracé, pas invisible — et
la relance le lit au lieu de reposer la question. Shell fermé, une clé déjà bornée sur une
autre commande (`cryptroot-unlock`, un shell) n'est pas réécrite : elle est signalée, et
l'installation reste INCOMPLÈTE tant qu'elle n'est pas bornée sur le secours ou gardée par
un choix inscrit.

> ⚠️ **Ça ne ferme pas la classe, seulement ce chemin.** `/boot` reste modifiable par un accès
> physique et par root sur la machine en marche. Ce que ça ne ferme pas, `verifie-initramfs.sh`
> le rend **visible** : le hook post-update consigne l'empreinte de chaque image dans
> `/etc/selfkeyguard/initramfs.sha256`, **sur le volume chiffré**, et qui modifie `/boot` sans
> ouvrir le volume ne peut pas la mettre d'accord.
>
> ```bash
> ./verifie-initramfs.sh    # 0 concorde · 1 écart · 2 rien à comparer
> ```
>
> Ce n'est pas un scellement TPM : le contrôle tourne à chaud, donc il ne protège pas la saisie
> qui suit immédiatement une altération, et il ne dit rien contre quelqu'un qui a déjà root sur
> la machine ouverte. Son modèle de menace est étroit et assumé : **quelqu'un qui atteint
> `/boot` sans ouvrir le volume.**

> **Piège n°2 — « gave up waiting for root file system device ».** Sans marge de temps, le
> démarrage abandonne avant que tu aies pu te connecter et saisir la passphrase. Ajoute un
> **délai d'attente** :
>
> **Le fichier qui porte ce délai dépend de ton amorceur.** `install.sh` détecte lequel ;
> à la main, choisis la bonne colonne.
>
> ```bash
> # ── amorceur GRUB (x86, la plupart des serveurs) ──
> grep -q '^GRUB_CMDLINE_LINUX_DEFAULT=.*rootdelay=' /etc/default/grub \
>   || sed -i 's/^GRUB_CMDLINE_LINUX_DEFAULT="\(.*\)"$/GRUB_CMDLINE_LINUX_DEFAULT="\1 rootdelay=60"/' /etc/default/grub
> update-grub
> ```
>
> ```bash
> # ── Raspberry Pi ──
> # ⚠️ N'écris PAS dans /boot/firmware/cmdline.txt : raspi-firmware le RÉGÉNÈRE à
> # chaque mise à jour de noyau et à chaque update-initramfs. Ta ligne tiendrait
> # jusqu'au prochain noyau, puis disparaîtrait sans un mot — sur la seule voie
> # d'entrée d'une machine sans écran.
> # La source durable, documentée par /etc/default/raspi-firmware lui-même. Elle tient sur
> # UNE ligne, sans commentaire : rootdelay=60 s'ajoute au bout de cette ligne, une fois.
> F=/etc/default/raspi-extra-cmdline
> if ! grep -qw 'rootdelay=[0-9]*' "$F" 2>/dev/null; then
>   printf '%s rootdelay=60\n' "$(tr '\n' ' ' 2>/dev/null < "$F")" | tr -s ' ' | sed 's/^ //' > "$F.nouveau" \
>     && mv "$F.nouveau" "$F"
> fi
> update-initramfs -u
> grep rootdelay /boot/firmware/cmdline.txt                 # MESURE À L'ARRIVÉE : il doit y être
> ```
>
> La dernière ligne n'est pas décorative : c'est `cmdline.txt` que l'amorceur lit, pas le
> fichier que tu viens d'écrire.

### 8c. Dire QUELLE passphrase l'invite attend — **parcours SERVEUR**

Ce n'est pas cosmétique. Deux invites coexistent, et aucune ne nomme la phrase attendue :
le keyscript écrit `Passphrase Recover-LUKS (nom) :` sur `/dev/console` — que **personne ne
voit sur une machine sans écran** — tandis que dropbear te présente le générique
`Please unlock disk …` de `cryptroot-unlock`. L'opérateur doit deviner laquelle des deux
phrases taper, et **un essai raté ressemble à une panne du module**.

`install.sh` pose ce message quand `DROPBEAR=oui`, après une copie datée de celui qui était
en place. À la main :

```bash
install -d -m 0755 /etc/initramfs-tools/etc
M=/etc/initramfs-tools/etc/motd
[ ! -e "$M" ] || cp -p "$M" "$M.avant.$(date +%s)"   # un message déjà là se garde en copie
cat > /etc/initramfs-tools/etc/motd <<'EOF'

  SelfRecover-LUKS — ce disque attend la passphrase RECOVER.

  Pour ouvrir la racine (et les autres volumes) :  cryptroot-unlock
  À l'invite, saisis la passphrase RECOVER, pas la passphrase native du disque.

EOF
update-initramfs -u
```

> ⚠️ **Ce fichier REMPLACE le message par défaut, il ne s'y ajoute pas.** Le hook
> `/usr/share/initramfs-tools/hooks/cryptroot-unlock` teste son existence en `if/else` :
> s'il est là, la phrase « run `cryptroot-unlock` » n'est plus affichée. Ton message doit
> donc **redire la commande**, sinon tu gagnes une précision en perdant l'instruction.
>
> Cette voie remplace l'ancienne consigne, qui patchait `cryptroot-unlock` par `sed` : le
> binaire est réécrit à chaque mise à jour du paquet `cryptsetup`, le fichier de
> configuration non.

## 9. Volumes secondaires — cascade par fichier-clé — **parcours SERVEUR**

> **Piège n°3 — systemd-cryptsetup ignore `keyscript`.** Les volumes **non-racine** sont gérés
> par `systemd-cryptsetup`, qui **ne supporte pas** le champ `keyscript` (seul le volume racine,
> via initramfs-tools, le respecte). Et un volume en `x-initrd.attach` qui échoue **bloque** le
> démarrage (`nofail` ne couvre que le *montage*, pas le *déverrouillage*).
>
> **Solution standard : un fichier-clé stocké sur la racine chiffrée.** Une fois la racine
> ouverte par la recover, le volume secondaire s'ouvre **tout seul** après le pivot.

```bash
# fichier-clé aléatoire, DANS le coffre racine (chiffré). Un fichier-clé déjà là ne se
# régénère JAMAIS : le volume ne s'ouvrirait plus tout seul au démarrage suivant.
install -d -m 0700 /etc/keys
[ -e /etc/keys/<data>.key ] \
  || { dd if=/dev/urandom of=/etc/keys/<data>.key bs=4096 count=1 && chmod 0400 /etc/keys/<data>.key; }

# l'ajouter comme slot du volume secondaire (autorisé par une passphrase existante),
# seulement s'il ne l'ouvre pas encore : chaque luksAddKey consomme un slot de plus.
# Le code 2 de cryptsetup dit « cette clé n'ouvre pas » ; tout autre refus (mémoire,
# outil en panne) n'est pas une réponse, et ne doit pas ajouter de slot.
r=0; cryptsetup open --test-passphrase --key-file /etc/keys/<data>.key "$DATA_DEV" || r=$?
case $r in
  0) echo "le fichier-clé ouvre déjà $DATA_DEV : aucun slot ajouté" ;;
  2) cryptsetup luksAddKey "$DATA_DEV" /etc/keys/<data>.key ;;
  *) echo "épreuve impossible (code $r) : rien n'est ajouté" ;;
esac
```

`/etc/crypttab` — le volume secondaire pointe vers le fichier-clé, **sans** `x-initrd.attach`
(ouvert **après** le pivot, donc non bloquant), avec `nofail` pour le montage :

```
<data_name> UUID=<UUID-DATA> /etc/keys/<data>.key luks,nofail
```

`/etc/fstab` — montage avec `nofail` (le boot continue même si le volume échoue) :

```
/dev/mapper/<data_name> /data ext4 defaults,nofail 0 2
```

`ext4` est un exemple : mets le type du volume. Une ligne qui existe déjà pour ce volume,
dans l'un ou l'autre fichier, se relit et se garde ; une seconde ligne pour le même nom
ferait agir le démarrage sur la première. `install.sh` ajoute ses lignes seulement quand
elles manquent, et signale une ligne existante qui diffère sans la réécrire.

**Sécurité** : le fichier-clé est dans le coffre racine chiffré → disque volé = racine chiffrée
= fichier-clé inaccessible. Il n'affaiblit pas la protection.

## 10. Régénérer l'image d'amorçage (avec filet)

> ⚠️ **Le filet ne reste pas dans `/boot/`.** Sur un Raspberry Pi, `raspi-firmware` balaie
> `/boot` et copie les images vers la partition d'amorçage : le 13/09/2026 il a promu une de
> ces sauvegardes `.bak.*` en **image d'amorçage**, et la machine a démarré sur un initrd sans
> une seule pièce SelfRecover. La passphrase Recover n'ouvrait rien, la native oui — et le
> contrôle d'`install.sh` affichait « complet », parce qu'il regardait l'image *générée*.
> Le filet devenu la cible. Range-le hors du chemin de l'amorceur.

```bash
# FILET daté, hors du chemin de l'amorceur : un second passage ne l'écrase pas
F="/root/selfrecover-filets/avant.$(date +%s)"
install -d -m 0700 "$F" && cp -a /boot/initrd.img-* "$F"/
update-initramfs -u -k all

# vérifie que tout est embarqué, image par image. La liste se lit d'abord : un
# lsinitramfs en échec rendrait une liste vide, et un « | grep » ne le dirait pas.
# Parcours serveur : ajoute sbin/dropbear et selfkeyguard/selfrecover-secours à M.
M="selfrecover-keyscript selfrecover_derive_c selfrecover_salt libargon2 libgcc usr/sbin/cryptsetup"
for img in /boot/initrd.img-*; do
  case "$img" in *.bak*|*.dpkg-*|*.old-dkms) continue ;; esac
  echo "== $img"
  liste="$(lsinitramfs "$img")" || { echo "   ✗ lsinitramfs ne la lit pas"; continue; }
  for m in $M; do grep -q -- "$m" <<<"$liste" || echo "   ✗ absente : $m"; done
done
```

**Tous les noyaux, et chacun vérifié.** `update-initramfs -u` sans `-k` ne régénère que
l'image du noyau le plus récent, et l'amorceur peut démarrer sur chacun : une image restée
sans le hook n'aurait aucune pièce. Après une mise à jour de noyau pas encore redémarrée, le
noyau le plus récent n'est pas celui qui tourne, et un contrôle par `$(uname -r)` jugeait
alors une autre image que celle qui venait d'être produite. `install.sh` régénère et juge
chaque image à part (`-k <version>`).

### Valider un hook modifié sans toucher à l'image de production

Si tu as changé le hook, ne régénère pas l'initramfs pour voir : construis une image
de test à part. `mkinitramfs -d` lit une configuration alternative, l'image de
production n'est jamais remplacée, et le risque de rendre la machine non amorçable
est nul.

```bash
T=$(mktemp -d); cp -a /etc/initramfs-tools "$T/itconf"
install -m 0755 mon-hook "$T/itconf/hooks/mon-hook"
mkinitramfs -d "$T/itconf" -o "$T/test-initrd.img" "$(uname -r)"
lsinitramfs "$T/test-initrd.img" | grep -E "ce-que-tu-attends"
```

### ⚠️ Une bibliothèque chargée dynamiquement ne se révèle jamais toute seule

`copy_exec` suit les dépendances qu'`ldd` déclare. Une bibliothèque ouverte à
l'exécution par `dlopen` n'y figure pas : l'initramfs se construit **sans erreur**,
et l'échec n'apparaît qu'au démarrage, sans message exploitable.

Le module a rencontré ce motif deux fois — `libgcc_s.so.1`, tirée par la
bibliothèque Argon2, et `libfido2.so.1`, que `libsystemd-shared` charge par `dlopen`
précisément pour éviter une dépendance dure. Dans les deux cas, `ldd` ne montre rien.

### Le symétrique : vérifier qu'un outil dont on dépend est bien là

La règle ci-dessus dit de copier ce qu'`ldd` ne révèle pas. Son symétrique vaut
autant : **avant de faire dépendre un script d'une commande, vérifier qu'elle existe
là où le script tourne.**

Le repli du keyscript coupe l'écho par `stty -echo 2>/dev/null`. Ce `2>/dev/null` est
commode — et c'est exactement ce qui masquerait l'absence de `stty` : l'écho
resterait actif et la passphrase s'afficherait, sans le moindre message. Vérifié :

```bash
lsinitramfs /boot/initrd.img-$(uname -r) | grep -E "bin/stty|bin/busybox"
```

`stty` est présent sous forme d'applet busybox dans un initramfs Debian standard. Le
comportement est en outre dégradé proprement : hors terminal, `stty` échoue mais
`read` aboutit quand même — on perd la coupure d'écho, pas la saisie.

**Éprouve les chemins de repli en les EXÉCUTANT.** Un repli n'est emprunté que
lorsque le chemin nominal a échoué, c'est-à-dire jamais pendant les essais. Ni
`dash -n` ni `checkbashisms` ne voient une commande valide qui échoue à
l'exécution — c'est ainsi qu'un `read -rs`, syntaxiquement irréprochable, a
neutralisé ce repli sans qu'aucun contrôle ne bronche.

**Règle : toute bibliothèque chargée dynamiquement se copie à la main dans le hook.**
L'analyse des dépendances ne la révélera pas, et aucun test de construction ne la
signalera. Le seul contrôle qui vaut est `lsinitramfs | grep`, sur l'image produite.

---

## 11. Garde-fou — vérifier l'initramfs après chaque régénération

Le coût réel de ce module n'est pas cryptographique : c'est le **nombre de pièces
dans le chemin d'amorçage**. Chaque pièce ajoutée est une pièce qui peut manquer
après une régénération d'initramfs — et le manque ne se voit qu'au redémarrage, sur
une machine devenue non amorçable.

```bash
install -d -m 0755 /etc/initramfs/post-update.d          # absent de certaines Debian
install -m 0755 initramfs-post-update-verifie-selfrecover \
        /etc/initramfs/post-update.d/zz-verifie-selfrecover
install -m 0755 format-slot.sh "$SKG/format-slot.sh"     # il juge la borne avec lui
install -m 0755 cle-amorcage.sh "$SKG/cle-amorcage.sh"   # il relit la clé embarquée avec lui
```

**`/etc/initramfs/post-update.d/` et non `/etc/kernel/postinst.d/`** : `update-initramfs`
est déclenché par une mise à jour de noyau, mais aussi par `cryptsetup-initramfs`,
`busybox`, `initramfs-tools`, ou à la main. Seul `post-update.d` couvre tous ces
chemins — et c'est justement une mise à jour de `cryptsetup-initramfs` qui casserait
ce module sans qu'aucun noyau ne change.

Il vérifie les pièces (binaire, sel, keyscript, `libargon2`, `libgcc_s`, `cryptsetup`,
et le script de secours quand l'image embarque dropbear) **et compare le sel embarqué à celui du disque** : un sel
présent mais périmé dérive une autre clé, et un contrôle de simple présence afficherait
« complet » sur une machine qui ne redémarrera pas. Il **échoue bruyamment avec la
marche à suivre**, et reste inerte tant que `keyscript=` n'est pas dans
`/etc/crypttab` : tu peux l'installer avant même d'avoir branché le module.

Quand l'image s'extrait, il compare aussi le **contenu** de chaque pièce embarquée —
dérivateur, keyscript, script de secours, `authorized_keys` d'amorçage — à celle du
disque : une pièce présente mais d'une autre version dit une image à régénérer. Il relit
l'`authorized_keys` embarqué comme le serveur SSH le lira (`cle-amorcage.sh verifier`) :
illisible, la machine serait injoignable au démarrage. La clé du disque est celle que le
crochet de `dropbear-initramfs` compose : `authorized_keys` s'il existe, sinon les `id_*.pub`
de son dossier. Un `authorized_keys` présent sans aucune clé — vidé ou tout en
commentaires — est refusé, et le message nomme les deux sorties : sur un serveur, y remettre
la clé ; sur un poste qui s'ouvre au clavier, supprimer ce fichier. Seul un poste, sans l'un
ni l'autre, embarque un fichier vide qu'il n'y a pas à relire. Une image qui embarque dropbear
sans la clé que le disque porte est refusée. Sans `cle-amorcage.sh` dans `$SKG`, il dit
« CLE D AMORCAGE NON VERIFIEE ». Il compare aussi, par leur contenu, `dropbear.conf` (le
port) et `initramfs.conf` avec `conf.d/` (la ligne `IP=`), que l'image copie tels quels :
un fichier du disque que l'image ne porte pas la périme aussi, sauf `conf.d/root`, que
`mkinitramfs` réécrit ; les noms retenus sont ceux du filtre de `mkinitramfs`, qui suit la
locale (`réseau` en est un sous UTF-8). Quand ce fichier, ou un dossier au-dessus de lui, est un
lien, l'image porte un lien vers sa copie, et c'est elle qui se compare ; un lien de l'image qui
mène hors d'elle la périme. Un fichier présent dans l'image seule
n'est pas jugé un à un — des crochets en écrivent —, mais la ligne `IP=` que le démarrage lirait
l'est : la dernière de `initramfs.conf` puis de `conf.d/`, dans l'image et sur le disque, doit
être la même. Chaque module du fichier `modules`, avec ses arguments, doit être nommé dans le
`conf/modules` de l'image ; une ligne dont les arguments portent une barre oblique inverse, que
l'`echo` de `mkinitramfs` réécrit, se juge à son seul nom. Il refuse un keyscript embarqué qui
porte deux `--format` hors commentaires, car la clé qu'il présenterait est alors
indéterminée — un commentaire en fin de ligne qui cite l'autre format compte : une retouche
locale de cette forme est refusée. Et il signale, sans échouer, un autre crochet de déverrouillage présent dans
l'image (`clevis`, `ykluks`, `mandos`, `tpm2-initramfs`) : il répond à la même invite, et
chaque essai qu'il consomme passe avant la phrase Recover.

🔑 **Il juge aussi la borne `keyfile-size` — dans l'image produite, pas dans
`/etc/crypttab`.** L'image
embarque sa propre copie de la crypttab (`cryptroot/crypttab`) ; c'est elle que
l'amorçage lit, et `/etc/crypttab` n'y entre qu'à la régénération. Le garde-fou y prend
chaque ligne à keyscript SelfRecover, retrouve dans l'image le keyscript qu'elle
désigne, et demande à `$SKG/format-slot.sh` si la borne est la longueur de sa clé
(§8a). Une borne raw sous un keyscript hex le fait échouer, avec la commande de
correction ; une image qui n'a plus aucune de ces lignes aussi — `cryptsetup-initramfs`
écarte une entrée dont une option est invalide. Sans `format-slot.sh` dans `$SKG`, il
dit « BORNE NON VERIFIEE » au lieu d'annoncer « complet ».

🔑 **Et il vérifie l'image que l'amorceur CHARGE, pas seulement celle qu'il vient de
produire.** Sur x86+GRUB les deux coïncident, et le contrôle n'a jamais pu se tromper.
Sur un Raspberry Pi, l'amorceur lit `initramfs …` dans `/boot/firmware/config.txt` et
charge une **autre copie** : le 13/09/2026 la machine a démarré sur une image sans une
seule pièce SelfRecover pendant que le contrôle affichait « complet ». Il refuse donc
maintenant trois situations de plus — l'image chargée est une **sauvegarde `.bak.*` du
module** promue en cible, elle est **plus ancienne** que celle qui vient d'être générée,
ou il lui **manque des pièces** que la générée possède. Quand la cible d'amorçage n'est
pas résolvable, il le dit au lieu de laisser croire qu'il l'a vérifiée.

*Un contrôle qui ne vise pas la bonne cible est pire qu'une absence de contrôle : il
rassure.*

Éprouve-le dans les deux sens — un garde-fou qu'on n'a jamais vu refuser ne prouve
rien :

```bash
SELFRECOVER_GARDE_JUGE=oui \
  /etc/initramfs/post-update.d/zz-verifie-selfrecover "$(uname -r)" "/boot/initrd.img-$(uname -r)"   # 0 et une ligne verte
```

`SELFRECOVER_GARDE_JUGE=oui` le fait juger sans rien écrire, et un contrôle qu'il n'a pas
pu faire (l'image ne s'extrait pas, un outil manque) le fait sortir en 3 : un juge qui n'a
pas pu juger n'est pas d'accord. Lancé sans elle, il consigne l'empreinte de l'image dans
`$SKG/initramfs.sha256`, comme après une régénération : une image modifiée dans `/boot`
d'une façon que ses contrôles ne voient pas serait dès lors acceptée par
`verifie-initramfs.sh`. `install.sh` le consulte de la même façon, avec le garde-fou et les
outils du dépôt : celui qu'une version antérieure a posé ignore cette variable.

Puis recommence sur un initrd volontairement incomplet : il doit rendre 1 et lister
ce qui manque.

---

## 12. Test au redémarrage

### Parcours POSTE DE TRAVAIL

```bash
reboot
```

À l'écran : `Passphrase Recover-LUKS (<root_name>) :`. Saisis la passphrase recover —
**dans la forme exacte que tu as enrôlée** (§5). La racine s'ouvre, le démarrage
continue.

Après un essai refusé, l'invite le dit, car `cryptsetup` n'écrit que « bad password or
options? » : `Passphrase Recover-LUKS (<root_name>) - essai 2 : la precedente n'a pas
ouvert, c'est la phrase Recover qui est demandee :`. Le keyscript lit le compte des essais
dans `CRYPTTAB_TRIED`, que `cryptroot` lui transmet ; trois essais par défaut, puis le
filet (plus bas).

Rien d'autre à faire : pas de fenêtre réseau à attendre, pas de volume secondaire à
surveiller.

### Parcours SERVEUR

```bash
reboot
# Depuis un autre poste, dès que le port 2222 répond :
ssh -p 2222 root@<IP-DU-SERVEUR>
# selfrecover-secours.sh répond (§8b) : choix 1, puis saisis la PASSPHRASE RECOVER.
# Aucun shell n'est rendu. La racine s'ouvre, la connexion se ferme, le boot continue.
# Le(s) volume(s) secondaire(s) s'ouvre(nt) automatiquement via le fichier-clé.
```

### Un seul inconnu à la fois — **parcours SERVEUR**, si le noyau a changé

Un premier redémarrage après installation mélange souvent **deux inconnues** : le
déverrouillage fonctionne-t-il, et ce noyau-là démarre-t-il ? Sur une machine sans écran,
un échec ne dit pas laquelle des deux a cédé — et `GRUB_TIMEOUT` ne sert qu'à qui peut
voir le menu.

`grub-reboot` les sépare : il pose un `next_entry` dans `grubenv` que GRUB honore **une
seule fois**, puis efface. Tu éprouves le déverrouillage sur le noyau que la machine sait
déjà démarrer ; si ça passe, le redémarrage suivant reprend le noyau par défaut, et tu
n'as plus qu'une inconnue.

```bash
# 1. les identifiants d'entrée (PAS les index : ils glissent à chaque noyau installé)
grep -oE "menuentry_id_option 'gnulinux-[^']*'" /boot/grub/grub.cfg | sort -u

# 2. viser une entrée du sous-menu : <id du sous-menu>>ent<id de l'entrée>
sudo /usr/sbin/grub-reboot "gnulinux-advanced-<UUID>>gnulinux-<ANCIEN-NOYAU>-advanced-<UUID>"

# 3. vérifier que la consigne est bien écrite AVANT de redémarrer
sudo grub-editenv /boot/grub/grubenv list      # -> next_entry=...
reboot
```

> **Trois pièges, mesurés :**
> - **`grub-reboot` n'est pas dans le `PATH` d'un `ssh` non interactif** — il vit dans
>   `/usr/sbin`, que ce `PATH` n'inclut pas. Un `command -v grub-reboot` rend vide sur une
>   machine où le binaire existe. Chemin absolu, ou `sudo -i`.
> - **Vise par identifiant, jamais par index.** Un `grub-reboot 1>2` désigne une autre
>   entrée dès qu'un noyau est installé ou purgé — et sur une machine sans écran, personne
>   ne voit qu'on a démarré ailleurs que prévu.
> - **`save_env` peut échouer en silence** selon le système de fichiers qui porte
>   `/boot/grub`. GRUB sait y écrire sur ext ; sur btrfs ou un LVM, la consigne peut ne
>   jamais être posée. D'où l'étape 3 : `grub-editenv … list` doit montrer `next_entry`
>   avant que tu redémarres. Sans cette vérification, tu crois avoir séparé les deux
>   inconnues alors que tu démarres sur le noyau par défaut.

⚠️ **Ce qui est mesuré ici, et ce qui ne l'est pas.** Le mécanisme et ses prérequis ont été
relevés sur une machine réelle — binaire présent, `next_entry` bien câblé dans `grub.cfg`,
`grubenv` inscriptible sur ext4. **Le cycle complet — poser, redémarrer, constater que GRUB
a bien honoré puis effacé la consigne — ne l'a pas été.** Éprouve-le une fois sur une
machine dont tu peux voir l'écran avant de t'y fier sur un serveur.

### Filet anti-verrouillage — les deux parcours

Si le keyscript échoue, ouvre la racine au slot **natif** sans passer par lui : au
clavier sur un poste, par le choix « passphrase native » de `selfrecover-secours.sh` sur
un serveur (§8b). C'est le seul repli **avant** déverrouillage : la passphrase Recover ne
passe que par le keyscript.

```bash
cryptsetup open /dev/<volume-racine> <root_name>   # shell de l'initramfs -> passphrase native -> exit
```

Les filets de `/root/selfrecover-filets/` vivent sur le volume chiffré : ils réparent une
fois la racine ouverte, ou depuis un live. Ils ne font pas démarrer.

> **Prépare ce repli avant d'en avoir besoin.** Une entrée de secours dans le chargeur
> d'amorçage doit désigner une image lisible avant le déverrouillage, donc posée dans
> `/boot` — sur x86, pas sur un Raspberry Pi, où `raspi-firmware` la promouvrait en image
> d'amorçage (§10). Elle fige une version de noyau : à retirer après la première mise à
> jour, sinon elle devient trompeuse plutôt qu'utile.

## 13. Récupération après catastrophe — secrets HORS-SITE

Pour tout reconstruire après destruction du matériel, conserve dans un **gestionnaire de mots
de passe** (pas sur la machine) :

| Secret | Sans lui… |
|--------|-----------|
| **Passphrase de récupération** | rien ne s'ouvre |
| **`selfrecover_salt`** | la dérivation est impossible sur matériel neuf |
| **Secrets de sauvegarde** (accès au dépôt + passphrase du dépôt) | les backups sont illisibles |

> Le `selfrecover_salt` est le point le plus oublié : **sans lui hors-site, la passphrase seule
> ne suffit pas** à régénérer les clés.

## 14. Dépannage

| Symptôme | Cause | Remède |
|----------|-------|--------|
| `install.sh` dit INCOMPLET juste après la pose, sur la sauvegarde d'en-tête | l'ajout du slot a périmé la copie que le contrôle venait d'accepter | refais la copie (§4), puis relance : il le constate |
| `install.sh` dit INCOMPLET et nomme une pièce « RETOUCHÉE à la main » | la pièce posée diffère de celle du dépôt et de celle que la pose a relevée | `diff <pièce> <celle du dépôt>` ; garde-la, ou `PIECES_RETOUCHEES=remplacer` (le chemin court) |
| `bad password` alors que la passphrase est juste | binaire/sel/lib manquant dans l'initramfs | vérifie `lsinitramfs` (§10), et `bash verifie-slots.sh --eprouve` (§6) |
| `libgcc_s.so.1 must be installed for pthread_exit` → `Aborted` | libgcc absente de l'initramfs | le hook doit la copier (§3) ; régénère l'initramfs |
| `gave up waiting for root file system device` | délai trop court | `rootdelay=60` (§8b) |
| Prompt natif « Please unlock disk » sur un volume **secondaire** | systemd-cryptsetup ignore le keyscript | passe ce volume en **fichier-clé** (§9) |
| Le boot bloque sur un volume secondaire | `x-initrd.attach` + échec | retire `x-initrd.attach` ; fichier-clé post-pivot (§9) |
| `bad password`, alors que le §6 répondait ✅ | le slot enrôlé et le keyscript livré n'ont pas le même format | compare : `luksDump` pour le slot, `--format` dans le keyscript ; migre (§15) |
| `bad password` juste après avoir touché au keyscript | un `echo` a glissé à la place d'un `printf '%s'` : un `\n` final change la clé | `bash tests/test_lecture_keyfile.sh` le montre en dix secondes |
| `unknown /etc/crypttab option 'keyscript='` au démarrage | **rien à corriger** — `keyscript` appartient à `cryptsetup-initramfs`, pas à systemd, et le volume est déjà ouvert quand systemd lit la ligne | ignorer ; c'est le §9 piège n°3 vu depuis l'autre bout |
| `systemd-cryptsetup : Volume <nom> already active` | **rien à corriger, c'est la bonne nouvelle** : le keyscript a dérivé et ouvert la racine **dans l'initramfs**, systemd n'a plus qu'à le constater | c'est la signature d'un déverrouillage réussi, pas d'un doublon |
| La phase noyau dure 1 à 2 minutes avant la main | c'est l'attente de la passphrase, pas un blocage | mesuré 1 min 42 à 2 min 10 sur deux machines ; `systemd-analyze` l'impute au noyau |

---

## 15. Migrer un déploiement antérieur — passage de la clé brute à l'hexadécimal

**Concerne les installations faites avant ce changement**, où le keyscript produisait
`--format raw`.

### Faut-il migrer ?

**Pour démarrer, rien ne presse : une machine en `raw` qui démarre aujourd'hui continuera
de démarrer.** Pour la mettre à jour, si : `install.sh` refuse une racine équipée en `raw`
sans marqueur, et aucune de ses pièces (garde-fou, script de secours) ne se met à jour
avant la migration. L'hexadécimal a été retenu pour la portabilité — une clé hex survit aussi
à une lecture *en tant que passphrase*, ce que ne fait pas une clé brute contenant un
`0x0A` (§6 et [`docs/cryptsetup-lecture-cle.md`](docs/cryptsetup-lecture-cle.md)).
Cela couvre un secours tapé à la main, un `cryptsetup open` sans `--key-file=-`, un
amorceur qui ne serait pas celui de Debian.

Ce qui n'attend pas, en revanche : **le keyscript livré désormais produit de
l'hexadécimal**. Le déposer sur une machine dont le slot est en brut rendra ce slot
inouvrable, quel que soit le motif du changement de format.

> **⚠️ Ne remplace jamais le keyscript sans migrer le slot.** Le nouveau keyscript et
> l'ancien slot ne se parlent pas. C'est le seul geste de cette page qui peut rendre
> une machine en service non amorçable.

**Le format enrôlé est désormais écrit** dans `$SKG/format-slot`, une ligne par volume
(`<UUID LUKS> <hex|raw>`). `setup-add-selfrecover-slot.sh` l'inscrit une fois le slot
prouvé ouvrant, et `install.sh` le relit avant de poser le keyscript : sur une racine
inscrite en `raw`, il refuse le keyscript hex **avant tout geste**. Sur une racine sans
marqueur dont la clé hex ouvre déjà un slot, il inscrit le marqueur et n'ajoute rien.
`format-slot.sh verifier` refuse un keyscript **actif** dans `/etc/crypttab` sans marqueur
pour son volume ; un keyscript posé qu'aucune ligne ne nomme est orphelin, et se remplace.
`tests/test_format_slot.sh` et `tests/test_installe_idempotent.sh` l'éprouvent.

`install.sh` ne fait pas cette migration. Sur une racine sans marqueur dont le keyscript
**actif** est en `raw` — une machine équipée avant le marqueur —, il refuse lui aussi avant
tout geste, et renvoie ici. La migration se fait à la main, dans cet ordre.

### La migration, dans cet ordre

Le slot natif reste ouvrable pendant toute l'opération : c'est lui le filet.

```bash
# 0. Compter les slots AVANT, et sauvegarder l'en-tête (§4) — elle contient les slots.
#    Si un slot hex existe déjà, l'étape 1 en ajoute un troisième : le numéro que
#    l'étape 5 retirera n'est alors plus celui qu'on croit.
cryptsetup luksDump "$ROOT_DEV" | grep -E "^\s+[0-9]+: luks2"
cryptsetup luksHeaderBackup "$ROOT_DEV" --header-backup-file entete-avant-migration.img

# 0 bis. Machine équipée avant le marqueur — format-slot.sh dit alors que le format
#    enrôlé « n'est écrit nulle part ». Établis quels slots recover la racine porte,
#    par stdin comme le keyscript, sans borne. --test-passphrase n'écrit rien.
read -rs -p "Passphrase recover : " P; echo
for F in raw hex; do
  printf '%s' "$P" \
    | "$SKG/selfrecover_derive_c" --salt-file "$SKG/selfrecover_salt" --label disk --format "$F" \
    | cryptsetup open --test-passphrase --key-file=- "$ROOT_DEV" && echo "✅ $F OUVRE"
done
unset P
#    Ce qui a ouvert décide de la suite, et c'est lui que tu inscris :
#      raw seul      → inscris raw, puis étape 1 ;
#      hex seul      → la racine est déjà en hex : inscris hex, puis étape 3, qui pose
#                      le garde-fou et aligne la borne ;
#      les deux      → un slot hex existe déjà : inscris hex, puis étape 2 ;
#      aucun         → arrête-toi : ni la passphrase ni le sel ne dérivent le slot.
bash format-slot.sh inscrire "$ROOT_DEV" <raw|hex> "$SKG"

# 1. Ajouter un SECOND slot recover, en hexadécimal, sans toucher à l'ancien.
#    Une fois le slot prouvé, le script inscrit « <UUID> hex » dans $SKG/format-slot.
SELFRECOVER_SALT="$(cat $SKG/selfrecover_salt)" ./setup-add-selfrecover-slot.sh "$ROOT_DEV"

# 2. Le prouver PAR LE CHEMIN DU BOOT (§6) — c'est l'étape qui décide
read -rs -p "Passphrase recover : " P; echo
printf '%s' "$P" \
  | "$SKG/selfrecover_derive_c" --salt-file "$SKG/selfrecover_salt" --label disk --format hex \
  | cryptsetup open --test-passphrase --key-file=- "$ROOT_DEV" \
  && echo "✅ le slot hex ouvre le volume par stdin"

# 3. Seulement alors, d'une seule chaîne : le contrôle de format, la ligne $ROOT_NAME
#    jugée sans rien écrire (elle existe, sa borne se lit), un filet daté de CHAQUE
#    image de /boot (§10), puis les pièces du module dans leur version courante —
#    format-slot.sh, garde-fou du §11, script de secours, hook — : tout ce qui peut
#    échouer passe AVANT le keyscript. Viennent ensuite le keyscript, la borne alignée
#    sur sa clé, et la régénération de TOUS les noyaux. Le moindre refus arrête tout ce
#    qui suit. Sur une racine équipée en raw, le premier jugement de la borne affiche un
#    ❌ : c'est l'écart que la chaîne corrige plus bas.
bash format-slot.sh verifier "$ROOT_DEV" selfrecover-keyscript.sh "$SKG" \
  && { bash format-slot.sh borne "$ROOT_NAME" selfrecover-keyscript.sh /etc/crypttab
       case $? in 0|1|3) ;; *) false ;; esac; } \
  && FILETS="/root/selfrecover-filets/avant-migration.$(date +%s)" \
  && install -d -m 0700 "$FILETS" \
  && cp -a /boot/initrd.img-* "$FILETS"/ \
  && install -m 0755 format-slot.sh "$SKG/format-slot.sh" \
  && install -d -m 0755 /etc/initramfs/post-update.d \
  && install -m 0755 initramfs-post-update-verifie-selfrecover \
       /etc/initramfs/post-update.d/zz-verifie-selfrecover \
  && install -m 0755 selfrecover-secours.sh "$SKG/selfrecover-secours.sh" \
  && install -m 0755 initramfs-hook-selfrecover /etc/initramfs-tools/hooks/selfrecover \
  && install -m 0755 selfrecover-keyscript.sh "$SKG/selfrecover-keyscript.sh" \
  && bash format-slot.sh borne "$ROOT_NAME" "$SKG/selfrecover-keyscript.sh" /etc/crypttab --ecrire \
  && update-initramfs -u -k all \
  && { [ -z "$(find /boot -maxdepth 1 -name 'initrd.img-*' ! -name '*bak*' \
                 ! -name '*.old-dkms' ! -newer "$FILETS")" ] \
       || { echo "❌ des images n'ont pas été régénérées : /boot en lecture seule, ou update_initramfs=no ?"; false; }; }
#    update-initramfs sort en 0 sans rien produire quand /boot est en lecture seule ou
#    que update_initramfs=no : la dernière ligne vérifie que chaque image est plus
#    récente que les filets. Le garde-fou juge chaque image produite : un keyscript et une borne qui ne vont pas
#    ensemble, ou une pièce qui manque, le font échouer ICI, avant le redémarrage. Si la
#    chaîne casse après le keyscript, relance la borne puis `update-initramfs -u -k all` :
#    le garde-fou est déjà là. Tous les noyaux, parce qu'une entrée de démarrage d'un
#    noyau plus ancien garderait sinon le keyscript raw — un piège dès l'étape 5.

# 4. REDÉMARRER et vérifier que le déverrouillage fonctionne. Ne passe pas à
#    l'étape 5 avant d'avoir redémarré avec succès.
#    Note AVANT de redémarrer les valeurs de $ROOT_DEV et $ROOT_NAME : au prompt
#    (initramfs), ces variables n'existent pas. Si la passphrase Recover n'ouvre pas,
#    ouvre la racine par la passphrase NATIVE — `cryptsetup open /dev/<volume> <nom>`,
#    puis `exit` ; à distance, choix 2 du script de secours (§12). La passphrase
#    Recover ne passe que par le keyscript. Les filets de
#    /root/selfrecover-filets vivent sur le volume chiffré : ils ne servent qu'une fois
#    celui-ci ouvert, ou depuis un live.

# 5. Une fois le redémarrage réussi : retirer l'ancien slot brut
cryptsetup luksDump "$ROOT_DEV" | grep -E "^\s+[0-9]+: luks2"   # repère son numéro
cryptsetup luksKillSlot "$ROOT_DEV" <numéro-de-l-ancien-slot>
unset P
```

**L'étape 3 est une seule chaîne parce que la borne change de valeur.** Une borne raw
(32) sous le keyscript hex tronque la clé ; la borne hex (64) sous l'ancien keyscript
raw la laisse incomplète (§8a). L'image d'amorçage embarque sa propre copie de la
crypttab — écrite à la génération (`$DESTDIR/cryptroot/crypttab`, dans
`/usr/lib/cryptsetup/functions`), lue au démarrage (`/cryptroot/crypttab`) : modifier
`/etc/crypttab` ne touche pas l'image en service. Keyscript et borne doivent donc
changer dans la **même** image. Les filets pris en tête de l'étape 3 gardent l'ancienne
paire, cohérente ; ils vivent sur le volume chiffré, et se remettent depuis un live (§12).

**L'étape 4 n'est pas facultative.** Retirer l'ancien slot avant d'avoir redémarré,
c'est supprimer le filet avant de savoir si le nouveau tient.

Et refais la sauvegarde d'en-tête **après** la migration : celle de l'étape 0
ressusciterait l'ancien slot brut si on la restaurait (§4).

---

## Fichiers du module

| Fichier | Rôle |
|---------|------|
| `selfrecover_derive.c` | dérivation Argon2id (clone C, stdin → clé hex) |
| `selfrecover-keyscript.sh` | keyscript du volume racine (dérive la recover) |
| `initramfs-hook-selfrecover` | embarque binaire + libargon2 + **libgcc** + sel + keyscript + script de secours |
| `selfrecover-secours.sh` | `command=` de la clé dropbear : propose la passphrase recover **ou** la native, **jamais un shell** (§8b) |
| `setup-add-selfrecover-slot.sh` | ajoute un slot recover à un volume LUKS, et inscrit son format |
| `format-slot.sh` | inscrit le format enrôlé par volume, refuse de poser un keyscript d'un autre format, et donne la borne `keyfile-size` d'un keyscript, qu'il vérifie ou corrige dans crypttab ; posé dans `$SKG` pour le garde-fou |
| `cle-amorcage.sh` | fusionne la clé d'amorçage dans `authorized_keys` — chaque ligne gardée, le `command=` du secours devant chaque clé qui n'en a pas, une espace devant une clé nue — et relit chaque ligne comme le serveur SSH la lira ; appelé par `install.sh`, au §8b, et par le garde-fou pour la clé embarquée ; posé dans `$SKG` |
| `selfrecover_derive.py` | implémentation de référence (Python) pour usage userspace |
| `genere-passphrase.py` | tire une passphrase diceware et affiche les deux formes avec leur longueur (§5) |
| `initramfs-post-update-verifie-selfrecover` | garde-fou : vérifie les pièces, **le sel**, **la borne `keyfile-size`** et **l'image que l'amorceur charge** après chaque génération d'initramfs (§11) |
| `install.sh` | fait les §1 à §11 ; relancé, ne fait que ce qui reste ; `--verifier` le dit sans rien écrire (le chemin court) |
| `pieces-avant-manifeste.sha256` | les sommes de chaque version publiée des pièces avant le manifeste : `install.sh` y distingue, sur une machine posée avant la 0.7.0, une pièce d'origine d'une retouche |
| `verifie-slots.sh` | la phrase Recover ouvre-t-elle aujourd'hui chaque volume enrôlé de la crypttab (`--eprouve`), et quel secret ouvre quel slot (`--inventaire`) (§6) |
| `verifie-sauvegardes.sh` | la copie d'en-tête et celle du sel se lisent, appartiennent au volume, ne sont pas périmées, et leur support n'est ni volatil, ni la partition d'amorçage, ni le disque du volume, ni un volume chiffré de la machine (crypttab, `VOLUMES_LOCAUX`) ; une boucle se juge par le fichier qui la porte (§4) |
| `verifie-initramfs.sh` | compare les images de `/boot` à l'empreinte consignée sur le volume chiffré (§8b) |
| `selfrecover-unlock.sh` | déverrouillage de secours autonome, hors de l'amorçage |

*SelfRecover-LUKS — MySelf / Self-Security — AGPL-3.0-or-later.*
