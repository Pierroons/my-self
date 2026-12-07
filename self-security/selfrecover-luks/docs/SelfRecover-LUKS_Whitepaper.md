# SelfRecover-LUKS — Whitepaper

> **Déverrouillage de disques chiffrés par passphrase de récupération unifiée**
> *Un déverrouillage qui ne dépend d'aucun tiers — pas de cloud, pas de serveur de clés réseau.*
> *Architecture, sécurité et déploiement*

Écosystème MySelf — pilier Self-Security · Version 0.7.0 · 3 décembre 2026 · AGPL-3.0-or-later
📥 Aussi disponible en DOCX (impression / diffusion) : [SelfRecover-LUKS_Whitepaper.docx](./SelfRecover-LUKS_Whitepaper.docx)

---

## Résumé

SelfRecover-LUKS permet de déverrouiller l'intégralité des volumes chiffrés (LUKS2) d'un serveur à partir d'une unique passphrase de récupération, à distance et dès le démarrage, sans dépendre d'un service tiers, d'un cloud, ni d'une connexion obligatoire vers un fournisseur.

## 1. Contexte et problème

Le chiffrement intégral du disque (FDE) protège les données au repos. Il pose toutefois trois difficultés opérationnelles récurrentes :

- **Accès distant —** déverrouiller un serveur à distance (machine hébergée) ;
- **Multiplicité —** gérer plusieurs volumes chiffrés (racine + données) sans multiplier les secrets à retenir ;
- **Résilience —** garantir la récupération après perte du secret principal ou destruction du matériel.

Les solutions courantes délèguent souvent à un tiers : séquestre de clés dans le cloud, puce liée au constructeur, serveur de clés réseau. SelfRecover-LUKS répond aux trois besoins sans aucune dépendance externe.

## 2. Positionnement : une honnêteté revendiquée

SelfRecover-LUKS n'invente aucune primitive cryptographique. LUKS2 et Argon2id assurent le chiffrement et la dérivation ; un serveur SSH minimal embarqué dans l'image d'amorçage assure l'accès distant. La valeur ajoutée est strictement architecturale : assembler ces briques en une configuration cohérente, entièrement auto-hébergée, où un seul secret mémorisable déverrouille l'ensemble — sans cloud, sans tiers de confiance, sans connexion réseau imposée. C'est une solution de niche assumée : elle vise la souveraineté et la simplicité d'usage, non une performance cryptographique inédite.

## 3. Vue d'ensemble de l'architecture

Le flux se résume ainsi :

```
Passphrase de récupération (mémorisée)
   │  dérivation Argon2id, cloisonnée par étiquette
   ▼  clé d'un slot LUKS (étiquette « disk »)
   ├──► volume RACINE      : keyscript dans l'image d'amorçage
   │                          + accès distant SSH minimal (saisie à distance)
   └──► volumes SECONDAIRES : fichier-clé stocké sur la racine chiffrée
                              → ouverture automatique après le pivot
```

## 4. Dérivation cloisonnée par étiquette

D'une même passphrase, le dérivateur produit des clés indépendantes selon une étiquette. **Une
seule a un consommateur : « disk »**, la clé d'un slot LUKS, que le keyscript dérive au
démarrage. Le dérivateur en accepte d'autres, mais aucun module n'en emploie : SelfRecover web
dérive par un HMAC lié au site, SelfDataGuard par son propre Argon2id.

Le sel effectif est dérivé par `SHA-256(sel_de_déploiement + ":" + étiquette)`, tronqué à 16 octets. Le `sel_de_déploiement` doit être **aléatoire et unique par machine** (issu de `/dev/urandom`) : c'est lui qui sépare deux déploiements et empêche tout précalcul. Deux étiquettes issues du même secret produisent des clés non corrélées : compromettre une clé dérivée sous une autre étiquette ne révèle pas la clé disque.

La dérivation emploie **Argon2id** (memory-hard ; paramètres `t=3`, `m=64 MiB`, `p=4`), qui rend coûteux chaque essai d'une attaque hors-ligne sur un support volé. Ce coût est un **facteur de ralentissement, pas une garantie** : la résistance au bruteforce tient **d'abord à l'entropie de la passphrase de récupération** — Argon2id renchérit chaque essai, il ne compense pas un secret faible. Les paramètres sont un compromis (un déverrouillage au démarrage qui reste praticable) et peuvent être renforcés selon le matériel.

## 5. Déverrouillage du volume racine au démarrage

Le volume racine est référencé dans la table de chiffrement avec un keyscript. Au démarrage, ce keyscript demande la passphrase de récupération, la dérive (étiquette « disk ») et fournit la clé à l'outil de déverrouillage, encodée en hexadécimal. L'encodage n'ajoute aucun secret : il est retenu pour la portabilité, parce qu'une clé hexadécimale s'ouvre aussi bien lue comme fichier-clé que lue comme passphrase, là où une clé en octets bruts échoue sur le second chemin. Pour l'accès distant, un serveur SSH minimal est embarqué dans l'image d'amorçage : l'administrateur s'y connecte et saisit sa passphrase à distance. Sa clé peut être restreinte à un script de secours, qui propose la passphrase de récupération ou la passphrase native, sans ouvrir de shell.

