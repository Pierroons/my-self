# AGENTS.md

Instructions pour les agents de code travaillant sur MySelf. Lire aussi
`CONTRIBUTING.md`, qui régit tout ce qui touche aux données et aux secrets.

## Où vit quoi

| module | contenu |
|---|---|
| `bi-self/` | SelfRecover (recovery sans email/SMS), SelfModerate |
| `self-right/` | SelfJustice (consultation du droit français et européen), SelfAct |
| `self-security/` | SelfDataGuard (chiffrement enveloppé), SelfRecover-LUKS |
| `demo/` | ce qui se lance pour montrer : `bi-self-duo/`, `selfdataguard/`, `lab/` |
| `web/` | ce qui est servi statiquement, un dossier par domaine |
| `deploy/` | nginx, systemd et scripts de déploiement, un dossier par cible |
| `tools/`, `scripts/` | outillage transverse |

Quatre règles décident où va un fichier. Un **module** porte la spécification,
la documentation et le code de référence — rien qui se lance. `demo/` porte ce
qui se lance, et **consomme** un module au lieu de le réimplémenter. `web/`
porte ce qui est servi. `deploy/` porte la configuration de service et son déploiement.

Une cinquième les complète, et elle ne parle pas de rangement : **le dépôt et
l'instance disent la même chose, dans les deux sens** — rien de servi hors du
dépôt, rien de corrigé qui ne soit déployé. Un correctif appliqué à un seul
exemplaire d'un mécanisme dupliqué a déjà coûté 11 jours d'exposition, puis 70.

SelfInvoice est porté par le dépôt voisin `selffarm-lite` — spécification,
documentation et code.

Chaque module porte son README. La structure interne varie : `api/` là où une
API est servie, `site/` là où une page est servie, `tests/` là où il en existe,
`tools/` là où l'outillage est propre au module. SelfJustice est le seul à
porter les quatre.

## Avant de modifier

Chercher un précédent dans le module concerné : comment y déclare-t-on une
route, gère-t-on une erreur, nomme-t-on une base ? Le précédent fait autorité
sur toute convention générale.

## Validation

| ce qui change | ce qu'on lance |
|---|---|
| PHP | `php -l <fichier>` |
| Python | `python3 -m ast <fichier>` ou le test du module |
| shell | `bash -n <fichier>` **et** `shellcheck` |
| SelfJustice, API ou index | `python3 self-right/selfjustice/tests/test_jurisprudence.py <url>` |
| tout commit | le hook `pre-commit` lance gitleaks — ne pas le contourner |
| la version ou le statut d'un module | `modules.json` d'abord, puis `bash scripts/check-versions.sh`, qui liste chaque porteur à suivre ; la version annoncée demande son tag à Pierroons |

Si une validation ne peut pas être lancée, l'écrire : la commande, la raison,
et le risque qui subsiste.

### Agents de vérification

`.claude/agents/` porte quatre agents qui lancent ces validations et relisent ce
que le dépôt donne à voir :

| agent | ce qu'il fait | quand l'appeler |
|---|---|---|
| `lint-syntaxe` | lance le tableau ci-dessus sur les fichiers modifiés, rapporte les sorties telles quelles | avant un commit ou un push |
| `vitrine-depot` | relit README, docs, structure, ton, versioning ; sur un dépôt tiers, lit sa politique avant d'écrire | avant une publication ou une release |
| `bruit-commentaires` | relit les commentaires **ajoutés par le diff** : archéologie, auto-justification, anticipation, redite, chiffres qui évoluent | après avoir écrit ou remanié du code |
| `bruit-redaction` | relit la prose **modifiée** destinée à être lue de l'extérieur, et propose une réécriture pour les phrases qui portent du ton sans porter d'information | avant une publication, une release ou une PR |

Aucun des quatre ne modifie de fichier : ils rendent des constats.

