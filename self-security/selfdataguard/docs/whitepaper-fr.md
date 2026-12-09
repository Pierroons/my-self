# SelfDataGuard — Whitepaper

**Protection des données personnelles au repos côté application**
*Dump ma base — et tu obtiens du bruit chiffré.*

*Édition du 9 décembre 2026 — décrit SelfDataGuard v0.11.0*

---

## Contexte

Le schéma est toujours le même : une faille d'autorisation donne accès aux comptes d'autrui, et ce qu'elle expose est **en clair dans la base**, sans chiffrement applicatif susceptible de le rendre inexploitable. État civil, coordonnées, statut d'identité : des données qui ne se changent pas comme un mot de passe.

Il y a là une question structurelle, complémentaire à celle qu'adresse SelfRecover : **comment rendre une fuite de base de données techniquement inutile pour l'attaquant**, indépendamment du flux d'authentification ?

SelfRecover protège l'**accès** au compte. SelfDataGuard protège les **données** stockées. Dans une base volée, les secrets d'authentification sont des empreintes Argon2id (SelfRecover) et les données personnelles des valeurs chiffrées (SelfDataGuard). Ni l'un ni l'autre ne couvre les données que la récupération écrit elle-même — l'adresse des tentatives quand le déploiement en voit une, les réponses et le fil d'un dossier de niveau 3 —, ni ce que le dump dit des valeurs chiffrées (§6.1).

Ce whitepaper décrit le protocole SelfDataGuard. Il ne vise aucun acteur en particulier — c'est une proposition open-source, complémentaire à SelfRecover, que les opérateurs publics et privés peuvent auditer, intégrer ou contester librement.

---

## 1. Le problème

### 1.1 Pourquoi les solutions existantes échouent

Tous les produits de chiffrement des données au repos actuels partagent une faiblesse structurelle : **la clé de chiffrement réside au même endroit que les données**, accessible au même processus applicatif qui les lit en clair.

| Produit | Stockage de la clé | Compromission serveur = compromission de la clé ? |
|---------|---------------------|----------------------------------------------------|
| MySQL TDE / MariaDB encryption | Keyring plugin sur le système hôte | ✗ Oui |
| PostgreSQL pgcrypto | Variable de connexion / fichier de conf | ✗ Oui |
| MongoDB CSFLE | Fichier de clés ou KMS distant accessible à l'app | ✗ Oui (KMS donne la clé sur demande de l'app compromise) |
| AWS RDS encryption / Aurora encryption | KMS AWS, transparent à l'application | ✗ Oui |
| Application-level encryption (AES + clé en `.env`) | Variable d'environnement / Vault accessible à l'app | ✗ Oui |

Dans les cinq cas, un attaquant qui obtient un shell sur le serveur applicatif (RCE, escalade de privilèges, vol de clé SSH) obtient **simultanément** la base et la clé. Le chiffrement au repos n'apporte alors **aucune protection** — il protégeait uniquement contre un attaquant ayant le disque sans le serveur (cas de figure rare en pratique).

### 1.2 La vraie question

> Comment chiffrer les données d'un utilisateur de telle sorte que la clé n'existe que **lorsque cet utilisateur est présent**, et nulle part ailleurs en permanence ?

C'est exactement la question que résolvent Bitwarden (vault de mots de passe), 1Password, ProtonMail (boîte mail chiffrée). Leur architecture commune : **encapsulage de clé** (key wrapping) où la clé maîtresse de l'utilisateur n'existe en clair qu'en mémoire, le temps d'une session, et est encapsulée par un secret connu de lui seul (mot de passe maître).

SelfDataGuard porte cette architecture du **vault personnel** vers la **base utilisateurs d'une application multi-tenant** (e-commerce, SaaS, service public).

---

## 2. Le modèle SelfDataGuard

### 2.1 Principe fondamental

> *Pour chaque utilisateur, la base contient ses données chiffrées par une clé qui n'est jamais stockée en clair. Cette clé est encapsulée sous chacun de ses secrets : son mot de passe et, s'ils sont fournis, son mot mémorisé et sa passphrase SelfRecover. N'importe lequel la déballe. Pour servir une requête, le serveur déballe la clé en RAM et la garde le temps de l'objet qui l'a ouverte, qui l'efface à sa destruction ; une application qui la garde d'une requête à l'autre en fixe elle-même la durée et la purge (§7, règle 4).*

Conséquences directes :

- Un dump de base seul → **valeurs chiffrées** ; restent lisibles le nom des champs de chaque compte, leurs dates de modification, la longueur des valeurs et l'égalité des valeurs indexées (§6.1)
- Un dump pendant qu'un utilisateur est connecté → exposition limitée à **cet utilisateur uniquement**, pas de fan-out cross-user
- Une compromission de l'admin → expose les **champs opérationnels** (en mode Hybrid) ou rien du tout (en mode Full) ; en Lite, le seul mode en service, la clé admin du séquestre et sa passphrase ouvrent le compartiment de séquestre de chaque compte qui en a un, jamais un coffre privé

### 2.2 Architecture détaillée

À la création d'un compte utilisateur :

```
Étape 1 — Génération aléatoire de la clé maîtresse de l'utilisateur :
    data_master_key  ← random(256 bits)        # CSPRNG côté serveur

Étape 2 — Génération du sel utilisateur (identifiant cryptographique) :
    user_salt        ← random(128 bits)        # stocké en clair dans la base

Étape 3 — Dérivation des clés d'encapsulage (la deuxième et la troisième sont facultatives) :
    password_key     ← Argon2id(password, user_salt, m=65536, t=3, p=1)
    recov_key        ← Argon2id(mot_memorise, sha256(user_salt || "/dataguard")[0:16], m=65536, t=3, p=1)
    phrase_key       ← Argon2id(normalise(passphrase), sha256(user_salt || "/dataguard/passphrase")[0:16], m=65536, t=3, p=1)

Étape 4 — Encapsulage de la clé maîtresse par chacune de ces clés :
    wrap_pwd         ← XChaCha20-Poly1305-encrypt(data_master_key, key=password_key, nonce=random_192)
    wrap_recov       ← XChaCha20-Poly1305-encrypt(data_master_key, key=recov_key,    nonce=random_192)
    wrap_phrase      ← XChaCha20-Poly1305-encrypt(data_master_key, key=phrase_key,   nonce=random_192)

Étape 5 — Stockage en base (toutes les valeurs en clair listées ci-dessous) :
    user_id, user_salt, wrap_pwd, wrap_recov, wrap_admin (réservé, jamais écrit), wrap_phrase,
    kdf_opslimit, kdf_memlimit     # le profil Argon2id des enveloppes, enregistré depuis la 0.6.0

Étape 6 — Chiffrement champ par champ des données personnelles :
    email_encrypted        ← XChaCha20-Poly1305-encrypt(email,    key=data_master_key, nonce=random_192)
    address_encrypted      ← XChaCha20-Poly1305-encrypt(address,  key=data_master_key, nonce=random_192)
    phone_encrypted        ← XChaCha20-Poly1305-encrypt(phone,    key=data_master_key, nonce=random_192)
    [...]

Étape 7 — Effacement des clés d'encapsulage ; data_master_key ne reste que dans l'objet
          UnlockedVault que rend l'inscription, qui l'efface à sa destruction.
```

À la connexion par mot de passe (cas standard, ~99 % du temps) :

```
1. Le serveur reçoit (username, password) sur HTTPS
2. Il récupère user_salt et wrap_pwd depuis la base
3. password_key   ← Argon2id(password, user_salt, ...)
4. data_master_key ← XChaCha20-Poly1305-decrypt(wrap_pwd, key=password_key)
5. data_master_key vit dans l'objet UnlockedVault, en mémoire, jamais persistée (il refuse la sérialisation)
6. Le temps de cet objet : déchiffrement à la volée des champs personnels
7. À sa destruction : data_master_key effacée ; une application qui la garde d'une requête à l'autre
   en fixe la durée et la purge (§7, règle 4)
```

À la connexion par mot mémorisé (cas dégradé, mot de passe oublié) :

```
1. Le serveur reçoit (username, mot_memorise) sur HTTPS
2. Il récupère user_salt et wrap_recov depuis la base
3. recov_key       ← Argon2id(mot_memorise, sha256(user_salt || "/dataguard")[0:16])
4. data_master_key ← XChaCha20-Poly1305-decrypt(wrap_recov, key=recov_key)
5. L'utilisateur peut accéder à ses données et redéfinir un nouveau password
6. Régénération du wrap_pwd avec la nouvelle password_key (sans re-chiffrer les données)
```

Couplé à SelfRecover, ce « mot mémorisé » est l'empreinte que le navigateur calcule, jamais le mot lui-même (§3.1).

À la récupération par passphrase (niveau 1 de SelfRecover, une fois la passphrase acceptée) :

```
1. SelfRecover émet un nouveau mot de passe et une nouvelle passphrase, tirée ou apportée ; l'ancienne est consommée
2. phrase_key      ← Argon2id(normalise(ancienne_passphrase), sha256(user_salt || "/dataguard/passphrase")[0:16])
3. data_master_key ← XChaCha20-Poly1305-decrypt(wrap_phrase, key=phrase_key)
4. wrap_pwd et wrap_phrase régénérés sur les nouveaux secrets, en une seule écriture, conditionnée à user_salt
```

`normalise` retire les espaces de bord et réduit toute suite d'espaces à un seul, exactement comme SelfRecover avant de comparer : la chaîne que SelfRecover accepte est celle qui ouvre le coffre.

### 2.3 Pourquoi cette architecture résiste à un dump

Un attaquant qui exfiltre la table utilisateurs obtient :