Deux points d'attention de déploiement, souvent sous-estimés :

- **Bibliothèque d'exécution —** la fonction de dérivation, multi-thread, requiert la présence de la bibliothèque d'exécution des threads dans l'image d'amorçage (dépendance chargée dynamiquement, invisible à l'analyse statique des dépendances) ;
- **Délai d'attente —** le délai d'attente du périphérique racine doit être étendu, afin de laisser le temps d'établir la connexion distante et de saisir la passphrase avant abandon.

## 6. Cascade des volumes secondaires : fichier-clé dans le coffre

Sur les systèmes d'amorçage modernes, les volumes non-racine sont pris en charge par un mécanisme qui ne supporte pas les keyscripts. La réponse standard et robuste consiste à utiliser un fichier-clé aléatoire, stocké sur le volume racine (lui-même chiffré), et ajouté comme slot LUKS du volume secondaire.

Une fois la racine déverrouillée, le système monte automatiquement les volumes secondaires en lisant ce fichier-clé. Ainsi, une seule saisie de la passphrase de récupération ouvre la racine, puis tous les volumes secondaires s'ouvrent en cascade. La sécurité tient au fait que le fichier-clé réside dans le coffre chiffré : un disque volé reste illisible, car la racine chiffrée rend le fichier-clé inaccessible.

À noter : sur une machine déjà démarrée, ce fichier-clé est lisible par root. C'est inhérent à tout déverrouillage automatique — le système doit lire une clé quelque part — et sans incidence sur le modèle de menace : qui détient root sur une machine allumée accède de toute façon aux données déjà montées (cf. § 7, « machine allumée » hors périmètre).

## 7. Modèle de menace

| **Scénario** | **Traitement** |
|---|---|
| **Vol / perte du support (au repos)** | LUKS2 + Argon2id : sans la passphrase, l'attaque hors-ligne est ralentie par le KDF, et bornée par l'entropie de la passphrase. |
| **Déverrouillage à distance** | La passphrase transite chiffrée par SSH ; elle n'est jamais stockée en clair. |
| **Dépendance à un tiers** | Aucune : pas de séquestre cloud, pas de clé confiée à un constructeur ou à un serveur externe. |
| **Compromission du secret de récupération** | Donne accès à tout ce qu'il dérive (racine, volumes, clés applicatives). Choix assumé d'un secret unique : il doit être fort et n'être saisi que sur une machine de confiance. |
| **Machine allumée / déverrouillée** | Hors périmètre : les clés sont en mémoire (vrai pour tout FDE). |
| **Altération de l'amorçage (evil-maid)** | Hors périmètre à ce stade : amorçage en clair → cf. travaux futurs (signature / intégrité). |

## 8. Filets anti-verrouillage

Chaque volume conserve un slot « natif » (passphrase classique), indépendant du mécanisme de récupération. En cas de défaillance du keyscript, l'administrateur ouvre le volume manuellement via ce slot, puis poursuit l'amorçage. Des sauvegardes de l'image d'amorçage et de la configuration autorisent un retour arrière immédiat. Principe directeur : aucun point de défaillance unique du côté du déverrouillage.

L'outillage garde aussi ce qui rendrait une machine muette au démarrage :

- **Format du slot inscrit —** l'enrôlement inscrit le format du slot (hexadécimal ou octets
  bruts) ; l'installation refuse, avant tout geste, de poser un keyscript d'un autre format, et un
  keyscript actif dans la table de chiffrement dont le format n'est pas inscrit ;
- **Borne de lecture accordée à la clé —** la longueur que la table de chiffrement fait lire
  correspond au format : 64 caractères en hexadécimal, 32 octets en brut ;
- **Preuve par le dérivateur de l'amorçage —** c'est le binaire que lira le keyscript qui rouvre
  le slot enrôlé, avant que le keyscript ne soit branché ; s'il est introuvable, l'ajout du slot est
  refusé, sauf désarmement explicite (`J_ACCEPTE_PREUVE_SANS_BINAIRE_BOOT=oui`) ;
- **Image vérifiée après chaque régénération —** keyscript, script de secours quand l'image
  embarque le serveur SSH ; quand l'image s'extrait (`unmkinitramfs`), la borne de lecture, le
  sel, le contenu de chaque pièce comparé à celle du disque, et la clé du serveur SSH relue comme
  il la lira. Sinon le contrôle le dit sur la sortie d'erreur, sans faire échouer la
  régénération. Un autre crochet de déverrouillage présent dans l'image est signalé : il répond
  à la même invite. Consulté par l'installateur, c'est le contrôle livré avec lui qui juge, et
  une image qu'il n'a pas pu comparer au disque est dite non jugée ;