`bruit-commentaires` a une contrainte que les trois autres n'ont pas — il propose,
il ne réécrit pas. Deux lectures ne valent que si la seconde peut contredire la
première, ce qui suppose que chaque constat porte de quoi le contredire : le
commentaire cité, le signe retenu, et ce que le code fait à cet endroit. Il
écarte explicitement les commentaires qui signalent un piège, même longs — le
critère qu'il applique est « si ce commentaire disparaissait, quelqu'un
risquerait-il de casser quelque chose ? ».

`bruit-redaction` applique le même partage sur la prose, avec son propre critère :
« retire la phrase, le lecteur a-t-il perdu une information ? ». Il se distingue
de `vitrine-depot`, qui juge ce que le dépôt dit — statuts exacts, liens vivants,
promesses tenues — là où lui ne juge que la manière de le dire. Deux gardes le
bornent : ne jamais signaler sur la forme seule, et ne pas confondre une voix
d'auteur avec du bruit. Il s'éprouve sur des paragraphes anciens du dépôt avant
de rendre sa liste ; s'il les signale, son seuil est trop bas et il le dit au
lieu de conclure.

Trois autres agents complètent le dispositif — un audit de code adossé à
`REVIEW.md`, une recherche de données personnelles avant publication, et une
recette qui rejoue un corpus de non-régression contre un serveur MCP. Ils vivent
**hors du dépôt**, dans la configuration locale de leur auteur, parce qu'ils
nomment des incidents, des motifs et des chemins qui n'ont pas à être publiés.
Leur absence de ce dossier est voulue ; le dispositif n'est pas incomplet.

Le dernier couvre l'angle qu'aucun des six autres n'atteint : **il fait parler le
serveur**. Les six lisent du code ; lui appelle un outil et regarde ce qui
revient. Les défauts qu'il rejoue ont tous été trouvés en observant un
comportement, jamais en relisant une ligne.

Un plugin d'analyse de vulnérabilités s'ajoute à eux, installé côté poste de
travail. Il cherche ce qu'aucun des sept ne cherche : injections, désérialisation
non sûre, primitives mal employées. À l'inverse, il ne saura jamais qu'un script
de déploiement annonce un succès qu'il n'a pas obtenu. Les deux familles se
complètent, elles ne se remplacent pas.

### Contrôles outillés

Les agents jugent ; ces scripts mesurent. Ils rendent un code de sortie, donc ils
tiennent en intégration continue.