- `username` (en clair, identifiant)
- `user_salt` (en clair, équivalent à un identifiant)
- `wrap_pwd` (chiffré par `password_key`, qu'il ne connaît pas)
- `wrap_recov` (chiffré par `recov_key`, qu'il ne connaît pas)
- `wrap_phrase` (chiffré par `phrase_key`, qu'il ne connaît pas)
- `email_encrypted, address_encrypted, ...` (chiffrés par `data_master_key`, qu'il ne connaît pas)

Pour déchiffrer, il a trois voies :

1. **Bruteforcer le mot de passe** d'un utilisateur ciblé → coût Argon2id par tentative (~250 ms avec les paramètres recommandés ; 213,7 ms mesurées sur une machine de déploiement, cf. la note du point 2). Pour un mot de passe à 8 caractères aléatoires : ~10^14 tentatives × 0,25 s ≈ 8·10^5 années, un essai à la fois ; l'attaquant divise ce temps par le nombre d'essais qu'il mène en parallèle, chacun demandant 64 Mio de mémoire. Pour un mot de passe faible (`123456` ou similaire), ça reste faisable. **Appliqué depuis 0.3.0** : `UserVault::register()` refuse les mots de passe de moins de 12 octets (`PASSWORD_MIN_LEN`). ⚠️ La longueur n'est pas de l'entropie — douze lettres identiques franchissent cette barre. C'est un plancher contre le pire, pas une mesure. **Aucune blocklist n'est embarquée** : une version antérieure de ce paragraphe annonçait un refus par listes de breach qu'aucune ligne de code n'appliquait, et une promesse sans mécanisme derrière est pire que pas de promesse.

2. **Bruteforcer le mot mémorisé** → depuis 0.3.0, même coût que la voie mot de passe : Argon2id, ~250 ms par tentative.

   > **Corrigé le 06/09/2026.** Avant la 0.3.0, `recov_key` était dérivée par un seul passage de HMAC-SHA256, sur l'hypothèse écrite ici même que « l'entropie du mot mémorisé doit être suffisante par construction », avec un plancher recommandé de 30 bits. Mesuré sur une machine de déploiement : **213,7 ms par tentative Argon2id contre 0,0027 ms par tentative HMAC, soit un facteur 78 100**. Les deux clés déballent la MÊME `data_master_key`, et `wrap_recov` s'attaque hors ligne, sans compteur d'essais : la sécurité de la paire était donc celle de la porte la moins chère, quel que soit le coût de l'autre. Un sel interdit le précalcul mais n'ajoute **aucun bit** contre une personne ciblée ; le tag AEAD dit à l'attaquant quelle tentative était la bonne, il ne le ralentit pas. Seul le coût par essai achète du temps, et il achète un facteur, jamais de l'entropie.

   ⚠️ **Nécessaire, pas suffisant — et la bibliothèque n'impose AUCUN plancher d'entropie.**
   Argon2id multiplie le coût par essai ; il n'ajoute pas d'entropie. Un mot faible reste un mot
   faible : ~13 bits de devinette plus ~13 bits de coût ajouté font ~26 bits de travail sur un
   dump, ce qui reste atteignable. La recommandation « ≥ 30 bits » des versions précédentes n'était
   appliquée par aucune ligne de code, et elle ne l'est toujours pas — la différence est qu'elle ne
   se présente plus comme une garantie.

   **Question ouverte, et elle est de nature produit, pas technique.** Un plancher assez haut pour
   compter (77,5 bits, soit six mots sur une liste diceware longue) mettrait fin au partage du mot
   mémorisé entre SelfRecover et le coffre (§3.1). Le mot mémorisé de
   SelfRecover est **choisi** et protégé par un second facteur et un compteur d'essais ; celui-ci
   est **seul** et s'attaque hors ligne. Les deux ne peuvent pas être soumis aux mêmes exigences.
   Trancher revient à choisir entre la commodité du couplage et la solidité de `wrap_recov` — c'est
   une décision de conception, pas un réglage, et elle n'est pas prise à ce jour.

   Il faut noter, enfin, qu'aucune inspection d'une chaîne ne dit si elle a été tirée au sort :
   « maison-maison-maison-maison-maison-maison » est composé de six mots d'une liste de 7 776 et ne
   vaut que 12,9 bits. Un plancher, le jour où il serait posé, devrait donc se prouver à la source
   et non se mesurer à l'arrivée.

3. **Bruteforcer la passphrase** → même coût Argon2id par tentative. Quand SelfRecover la tire au sort, l'entropie est connue : six mots d'une liste de 7 776, soit environ 77,5 bits — la porte la plus solide par le calcul, dont la faiblesse est ailleurs : elle est écrite sur papier (§6.1). Quand l'utilisateur l'apporte, tirée aux dés, elle ne vaut que le hasard de ces dés, que rien ne vérifie : six mots choisis de tête en feraient la porte la moins chère.

Depuis la 0.10.0, sur une base où la passe de l'exploitant a posé le poivre — un secret hors de la base (§5) —, les voies 1 et 2 le demandent en plus : sans lui, aucun candidat ne s'essaie contre `wrap_pwd` ni `wrap_recov`. La voie 3 reste ouverte sur une base volée seule : la passphrase n'est pas poivrée, pour qu'une serrure survive à la perte du poivre.

Une fuite ne livre donc **aucune valeur en clair** ; ce qu'elle dit quand même — noms des champs, dates de modification, longueurs, égalité des valeurs indexées — est listé au §6.1. Le coût de bruteforce est par utilisateur (impossible de bruteforcer la base entière en parallèle puisque chaque user a son propre `user_salt`).

---

## 3. Couplage avec SelfRecover

### 3.1 Les secrets partagés, des dérivations isolées

SelfRecover et SelfDataGuard utilisent **les mêmes secrets** côté utilisateur — le mot mémorisé et la passphrase du niveau 1 —, mais les dérivent vers des clés cryptographiques **strictement disjointes**.

Le mot mémorisé ne quitte jamais le navigateur. Celui-ci en calcule une empreinte, que le serveur reçoit, et c'est elle que l'intégrateur passe à SelfDataGuard :

```
mot_memorise (dans le navigateur seulement, jamais stocké)
    │
    └─ HMAC-SHA256(mot, matériel + "|v2" + sel du compte)           →  empreinte (reçue par le serveur)
           │
           ├─ Argon2id(empreinte), sel aléatoire de password_hash()     →  vérification SelfRecover
           └─ Argon2id(empreinte, sha256(user_salt+"/dataguard")[:16])  →  recov_key (SelfDataGuard)

passphrase (tirée par SelfRecover ou apportée, tirée aux dés ; reçue en clair au niveau 1)
    │
    ├─ Argon2id(normalise(passphrase)), sel aléatoire                   →  vérification SelfRecover
    └─ Argon2id(normalise(passphrase), sha256(user_salt+"/dataguard/passphrase")[:16])  →  phrase_key
```

Passer l'empreinte plutôt que le mot ne coûte rien en sécurité : un attaquant qui devine le mot doit calculer le HMAC, puis l'Argon2id. C'est l'entropie du mot et le coût d'Argon2id qui protègent, pas la forme de la chaîne.

Propriétés cryptographiques :

- **Pas de crossover entre les stores** : la base de SelfRecover garde un Argon2id de l'empreinte sous un sel aléatoire, le coffre en garde un autre sous un sel dérivé de `user_salt`. Aucun des deux ne se déduit de l'autre : une fuite d'un côté n'ouvre pas l'autre, et chacun s'attaque à son propre coût Argon2id.
- ⚠️ **L'empreinte, elle, vaut un mot de passe pour le coffre.** Qui la tient ouvre `wrap_recov` : le serveur, au moment d'un niveau 2 par code, qui la reçoit. C'est le cas de tout secret reçu côté serveur en mode Lite (§4.1), mot de passe compris — un serveur compromis en service les voit tous passer. Depuis la 0.10.0, l'empreinte et la base ne suffisent plus : `wrap_recov` demande aussi le poivre (§5), que tient le serveur en service ; et le coffre ne scelle le mot mémorisé que sous cette forme, 64 hexadécimaux minuscules (§7, règle 2).
- ⚠️ **Les deux chemins ne portent pas le même risque et ne se durcissent pas pareil.** La vérification SelfRecover contrôle un ACCÈS : un serveur compte les essais, et SelfRecover exige en plus un recovery code — deux facteurs. `recov_key` déchiffre des DONNÉES : elle s'attaque hors ligne sur un dump, à un seul facteur, sans compteur. Le même mot mémorisé ne peut donc pas être soumis aux mêmes exigences des deux côtés.
- **UX simplifiée** : aucun secret de plus à retenir ; chacun sert aux deux modules
- ⚠️ **La passphrase volée ouvre les deux** — le compte par le niveau 1, le coffre par `wrap_phrase` —, jusqu'à sa première utilisation légitime, qui la remplace des deux côtés

### 3.2 Le mot peut être régénéré indépendamment

Si le service renouvelle le mot mémorisé (SelfRecover ne fournit ce chemin qu'au niveau 3 ; ailleurs il appartient à l'application, et aucune des deux bibliothèques n'en limite le nombre), SelfDataGuard doit re-encapsuler la `data_master_key` avec la nouvelle `recov_key` par `setLock(…, Lock::Memorized, …)`, après l'écriture de SelfRecover. Ceci ne nécessite **pas** de re-chiffrer les données personnelles — seulement de recalculer un nouveau `wrap_recov`.

### 3.3 Cas d'usage : récupération combinée

Scénario : un utilisateur a perdu son mot de passe.

- **Sans SelfDataGuard** : SelfRecover lui permet de redéfinir un mot de passe. Mais il aurait pu, avec ses données personnelles en clair dans la base, perdre l'accès à ces données ? Non : la base était en clair, donc l'admin pouvait toujours les lui re-fournir.
- **Avec SelfDataGuard seul** (sans SelfRecover) : impossible, ses données sont chiffrées par sa `password_key` qu'il ne se rappelle plus.
- **Avec les deux ensemble** : il présente son *recovery code* papier **et** son mot mémorisé. SelfRecover vérifie les deux — le code localise le compte et porte la possession, le mot dérivé porte la connaissance — puis l'authentifie. SelfDataGuard, lui, n'a besoin que de l'empreinte du mot, que le serveur vient de recevoir : il déballe `wrap_recov`, puis re-scelle le coffre sur le mot de passe et la passphrase que SelfRecover vient d'émettre. L'utilisateur retrouve l'accès à son compte et la lisibilité de ses données dans le même passage.

C'est le principe des phrases de récupération des services chiffrés de bout en bout : un secret gardé hors ligne rend l'accès aux données quand le mot de passe est perdu.

### 3.4 Chaque récupération, et ce qu'en fait le coffre

Les récupérations SelfRecover remplacent des secrets ; aucune des deux bibliothèques n'appelle l'autre. C'est l'intégrateur qui re-scelle le coffre, **après** l'acceptation de la récupération, avec le secret que le serveur tient à ce moment-là :

| Récupération | Le serveur tient | SelfRecover remplace | SelfDataGuard |
|---|---|---|---|
| Niveau 1 — passphrase | l'ancienne passphrase | mot de passe et passphrase | `recover(Lock::Passphrase, ancienne, nouveau_mdp, nouvelle_passphrase)` |
| Niveau 2 — code + mot | l'empreinte du mot | mot de passe et passphrase | `recover(Lock::Memorized, empreinte, nouveau_mdp, nouvelle_passphrase)` |
| Niveau 2 — appareil | une signature | le mot de passe seul | rien à cet instant ; au prochain secret donné, `recover(serrure, secret, mdp_actuel)`, freiné comme la connexion |
| Niveau 3 — escalade humaine | aucun ancien secret | tout | `reEnroll(mdp, empreinte, passphrase)` : archive (§3.5) |

`recover()` déballe la clé, régénère `wrap_pwd` — et `wrap_phrase` si une passphrase neuve est donnée — et écrit le tout en une seule fois, à condition que le coffre porte toujours le même `user_salt`. Une requête qui tiendrait un coffre remplacé entre-temps échoue au lieu de l'écraser. Sur un coffre gelé, l'ouverture passe — le frein la compte comme une ouverture réussie — et l'écriture est refusée (`VaultFrozenException`). Ouverte par le mot mémorisé une fois la montée du poivre close, elle scelle aussi `wrap_recov` sous la forme native (§5), quand l'empreinte reçue est canonique. Depuis la 0.10.0, chaque appel coûte un Argon2id derrière le frein que l'hôte donne à la façade (§7, règle 18), comme la connexion, et un compte inconnu coûte autant ; l'acceptation de SelfRecover, avec ses compteurs, la précède, second frein sur le secret qu'il a vérifié.

### 3.5 Niveau 3 : l'archive, pas la destruction

Au niveau 3, l'utilisateur n'a plus aucun ancien secret, et le coffre ne peut pas être re-scellé. Jusqu'à la 0.4.0, la seule issue était de le supprimer ; or un utilisateur peut retrouver plus tard un ancien papier ou un ancien mot.

`reEnroll()` met donc le coffre vivant de côté, **sans rien déchiffrer** — enveloppes, champs privés, séquestre —, et crée un coffre neuf pour le même compte, dans la même transaction. Les AAD ne liant que l'identifiant du compte, les anciennes enveloppes restent valides telles quelles. Il ne met de côté qu'un coffre dont le sceau de profil tient : l'archive garde ce sceau, et une archive prise sous un profil faux, ou sans sceau, ne se réparerait pas. Un coffre refusé pour son sceau l'est ici aussi : non scellé, tant que l'exploitant n'a pas lancé `sealProfile()` ; au profil changé dans la base, tant que `repairProfile()` n'a pas remis celui que le sceau garantit ; à l'enveloppe changée, tant que la ligne n'est pas restaurée depuis une sauvegarde. Une archive s'ouvre sous le profil que son sceau garantit, quel que soit celui que porte sa ligne : un profil changé dans la base, pendant qu'on la prenait ou depuis, n'est pas suivi, et rien ne le signale.

- **Rouvrir** : `openArchive()` exige une ancienne serrure **et** une session sur le coffre actuel. Les anciens secrets sont précisément ceux qui ont pu fuir avant le niveau 3 : seuls, ils n'atteignent pas les anciennes données par le service — avec un dump, si (§6.1) ; depuis la 0.10.0, ils s'opposent aux lectures du séquestre de l'archive, sans session (ci-dessous). La dérivation suit le profil Argon2id enregistré dans l'archive, parce qu'une archive ne se re-scelle pas quand le profil change.
- **Restaurer** : `readArchive()` rend les champs, que l'application réécrit dans le coffre neuf avec les champs qu'elle indexe — pas une liste lue dans l'archive, que qui écrit la base pourrait étendre. Une archive dont le séquestre ne se lit plus — une ligne illisible, une enveloppe qui ne s'ouvre pas, un champ qui ne se déchiffre pas — rend quand même ses champs privés, son séquestre marqué illisible. Depuis la 0.8.0, les index partent dans le paquet de l'archive, où aucune recherche ne les atteint — vivants, ils répondraient encore à des recherches d'égalité sur des données qui ne sont plus vivantes. Depuis la 0.9.1, un index aveugle gardé là reste réservé au compte tant que l'archive peut revenir — pendant `RecoveryTickets::RETURN_WINDOW` après sa création, la plus longue fenêtre de SelfRecover (30 jours), ou tant que le coffre du compte est gelé : aucun autre compte n'indexe la valeur (`DuplicateIndexException`, comme pour une valeur tenue en service), le compte l'indexe de nouveau librement, et l'exploitant voit chaque réservation en cours (`reservedIndexes()`), sans aucun index. Passé ce délai, la valeur est libre : une valeur recyclée depuis — un numéro de téléphone réattribué — n'est pas tenue pour toujours par une archive. Une valeur qu'un autre compte a indexée quand aucune réservation ne tenait est refusée de même à la restauration : le champ revient sans son index, et à qui appartient la valeur se règle par l'exploitant.
- **Remettre en service** : SelfRecover 0.13.0 garde les secrets d'avant un niveau 3 valables pendant une fenêtre, et un titulaire qui revient avec l'un d'eux reprend le compte. `reinstateArchive()` remet son archive en service, index compris, et range le coffre du demandeur en archive, en une transaction. Chaque valeur revient avec son index, puisque l'archive la tenait contre tout autre compte pendant la fenêtre ; une valeur qu'un autre compte a indexée quand aucune réservation ne tenait — avant la 0.9.1, ou passé la fenêtre, l'archive remise par l'exploitant — reste à ce compte, et son champ revient sans son index, avec une trace qui dure jusqu'à ce que le champ soit de nouveau indexé (`lostIndexes()`, `allLostIndexes()`) — un tiers qui connaît une valeur du titulaire ne bloque pas son retour. Le geste nomme les champs revenus sans index, ceux d'une archive prise avant la 0.8.0, qui n'en gardait aucun, compris. Une archive dont la ligne de séquestre ne se lit plus revient aussi, en ligne qui ne se lit pas : la vue du titulaire la lit comme réécrite, ses champs ne s'ouvrent plus à personne, et un dépôt est refusé tant que l'exploitant n'a pas remis la ligne depuis une sauvegarde. `freeze()` tient ensuite le coffre en lecture seule — il s'ouvre et se lit, toute écriture est refusée dans sa propre transaction — jusqu'à ce que l'intégrateur appelle `unfreeze()`, une fois la fenêtre close par l'arbitre. Le titulaire le lit entre-temps par une ancienne serrure, et le re-scelle sous ses secrets neufs ensuite. Sous gel, une seule écriture passe (0.10.0) : `setLockWhileFrozen()` re-scelle une serrure depuis une ouverture par le mot mémorisé, donné à chaque appel — qui a tenu le compte entre-temps en tient le mot de passe et la passphrase, pas le mot du titulaire ; seuls les enveloppes et le sceau s'écrivent. `eraseAccount()` refuse un compte gelé et n'efface rien (`VaultFrozenException`) : une demande d'effacement attend la clôture. Si le compte a été effacé avant le retour du titulaire, l'archive qu'il a gardée revient par `restoreArchive()`, et `freeze()` prend le ticket de retour.
- **Le ticket de la récupération** : ces gestes ne demandent aucun secret. Une façade qui reçoit une source `RecoveryTickets` refuse donc `reEnroll()`, `reinstateArchive()`, `freeze()` et `unfreeze()` sans un ticket de leur genre — niveau 3, retour du titulaire, clôture —, émis pour ce compte par la récupération acceptée, et le refus tombe avant tout Argon2id (`RecoveryTicketException`). Un ticket ne s'applique qu'une fois, enregistré dans la transaction de l'écriture : un rejeu lève `TicketAlreadyAppliedException` et n'écrit rien — après l'effacement du compte et une nouvelle inscription de son nom aussi, puisque l'effacement d'un compte n'efface aucun ticket ; une fois que le compte ne tient plus ni coffre ni archive, ses tickets ne le nomment plus. `archiveOfTicket()` nomme l'archive qu'un ticket de niveau 3 a mise de côté : un titulaire qui revient après deux niveaux 3 dans la fenêtre récupère celle du premier. SelfRecover range ses tickets (`StorageInterface::ticketEmis()`) ; la source qui les lit pour la façade est à écrire par l'intégrateur.
- **Le séquestre** part avec l'archive. L'administrateur le rouvre comme celui d'un coffre vivant, par la même cérémonie et la même clé : rien de plus n'est exposé.
- **Le gardien** (0.9.0) : sous un gardien — un second détenteur que l'intégrateur fait tourner hors de la machine qui sert —, `wrap_admin` est la boîte d'avant, scellée de nouveau à lui, et l'administrateur seul ne l'ouvre plus. La cérémonie lui soumet la boîte extérieure après l'intention et la tête du témoin : il inscrit la remise, rend la boîte intérieure, et signe pour le titulaire ce qu'il a remis. Le dossier d'une lecture est du texte (0.10.0) — 1 à 128 octets d'UTF-8, sans caractère de contrôle — à chaque porte qui ouvre une lecture, gardien compris (l'annonce, la remise, l'accord) : une attestation est du JSON, et un dossier qui ne s'y encode pas en ferait échouer chaque attestation — le titulaire perdrait, pour toujours, sa vue et son objection. L'objection prend tout dossier qu'une attestation peut porter, UTF-8, le dossier vide compris, quels que soient sa longueur et ses caractères : le titulaire s'oppose à toute lecture qu'un gardien lui montre. `escrowReads()` interroge, pour l'escrowId que la session calcule, chaque gardien — celui que le dépôt du titulaire a nommé dans `wrap_user`, que l'administrateur ne réécrit pas, puis celui de la façade et chaque ancien, inscrit par la base ou donné à la façade — et vérifie chaque attestation sous la clé de son gardien ; une attestation absente ou fausse se dit « non établi », jamais « aucune remise », et ne masque que ce que tient son gardien : la vue le nomme et montre ce qu'attestent les autres, chaque entrée nommant le gardien qui l'atteste. Une ligne de séquestre absente, remise d'une sauvegarde, réécrite ou illisible — vivante ou d'archive — ne décide pas de ce que voit le titulaire (`escrow-replaced`), ni ne l'empêche d'objecter. Chaque dépôt tire une clé de séquestre neuve et scelle une boîte à lui : une clé obtenue n'ouvre rien de ce qui est déposé après. Un délai, réglé par le gardien, change toute lecture en annonce que le titulaire voit et annule par une objection. La clé d'objection est celle du séquestre, pas d'une boîte : sa graine se dérive de la clé maîtresse du titulaire, et l'escrowId est l'empreinte de sa moitié publique — le gardien refuse donc une boîte qui porte une autre clé, et ne vérifie une objection que contre l'escrowId : seul le titulaire objecte, depuis sa session et quelle que soit la ligne en base, à toute boîte du séquestre, avant comme après un dépôt, avant l'échéance comme après une remise. Rien de ce que voit le gardien ne distingue la boîte d'une archive de celle d'un coffre vivant : la lecture d'une archive attend donc aussi, et sa boîte demande sa propre annonce ; une archive a sa propre clé maîtresse, donc sa propre clé d'objection, que n'a pas l'imposteur qui tient le coffre vivant après un niveau 3 frauduleux. L'annonce tient le dossier et la boîte (0.10.0) : annoncée de nouveau avec la même boîte, elle garde son échéance, et de là jusqu'à son expiration, une semaine plus tard, le gardien remet cette boîte, chaque remise inscrite. Une autre boîte du séquestre — un dépôt fait depuis, la boîte d'une archive, celle d'une copie de la base — est une autre annonce, avec son propre délai, que le titulaire voit en attente ; elle n'avance ni ne recule la première. L'attestation nomme la boîte de chaque remise et de chaque annonce par son empreinte, et `escrowReads()` nomme celle que tient la ligne (`box`). Une objection tient pour son dossier, quelle que soit la boîte, sans limite de durée ; elle ne se pose que sur un dossier qu'un gardien tient annoncé, et, posée sur un dossier X, elle couvre aussi ses comparaisons `X#cmp-n` (§8.1). Le titulaire peut aussi consentir à la lecture d'un dossier (0.10.0) : l'accord est signé depuis une session du coffre vivant sous la clé d'objection, avec une étiquette propre qui le distingue d'une objection et d'un retrait, pour le gardien auquel le séquestre répond, et le gardien l'inscrit et l'atteste ; il vaut pour ce dossier et ses comparaisons, chez ce seul gardien, quelle que soit la boîte, sans échéance, et ne lève aucune objection. Un arbitre qui répond `OpenWithConsent` ne laisse la cérémonie lire un compartiment scellé à un gardien qu'une fois l'accord attesté par celui qui tient la boîte, et ne lui laisse ouvrir aucun compartiment scellé à l'administrateur seul. Un séquestre que la passe de l'exploitant a scellé se dit `not-pinned` jusqu'au prochain dépôt de son titulaire, qui calcule son escrowId. Quand le déploiement change de gardien, chaque dépôt retire le séquestre de chaque ancien gardien, inscrit par la base ou donné à la façade — qui inscrit les seconds au registre d'abord —, avant d'écrire : le jeton de retrait nomme le gardien qu'il vise, si bien qu'un ancien gardien ne le rejoue pas chez le nouveau. Sur un coffre gelé, ou quand un ancien gardien manque à la façade, le dépôt est refusé et rien n'est retiré ; il l'est aussi quand un ancien gardien refuse le retrait. L'attestation dit qu'un séquestre est retiré, et `escrowReads()` le dit (`retired`).
- **L'objection sans session** (0.10.0) : `openForObjection()` rend la clé d'objection du coffre vivant ou d'une archive depuis un de leurs secrets, ancien compris, sans session et quel que soit le sceau — pour un coffre dont le sceau ne tient plus, ou une archive après un niveau 3 que le titulaire n'a pas demandé, dont le coffre actuel est à un autre. Le profil dérivé est celui que garantit le sceau, sinon chaque profil publié, jamais celui que porte la ligne. La clé signe une objection et rien d'autre : elle ne lit aucun champ, ne retire rien, n'écrit rien du compte. `pinArchiveEscrow()` épingle de même, depuis un ancien secret, le séquestre d'une archive que la passe de l'exploitant ou l'administrateur seul a scellé : même clé de séquestre et mêmes champs, scellé au gardien sous la clé d'objection de l'archive ; la vue de l'archive devient établie, et une lecture objectée est refusée à l'échéance. Les deux passent par le frein (§7, règle 18).
- **Détruire** : sur décision explicite seulement. Supprimer le coffre vivant ne supprime pas ses archives, et le titulaire ne supprime une archive qu'après l'avoir ouverte par une de ses anciennes serrures : sinon un niveau 3 frauduleux laisserait son auteur effacer les données du titulaire légitime. `eraseAccount()` efface le coffre vivant et les archives, comme acte de l'exploitant — rien du tout tant que le coffre vivant est gelé, jusqu'à ce que l'arbitre close la fenêtre, et `eraseArchive()` non plus (`VaultFrozenException`) — avant le retour du titulaire rien n'est gelé, et l'`eraseArchive()` de l'exploitant efface ; et dès qu'un ticket de niveau 3 a été appliqué au compte, chaque archive reste, quel que soit le geste qui l'a mise de côté, car chacune peut être le coffre du titulaire légitime — celle qu'un niveau 3 a mise de côté, ou celle qu'un échange a mise de côté après un retour accordé à tort. Elles restent jusqu'à ce que l'exploitant les efface une à une, le dossier clos, par `eraseArchive()`, qui ne demande aucun secret : jusque-là une demande d'effacement n'est pas finie, le séquestre de l'archive reste lisible par la cérémonie, et `keptArchives()` les liste. Aucun ticket n'est effacé. Sans source de tickets, un ticket de niveau 3 n'est inscrit que si l'appelant en passe un à `reEnroll()` ; sinon, les archives d'un compte qui n'est pas gelé partent avec lui. Tant qu'il reste une archive, `register()` refuse son userId : le suivant à l'inscrire les listerait, et les ouvrirait avec un ancien secret. Après `delete()`, aucune session ne les atteint — le titulaire n'a plus de coffre vivant d'où les ouvrir —, et `restoreArchive()`, geste de l'exploitant, en remet une en service.
- ⚠️ La serrure « mot mémorisé » d'une archive dépend du sel SelfRecover de l'époque, que le niveau 3 remplace. L'intégrateur le conserve — dans le coffre neuf, par exemple — si cette serrure doit rester utilisable. Les serrures mot de passe et passphrase n'en ont pas besoin.

---

## 4. Trois modes opérationnels

Tous les déploiements n'ont pas les mêmes contraintes. SelfDataGuard propose trois modes selon le degré de zero-knowledge souhaité.

### 4.1 Mode Lite — transparent pour les piles legacy

```
- Tous les champs sont chiffrés avec data_master_key
- Le serveur déballe la clé pendant les sessions utilisateur uniquement
- Les opérations admin sont possibles uniquement quand l'utilisateur est connecté
```

**Cas d'usage** : SaaS B2B avec faible besoin admin asynchrone, applications dont l'utilisateur reste connecté en continu (extensions navigateur, apps mobile en background).

**Limite** : pas de notifications transactionnelles automatiques. Si un utilisateur passe une commande puis se déconnecte, et qu'une cron veut envoyer un rappel 24h plus tard, elle ne peut pas lire l'email.

### 4.2 Mode Hybrid — recommandé pour e-commerce

```
- Champs opérationnels (email, adresse_livraison) : encapsulés en plus avec une admin_op_key
- Champs sensibles (telephone, doc_KYC, historique_detaille) : data_master_key uniquement
- L'admin peut exécuter les opérations courantes (commandes, livraisons) sans présence utilisateur
```

**Cas d'usage** : e-commerce classique, SaaS B2C avec relations client.

**Trade-off** : compromission du serveur applicatif → exposition des champs opérationnels uniquement. Les données vraiment sensibles (KYC, fiscalité, historique médical) restent zero-knowledge même en cas de RCE.

### 4.3 Mode Full — zero-knowledge strict

```
- Aucune clé de chiffrement n'est jamais accessible au serveur
- Toute la cryptographie est exécutée dans le navigateur, par libsodium compilé en WebAssembly : WebCrypto ne fournit ni Argon2id ni XChaCha20-Poly1305
- Le serveur ne fait que stocker et servir des blobs chiffrés
```

**Cas d'usage** : santé, banque, fournisseurs d'identité, réseaux activistes, journalistes en exfiltration source.

**Trade-off** : refonte de plusieurs workflows. Plus de mails transactionnels asynchrones (notifications push à la place). Plus de support client classique (l'admin ne peut RIEN voir des données utilisateur). Recherche full-text impossible (seulement par blind index).

### 4.4 Recommandation par défaut

La majorité des sites e-commerce devraient choisir **Hybrid**. Les services à forte exigence (santé, banque, services régaliens) devraient choisir **Full** et accepter les contraintes UX.

---

## 5. Primitives cryptographiques

| Usage | Primitive | Rationale |
|-------|-----------|-----------|
| Dérivation depuis mot de passe | **Argon2id** (m=65536 KiB, t=3, p=1) | Memory-hard, résistant aux GPU et ASICs. Standard moderne (RFC 9106). ⚠️ `p=1` et non `p=4` : `sodium_crypto_pwhash` **n'expose pas** de paramètre de parallélisme — signature `length, password, salt, opslimit, memlimit, algo`. Les versions antérieures de ce tableau annonçaient un paramètre que l'API choisie ne peut pas porter |
| Dérivation depuis mot mémorisé | **Argon2id** (mêmes paramètres) | Même coût que la voie mot de passe, parce que les deux ouvrent la même clé de données et que l'ensemble ne vaut que sa porte la moins chère. Cf. §2.3 pour la mesure qui a motivé le changement |
| Dérivation depuis passphrase | **Argon2id** (mêmes paramètres), contexte `/dataguard/passphrase` | Même coût, pour la même raison. Entrée normalisée comme SelfRecover le fait avant de comparer |
| Chiffrement par enveloppe | **XChaCha20-Poly1305** | Chiffrement authentifié : ChaCha20-Poly1305 (RFC 8439) étendu à un nonce de 192 bits (draft-irtf-cfrg-xchacha). Calculé en logiciel, en temps constant, sur tout processeur. Les blobs écrits avant la 0.4.0 sont en AES-256-GCM et restent lisibles |
| Chiffrement de champs | **XChaCha20-Poly1305** avec nonce aléatoire 192 bits par champ | Idem. À 192 bits, un nonce tiré au hasard ne demande aucun compteur |
| Indexation de recherche | **HMAC-SHA256(clé = HMAC-SHA256(clé = server_blind_key, message = nom du champ), message = valeur)**, en Base64 : une clé par champ, la valeur indexée telle quelle | Permet `WHERE field_hash = HMAC(query)` sans déchiffrer. Trade-off : recherche par égalité stricte uniquement, pas full-text |
| Poivre des serrures mot de passe et mot mémorisé (0.10.0) | **HMAC-SHA256** sous un poivre de 32 octets hors de la base, sur `myself-pepper/v1` ‖ `0x00` ‖ longueur de l'usage (1 octet) ‖ usage ‖ donnée. La donnée est une pré-empreinte de 32 octets, SHA-256(`myself-pepper/v1/input` ‖ `0x00` ‖ longueur de `user_salt` (4 octets) ‖ `user_salt` ‖ secret) ; l'entrée de la serrure est la sortie en 64 hexadécimaux minuscules. Le témoin, inscrit en base, est fait des 16 premiers octets du SHA-256 de `myself-pepper/v1/check` ‖ `0x00` ‖ les HMAC, sur une même sonde de 32 octets qui porte des octets nuls et des octets hors UTF-8, de chaque usage que sert le poivre (`check`, les deux serrures, leurs deux couches), mis bout à bout dans cet ordre : une source qui répond deux usages à l'identique est refusée, et une source juste sous un usage et fausse sous un autre donne un autre témoin | La base seule n'ouvre aucune serrure poivrée : chaque candidat demande un HMAC sous le poivre. Un usage par serrure (`selfdataguard/wrap-pwd`, `selfdataguard/wrap-recov`) et par couche, préfixé de sa longueur. Le sel du compte lie l'entrée à son compte : calculée pour l'un, elle n'ouvre rien d'un autre. La passphrase n'est pas poivrée : c'est la serrure qui survit à la perte du poivre. Vecteurs tenus égaux avec une seconde implémentation (`src/Pepper/vecteurs-poivre.json`) |
| Formes d'une serrure poivrée (0.10.0) | **Couche** : XChaCha20-Poly1305 sous la clé de couche — l'HMAC de l'usage de couche sur la pré-empreinte du sel seul, sans secret de l'utilisateur —, sur l'enveloppe de la 0.9.x, AAD liée au compte et à la serrure. **Native** : la même couche sur `SDG4.p1:` ‖ témoin ‖ une enveloppe scellée sous Argon2id de l'entrée de la serrure, au sel et au profil de la serrure sans poivre, AAD liée au témoin | La couche se pose et se retire sans aucun secret d'utilisateur : c'est la montée, et le retour à la 0.9.x. La forme native met le poivre dans l'Argon2id ; elle s'écrit une fois la montée déclarée close (`PepperForms::LayeredOnly`), par les gestes qui tiennent le secret. Les deux restent un blob v3 que la 0.9.x relit : un retour ferme les serrures poivrées, jamais la ligne. L'ouverture dérive un seul Argon2id quelle que soit la forme, et demande à la source les deux mêmes calculs — l'entrée, puis la clé de couche — même pour une serrure absente ou un compte inconnu : ni le temps ni une source distante ne disent la forme ou la présence de la serrure. Sans le poivre qui l'a posée — un poivre perdu, remplacé —, une couche se distingue encore d'une enveloppe nue, à sa longueur : une enveloppe nue ne tient que la clé maîtresse, une couche tient une enveloppe entière. Ouverte, une couche qui ne se pèle pas sous ce poivre répond comme un secret faux, une fois la dérivation payée, et le frein compte un refus |

**Pas de PBKDF2** : Argon2id est plus robuste face aux GPU. PBKDF2 reste acceptable pour l'interopérabilité avec des piles très anciennes mais déconseillé pour de nouveaux déploiements.

**Pas de scrypt** : Argon2id couvre les mêmes propriétés et est aujourd'hui le standard recommandé par l'OWASP, la BSI, l'ANSSI (recommandations 2023+).

---

## 6. Modèle de menace

### 6.1 Adversaires couverts

| Adversaire | Capacité | Résultat avec SelfDataGuard |
|------------|----------|------------------------------|
| Attaquant remote sans accès serveur | Voir le trafic, soumettre requêtes API | Aucun accès aux données (TLS + auth) |
| Attaquant ayant exfiltré la base (dump SQL, backup volé) | Lire la totalité des tables en clair sur disque | Valeurs chiffrées, à bruteforcer utilisateur par utilisateur. Lisibles sans clé : noms des champs, dates de modification, longueur des valeurs (aucun remplissage), comptes qui partagent une valeur indexée |
| Base volée sans le poivre (0.10.0) | Lire toutes les tables, sans le fichier du poivre ni la machine qui le tient en mode distant | Les serrures du mot de passe et du mot mémorisé ne s'essaient pas : chaque candidat demande un HMAC sous le poivre. Reste la passphrase, sans poivre : tirée par SelfRecover, environ 77,5 bits ; choisie, ce que vaut un mot de passe. Une copie prise avant la passe de l'exploitant porte les serrures sans poivre. Un poivre écrit à la main, et non tiré par `bin/pepper.php new`, se force avec la base seule (§8.1) |
| Insider DBA | Accès lecture à la base, pas au serveur applicatif | Idem |
| Attaquant avec RCE sur le serveur | Lecture de la mémoire et du disque applicatif | Mode Lite : les coffres des sessions ouvertes pendant la compromission, dont les clés restent valables ensuite (elles ne tournent pas) ; avec la clé du blind index, les valeurs indexées qui s'énumèrent, pour tous les comptes. Le poivre n'y change rien : le processus qui sert lit son fichier, ou interroge la machine qui le tient. Mode Hybrid : champs opérationnels exposés. Mode Full : rien |
| Compromission d'un compte utilisateur (phishing endpoint) | Capture du password de cet utilisateur | Données de ce seul utilisateur exposées. Pas de fan-out |
| Vol du papier de passphrase | La passphrase de niveau 1 d'un utilisateur | Le compte et les données de cet utilisateur, hors ligne aussi avec un dump, jusqu'à la première utilisation légitime de la passphrase, qui la remplace des deux côtés ; au-delà, avec une copie de la base prise avant ce remplacement, puisque la clé maîtresse ne change pas (§8.1) |
| Fuite d'un ancien secret avant un niveau 3 | Une serrure de l'archive | Aucune donnée par le service : l'archive ne s'ouvre que depuis une session sur le coffre actuel. Depuis la 0.10.0, ce secret s'oppose, sans session, à chaque lecture du séquestre de l'archive, et l'épingle à son gardien (§3.5) : il bloque, il ne lit rien. Avec un dump, l'archive s'ouvre hors ligne par cette serrure — par celle du mot de passe ou du mot mémorisé, avec le poivre aussi une fois la passe de l'exploitant faite |
| Coercition d'un admin | Force l'admin à fournir ses clés | Mode Lite : aucune clé admin sur les coffres privés. Le séquestre a une clé admin permanente : qui contraint le détenteur de sa passphrase obtient le compartiment de séquestre de chaque compte qui en a un — sous un gardien, seulement ce que le gardien remet, chaque remise inscrite et montrée au titulaire. Mode Hybrid : champs opérationnels seulement. Mode Full : rien (l'admin n'a pas de clé) |
| Administrateur seul, avec la base | La clé admin scellée, sa passphrase, l'écriture en base | Sans gardien : le séquestre de chaque compte, hors de la bibliothèque, sans trace. Sous un gardien : aucun séquestre qui lui est scellé, sinon par une remise du gardien, qui attend le délai, est inscrite et vue par le titulaire — une lecture sous un dossier qu'il ouvre lui-même comprise |
| Écriture en base | Modifier, recopier ou remettre des lignes | Le contenu du séquestre n'est pas authentifié contre lui : avec la clé publique admin, stockée en clair, il scelle un compartiment neuf pour un compte et le remplit, et la cérémonie montre ce qu'il a écrit. Le scellé administrateur nommant son compte (0.6.0) n'arrête que la recopie à l'identique d'un compte vers un autre. Effacer le réglage de la clé d'administration ne la fait plus choisir par le dépôt suivant (0.10.0) : tout dépôt est refusé jusqu'à ce que l'exploitant en adopte une, en la prouvant. Une ligne de coffre remise d'une copie rouvre avec les secrets qu'elle portait ; une fois la montée du poivre close, une ligne sans poivre est refusée |
| Copie ancienne de la base et secret remplacé depuis | Lire une sauvegarde ou un dump d'une autre époque ; un secret que le coffre portait alors — une passphrase consommée, un mot de passe changé | La clé maîtresse du coffre, qui ne change jamais : les champs de la copie, et ceux de toute lecture plus récente de la base, hors ligne et sans rien écrire. Le poivre couvre le mot de passe et le mot mémorisé d'une copie prise après la passe de l'exploitant, pas sa passphrase. Limite, §8.1 |

### 6.2 Adversaires hors-périmètre

Conformément aux bonnes pratiques recommandées par l'ANSSI en matière de transparence, SelfDataGuard déclare explicitement :

- **Compromission du poste utilisateur** (keylogger, info-stealer, RAT) : HORS PÉRIMÈTRE. Si l'utilisateur entre son password et son mot mémorisé sur une machine compromise, ses données de ce site sont exposées. Recommandation : Tails / Qubes pour les usages à forte exigence.
- **Compromission du navigateur** (extension malveillante, exploit 0-day) : HORS PÉRIMÈTRE en mode Full également. Les opérations crypto WebCrypto sont aussi sûres que le navigateur.
- **Cryptanalyse théorique de SHA-256, XChaCha20-Poly1305, AES-256-GCM, Argon2id** : HORS PÉRIMÈTRE. Migration cryptographique conforme aux recommandations ANSSI / NIST quand les algorithmes seront déclarés faibles.
- **Bruteforce d'un mot de passe faible** : HORS PÉRIMÈTRE. La lib doit imposer une politique de mot de passe minimale. Sans politique, le facteur le plus faible domine.
- **Déni de service** : HORS PÉRIMÈTRE. SelfDataGuard ne traite pas la disponibilité, seulement la confidentialité.

---

## 7. Règles de déploiement obligatoires

Pour qu'un déploiement SelfDataGuard apporte effectivement les garanties listées, il doit respecter :

1. **Politique de mot de passe** : minimum 12 octets, **appliqué par la lib** (`UserVault::PASSWORD_MIN_LEN`). Le refus par listes de breach reste à la charge de l'intégrateur — la lib n'embarque aucune liste et ne prétend plus le faire
2. **Politique de mot mémorisé** : la bibliothèque ne scelle le mot mémorisé que sous la forme de
   l'empreinte que SelfRecover dérive, 64 hexadécimaux minuscules (0.10.0). Le mot lui-même, ou
   l'empreinte en majuscules, qui scellerait une autre clé, est refusé au scellement — `register()`,
   `setLock()`, `setLockWhileFrozen()`, `reEnroll()` —, jamais à l'ouverture : un coffre scellé ainsi
   avant la 0.10.0 s'ouvre encore, sous la seule graphie qui l'a scellé. La bibliothèque exige cette forme, pas une longueur du mot : la
   forme ne dit rien du mot qui est dessous, et son plancher, longueur comme entropie, reste **à la charge
   de l'intégrateur** — la bibliothèque ne le mesure pas et ne prétend pas le faire. Elle a durci le coût par essai (Argon2id depuis 0.3.0) et mis le
   poivre devant (règle 17). Un intégrateur qui branche `loginWithMemorized()` sur un mot choisi par
   l'utilisateur doit savoir que `wrap_recov` s'attaque alors hors ligne, sans compteur, sur ce seul
   secret, par qui tient la base et le poivre. Cf. §2.3, question ouverte
3. **TLS obligatoire** : aucune dégradation HTTP autorisée (HSTS strict)
4. **Sessions courtes** : en Lite, le seul mode écrit, la bibliothèque ne garde la `data_master_key` que le temps de l'objet qui l'a ouverte (`UnlockedVault` s'efface à sa destruction et refuse d'être sérialisé). Une application qui la conserve d'une requête à l'autre fixe elle-même la durée et la purge après inactivité. Visé : 15 min pour Hybrid, 5 min pour Full
5. **Pas de logging sensible** : `password_key`, `recov_key`, `phrase_key`, `data_master_key` ne doivent jamais apparaître dans les logs (même en niveau debug)
6. **Audit des accès admin** : en mode Hybrid, chaque accès aux champs opérationnels par l'admin doit être logué (sans la donnée elle-même)
7. **Mise à jour régulière** : suivre les recommandations Argon2id pour ajuster `m` et `t` à mesure que le hardware progresse (`p` est fixé à 1, cf. §5). Depuis la 0.6.0, le profil est enregistré avec chaque coffre, avec chaque archive et avec la clé admin scellée : changer les constantes ne ferme aucun coffre, aucune archive ni aucune clé admin, un coffre garde son profil à chaque re-scellement, et un coffre neuf prend le profil courant. Relever le profil d'un coffre existant demande ses secrets ; la bibliothèque n'en fournit pas l'outil. Ce qu'un intégrateur dérive lui-même par `Primitives::deriveFromPassword()` ou `deriveFromMemorized()` n'enregistre pas de profil, et cesse de s'ouvrir quand les constantes changent. Aucune dérivation ne court sous un profil enregistré hors de `Primitives::PROFILE_FLOOR_*` (le plus bas jamais écrit) et de `PROFILE_CEILING_*` (quatre fois l'actuel), et le profil d'un coffre est scellé sous une clé serveur, avec ses enveloppes : changé dans la base, l'un ou l'autre se signale comme une altération avant toute dérivation, et `repairProfile()` remet celui que le sceau garantit. libsodium réserve sa mémoire hors du `memory_limit` de PHP : dimensionne l'hôte pour le plafond, par dérivation simultanée
8. **Re-scellement à chaque changement de secret** : `recover()` aux niveaux 1 et 2, **après** l'acceptation de SelfRecover et jamais avant ; le rattrapage après un niveau 2 par appareil, par `recover()`, et `openArchive()` derrière le frein de la façade, comme la connexion (règle 18) ; `reEnroll()` au niveau 3, avec la génération lue juste avant — après une `StaleVaultException`, la relire avant de recommencer : le compte détient peut-être déjà le coffre voulu ; `setLock()` quand le service change le mot de passe ou renouvelle le mot mémorisé hors récupération ; sur un coffre gelé, `setLockWhileFrozen()`, depuis le mot mémorisé
9. **Un compte, une graphie** : `userId` est comparé octet pour octet — il entre dans l'AAD de chaque enveloppe et sert de clé en base. Un service dont les comptes ignorent la casse ramène le nom à celui du compte avant chaque appel, sinon un coffre créé sous une graphie échappe aux re-scellements appelés sous l'autre
10. **Ancre du journal de séquestre** : un témoin de tête sort la tête `seq:hmac` de la machine à chaque cérémonie, et rend la dernière qu'il a prise ; la cérémonie refuse un journal coupé ou réécrit depuis. Une fois une tête prise, un témoin ne répond jamais qu'il n'en tient aucune — la cérémonie refuse celui qui le fait, quel que soit le témoin dont le journal montre qu'il en a pris une —, et il refuse une tête qui n'avance pas. Sa réserve vit hors de la machine, en ajout seul, et ne se restaure jamais d'une sauvegarde. Un témoin neuf, ou qui a perdu sa réserve, est amorcé par l'exploitant (`seed-witness --ancre`) : une fois le journal trouvé porteur de l'ancre notée ailleurs, le témoin prend sa tête, et l'acte est journalisé. Vérifier à la main avec `--ancre`. Sans ancre, une troncature de la fin du journal passe la vérification. Un secret de journal neuf ouvre un journal neuf : sous lui, l'ancien se rompt à sa première ligne. L'ancien se vérifie une dernière fois contre son ancre et se garde ; le nouveau part d'un fichier neuf, la réserve du témoin vidée — un journal sans intention accepte un témoin qui n'en tient aucune. Un journal qui tourne (`rotateAfter`, 0.10.0) archive son fichier sans rien effacer ni renuméroter, et ne redonne jamais un numéro ; chacun de ses écrivains reçoit la même valeur, et l'exploitant garde chaque archive depuis celle qui porte la dernière tête du témoin — la cérémonie remonte jusqu'à elle, et une ancre prise juste avant une rotation s'y relit ; `verify-log` juge la tête du témoin par son numéro et son HMAC, nomme l'archive qui la porte, et sort en 1 quand plus aucun fichier ne porte cette tête ou qu'il la porte sous un autre HMAC ; sans `--ancre`, il dit une rétention sous cette tête et sort en 0. L'exploitant garde aussi l'archive de l'ancre notée : `verify-log --ancre` sur une ancre dont l'archive a été retirée sort en 1. Chaque fichier s'ouvre par une entrée qui dit si un témoin a pris une tête avant lui : la garde contre le témoin qui a perdu sa réserve survit à une rétention
11. **Un stockage conforme** : une implémentation de `StorageInterface` à soi passe `bin/storage-conformance.php` avant de servir. Un stockage peut respecter chaque signature, recevoir la génération du coffre sans la comparer, et l'écriture atterrit dans un coffre dont la clé ne la lit pas
12. **Des profils scellés** : après la montée d'une base en 0.7.0, et avant de servir, l'exploitant lance `sealProfile()` une fois pour chaque compte. D'ici là, un coffre écrit plus tôt ne s'ouvre pour personne
13. **N'indexer qu'une valeur que le compte détient** : indexer une valeur — une adresse, un numéro — une fois que le compte a prouvé qu'il la détient. Qui l'indexe le premier la garde, et le second compte apprend qu'elle est prise
14. **Écrire par la façade** : toute écriture d'une ligne de coffre passe par la façade (`setLock()`, `removeLock()`, `recover()`, `reEnroll()`), qui scelle ce qu'elle écrit. Une ligne écrite à côté — par `UserVault` et le stockage — est refusée comme une altération, et seule une sauvegarde la restaure
15. **Une source de tickets** : un déploiement couplé à SelfRecover donne à la façade une source `RecoveryTickets` (§3.5). Sans elle, `reEnroll()`, `reinstateArchive()`, `freeze()` et `unfreeze()` ne demandent aucun ticket : un `reEnroll()` sur la génération que rend `generationOf()` passe autant de fois qu'on l'appelle, sans récupération derrière
16. **Un gardien hors de la machine qui sert** : un déploiement qui veut que son administrateur n'ouvre pas seul le séquestre fait tourner un `EscrowKeeper` dont la réserve vit ailleurs, en ajout seul, jamais restaurée d'une sauvegarde, et que tient quelqu'un d'autre que l'administrateur. Il l'éprouve par `bin/keeper-conformance.php` — certains cas prouvent une borne, pas le devoir : douze objections sur un séquestre, une objection tenue après cinquante autres dossiers, soixante-quatre remises attestées, relues trente et un jours plus tard —, le donne à chaque façade et à la cérémonie, puis lance `seal-to-keeper`, qui inscrit son intention au journal avant d'écrire pour chaque compte. La bibliothèque refuse un autre gardien que celui que la base a inscrit, dans la façade comme dans la cérémonie. Pour le remplacer, l'exploitant appelle `SelfDataGuard::changeKeeper()` et donne l'ancien gardien à chaque façade et à la cérémonie dès lors — la base le garde inscrit : elles lisent par lui, chaque dépôt y retire le séquestre, un dépôt sans lui est refusé, et un gardien remplacé n'est jamais repris. La façade ne reçoit comme anciens que des gardiens remplacés : chaque dépôt les inscrit au registre, et `changeKeeper()` refuse de prendre comme nouveau gardien un gardien qui a pris des retraits — y compris un gardien donné comme ancien sans avoir été remplacé, hors la course décrite au §8.1. Une seule façade qui reçoit un gardien comme ancien l'inscrit pour toutes : les dépôts des façades qui ne le reçoivent pas sont refusés jusqu'à `forgetFormerKeeper()` — rien n'a jamais été scellé à un gardien donné par erreur, l'oublier ne coûte rien, mais, oublié, il ne pourra plus jamais devenir le gardien — un oubli qui croise le changement qui le promeut est vu par l'un des deux actes (§8.1). Un ancien gardien disparu pour de bon sort du registre par `SelfDataGuard::forgetFormerKeeper()`, et l'exploitant cesse de le donner aux façades et à la cérémonie — sans quoi chaque dépôt le sollicite encore, et la cérémonie refuse toute lecture ; ce qui lui reste scellé ne se lit plus alors par la cérémonie. Un gardien que l'administrateur tient lui-même ne protège rien
17. **Le poivre, et sa copie hors du serveur** (0.10.0) : la façade exige une source de poivre (`PepperSource`) et la forme de ses serrures (`PepperForms`). En mode local, le fichier est tiré par `bin/pepper.php new` — 32 octets aléatoires, mode 0600, jamais écrasé —, vit hors de la base et hors de la racine que sert le serveur web, et s'en garde une copie hors du serveur : perdu sans copie, il ferme chaque serrure qu'il couvrait, et `bin/pepper.php replace` en inscrit un neuf sans réécrire aucune ligne — le titulaire de chacune rouvre par sa passphrase ; ce geste répond à une perte, pas à une fuite (§8.1). En mode distant, une autre machine le tient et ne rend que des calculs (`RemotePepperSource`), contrôlée dès sa première utilisation, sous chaque usage, et éprouvée avant de servir par `bin/pepper-conformance.php`, qui rejoue les vecteurs usage par usage ; indisponible, aucune serrure qu'il couvre ne se replie sur une forme sans lui (`PepperUnavailableException`). La première façade ouverte sur une base vide inscrit le témoin du poivre que lui donne sa source, juste ou non (§8.1) ; une façade qui en reçoit un autre est refusée, et une base qui tient des coffres sans témoin refuse toute façade jusqu'à la passe de l'exploitant. Une installation neuve part en `PepperForms::LayeredOnly`. Une base 0.9.x monte en quatre temps : les façades en `AcceptBare` ; `bin/pepper.php adopt`, avant qu'une façade 0.10.0 serve la base et pendant que rien d'autre n'y écrit, pose la couche sur chaque serrure du mot de passe et du mot mémorisé, coffres vivants et archives, sans aucun secret d'utilisateur, et saute en les nommant les coffres gelés, à reprendre après la clôture ; `status` jusqu'à ce que plus rien ne soit nu ; puis `LayeredOnly`, une valeur de configuration, que la façade ne lit jamais en base. La première façade sous elle dont le poivre est contrôlé y inscrit la fin de la montée, une fois que la dernière passe n'a rien laissé — ni coffre gelé, ni ligne refusée ou illisible — et qu'aucune passe inverse n'a tourné depuis. Dès lors, la passe nomme une serrure nue — une ligne remise d'une copie — sans rien poser dessus ; lancée sous `DATAGUARD_PEPPER_FORMS=layered-only`, la valeur que reçoivent les façades, elle tient la montée pour close même si la base n'en garde plus l'inscription. Avant que cette fin soit inscrite, `bin/pepper.php unlayer` retire les couches pour un retour à la 0.9.x ; tant qu'il n'a pas tourné, la 0.9.x n'ouvre aucune serrure couverte — le bon mot y reçoit « mauvais mot » —, et l'hôte ferme sa route de récupération tant qu'il la sert. Après cette fin, aucun retour à la 0.9.x n'ouvre une serrure native
18. **Un frein** (0.10.0) : la façade exige un `Throttle`. À chaque porte où un secret venu de l'extérieur coûte un Argon2id — `loginWithPassword()`, `loginWithMemorized()`, `recover()`, `openArchive()`, `setLockWhileFrozen()`, `openForObjection()`, `pinArchiveEscrow()` —, elle le consulte avant de rien lire, puis lui dit ce que le secret a donné. Elle ne compte rien elle-même : le frein est à l'hôte, rangé sous ce qu'il distingue et que la façade ne voit pas — l'adresse, la session —, jamais sous le seul identifiant, qui laisserait quiconque connaît le nom enfermer son titulaire. Un hôte qui freine avant l'appel, ou pas du tout, le dit en donnant `NoThrottle`. Un compte inconnu coûte la dérivation d'un secret faux ; seule l'exception le distingue, et l'hôte répond pareil à `VaultNotFoundException` et à `WrongSecretException`
19. **La clé d'administration, inscrite par l'exploitant avant tout dépôt** (0.10.0) : `adopt-admin` (`SelfDataGuard::adoptEscrowAdmin()`) inscrit la clé publique dans la base après avoir prouvé, par la passphrase, que la clé scellée en est la moitié privée. Aucun dépôt ne l'inscrit : sur une base sans clé inscrite, ou avec une autre clé, un dépôt est refusé (`EscrowAdminException`). Chaque séquestre porte l'empreinte de sa clé, que la cérémonie compare avant la passphrase et avant tout gardien. Pour changer de détenteur, `change-admin` (`changeEscrowAdmin()`) remplace la clé inscrite, puis `reseal-admin` re-scelle à la nouvelle chaque séquestre que l'ancienne ouvre seule, et rend ce qu'il laisse ; il inscrit son intention au journal avant d'écrire pour chaque compte, et une passe interrompue se déclare interrompue ; l'ancienne clé se garde tant que la passe laisse quelque chose
20. **Un témoin de tête conforme** (0.10.0) : avant de servir, une implémentation de `HeadWitness` passe `bin/witness-conformance.php`, qui joue ses trois devoirs : sa réserve ne prend une tête que de qui tient la clé de l'instance, rien ne la remet à zéro, et la tête qu'il rend ne recule jamais — y compris quand le `seq` change de nombre de chiffres, et après quarante têtes et 1 000 rejeux d'une tête ancienne ; une réserve qui ne garde que ses dernières lignes, plus de 1 000, passe ce cas tout en enfreignant le troisième devoir : c'est au déploiement de montrer qu'il garde chaque ligne, ou la plus haute tête à part.  Une réserve qui prend une tête de quiconque peut y écrire laisse une seule tête forgée fermer toutes les cérémonies. La suite fait à la réserve ce que fait le faussaire que fournit le déploiement : un faussaire qui en fait moins que la machine qui sert la fait passer pour rien

Le non-respect d'une de ces règles dégrade significativement les garanties. La bibliothèque de référence applique la règle 1 et la forme de la règle 2, refuse d'ouvrir un coffre que la règle 12 n'a pas scellé ou une ligne que la règle 14 n'a pas écrite, refuse sans leur ticket les quatre gestes de la règle 15 quand elle a reçu une source, refuse une façade sans le gardien que la base a inscrit (règle 16), refuse une façade sans le poivre que la base a inscrit (règle 17), exige un frein sans en compter aucun (règle 18), refuse un dépôt sans la clé d'administration inscrite (règle 19), et applique la règle 5 pour ses propres traces d'exception, fermetures passées en argument comprises (`#[\SensitiveParameter]`, à partir de PHP 8.2 : sous 8.1, que la bibliothèque prend en charge, l'attribut est ignoré, et seul `zend.exception_ignore_args` retire les arguments des traces) ; pour la règle 7, elle enregistre le profil de chaque coffre, mais le choisir et le relever reste à l'intégrateur. Les autres règles relèvent de l'intégrateur et de la configuration de déploiement.

---

## 8. Limites et travaux futurs

### 8.1 Limites connues

- **Recherche full-text** sur les champs chiffrés : impossible sans techniques avancées (chiffrement homomorphe partiel, secure indexes type CipherSweet)
- **Notifications transactionnelles asynchrones** : nécessitent l'admin_op_key (mode Hybrid) ou un re-design vers push (mode Full)
- **Migration de schéma** : si on ajoute un champ chiffré à un compte existant, il faut le populer pendant une session active de l'utilisateur
- **Le séquestre contre l'administrateur seul** : sans gardien, la cérémonie tient tous les autres dehors et garde une trace, mais qui détient le fichier de clé admin scellée et sa passphrase ouvre `wrap_admin` hors de la bibliothèque, sans journal. Sous un gardien (0.9.0), il ne l'ouvre plus, et il reste ceci :
  - il choisit le gardien, et un gardien qu'il tient ne protège rien — son empreinte est dans chaque `wrap_user`, et `escrowReads()` la montre ;
  - une lecture sous un dossier qu'il ouvre lui-même reste possible, inscrite par le gardien et vue par le titulaire ;
  - un séquestre scellé avant reste lisible par lui seul jusqu'à la passe de l'exploitant, et une copie de la base prise avant, jusqu'au prochain dépôt du titulaire ;
  - qui joint le gardien avec ce que la base donne à lire se voit remettre, une fois l'échéance passée et de nouveau jusqu'à l'expiration de l'annonce, la boîte annoncée, que la clé admin ouvre hors de la cérémonie et de son journal — le délai et l'objection tiennent, et le titulaire voit chaque remise et sa boîte ;
  - sous `OpenWithConsent`, c'est la cérémonie de la bibliothèque qui lit l'accord dans l'attestation du gardien, lequel ne distingue pas les lectures qui en demandent un : un code modifié sur la machine qui sert passe outre, et la lecture reste alors tenue au délai et à l'objection, et vue du titulaire. Contre qui écrit la base seulement, l'accord ne se fabrique pas ;
  - qui écrit la base peut encore supprimer une ligne de séquestre, en remettre une ancienne ou la réécrire, et le titulaire voit son séquestre disparaître ou changer ; ce que les gardiens ont remis et tiennent annoncé pour l'escrowId que la session calcule reste sous les yeux du titulaire (`escrow-replaced`) ; une ligne qui n'ouvre pas ses champs arrête tout dépôt et toute lecture de ceux-ci jusqu'à ce que la ligne qui les a écrits soit remise : la bibliothèque ne les efface pas, ils restent sous sa clé ; si un champ seul a été réécrit, remettre ce champ — pas la ligne — les rouvre, et la vue reste établie : seule la lecture des champs refuse ;
  - une révision réécrite juste sous le plus grand entier se lit encore ; toute écriture suivante sur la ligne la porte au plus grand entier, et la ligne se lit alors comme réécrite ;
  - qui écrit la base peut aussi faire refuser au coffre toute session (`VaultTamperedException`). Depuis la 0.10.0, un profil réécrit ou un sceau retiré ne ferment plus l'objection : `openForObjection()` rend la clé d'objection depuis un secret du titulaire, hors du sceau. La ferme encore ce qui empêche toute serrure de s'ouvrir : une enveloppe réécrite ferme sa serrure, et toutes réécrites, le coffre ; la seule colonne `user_salt` réécrite ferme les trois serrures ; la ligne supprimée, ou sa révision réécrite (ci-dessous), aussi. Le titulaire ne s'oppose alors à rien, et à l'échéance une lecture annoncée passe ; l'exploitant répare le coffre — `repairProfile()`, ou la ligne remise d'une sauvegarde —, et le titulaire voit à l'ouverture suivante ce que le gardien a remis : la réserve du gardien l'a inscrit ;
  - contre le contrat, une façade peut recevoir comme ancien le gardien à venir, ce qui ouvre une course : son dépôt l'inscrit au registre des anciens pendant que `changeKeeper()` le promeut. Un dépôt qui lit le registre une fois le changement commencé est refusé, sans rien écrire. Celui qui l'a lu avant inscrit le nouveau gardien parmi les anciens — puis il est refusé s'il voit le changement avant de retirer, ou laisse le séquestre retiré du nouveau gardien s'il ne le voit pas à temps —, et tout dépôt est alors refusé (`keeper-mismatch`). La sortie est un second changement, vers un gardien que la base n'a jamais eu : le prochain dépôt de chaque compte, celui qui a couru compris, retire le séquestre chez les anciens et le scelle au nouveau. `forgetFormerKeeper()` n'en sort pas : il refuse le gardien de la base. Si l'exploitant oublie le gardien à venir pendant que le changement s'écrit, les deux actes ne passent plus ensemble (0.10.0) : chacun relit, après son écriture, ce que l'autre écrit. Quand le changement voit l'oubli, il défait ses écritures, et l'ancien gardien reste celui de la base. Quand seul l'oubli voit le changement, il est refusé et le dit, mais ne défait pas son écriture : le gardien à venir finit gardien de la base, inscrit parmi les oubliés et toujours parmi les anciens ; la sortie que nomme le refus est un changement vers un gardien que la base n'a jamais eu, puis l'oubli relancé ;
  - la ligne du coffre a sa propre révision, lue depuis la 0.10.0 comme celle du séquestre : réécrite en texte, en BLOB, en réel ou au plus grand entier, elle est refusée à la lecture, qui la nomme, et le coffre refuse toute ouverture, objection comprise, jusqu'à ce que l'exploitant la répare ; juste sous le plus grand entier, elle se lit encore, l'écriture suivante passe et la porte au plus grand entier, et la ligne est dès lors refusée de même. Qui écrit la base peut déjà faire refuser au coffre toute session ;
  - une ligne écrite par une version plus récente de la bibliothèque se lit comme une ligne réécrite (`escrow-replaced`) ; sa cause, que rend `getPrevious()`, dit de mettre à jour ;
  - tant que le gardien n'a reçu, pour un escrowId, aucune boîte qui porte une clé d'objection, il en accepte sans : qui lit la base peut faire annoncer une lecture, avec une telle boîte, sous un escrowId qu'il y trouve ; le titulaire voit l'annonce et peut s'y opposer ;
  - une boîte scellée par la passe de l'exploitant ne porte pas de clé d'objection et garde l'escrowId que la passe a tiré : personne ne s'oppose à ses lectures, et elles restent hors de la vue du titulaire. Le prochain dépôt du titulaire — pour une archive, son épinglage (0.10.0) — scelle une boîte qu'il voit et à laquelle il s'oppose ; la boîte de la passe reste dans toute copie de la base prise avant, et une lecture annoncée sur elle n'est, après l'épinglage comme avant, ni montrée au titulaire ni opposable : le gardien est interrogé sur l'escrowId que le titulaire calcule, pas sur celui de la passe ;
  - le séquestre d'une archive ne change jamais de clé et n'est jamais retiré du côté de son titulaire : son épinglage (`pinArchiveEscrow()`, 0.10.0) garde la clé de séquestre, et ne vaut que pour un séquestre qu'aucun gardien n'épingle. Une copie prise avant la passe l'ouvre donc tant qu'il reste une archive, et un ancien gardien remet encore une archive qui lui est scellée ;
  - un ancien gardien reste inscrit dans la base jusqu'à ce que l'exploitant l'oublie (`forgetFormerKeeper()`) : chaque dépôt lui retire de nouveau le séquestre, et tout dépôt est refusé tant qu'il n'est pas donné ou ne répond pas ; un dépôt qui échoue après les retraits — un ancien qui refuse, une écriture qui échoue, des dépôts concurrents qui épuisent les reprises (`StaleEscrowException`) — laisse le séquestre retiré des anciens qui ont pris le retrait, et la vue dit `retired` jusqu'à ce qu'un dépôt passe ; un ancien gardien qui ne répond pas laisse la vue non établie — elle le nomme dans `unanswered`, avec ce qu'attestent les autres — et l'objection atteint les autres ; la vue interroge chaque gardien à chaque ouverture d'un coffre : N anciens font N + 1 attestations, et un gardien lent ralentit chaque ouverture ;
  - un gardien oublié qui vit encore remet ce qui lui reste scellé, hors de la vue du titulaire, comme un gardien remplacé sans `changeKeeper()` : n'oublier qu'un gardien disparu pour de bon ;
  - une base remise d'avant un changement de gardien reprend un gardien dont les séquestres ont été retirés : la vue dit `retired`, les dépôts passent et restent hors de portée de la cérémonie jusqu'à ce que l'exploitant change pour un gardien que la base n'a jamais eu ;
  - un gardien remplacé sans `changeKeeper()`, et non donné aux façades, remet encore ce qu'il tient, hors de la vue du titulaire ;
  - qui tient la clé maîtresse peut s'opposer à toute lecture du séquestre et le retirer de tout gardien — celui de la façade compris, qui ne le remet alors plus jusqu'à ce que le déploiement change de gardien —, jamais le lire par le gardien ; un secret du coffre ou de l'archive, ancien compris, suffit pour s'opposer sans session (`openForObjection()`), pas pour retirer ;
  - le contrat exige que chaque appel du gardien soit atomique face aux autres ; la suite de conformité, qui joue un appelant à la fois, ne l'éprouve pas ;
  - une clé obtenue par une remise ouvre encore ce pour quoi elle a été remise ;
  - la porte d'opposition (`openForObjection()`, `pinArchiveEscrow()`) tourne sur la machine qui sert : elle vaut contre qui écrit la base, elle ne protège rien contre qui tient le code servi ;
  - qui tient un secret du coffre ou de l'archive, ancien compris, s'oppose à chacune de leurs lectures et épingle le séquestre d'une archive : une objection bloque, elle ne lit rien, et l'épinglage ne lui donne rien que l'objection ne donnait déjà ;
  - après un niveau 3 où le titulaire n'a plus aucun secret, il n'épingle rien et ne s'oppose à rien : la lecture du séquestre de son archive n'est tenue que par le délai et l'arbitre ;
  - `escrowReads()` lu par une clé d'objection peut dire `reseal` vrai, alors que `sealEscrowToKeeper()` demande une session sur le coffre vivant ;
  - la comparaison (`compare`, 0.10.0) réduit ce que voit un conducteur honnête de la cérémonie ; elle n'arrête pas qui tient la clé d'administration, qui ouvre la boîte hors de l'outil, et la clé du compartiment est dans le processus une fois la boîte ouverte. Un constat court se devine par une suite de comparaisons. Sous un gardien, chaque comparaison d'un dossier X s'annonce sous X#cmp-n et attend son propre délai, et le titulaire la voit et s'y oppose ; elle ne répond que si le gardien atteste sa remise comme la seule de son annonce (`comparison-raced` sinon). Une objection à X lui-même, possible une fois X annoncé, arrête chacune de ses comparaisons (`objected`) ; tant que X n'a pas été annoncé, le titulaire s'oppose à chaque X#cmp-n. Sans gardien, seul l'arbitre les retient. `case-and-spaces` ne replie ni les accents, ni les tirets, ni les formats de date : un « ne concorde pas » n'accuse personne ;
  - un séquestre écrit avant la 0.10.0 ne porte pas l'étiquette de sa clé d'administration : la cérémonie ne compare pas la clé avant le gardien, et une mauvaise clé y consomme une remise, que le titulaire voit ;
  - sur une base dont le réglage de la clé d'administration a été effacé, la clé que l'exploitant adopte devient celle des dépôts suivants ; les séquestres d'avant gardent celle que nomme leur étiquette ;
  - changer de clé d'administration sert un changement de détenteur et ne répare aucune fuite : une copie de la base prise avant s'ouvre avec l'ancienne. `reseal-admin` laisse sous l'ancienne clé chaque séquestre scellé à un gardien, jusqu'au prochain dépôt de son titulaire — une archive scellée à un gardien n'en a pas, et y reste.
- **Les archives écrites avant la 0.7.0** n'ont pas de sceau de profil : elles s'ouvrent sous le profil qu'elles ont enregistré, que rien ne garantit. Une archive dont le profil a été changé dans la base échoue comme un secret faux, et l'exploitant y essaie les profils publiés.
- **La clé du blind index tient chaque sceau et chaque index** : la base garde un témoin de sa clé, et une façade qui en apporte une autre est refusée, et le refus le dit. Une base vide garde la clé de la première façade ouverte sur elle ; une base qui porte déjà des coffres et n'en a gardé aucune — écrite avant la 0.7.0 — n'en garde une que lorsque l'exploitant l'adopte par `adoptBlindKey()`, en la prouvant par une recherche à laquelle la base répond ou par un sceau qui tient ; une base où aucun champ ne porte d'index n'a rien contre quoi la prouver, et l'exploitant s'en porte garant. Une base qui indexe un champ refuse cette parole, et refuse des champs partagés qui en omettent un porteur d'index partagés. Perdue, rien ne s'ouvre jusqu'à son retour : garde-la avec les sauvegardes de la base. Sa rotation n'est pas fournie — les index aveugles ne se recalculeraient qu'à partir de chaque valeur en clair. Garder le témoin est une écriture ; une base qui le tient n'est que lue, et une copie en lecture seule s'en ouvre.
- **Un sceau retiré d'un coffre dont toutes les enveloppes datent d'avant la 0.7.0** — scellé par `sealProfile()`, jamais rescellé depuis — se lit comme un coffre d'avant la 0.7.0, et `sealProfile()` scelle la ligne telle qu'elle est alors. Son prochain `setLock()` ou `recover()` rescelle ses enveloppes au format v3 — `removeLock()`, `sealProfile()` et `repairProfile()` les laissent telles quelles —, après quoi un sceau retiré se dit altération. Des enveloppes écrites par du code non publié entre la 0.6.2 et la 0.7.0 sont au format v3 sans sceau : un tel coffre est refusé comme altéré.
- **Un témoin de tête restauré d'une sauvegarde** se porte garant d'un journal coupé jusqu'à la tête qu'il tient : rien dans la bibliothèque ne distingue un témoin restauré d'un témoin fidèle. Après une restauration, l'exploitant vérifie le journal à la main contre une ancre notée ailleurs (`verify-log --ancre`) avant la cérémonie suivante.
- **Un témoin qui rend une tête que le journal ne porte pas** ferme toute cérémonie : rien ne distingue une tête forgée d'un journal coupé, et la bibliothèque ne rouvre rien. L'exploitant vérifie le journal contre l'ancre notée hors de la machine (`verify-log --ancre`), donne à la cérémonie un témoin sur une réserve neuve, et l'amorce sur cette ancre (`seed-witness`). 
- **Une seule enveloppe abîmée ferme tout le coffre** : le sceau dit que la ligne a changé, pas laquelle de ses enveloppes. Chaque serrure et le niveau 3 le refusent avant toute dérivation, jusqu'à ce que la ligne soit restaurée depuis une sauvegarde. L'objection reste ouverte par une serrure dont l'enveloppe tient (`openForObjection()`).
- **L'existence au temps de réponse** : depuis la 0.10.0, un userId inconnu coûte, derrière le frein, la dérivation d'un secret faux, au profil d'un coffre neuf et sous un sel que la façade dérive de son nom, par une clé tirée de la clé du blind index : le même à chaque essai, comme le sel d'un compte ; seule l'exception le distingue (`VaultNotFoundException`), et l'hôte y répond comme à un secret faux. Un coffre qui n'est pas encore scellé, ou dont le sceau ne tient pas, est encore refusé avant toute dérivation, et un coffre enregistré sous un autre profil que le courant répond au temps de son profil : qui connaît un nom peut apprendre si l'instance l'a scellé, pas quelles serrures il porte. `register()` dit, par son refus, qu'un nom est pris, ou qu'un nom supprimé garde des archives.
- **Une copie ancienne de la base et un secret remplacé depuis** : la clé maîtresse d'un coffre ne change jamais — chaque re-scellement enveloppe la même. Qui tient une copie de la base, d'une sauvegarde ou d'un dump de n'importe quelle époque, et un secret que le coffre portait alors — une passphrase que SelfRecover a consommée depuis, un mot de passe remplacé — déballe cette clé de la copie, hors ligne et sans rien écrire : elle ouvre les champs de la copie, et ceux de toute lecture plus récente de la base. Le poivre couvre le mot de passe et le mot mémorisé d'une copie prise après la passe de l'exploitant, pas sa passphrase, ni une copie prise avant. Remise en base, une ligne ancienne rouvre aussi par le service ; une fois la montée close, une ligne sans poivre y est refusée. La révision du coffre protège contre les écritures concurrentes, pas contre une ligne restaurée, et la 0.10.0 ne détecte aucun de ces cas. Lier les enveloppes à la révision demanderait les trois secrets à chaque écriture, et un changement de mot de passe n'a pas le mot mémorisé sous la main ; un MAC sur le jeu d'enveloppes ne résiste pas à qui restaure la ligne entière depuis une ancienne sauvegarde. La parade est une rotation de la clé maîtresse (§8.2) et, d'ici là, la garde et l'intégrité de la base et de ses sauvegardes.
- **Le poivre perdu** : sans copie, il ferme chaque serrure qu'il couvrait — la passphrase, non poivrée, est la seule qui lui survit. `bin/pepper.php replace` inscrit un poivre neuf et garde, daté, le témoin du perdu ; il ne réécrit aucune ligne, et la passe nomme une couche du poivre perdu — elle se distingue d'une enveloppe nue à sa longueur — sans rien poser dessus ; une ouverture par une telle couche répond comme un secret faux. Un coffre sans passphrase reste fermé. La bibliothèque ne fournit pas de rotation d'un poivre qui sert : le remplacer fermerait chaque serrure qu'il couvre.
- **Le poivre fuité** : `bin/pepper.php replace` répond à une perte, pas à une fuite. Il ne réécrit aucune ligne : qui tient l'ancien poivre pèle ses couches sur toute copie de la base qui les porte, celle en service comprise, et essaie hors ligne les mots de passe et les mots mémorisés qu'elles couvrent, au coût d'un Argon2id par candidat.
- **Une source de poivre fausse sur une base sans témoin** : le témoin refuse, sur toute base, une source qui répond deux usages à l'identique ; une source juste sous un usage et fausse sous un autre est refusée sur une base qui a inscrit le bon témoin. Sur une base qui n'a encore inscrit aucun témoin — vide, ou venue de la 0.9.x à sa première passe —, son témoin s'inscrit, et seul `bin/pepper-conformance.php`, joué avant de servir, la distingue. `replaceLostPepper()` inscrit de même le témoin de la source qu'on lui donne.
- **La fin de la montée est un réglage de la base** : qui écrit la base peut en retirer l'inscription. `bin/pepper.php adopt` tient la montée pour close sous `DATAGUARD_PEPPER_FORMS=layered-only` ; `unlayer` ne lit pas cette valeur, et la passe inverse tourne alors.
- **Le poivre ne couvre pas la passphrase** : tirée par SelfRecover, elle vaut environ 77,5 bits ; choisie, elle vaut un mot de passe. Sur une base volée seule, c'est la porte qui reste.
- **Un poivre écrit à la main** se force avec la base seule, au prix d'un HMAC par candidat, contre le témoin inscrit en base et contre chaque couche. Le refus d'un fichier qui tient moins de 16 octets distincts attrape une faute, pas un secret faible : seul `bin/pepper.php new` tire le poivre.
- **Le poivre et le serveur en service** : le poivre vaut contre la base volée seule, pas contre qui tient la machine qui sert — en mode local, le processus lit le fichier ; en mode distant, la machine du poivre répond à ce processus. En mode distant, elle reçoit à chaque ouverture une pré-empreinte de 32 octets, un SHA-256 du sel du compte et du secret, jamais le secret : qui tient cette machine pendant qu'un titulaire ouvre son coffre, avec la base qui donne le sel, essaie des candidats contre cette pré-empreinte au coût d'un SHA-256, sans Argon2id. La bibliothèque ne livre aucune source distante, et ce mode n'est éprouvé que par des doubles de banc.
- **Un mot mémorisé scellé hors de la forme canonique** — avant la 0.10.0, le mot lui-même ou l'empreinte en majuscules — s'ouvre encore, sous cette seule graphie, et ne prend jamais la forme native : `lockState()` le dit en couche après la fin de montée, et seul son titulaire, en reposant son mot, le convertit.
- **Le frein contourné** : `UserVault::unlock()` est public et sans état ; qui dérive par lui passe hors du frein, comme il passe hors du sceau. Un frein rangé sous le seul identifiant laisse quiconque connaît le nom enfermer son titulaire ; et `admit()` venant avant la lecture, il reçoit aussi des identifiants qui n'existent nulle part : une table rangée sous eux grandit sans borne.
- **Sous gel** : qui a oublié son mot mémorisé ne re-scelle rien jusqu'à `unfreeze()` — son mot de passe ouvre le coffre, le niveau 2 de SelfRecover ne suit pas. `setLock()` par une session reste refusé sous gel, quelle que soit la serrure qui a ouvert la session ; `recover()` aussi : il ouvre le coffre, ce que le frein compte comme une ouverture réussie, puis son écriture lève `VaultFrozenException`.
- **L'archive hors de la façade** : la règle qui ne la rouvre que depuis une session sur le coffre actuel est celle de la façade, pas une barrière : qui tient la base et un ancien secret l'ouvre hors d'elle (`loadArchive()`, `UserVault::unlock()`) — avec le poivre aussi, pour les serrures qu'il couvre.
- **Le journal d'audit qui tourne** (0.10.0) : un écrivain qui reçoit `rotateAfter` et un écrivain qui n'en reçoit pas ne s'attendent pas ; le dossier n'est pas synchronisé après une création ou un renommage, si bien qu'une panne peut emporter la première entrée d'un fichier neuf, que seule une ancre prise après elle révèle ; une rétention qui retire l'archive de la dernière tête du témoin ferme toute cérémonie (règle 10), et une rétention qui retire l'archive de l'ancre notée fait échouer `verify-log --ancre` sur cette ancre ; une rupture dans une archive ne se voit qu'à `verify-log`, l'écriture ne lisant que le fichier courant ; un journal marqué `chattr +a` ne tourne pas — le renommage est refusé, et l'écriture avec lui.
- **La lecture depuis une tête** (0.11.0) : `entriesSince()` ne borne sa lecture que sur un journal qui tourne — sur un autre, elle relit tout le fichier, comme chaque écriture — et un dépassement de `memory_limit` est une erreur fatale, pas une exception. Un écrivain qui reçoit `rotateAfter` et un écrivain qui n'en reçoit pas verrouillent deux fichiers différents, et cassent la chaîne pour de bon. Un lecteur ou un écrivain de la 0.10.0 ne prend pas la porte, pas plus qu'un lecteur qui ne peut pas ouvrir le `.gate`, et un lecteur qui ne peut pas ouvrir le `.lock` lit sans lui : le `mode` du journal est celui dont ses lecteurs et ses écrivains ont besoin. Avec plusieurs témoins, une rétention garde chaque archive depuis celle qui porte la tête la plus basse.
- **Performance** : le surcoût de chaque champ chiffré n'est pas mesuré à ce jour. Pour les requêtes qui listent beaucoup de comptes, il se cumule : à évaluer cas par cas.

### 8.2 Roadmap

- **v0.1.0** (livrée en bêta le 08/05/2026) : implémentation de référence en PHP, stockage SQLite derrière `StorageInterface` ; l'intégration Eloquent / Doctrine reste à écrire — le volume courant de la bibliothèque est donné par le README, qui se mesure à chaque édition
- **v0.2.0** (livrée le 21/08/2026, Q3) : compartiment escrow, cérémonie de clés, journal d'audit
- **v0.3.0** (livrée le 07/09/2026) : dérivation Argon2id du secret mémorisé, plancher de longueur du mot de passe appliqué en code
- **v0.4.0** (livrée le 26/09/2026) : XChaCha20-Poly1305 pour toute écriture, format de blob versionné (`SDG2.`), relecture des blobs AES-256-GCM par libsodium ou OpenSSL
- **v0.5.0** (01/10/2026) : troisième serrure (passphrase SelfRecover), `recover()` pour chaque chemin de récupération, archive au niveau 3, migration de schéma en place
- **v0.6.0** (03/10/2026) : profil Argon2id enregistré avec chaque coffre et la clé admin scellée, scellé administrateur lié à son compte, journal de séquestre ancrable, nom de champ `escrow` réservé, vecteurs Argon2id figés
- **v0.6.1** (14/10/2026) : les clés déverrouillées et les secrets du serveur masqués dans `var_dump()` et `print_r()`, des objets déverrouillés qui refusent d'être clonés, des paramètres secrets tenus hors des traces d'exception
- **v0.6.2** (15/10/2026) : une entrée du journal de séquestre forcée sur le disque (`fsync()`), et le total exact de chaque suite exigé en CI
- **v0.7.0** (27/10/2026) : chaque écriture liée à son contexte (AAD, format de blob v3), le profil Argon2id et les enveloppes scellés sous la clé serveur, des clés qu'aucun objet ne tend, un séquestre lu seulement par une cérémonie arbitrée, journalisée et témoignée, une base qui garde sa clé d'index aveugle et ne l'adopte que sur preuve, et une suite de conformité du stockage
- **v0.8.0** (29/10/2026) : un coffre archivé remis en service avec ses index, un coffre gelé en lecture seule — la fenêtre que SelfRecover 0.13.0 ouvre après un niveau 3 —, et les gestes sans secret qui exigent le ticket de la récupération acceptée
- **v0.9.0** (06/11/2026) : un séquestre scellé à un gardien que l'administrateur seul n'ouvre plus, ses remises signées pour le titulaire, un délai avec objection pour toute lecture, une clé de séquestre neuve à chaque dépôt, une révision sur la ligne de séquestre, et la passe de l'exploitant sans secret
- **v0.9.1** (20/11/2026) : le retour du titulaire après un niveau 3 ne se ferme plus — une archive dont le séquestre ne se lit plus revient, une archive garde ses valeurs indexées contre tout autre compte tant que le titulaire peut revenir, et l'effacement du compte garde chaque archive d'un niveau 3, et il est refusé sous un gel
- **v0.10.0** (30/11/2026) : un poivre hors de la base sur les serrures du mot de passe et du mot mémorisé, en couche puis en forme native, et sa montée par l'exploitant ; le mot mémorisé scellé sous la seule forme de l'empreinte ; un frein requis à chaque porte, et un compte inconnu au prix d'un secret faux ; sous gel, un re-scellement depuis le mot mémorisé ; l'objection sans session et l'épinglage du séquestre d'une archive par son titulaire ; une cérémonie qui nomme ses champs et compare sans rendre ; une clé d'administration inscrite et changée par l'exploitant, et étiquetée sur chaque séquestre ; l'annonce du gardien liée à sa boîte, et l'accord signé du titulaire ; un contrat de stockage qui énumère les comptes ; un journal d'audit qui tourne sans perdre sa chaîne ; une suite de conformité du témoin de tête
- **v0.11.0** (09/12/2026) : le journal d'audit rend les entrées qui suivent une tête (`entriesSince()`), jugée comme l'ancre d'une écriture ; un journal qui tourne fait passer ses écrivains avant ses lecteurs ; une entrée ne rend que les champs que sa signature couvre, et une ancre n'a qu'une graphie
- **Après la 0.11.0** (sans date) : le gardien qui apprend le remplacement de l'escrowId au premier épinglage, la rotation de la clé maîtresse, une marque haute par compte hors de la base qui ferait voir à l'ouverture une ligne de coffre plus ancienne que son dernier changement de serrure, la comparaison faite par le gardien, la vue du titulaire qui n'a plus aucun secret
- **v1.0.0** (2027) : audit cryptographique communautaire formel, soumission ANSSI Visa de sécurité (industries@ssi.gouv.fr), publication d'un test vector pack

---

## 9. Licence et auteur

**AGPL-3.0-or-later**. Code, documentation et whitepapers publiés dans le dépôt `Pierroons/my-self`.

Une version modifiée offerte à des utilisateurs à travers un réseau doit leur donner accès à son code source, sous la même licence (AGPL-3.0, article 13).

Auteur : Pierroons. Coordonnées de contact accessibles via le dépôt public.

Les retours techniques, audits communautaires et critiques cryptographiques sont les bienvenus, en particulier de la part des chercheurs et praticiens ayant déjà intégré des architectures vault à clé encapsulée (Bitwarden, 1Password, ProtonMail, Cryptee).

---

*Édition du 9 décembre 2026, alignée sur SelfDataGuard v0.11.0 : la spécification décrite ici est implémentée et éprouvée de la v0.1.0 à la v0.11.0 (1 659 contrôles sur 18 suites, comptés sur PHP 8.4 le 9 décembre 2026 ; la CI les lance aussi sous PHP 8.2, et sous PHP 8.1, où `#[\SensitiveParameter]` est sans effet : douze contrôles de trace y deviennent des limites déclarées, et 1 647 restent). Première édition : mai 2026. Les révisions successives se lisent dans l'historique git de ce fichier.*