- **Chaque noyau, pas seulement le dernier —** l'installation régénère et juge à part l'image de
  chaque noyau sur lequel la machine peut démarrer, du plus récent au plus ancien. Le port du
  serveur SSH, la configuration réseau et les modules embarqués se comparent au disque par leur
  contenu ; une image dont une autre entrée a changé pendant le passage est régénérée, quelle que
  soit sa date.

## 9. Récupération après catastrophe

Reconstruire le système après destruction du matériel suppose de conserver, HORS du serveur, trois éléments :

- **Passphrase —** la passphrase de récupération (mémorisée et/ou stockée) ;
- **Sel —** le sel de déploiement, indispensable à la dérivation ;
- **Sauvegardes —** les secrets d'accès aux sauvegardes (accès au dépôt distant, passphrase du dépôt chiffré).

Sans le sel conservé hors-site, la dérivation est irréalisable sur du matériel neuf : la passphrase seule ne suffit pas. C'est le point critique de toute architecture de ce type, et il doit être traité explicitement, non implicitement.

## 10. Déploiement — étapes génériques

1. Installer le système en chiffrement intégral (volume racine LUKS2).
2. Déployer la fonction de dérivation et le sel de déploiement.
3. Ajouter un slot « récupération » sur chaque volume (clé dérivée, étiquette « disk »), en conservant le slot natif.
4. Volume racine : keyscript dans la table de chiffrement + serveur SSH minimal dans l'image d'amorçage.
5. Volumes secondaires : fichier-clé sur la racine + référence dans la table de chiffrement (montés après le pivot).
6. Régénérer l'image d'amorçage, sauvegarder l'image précédente, puis tester par redémarrage avec filet (slot natif + accès console).

L'installateur juge chaque étape avant de la faire. Relancé, il ne fait que ce qui reste : c'est aussi la voie de mise à jour d'une machine déjà équipée. Une option de vérification dit ce qui reste sans rien écrire. Ce qui appartient à la machine n'est pas écrasé : les paramètres de la pose sont relus, une clé d'accès au démarrage s'ajoute aux autres, une adresse réseau fixe est gardée, et une pièce livrée qu'on a retouchée à la main est gardée et signalée — un manifeste des pièces posées, avec leur somme, distingue une retouche d'une version antérieure. L'installation ne se dit terminée que si chaque étape, jugée une dernière fois, est en place : l'ajout d'un slot périme la sauvegarde d'en-tête, et la pose reste incomplète jusqu'à ce que la copie soit refaite.

Un slot enrôlé est prouvé le jour de son enrôlement. Qu'il ouvre encore se vérifie depuis le système en marche, sans redémarrer ni rien ouvrir : la phrase est éprouvée sur chaque volume enrôlé de la table de chiffrement, et une phrase fausse doit y être refusée.

## 11. Limites et travaux futurs

- **Durcissement evil-maid :** l'amorçage reste en clair. Le démarrage sécurisé est la
  seule parade réellement envisagée, et son coût a été mesuré :
  - **signer le noyau ne suffit pas.** L'initramfs porte le keyscript, le binaire de
    dérivation et le sel ; il n'est pas couvert par la signature du noyau seul. Il
    faut une **image unifiée** (noyau + initramfs + ligne de commande en un seul
    binaire signé), donc changer de chaîne d'amorçage ;
  - le **verrouillage du noyau** qui accompagne le démarrage sécurisé **supprime
    l'hibernation** — l'image de veille prolongée n'étant pas vérifiable, elle est
    refusée. C'est un renoncement fonctionnel, pas un réglage ;
  - à recommander par défaut **sur poste fixe**, où l'hibernation ne manque pas ;
    sur portable, l'arbitrage revient à l'utilisateur.
- **Mesure d'intégrité matérielle** (TPM) : étudiée en novembre 2026 et mise de côté. Sur un poste, un code PIN derrière le TPM est un confort, pas une protection contre l'accès physique.
- **Extraction de l'image d'amorçage :** pour la juger, l'installateur extrait les images de la partition d'amorçage, en clair, avec les droits d'administration, y compris en simple vérification. L'outil d'extraction refuse d'écrire à travers un lien ; aucun essai n'a porté sur une archive forgée.
- **Message d'amorçage comparé par sa date :** le message affiché au démarrage ne se compare qu'à sa date. Un passage interrompu après sa réécriture, ou une régénération ratée, suivis d'une relance sous une horloge qui recule, peut laisser l'ancien texte dans l'image.
- **Quorum distribué :** déverrouillage automatique par consensus de témoins, sans saisie, en réflexion.
- **Unification des sauvegardes :** dériver les secrets de sauvegarde depuis la même passphrase racine (étiquette dédiée), pour unifier complètement le socle de confiance — en gardant à l'esprit la contrainte du sel hors-site.

## 12. Licence et écosystème

SelfRecover-LUKS est publié sous licence AGPL-3.0-or-later. Il s'inscrit dans le pilier Self-Security de l'écosystème MySelf, dédié à la souveraineté numérique : des outils auto-hébergeables, sans dépendance à un cloud ni à un tiers de confiance.