| script | ce qu'il mesure |
|---|---|
| `scripts/check-paths.sh` | un chemin cité quelque part a-t-il encore sa cible — liens Markdown, code inline, blocs de code, règles d'exclusion, chemins de workflow et d'action locale |
| `scripts/ci-modules.sh` | quels groupes de `structure.yml` un envoi doit jouer, d'après les chemins qu'il touche et les dépendances entre modules (sa table) ; avec `--verifier`, chaque job du workflow suit-il cette table |
| `scripts/ci-vue.sh` | n'est pas un contrôle : il rend le texte de `structure.yml` avec les jobs de ses fichiers appelés remis à leur place (`structure-*.yml`), et c'est cette vue que lisent `check-canaris.sh` et `check-portes.sh` ; il refuse plutôt que de rendre une vue amputée |
| `scripts/check-taille-workflows.sh` | chaque fichier de `.github/workflows/` tient-il sous la taille que la forge accepte de lancer (500 KB) — rouge à 450 000 octets, alerte à 400 000 |
| `scripts/ci-cout-etapes.sh` | n'est pas un contrôle : il dit ce que chaque étape d'une exécution a coûté en temps, d'après la forge, et nomme celles qui atteignent le plafond par canari de `check-canaris.sh` (900 s) — vertes en intégration, mais **coupées au rejeu**. Une mesure que la forge donne gratuitement, là où la connaître demandait de rejouer un canari pendant cinquante minutes. ⚠️ Chaque job d'un run a SA machine, et elles varient d'un facteur 2,6 : pour fixer un plafond, lire plusieurs exécutions — c'est le pire relevé qui compte |
| `scripts/ci-motifs-canaris.sh` | chaque motif qu'un canari plante existe-t-il encore dans le fichier qu'il vise, et **une seule fois** — un motif mort fait rendre un rouge qui ne prouve rien, un motif en double rend la plantation ambiguë et les formes qui exigent l'unicité la refusent. Il ne lance rien : c'est `bash` qui découpe les appels, et une ligne à substitution de commande est refusée au lieu d'être évaluée. ⚠️ **Il ne juge pas les motifs qui portent un saut de ligne** — ils arrivent avec l'indentation du YAML, pas celle du code visé — il les compte et le dit ; seul un rejeu les éprouve |
| `scripts/check-profil-unique.sh` | le profil de hachage est-il défini à un seul endroit ; ⚠️ son périmètre est l'index git, pas le disque |
| `scripts/ecart-instance.sh` | ce qui est versionné et ce qui est servi disent-ils la même chose, sur chaque destination |
| `self-right/selfjustice/tools/check_fraicheur.sh` | les bases consultées sont-elles à jour, et leur volume progresse-t-il — c'est la copie que l'instance exécute, et celle que la CI éprouve |
| `scripts/audit-opsec.sh` | les angles morts du détecteur de secrets |
| `scripts/check-vhost.sh` | les gabarits de vhost sont-ils syntaxiquement valides — sur nginx local, ou par SSH sur un hôte nommé |
| `scripts/check-surface-servie.sh` | ce qu'un serveur donne réellement à voir, répertoire par répertoire |
| `scripts/check-patch-legi.sh` | un hôte porte-t-il encore les correctifs locaux sur `legi.py`, à l'identique du patch versionné |
| `scripts/check-liens-bibliotheque.sh` | une démo pointe-t-elle vers la bibliothèque, ou en a-t-elle recopié une version qui divergera |
| `scripts/check-plancher-secret.sh` | un secret de déploiement atteint-il le plancher de longueur que le code exige |
| `scripts/check-source-profil.sh` | le profil Argon2id du navigateur nomme-t-il sa source — il est défini par SelfDataGuard, SelfRecover le reprend ; deux volets, une attribution fautive nommée et une liste de porteurs déclarés. Il juge la phrase, pas les nombres : ceux du profil disque de SelfRecover-LUKS (t=3, m=64 Mio, p=4) sont tenus par le vecteur que publie son `INSTALL.md`, que `self-security/selfrecover-luks/tests/test_preuve_binaire_boot.sh` fait rendre au C du démarrage et au Python de l'enrôlement |
| `scripts/check-versions.sh` | chaque porteur d'une version dit-il celle de `modules.json`, la source unique, et le statut que le module y déclare (bêta) ; avec `--tags`, chaque version annoncée a-t-elle son tag ; avec `--publications`, sa release, son image et son paquet, ce qui est déclaré retiré ne sert-il plus, et — dans l'autre sens — une release publiée a-t-elle son commit **dans la branche servie** (`main`, ou `VERSIONS_BRANCHE_SERVIE`) : sans ce second sens, une release en avance sur l'arbre servi restait invisible, et la forge annonçait une version que le site ne servait pas |
| `scripts/check-ecosysteme.sh` | ce que nos README disent de `selffarm-lite` correspond-il à ce qu'il publie ; `--ecrire` remet le bloc à jour |
| `scripts/check-portes.sh` | les portes de comptage du workflow disent-elles encore le total de leur banc — chaque paire (banc, porte) rejouée, appariée par étape |
| `scripts/check-canaris.sh` | les canaris de `structure.yml` plantent-ils encore le défaut qu'ils nomment — il **lance** chaque `run:` déclaré `# @plante`, il ne le relit pas. ⚠️ **Geste avant envoi** : ces canaris tournent déjà dans `structure`, et les rejouer en CI serait un doublon. Il plante des fichiers du dépôt : il photographie l'arbre avant, rétablit ce qu'un canari a laissé — travail non commité compris — et, après une coupure nette, refuse de rejouer en nommant les fichiers (`--abandonner` lève l'état une fois vérifié). Avec `--statique`, il ne lance rien et ne juge que le périmètre : c'est ce volet-là qui tient en intégration continue |

