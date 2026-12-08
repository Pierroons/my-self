# SelfRecover-LUKS

> 🇬🇧 **[Read in English →](./README.md)**

[![Licence : AGPL v3](https://img.shields.io/badge/Licence-AGPL_v3-blue.svg)](../../LICENSE)
[![Statut : v0.7.0](https://img.shields.io/badge/statut-v0.7.0-green.svg)](./INSTALL.md)
[![Fait partie de : Self-Security](https://img.shields.io/badge/fait%20partie%20de-Self--Security-blue.svg)](../README.fr.md)
[![Compagnon de : SelfRecover](https://img.shields.io/badge/compagnon-SelfRecover-green.svg)](../../bi-self/selfrecover/README.fr.md)
[![Read in English](https://img.shields.io/badge/lang-english-blue.svg)](./README.md)

> Déverrouillage de disques chiffrés **LUKS2** — volume racine **et** volumes de données —
> par une **unique passphrase de récupération**, à distance dès le démarrage, sans cloud ni
> tiers de confiance. Couche FDE auto-hébergée de l'écosystème **MySelf** (pilier Self-Security).

**Statut : validé sur serveur LNMP Debian 13 Trixie (07/06/2026), sur poste portable
chiffré (22/08/2026), sur une racine en LVM chiffré — le schéma que propose
l'installateur Debian en mode assisté (13/09/2026) — et sur arm64 (13/09/2026).
Le passage d'un slot brut à un slot hexadécimal (`INSTALL.md` §15) est éprouvé par un
redémarrage depuis le 03/10/2026 (v0.6.1).**
Depuis la 0.7.0, `install.sh` se relance : il ne fait que ce qui reste, et `--verifier` le
dit sans rien écrire — éprouvé au banc sans root (`tests/test_installe_idempotent.sh`), pas
encore sur une machine en service.
Déverrouillage du `/` au boot (keyscript Argon2id + SSH d'amorçage) et cascade automatique des
volumes secondaires (fichier-clé), redémarrages reproductibles. Installation documentée et
reproductible → **[INSTALL.md](./INSTALL.md)**.

## Le principe

Une passphrase de récupération — diceware, tirée pour chaque machine par `genere-passphrase.py` — passe par **Argon2id** sous le label `disk`, ce qui donne la clé d'un **slot LUKS2**.

Le label change le sel effectif → deux clés tirées du même secret sous deux labels sont indépendantes. Le dérivateur accepte d'autres labels (`--label`), mais **seul `disk` a un consommateur** (`selfrecover-keyscript.sh`) : SelfRecover web et SelfDataGuard ne passent pas par lui. Argon2id
(memory-hard) car une clé de disque est attaquable **hors-ligne** en cas de vol du support. La résistance vient **d'abord de l'entropie de la passphrase** ; Argon2id ralentit chaque essai, il ne sauve pas un secret faible.

## Architecture

Une seule saisie de la passphrase recover ouvre **toute** la machine :

```
Passphrase recover (saisie une fois, à distance via SSH d'amorçage)
   │  dérivation Argon2id (label « disk »)
   ├──► VOLUME RACINE (/)  : keyscript dans l'initramfs → ouvre / au boot
   └──► VOLUMES SECONDAIRES : fichier-clé stocké sur / (chiffré) → ouverture
                              automatique après le pivot (cascade)
```

- **Accès distant au boot** : un serveur SSH minimal (dropbear) embarqué dans l'initramfs ;
  l'administrateur saisit sa passphrase.
- **Cascade** : les volumes non-racine sont ouverts par `systemd-cryptsetup` via un fichier-clé
  rangé dans le coffre racine chiffré (un disque volé reste illisible).
- **Le volume racine est un trousseau** : ce qu'il contient ouvre le reste. Les fichiers-clés
  des volumes secondaires y vivent, et sur un poste qui signe ses propres noyaux, la clé de
  signature Secure Boot aussi. Le disque ne protège pas que des fichiers : il protège les clés
  qui en ouvrent d'autres.
- **Filet anti-verrouillage** : chaque volume garde un slot **natif** (passphrase classique),
  jamais retiré, ouvrable manuellement si le keyscript défaille.

> Une piste **quorum** (déverrouillage auto par consensus de témoins, sans saisie) est décrite
> dans le whitepaper (travaux futurs) ; elle n'est pas activée dans cette version.

## Composants

| Fichier | Rôle |
|---------|------|
| `selfrecover_derive.c` | dérivation Argon2id (clone C autonome pour l'initramfs ; stdin → clé hex) |
| `selfrecover_derive.py` | implémentation de référence (Python, usage userspace) |
| `selfrecover-keyscript.sh` | keyscript du volume racine (dérive la passphrase recover) |
| `initramfs-hook-selfrecover` | embarque binaire + libargon2 + **libgcc** + sel + keyscript + script de secours dans l'initrd |
| `setup-add-selfrecover-slot.sh` | ajoute un slot recover à un volume LUKS (autorisé par une clé existante) |
| `format-slot.sh` | inscrit le format de clé enrôlé par volume, refuse de poser un keyscript d'un autre format, et donne la borne `keyfile-size` d'un keyscript, qu'il vérifie ou corrige dans crypttab |
| `cle-amorcage.sh` | pose le `command=` devant les clés du dropbear d'amorçage et relit chaque ligne comme le serveur SSH la lira : une ligne illisible rendrait la machine injoignable au démarrage |
| `selfrecover-unlock.sh` | déverrouillage de secours autonome (userspace) |
| `selfrecover-secours.sh` | `command=` de la clé du SSH d'amorçage : propose la passphrase recover **ou** la passphrase native, **jamais un shell** |
| `verifie-initramfs.sh` | compare les images de `/boot` à l'empreinte consignée sur le volume chiffré — rend visible une image modifiée hors de la machine |
| `verifie-sauvegardes.sh` | vérifie que l'en-tête LUKS et le sel ont une copie **hors du volume** et **à jour** de ses slots |
| `verifie-slots.sh` | dit si la phrase Recover ouvre **aujourd'hui** chaque volume enrôlé de la crypttab (`--eprouve`), et quel secret ouvre quel slot (`--inventaire`) — sans rien ouvrir ni écrire |
| `install.sh` | installateur : chaque étape se juge avant de se faire ; relancé, il ne fait que ce qui reste, et `--verifier` le dit sans rien écrire (cf. INSTALL.md) |
| `pieces-avant-manifeste.sha256` | les sommes des pièces publiées avant le manifeste : sur une machine posée avant la 0.7.0, `install.sh` y distingue une pièce d'origine d'une retouche |
| `genere-passphrase.py` | tire une passphrase diceware, affiche les deux formes et leur longueur |
| `initramfs-post-update-verifie-selfrecover` | garde-fou : vérifie les pièces, **le sel**, **la borne `keyfile-size`** et **l'image que l'amorceur charge** après chaque génération d'initramfs |
| [`tests/test_installe_idempotent.sh`](./tests/test_installe_idempotent.sh) | banc : `install.sh` relancé ne fait que ce qui reste, garde ce qui est local, et ne dit TERMINÉ que si tout est en place — sans root, sur une racine factice |
| [`tests/banc_root_install.sh`](./tests/banc_root_install.sh) | banc root, à la demande : `install.sh` sur une vraie racine — vrai `cryptsetup`, vrai `update-initramfs` —, deux passages ; il écrit dans `/etc` et `/boot`, donc seulement sur une machine jetable (`SELFRECOVER_BANC_JETABLE=oui`) |
| [`tests/test_verifie_slots.sh`](./tests/test_verifie_slots.sh) | banc : `verifie-slots.sh` dit vrai sur ce qui ouvre quoi, et distingue un refus d'une épreuve impossible |
| [`tests/test_format_slot.sh`](./tests/test_format_slot.sh) | banc : un keyscript ne se pose que sur un slot de son format, avec la borne qui va avec sa clé |
| [`tests/test_preuve_binaire_boot.sh`](./tests/test_preuve_binaire_boot.sh) | banc : le slot se prouve par le dérivateur de l'amorçage, et le vecteur de référence d'INSTALL.md tient le profil Argon2id du C et du Python |
| [`tests/test_label_derivation.sh`](./tests/test_label_derivation.sh) | banc : le label de dérivation est le même à l'enrôlement, au démarrage, au secours et au quorum |
| [`tests/test_quorum_rnd.sh`](./tests/test_quorum_rnd.sh) | banc : la piste quorum trouve le script du module, efface sa clé maîtresse à toute sortie, et ne dit « à blanc, OK » que si la clé ouvre |
| [`tests/test_lecture_keyfile.sh`](./tests/test_lecture_keyfile.sh) | garde-fou : les quatre lectures, et le `\n` final qui casse la clé |
| [`tests/test_secours_sans_shell.sh`](./tests/test_secours_sans_shell.sh) | banc : le secours d'amorçage rend les deux voies et refuse tout shell |
| [`tests/test_sauvegardes.sh`](./tests/test_sauvegardes.sh) | banc : `verifie-sauvegardes.sh` refuse une copie sur le volume chiffré ou périmée |
| [`tests/test_cle_amorcage.sh`](./tests/test_cle_amorcage.sh) | banc : la ligne de clé d'amorçage se pose avec une espace, et une ligne illisible est refusée |
| [`tests/test_garde_fou_image_chargee.sh`](./tests/test_garde_fou_image_chargee.sh) | banc : le garde-fou juge l'image que l'amorceur **charge** (Raspberry Pi compris) |
| [`docs/cryptsetup-lecture-cle.md`](./docs/cryptsetup-lecture-cle.md) | note de mesure : comment `cryptsetup` lit une clé selon le chemin emprunté |
| [`quorum-rnd/`](./quorum-rnd/) | R&D : déverrouillage par quorum de témoins — **non activé** |
| [`fido2-banc-essai/`](./fido2-banc-essai/) | banc d'essai : FIDO2 dans l'initramfs — **voie non soutenue**, incompatible avec le keyscript |

## Installation

Guide complet pas-à-pas : **[INSTALL.md](./INSTALL.md)**. En résumé : compiler la dérivation,
déployer keyscript + hook, générer le sel, ajouter les slots recover, configurer le volume
racine (keyscript + dropbear + rootdelay) et les volumes secondaires (fichier-clé), régénérer
l'initramfs, **tester par redémarrage avec filet**.

`install.sh` fait tout cela. Relancé — après une mise à jour du dépôt, ou une pose arrêtée en
chemin —, il ne fait que ce qui reste et garde ce qui est local : les paramètres de la pose,
les autres clés d'amorçage, une IP fixe, une pièce retouchée à la main (signalée). Avant de
relancer, `bash install.sh --verifier` dit ce qui reste sans rien écrire ; il sort en 0 si
rien ne reste, en 3 sinon. Avant de redémarrer, `bash verifie-slots.sh --eprouve`.

Document d'architecture (le *pourquoi*) : **[SelfRecover-LUKS_Whitepaper](./docs/SelfRecover-LUKS_Whitepaper.md)** — aussi en [DOCX à télécharger](https://github.com/Pierroons/my-self/raw/main/self-security/selfrecover-luks/docs/SelfRecover-LUKS_Whitepaper.docx).

## Ce que ce module n'apporte PAS

Il remplace une passphrase par une autre, dérivée. C'est un gain d'**ergonomie et
d'unification** — un seul secret pour les volumes d'une même machine, dont la cascade
ouvre les secondaires — pas un gain de résistance. L'unification s'arrête à la machine :
`genere-passphrase.py` en tire une par machine, et deux machines ne partagent rien.

- **La force du volume reste celle de son slot le plus faible.** Le slot natif
  demeure, et c'est voulu : il est le filet. Un attaquant attaque le plus faible des
  deux, jamais le plus fort.
- **Argon2id ne compense pas un secret court.** Le KDF ralentit chaque essai ; il ne
  crée pas d'entropie. Sept mots diceware, pas trois.
- **Rien n'est protégé contre quelqu'un qui a la machine allumée et déverrouillée.**
  Le chiffrement au repos ne dit rien de la machine en marche.
- **Le sel n'est pas un secret.** Il vit en clair dans l'initramfs, sur une partition
  `/boot` non chiffrée. Il sépare les clés filles, il ne les protège pas.
- **Le coût réel est ailleurs** : chaque pièce ajoutée au chemin d'amorçage est une
  pièce qui peut manquer après une mise à jour. C'est pour ça que le module livre un
  garde-fou plutôt qu'une promesse.

## Garde-fous

- Passphrase recover **forte** (diceware) — le KDF ralentit, il ne compense pas un secret faible.
- **Slot natif conservé** sur chaque volume + sauvegarde de l'initramfs avant régénération.
- **Pas de shell avant l'ouverture de `/`.** La clé du SSH d'amorçage est bornée à
  `selfrecover-secours.sh` : la passphrase recover ou la passphrase native, rien d'autre. Un
  shell à cet endroit contourne le chiffrement — `/boot` est en clair, on y dépose un initrd
  modifié et on capture la saisie suivante. `install.sh` pose la question (`SHELL_AMORCAGE`)
  et consigne un refus dans `renoncements.log`.
- **Sauvegarde de l'en-tête LUKS avant tout ajout de slot.** Les sauvegardes d'initramfs et de
  `crypttab` couvrent l'amorçage, pas la corruption de l'en-tête — en-tête perdu, plus aucun
  slot n'ouvre rien. `verifie-sauvegardes.sh` refuse une copie rangée sur le volume qu'elle
  sert à ouvrir ou sur le même disque, ou dont un slot a changé depuis — chaque slot y est
  comparé au disque par son sel. Une copie périmée laisse `install.sh` INCOMPLET.
- **Le slot se prouve avant qu'on en dépende** : `--test-passphrase` entre l'ajout du slot et le
  branchement du keyscript. Ce qui n'a pas été vérifié se découvre au redémarrage.
- **Garde-fou après chaque régénération d'initramfs** : le coût réel du module n'est pas cryptographique,
  c'est le nombre de pièces dans le chemin d'amorçage. Chacune peut manquer après une
  régénération d'initramfs, et le manque ne se voit qu'au démarrage suivant.
- **Récupération catastrophe** : conserver hors-site (gestionnaire de mots de passe) la passphrase,
  le **sel de déploiement** et les secrets de sauvegarde — sans le sel, pas de re-dérivation sur matériel neuf.
- **Le sel existe en trois exemplaires, et c'est délibéré** : dans `/etc/selfkeyguard/`, dans
  l'initramfs, et hors-site. Les deux premiers disparaissent avec le disque ; seul le troisième
  survit à un incendie. Un sel perdu rend la passphrase inutile — elle ne dérive plus rien.
- **Une relance ne défait rien** : aucun slot ajouté si la clé ouvre déjà, aucun fichier local
  écrasé, une copie datée avant chaque fichier modifié.
- Aucune destruction automatique : ajout de slot explicite, clés en tmpfs. Le seul retrait est
  celui d'un slot que l'enrôlement vient d'ajouter et que le dérivateur de l'amorçage n'ouvre pas.

AGPL-3.0-or-later · écosystème [MySelf](https://my-self.fr)