🔑 **Un canari porte DEUX littéraux** — le motif qu'il plante et la ligne rouge qu'il exige — et les deux vieillissent quand le code avance. Le 10/10/2026, trois canaris avaient un motif périmé par SelfRecover 0.12.0 : les trois ont refusé de prouver quoi que ce soit plutôt que de rendre vert, et le job est tombé en accusant un contrôle qui faisait son travail. D'où `check-canaris.sh`, à lancer quand un lot touche le code que les bancs éprouvent.

🔑 **Le périmètre d'un canari se déclare.** Le même jour, le filtre
`nom.startswith('Canari')` de `check-canaris.sh` s'est révélé ne voir que 29 des 39
étapes qui plantaient alors : les dix qu'il ratait sont nommées « Garde-fou »,
plantent un défaut, et personne ne les rejouait. Quatre heuristiques de contenu essayées pour les
retrouver ont rendu 12, 28, 33 et 39 — aucune ne décide, et une sonde qui devine
rend un vert dont personne ne connaît la portée. Chaque canari porte donc
`# @plante` en tête de son `run:`, et **deux scripts lisent ce seul critère** :
`check-canaris.sh`, qui les rejoue, et `check-portes.sh`, qui range ce qui est
gardé ailleurs. Trois sens sont gardés, tous les trois vus rouges : une étape qui
écrit dans le dépôt sans marqueur, un marqueur sans plantation visible, et une
plantation glissée dans un `run:` d'une ligne, où le marqueur ne tiendrait pas.

🔑 **Un workflow trop gros ne rougit pas : il ne démarre pas.** Le 29/11/2026,
`structure.yml` a dépassé 500 KB et la forge a cessé de le lancer, sans un job —
le contrôle exigé sur `main` s'est tu sur `dev`. Les groupes `selfdataguard` et
`lab` vivent depuis dans `structure-selfdataguard.yml` et `structure-lab.yml`,
que `structure.yml` appelle par un job du nom du groupe : le job final et
`ci-modules.sh --verifier` les rangent comme leurs lots `<groupe>-N`. Sortir un
autre groupe suit la même forme, et `scripts/tests/test_ci_vue.sh` dit ce que la
vue accepte. Un job déplacé perd ses `needs:` et son `if:`, que la vue lui rend
depuis l'appelant, et garde son `timeout-minutes:`, qui ne se reporte pas.

🔑 **Un job trop long se découpe, il ne s'attend pas plus longtemps.** Le
30/11/2026, les canaris de SelfModerate 0.9.0 ont porté `lab-3` à environ deux
heures pour un plafond de 90 minutes : l'exécution a été annulée, et `dev` s'est
retrouvée sans son contrôle exigé. Relever le plafond aurait fait attendre deux
heures tout envoi qui touche au lab ; les quatre canaris les plus lourds ont donc
leur propre job. Le plafond, lui, suit la règle énoncée dans `transverse` — 2,4
fois le pire relevé — et se resserre dès que le premier passage complet l'a
mesuré.

🔑 **Un contrôle de prose se borne, ou il crie.** `check-source-profil.sh` est le
premier à juger une phrase et non un nombre, et sa première version exigeait de
tout énoncé du profil qu'il nomme sa source : douze signalements, dont neuf faux
— une section « pourquoi HMAC et pas Argon2 », une règle de lissage nginx, un
commentaire sur le coût d'une attaque Sybil. La forme qui tient ne généralise pas :
une **erreur nommée** qui ne doit pas revenir, et une **liste explicite** de
porteurs à garder. Une heuristique sur la prose mesure le style ; une liste mesure
une propriété.

**Onze d'entre eux tournent en intégration continue** (`structure.yml`, job `transverse`,
à chaque envoi) : la taille des fichiers de workflow — mesurée aussi par `garde-ci.yml`, seul
à pouvoir encore rougir le jour où `structure.yml` ne démarre plus —, les chemins cités, l'unicité du profil de hachage, les gabarits de
vhost — ce dernier parce que le job installe nginx pour lui —, les liens de bibliothèque,
le plancher de secret, la source du profil du navigateur, les porteurs de version,
les portes de comptage, le périmètre déclaré des canaris — ce dernier par son
volet `--statique`, qui ne lance rien et n'a donc aucun prérequis —, et la table des
modules, qui choisit les bancs que joue chaque envoi. **Chaque matin, `suivi.yml`
lance trois contrôles de plus**, parce que ce qui les fait rougir n'arrive pas
par un envoi ici : le tag qu'une version annoncée attend, sa release publiée, et
le dépôt voisin. Ils signalent sans bloquer `main`. Les autres ne le peuvent pas,
et ce n'est pas un oubli — l'écart d'instance, la surface servie et les
correctifs de `legi.py` ont besoin d'un accès à la machine, la fraîcheur des
bases a besoin de ses API, et l'audit OPSEC a besoin de motifs qui vivent hors
dépôt exprès. Leur place est une tâche planifiée sur la machine, et leur code de
sortie n'est lu que là. En conséquence, un envoi vert ne dit rien de ceux-là.

🔑 **Chacun doit avoir été vu rougir.** Un contrôle qu'on n'a jamais fait échouer
ne se distingue pas d'un contrôle qui ne mesure rien : les deux rendent vert. Un
jeu de défauts plantés vit hors dépôt pour cet usage — la question posée à toute
sonde neuve n'est pas « est-ce que ça passe », c'est « est-ce que ça échoue quand
ça doit ».

Les bancs de `scripts/tests/` posent cette question par un chemin que la CI ne
peut pas prendre : chacun accepte le chemin de la sonde qu'il éprouve, pour être
rejoué contre une version antérieure de celle-ci. `AUDIT_SOUS_TEST`,
`CHECK_PATHS_SOUS_TEST`, `ECART_SOUS_TEST` servent à ça. Un banc qui n'a jamais
été rejoué contre l'avant d'un correctif ne dit pas que ses cas rougissent — il
dit seulement qu'ils passent sur du code déjà corrigé.

`scripts/tests/test_audit_opsec.sh` éprouve `audit-opsec.sh`, et il reste hors
intégration continue : non parce que les motifs vivent hors dépôt — il fournit
les siens par `SELFOPSEC_PATTERNS` — mais parce qu'il monte des dépôts jetables
et appelle `gitleaks`, `exiftool` et `gh`. Il se lance avant un envoi qui touche
l'audit, et refuse de conclure si l'un des trois manque.

`scripts/tests/test_check_portes.sh` éprouve le **tri** de `check-portes.sh` : la
frontière entre « cette porte est périmée » et « ce banc n'a pas pu rendre son
compte ». Il se fabrique un bac de six bancs — un sain, un périmé, un prérequis
manquant dit en clair, une exception, un plantage muet, un total annoncé avant la
mort — et le script éprouvé y est copié, pour qu'un `cd` le place dans le bac et
non dans le dépôt. Il n'est pas en intégration continue : il exige `php` et dure
une demi-minute pour garder une propriété qui ne change qu'avec le tri lui-même.
Il se lance avant un envoi qui touche `check-portes.sh`, et `PORTES_SOUS_TEST`
le rejoue contre une version antérieure.

🔑 **Une recherche rend une liste, jamais une absence.** Un résultat court se lit
comme « il ne reste rien » tant que trois choses ne l'accompagnent pas : le
périmètre parcouru, le motif cherché, et ce que l'outil n'a pas pu lire. Quatre
inventaires successifs ont rendu quatre listes courtes le 19/08 — un périmètre
qui omettait la racine servie, `grep -r` qui ne suit pas les liens et n'a montré
qu'un vhost sur dix-neuf, un motif qui couvrait un sous-domaine sur quatre.
Chacun a répondu exactement à la question posée.

## Conventions

- Langue : suivre celle du module. `self-security/selfdataguard/` est en anglais —
  code crypto destiné à l'audit externe. Les autres modules, `selfrecover-luks/`
  compris, sont en français. README bilingues, whitepapers
  descriptifs et impersonnels.
- Les chiffres qui évoluent ne vont pas dans un commentaire : renvoyer vers ce
  qui fait autorité (`/api/status`), donner une borne, ou dater la mesure.
- Un commentaire décrit le code tel qu'il est. L'histoire d'un correctif va dans
  le message de commit.
- SQL sans commentaire à l'intérieur des requêtes.

🔑 **Un vérificateur peut être rapide ; une clé, jamais.** Tout secret mémorisé
par un humain qui sert à **chiffrer** — et non à contrôler un accès — passe par
une KDF mémoire-dure avec sel, ou se combine à un facteur absent de la base
(pepper hors base, TPM). Hors ligne, un tag AEAD est un oracle de validité
gratuit : aucun compteur d'essais ne s'applique, et le coût par essai est tout
ce qui reste.

Le motif s'est produit deux fois, dans deux modules écrits séparément, chaque
fois de la même façon : le chemin d'authentification correctement durci en
Argon2id, et le chemin de chiffrement laissé sur un hachage simple, à quelques
lignes d'écart. Deux occurrences indépendantes ne sont pas deux oublis. Devant
un `hash()` ou un `hash_hmac()`, la question est donc : est-ce que sa sortie
finit en paramètre de clé d'un `openssl_encrypt` ou d'un `sodium_crypto_aead_*` ?

Corollaire quand plusieurs enveloppes protègent la même clé de données : la
sécurité de l'ensemble est celle de la moins chère à ouvrir, pas de la plus
solide. Une KDF coûteuse sur un chemin ne protège rien si un second chemin mène
à la même clé plus vite.

## Déployer

Le déploiement passe par les scripts versionnés sous `deploy/` — pour ce dépôt,
`deploy/my-self/deploy.sh` : `assembler` sur le poste, `poser` sur le serveur,
`verifier` partout. Son en-tête dit le détail.

**Un transfert en échec fait échouer le déploiement** depuis le 19/08 : le code
de sortie était auparavant celui du verrouillage final, qui réussit toujours, et
le script concluait « Déployé » sur une copie partielle. Le verrouillage a lieu
quoi qu'il arrive — sortir avant lui laisserait la production modifiable en
silence.

**Il copie l'arbre de travail, pas le dépôt.** Ce qui n'est pas commité part
quand même. Le contrôle d'écart compare l'arbre à l'instance : les deux
s'accordent pendant que le dépôt reste en retard, sans que rien ne le dise.
Vérifier `git status` avant de déployer, pas seulement après.

**Le transfert vers la production est sans `--delete`.** Renommer un fichier
servi ne retire donc pas l'ancien nom : un endpoint supprimé du dépôt reste
joignable. Après tout renommage, vérifier l'ancien nom, pas seulement le
nouveau — une porte de récupération a survécu à sa propre suppression jusqu'à
un retrait manuel.

**Il a deux destinations** : le code servi par le frontal, et les outils que le
planificateur exécute, qui ne vivent pas au même endroit. Une modification
d'outil qui n'atteint que la première ne s'exécute jamais.

**La liste blanche des routes vit dans le vhost**, que le déploiement ne touche
pas. Renommer un endpoint demande deux gestes, dans cet ordre : élargir la liste
avant de déployer, la resserrer après. L'inverse interrompt le service.

**Un dossier ne se laisse pas remplacer par un lien.** Quand le déploiement veut
poser un lien là où un dossier existe, le transfert échoue sur ce point seul et
le reste passe — une vitrine a tourné trois mois sur une dépendance périmée, à
côté du module à jour.

**Les fichiers d'état des contrôles n'ont pas tous le même sens de
défaillance.** Celui qui mémorise des volumes, perdu, rend le contrôle muet : il
se fusionne, jamais il ne s'écrase. Celui qui mémorise un silence de
notification, perdu, fait envoyer une alerte de trop : c'est acceptable, et
voulu. Ne pas uniformiser leur traitement.

## Zones sensibles

Ces changements demandent une note explicite dans la description de PR :

- schéma d'une base servie par une API
- primitives ou paramètres cryptographiques (`self-security/`)
- cadence ou périmètre d'une synchronisation de données publiques
- toute route d'API existante

## Ce qu'un agent ne fait pas sans demande explicite

- déployer vers une instance en production
- supprimer des données utilisateur
- ajouter une dépendance
- réécrire l'historique git
