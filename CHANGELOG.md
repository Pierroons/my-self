# Changelog

Tous les changements notables de l'écosystème MySelf sont documentés ici.

Le format suit [Keep a Changelog](https://keepachangelog.com/fr/1.1.0/) et
l'écosystème respecte un versionnement sémantique au niveau de chaque module.
Ce changelog agrège les jalons transversaux du projet.

---

## [Non publié]

### Le recopieur de journaux du panneau de veille distingue ses pannes, et n'écrit jamais en privilégié — 7 décembre 2026

`admin_feed.sh` recopie le journal d'accès de nginx là où le panneau de veille de SelfJustice peut le
lire. Ces journaux sont en `0640`, groupe `adm` : tant que le compte de PHP-FPM y appartenait, le script
tournait sous lui. Le découpage des sites en identités séparées lui retire ce groupe — et sur un journal
présent mais illisible, la fonction de copie sortait en `0` : le script rendait SUCCÈS, la copie se
figeait, et le panneau affichait des accès périmés sans qu'une ligne le dise.

- Le script admet root pour **lire**, à condition que `SELFJUSTICE_ADMIN_USER` nomme le compte qui
  écrira : tout ce qui touche au répertoire des copies passe par `runuser` sous ce compte, nettoyage du
  temporaire compris. Sans ce nom, il refuse de démarrer. Ce qui était interdit n'était pas root, c'était
  une écriture privilégiée dans un répertoire que PHP peut modifier.
- La bascule du temporaire vers la copie attend les deux statuts du tube. Elle avait lieu dans le même
  shell que l'écriture : une source retirée entre la garde et la lecture — ce que la rotation fait au
  journal tourné — remplaçait une copie bonne par du vide, et le code rendu désignait une autre cause.
- Le statut de l'écriture se lit **avant** celui de la lecture. Un refus d'écriture tue le lecteur du
  tube : au-delà de la capacité du tube — 64 Kio, quelques centaines de lignes de journal — `grep` prend
  SIGPIPE et rend 141. Jugé en premier, ce 141 faisait rendre « la lecture du journal de nginx a
  échoué » quand la panne était le répertoire des copies, soit l'inverse du diagnostic utile ; le même
  refus sur un petit journal était correctement nommé.
- `runuser` est cherché en `/usr/sbin` et `/sbin` quand son nom seul ne le trouve pas. Le `PATH` que cron
  donne à une tâche de `/etc/cron.d/` qui n'en déclare pas est `/usr/bin:/bin`, root compris : la ligne
  de cron documentée s'arrêtait sur un refus toutes les deux minutes.
- Les états d'une source sont désormais distincts : absente, qui reste nominale ; présente et
  inutilisable, `1`, qu'elle soit illisible, un lien symbolique ou autre chose qu'un fichier régulier ;
  **aucune copie posée**, `2`, que les sources soient toutes indisponibles ou l'écriture refusée. Un
  journal renommé rendait les deux sources absentes, cas nominal une fois chacun, et le panneau servait
  sa dernière copie — figée, annoncée à jour. Une configuration qui empêche de commencer rend `3`, pour
  ne pas se confondre avec une source inutilisable. Le `1` et le `2` reprennent le sens de
  `tools/lib_journal.sh`, qui n'écrit rien et ne connaît donc pas la panne d'écriture.
- Un tube nommé à la place du journal faisait attendre `grep` sans fin, et une instance s'ajoutait
  toutes les deux minutes.
- Le temporaire est **retiré avant d'être écrit**, et son nom porte le numéro du passage. Une
  redirection suit un lien symbolique : un lien posé au nom du temporaire envoyait le journal dans le
  fichier désigné — dont le mode s'élargissait — et la bascule installait ensuite ce lien comme copie,
  si bien que le panneau lisait hors de son répertoire. C'est le seul nom que le script ouvre en
  écriture. Avec un nom fixe, deux passages qui se croisent écrivaient le même fichier et publiaient un
  mélange de leurs deux lectures.
- `SELFJUSTICE_ADMIN_USER` doit nommer un compte non privilégié : un uid 0 passait toutes les gardes et
  n'abaissait rien.
- Un octet nul dans le journal — arrêt brutal, écriture tronquée — faisait traiter le fichier comme
  binaire : `grep` n'émettait rien sur la sortie standard, et la copie publiée faisait zéro octet avec
  le code `0`. Le filtre lit désormais en mode texte.
- Le banc `self-right/selfjustice/tests/test_admin_feed.sh` passe de 3 à 31 cas et exige des codes
  **exacts** : une sortie non nulle quelconque validait un refus. Il mesure l'identité apparente et les
  arguments de chaque outil d'écriture, au lieu de compter les appels à `runuser`, et éprouve le lien
  posé à la place de la copie, le corpus plus gros que le tube, l'octet nul, le jeton sans barre finale,
  le journal vide, les deux sources absentes, le rafraîchissement d'une copie en place, l'écriture qui
  meurt en cours et la lecture qui échoue après la garde.
- Six cas de plus ferment des classes que rien ne mesurait : le répertoire des copies **absent**, et
  son **mode**, qu'aucune assertion ne lisait ; un `umask` large hérité du planificateur ; le journal
  **tourné** cassé seul, alors que le décor le faisait toujours identique à la source courante ; ce que
  le script écrit sur ses **sorties**, qui partent au courrier de root sous cron ; les restes de
  temporaire sur les cinq chemins d'échec et non sur deux ; un **second** jeton et des lignes autres que
  `GET … 200`, pour qu'un filtre rétréci aux traits du corpus ne reste pas invisible.
- La ligne de cron et le propriétaire de `/var/lib/selfjustice/admin/` se posent dans le même geste : le
  compte de lancement décide du propriétaire des copies (`self-right/selfjustice/admin/README.md`,
  `deploy/my-self/README.md`).

### La démo bi-self relance un flux d'événements que le serveur refuse — 2 décembre 2026

Le journal en direct des pages de la démo passe par un flux d'événements. Un flux coupé en cours de
route, le navigateur le rouvre seul ; un flux refusé d'emblée, il ne le rouvre jamais. Deux refus
existent : le frein du vhost n'admet qu'un flux à la fois par réseau, et le flux d'un onglet quitté garde
sa place jusqu'à ce que le serveur s'en aperçoive ; une session échue rend 404. Les trois pages
affichaient alors « reconnecting… » sans rien relancer, et leur journal restait muet jusqu'au
rechargement.

- `frontend/js/sse-relance.js`, chargé par les trois pages, relance un flux refusé après 2, 4, 8, 16 puis
  30 secondes, puis demande de recharger la page. Une ouverture réussie remet le compteur à zéro ; la fin
  de session annoncée par le serveur ferme le flux sans relance.
- Quand la page renonce, ou que la session se termine, son indicateur de flux s'éteint avec le texte :
  il restait allumé à côté de « disconnected ».
- Un banc, `demo/bi-self-duo/tests/sanity_sse_relance.js`, éprouve le vrai fichier avec un flux et une
  minuterie de banc : 15 cas, et dix canaris en CI.

### La démo bi-self range tout son état dans son dossier de sessions — 25 novembre 2026

`SELFRECOVER_SESSIONS_DIR` déplaçait les sessions de la démo, mais pas le reste : le frein, le masquage
des journaux et la purge écrivaient en dur le dossier de l'installation d'origine, qui est l'état de
SelfJustice. Sous l'identité propre que le découpage des groupes d'ouvriers donne à bi-self, la variable
seule aurait laissé le frein écrire dans un dossier qui lui est fermé, et ses écritures échouent sans
bruit : plus de quota par adresse, plus de bannissement, et un plafond de dix sessions simultanées qui
compte un dossier vide.

- Les compteurs, la liste des bannis et le compte des sessions actives dérivent de
  `DemoSession::baseDir()`, seule source de ce chemin. Le jeton de contournement et le journal d'abus
  ont leur variable, `SELFRECOVER_BYPASS_TOKEN` et `SELFRECOVER_ABUSE_LOG`.
- Le masquage des journaux reconnaît le dossier des sessions là où il est, et masque une valeur longue
  avant de la couper : coupée d'abord, elle gardait ses 200 premiers caractères en clair.
- La purge prend le même dossier par la même variable, et refuse un chemin qui n'est pas absolu ou qui
  ne finit pas par `/demo-sessions` : elle efface tout sous-dossier sans `meta.json`.
- Les défauts restent ceux de l'installation existante : rien ne change pour elle tant que les
  variables ne sont pas posées. Le README de la démo (§4.2) les nomme.

Un banc, `demo/bi-self-duo/tests/sanity_etat.php`, pose les quatre variables sur un dossier temporaire
et vérifie chaque écriture : 25 cas, dont 18 rougissent sur le code d'avant.

### Le propriétaire d'une base servie est hérité, il n'est plus décidé par le script qui la remplace — 25 novembre 2026

`update_legi.sh` remplace deux bases à chaque passage, et leur posait `www-data:www-data` **en dur**.
Tant qu'un seul groupe d'ouvriers PHP servait tout le serveur, c'était juste. Dès qu'un module reçoit son
propre compte, ça ne l'est plus : le passage suivant reprend la base au compte qui la lit.

⚠️ **Et ce n'est pas une gêne de confort.** La base de jurisprudence est en mode WAL, et SQLite exige de
son lecteur qu'il puisse écrire les fichiers `-wal` et `-shm` qui l'accompagnent. Reprendre le fichier à
son lecteur ne le ralentit pas : ça lui ferme la base. La panne serait arrivée au passage suivant, des
jours après le changement de compte, sans que rien ne relie l'une à l'autre.

Le propriétaire est donc **hérité de la base en place**, et choisi seulement quand il n'y en a aucune —
première installation, où le repli reste l'utilisateur historique et peut se surcharger par
l'environnement.

**Éprouvé** : trois contrôles ajoutés au garde-fou du pilote, dont le stub de `chown` **enregistre
désormais ses arguments** au lieu de les jeter — un `chown` dont on ne lit pas les arguments ne peut pas
dire à quel compte la base a été donnée. Un seul passage éprouve les deux chemins : la base européenne
existe et garde son propriétaire, la base LEGI est retirée et tombe sur le repli. Deux mutants vus rouges :
le propriétaire en dur rétabli (les deux contrôles d'héritage tombent), et le repli supprimé (le passage
entier échoue, donc le défaut est bruyant et non silencieux).

🔑 **Le banc a trouvé un défaut dans le correctif lui-même** : le repli rendait d'abord `www-data` sans son
groupe, et `chown` aurait laissé le groupe du créateur — root — sur une base neuve. Une valeur de repli se
lit dans la même forme que ce qu'elle remplace.

### Les sites PHP ne partagent plus une seule identité : quatre groupes d'ouvriers, quatre utilisateurs — 24 novembre 2026

Jusqu'ici, un unique groupe d'ouvriers PHP servait les **huit** vhosts de la machine, tous sous
`www-data`. Une exécution de code dans n'importe lequel d'entre eux donnait donc accès à l'état et aux
secrets de tous les autres. Les gabarits déclarent désormais **cinq groupes sous quatre identités** :
`bi-self` et sa route de flux sous `php-biself`, SelfDataGuard sous `php-dataguard`, SelfJustice sous
`php-justice`, et un groupe résiduel qui garde `www-data` pour les vhosts sans état propre. Chaque
groupe a sa socket, en `0660` et fermée à tout ce qui n'est pas le frontal.

**C'est une condition de déploiement, pas un durcissement opportuniste.** SelfDataGuard 0.10.0 range
le poivre **hors** de la base, dans un fichier que PHP lit : sous une identité partagée, ce poivre ne
protégerait plus que d'une fuite de la base seule — et d'aucun voisin. Il perdrait ce pour quoi il
existe.

**La clé d'API du portail de jurisprudence quitte le groupe partagé.** Un groupe d'ouvriers partage
ses ouvriers, mais aussi ses variables d'environnement : elle était lisible par `getenv()` depuis les
huit vhosts alors qu'elle ne sert qu'à six routes. Elle part avec elles, et le groupe résiduel n'en
porte plus aucune — un contrôle le vérifie.

**🔑 Un gain qui n'était pas celui qu'on cherchait, et que seule la mesure a montré.** Ce qui
dimensionne un groupe d'ouvriers n'est pas leur poids au repos mais leur **pic** : une dérivation
Argon2id fait allouer son `memlimit` par libsodium, **hors** du `memory_limit` de PHP. Tant qu'un seul
groupe servait tout, **chacun** de ses ouvriers pouvait atteindre le plafond de relecture d'enveloppe,
puisque n'importe lequel pouvait servir SelfDataGuard — 12 × 285 Mio, soit **88 % du budget mémoire
retenu**. Après le découpage, seuls les trois ouvriers de `dataguard` peuvent y monter, et le pire cas
de la machine tombe à **1 703 Mio sur 3 885**, pour **dix-neuf** ouvriers au lieu de douze. Le
cloisonnement a donc acheté de la capacité en même temps que de l'isolement.

**Deux contrôles neufs ou refondus**, parce qu'aucun ne mesurait cette propriété :
`cloisonnement-pools.sh` établit que les gabarits déclarent bien des identités et des sockets
distinctes, qu'aucun groupe autre que le résiduel ne tourne sous `www-data`, que celui-ci ne porte
aucun secret, et — c'est le volet qui attrape la faute la plus chère — qu'aucun vhost ne réclame une
socket qu'aucun gabarit ne déclare, ce que `nginx -t` accepte sans broncher avant de rendre 502.
`pic-ouvrier-php.sh` et `ecart-pool-php.sh`, tous deux codés en dur sur le groupe unique, lisent
maintenant les cinq : restés sur un seul, ils auraient continué de rendre vert sur un cinquième de ce
qu'on leur prêtait. Chaque gabarit déclare son profil de pic par une ligne `; @pic: …`, sur le modèle
du `# @plante` des canaris — une sonde qui devine rend un vert dont personne ne connaît la portée.

⚠️ **Rien n'est posé** : `deploy/` est exclu de ce que `deploy.sh` déploie, et l'ordre de pose n'est
pas indifférent — les groupes avant les vhosts, le résiduel en dernier, et l'état change de
propriétaire dans le même geste que son groupe. La procédure, les trois utilisateurs à créer et les
mesures qui prouvent sont dans `deploy/my-self/README.md`. 🔑 **Et une règle y décide de tout** :
aucun de ces utilisateurs n'entre dans le groupe `www-data` — 74 répertoires de l'arbre servi sont
inscriptibles par lui, et un membre y déposerait un fichier PHP que tous les groupes exécuteraient.
Le réflexe qui « donne les droits » défait exactement ce que le découpage construit.

### Une date de contenu révisée à la main ne s'accuse plus d'une fausse synchronisation — 24 novembre 2026

Le contrôle de fraîcheur porte une règle dite du trompe-l'œil : une date qui avance sur une base dont le
volume ne bouge pas signale du mouvement affiché sans travail derrière. Elle ne regardait que la date du
contenu. Or cette date peut aussi avancer parce qu'on **corrige** un marqueur qui vieillissait la base, sans
qu'aucune synchronisation ait tourné — et la règle criait alors « synchronisation en trompe-l'œil » là où il
n'y avait aucune synchronisation à accuser.

La règle exige désormais que la date de synchronisation ait bougé elle aussi. Quand elle est figée, le
mouvement du marqueur se dit au rapport — « date du contenu révisée hors passage » — sans déclencher
d'alerte. Un vrai trompe-l'œil fait toujours avancer cette date, puisque c'est le passage lui-même qui
l'écrit : la garde ne masque donc rien.

⚠️ **Un état mémorisé avant cette clé n'en porte pas.** La garde exige deux valeurs présentes et égales ; à
défaut, l'alerte tient, le temps d'un passage. Un garde-fou se trompe du côté du bruit, jamais du côté du
silence.

**Éprouvé** : deux contrôles ajoutés au garde-fou de la sentinelle, qui peut maintenant servir une date de
synchronisation dans son faux `/status` ; trois mutants vus rouges chacun sur sa raison — la garde qui se
tait dès que la date existe (un vrai trompe-l'œil passe), la garde retirée (le cas neuf n'est plus vu), et
la garde qui ne vérifie pas que les deux valeurs sont présentes. Ce dernier est le plus instructif :
comparer deux valeurs absentes revient à les déclarer égales, ce qui aurait rendu la règle muette sur tout
état d'avant — **quatre détections tombent d'un coup**, dont le trompe-l'œil historique et un index figé
derrière le mouvement d'une source voisine.

### Un refus de l'amont nomme la source qu'il concerne, et le journal de la synchronisation reprend son ordre — 24 novembre 2026

La construction de la base de conventionnalité télécharge six sources. Ses messages de réussite portent le
nom de la source — `[CEDH]`, `[TUE]`, `[RGPD]`… —, ses messages d'échec n'en portaient aucun : ils venaient
d'une table de codes HTTP commune à toutes. Un « HTTP 403 — accès refusé par le serveur » au journal ne
disait donc pas **quelle** source avait été refusée.

Les dix messages de diagnostic du chemin de téléchargement nomment désormais leur source : les six de
`fetch_url`,
la redirection refusée de `telecharger`, l'erreur de parsing de `parse_articles`, et les deux du
découpage du Journal officiel — `tranche_jo` ne recevait pas la source, elle la reçoit. Le cas où elle est inconnue reste
sans préfixe plutôt que d'écrire des crochets vides.

**Le journal recevait aussi ses lignes dans le désordre, et c'est la moitié du défaut.** Le script est lancé
avec ses deux flux vers un même fichier (`>> "$LOG_FILE" 2>&1`). La sortie standard vers un fichier est
bufferisée par blocs, la sortie d'erreur non : le refus arrivait donc **avant** la ligne qui nomme la source
en cours, et avant les lignes que le script appelant écrit lui-même. Mesuré sur le motif réel : un refus en
première ligne pour une source téléchargée en cinquième. La sortie standard est désormais rendue
ligne à ligne, et les deux flux s'entrelacent dans l'ordre où ils sont écrits.

🔑 **Un message d'erreur qui ne nomme pas son objet coûte deux fois** : il n'aide pas sur le moment, et il
empêche l'enquête plus tard. Celui-ci a rendu inexploitable le journal du 15 novembre, où l'on cherchait à
savoir si le repli de la Convention européenne des droits de l'homme sur une copie locale venait d'un refus
de sa source — question à laquelle le journal ne pouvait pas répondre, alors qu'il contenait la réponse.

⚠️ **Ce que ce changement ne fait pas** : il ne rend pas la source joignable. Le domaine du Conseil de
l'Europe est derrière un défi anti-robot depuis le 20 août 2026, et la Convention est servie depuis une
copie déposée à la main — ce que l'état des bases annonce désormais, avec sa date de dépôt.

**Éprouvé** : six contrôles ajoutés au garde-fou du découpage du Journal officiel, avec un serveur local qui
refuse ; cinq mutants vus rouges chacun sur sa raison — le préfixe neutralisé dans chacune des trois
fonctions, le préfixe appliqué sans son cas sans source (crochets vides), et la garde qui protège un banc
remplaçant la sortie standard, sans laquelle le banc de la mise à jour LEGI tombe.

### Une alerte qui n'a pas pu être remise le dit — ce que la correction de la veille laissait passer — 23 novembre 2026

Les quatre scripts de mise à jour terminaient leur notification par `curl -fsS … > /dev/null 2>&1 || true` :
silencieuse, sortie jetée, code de retour avalé. Un canal injoignable, un jeton révoqué ou un refus de
l'hôte ne laissaient donc **aucune trace**, et le script continuait comme si l'alerte était partie. Le code
de retour est désormais lu, et un échec s'écrit « ALERTE NON REMISE » avec son code et le début du message
de l'outil, dans le journal du script.

**Ce qui a rendu ce défaut visible.** Une alerte « date du contenu LEGI illisible » a été journalisée le
15 novembre et n'a été vue que **huit jours plus tard**, par un autre canal. Le signalement avait
fonctionné ; c'est sa remise qui n'était pas mesurée. ⚠️ Savoir si cet envoi-là est arrivé n'est plus
possible : les journaux du serveur frontal ne remontent pas si loin.

**L'entrée de la veille ne couvrait que la moitié du défaut** : elle journalisait le renoncement quand le
*jeton* est illisible, et laissait le `|| true` du *curl*. Le cas corrigé était celui qu'on lisait dans le
code, pas celui qui se produit en service. Éprouvé dans les deux sens, avec témoin : sur un hôte
injoignable, canal configuré et jeton lisible, les quatre versions corrigées écrivent la non-remise et les
versions d'avant restent muettes.

`alerter()` continue de rendre 0 en toute circonstance : une alerte non remise est un défaut du canal, pas
de la moisson, et elle ne doit pas faire échouer une mise à jour qui a réussi.

### La clé Judilibre se cherche au même endroit des deux côtés, et une alerte qui ne part pas le dit — 21 novembre 2026

**Un seul secret était cherché à deux chemins par défaut différents.** `JUDILIBRE_KEY_FILE` valait
`/etc/selfjustice/judilibre.key` dans `update_judilibre.sh` et `~/.config/judilibre/keyid` dans
`build_judilibre_index.py` : sous un nom de variable unique, deux outils du même module ne lisaient donc pas
le même fichier sur une même machine. La rotation du 20 novembre a mesuré la conséquence — deux valeurs
distinctes pour un secret unique, celle du poste morte depuis le 4 août sans que rien ne le signale, parce
que rien ne reliait les deux emplacements. Les deux fichiers portent désormais la **même cascade dans le même
ordre** : la variable si elle est posée, sinon le premier des deux chemins qui soit lisible, sinon le chemin
du service — celui qu'un opérateur doit poser, et sur lequel l'échec se lira. Éprouvé dans les deux sens :
les deux implémentations rendent le même chemin, et la version d'avant reproduit la divergence.

**Une alerte qui ne peut pas partir le dit, au lieu de se taire.** Les quatre scripts de mise à jour
— `update_jade.sh`, `update_judilibre.sh`, `update_legi.sh`, `update_catalog.sh` — abandonnaient leur
notification par un `[ -n "$NTFY_URL" ] && [ -r "$NTFY_TOKEN_FILE" ] || return 0`, qui ne distinguait pas
« aucun canal configuré » de « canal configuré, jeton introuvable ». Le second est une panne, et elle s'est
produite : aucune alerte de la moisson Judilibre n'avait jamais pu partir tant que son jeton était cherché à
un emplacement invisible au service, et le silence des alertes ne prouvait rien. Un jeton illisible est
désormais journalisé comme tel. Le témoin de cette correction est mesuré : sur le même cas, la version
d'avant laisse son journal vide.

**Les déployeurs de SelfJustice et de SelfAct acceptent `--plan`.** Il contrôle tout — source, destination,
substitution du gabarit de domaine et ses deux gardes — en écrivant le fichier substitué dans un temporaire
qu'il jette ensuite : ce qui est annoncé est donc mesuré, pas prédit. Mesuré : zéro fichier écrit dans la
destination, puis la pose normale inchangée. ⚠️ Le drapeau est un **opt-in**, là où `deploy/my-self/deploy.sh`
fait du plan son défaut et demande `--appliquer` ; inverser le défaut de ces deux scripts ferait cesser de
déployer tout appelant déjà en place, sans qu'il le dise. L'écart est assumé, et sa raison est dans les deux
en-têtes.

### Le README du paquet `selfright-mcp` cesse d'annoncer qu'il n'est pas publié — 21 novembre 2026

`pypi.yml` refuse de publier tant que le README du paquet porte la phrase « pas encore publié sur
PyPI » : ce fichier **est** la page PyPI de la version publiée, et la réserve devait donc tomber dans
le commit tagué, pas après lui. Elle tombe ici.

La section « Installation » donne `pip install selfright-mcp` en premier et garde l'installation depuis
les sources pour qui suit `dev` ou veut contribuer. Mesuré après réécriture : le garde de `pypi.yml` ne
trouve plus la phrase, `twine check --strict` rend PASSED sur la roue et sur l'archive, et la
description longue embarquée dans la roue porte la commande d'installation sans la réserve.

Aucune autre surface du dépôt n'annonce le paquet comme non publié : la seule occurrence restante est
l'entrée du 12 octobre de ce journal, qui raconte la pose de cette réserve.

### Une release publiée hors de la branche servie est désormais vue — 21 novembre 2026

`check-versions.sh --publications` ne gardait qu'un sens : une version annoncée a-t-elle sa release.
Une release **en avance** sur l'arbre servi lui était invisible, et c'est une contradiction publique.
Mesuré ce jour : `selfdataguard-v0.9.1`, publiée la veille, n'avait pas son commit dans `main`, pendant
que le `modules.json` de `main` annonçait 0.9.0 — un visiteur lisait deux versions du même module selon
la page ouverte, et le contrôle restait vert. Les quatre autres releases du moment étaient dans `main`.

- Le volet `--publications` vérifie maintenant, pour chaque release qui existe, que son commit est un
  ancêtre de la branche servie — `main` par défaut, `VERSIONS_BRANCHE_SERVIE` pour l'ajuster. Le point
  de comparaison ne peut pas être la branche courante : sur `dev`, toute release y est par construction.
- Le délai commun s'applique : l'écart est **jaune** le temps que la promotion ait lieu, rouge au-delà
  de sept jours. Un écart frais est normal ; c'est son installation qui ne l'est pas.
- Le commit du tag est résolu en local, et par l'API quand le dépôt a été cloné sans ses tags.
- Si la branche servie est introuvable, chaque release est déclarée **non établie** au lieu d'être
  comptée conforme : un contrôle qui ne peut pas mesurer le dit plutôt que de rendre vert.

### Les CGU et le whitepaper de SelfAct entrent sous contrôle, et le tableau d'architecture revient sur sa source — 21 novembre 2026

`check-versions.sh` rendait vert sur 75 porteurs pendant que SelfAct en annonçait deux autres en 0.1.3 :
`TERMS.md`, qui sont les conditions d'utilisation publiées, et la clé `version` du whitepaper, qui gouverne
les métadonnées du `.docx` servi à côté. Le contrôle ne les voyait pas, faute d'être déclarés — un porteur
absent du manifeste et un porteur juste rendent la même couleur.

- Les deux portent désormais `0.1.4` **avec le mot de statut**, qu'une ligne déclarée de SelfAct doit
  contenir puisque le module déclare un `statut` : corriger le seul numéro aurait fait rougir le contrôle.
- Le `.docx` du whitepaper est **régénéré** par `scripts/whitepaper-docx.sh` ; sa propriété `version` suit
  le YAML du `.md` et ne se corrige pas à la main. Le binaire reste hors de portée de `check-versions.sh`,
  qui lit des lignes de texte : c'est pourquoi le `.md` est déclaré et lui non.
- Les deux ancres neuves sont **éprouvées**. Une version fausse, puis le mot de statut retiré, font rougir
  le contrôle sur chacune, et le message nomme le fichier ; l'arbre est rendu à l'identique par empreinte
  après chacun des quatre cas. Un porteur déclaré qu'on n'a pas vu faire rougir n'est pas un porteur lu.
- `docs/architecture/CURRENT_ARCHITECTURE.md` affirme « Source des versions : `modules.json` » et en
  divergeait pour les **sept** modules. Ses lignes sont réécrites depuis le manifeste et non à la main :
  SelfDataGuard est passé de 0.9.0 à 0.9.1 pendant la préparation du lot, ce qui a périmé une liste relevée
  deux heures plus tôt. Le fichier n'est pas déclaré porteur — le mettre sous contrôle produit onze
  signalements, dont quatre portent sur des phrases historiques (« depuis la 0.6.0 ») : une heuristique sur
  la prose mesure le style, pas une propriété.

`check-versions.sh` : 77 porteurs de 7 modules, 29 disent le statut.

### SelfRecover-Lite — le whitepaper est publié, avant tout code — 11 novembre 2026

`bi-self/selfrecover-lite/` porte le whitepaper v1.0 (français et anglais, `.md` et `.docx`) et un README : la
conception de SelfRecover-Lite, pour le site qui garde l'e-mail. Une récupération y exige le lien reçu par e-mail
**et** un navigateur que le client a enregistré (le témoin) ; sans lui, un mot facultatif ou un recours humain, toujours
avec le lien. Le document décrit le mécanisme, les variantes écartées, le modèle de menace, les limites et les
antériorités. **Aucune implémentation n'est publiée** : le code viendra après le plan du module.

Les textes de SelfRecover qui décrivaient l'ancien mode « Lite » de la v0.1.1 (retiré le 18 août 2026) sont réécrits :
la section « Deux modes d'adoption » des README devient « Deux formes », le comparatif `tools/comparison.html` compare
le reset classique, SelfRecover-Lite et SelfRecover sur 11 adversaires, la ligne 14 des whitepapers et la démo
`bi-self-duo` renvoient à la nouvelle conception. Aucune version ne bouge.

### SelfJustice 0.4.5 — une fenêtre d'incréments JADE qui a roulé n'est plus prise pour un trou — 11 novembre 2026

La collecte quotidienne du fonds JADE a refusé d'écrire deux soirs de suite, les 9 et 10 novembre, laissant
la jurisprudence administrative figée au 7. Sa garde compare le plus ancien incrément publié par la DILA au
dernier appliqué en base : quand le premier est postérieur au second, ce qui les séparait a pu disparaître, et
avancer le point de reprise par-dessus rendrait la lacune indétectable. Rien n'avait pourtant disparu : la
fenêtre d'incréments avait seulement roulé.

- **Ce qui purge la fenêtre est la republication du fonds global, pas l'âge des incréments.** Mesuré du 8 au
  11 novembre : un global est paru le dimanche 8 à 11:23, et le même soir la fenêtre ne publiait plus rien —
  l'incrément de la veille avait disparu à 26 heures d'âge, alors que celui du lundi vivait encore
  trente-trois heures après sa parution. L'en-tête
  de `build_jade_db.py` affirmait que le global de JADE porte la même date figée que celui de LEGI — la DILA le
  republie, à une cadence qu'elle n'annonce pas.
- `build_jade_db.py` retient désormais la dernière lecture **rattrapée** de la fenêtre — un passage qui l'a lue
  entière et a appliqué tout ce qu'elle portait, fenêtre vide comprise — **et le nom du fonds global publié ce
  jour-là**. La collecte reprend quand le plus ancien incrément publié est né après cette lecture et que le
  global n'a pas été republié depuis. Sinon le refus tient.
- **Une lecture qui n'a pas rattrapé la fenêtre ne prouve rien** : ancrer la preuve sur toute lecture, même
  refusée, refermerait un vrai trou en quelques nuits, chaque refus repoussant l'ancre jusqu'à ce que les
  incréments suivants soient tous nés après elle.
- **Une fenêtre vide n'ouvre plus de droit à prouver, elle en hérite.** Elle ne dit pas ce qu'elle portait avant
  d'être purgée : elle ne vaut lecture rattrapée que si une telle lecture existe déjà, et que le fonds global
  n'a pas changé depuis elle ou qu'elle est assez récente pour que la purge tombe entre deux passages
  consécutifs. Sans cette condition, **une seule nuit manquée la veille d'une republication faisait perdre un
  incrément en silence** : la fenêtre vide du lendemain posait une ancre neuve sous le nouveau global, et le
  passage d'après accordait la preuve par-dessus l'incrément que personne n'avait vu.
- **Le pilote alerte aussi quand la collecte réussit sans rien rapporter.** `update_jade.sh` ne comparait l'âge
  du fonds au seuil de sept jours que sous « source injoignable ». Si la DILA renommait ou déplaçait ses seuls
  incréments en gardant son fonds global, la fenêtre paraissait vide, le collecteur sortait en 0, et rien ne
  sonnait — sans limite de durée. Une source qui cesse de publier prenait le même chemin.
- **« Né après la lecture » ne suffirait pas non plus**, et c'est la condition du global qui ferme ce trou : un
  incrément peut paraître après une lecture et disparaître avant la suivante, et la fenêtre du lendemain ne
  porterait alors que des incréments nés après l'ancre. La seule condition de temps accorderait la preuve
  par-dessus la lacune. Comme la republication du global est la seule purge mesurée, un global inchangé établit
  que la fenêtre n'a rien perdu entre les deux lectures — ce que la borne de 25 heures ne pouvait pas établir,
  puisqu'elle borne l'intervalle entre deux lectures et non la durée de vie d'un incrément.
- La preuve expire au bout de 25 heures, soit 45 minutes de marge sur la cadence du timer et sa dispersion. Une
  nuit manquée annule donc la preuve et le refus revient : la borne est une prudence, pas une profondeur de
  fenêtre mesurée.
- L'ordre que donnait le refus était impraticable : rejouer le fonds global écrit le point de reprise à minuit du
  jour du dump, et le premier incrément qui suit est toujours postérieur à ce minuit, donc la reprise
  automatique retombait sur le même refus. Le message nomme maintenant le global **et** les incréments de la
  fenêtre dans un seul appel.
- `fonds_publie()` — l'ancienne `diffs_disponibles()`, qui rend désormais aussi le nom du fonds global — refuse
  un index qui ne nomme ni incrément ni global, en source indisponible. Une
  page de courtoisie servie en HTTP 200 rendait la même liste vide qu'une vraie fenêtre vide ; depuis que la
  fenêtre vide fait preuve, cette confusion en ferait une preuve tirée d'une source qu'on n'a pas lue.
- Le banc `sanity_jade_collecteur.py` éprouve ces propriétés sur des fenêtres fabriquées, dont l'incident,
  reproduit en trois passages. Le cas du trou réel reste refusé, et le banc asserte désormais la raison de ce
  refus : les incréments de cette fenêtre sont nés avant la dernière lecture rattrapée.

### Outils de SelfRecover — l'ancienne copie de la porte « appareil » est retirée — 10 novembre 2026

`bi-self/selfrecover/tools/reference/device_handlers.php` venait de la démo supprimée en août : rien ne l'incluait,
aucun banc ne l'exécutait, et la comparaison pour laquelle on la gardait avait eu lieu. Elle portait encore le
comportement que la 0.13.4 corrige (un défi rangé pour tout appareil inconnu), dans un dossier nommé « référence » où
un intégrateur pouvait la recopier. Le récit de la prise de compte du 13 août 2026, qu'elle gardait, est dans
`src/Titulaire.php`, le modèle de menace et ce journal ; l'historique Git garde le fichier.

### SelfRecover 0.13.4 — la demande de défi ne range plus rien pour un identifiant mal formé ou inconnu — 10 novembre 2026

Correctif d'un déni de service signalé par un joueur du lab CTF. `Device::ouvrirDefi()` se joint sans session ni
secret, et rangeait un défi pour n'importe quel identifiant d'appareil, de n'importe quelle taille, cinq minutes
durant. Mesuré sur la 0.13.3 : 200 identifiants inconnus de 1 Mo écrivent 200 Mo en 0,63 s, sans un refus. Aucune
rupture de contrat : ni la signature de `Device` ni `StorageInterface` ne changent.

- **L'identifiant passe d'abord par la forme qu'impose l'enrôlement** (`Device::estIdentifiantAppareil()`, désormais
  la seule définition pour les deux méthodes). Hors de cette forme, la demande est refusée
  (`appareil.identifiant_invalide`). Un appareil enrôlé a forcément cette forme : aucun titulaire n'est coupé.
- **Un défi n'est rangé que pour un appareil enrôlé.** L'inconnu reçoit un défi de même forme, que rien ne retient,
  et la réponse ne dit pas s'il existe. La purge des défis expirés ne tourne plus que quand un défi est rangé.
- **Ce qui reste, déclaré** : un chronomètre distingue le défi rangé de l'autre, ce qui suppose de deviner un
  identifiant tiré au hasard par le navigateur ; qui en tient un fait encore écrire une ligne par appel, et seul un
  frein devant la route borne ce débit. La porte ne reçoit toujours pas l'adresse du client et ne compte aucun échec
  de signature : c'est l'objet de la 0.14.0, qui change la signature des deux méthodes.

Mesuré : `sanity_device` passe à 37 cas ; contre la 0.13.3, il rougit sur 5 (32/37), dont l'identifiant de 1 Mo et
les deux cents inconnus (203 défis rangés). Un canari neuf débranche les deux gardes et exige le rouge sur ces deux
cas ; rejoué par `check-canaris.sh` avec celui de l'enrôlement, chacun plante et rougit comme il l'annonce.

### La CI `structure` ne joue plus que les modules qu'un envoi touche — 9 novembre 2026

Chaque envoi rejouait les 185 étapes de charge du dépôt entier, réparties sur deux jobs seulement : 4 h 54 et
5 h 30 aux deux derniers passages verts, alors qu'une tâche sur une machine de GitHub s'arrête au bout de 6 h.

- `scripts/ci-modules.sh` porte la table : quels chemins appartiennent à quel module, et de quels modules dépend
  chaque groupe. Le lab charge SelfDataGuard, SelfRecover et SelfModerate et porte les bancs de SelfModerate ; deux
  bancs de SelfRecover chargent SelfDataGuard. Le job `modules` lit le diff de l'envoi et en tire les groupes à
  jouer. Un push sur `main` suit la même règle. Un chemin que la table ne range nulle part, ou un changement de la
  CI elle-même, joue tout ; `workflow_dispatch` accepte des groupes nommés, ou `tout`.
- `transverse` tourne à chaque envoi. Les groupes `selfdataguard`, `selfrecover`, `couplage`, `lab` et `selfright`
  ne tournent que si l'envoi touche un module dont ils dépendent ; les plus longs se découpent en lots parallèles.
  Aucune étape n'est retirée ni modifiée.
- 🔑 **Quatre bancs lisent hors de leur module et reviennent donc dans `transverse`** : les constructions de
  SelfRecover (qui parcourent la racine du dépôt), la purge des sessions de la démo SelfDataGuard (qui asserte sur
  son unité systemd), les variables documentées du serveur MCP et les promesses des README de SelfModerate (qui
  assertent sur des `.md`). Rangés dans un job de groupe, ils cessaient de tourner quand le chemin qu'ils gardent
  changeait — un envoi touchant `deploy/` ou un `.md` rendait vert sans les avoir joués. Les deux canaris qui les
  gardent suivent leur banc.
- Le job final `structure`, contrôle exigé sur `main`, rend vert si chaque groupe choisi a rendu `success` et
  chaque groupe écarté `skipped`. Un garde du transverse vérifie que chaque job du workflow suit la table.
- La préparation PHP (version, extensions, plafond de 256M, autoload du lab) ne s'écrit plus qu'à un endroit,
  `.github/actions/preparer-php/`, que `scripts/check-paths.sh` lit désormais avec les workflows.
- Chaque job porte un plafond de 120 minutes, là où le workflow n'en portait aucun. Le fichier dit pourquoi ce
  chiffre n'est pas une mesure : aucune durée par job n'est connue avant le premier run réel, et un plafond serré
  rendrait le contrôle exigé rouge pour une raison étrangère au fond. À resserrer sur la mesure de ce premier run.
- `demo/selfdataguard/tests/sanity_sessions.php` arrête ses deux serveurs `php -S` à toute sortie, et plus
  seulement à sa fin normale : un banc tombé en route les laissait tourner. Un canari fait tomber le banc et exige
  qu'aucun serveur ne reste.

### SelfJustice 0.4.4 et SelfAct 0.1.4 : ce qui reste à dire juste, avant le passage du 15 novembre — 4 novembre 2026

Les constats que la relecture de la 0.4.3 avait laissés pour après sa pose, ceux de la relecture de ce lot, et le
registre des textes.

- **« Opposable »** ne se dit plus pour la Cour de cassation :
  - à une date antérieure au début de sa propre couverture, ou quand l'index ne déclare aucune couverture pour elle ;
    sans juridiction, la réserve ne la range plus parmi celles que l'amont n'interroge que nommées ;
  - à une date plus récente que `CC_DELAI_PUBLICATION_JOURS` (60 jours) : une décision récente peut ne pas être
    encore publiée. Le seuil vient de la mesure du 04/11 sur l'index servi : décisions `cc` de 2026 publiées à
    90,8 % sous 15 jours, 96,4 % sous 30, 97,8 % sous 60, mesurées sur `update_date`, qui peut dater une mise à
    jour plus tardive que la première publication.
- **Une date à venir** reçoit une réponse ferme, quelle que soit la juridiction et même quand la base amont ne
  répond pas : aucune décision ne peut la porter. Un jour de marge tient compte de l'outre-mer, puisque le serveur
  compte en UTC.
- **Une panne de l'amont** ne se décrit plus par « l'index, qui couvre cette date » quand le dernier fonds ouvert
  commence après elle. Le bras par défaut de la réserve, qu'aucun chemin connu n'atteint, ne conclut plus, et le
  banc vérifie qu'il ne sort pas.
- **Un jour figé mal formé** (`SELFJUSTICE_JOUR`) retombe sur le jour réel au lieu de lever une erreur.
- **La consultation d'article** ne s'effondre plus sur les grands codes : depuis la 0.4.3, la recherche d'un numéro
  recyclé reparcourait tout le code du travail pour chaque version de chaque article, et la route rendait 502 après 30 s
  (06/11, sur L1152-1, R6323-10, L1234-1). L'ordre de la jointure est imposé (`CROSS JOIN`), et la construction de la
  base pose ses statistiques d'index (`ANALYZE`), qui manquaient. Un banc lit la forme du plan sur une base sans
  statistiques.
- **La sentinelle** juge la jurisprudence sur le compteur de Judilibre seul (`par_source.judilibre`), le cite dans
  ses alertes, et signale sa baisse même quand JADE la compense. JADE, qui partage la table et avance chaque soir,
  masquait un Judilibre figé derrière une date avancée.
- **`update_judilibre.sh`** compte ce que Judilibre écrit : un ajout de JADE pendant le passage ne fait plus taire
  l'alerte « sans nouveauté ». Une erreur de lecture de la base sort en échec au lieu de devenir un zéro ou de se
  confondre avec une base sans colonne `source`, et l'alerte d'échec ne prétend plus avoir restauré l'index.
- **Les bancs** demandent un port libre au système, refusent un port déjà servi et exigent que leur serveur soit
  vivant : sur un poste où Tor écoute sur 9050, douze d'entre eux pouvaient parler au serveur d'un autre.
  `test_jurisprudence.py` ne mesure plus un chemin voisin de celui qu'il nomme.
- **Registre** :
  - les textes de MySelf tutoient le lecteur (messages du calcul d'échéance de SelfAct, deux messages de l'API) ;
  - l'avertissement « contenu généré par une IA » de la page de SelfJustice devient impersonnel : l'IA lit aussi
    cette page, et chaque « tu » y désigne l'IA ;
  - les IA de SelfJustice et de SelfAct vouvoient l'utilisateur et le tutoient s'il le demande. Leurs phrases
    modèles passent au vouvoiement, y compris les messages d'export et de clôture que l'IA reproduit mot pour mot.
    Une consigne destinée à l'IA, glissée dans le message de clôture finale, en sort ;
  - les courriers de SelfAct à un tiers restent au vouvoiement.
- La bannière et les pieds de page de SelfAct, et l'en-tête comme le pied de `directives.md`, portaient leur
  version sans être contrôlés : ils sont déclarés à `check-versions.sh`.

### SelfJustice 0.4.3 : le rafraîchissement Judilibre repart de ses propres juridictions — 3 novembre 2026

`build_judilibre_index.py --depuis auto` calculait sa date de reprise sur toutes les juridictions de la
table `decisions`, que le collecteur JADE partage depuis la 0.4.0. Le fonds éteint de la Cour de
discipline budgétaire (dernière décision le 19/04/2000) fixait donc le début de la fenêtre : chaque
rafraîchissement remoissonnait les cours d'appel et la Cour de cassation depuis le 20/03/2000. Sur un
tel volume, l'amont refuse une partie des tranches anciennes (`circuit_breaking_exception: Data too
large`), la moisson se déclare incomplète et la date de synchronisation ne progresse plus. L'index
continuait de recevoir les décisions récentes, mais `/status` annonçait un retard depuis le 1er octobre.

- La reprise ne lit plus que les juridictions de `JURIDICTIONS` (`cc`, `ca`), et écarte une décision
  datée après le jour du passage, comme le fait déjà la couverture de l'API.
- Une juridiction moissonnée absente de l'index n'est plus remplie par le rafraîchissement, qui ne lui
  apporterait que la fenêtre récente : le passage la nomme au journal et sort en 4. `update_judilibre.sh`
  garde alors l'index comme en 3, mais son alerte demande une moisson complète (sans `--depuis`) au lieu
  d'annoncer un rattrapage au passage suivant. L'effacement des tranches à refaire se borne aux
  juridictions remoissonnées. Le moissonneur et son enveloppe se posent ensemble : l'enveloppe
  précédente restaurerait l'index sur un 4.
- `tests/test_reprise_judilibre.py`, branché dans `structure` : il rejoue les dates de l'index servi,
  puis lance le vrai moissonneur contre un amont simulé (juridictions interrogées, début de fenêtre,
  tranches conservées, code de sortie, marqueur). Il rougit sur le code précédent (fenêtre ouverte le
  20/03/2000).

### SelfJustice 0.4.3 et `selfright-mcp` 0.4.7 : trois réponses qui en disaient plus que ce qui était établi — 3 novembre 2026

Corrections de la relecture du lot, avant sa publication.

- **Recherche LEGI** : quand les mots cherchés ne figurent que dans une version qui ne s'applique pas,
  celle-ci n'est plus présentée sous l'état de la version applicable avec son propre extrait. La version
  applicable ne prend sa place que si elle porte aussi ces mots, et avec son extrait à elle ; sinon le
  résultat reste rangé hors du droit applicable et nomme la version qui s'applique (`version_applicable`),
  que le client MCP affiche.
- **Vérification d'une référence** : pour un tribunal judiciaire ou de commerce, que l'index ne porte pas,
  une absence n'est plus rendue quand aucune source n'a été consultée — sans date, ou quand la base amont
  n'a pas répondu. La réponse est « indéterminée » (503), comme pour toute vérification impossible.
  Le client MCP y ajoute, quand la date fournie était mal formée, qu'elle n'a pas été transmise et que
  l'outil est à rappeler avec une date au format AAAA-MM-JJ.
- Le message « clé Judilibre absente » borne ce qui reste vérifiable aux juridictions que l'index
  moissonne ; la description de l'outil MCP et l'aide de l'API nomment `tj` et `tcom`.
- Bancs : `test_applicabilite.py` et `test_sonde_amont.sh` portent ces cas, vus rouges sur le code
  précédent. Le cas qui exigeait l'état « en vigueur » pour des mots absents de la version applicable
  est inversé.

### SelfRecover et SelfDataGuard : la doc rejoint le code publié — 1er novembre 2026

Aucune version ne monte : rien ne change dans ce que le code décide.

- **Le lecteur est tutoyé partout** : docblocks, commentaires, messages des outils et textes des
  démos de SelfRecover, de SelfDataGuard et de SelfRecover-LUKS.
- **SelfRecover** :
  - les README disent que la passphrase tirée suit la langue du déploiement ; seule
    `Recovery::engendrerPassphrase()`, appelée sans langue, tire dans la liste anglaise ;
  - le message `l2.suspendu` nomme aussi la demande d'arbitrage, « si ce service en propose une » ;
  - le docblock d'`estCodeDeRetour()` et le modèle de menace disent ce qu'apprend qui tient un code
    d'avant quand un plafond saturé refuse les autres : que son code en est un, sous une fenêtre
    ouverte. Il n'ouvre rien sans le mot mémorisé ;
  - le docblock de `PREFIXE_L3_OUVRIR` dit ce que l'étiquette compte : tout le service, le nom tapé
    et l'adresse, chacun sous HMAC ;
  - `sanity_escalade` passe à 271 cas : un lot émis par le demandeur pendant la fenêtre ne réarme
    pas le compteur des codes d'avant. Le contrôle jumeau de la réussite au niveau 1 manquait ; son
    canari est vu rouge.
- **SelfDataGuard** :
  - `RecoveryTickets`, `EscrowArbiter`, les README et le journal de la 0.8.0 annonçaient un pont
    et un arbitre livrés par SelfRecover : il n'y en a pas, et la doc dit ce que l'intégrateur écrit ;
  - le whitepaper décrit la 0.8.0 — le ticket de la récupération (§3.5), la règle 15 (§7), la
    roadmap — et le modèle de menace compte le ticket parmi les entrées non fiables ;
  - le décompte du README est remesuré, suite par suite : 679 cas sur 13 suites.
- Le journal range les 0.13.x de SelfRecover sous leurs titres de publication.

### Le squelette de MySelf-Live quitte le dépôt — 16 octobre 2026

`tools/build-myself-live/` décrivait la construction et la signature d'une image ISO qui n'a jamais
été produite : sa clé de signature était un emplacement réservé, sa liste de signataires était vide.
Depuis le 5 octobre, plus aucun texte du dépôt ne le citait.

### SelfJustice 0.4.3 et `selfright-mcp` 0.4.7 : une réponse ne se présente plus comme vérifiée quand elle ne l'est pas — 15 octobre 2026

Un audit du lot, mené avant son envoi, a cherché les réponses qui portent toutes les marques de la
vérification et disent pourtant faux. Il en a trouvé ; ce qui suit les corrige.

**Une recherche qui n'a pas eu lieu.** Sans clé Judilibre, avec un amont injoignable ou une date mal formée,
`rechercher_jurisprudence` répondait « aucune décision ne correspond », avec la consigne de le dire à
l'utilisateur. Il dit désormais que la recherche n'a pas pu se faire. L'API refuse en 400 une date qui n'est
pas au format `AAAA-MM-JJ`, et le client affiche la réserve de l'index quand une combinaison ne peut rien
rendre.

**Une base figée.** La fraîcheur se jugeait sur la seule date de synchronisation : un cron qui tourne à
l'heure sur un contenu arrêté s'affichait « cadence tenue ». C'est la panne des treize mois, que le README du
paquet raconte. Le client confronte maintenant le contenu à la synchronisation, et annonce « contenu figé »
au-delà de 31 jours d'écart.

**Un état qui ne se lit pas.** Quand `/status` échouait, le bandeau de fraîcheur disparaissait sans un mot ;
il dit désormais que la fraîcheur n'a pas pu être vérifiée. Côté API, une base absente ne fait plus tomber
`/status` en entier : les autres blocs répondent. `statut` ne lève plus d'exception sur un bloc nul : il dit
la base absente ou illisible, sans lui chercher de fraîcheur, et alerte l'exploitant, jurisprudence comprise — l'API ne distingue pas
une base qu'on n'a pas encore construite d'une base de production disparue.

**Une date de contenu qui n'en était pas une.** La base européenne était datée du jour de chaque passage,
même quand sa construction échouait. Elle se construit désormais sur une copie, qui ne remplace la base
servie qu'une fois ses articles témoins conformes — contrôlés aussi quand une source échoue —, et sa date
de contenu est celle de la plus récente source relue sur le réseau : elle n'avance plus quand aucune ne l'a
été, ni pour une source servie depuis une copie locale. Comme une source peut échouer pendant que les autres se rafraîchissent, le client
juge source par source ce que `/status` déclare : un texte servi depuis une copie déposée à la main porte sa
date de dépôt, et une source dont la reconstruction échoue depuis plus d'un mois est signalée. Une date LEGI
illisible ne devient plus la date du jour : le marqueur garde la précédente, et l'exploitant est alerté.

**Une absence affirmée trop vite.**

- Un mot « absent de l'index » n'était cherché que dans les sommaires, sans juridiction ni dates. La
  vérification suit maintenant le périmètre de la recherche, et le dit.
- `verifier_jurisprudence` disait d'une décision administrative absente « elle y figurerait », dans un fonds
  qui n'en porte qu'une sélection. La réserve le dit désormais.
- Sans juridiction, la borne de l'index se prenait sur des fonds arrêtés en 2000 et en 2009, et Judilibre,
  qui ne porte que l'ordre judiciaire, tranchait pour l'ordre administratif : un jugement de tribunal
  administratif ressortait « opposablement introuvable ». Seuls les fonds vivants bornent l'index, et
  Judilibre n'est plus interrogé pour une juridiction administrative. Il l'est dès qu'une date est annoncée
  et que rien ne lui correspond localement — une moisson n'est pas exhaustive —, toujours avec un filtre
  explicite : sans juridiction, il ne cherche que dans la Cour de cassation. La réserve ne conclut que pour
  la juridiction interrogée : opposable pour la Cour de cassation, que Judilibre diffuse en entier ; bornée à
  ce qu'il diffuse pour les cours d'appel ; sans valeur de preuve pour l'ordre administratif. Les tribunaux
  judiciaires et de commerce, que l'index local ne porte pas, se vérifient désormais par leur nom, auprès
  de l'amont. Une date antérieure au premier fonds de l'index ne prouve jamais rien, une page de résultats
  qui n'épuise pas l'amont non plus, et un amont qui ne répond pas laisse l'absence probable, jamais
  établie. ⚠️ Chaque vérification datée sans correspondance locale coûte un appel Judilibre, sur la clé de
  l'instance.
- Une date qui n'existe pas (`2026-02-30`) est refusée, comme une date mal formée ; une décision datée dans
  l'avenir ne fait plus la borne de la couverture.
- Une juridiction mal écrite est refusée comme un argument (400), au lieu d'être présentée comme une panne ;
  « CA » en capitales vaut « ca ».

**Un autre article que celui demandé.** La référence n'était pas encodée dans le chemin : « 8/2 » servait
l'article 8. Le client l'encode, l'API décode aussi les segments d'un article européen, et refuse une
référence coupée par un « / » non encodé au lieu d'en servir le début.

**Un article servi, introuvable par ses mots.** L'index plein texte excluait les versions sans état que l'API
sert comme version courante : 286 sur la base servie au 15 octobre. Il les porte, hors des lignes
sentinelles. Et quand deux versions d'un même article répondent à la recherche, c'est la version applicable
qui ressort, au rang de la mieux classée : une version morte de trente-six caractères passait devant au
score. Si la fenêtre lue ne la contient pas, elle est cherchée par son numéro (voir l'entrée du 3 novembre
pour le cas où elle ne porte pas les mots cherchés).

**Ce que le dépôt affirmait.**

- Le README du paquet présentait `pip install selfright-mcp` comme disponible, alors que le paquet n'est pas
  publié et que son nom reste libre. Il redit l'installation depuis les sources, et `pypi.yml` refuse de
  publier tant que cette réserve y figure.
- `pypi.yml` ne jouait aucun banc. Il exige désormais que le commit tagué ait passé `structure`, et installe
  la roue construite dans un environnement neuf pour vérifier que son point d'entrée annonce les douze outils.
- Les README de SelfJustice disaient 0.4.2 sous un badge 0.4.3, et PHP-FPM 8.2 pour une configuration en
  8.4. Leur ligne de statut entre sous `check-versions.sh`.
- L'adresse de l'instance — ni son URL, ni son nom d'hôte dans une erreur TLS — ne part plus dans les
  messages d'erreur rendus au modèle, et `gabarit_document` ne dit plus « injoignable » d'une instance qui
  répond sans gabarit.
- `sanity_texte_decision.py`, que la CI lance, plantait sur une fonction ajoutée au client, et
  `test_applicabilite.py` n'était pas joué par la CI. Le premier passe, le second y entre.

Chaque cas a été vu rouge avant le correctif : `test_mcp_reponses.py` et `test_update_legi.sh`, neufs ;
`test_sonde_amont.sh`, `sanity_fraicheur_bases.py` et `test_applicabilite.py`, étendus.

⚠️ **La pose reste double, et s'élargit** : `update_legi.sh` et `build_eu_db.py` rejoignent les outils
planifiés à poser à la main, **dans le même geste** — le nouveau script de synchronisation suppose que la
construction contrôle ses témoins avant de rendre le code 2. `extract_selfjustice_db.py` se pose avant
`audit_articles.py`, qui en importe la liste des états.

D'autres constats de cet audit, de robustesse et d'exposition, restent à traiter dans un lot suivant.

### SelfJustice 0.4.3 — un article se dit applicable selon sa période, plus selon son seul état — 14 octobre 2026

**Le chiffre « en vigueur » de `/status` passe de 683 080 à environ 693 141.** C'est une correction, pas une
croissance de la base : l'ancien compte était faux. Ce compte dépend désormais du calendrier — il bouge le
jour où une version entre en vigueur, sans que la base change —, et la sonde de fraîcheur, qui le lisait
pour juger qu'une base avait été refaite, l'écarte de son empreinte (voir plus bas).

L'API ne calculait jamais si un article s'applique. Elle rendait `en_vigueur` égal à `etat === 'VIGUEUR'` :
les dates étaient servies, jamais comparées. Or l'état LEGI nomme le dernier événement subi par une version,
pas son applicabilité, et Légifrance ne l'affiche d'ailleurs pas — elle affiche une fenêtre de dates. Mesuré
sur la base servie le 12 octobre : quelque dix mille articles applicables annoncés « PLUS EN VIGUEUR », dont
l'article 8 du code de procédure pénale, applicable jusqu'au 1er janvier 2029 ; à l'inverse, des articles qui
n'entreront en vigueur qu'en 2027 annoncés « EN VIGUEUR depuis ».

**Plus grave que le libellé, le mauvais texte était servi.** À défaut de version `VIGUEUR`, le sélecteur
prenait la `date_debut` la plus récente — qui peut être dans le futur. L'article 10 du même code servait sa
version de 2027 ; l'article 13 d'un arrêté de 2012 servait une ligne sentinelle datée 2999, un article qui en
modifie d'autres, à la place du texte en vigueur que la base possédait. Le sélecteur ne fait plus qu'une
passe, ordonnée par l'applicabilité.

**Plus caché encore, l'index de recherche.** Il ne retenait que l'état `VIGUEUR` : quelque vingt mille
versions en abrogation ou en entrée en vigueur différée étaient introuvables par leur texte, l'article 8 du
CPP en tête. Il porte désormais toutes les versions vivantes, et c'est la requête qui juge, au jour, ce qui
s'applique — un index figé à sa date de construction perdrait les articles qui entrent en vigueur entre deux
synchronisations. ⚠️ L'index ne se refait qu'à la synchronisation suivante après la pose.

**La règle était recopiée en quinze endroits** — la recherche par numéro, le détecteur de numéros recyclés,
le compte de `/status`, le sélecteur, le tri des alternatives, la réponse, l'index, le tri de la recherche dans
le client MCP, l'outil d'audit. Elle n'a plus qu'une définition, `legi_sql_applicable()` : la période décide,
et seuls trois états — `VIGUEUR`, `VIGUEUR_DIFF`, `ABROGE_DIFF` — peuvent désigner une version vivante. Sans
cette liste, la sentinelle `2999-01-01` d'un article périmé ou annulé se lirait comme une perpétuité.
Écrite pour qu'un état vide ne disparaisse pas de l'ancien droit : la recherche « ancien droit » était
aveugle aux 241 785 versions sans état (au 12 octobre).

**Zone sensible, route existante** : le *sens* du champ `en_vigueur` de `/api/legi/article` change — il
disait faux. Un champ `applicabilite` s'y ajoute (`en_vigueur`, `pas_encore`, `plus_en_vigueur`,
`sans_etat`), et chaque résultat de `/api/legi/search` porte désormais `en_vigueur`. Une version sans état
déclaré n'est plus annoncée morte : la DILA n'en dit rien, et le dire « plus en vigueur » affirmait une
abrogation que la source n'affirme pas.

**Côté client MCP** (dans la 0.4.7, non publiée) : il présente ce que l'API a établi au lieu de le déduire
de l'état, en cinq cas au lieu de deux. Il ne promet jamais une abrogation — 3 074 des 10 004 articles en
abrogation différée seront *remplacés* à leur terme, pas supprimés. Et il n'écrit plus `None` dans un texte :
`dict.get(clé, défaut)` ne prend son défaut que si la clé manque, si bien qu'une valeur nulle sortait telle
quelle — « (état : None) », et « base au None » sur toute instance qui n'a pas encore écrit sa date de
synchronisation, c'est-à-dire chez quiconque vient de monter la sienne.

`tests/test_applicabilite.py` fait juger les mêmes lignes à l'API, à la recherche, à l'outil d'audit et au
client : **rouge sur 22 contrôles avant le correctif, vert après**. Son jeu est fait de lignes réelles
extraites de la base servie, et sa date est figée, parce qu'un témoin adossé au jour courant se périme à la première
échéance qu'il porte.

**Un audit du lot a trouvé ce que le premier jet cassait, et tout est repris** :

- **Trois ordres de sélection coexistaient**, chacun faux à sa manière : l'un rangeait une version sans état
  *sous* les versions mortes — l'article 41 d'un texte de 2014 servait son abrogée de 2017 au lieu de sa
  version de 2023 —, un autre faisait passer une sentinelle 2999 devant la version abrogée qu'elle masquait
  (l'article 135 d'un texte de 2008, et 80 groupes comme lui). Un seul ordre désormais,
  `legi_sql_ordre_version()`, pour le sélecteur, les alternatives et l'ancien droit.
- **La sonde de fraîcheur perdait son alarme.** Son empreinte prenait tous les compteurs du bloc LEGI, donc le
  compte « en vigueur » — qui bouge 16 jours d'ici fin décembre, dont le 1er novembre, jour de
  synchronisation. Un marqueur qui avance sur une base inchangée, la panne des treize mois, serait passé en
  silence. Ce compteur est nommé et sort de l'empreinte.
- **La recherche ne disait pas ce qu'elle rendait.** Chaque résultat porte maintenant `applicabilite`, et le
  client MCP range ses résultats en quatre blocs au lieu de deux : un texte qui ne s'applique qu'en 2027 n'est
  plus présenté « utile pour des faits antérieurs ».
- **La page que lisent les IA ordonnait encore de juger sur l'état** — « si un article est abrogé, ne pas
  l'utiliser » —, ce qui écartait l'article 8 du CPP. Elle dit désormais de lire `applicabilite`, ce que permet
  chacun des quatre cas, et que 2999 et 2222 ne sont pas des échéances.
- **Les listes d'états sont confrontées pour de bon** : l'outil d'audit reprend celle de l'outil d'extraction
  au lieu de la recopier, et le banc exige que les deux ensembles, PHP et Python, soient égaux — un état ajouté
  d'un seul côté y rougit.

⚠️ **La pose sera double.** L'API passe par le déployeur ; les outils planifiés — l'extraction, l'audit, la
sonde — ne sont posés par aucun script du dépôt, et ceux qui tournent sur l'instance datent du 27 août. Sans
leur pose, l'index ne gagnera jamais les versions différées.

Restent hors de ce lot : le titre d'un texte choisi sur l'état seul (429 textes), et l'outil d'audit,
qui cherche un article par son numéro sans son code et ne peut donc départager deux homonymes.

### `selfright-mcp` 0.4.7 — le paquet part sur PyPI, et quatre refus cessent de se faire passer pour des pannes — 12 octobre 2026

Première mise sur index public. Ce que la préparation a trouvé pèse plus que la publication elle-même.

**Un refus de l'amont arrivait vide.** Sur une réponse 404, le client remplaçait le corps de l'API par
deux clés et jetait son `ok: false`, son `error` et son `hint`. Or SelfAct refuse en 404 : le refus
écrit dans `actes_pour_situation` ne pouvait donc jamais partir, et son rendu normal annonçait
« 0 acte(s) » — un modèle en concluait qu'aucune démarche n'existe quand seul le slug était faux. Le
corps est désormais conservé et `__introuvable__` s'y ajoute. Six outils n'avaient aucune garde sur ce
chemin.

**Une absence n'est plus annoncée comme une panne.** `texte_decision` routait tout 404 vers le message
d'API morte : une décision hors de la sélection JADE — qui ne porte que le recueil Lebon et une part
des inédites — faisait dire « la vérification est indisponible » alors que l'index avait répondu et
expliqué. Les deux cas se disent maintenant séparément.

**Deux gardes trop sévères.** `calculer_echeance` refusait une `distance` vide, qu'un champ de
formulaire non rempli produit et que l'API traite déjà comme la métropole. Et quand `SELFRIGHT_ACT_URL`
ne se déduisait pas — la dérivation exige une racine finissant par `/api` —, le client annonçait
« `SELFRIGHT_API_URL` n'est pas défini » sur une variable correctement renseignée, envoyant corriger la
mauvaise.

**Ce que le paquet donne à voir.** `authors` et `[project.urls]`, classifier en `4 - Beta`, et un
`only-include` pour l'archive source : `hatchling` ne lit pas le `.gitignore` de la racine du dépôt, si
bien qu'un journal ou une base atterrissant dans le dossier partirait dans une archive qui ne se
remplace jamais — et, git l'ignorant, sans que `audit-opsec.sh` le voie. Éprouvé en y plantant
`.env`, `collecte.log`, `base-test.sqlite` et `etat/dernier.json` : aucun ne part.

Le README corrige cinq affirmations que sa publication rendait définitives — dont la portée de
l'article 50 du règlement (UE) 2024/1689, vérifiée contre la base au 1er octobre 2026 —, nomme les
chemins de l'auto-hébergement et le prérequis d'une clé Judilibre pour deux outils sur douze.

**Publication sans jeton** : `.github/workflows/pypi.yml` publie par identité éphémère (*trusted
publishing*), le droit n'étant accordé qu'au job d'envoi, lui-même retenu par un environnement protégé.
Un garde y compare le tag, `modules.json` et la roue construite. `scripts/check-versions.sh
--publications` interroge désormais un canal `pypi`, par l'API JSON et non par la page du projet, qui
rend 200 pour un paquet inexistant ; une version *yanked*, que l'index liste encore mais que `pip`
n'installe plus, ne compte pas comme servie.

### Le statut d'un module et les chemins des blocs de code entrent sous contrôle — 4 octobre 2026

Deux familles de textes vieillissaient sans que rien ne rougisse.

- **Le statut** : `modules.json` peut déclarer un `statut` (`{"fr": "bêta", "en": "beta"}`, aujourd'hui
  SelfJustice et SelfAct). `scripts/check-versions.sh` exige ce mot sur chaque ligne déclarée du module
  — dans le texte alternatif d'un badge comme dans son image — et refuse un mot du vocabulaire sur la
  ligne d'un module qui ne le déclare pas. SelfAct était dit « en ligne » à six endroits.
- **Les blocs de code** : `scripts/check-paths.sh` y lit désormais les chemins relatifs du dépôt, que
  les contrôles des liens et du code inline effaçaient avant de chercher. Un chemin absolu, une variable ou une
  remontée désignent la machine cible et restent hors de sa lecture.

Canaris en CI (`structure.yml`) : un module bêta dit sans son statut, un module dit « bêta » sans le
déclarer, un `cd` vers un dossier disparu.

### Les guides de contribution, de déploiement et d'installation suivent le dépôt — 4 octobre 2026

- **`CONTRIBUTING.md`** : gitleaks s'installe par son binaire officiel, comme le dit
  `install-hooks.sh`, et non par apt ; les trois hooks et la liste de motifs hors dépôt sont nommés.
- **`AGENTS.md`** : le déploiement passe par les scripts versionnés sous `deploy/` ; `suivi.yml` lance
  trois contrôles ; `selfrecover-luks/` est en français.
- **Démo duo** : son arborescence et son déploiement suivent le dépôt (`demo/bi-self-duo/`, déployeur de
  `deploy/my-self/`) ; le dossier `bi-self/demo-backend/` qu'ils décrivaient n'existe plus.
- **SelfRecover-LUKS** : `INSTALL.md` range `SKG` parmi les valeurs imposées — le démarrage ne lit que
  `/etc/selfkeyguard` ; le README anglais reçoit la section « What this module does NOT provide » et les
  garde-fous qui n'existaient qu'en français.
- **`web/my-self.fr/README.md`** nomme `site.css` et `og-image.png` ; le CHANGELOG décrit le versionnement
  par `modules.json`.
- **`SECURITY.md`** prend en charge, en plus de `main`, la dernière ligne de version publiée de chaque
  module, comme la politique de SelfRecover.

### La vitrine et les piliers disent ce que le code fait — 4 octobre 2026

Les README racine, ceux des trois piliers et l'accueil de my-self.fr ont été relus contre le code. Les
phrases qu'il ne tient pas sont corrigées à leur place ; le découpage, les sections et la disposition
attendent la discussion d'architecture en cours.

- **Bi-Self** : SelfRecover permet de s'inscrire sans email, il ne garantit pas qu'une personne ne tient
  qu'un compte. Ce qui freine les comptes multiples est dans SelfModerate : délai avant le premier vote,
  votes de comptes liés annulés, rafale en revue humaine. Les modérateurs restent, comme arbitres dont
  chaque geste s'inscrit au journal quand l'hébergeur en branche un ; les seuils viennent de l'hébergeur, aucun vote ne les change ; le niveau 3
  passe par un admin humain ; le whitepaper de SelfModerate est rédigé, pas publié.
- **Self-Right** : SelfAct est dit « bêta » partout. SelfJustice sert la base LEGI, les textes UE/CEDH et
  la jurisprudence — administrative en texte intégral, judiciaire en index — à toute IA qui lit une URL ou
  passe par le MCP. L'adresse `?stats=1`, que `catalog.php` ne lit pas, est retirée.
- **Self-Security** : un dump permet une attaque hors ligne contre le plus faible des secrets d'un
  utilisateur, un Argon2id par essai ; un serveur compromis pendant qu'il tourne lit les sessions
  et les secrets qu'on lui soumet ; l'installeur de LUKS propose de fermer le shell d'amorçage.
- **README racine** : une page copiée telle quelle ne produit rien, une page modifiée lit le mot ; aucune
  démo du dépôt n'apparie SelfRecover et le coffre SelfDataGuard ; les messages privés du lab sont
  chiffrés sous une clé du serveur ; `openssl` et Composer rejoignent les prérequis.
- **Accueil** : SelfFarm-Lite n'a aucune intégration câblée aux piliers ; le lien d'audit dit qu'il mène à
  un auto-audit de juin 2026 ; le défi du lab renvoie à ses limites publiées.
- Le nombre de contrôles de SelfDataGuard n'est plus recopié hors de son README.

### SelfRecover : l'accroche laisse le choix, et les textes rattrapent la 0.9.0 — 4 octobre 2026

La relecture du site de SelfRecover et la cartographie de l'architecture ont relevé des textes que le
code avait dépassés. Aucun comportement de la bibliothèque ne change.

- **L'accroche** devient « Ton mot. Tes sites. » : un seul mot pour tous les sites ou un par site,
  au choix de qui l'emploie, avec ce qu'un site malveillant pourrait garder.
- **Les whitepapers passent en v1.2** et décrivent la 0.9.0. Le jeton JWT, le score du niveau 3,
  les codes d'erreur `SR-…` et la fenêtre « c'était moi ? », que rien n'implémente, en sortent. La
  route du sel, la suspension du niveau 2, le faisceau du niveau 3 et ce qu'exige l'intégration y
  entrent. Le whitepaper de SelfRecover-LUKS passe en 0.6.2. Les trois sont désormais porteurs de
  version : `scripts/check-versions.sh` rougit s'ils dérivent.
- **L'aléa** : la bibliothèque tire la passphrase par `random_int`, et les dés expliquent la
  liste. Depuis la v0.10.0, l'utilisateur peut aussi apporter une passphrase tirée aux dés.
- **Serveur compromis** : README, SECURITY et whitepapers disent qu'il sert le dériveur, donc qu'il
  pourrait servir une autre page.
- **Installation** : par un dépôt Composer de type `path`, depuis un clone ; `composer.json` suggère
  `ext-pdo_sqlite` pour le stockage fourni. `SECURITY.md` ne porte plus de numéro de version.

### La démo SelfDataGuard donne à chaque visiteur sa propre base — 4 octobre 2026

La démo publique n'avait qu'une base : chacun y voyait les coffres des autres, testait leurs index
aveugles et essayait leurs mots de passe, sans frein, alors que chaque essai coûte un Argon2id
mémoire-dur au serveur.

- **Une base par visiteur**, désignée par un cookie `__Host-` (Secure, HttpOnly, SameSite=Strict),
  créée par une inscription valide seulement et effacée une demi-heure après la dernière action, par
  la première requête venue, de n'importe quel visiteur, et par un minuteur de l'instance
  (`deploy/selfdataguard/demo-sessions-purge.timer`). Plafond de 1 000 bases, et 5 par adresse et
  par demi-heure, comptées sous un HMAC de l'adresse. Sans base, une action sur un coffre répond 404
  « inscris-toi », plus un faux « mauvais mot de passe ».
- **Un frein nginx** sur les scripts PHP de la démo (20 requêtes par minute et par adresse, 10
  d'avance), dans le gabarit et sur l'instance.

Banc `demo/selfdataguard/tests/sanity_sessions.php` (28 cas, joué contre `php -S`), quatre canaris en CI.

### La base du lab naît partageable entre le site et la console — 29 septembre 2026

Le site et `selfrecover-su` écrivent la même base, sous deux identités. Créée sous le masque par
défaut, elle naissait en `0644` : lisible par tous les comptes de la machine, et, recréée par un
`reset-db` de la console, fermée en écriture au site. `Db::pdo()` pose désormais `0660` sur une base
qu'il vient de créer. Une base existante garde son mode.

Le partage lui-même reste un geste d'exploitation, décrit dans `deploy/my-self/deploy.sh` : un groupe
commun au site et à l'opérateur, le bit setgid sur `data/`, puis un redémarrage de PHP-FPM.
Une section de `sanity_secrets_instance.php` le vérifie.

### HSTS et CSP pour la vitrine, la démo SelfDataGuard et SelfFarm — 28 septembre 2026

Ces trois vhosts envoyaient les quatre en-têtes du socle, sans HSTS ni CSP. Trois fragments
s'ajoutent à `deploy/my-self/snippets/` :

- `hsts.conf` : un an, sans `includeSubDomains` ni `preload`. Posée sur le domaine parent, la
  première option engagerait pour un an tout sous-domaine, y compris ceux que le DNS résoudrait sans
  vhost ni certificat valide. Chaque vhost inclut donc le fragment pour lui-même.
- `csp-accueil.conf` : la vitrine est statique et sans saisie. Son script inline passe par
  `'unsafe-inline'` ; la politique ferme les ressources et connexions hors de l'origine, les objets
  embarqués et l'encadrement par un autre site.
- `csp-dataguard.conf` : aucun script inline permis, les deux scripts de la démo sont des fichiers.

SelfFarm reçoit HSTS seul. L'application charge des bibliothèques et des polices depuis des services
tiers : sa CSP se décide dans `selffarm-lite`.

Les deux CSP ont été éprouvées dans un navigateur sans interface, contre les pages servies : aucune
violation, et une version plus stricte y déclenche bien les blocages attendus.

### La console SU exige sept mots de la liste EFF — 28 septembre 2026

La passphrase du super-utilisateur chiffre les sauvegardes du journal : elle s'attaque hors ligne,
sans compteur d'essais. La console acceptait « quatre mots de la liste EFF, ou vingt caractères ».
Trois mots de la liste font déjà vingt caractères en moyenne : la seconde voie rendait la première
décorative. Elle exige maintenant sept mots de la liste (≈ 90,5 bits, le tirage par défaut de
SelfRecover-LUKS), et rien d'autre.

⚠️ **Geste à prévoir.** Le contrôle s'applique à `change-passphrase` et à chaque `backup-log`. Une
passphrase SU posée avant, qui ne fait pas sept mots de la liste, s'authentifie toujours mais refuse
la prochaine sauvegarde du journal : il faut d'abord un `change-passphrase`. Les sauvegardes déjà
scellées se restaurent sous leur passphrase d'origine, que rien ne contrôle à la lecture.

Le banc SU passe de 23 à 26 cas : six mots, quarante caractères sans mot, sept mots dont un hors de
la liste, tous refusés sans poser de secret. L'ancienne règle remise, les trois rougissent.

### L'image Docker de SelfRecover est retirée, et ce qu'on publie hors du dépôt entre sous contrôle — 28 septembre 2026

`ghcr.io/pierroons/selfrecover` servait encore, sous les étiquettes `latest` et `v0.4.0`, l'image
construite le 28 juillet 2026. Le rangement du 18 août avait supprimé d'un même geste son
`Dockerfile` et le workflow qui la construisait à chaque tag ; les quatre tags suivants — 0.5.0,
0.5.1, 0.6.0, 0.7.0 — sont donc passés sans rien reconstruire, sans que rien ne le signale. Ce que
`latest` donnait à qui la tirait précédait trois correctifs décrits plus bas dans ce fichier :
l'ouverture de dossier de niveau 3 qui énumérait les comptes (0.5.0), la démo restée sur PBKDF2
quand la documentation annonçait Argon2id (0.6.0), le frein par compte sans effet au niveau 2
(0.7.0).

**L'image est retirée plutôt que reconstruite.** Ce dépôt ne propose pas d'essayer SelfRecover par
un conteneur : « Essayer SelfRecover » renvoie à la démo servie et aux pages autonomes, et la démo
du duo écrit qu'elle se passe de Docker par principe. L'image était le dernier reste d'une démo
autonome retirée en août, et aucune page du dépôt n'y menait.

**Ce qui empêchera la même dérive.** Un artefact publié sur un registre est un porteur de version
qu'aucune recherche dans l'arbre n'atteint. `modules.json` déclare désormais, sous
`artefacts_retires`, ce qu'un registre ne doit plus servir, et `scripts/check-versions.sh` gagne
deux modes qui partent de l'extérieur : `--publications` vérifie chaque matin que la version
courante d'un module a sa release et qu'un artefact retiré ne répond plus, sans secret dédié ;
`--artefacts-orphelins` liste les paquets publiés au nom de ce dépôt que plus aucun module ne
revendique.

### Le lab enrôle de nouveau un appareil — 27 septembre 2026

L'enrôlement « cet appareil » refusait le bon mot mémorisé (« Compte ou mot mémorisé
incorrect »), sur tout compte créé depuis le salage par compte du 27 août. `/api/sel.php` devait
rendre à la session le sel de son compte ; il lisait ce sel sur le compte de session, qui ne le
porte pas, et rendait le sel de repli. Le navigateur dérivait donc une autre empreinte. Le sel est
désormais relu en base. Le banc `sanity_sel_session.php` passe par la vraie route, de
l'inscription à l'enrôlement ; le banc client simulait le serveur et ne pouvait pas le voir.

Le décor du lab (`seed.php`) referme la session que l'inscription ouvre : ses trois comptes
laissaient chacun un jeton valide 24 heures en base.

Le coffre mémo conseillait de reprendre la passphrase reçue à l'inscription, et son champ de mot de
passe s'intitulait « Ton mot de passe ». Or le serveur reçoit les secrets du compte : le mot de passe
à chaque connexion, la passphrase à chaque récupération. Un coffre scellé avec eux n'est plus hors de
portée du serveur. Les deux champs demandent désormais des secrets propres au coffre, en français et
en anglais.

### Le CTF annonce sa Saison 2 : deux drapeaux, et des promesses exactes — 26 septembre 2026

La page red team présentait un seul drapeau, dans le mémo, chiffré « AES-256-GCM ». Elle en
porte désormais deux, nommés avec leurs comptes, et dit pour chacun ce qui le protège et ce qui
le fait tomber :
- **FLAG-E2E** est chiffré dans le navigateur (Argon2id, HKDF puis AES-GCM) : ni un dump, ni un
  administrateur, ni le serveur ne le révèlent.
- **FLAG-DM** est chiffré au repos par SelfDataGuard : un dump seul ne suffit pas, la clé serveur
  si.

Quatre affirmations fausses de l'interface sont corrigées :
- **les rapports red team** étaient dits chiffrés par SelfDataGuard ; ils le sont en PGP, dans le
  navigateur ;
- **les messages privés** étaient dits « de bout en bout » ; ils sont chiffrés au repos ;
- **le mémo** était attribué à SelfDataGuard ;
- **les profils et DM** étaient dits lisibles par un administrateur, alors que c'est la clé serveur
  qui permet de les lire.

La feuille de route n'annonce plus Argon2id comme à venir.

Deux corrections suivent :
- la notification d'un nouveau rapport affiche la sévérité validée ; elle lisait un champ
  inexistant et affichait toujours « ? » ;
- le compteur public de drapeaux capturés compte aussi FLAG-DM.

### Le mémo chiffré du lab scelle en Argon2id ; PBKDF2 quitte le dépôt — 26 septembre 2026

Le mémo du lab était le dernier code à dériver une clé par PBKDF2 : 600 000 tours, et un
coût presque nul en mémoire. Il était exempté nommément de `check-profil-unique.sh` depuis
le 10/09, à la condition qu'il migre. Il a migré.

- **`e2e-memo.js` dérive par `srKdfDeriver`**, le porteur Argon2id de SelfRecover : même
  profil figé, même plancher de lecture. Les étiquettes HKDF `data-enc` / `data-recover` et
  les deux enveloppes ne changent pas.
- **Le coffre inscrit ses paramètres** (`kdf`, en JSON) ; le serveur exige leur forme et la
  normalise. Un coffre sans `kdf` est refusé à l'ouverture, avec un message qui dit de le
  recréer. Aucun n'existait : 0 coffre en prod comme en local, mesuré avant la migration.
- **L'exemption est retirée** : aucune dérivation de mot de passe en JavaScript hors du
  porteur, sans exception.
- **Corrigé au passage** : la page attendait que la création rende la clé du coffre pour
  enchaîner sur l'écriture ; elle ne la rendait pas, et le premier enregistrement répondait
  « verrouillé ».

Bancs : `sanity_memo_client.js` (11 cas, dont un oracle — PHP rouvre avec libsodium,
`hash_hkdf` et openssl l'enveloppe produite par le JavaScript) et `sanity_memo_vault.php`
(9 cas). Défauts plantés : une étiquette HKDF changée n'est vue que par l'oracle.

### Le lab décrit ses clés telles qu'elles sont — 26 septembre 2026

La page sécurité du lab et le PDF d'architecture qu'en tire `docs/gen_doc_mapping.py`
décrivaient un seul secret racine, dont HKDF aurait tiré trois clés filles : `auth`,
`data-enc`, `data-recover`. Aucun code ne dérive ainsi. L'étiquette `auth` n'a aucun
consommateur, et SelfDataGuard ne consomme aucune clé de SelfRecover.

- **La section 3 de la page sécurité**, en français et en anglais, dit ce que fait le code.
  L'accès passe par SelfRecover : une empreinte `HMAC-SHA256` du mot, liée au site et salée
  par compte, dont le serveur garde un Argon2id. Le mémo tire deux clés filles par étiquette
  HKDF, `data-enc` depuis le mot de passe et `data-recover` depuis la passphrase de secours.
  La récupération n'est unifiée que si cette passphrase est aussi celle de SelfRecover.
- **Le PDF d'architecture (v1.1)** redessine le schéma A en deux branches qui ne se croisent
  pas. Il précise aussi que « le serveur ne peut rien déchiffrer » vaut pour le mémo, pas pour
  les messages et profils que SelfDataGuard chiffre côté serveur.
- **`DataGuard` du lab ne dérive plus sa clé à chaque appel.** Chaque dérivation coûtait un
  Argon2id de 64 Mio, environ 40 ms : lister 20 messages en payait 20. La clé est désormais
  gardée par contexte le temps de la requête. La dérivation ne change pas, donc les données
  existantes restent lisibles.

### SelfRecover-LUKS n'installe plus un keyscript que le slot n'ouvrirait pas — 26 septembre 2026

Un slot enrôlé en `raw` n'est pas ouvert par un keyscript qui produit de l'hexadécimal.
Le keyscript livré produit de l'hex depuis le passage du 12/09, et une machine installée
avant garde un slot `raw` : y déposer le nouveau keyscript la rend inamorçable, au
redémarrage suivant ou à la prochaine mise à jour du noyau. Seul `INSTALL.md` §15 le
disait ; le format enrôlé n'était écrit nulle part, donc rien ne pouvait s'y opposer.

- **Le format enrôlé est inscrit, par volume** : `setup-add-selfrecover-slot.sh` écrit
  `<UUID LUKS> <hex|raw>` dans `$SKG/format-slot` une fois le slot prouvé ouvrant. Le
  marqueur est indexé par volume : un slot hex sur un volume de données ne dit rien de la
  racine.
- **`install.sh` refuse de poser un keyscript d'un autre format** que celui enrôlé pour la
  racine. Il refuse aussi un keyscript déjà en place sans marqueur, et dit comment établir
  le format réel puis l'inscrire.
- `INSTALL.md` §15 compte les slots avant la migration, et passe le dépôt manuel du
  keyscript par le même contrôle.

Banc `tests/test_format_slot.sh`, 14 cas sur des conteneurs LUKS de 32 Mo, sans root. Un
canari en CI retire la comparaison des formats, et le banc doit rougir sur le cas slot
`raw` / keyscript `hex`. Quatre défauts plantés ont chacun fait rougir leur cas.

### La console SU n'écrit plus au journal ce que la base a refusé — 26 septembre 2026

- **La base et le journal réussissent ou échouent ensemble.** `first-admin`, `revoke-admin`,
  le remplacement, `approve-request`, `reject-request` et la quarantaine d'`audit` écrivaient au
  journal **avant** la base : une écriture refusée par la base laissait au journal un acte qui
  n'avait pas eu lieu. Chaque verbe écrit désormais en base, puis au journal, dans une seule
  transaction ; si le journal refuse, la base revient en arrière.
- **Les déclencheurs du dernier admin suivent le code.** Posés en `CREATE TRIGGER IF NOT EXISTS`,
  ils gardaient sur une base existante le corps qu'elle avait reçu à sa création. Leur texte est
  comparé à l'ouverture et réécrit s'il diffère ; à texte égal, rien n'est écrit.

Banc `sanity_first_admin.php` : 30 cas. Chacun des quatre ajoutés a été vu rougir sur son défaut
planté.

### La console SU garde toujours un administrateur — 23 septembre 2026

`selfrecover-su` nommait autant d'administrateurs qu'on voulait par `add-admin`, révoquait le
dernier, et `audit` pouvait mettre en quarantaine tous les admins d'un coup. Plus rien ne
permettait alors d'en nommer un.

- **`first-admin` nomme le premier admin, une fois par cycle.** La voie est « consommée » dès
  qu'un octroi figure au journal après le dernier reset. `add-admin` ne promeut plus : les admins
  suivants passent par une demande, que le SU tranche avec `approve-request`.
- **La base garde toujours au moins un admin.** La console refuse de révoquer le dernier
  (code 6), et deux triggers SQLite refusent la même chose derrière elle, pour tout chemin de code
  qui l'oublierait. `revoke-admin <x> --remplacant <y>` promeut puis révoque dans une seule
  transaction.
- **`audit` ne vide plus la base de ses admins.** Quand tous les admins en base sont absents du
  journal, l'entrée est plus probablement cassée qu'envahie : il refuse, sort en code 7 et ne met
  personne en quarantaine.
- **Deux resets, et eux seuls rouvrent `first-admin`.** `reset-shell` (passphrase SU perdue)
  révoque les admins et garde les comptes. `reset-db` (compromission) fige la base et le secret SU
  sans les détruire, puis repart d'une base vide. Le journal est gardé : il affiche le reset en
  bandeau, et `list-admins`, `audit` et `verify-log` le rappellent en tête.

Banc `sanity_first_admin.php`, 26 cas, qui lisent chacun le code de sortie ET la base. Un canari
retire les deux gardes du dernier admin, et le banc doit rougir sur ce cas.

### La clé du journal SU se tourne sans casser la chaîne — 23 septembre 2026

Poser une nouvelle `SELFRECOVER_SU_AUDIT_SECRET` à côté d'un journal existant le rendait
« signature invalide » dès l'entrée 1, parce que `verify()` recalcule chaque HMAC avec la clé
courante. `rotate-audit-key --nouvelle-cle <fichier>` vérifie la chaîne sous l'ancienne clé,
recalcule seulement les HMAC, puis vérifie le fichier neuf avant de le mettre en place.
`entry_hash` et `prev_hash` ne changent pas, donc les témoins déjà externalisés restent
valables. L'ancien journal est figé, et l'entrée de rotation repose le sceau du secret SU.

Il refuse une chaîne rompue, une ligne qu'il ne sait pas relire, et une clé courte, identique à
celle en place ou lisible par d'autres que son propriétaire. La clé se lit dans un fichier et
jamais en argument : `sudo` recopie la ligne de commande dans le journal système.

🔑 **La vérification préalable n'est pas une précaution.** Sans elle, une entrée forgée par
quelqu'un qui n'a pas la clé (chaînage juste, HMAC faux) ressort authentique sous la nouvelle.
C'est le cas que vise le canari. Banc `sanity_rotation.php`, 18 cas.

### Le lab et les textes rattrapent la console — 23 septembre 2026

La console simulée du lab n'offre plus `add-admin`. Elle montre `first-admin`,
`approve-request`, le refus du dernier admin et le remplacement. Les READMEs et les whitepapers
de SelfRecover attribuaient la clé HMAC du journal à la passphrase SU : c'est
`SELFRECOVER_SU_AUDIT_SECRET`, distincte d'elle.

### Le contrôle des chemins ne regardait aucun lien ancré — 9 septembre 2026

`scripts/check-paths.sh` porte depuis sa création une classe `[^)#]` qui **exclut le
`#`** : `](#section)` et `](guide.md#section)` sortaient de son périmètre. Quatre badges
des README SelfRecover pointaient `#quickstart`, qu'aucun titre ne produit, et le script
rendait vert — la forme la plus discrète du faux vert, un contrôle qui passe parce qu'il
ne regarde pas.

Un quatrième contrôle vérifie désormais les fragments, en reproduisant l'algorithme de
`github-slugger`. ⚠️ **Son ordre d'opérations n'est pas intuitif et un seul écart fabrique
des faux positifs** : `trim()` s'applique AVANT la suppression de la ponctuation, jamais
après. `## Facteur « cet appareil »` produit donc `facteur--cet-appareil-`, tiret final
compris — la première version du contrôle le retirait et condamnait un lien parfaitement
valide. Un garde-fou qui crie à tort finit désactivé.

Le verdict porte son **contre-témoin** : « les 29 ancres vérifiées résolvent », et non un
zéro nu qui ne distinguerait pas « tout résout » de « le motif n'a rien trouvé à
regarder ». Éprouvé dans les trois sens : ancre morte plantée → rougit ; fichier absent
derrière une ancre → rougit en nommant la cause ; ancre valide chargée de ponctuation →
acceptée.

Les quatre `#quickstart` pointent maintenant la section de démarrage qu'ils visaient.

### Les secrets du lab refusent au lieu de servir — 9 septembre 2026

Trois fonctions posaient chacune leur secret sans jamais lire le retour de leur
écriture. Sur un répertoire non inscriptible — l'état exact de la production ce
jour-là — l'écriture échouait, la relecture rendait `false`, et `(string) false`
donnait la chaîne vide.

Les trois ne dégradaient pas de la même façon, et c'est ce qui rend le premier cas
sérieux :

| | ce qui arrivait |
|---|---|
| `Security::csrfSecret()` | 🔴 rendait la constante `csrf\|`. **Aucun garde en aval** : `hash_hmac` accepte n'importe quelle clé, l'application continuait de servir des jetons anti-CSRF que quiconque lit le dépôt pouvait recalculer |
| `DataGuard::blindKey()` | rendait `''`, mais `Primitives::deriveFromMemorized` lève sur une clé vide : panne bruyante, pas de chiffrement affaibli |
| `Auth::siteSalt()` | rien — elle portait déjà la garde, écrite après un incident du 27/08 |

**Le correctif n'est pas de réparer les trois, c'est qu'il n'y en ait plus qu'un.**
`SecretInstance::lire()` (`demo/lab/lib/secret_instance.php`) reprend ce que
`siteSalt()` faisait seule : `mkdir` contrôlé, retour d'écriture lu, longueur
minimale exigée, `RuntimeException` nommant le fichier et la cause à chaque étape.
Les trois appelants deviennent des façades d'une ligne. La même garde entre dans
`demo/selfdataguard/api/_bootstrap.php`, où la clé publique de récupération admin
pouvait devenir vide sans que rien ne le voie.

**Le secret CSRF cesse de partager `.blindkey` avec le chiffrement des coffres** et
prend `.serversecret`, un fichier que le déployeur protégeait depuis le 22/08 sans
qu'aucun code ne le lise. Un même secret pour signer et pour chiffrer mélangeait
deux contextes, et rien n'obligeait à le faire.

⚠️ **Migration, et elle demande un geste AVANT le déploiement.** Sur une instance où
`data/` n'est pas inscriptible, l'ancien code lisait le `.blindkey` déjà présent et
servait des jetons faibles ; le nouveau lève, et l'exception n'est rattrapée nulle part
dans le lab — toute page d'un utilisateur connecté devient fatale. Le refus est le
comportement voulu, mais il faut **ouvrir `data/` en écriture, ou y poser `.serversecret`
d'au moins 32 caractères, avant de déployer**, sinon la mise à jour est une panne et non
un durcissement. Sur une instance saine, le seul effet est que les formulaires ouverts à
l'instant du redémarrage sont refusés une fois. Les coffres ne bougent pas : `.blindkey`
garde son rôle et son contenu.

### Le profil du secret SuperUser se contrôle enfin — 9 septembre 2026

`Crypto\Hashing::needsRehash()` entre dans la bibliothèque, sur le modèle de
`dummyHashSuitProfil()`. Un hash rangé en base voit son profil comparé à chaque
connexion réussie ; un hash qui vit seul dans un fichier ne recevait la question de
personne, et c'est ainsi que le secret SU est resté trois semaines en `p=1` pendant
que le protocole annonçait `p=2`.

`selfrecover-su` le dit désormais après une authentification réussie — **et ne le
réécrit pas** : reposer un secret est un geste humain, et `change-passphrase` le
journalise, là où une réécriture automatique ne laisserait aucune trace. Les trois
réponses restent trois jusqu'au message : « conforme », « périmé », et « bibliothèque
introuvable, donc non vérifié » — taire la troisième rendrait le silence de la première.

### Le journal voit qu'on a remplacé le secret qu'il protège — 9 septembre 2026

Changer la passphrase SU sans connaître l'ancienne est trivial pour qui a le shell,
et c'est assumé. Ce qui ne l'était pas : l'opération ne laissait **aucune trace**, et
`verify-log` pouvait attester que la chaîne était intacte tout en ignorant que le
porteur avait changé.

L'entrée `change-passphrase` porte maintenant une empreinte du secret déposé — dans
`extra`, donc sous la chaîne et sous le HMAC. **Un HMAC et non un condensat nu** : le
secret attendu n'est pas toujours un hash Argon2id, la console accepte aussi une valeur
en clair, et un SHA-256 non salé d'un secret mémorisé se casse hors ligne à coût nul par
essai — or le journal, lui, part en sauvegarde hors site.

`verify-log` compare le secret en place à la dernière empreinte journalisée, avec
**trois issues qui portent trois CODES DE SORTIE distincts** : conforme (0) · désaccord
(5) · rien à comparer (6). Le premier jet de ce correctif écrivait les trois messages
mais sortait à 0 dans deux cas sur trois : une tâche planifiée qui alerte sur un code non
nul n'aurait jamais rien vu, et le faux vert que ce mécanisme ferme se serait logé dans
le mécanisme. Trouvé en revue, avant publication.

Le message du désaccord **n'affirme pas de cause** : trois chemins y mènent — un
remplacement hors console, un `SELFRECOVER_SU_SECRET_FILE` différent, un
`change-passphrase` lancé depuis une copie antérieure du script — et n'en nommer qu'un
ferait accuser à tort un journal complet.

`record-seal` note l'empreinte du secret en place sans le changer, que celui-ci vienne
d'un fichier ou de `SELFRECOVER_SU_SECRET`. C'est le geste qui amorce le contrôle sur une
console dont le secret a été posé avant que ce champ existe, et celui qui acquitte un
désaccord — il le dit alors explicitement, l'ancien sceau restant au journal. Sans lui, la
première vérification démarre rouge, et une alarme qui démarre rouge s'ignore.

### Une base introuvable dit pourquoi — 9 septembre 2026

`Db::pdo()` vérifie l'accès avant d'ouvrir et nomme le chemin, l'utilisateur à qui le
droit manque, et la prise `LAB_DB_PATH`. SQLite rend « unable to open database file »
aussi bien pour un disque plein que pour un répertoire fermé, et la trace PDO ne dit
ni sous quelle identité on tourne ni comment dérouter la base — elle a coûté une nuit
d'enquête. `Db::path()` ne crée plus rien : elle calcule un chemin, la vérification
est ailleurs.

### Quatre porteurs qui ne suivaient plus — 9 septembre 2026

Sortis de l'inventaire exhaustif des endroits qui nomment ces trois secrets, une fois
`.serversecret` devenu réel. Les deux premiers sont des trous, pas des redites :

- **`demo/lab/.gitignore`** — le second filet, celui qui existe « au cas où `data/` bouge »,
  couvrait `.blindkey` et `.sitesalt` mais pas `.serversecret`. Mesuré : un `.serversecret`
  déposé ailleurs que dans `data/` était **suivi par git**. Le motif est ajouté.
- **`deploy/my-self/tests/test_deploy.sh`** — le cas qui éprouve la liste `INTERDITS` hors du
  lab ne posait qu'un `.blindkey`, quand la liste porte trois motifs. Retirer l'un des deux
  autres laissait le banc vert ; il les éprouve maintenant tous les trois, et **il a été vu
  rougir sur chacun**.
- `demo/lab/docs/PENTEST-MISSION-ctf.md` — la liste des fichiers à chercher en exposition
  nommait deux secrets sur trois.
- `demo/lab/tests/sanity_timing.php` — deux références périmées : `Auth::DUMMY_HASH`, qui vit
  dans `Crypto\Hashing` depuis sa remontée, et un chemin de fichier jumeau qui n'existe plus.

### Vérification

`demo/lab/tests/sanity_secrets_instance.php` — 36 contrôles, six sections, entré dans
`structure.yml`. Sa sixième section lance la console pour de bon et lit ses **codes de
sortie** : sans elle, les trois issues de `verify-log` n'étaient éprouvées par rien.

Vu rougir sur **sept** défauts replantés : écriture non contrôlée · longueur minimale
retirée · prise d'environnement vide ignorée · `csrfSecret()` ramené à son ancien corps ·
« aucune empreinte » déguisé en sceau vide · l'`exit(6)` de `verify-log` remplacé par un
`break` · l'empreinte redevenue un SHA-256 nu.

🔑 **Un de ces sept a rougi trop tard.** Le contrôle de la prise vide passait pour une
mauvaise raison : sans la garde, la chaîne vide part comme chemin et l'échec survient plus
loin, au renommage — le banc voyait une exception et concluait que la propriété était
tenue. Il vérifie maintenant le message, pas seulement la levée.

Le banc **avoue son périmètre** : il n'exerce pas `csrfSecret()` ni `blindKey()` sur un
vrai répertoire fermé — ni l'une ni l'autre n'a de prise pour dérouter son chemin. Il
éprouve la mécanique commune pour de bon, contrôle sur le source que les trois y
passent, et cherche le motif fautif dans tout `lib/` pour attraper le jumeau suivant.

Le garde-fou de CI vérifie deux compteurs plutôt que le seul code de sortie : deux
sections ne s'éprouvent pas sous root, le banc les saute **en le disant** et sort quand
même à zéro. Sans ces compteurs, un runner qui passerait root rendrait le même vert en
ayant renoncé aux contrôles qui touchent au système.

---

## [SelfRecover-LUKS v0.7.0] — 8 décembre 2026

### SelfRecover-LUKS 0.7.0 — l'installateur finit le travail quand on le relance, et ne dit TERMINÉ que si tout est en place — 8 décembre 2026

Version mineure : `install.sh` change de forme, et une machine déjà équipée se met à jour en le relançant.

Jusqu'à la 0.6.3, une relance d'`install.sh` ajoutait un slot LUKS à chaque passage ; elle écrasait sans copie
`authorized_keys`, `dropbear.conf`, le message d'amorçage, la ligne `IP=` et les pièces livrées ; elle se bloquait
elle-même après un arrêt entre la pose du keyscript et l'écriture du marqueur ; et elle disait TERMINÉ, en code 0,
sur un travail incomplet. Mettre à jour une machine demandait des gestes reconstitués à la main.

- **Chaque étape se juge, puis se fait.** Relancé, `install.sh` ne fait que ce qui reste. `--verifier` liste ce qui
  reste sans rien écrire (0 rien ne reste, 3 il reste). Le verdict rejuge chaque étape : TERMINÉ en 0, ou INCOMPLET
  en 3 avec la liste ; une commande en échec sort en 1 et le dit. Un seul passage tourne à la fois.
- **Aucun slot de trop.** La clé dérivée est éprouvée avant `luksAddKey` : si elle ouvre déjà, seul le marqueur de
  format est assuré. Un slot ne s'ajoute que sur la réponse « mauvaise clé » de `cryptsetup` (code 2), et un slot
  ajouté que le dérivateur de l'amorçage n'ouvre pas est retiré aussitôt. Une phrase vide, ou bordée d'un blanc, est
  refusée à l'enrôlement ; le repli du keyscript et le script de secours lisent la frappe sans en ôter les blancs.
- **Ce qui est local reste local.** Les paramètres de la pose sont relus (`$SKG/installe.conf`), la clé d'amorçage
  aussi (`$SKG/cle-amorcage.pub`). Dans `authorized_keys`, la clé s'ajoute si elle manque et les autres lignes
  restent ; dans `dropbear.conf`, seule `DROPBEAR_OPTIONS` est retouchée ; une ligne `IP=` existante est gardée ;
  une ligne `crypttab` ou `fstab` du volume secondaire qui diffère est signalée, jamais réécrite. Une copie datée
  n'est faite que pour un fichier qui change.
- **Les pièces livrées suivent trois voies**, selon un manifeste écrit par la pose (`$SKG/installe.sha256` :
  version, chemin, somme). Identique au dépôt : rien. Inchangée depuis la pose : copiée, puis remplacée. Retouchée
  à la main : gardée, et l'installation reste INCOMPLÈTE (`PIECES_RETOUCHEES=remplacer` la remplace). Sur une
  machine posée avant le manifeste, `pieces-avant-manifeste.sha256` porte la somme de chaque version publiée.
- **Le keyscript n'est posé qu'après le slot et son marqueur**, et `format-slot.sh` ne refuse plus qu'un keyscript
  actif dans `crypttab` sans marqueur : un keyscript orphelin se reprend. Ce qui peut arrêter l'installation — un
  volume secondaire qui n'est pas LUKS, le choix du shell d'amorçage, un format incompatible — se juge avant le
  premier geste irréversible. Une racine sans marqueur dont le keyscript actif rend l'autre format — une machine
  équipée en `raw` avant le marqueur — est refusée avant tout geste : y ajouter un slot hex et poser le keyscript du
  dépôt serait la migration du §15 sans le redémarrage qui la prouve.
- **Chaque image d'amorçage, et la même que celle qu'on régénère.** Le noyau en marche et chaque image de `/boot`
  dont le noyau a ses modules sont régénérés et jugés un par un (`-k <version>`), du plus récent au plus ancien,
  après une copie de chaque image. Le contrôle déclarait absentes des pièces présentes (`grep -q` en bout de tube
  sous `pipefail`), et vérifiait l'image du noyau en marche quand `update-initramfs -u` régénérait la plus récente.
  Le port de dropbear et `IP=` se comparent entre l'image et le disque par leur contenu (`dropbear.conf`,
  `initramfs.conf`, `conf.d/`), et chaque module de `modules`, avec ses arguments, doit être nommé dans l'image : une
  horloge reculée laissait sinon l'ancien port dans l'image, même après un passage interrompu. Un fichier du disque que
  l'image ne porte pas la périme aussi (un `conf.d/` ajouté), sauf `conf.d/root`, que `mkinitramfs` réécrit ; les
  noms retenus sont ceux du filtre de `mkinitramfs`, qui suit la locale ; un fichier sous un dossier en lien se
  compare par le lien que `copy_file` pose dans l'image, et un lien de l'image qui mène hors d'elle la périme. Une
  ligne de `modules` dont les arguments portent une barre oblique inverse se juge à son nom. La ligne `IP=` que le
  démarrage lirait doit être la même dans l'image et sur le disque : une `IP=` retirée du disque ne reste pas dans
  l'image. Une image dont une
  autre entrée a changé pendant le passage est régénérée, quelle que soit sa date, et une régénération ratée ne
  compte pas pour faite, même quand `update-initramfs` a posé puis retiré son lien de sauvegarde.
- **Le garde-fou post-update en dit plus**, et `install.sh` le consulte comme juge, sans qu'il écrive l'empreinte :
  le contenu de chaque pièce embarquée est comparé au disque, l'`authorized_keys` embarqué est relu comme le serveur
  SSH le lira, un keyscript à deux `--format` est refusé, et un autre crochet de déverrouillage présent dans l'image
  est signalé. Le juge est le garde-fou du dépôt, avec ses outils : celui qu'une version antérieure a posé ignore le
  mode juge, et `--verifier` lui faisait réécrire l'empreinte qui témoigne d'une altération de `/boot`. Une image
  qu'il n'a pas pu comparer (elle ne s'extrait pas, un outil manque) est dite NON JUGÉE : l'installation reste
  INCOMPLÈTE, sans régénérer une image que la régénération ne ferait pas juger. La clé du disque se compose comme
  le crochet de `dropbear-initramfs` la compose (`authorized_keys`, sinon les `id_*.pub`) ; un `authorized_keys`
  présent sans aucune clé est refusé, et le message nomme les deux sorties (sur un serveur, y remettre la clé ; sur
  un poste, supprimer le fichier) ; seul un poste sans clé embarque un fichier vide concordant. Une image qui
  embarque dropbear sans la clé du disque est refusée. Sans `SSH_PUBKEY`, une clé que l'image embarquerait arrête
  l'installation avant tout geste, et un `authorized_keys` vide aussi : le parcours poste ne jugeait pas la première,
  qu'aucun `command=` ne bornait, et le second faisait refuser chaque image. `dropbear-initramfs` se juge à son état
  installé : retiré sans purge, `dpkg -s` le disait encore là, son crochet parti. Quand l'étape 6 crée
  `authorized_keys`, l'installation dit que les clés des `id_*.pub` ne seront plus embarquées.
  `cle-amorcage.sh` perd son verbe `borner`, qui n'avait plus d'appelant, et lit ses options entières avant de les
  parcourir : quand SIGPIPE est ignoré, comme sous une unité systemd, son bilan ne porte plus d'erreur d'écriture.
- **Une sauvegarde d'en-tête périmée se voit à ses sels.** Chaque slot de la copie est comparé au disque par son
  sel, en LUKS2 comme en LUKS1, et le refus nomme le slot changé, retiré ou ajouté. Mesuré sur `cryptsetup` 2.7.5 :
  le compte des slots ne voit pas un changement de phrase, et le champ `Epoch` signale des changements sans danger
  et n'existe pas en LUKS1. Le support d'une copie est refusé s'il est la partition d'amorçage, le disque du volume,
  un descendant d'un volume chiffré de la machine (chaque volume que la crypttab ouvre, comparé par son nom noyau :
  un volume LUKS sur LVM se reconnaît), ou un support que `findmnt` et `lsblk` ne rapportent à aucun disque. Un
  disque `noauto` à sa propre phrase n'est pas un volume de la machine : clé `none` ou `-`, sans option qui apporte
  une autre clé ou un en-tête détaché, ni fichier `<nom>.key` là où systemd la chercherait. Chaque boucle d'un
  support se juge par ce qui la porte, fichier ou périphérique, sur un niveau ; un disque optique vaut un disque ; un
  système de fichiers qui ne dit pas où sont ses données (overlay, eCryptfs, un pool ZFS, autofs, un FUSE local,
  rclone compris) est refusé, un partage réseau accepté, comme les FUSE qui en sont un ou mènent à un appareil branché
  (sshfs, glusterfs, s3fs, MTP, WebDAV) — sauf quand sa source désigne la machine même (`localhost`, `127.x`, `::1`,
  son nom). Le volume secondaire a son propre contrôle
  (`ENTETE_SAUVEGARDE_DONNEES`), jugé avant son premier slot. Après l'ajout d'un slot, une copie devenue périmée
  laisse l'installation INCOMPLÈTE sans rien arrêter. `J_ACCEPTE_SANS_SAUVEGARDE=oui` s'inscrit au journal pour
  chaque volume qui reçoit un slot sous lui.
- **L'invite dit l'essai.** Après un refus, le keyscript lit `CRYPTTAB_TRIED` et précise que la phrase attendue est
  la phrase Recover : `cryptsetup` n'écrit que « bad password or options? ». Une valeur qui n'est pas un entier de
  quatre chiffres au plus, sans zéro en tête, donne l'invite simple.
- **`verifie-slots.sh`, neuf**, dit si la phrase Recover ouvre aujourd'hui chaque volume enrôlé de la crypttab
  (`--eprouve`) et quel secret ouvre quel slot (`--inventaire`), sans rien ouvrir ni écrire. Une phrase fausse doit
  être refusée sur chaque volume ; un outil en échec rend « épreuve impossible », jamais « refusée ». Un volume
  inscrit au marqueur qu'aucune ligne lisible de la crypttab ne désigne est nommé « non visité ». La table des formats est celle qui
  accompagne l'outil : celle d'une version antérieure ne connaît pas ses verbes. TERMINÉ dit un slot prouvé le jour
  de son enrôlement ; l'écran final renvoie à cet outil avant le redémarrage.
- **`quorum-rnd/` (R&D, non activé)** trouve le script d'ajout de slot du module, efface la clé maîtresse à toute
  sortie, sort en 1 sur un refus ou sur un essai à blanc dont la clé n'ouvre rien, et prend son label de
  `LABEL_DERIVATION`. Ses trois limites sont écrites : aucun seuil k-sur-n, `keyguard.conf` lu tel quel, et un repli
  SelfRecover qui dérive en brut et n'ouvre aucun slot posé par le module.
- **Le profil Argon2id du disque** (t=3, m=64 Mio, p=4) est tenu par le vecteur de référence d'`INSTALL.md`, vu
  rougir sur un t, un m ou un p changé dans le C puis dans le Python ; le banc compile le C depuis la source à chaque
  passage, au lieu de reprendre un binaire déjà posé.
- **Les textes.** `INSTALL.md` décrit la relance et `--verifier` ; son chemin manuel ne remplace plus un sel, un
  fichier-clé, une adresse `IP=`, une clé d'amorçage ni le port de dropbear déjà en place — sans prendre pour un
  port le « -p » d'un autre mot, d'un commentaire, de la commande forcée ou d'une option à valeur (`-Ip`), ni ramener
  à 2222 un port en variable, en nom de service ou au bout d'un groupe d'options —, pose `cle-amorcage.sh` pour le garde-fou, et ses commandes de `rootdelay` se
  rejouent sans le doubler. Le whitepaper dit le TPM étudié en
  novembre 2026 et mis de côté.

Bancs : `tests/test_installe_idempotent.sh` (neuf, 243 cas, sans root sur une racine factice), `test_verifie_slots.sh`
(neuf, 22), `test_quorum_rnd.sh` (neuf, 12) ; `test_garde_fou_image_chargee.sh` 74, `test_format_slot.sh` 44,
`test_cle_amorcage.sh` 71, `test_sauvegardes.sh` 71, `test_secours_sans_shell.sh` 31, `test_label_derivation.sh` 4.
Leurs doublures suivent les paquets de Debian 13 : le crochet de `dropbear-initramfs` embarque toujours
`authorized_keys` — composé des `id_*.pub` sans ce fichier, vide sans clé — et `dropbear.conf`, `mkinitramfs` copie
`initramfs.conf`, `conf.d/` et le `conf.d` du paquet que `/etc` ne masque pas, au nom retenu par son filtre (en
lien, par `copy_file`, ce qu'atteint un lien), réécrit `conf.d/root` et nomme les modules dans `conf/modules`, `update-initramfs` pose un lien de sauvegarde de l'image avant de générer, `dpkg -s` dit
présent un paquet retiré sans purge, et `raspi-firmware` recopie l'image sans garder sa date. Chaque correctif a son cas
vu rouge sur le code d'avant. La CI joue les trois bancs neufs à chaque envoi, avec cinq canaris : trois pour
l'idempotence (un slot ajouté à chaque relance, TERMINÉ sur un travail incomplet, une pièce retouchée écrasée), un
pour la contre-épreuve de `verifie-slots.sh`, un pour la clé maîtresse du quorum.

**Limites.** La version n'est pas encore éprouvée sur une machine en service : la mise à jour se fait machine par
machine, `install.sh --verifier` d'abord, la sauvegarde d'en-tête refaite avant. Qu'une copie soit hors du bâtiment
reste un geste humain. `--verifier` ne montre pas l'avertissement du crochet concurrent, que seule une régénération
affiche. Pour juger une image, `install.sh` l'extrait de `/boot` en root, y compris sous `--verifier` ; `cpio`
refuse d'écrire à travers un lien, sans essai contre une archive forgée. Le message d'amorçage embarqué ne se
compare qu'à sa date : un passage interrompu après sa réécriture, ou une régénération ratée, suivis d'une relance
sous une horloge reculée, peuvent y laisser l'ancien texte. Un fichier de `conf.d/` présent dans l'image seule n'est
jugé que par la ligne `IP=` qu'il laisserait : des crochets en écrivent (`zz-resume-auto`). ZFS est refusé comme
support de copie : son pool ne se juge pas sans l'interroger. Une ligne `IP=` qui ne commence pas sa ligne
(`MODULES=most; IP=…`) n'est lue d'aucun côté. Un paquet `dropbear-initramfs` à l'état `half-installed` compte pour
installé : l'installation s'arrête alors plutôt que d'embarquer une clé sans la juger. Un
commentaire en fin de ligne qui cite l'autre format rend le keyscript ambigu, et il est refusé.

## [SelfModerate v0.9.0] — 4 décembre 2026

### SelfModerate 0.9.0 — chaque peine se conteste, et en service la machine signale sans sanctionner — 4 décembre 2026

La 0.9.0 sépare le calcul de la sanction : en service, la machine calcule et signale, un arbitre sanctionne, et toute
peine se conteste devant un arbitre. Elle change le schéma : `Moderate::monter()` le monte depuis la 0.8.0, avant que
le code de la 0.9.0 ne soit servi.

- **Le recours** : tout ban se conteste devant un arbitre dès son premier jour (`deposerRecours()`,
  `repondreRecours()`), puis devant un second arbitre, distinct, contre une peine d'au moins 30 jours en service. Les
  issues s'emboîtent sans jamais aggraver : la peine maintenue, le reste levé, le strike rendu, la réputation rendue.
  Pendant un recours, la peine ne bouge pas ; la machine ne tranche jamais, et un recours sans réponse au-delà du délai
  annoncé se signale pour tout le site (`recours_en_souffrance`). Le membre lit ses recours (`recoursDe()`), l'arbitre
  la file (`recoursOuverts()`).
- **Les arbitres sont ceux que l'hôte déclare**, par une vue `arbitres(account_id)` : sans elle, aucun geste d'arbitre
  ne se signe. Un geste est signé de l'identifiant d'un compte, jamais celui qu'il vise ni un compte qu'un pair a
  banni, et l'acte porte `arbitre_id`. Un jeton fait refuser un geste porté sur un état que l'arbitre n'a pas vu.
- **Les deux régimes** : l'hôte déclare sa messagerie et son usage (`setConfig()`, sans lequel le moteur lève). En
  service, la perte du droit de vote et le ban se signalent dus à l'arbitre, qui les prononce (`adminSuspendreVote()`,
  `adminRendreVote()`, `adminBan()`), et une configuration de service plus faible que `Config::prod()` lève à sa
  construction. La
  démonstration garde le ban et le retrait du vote automatiques, sur des paliers bornés.
- **Un lien n'annule plus aucun vote** : la perte du vote et le ban attendent un quorum de votants sans lien entre eux,
  une chute sans quorum se signale (`chute_sans_quorum`), et les comptes récents pèsent ensemble comme un seul membre.
  Aucun épisode de meute ne s'inscrit plus.
- **La remise à zéro des strikes** : après 90 jours sans peine en service, une heure en démonstration
  (`remiseStrikesSecondes`), `strikes` revient à zéro, avec son acte ; `strikes_admin` reste.
- **L'historique des peines** (`mod_peines`, `mod_peine_causes`, `peinesDe()`) et **une horloge réglable**
  (`setHorloge()`, `maintenant()`).
- **Des lectures qui tiennent** : la connexion passe en mode exception le temps de chaque appel, puis retrouve son
  mode ; les listes de l'arbitre gardent la ligne d'un compte que l'hôte supprime, avec un nom nul ; l'état du site dit
  les dates de `dm` que le quorum ne lit pas (`dates_dm_illisibles`).

**Pour un intégrateur** : appeler `Moderate::monter($pdo)` avant de servir le code, poser la vue
`arbitres(account_id)`, déclarer sa messagerie et son usage, et passer aux gestes l'identifiant de l'arbitre. Un
`Journal` qui filtre ses actes accepte `vote_retire`, `vote_rendu`, `recours_depose`, `recours_repondu`,
`strikes_remis`, la cause `recours` de `ban_leve`, le motif `perte_droit_de_vote` et les clés `arbitre_id`,
`recours_clos` et `strikes`. `Config` perd
les réglages de la meute, `banAutomatique` et `signalPerteDuVote`. Le détail, et ce qui vient dans une version
suivante : la section « Statut » de [`bi-self/selfmoderate/README.fr.md`](./bi-self/selfmoderate/README.fr.md).

Mesuré : le banc du lab joue 371 cas, celui de l'installation 46, celui des promesses du README 107, sous PHP 8.1 à
8.4 ; 34 canaris, chacun vu rouge sur les défauts qu'il plante.

## [SelfDataGuard v0.10.0] — 30 novembre 2026

### SelfDataGuard 0.10.0 — un poivre hors de la base, un frein requis, et le titulaire qui s'oppose sans session — 30 novembre 2026

Version mineure : le constructeur de la façade et le contrat de stockage changent.

- **Les serrures du mot de passe et du mot mémorisé passent sous un poivre**, un secret du serveur rangé hors de la
  base : une base volée seule ne permet plus d'essayer un mot de passe ni un mot hors ligne. La passphrase n'est pas
  couverte. Une base 0.9.x monte par l'exploitant, sans secret d'utilisateur (`bin/pepper.php adopt`, `status`), et
  redescend tant que la montée n'est pas close (`unlayer`).
- **Le mot mémorisé ne se scelle plus qu'en empreinte de 64 hexadécimaux**, celle que dérive SelfRecover ; la démo
  n'envoie plus le mot tel quel.
- **Le frein est requis** aux sept portes où un secret venu de l'extérieur coûte un Argon2id, et un compte inconnu paie
  la dérivation d'un secret faux.
- **Le titulaire s'oppose à une lecture du séquestre sans session**, depuis un secret du coffre ou d'une archive, ancien
  compris, et épingle au gardien le séquestre d'une archive. Il peut aussi **consentir** à une lecture, et le gardien
  l'atteste.
- **La cérémonie nomme les champs qu'elle lit**, et compare une valeur sans la rendre. **La clé d'administration
  s'inscrit par l'exploitant**, s'étiquette sur chaque séquestre et se change par une passe.
- **L'annonce du gardien tient sa boîte**, et **le journal d'audit tourne** sans perdre sa chaîne.
- **Une relecture de sécurité, avant la publication.** Le dossier d'une lecture est du
  texte à chaque porte qui l'ouvre, et l'objection prend tout dossier qu'une attestation peut porter : un
  dossier illisible retirait au titulaire, pour de bon, sa vue et son objection. Un poivre
  perdu se remplace (`bin/pepper.php replace`), et la passphrase rouvre ce qu'il couvrait. Le témoin du poivre couvre
  chaque usage, une source distante s'éprouve par `bin/pepper-conformance.php`, et le nombre de calculs qu'on lui demande ne dit plus si un compte existe ni quelles serrures il porte. Chaque comparaison s'annonce sous son propre dossier, avec son délai, et ne répond que si le gardien atteste sa remise comme la seule de son annonce ; une objection au dossier, une fois celui-ci annoncé, arrête chacune de ses comparaisons. Les traces d'exception taisent
  les fermetures qui portent un secret. L'exploitant garde chaque archive du journal depuis celle qui porte la dernière tête du témoin, et celle de l'ancre notée ; `verify-log` nomme l'archive de la tête du témoin. La démo dit ce qu'elle chiffre, et n'exécute que ses routes.

1 642 contrôles sur 18 suites. Le détail, la montée, les intégrateurs à suivre et les limites déclarées :
[`self-security/selfdataguard/CHANGELOG.md`](./self-security/selfdataguard/CHANGELOG.md).

---

## [SelfDataGuard v0.9.1] — 20 novembre 2026

### SelfDataGuard 0.9.1 — le retour du titulaire tient, et rien ne s'efface pendant un litige — 20 novembre 2026

Correctif de trois défauts, chacun critique au barème, qui empêchaient le coffre du titulaire de revenir après un
niveau 3, ou permettaient de l'effacer.

- **Une archive dont la ligne de séquestre ne se lit pas s'ouvre et revient quand même.**
  - Son séquestre est marqué illisible au chargement (`escrowUnreadable`), au lieu de refuser l'archive entière.
  - `readArchive()` rend les champs privés.
  - La vue du titulaire dit `escrow-replaced` et l'objection part à chaque gardien.
- **Une valeur indexée par un autre compte pendant la fenêtre ne bloque plus le retour.**
  - Une archive réserve ses index aveugles pendant `RecoveryTickets::RETURN_WINDOW` (30 jours, la plus longue fenêtre
    de SelfRecover), ou tant que son compte est gelé.
  - Au-delà, le champ revient sans son index, et une trace le dit au titulaire (`lostIndexes()`) comme à l'exploitant
    (`allLostIndexes()`).
- **`eraseAccount()` n'efface plus l'archive du titulaire.**
  - Un compte qui porte un ticket de niveau 3 garde toutes ses archives, jusqu'à `eraseArchive()`.
  - Les tickets restent ; ils ne nomment plus personne quand le compte n'a plus rien.
  - Sous gel, `eraseAccount()` et `eraseArchive()` n'effacent rien et lèvent `VaultFrozenException` : la demande
    attend la clôture.

Aucune signature de `StorageInterface` ne change ; quatre de ses comportements changent. Deux interfaces facultatives
s'ajoutent, `ErasesArchives` et `TracesLostIndexes`. Le détail, la migration et les limites déclarées :
[`self-security/selfdataguard/CHANGELOG.md`](./self-security/selfdataguard/CHANGELOG.md).

Mesuré : 1 067 cas sur 14 suites (l'archive 121, la façade 189, la conformité du stockage 114) ; 24 canaris neufs,
joués par la CI de `dev`.

## [SelfRecover-LUKS v0.6.3] — 11 novembre 2026

### SelfRecover-LUKS 0.6.3 — la clé d'amorçage se pose avec une espace, et rien ne la remplace sans l'avoir relue — 11 novembre 2026

Correctif. `INSTALL.md` (§8b) et `install.sh` (réponse par défaut à « Fermer le shell d'amorçage ? ») posaient une
**virgule** entre les options et la clé du dropbear d'amorçage : `command="…",no-X11-forwarding,ssh-ed25519 AAAA…`. Le
type de clé y est lu comme une option, la ligne ne désigne plus aucune clé, et la machine reste injoignable au
démarrage, ce qui ne se voit qu'au redémarrage. Mesuré au lecteur d'OpenSSH : la ligne à virgule est refusée, la même
avec une espace est lue. Le contre-témoin d'`install.sh` comptait des motifs et la laissait passer. Signalé sur
`INSTALL.md` en migrant trois machines, qui avaient été éditées à la main et n'étaient pas touchées ; le même défaut
dans `install.sh` a été trouvé en le vérifiant.

- **`cle-amorcage.sh`, neuf**, assemble la ligne (une espace devant une clé nue, une virgule devant des options déjà
  présentes) et la relit : la forme d'abord, puis la lecture par `ssh-keygen` quand il est installé. `install.sh`
  l'appelle et ne remplace le fichier que si la relecture passe ; le §8b le fait relancer avant la régénération.
- **La vérification finale d'`install.sh` juge chaque pièce de l'image**, au lieu de se taire dès qu'une seule est
  présente, et exige le script de secours quand dropbear est embarqué, comme le garde-fou post-update.
- **`tests/test_cle_amorcage.sh`** : 25 cas, rouge sur 8 contre la 0.6.2 ; deux canaris replantent la virgule et une
  relecture qui laisse tout passer.

## [SelfModerate v0.8.0] — 7 novembre 2026

### SelfModerate 0.8.0 : lever n'est plus gracier, et un refus du journal ne défait plus le vote — 4 novembre 2026

La 0.8.0 répond aux demandes d'un deuxième hôte, qui fait du moteur la seule source de ses bans. Aucun changement de
schéma.

- **Lever n'est plus gracier** : `adminLever()` arrête une peine et garde les strikes, ceux d'un arbitre compris — un
  ban, une levée, un ban signalent l'enchaînement (`bans_arbitre`). `adminProlonger()` repousse l'échéance d'un ban
  d'arbitre en cours, même épisode, motif exigé ; un ban automatique ne se rallonge pas, l'arbitre le lève puis pose le
  sien. Une durée qui atteindrait `SANS_FIN` est refusée. Un arbitre peut poser un ban sans fin, ou y porter un ban d'arbitre en cours :
  l'échéance vaut `Moderate::SANS_FIN` et n'arrive pas, le lever ou le gracier exige un motif, et le signal
  `ban_sans_fin` le garde parmi les signalements ouverts, hors de la file. La machine ne prononce toujours aucun ban sans
  fin.
- **Un refus du journal au début d'un ban automatique ne défait plus le vote** : la chute est signalée avec le ban dû
  (`ban_en_attente`), et le vote négatif suivant le retente.
- **Un votant absent d'`accounts`, ou dont `created_at` n'est pas un horodatage entier en secondes, ne vote plus** : il
  paraissait très ancien.
- **Une table `dm` absente lève une `LogicException` qui la nomme**, l'erreur de la base chaînée ; une `dm` présente qui
  échoue garde son erreur.
- **Quatre réglages dans `Config`** : `banAutomatique` (éteint, une réputation au plancher est signalée sans ban),
  `signalPerteDuVote` (actif : la perte du droit de vote se signale, `droit_de_vote_perdu`), `messagesPourVoterAvantAge`
  (les messages qui dispensent de l'ancienneté anti-Sybil ; 0 n'en dispense personne), `motifsVotantsMin` (sous ce
  nombre de votants distincts, `reasonsFor()` ne rend rien). Les valeurs par défaut gardent le comportement de la 0.7.1,
  sauf le signal de perte du vote.
- La documentation dit ce qu'une `dm` vide éteint, ce qu'un hôte sans journal construit ne doit pas servir, et comment
  un hôte aux autres noms de tables branche le moteur par des vues temporaires — un cas du banc le joue.
- Le lab : la console lève, rallonge et gracie par trois boutons distincts, et nomme les trois causes neuves.

**Pour un intégrateur** : un `Journal` qui filtre les actes accepte `ban_prolonge`, la cause `levee` de `ban_leve` et la
clé `sans_fin` ; `duree` et `reste` y valent `null` pour un ban sans fin. Une console d'arbitre nomme `ban_en_attente`,
`droit_de_vote_perdu` et `ban_sans_fin`, et une page qui date une échéance teste d'abord `Moderate::estSansFin()`.
`Config` refuse un palier `dureesBan`, ou un `dureeBanAdminSecondes`, qui atteindrait `SANS_FIN` : une configuration
qui écrivait `PHP_INT_MAX` pour dire « infini » lève à sa construction — l'échéance débordait, et le banni ne se lisait
plus banni. Le détail : la section « Statut » de [`bi-self/selfmoderate/README.fr.md`](./bi-self/selfmoderate/README.fr.md).

## [SelfRecover v0.13.3] — 7 novembre 2026

### SelfRecover 0.13.3 — l'arbitre peut accorder un niveau 3 sans retour — 6 novembre 2026

Correctif d'un défaut critique au barème, préexistant depuis la 0.13.0 et mesuré par les deux audits de la 0.13.2 :
la fenêtre d'un niveau 3 range les secrets de qui tient le compte à la reprise, quel qu'il soit. Après un niveau 3
frauduleux remarqué une fois sa fenêtre échue, le niveau 3 légitime du titulaire rouvrait un retour à l'auteur de la
fraude ; après un papier volé, le voleur revenait à chaque cycle, et à la fin il gardait le compte. L'arbitre n'avait
aucun geste pour accorder un niveau 3 sans rouvrir un retour à celui qu'il écartait. Aucune rupture de contrat :
`StorageInterface` ne change pas, et un adaptateur dont `ouvrirFenetre()` suit son contrat n'a rien à reprendre.

- **`Escalade::trancher()` prend `sansRetour`**, en dernier paramètre, `false` par défaut. Avec un accord, la reprise
  de ce dossier ouvre une fenêtre déjà échue : qui tient alors le compte n'y revient ni par sa passphrase ni par ses
  codes, que `parCode()` traite comme des codes inconnus. Le choix est écrit avec la décision, dans sa transaction,
  par une fenêtre de durée nulle que seule la reprise de ce dossier reconnaît ; la fenêtre d'avant, close ou échue, est
  remplacée dès la décision, et la décision relit la marque : un stockage qui ne la range pas la fait lever
  (`LogicException`), sans rien trancher. **Sur une fenêtre encore ouverte et non reprise, le geste est refusé**
  (`fenetre_ouverte`, avec son échéance) : cette fenêtre garde les secrets de qui tenait le compte avant le niveau 3
  qui l'a ouverte — le voleur d'un papier, peut-être —, et la marque n'y serait qu'une prolongation. L'arbitre accorde
  sans retour une fois qu'elle est échue, ou close après un retour. Un retour validé entre la lecture de la décision
  et sa transaction est vu par elle (`reprise_en_cours`), et rien n'est tranché. Avec un refus, le paramètre fait
  refuser la décision.
- **Les réponses le disent** : `sans_retour` dans celles de `trancher()` et de `reEnroler()`, dont `fenetre_jusqua`
  vaut alors l'instant de la reprise ; `fenetre()` gagne la clé `sans_retour`, son `etat` restant `echue`. L'arbitre
  reçoit un message à part (`l3.accepte_sans_retour`).
- **La limite reste, déplacée** : la bibliothèque ne sait toujours pas qui tenait le compte à bon droit. Le geste
  fait de ce jugement celui de l'arbitre ; un arbitre trompé qui l'emploie retire au vrai titulaire son seul retour,
  et la fenêtre née échue permet aussitôt la lecture du séquestre de l'archive née de ce niveau 3
  (`lecture_admin_permise`). Il se réserve à un dossier qui montre que le compte a été pris. Le lab ne l'expose pas. Sans le geste, les bornes
  valent par fenêtre, comme avant : le modèle de menace, les whitepapers et les README le disent.

Mesuré : `sanity_escalade` passe à 287 cas, chacun des deux cas du défaut joué sans le geste puis avec ; une étape
de canaris neuve, six canaris, chacun vu rouge sur son cas. Relu avant l'envoi par un audit, qui a trouvé le geste
sans effet sur une fenêtre encore ouverte : corrigé ici par le refus.

## [SelfDataGuard v0.9.0] — 6 novembre 2026

### SelfDataGuard 0.9.0 — un séquestre que l'administrateur seul n'ouvre plus — 6 novembre 2026

Sous un **gardien** — un second détenteur que l'intégrateur fait tourner hors de la machine qui sert —, le séquestre
est scellé deux fois : l'administrateur n'ouvre la boîte intérieure qu'une fois le gardien la lui a rendue, après avoir
inscrit la remise, et le gardien signe pour le titulaire ce qu'il a remis pour l'escrowId que la session calcule depuis
la clé maîtresse (`escrowReads()` : établi, ou « non établi » avec son motif, jamais « aucune remise ») : une ligne de
séquestre supprimée, remise d'une sauvegarde, réécrite ou illisible n'ôte au titulaire ni la vue ni l'objection, et un
gardien qui ne répond pas ne cache que lui-même. Chaque dépôt tire une clé de séquestre neuve. Un délai, réglé par le
gardien, change toute lecture, d'archive comprise, en annonce à laquelle le titulaire seul peut s'opposer, sous la clé
d'objection du séquestre — l'escrowId en est l'empreinte ; qui joint le gardien hors de la cérémonie attend aussi. La
base inscrit le gardien et la clé d'administration ; un gardien remplacé (`changeKeeper()`) n'est jamais repris et
reste donné aux façades et à la cérémonie : chaque dépôt y retire le séquestre (`retire()`, un jeton qui nomme le
gardien visé), et la cérémonie lit encore ce qui lui reste scellé. Vider le registre des anciens n'en cache aucun à
une façade qui les a reçus : elle les y réinscrit, et `changeKeeper()` refuse de prendre comme nouveau gardien un
gardien qui a pris des retraits. Un ancien disparu pour de bon s'oublie par `forgetFormerKeeper()`, l'exploitant
cessant de le donner aux façades comme à la cérémonie. La passe de
l'exploitant (`seal-to-keeper`) scelle au gardien les séquestres d'avant, sans aucun secret en main ;
`bin/keeper-conformance.php` éprouve un gardien.

Rupture pour un stockage à soi (une colonne de révision, trois méthodes, le record du séquestre bâti par
`EscrowRecord::parse()`, un troisième fichier pour `bin/storage-conformance.php`) et pour la cérémonie (un gardien,
nommé ; `DATAGUARD_KEEPER_FILE`). Corrige quatre défauts du code publié, dont deux re-scellements d'une même lecture qui
réussissaient tous les deux. Un retour à la 0.8.0, mesuré, ferme au titulaire un séquestre déposé sous gardien. Le
détail, la migration et les limites déclarées :
[`self-security/selfdataguard/CHANGELOG.md`](./self-security/selfdataguard/CHANGELOG.md).

Mesuré : 942 cas sur 14 suites (le gardien 208, la conformité du stockage 95) ; cinq étapes de canaris neuves (9,
147, et trois de 3), chacun vu rouge sur son cas.

## [SelfModerate v0.7.1] — 1er novembre 2026

### SelfModerate 0.7.1 : une reprise oubliée se dit à l'arbitre, et le vote d'un tiers ne tombe plus pour un autre compte — 30 octobre 2026

La 0.7.1 corrige ce qu'un audit à deux visions de la 0.7.0 a relevé. Aucun changement de schéma.

- **Une reprise oubliée se dit à l'arbitre** : `bansEnCours()`, `flaggedForReview()` et `signauxOuverts()` lèvent
  `RepriseManquante`, une `LogicException` nommée, au lieu d'afficher « rien à revoir ». Le balayage saute ce compte au
  lieu de s'y arrêter.
- **Le vote d'un tiers ne tombe plus pour un autre compte** : le premier vote négatif d'une tranche balaie le site, et
  une reprise oubliée, ou une levée pour meute que le journal refuse, sur un compte qu'il ne vise pas — votants de la
  meute de sa cible compris, consignés alors sans leur signal de récidive —, ne le défont plus. Sur un autre compte, la
  reprise oubliée d'un votant fait attendre l'épisode, levée de la victime comprise : si sa peine échoit avant la
  reprise, la victime garde son strike, que la grâce rend. Une levée refusée se signale sur la victime (`levee_en_attente`)
  jusqu'à ce qu'elle soit faite, graciée ou classée : une peine qui échoit avant le balayage suivant ne la laisse plus
  se perdre en silence. `detectPackVoting()` nomme les comptes sautés (`comptes_sautes`). Une erreur après laquelle la
  base a défait une transaction du moteur, celle du vote ou celle du planificateur, et une `\Error`, remontent.
- **Un motif qui n'est pas de l'UTF-8 valide est refusé** par `validateReason()`.
- **Toute valeur texte d'un acte arrive au journal en UTF-8 valide** : une cause lue en base n'empêche plus de classer,
  de bannir, ni de refermer une peine.
- **Un compte que le journal refuse à chaque passe ne retient plus les comptes signalés qui le suivent.**
- **`balayerBansEchus()` refuse la transaction d'un hôte**, et un vote refusé dans celle-ci n'écrit plus la ligne de son
  votant.
- Le lab : une page qui lève après son en-tête rend un 500 et non une page coupée, `/api/` glissé dans son chemin
  compris ; la console dit la reprise oubliée sans dire ses listes vides, et nomme la levée en attente ; le planificateur
  referme aussi les peines échues, nomme les comptes sautés, et rend un 500 sur une panne de la base au lieu de la ranger
  parmi les refus du journal.

**Pour un intégrateur** : une console d'arbitre entoure ses listes comme son balayage et nomme la cause
`levee_en_attente` ; un planificateur lit `comptes_sautes` ; `balayerBansEchus()` s'appelle hors de la transaction de
l'hôte. Le détail : la section « Statut » de
[`bi-self/selfmoderate/README.fr.md`](./bi-self/selfmoderate/README.fr.md).

---

## [SelfRecover v0.13.2] — 1er novembre 2026

### SelfRecover 0.13.2 — le retour garde ce qu'il devait reprendre — 31 octobre 2026

Correctif du retour du titulaire dans la fenêtre d'après un niveau 3. Aucune rupture de contrat : ni
`StorageInterface` ni la forme des réponses ne changent ; un refus neuf, `reprise_en_cours`, s'ajoute, et
`accord_perime` gagne une cause. Les constats viennent de deux intégrateurs qui ont relu la 0.13.1 contre leur
code ; l'audit du correctif à deux visions en a trouvé d'autres, corrigés ici avant l'envoi.

- **Au retour, la passphrase apportée ne peut être ni celle d'avant ni celle du demandeur.** La règle « celle que
  tu apportes doit différer de l'ancienne » n'était jugée que sur une récupération ordinaire : au retour, le
  titulaire pouvait reposer la passphrase d'avant — celle qu'il vient de servir, et peut-être celle qu'on lui a
  volée —, ou celle du demandeur, que le demandeur connaît. Elle est désormais jugée contre les deux, aux deux
  niveaux ; au niveau 1, celle d'avant dans n'importe quel ordre de ses mots.
- **Un second niveau 3 n'écrase plus une fenêtre reprise.** Le titulaire revenu, la fenêtre attend que l'arbitre
  la close ; un second niveau 3 accordé entre-temps la remplaçait, effaçait la trace du retour, et l'arbitre ne
  pouvait plus clore — le coffre restait gelé sans issue. `Escalade::trancher()` refuse d'accorder tant qu'elle
  n'est pas close (`reprise_en_cours`), et un accord qui n'a pas été rendu après sa clôture ne s'exécute pas, même
  la fenêtre close (`accord_perime`) : rendu avant le retour, il jugeait un compte que ce retour a changé ; écrit
  pendant lui, il porte une date postérieure au retour, car `trancher()` lit la fenêtre hors de toute transaction.
  Une fenêtre close est jugée sur sa date de clôture seule : le contrat n'oblige pas un adaptateur à garder la date
  du retour. Un tel accord ne garde plus la place du niveau 3 ; `reEnroler()` le relit dans sa transaction.
- **Cette relecture ne tient que sous un isolement que le stockage fournit, et le contrat le dit**
  (`StorageInterface::ouvrirFenetre()`, le modèle de menace) : SQLite le tient ; les niveaux par défaut de
  PostgreSQL (`READ COMMITTED`) et d'InnoDB (`REPEATABLE READ`) ne le tiennent pas. Il faut `SERIALIZABLE` ou le
  verrou de la ligne lue ; quand l'intégrateur enveloppe l'appel dans sa transaction, c'est la sienne qui décide.
- **Le lab a une route de clôture.** Sa console d'arbitrage montre une fenêtre reprise et la clôt
  (`/api/admin_window_close.php`) : sans elle, plus aucun niveau 3 ne s'accordait sur ce compte.
- **Le message du retour dit quand changer le mot mémorisé** : après la clôture, pas avant, car d'ici là le coffre
  d'avant ne s'ouvre qu'avec lui. Sans suite branchée, il n'annonce plus de coffre en lecture seule.
- **Des textes qui disaient faux** :
  - « les secrets d'avant valent une fois chacun » : ils valent pour un seul retour, le premier servi ferme la
    fenêtre — dans les docblocks, les schémas, le modèle de menace, l'architecture, les whitepapers et les README.
    L'entrée de la 0.13.0 ci-dessous le disait aussi ;
  - le frein par compte du niveau 2 « indiscernable » : il rend le libellé du frein par adresse, pas son temps ;
  - « le litige reste ouvert » après le retour : c'est la fenêtre qui attend sa clôture ;
  - le pont `Pont\CoffreSuitLaReprise`, annoncé par `SuiteDeReprise`, n'existe pas : l'intégrateur l'écrit.
- **« Litige » disait « fenêtre »** : ce que l'arbitre clôt après un retour est la fenêtre, pas un litige que le
  titulaire aurait ouvert — dans les messages, les docblocks (et trois de SelfDataGuard qui décrivent cette clôture),
  le modèle de menace, l'architecture et les whitepapers.
- **La bibliothèque ne remet plus une passphrase qu'elle refuserait** — préexistant. Les mots étaient tirés avec
  remise : environ une passphrase engendrée sur cinq cents répétait un mot, que `validerPassphraseApportee()` refuse
  quand on l'apporte, et un banc qui apportait ces tirages rougissait au hasard. `Wordlist::generate()` tire désormais
  sans remise, et l'entropie qu'il annonce est celle de ce tirage ; l'aperçu `tools/entropy-lab/` aussi.
- **Trois refus du niveau 3 ne parlaient que français** : `sesame_invalide`, `expire` et `accord_perime` passent
  désormais par `Messages`, comme les autres.
- **Le modèle de menace dit une condition et deux prix** :
  - au niveau 1, l'échéance commune des refus cache le second Argon2id d'une passphrase d'avant tant que deux
    Argon2id tiennent dans `delaiRefusUs` sur l'hôte — à mesurer là ;
  - les bornes du cas symétrique valent par fenêtre, pas par compte : chaque niveau 3 ouvre un retour à qui tenait
    le compte juste avant — le voleur d'un papier, cycle après cycle, ou l'auteur d'un niveau 3 frauduleux remarqué
    après l'échéance de sa fenêtre. Présent depuis la 0.13.0 ; aucune version n'y répond encore ;
  - les mêmes mots dans un autre ordre passent là où la passphrase remplacée n'est connue que par son empreinte —
    niveau 2, retour par code, niveau 3 : qui tient l'ancien papier est alors à 720 ordres au plus pour six mots,
    au niveau 1.
- Les deux whitepapers en DOCX sont régénérés depuis leur Markdown : ils dataient de la 0.12.5.

---

## [SelfRecover v0.13.1] — 31 octobre 2026

### SelfRecover 0.13.1 — le titulaire qui revient par ses codes d'avant n'est plus arrêté par le demandeur, ni par son propre sel — 30 octobre 2026

Correctif de la fenêtre de la 0.13.0. Aucune rupture de contrat : `StorageInterface` ne change pas, et
`SelParCodeInterface` demande moins qu'avant.

Après un niveau 3, le compte porte deux lots de codes : ceux d'avant, qui restent au titulaire pendant la
fenêtre, et le lot neuf que `reEnroler()` remet au demandeur. Deux défauts fermaient le retour par code,
mesurés sur la 0.13.0 en comparant la montée d'un intégrateur à la bibliothèque ; l'audit du correctif à deux
visions en a trouvé trois de plus, corrigés ici avant l'envoi.

- **Le demandeur remplissait, avec ses propres codes, le compteur qui juge ceux du titulaire.** Les deux lots
  étaient comptés sous la même étiquette, celle du nom : vingt échecs étalés sur une heure suspendaient le
  niveau 2 du compte, et le code d'avant était refusé jusqu'à l'échéance de la fenêtre, au profit du demandeur.
  Un code d'avant est désormais compté sous `Etiquette::PREFIXE_L2_RETOUR` (`Recovery::etiquetteRetourL2()`),
  que seul qui tient un code d'avant peut écrire.
- **Le demandeur réarmait la suspension des codes d'avant par ses propres gestes** — préexistant. Le dernier
  lot émis et la dernière réussite de niveau 1 sont, pendant la fenêtre, les siens : qui tenait aussi la feuille
  d'avant essayait le mot d'avant 58 fois en trois heures au lieu de 20, et un mot trouvé lui donnait le retour
  du titulaire. Le compteur des codes d'avant ne se réarme plus qu'à l'ouverture de la fenêtre. La règle : un
  compteur ne se réarme que par les gestes de qui tient les secrets qu'il juge.
- **Le lot neuf du titulaire revenu héritait du frein que le demandeur venait de remplir**, un quart d'heure. Le
  frein par compte compte désormais depuis le dernier réarmement quand il est plus récent que le quart d'heure
  glissant. Posé sans la correction précédente, ce remède aurait laissé le mot d'avant se chercher sans fin :
  un cas du banc le garde.
- **La route du sel rendait un faux sel pour un code d'avant**, dans le lab, et chez tout adaptateur qui ne
  cherchait que le lot en place, sans erreur. `Recovery::selDeDerivation()` cherche désormais elle-même le sel
  que la fenêtre garde (`trouverAncienCodeParIndex()`, `fenetreDuCompte()`), et `SelParCodeInterface` ne demande
  plus que le lot en place. Elle fait ces lectures pour tout code, trouvé ou non : lire seulement quand
  l'adaptateur ne trouvait rien rendait un code inconnu plus lent qu'un code en place, à l'encontre de ce que
  la route promet. Le lab passe par la bibliothèque, et le repli de `StockagePdo`, devenu redondant, sort.
- **`Recovery::estCodeDeRetour()`**, neuve : elle dit, avant le plafond de service d'un intégrateur, qu'un code
  est un code d'avant d'une fenêtre encore ouverte. Un plafond compté avant de savoir quel compte est visé se
  remplit avec des codes au hasard, et ferme le retour comme le compteur partagé le fermait. Un HMAC et deux
  lectures indexées, sans Argon2id ; la réponse vraie suppose de détenir un code d'avant.
- **La forme de la réponse d'un retour entre au contrat** : `titulaire_reprend`, un lot `codes` neuf et pas de
  `codes_restants`, `mot_memorise_a_changer`, aux deux niveaux. Le README disait « `codes_restants` à chaque
  usage » ; l'enveloppe du lab, qui l'avait suivi, perdait le lot neuf et levait un avertissement. Elle le
  transmet, aux deux niveaux, et la page le montre.

Le modèle de menace dit les deux lots, la règle du réarmement, le demandeur qui partage l'adresse du titulaire,
le plafond de l'intégrateur et l'étiquette que doit lire son frein.

Mesuré : `sanity_escalade` 257 cas (huit neufs), `sanity_sel_session` du lab 11 (six neufs, jusqu'au parcours du
navigateur après un vrai niveau 3, aux deux niveaux), `sanity_sel_derivation` 12 (deux neufs : les mêmes lectures
pour tout code), la console du lab 16 — le préfixe neuf y entre seul ; `sanity_recovery` 89, `banc_stockage_pdo`
207, `sanity_suite_reprise` 17, `sanity_etiquettes` 12, l'équivalence du lab 128. Une étape de dix canaris, chacun
vu rouge sur son cas.

---

## [SelfRecover v0.13.0] — 29 octobre 2026

### SelfRecover 0.13.0, lot C — le ticket de reprise : le coffre n'accepte plus un geste que la récupération n'a pas décidé — 29 octobre 2026

Rupture de contrat : `StorageInterface` gagne les méthodes des tickets, et SelfDataGuard 0.8.0 les exige.

`reEnroler()` et la remise en service d'un coffre archivé sont des gestes que seule une récupération
aboutie autorise. Jusqu'ici, rien ne le vérifiait côté coffre : un appelant qui tenait la façade de
SelfDataGuard pouvait les demander sans qu'aucune récupération les ait décidés.

- SelfRecover émet un ticket **dans sa transaction**, pour chaque niveau 3, chaque retour du titulaire
  et chaque clôture de fenêtre. Une fenêtre garde celui de son premier niveau 3 : un dossier rejoué
  n'en fabrique pas un second.
- SelfDataGuard, muni d'une source `RecoveryTickets`, exige un ticket **du bon genre avant toute
  dérivation** pour `reEnroll()`, `reinstateArchive()`, `freeze()` et `unfreeze()`, et le refuse par
  `RecoveryTicketException` — donc sans payer l'Argon2id d'un geste qu'il va refuser.
- Le ticket qu'une écriture applique est inscrit dans la transaction de cette écriture, **une fois par
  opération** : un rejeu ne retrouve pas son ticket et s'arrête. `archiveOfTicket()` nomme l'archive
  qu'un ticket de niveau 3 a rangée, pour un titulaire qui revient après deux niveaux 3.
- Sans source de tickets, les quatre méthodes n'en demandent aucun : une installation qui n'a pas de
  récupération derrière son coffre n'a rien à changer.

Mesuré sur `716c484` : `sanity_escalade` 249 cas, `sanity_recovery` 89, `sanity_suite_reprise` 17,
`banc_stockage_pdo` 207, le couplage des deux bibliothèques 13 et leur parcours 27 ; les treize suites
SelfDataGuard 679 cas, dont le cas de conformité `tickets-applied-once`. Les 61 canaris de l'étape
SelfDataGuard rejoués, chacun vu rouge sur son cas.

### SelfRecover 0.13.0, lot C — deux récupérations de niveau 1 simultanées ne réussissent plus toutes les deux — 28 octobre 2026

Rupture de contrat : `StorageInterface::remplacerEmpreintes()` prend un quatrième paramètre.

`parPassphrase()` lit l'empreinte de la passphrase, joue son Argon2id, puis la remplace. Le remplacement
était un `UPDATE` sans condition : deux requêtes portant la même passphrase recevaient toutes les deux un
accès rendu, et le compte gardait le mot de passe de celle qui écrivait en second. Une passphrase servait
deux fois, et l'un des deux mots de passe affichés n'ouvrait rien. Mesuré par la passe d'architecture du
lot C, trois fois sur trois.

- `remplacerEmpreintes($compteId, $motDePasse, $passphrase, ?string $passphraseLue)` n'écrit que sur un
  compte dont la passphrase rangée est encore celle qui a été lue, et lève `PassphraseDejaConsommee`
  sinon — le modèle de `consommerCode()` et de `CodeDejaConsomme`. `null` écrit sans condition :
  `parCode()`, dont le code consommé a déjà tranché la course, et l'inscription par l'application.
- La requête perdante reçoit le refus ordinaire, après l'échéance commune, sans qu'aucun secret neuf lui
  soit montré.
- Les adaptateurs du lab et de la démo duo suivent.

`sanity_recovery` passe à 89 cas (85 sous `tor-onion`), `banc_stockage_pdo` à 204. Deux canaris, chacun vu
rouge sur son cas.

### SelfRecover 0.13.0, lot B — après un niveau 3, le titulaire qui revient avec un secret d'avant l'emporte — 28 octobre 2026

Rupture de contrat : `StorageInterface` gagne sept méthodes, et deux tables s'ajoutent au schéma.
SelfDataGuard passe à 0.8.0 pour suivre.

Un niveau 3 rend le compte à qui convainc l'arbitre. Jusqu'ici c'était sans retour : `reEnroler()`
remplaçait tous les secrets à l'instant, et un titulaire qui retrouvait son papier le lendemain n'avait
plus qu'un nouveau dossier pour contester.

- La reprise ouvre une fenêtre de 14 jours, réglable de 7 à 30 (`fenetreDuree`). La passphrase, le mot
  mémorisé, son sel et les codes papier non consommés d'avant y restent valables, une fois chacun ;
  l'ancien mot de passe n'y entre pas.
- Un secret d'avant servi au niveau 1 ou 2 dans la fenêtre rend le compte au titulaire : mot de passe,
  passphrase et codes neufs, son ancien mot mémorisé et son sel rendus, les sessions et les appareils du
  demandeur révoqués. La réponse porte `titulaire_reprend` et `mot_memorise_a_changer`.
- `Escalade::fenetre()` dit l'état de la fenêtre, avec `lecture_seule` pour le coffre et
  `lecture_admin_permise` pour le séquestre de l'archive. `cloreFenetre()` lève la lecture seule : c'est
  le geste de l'arbitre, jamais de l'horloge. `purgerFenetres()`, appelé par `bi-self/selfrecover/tools/purger.php`, efface
  les secrets d'une fenêtre échue sans qu'aucun ait servi.
- Au niveau 1, les refus tiennent une échéance commune : le second Argon2id que coûte une ancienne
  passphrase ne dit pas, au chronomètre, qu'un compte sort d'un niveau 3.
- SelfDataGuard 0.8.0 : `reinstateArchive()` remet en service le coffre archivé au niveau 3, index
  compris, et range celui du demandeur en archive ; `freeze()` le tient en lecture seule jusqu'à la
  clôture. Le parcours des deux bibliothèques joue la fenêtre de bout en bout (27 cas).
- Le prix est déclaré au modèle de menace : la fenêtre fait primer un secret d'avant sur le jugement de
  l'arbitre, donc un papier volé reprend un niveau 3 que son titulaire avait fait à cause du vol, tant
  que la fenêtre dure.

`sanity_escalade` passe à 247 cas, `banc_stockage_pdo` à 203, le contrat à 53 méthodes. Vingt et un
canaris, chacun vu rouge sur son cas.

### SelfRecover 0.13.0, lot A — sous un service caché, ouvrir un dossier de niveau 3 se paie — 27 octobre 2026

Rupture de contrat : `StorageInterface` gagne une méthode, et une table s'ajoute au schéma.

Derrière un service caché, l'adresse ne dit rien. Le seul frein du niveau 3 était donc un plafond sur
tout le service, et vingt ouvertures anonymes par heure le fermaient à tous les comptes. Le frein
devient un coût.

- `Escalade::epreuve($nomCompte)` émet une épreuve de calcul : signée par le sel du déploiement, liée
  au nom demandé, valable cinq minutes. Le navigateur la résout (`client/sr-epreuve.js`), et
  `ouvrir($nom, $empreinteSesame, $ip, $maintenant, $epreuve, $solution)` la vérifie puis la consomme
  une seule fois. Un refus de l'épreuve porte une épreuve neuve, et tombe avant la recherche du
  compte : il ne dit rien de son existence.
- L'épreuve n'est exigée que sous un profil où l'adresse ne discrimine rien. Sous `clearweb`, le frein
  par adresse suffit, et rien ne change.
- Sa difficulté part de 16 bits et monte d'un bit toutes les dix ouvertures du service dans l'heure,
  et à chaque ouverture sur un même nom, jusqu'à 19 bits. Elle se relit à la remise : une épreuve tirée
  au calme ne suffit plus si la charge a monté. Le nom fait payer, il ne refuse jamais : un tiers ne
  ferme pas le niveau 3 d'autrui. Ce que ce prix trahit est déclaré : qu'un nom a été visé dans
  l'heure, pas qu'il existe.
- Le plafond de service passe de 20 à 500 ouvertures par heure : un dernier recours, que quelques
  épreuves payées ne suffisent plus à tirer.
- `StorageInterface::consommerEpreuve($empreinte, $expire, $maintenant): bool`, atomique par une clé
  unique ; la table `l3_epreuves`. Un adaptateur existant ajoute les deux ; `schema.sql` crée la table
  à son prochain chargement.
- `tools/mesure-epreuve.html` mesure ce que l'épreuve coûte dans le navigateur qui l'ouvre.

Mesures, sur vingt épreuves de 16 bits : 0,33 s en moyenne à `client/sr-epreuve.js` sous Node 20 sur un
poste de bureau, et la vérification PHP accepte les vingt solutions ; 0,94 s en moyenne et 3,34 s au
pire dans Firefox sur un téléphone Android 16. Le plafond de 19 bits coûte donc environ 7,5 s en
moyenne sur ce téléphone, pendant une attaque. `sanity_escalade` passe
à 225 cas, `banc_stockage_pdo` à 192. Neuf canaris, chacun vu rouge sur son cas.

---

## [SelfModerate v0.7.0] — 29 octobre 2026

### SelfModerate 0.7.0 : une lecture n'écrit plus rien, et aucune sanction ne passe sans trace — 28 octobre 2026

La 0.7.0 ferme ce que deux audits de la 0.6 ont relevé.

- **Une lecture n'écrit plus rien** : `getReputation()` et `canVote()` calculent l'état de l'instant ; un vote,
  un geste d'arbitre ou le balayage l'inscrivent. Une page servie sans session ne fait plus écrire le serveur.
- **Pas de sanction sans trace** : sans journal, aucun geste d'arbitre ; dans la transaction d'un hôte, ni geste
  ni ban automatique.
- **Un signalement par cause** (`mod_signaux`), et un geste qui refuse de fermer ce que l'arbitre n'a pas vu.
- **Les bans d'arbitre se comptent à part**, et leur répétition se signale.
- Le lab : la page de convalescence dit le rythme de la config, les durées se lisent dans l'unité de leur
  grandeur, et la démonstration de meute exerce la défense qu'elle annonce.

**Rupture pour un intégrateur** : la colonne `strikes_admin` et la table `mod_signaux` entrent au schéma attendu,
et une base de la 0.6 appelle `migrerSignaux()` une fois. Le détail, et la marche à suivre : la section
« Statut » de [`bi-self/selfmoderate/README.fr.md`](./bi-self/selfmoderate/README.fr.md).

---

## [SelfModerate v0.6.1] — 19 octobre 2026

### Un vote s'inscrit tout ou rien, et une lecture ne paie que ce que l'état demande — 19 octobre 2026

Version de correctif : aucune promesse ne change, aucun schéma ne bouge.

- **Un vote s'inscrit tout ou rien.** `applyVote()` tient ses écritures dans une transaction, ouverte par
  `BEGIN IMMEDIATE` quand l'hôte n'en a pas ; dans la transaction de l'hôte, derrière un point de reprise,
  pour qu'un vote refusé n'y laisse rien et que l'hôte reste maître de la sienne. Ce qui refuse sans rien
  écrire — paramètres, droit de vote, motif, cible — se décide avant le verrou, et une peine échue du votant
  ou de la cible se referme avant que la transaction s'ouvre : son entrée au journal n'est pas défaite avec
  un vote qui échoue. Une coupure entre le vote inscrit et son effet laissait un vote dont une annulation
  ultérieure aurait rendu un point jamais pris. Les écritures d'un downvote ne font plus qu'une transaction :
  3,8 ms → 2,1 ms par downvote en régime établi, chaque compte ayant déjà sa ligne, mesurés le 19 octobre
  sur disque réel. Ferme un défaut relevé par l'audit de la 0.5.0 : le vote n'était pas transactionnel.
- **Lire une réputation ne coûte qu'une requête** quand l'état n'appelle ni convalescence ni clôture de
  peine. Une lecture insérait « si absent » avant de lire : un verrou d'écriture par appel, trois appels par
  vote, un par message affiché sur une page de fil. En régime établi, chaque compte ayant sa ligne de
  modération, un downvote passe de 23 à 14 requêtes (harnais sur disque réel) ; la première lecture d'un compte
  sans ligne en coûte trois de plus, parce qu'elle prend le verrou d'écriture. Quand l'état appelle une écriture — ligne
  absente, convalescence, peine échue —, elle se fait sous le verrou d'écriture, état relu sous lui : une peine
  échue lue par plusieurs à la fois ne s'inscrit plus qu'une fois au journal, et aucun lecteur n'échoue pour
  un autre.
- **L'en-tête du banc ne dit plus que la détection est purement temporelle**, ce qui était faux depuis le
  21 août et que l'audit de la 0.5.0 avait relevé. Les étiquettes d'anciens audits sortent des commentaires
  du moteur et de la route de balayage du lab ; un helper par vote neutralisé et par signal d'état levé.

Banc : 80 contrôles, trois neufs — le vote tout ou rien, la transaction de l'hôte respectée, la lecture
d'un compte calme en une requête —, chacun vu rougir.

---

## [SelfModerate v0.6.0] — 16 octobre 2026

### Une meute ne pèse pas plus qu'un membre seul, et le moteur ne punit plus sur la foi d'un lien — 16 octobre 2026

Version mineure : le schéma attendu gagne une colonne, et des promesses du README changent. Elle corrige
les défauts qu'un audit de la 0.5.0 a relevés ; tous étaient antérieurs à la 0.5.0.

- **Une meute ne pèse pas plus qu'un membre seul.** La meute se reconnaît à un message privé dans chaque
  sens entre deux votants. Ce lien ne distingue d'une coordination ni deux amis de bonne foi, ni un lien
  fabriqué par la cible elle-même (un compte jetable et une seule réponse) : les peines qui reposaient
  dessus frappaient des membres honnêtes, au choix d'un tiers. Dans un groupe lié qui vise une cible, le
  premier votant garde désormais ses votes et ceux des autres sont annulés ; un membre dont le vote a déjà
  été annulé relie encore les autres. Plus aucune suspension ni retrait de points automatique : dès le
  deuxième épisode, le votant est signalé à l'arbitre (`meute_recidive`), et seulement s'il a revoté
  contre la cible depuis son dernier épisode sur elle. L'épisode se compte depuis son début ; une meute
  qui frappait toutes les 23 heures restait au premier rang pour toujours. Deux passages concurrents
  n'annulent ni ne rendent deux fois le même vote.
- **Une meute ne lève que le ban qu'elle a causé.** Chaque vote garde ce qu'il a réellement changé à la
  réputation (`mod_votes.effet`). L'annulation rend la somme de ces effets, et non plus le nombre de votes
  annulés : des votes posés au plancher, pendant un ban, rendaient un point chacun. Un ban automatique ne
  se lève que si des votes annulés, posés avant son début, avaient un effet, et la levée ne retire que le
  strike de ce ban. Deux comptes liés levaient tout ban automatique en cours et effaçaient l'escalade. Un
  vote d'avant la colonne n'a pas d'effet connu : il ne se rend pas et ne cause aucun ban.
- **La grâce d'un arbitre lève aussi une suspension de vote et efface le rang de meute.** Aucun geste ne
  le permettait. Le rang s'efface par une ligne `grace`, qui garde l'historique lisible.
- **Un geste neuf, `adminClasser()`, clôt un signalement sans rien toucher d'autre**, motif exigé. Seule
  la grâce le levait, en remettant la réputation au départ.
- **Une salve qui mène au ban reste signalée, et l'arbitre voit la composition de chaque chute.** Le
  signal d'une salve était écrasé par celui du ban, effacé à sa fin et écarté de la liste « à revoir ».
  Un signal d'état n'écrase plus jamais un signal de comportement. Pour une coordination espacée, que
  rien ne reconnaît, `bansEnCours()` rend la composition d'un ban automatique : le nombre de votants qui
  l'ont causé sur la fenêtre de meute qui le précède, l'âge de leurs comptes, le temps entre le premier
  et le dernier vote.
- **La borne du graphe garde les votants récents, et une troncature se signale.** Coupé par identifiant
  croissant, le graphe écartait les comptes les plus récents. La borne passe de 30 à 200 votants ;
  au-delà, les plus récents sont gardés, et la cible est signalée (`votants_tronques`).
- **Un votant ne vise pas tout le forum.** Au-delà de `ciblesParVotantMax` membres distincts (10) sur la
  fenêtre de farming, ses votes négatifs vers un membre de plus sont neutralisés, et il est signalé
  (`votant_etendu`).
- **Un motif a une longueur maximale** : 1000 caractères. Un motif d'un mégaoctet s'affichait en entier
  sur le profil de la personne visée.
- **Un vote ne révèle plus la réputation de la cible.** La réponse d'un vote la rendait exacte, alors que
  le profil la tait sous le seuil du vote : un vote positif sur un banni répondait 1.
- **Un journal en panne ne fait plus tomber le vote ni la page qui constate la fin d'une peine.** Le
  refus est consigné et signalé (`journal_en_panne`, un signal d'état), la peine reste à refermer au
  passage suivant, et aucun ban ne commence avant que la fin du précédent soit écrite. D'ici là, la
  personne n'est plus bannie, mais son droit de vote et sa réputation remise au départ attendent la
  clôture. Le planificateur et le début d'un ban font toujours remonter le refus.

**Rupture** par rapport à la 0.5.0 : la colonne `mod_votes.effet` entre au schéma attendu ; `Config` perd
`meuteMute2`, `meuteMute3` et `meutePenalite3`, et gagne `ciblesParVotantMax` ; `meuteVotantsMax` passe à
200 ; `applyVote()` ne rend plus `new_reputation` ; `detectPackVoting()` rend `premier` et `rangs` à la
place de `sanctions` ; l'interface `Journal` reçoit l'acte `revue_classee`. Une suspension de vote déjà
en base reste lue jusqu'à son échéance.

### Dans le lab — 16 octobre 2026

- `demo/lab/schema.sql` porte la colonne `effet`, et la migration l'ajoute à une base existante.
- La console d'arbitre affiche la composition d'un ban automatique, nomme les suites d'un épisode de meute
  et les signalements neufs, offre le classement d'un signalement, et dit en tête des bans quand le
  journal refuse de refermer des peines échues. Les pages décrivent la nouvelle règle de la meute.
- **Un compte banni ne modifie plus son profil public** : la bio et le lien sont gelés pendant la peine,
  comme la publication sur le forum.
- **L'adaptateur SelfRecover suit la 0.12.4** : une décision d'arbitre ne s'écrase plus, et un dépôt ne
  rouvre plus un dossier tranché. Les cas de référence de la bibliothèque y sont rejoués.
- **Le journal du super-utilisateur refuse une entrée qu'il n'a pas su écrire** : une entrée que JSON ne
  sait pas encoder s'écrivait comme une ligne vide, une écriture incomplète passait, et rien ne forçait le
  disque. La console annule désormais l'acte dans ces trois cas.

---

## [SelfModerate v0.5.0] — 15 octobre 2026

### Un vote ne coûte que sa cible, et un motif détaillé n'est plus refusé — 14 octobre 2026

Version mineure : le comportement du vote change, et l'hôte crée une table de plus (`mod_sweeps`).

- **Un downvote ne regarde que sa cible.** `applyVote()` réexaminait toutes les cibles du site à chaque
  vote négatif : son coût suivait l'activité de la communauté, et n'importe quel compte qui vote tenait
  ce levier. Mesuré sur la base du banc : de 223 à 239 requêtes par downvote, 22 désormais.
  `detectPackVoting()` prend une cible facultative ; sans elle, il examine tout le site.
- **Le filet tient dans le module.** Ce que le ciblage ne voit pas — deux votants qui s'écrivent après
  avoir frappé la même cible, sur laquelle personne ne revote — est rattrapé par le premier downvote de
  chaque tranche de `balayagePeriodeSecondes` (une heure par défaut), qui examine tout le site. Aucun
  minuteur à poser. La tranche s'inscrit dans `mod_sweeps`, dont la clé primaire arbitre deux premiers
  votes simultanés : un seul balaie, l'autre vote sans balayer. Une table absente fait échouer le vote
  au lieu d'éteindre le filet en silence.
- **Le graphe des votants se lit en une requête.** `linkedGroups()` interrogeait la base une fois par
  paire de votants ; `mutualPairs()` lit leurs échanges d'un coup et ne vérifie qu'en mémoire la
  réciprocité. `areLinked()` passe par lui : la définition du lien n'existe qu'une fois.
- **Un motif détaillé n'est plus refusé.** « Aucun mot plus de deux fois » refusait toute phrase qui
  répète ses mots-outils : neuf des douze phrases honnêtes du banc neuf, dont des reproches de
  modération ordinaires. Deux occurrences restent toujours permises ; au-delà, un mot court ne dépasse
  pas le tiers des mots, un mot de quatre lettres ou plus le cinquième. Les remplissages d'un seul mot
  restent refusés. Limite déclarée : des mots qui se relaient, chacun sous sa part, passent.
- **Chaque phrase du moteur passe par la traduction.** « Vote pris en compte. » la contournait.
- **Le module reçoit son premier banc**, `tests/sanity_motif.php`, et un `src/autoload.php` pour tourner
  sans Composer.

### Dans le lab — 14 octobre 2026

- `mod_sweeps` rejoint `demo/lab/schema.sql`, rejoué à chaque connexion : la table existe avant le
  premier vote qui la lit.
- **L'arbitre du niveau 3 de SelfRecover voit la sanction de modération en cours**, dans les faits
  locaux du compte : trois codes (`banni` ou `vote_suspendu`, l'échéance au jour, l'origine), jamais le
  motif écrit par un arbitre de modération. En cours seulement. SelfModerate informe SelfRecover, il ne
  lui interdit rien : une sanction n'empêche pas d'ouvrir un dossier.
- **L'adaptateur SelfRecover du lab suit la 0.12.3** : un dossier déposé n'est plus effacé à son
  échéance, une clôture ne prend qu'un dossier actif. Les cas de référence de la bibliothèque y sont
  rejoués.
- Trois phrases du moteur sortaient en français sur la page anglaise ; un contrôle exige désormais une
  traduction pour chacune.

Bancs : `sanity_moderate` passe de 51 à 57 contrôles, `equivalence_selfrecover` de 93 à 114, et
`sanity_motif` en compte 4 ; chaque propriété neuve est gardée par un canari en CI.

---

## [SelfRecover v0.12.5] — 16 octobre 2026

### L'échéance des refus d'ouverture part en tête de route — 16 octobre 2026

Version corrective. Aucune signature ne bouge.

- `ouvrir()` lit ses freins et écrit ses traces avant de chercher le compte. Le chronomètre qui donne
  aux trois refus (nom inconnu, procédure gelée, dossier déjà ouvert) la même durée partait après ce
  travail : sur un disque lent, dont le coût varie d'une requête à l'autre, cette part s'ajoutait à la
  durée du refus. Il part désormais en tête de route, et l'échéance la couvre. Ces écritures sont les
  mêmes pour les trois refus : le message unique ne se lisait pas dans le temps, mais une machine lente
  rendait la mesure bruyante.

Constaté chez un intégrateur, sur un disque à plateaux où une écriture SQLite coûte une cinquantaine
de millisecondes.

Mesures : `sanity_escalade` 209 cas. Le cas ⭐ neuf (un stockage lent avant la recherche) a été vu rouge
sur la 0.12.4 avant le correctif.

---

## [SelfRecover v0.12.4] — 15 octobre 2026

### Une décision ne se défait plus — 15 octobre 2026

Version corrective. Aucune signature ne bouge.

- **La décision consomme l'instruction.** `trancherLitige()` ne tranche qu'un dossier en cours (ouvert
  ou en attente de lecture) et lève `LitigeDejaTranche` sinon, comme `cloreLitige()` depuis la 0.12.3.
  De deux décisions envoyées au même instant sur un même dossier, la seconde reçoit `deja_tranche` :
  elle n'écrase plus la première, et ne rouvre plus un dossier que la reprise a clos. Un refus écrit
  sur un dossier clos comptait contre le titulaire pour le gel.
- **Un dépôt de réponses ne défait plus une décision.** `enregistrerFaisceau()` porte la même garde :
  un dépôt parti avant la décision et écrit après repassait le dossier en attente de lecture. L'accord
  était perdu, le refus ne comptait plus, un dossier clos reprenait la place. `soumettre()` rend
  désormais `deja_tranche`.
- **Un fait local peut avoir été provoqué par un tiers.** Le contrat de `faitsDuCompte()` le dit
  désormais : l'arbitre pèse ce fait, qui ne prouve rien contre le demandeur et n'interdit jamais
  l'ouverture d'un dossier.

⚠️ **Pour un intégrateur qui a son propre adaptateur** : les deux gardes vivent dans le stockage. Un
adaptateur qui ne les suit pas continue de fonctionner, sans elles. La checklist d'intégration des
whitepapers les nomme.

Mesures : `banc_stockage_pdo` 189 cas, `sanity_escalade` 204. Chaque cas ⭐ neuf a été vu rouge sur la
0.12.3 avant le correctif. Un contrôle du banc de stockage passait à vide : le dossier qu'il disait voir
expirer ne s'ouvrait pas, la place étant prise. Il est réordonné, et rougit quand on retire la clause
d'échéance.

---

## [SelfDataGuard v0.6.2] — 15 octobre 2026

### Une entrée du journal d'escrow est forcée sur le disque — 15 octobre 2026

Version corrective. Aucune signature ne bouge.

- `AuditLog::append()` appelle `fsync()` après `fflush()`. `fflush()` remet la ligne au noyau, pas au
  disque : une coupure de courant pouvait perdre l'entrée alors que l'acte qu'elle consigne restait
  fait. Une écriture qui ne peut pas être forcée sur le disque lève une exception, comme une écriture
  incomplète. Deux limites, nommées dans le docblock : la ligne reste alors dans le fichier, et le
  répertoire n'est pas synchronisé à la création du journal.
- La CI exige, sous PHP 8.4, le total exact de chacune des onze suites, et plus seulement leur code de
  sortie : une suite qui saute un cas, une suite sans total déclaré et un total sans suite la font
  rougir. Sous PHP 8.1 et 8.2, elle s'en tient au code de sortie.

Mesures : 388 contrôles sur les onze suites sous PHP 8.4, 384 sous PHP 8.1, où quatre contrôles de
trace deviennent des limites déclarées. Le cas neuf a été vu rouge sur la 0.6.1 avant le correctif.

---

## [SelfRecover v0.12.3] — 14 octobre 2026

### Un dossier déposé n'est plus effacé, et une reprise ne se rejoue pas — 14 octobre 2026

Version corrective, issue d'une relecture croisée de SelfRecover et de SelfDataGuard. Aucune signature
ne bouge.

- **Un dossier déposé et périmé est archivé, plus effacé.** `purgerLitigesExpires()` effaçait tout
  dossier périmé hors refusés et acceptés — y compris celui où le demandeur avait déposé ses réponses
  ou écrit à l'arbitre, et son fil avec lui. Un tel dossier survit désormais trente jours à son
  échéance (`StorageInterface::RETENTION_DOSSIER_DEPOSE`), le temps que l'arbitre le lise à côté du
  suivant ; les dossiers clos et ceux qu'on a ouverts sans rien y écrire partent toujours dès leur
  échéance.
- **Un dossier périmé ne se tranche plus.** `trancher()` le refuse (`expire`) : l'accepter rouvrirait
  une place que d'autres dossiers ont pu prendre depuis, le refuser compterait contre le titulaire un
  dossier que personne n'a lu à temps. L'échéance continue de libérer la place sur le compte, et le
  titulaire en ouvre un nouveau.
- **La clôture consomme le dossier.** `cloreLitige()` ne clôt qu'un dossier encore actif et lève
  `LitigeDejaClos` sinon, comme `consommerCode()` au niveau 2. `reEnroler()` clôt en premier, dans sa
  transaction : de deux reprises concurrentes du même accord, la seconde est refusée avant d'avoir rien
  écrit.
- **Le niveau 1 rend le nom du compte.** `parPassphrase()` rend `compte`, le nom sous lequel le compte a
  été trouvé, comme `parCode()` au niveau 2 : l'application n'enchaîne plus sur la saisie brute. La
  démo bi-self-duo s'en sert.

- **Le sel du déploiement reste hors des vidages.** `Recovery` et `Device` le masquent dans `var_dump()`
  et `print_r()` (`__debugInfo()`) : c'est la clé de l'index de tous les codes émis.

⚠️ **Pour un intégrateur qui a son propre adaptateur** : la purge et la clôture vivent dans le stockage.
Un adaptateur qui ne suit pas continue de fonctionner, sans ces deux garanties. La checklist
d'intégration des whitepapers les nomme.

Mesures : `banc_stockage_pdo` 179 cas, `sanity_escalade` 195, `sanity_recovery` 87 sous clearweb et 83
sous tor-onion, `sanity_device` 29. Chaque cas neuf a été vu rouge sur la 0.12.2 avant le correctif.

---

## [SelfDataGuard v0.6.1] — 14 octobre 2026

### Les clés déverrouillées et les secrets du serveur restent hors des vidages et des traces — 14 octobre 2026

Version corrective. Aucune signature ne bouge.

- `UnlockedVault` et `UnlockedEscrow` masquent leur clé dans `var_dump()` et `print_r()`
  (`__debugInfo()`), et refusent d'être clonés : une copie porterait la clé hors de portée de `lock()`.
  `var_export()` lit les propriétés directement et n'est pas couvert ; la règle reste de ne jamais
  journaliser ces objets.
- La façade et `AuditLog` masquent de même `blindKey` et `auditSecret`.
- `blindKey` (constructeur de la façade, `BlindIndex::compute()`) et `auditSecret` (constructeur
  d'`AuditLog`) portent `#[\SensitiveParameter]` : une exception levée là ne les recopie plus dans sa
  trace.

L'entrée 0.6.0 annonçait l'attribut « sur chaque paramètre qui porte un secret » : ces trois-là
manquaient. Elle reste telle quelle.

⚠️ **L'attribut n'agit qu'à partir de PHP 8.2.** Sous PHP 8.1, que SelfDataGuard prend en charge, il
est ignoré : une trace y porte encore ces secrets, et seul `zend.exception_ignore_args` les en retire.
Les contrôles de trace le disent sous 8.1 au lieu de rougir ; la première CI de cette version l'a
appris en rougissant sur le job PHP 8.1.

Mesures : `sanity_vault` 58 cas, `sanity_facade` 67, `sanity_audit` 21, `sanity_escrow` 36. Chaque cas
neuf a été vu rouge sur la 0.6.0. Les contrôles de trace forcent `zend.exception_ignore_args` à 0 et vérifient d'abord
qu'un argument public figure dans la trace : sans cela, ils passeraient sur une trace vide.

---

## [SelfRecover v0.12.2] — 10 octobre 2026

### La langue du déploiement décide enfin de la liste tirée — 10 octobre 2026

Version corrective. Aucune signature ne bouge : `engendrerPassphrase()` gagne un paramètre
**facultatif**, donc un appelant qui ne le passe pas obtient exactement ce qu'il obtenait.

🔴 **La 0.12.0 a annoncé que la liste de mots suivait la langue, et elle ne la suivait pas.**
`Langue::listeDiceware()` existait, **sans aucun appelant dans tout le dépôt**, et
`Recovery::engendrerPassphrase()` codait `'en'` en dur. Un déploiement déclaré en français tirait
donc des mots anglais — c'est-à-dire la pièce la plus visible de la 0.12.0 pour l'utilisateur qu'elle
visait. L'entrée 0.12.0 de ce fichier et le corps de sa release l'affirment tous les deux ; ils étaient
faux, et **ils restent tels quels** — un CHANGELOG qui se réécrit n'est plus une histoire.

La force ne change pas avec la langue : les deux listes font **7776 mots**, soit 12,92 bits par mot.

⚠️ **Le défaut est son défaut : la méthode qui existe a été prise pour la méthode qui sert.** Quatre
relectures ont jugé ce lot — elles ont vérifié que la langue arrive aux trois constructeurs, que les
65 phrases sortent d'une table unique et que les deux langues sont complètes. Aucune n'a demandé
**qui appelle `listeDiceware()`**. Une recherche d'appelants l'aurait dit en une ligne.

**La garde qui manquait est posée, et elle est éprouvée.** `sanity_recovery.php` construisait déjà sa
`Recovery` en `Langue::FR` depuis la 0.12.0 et ne regardait pas la langue de ce qu'elle rendait : il
le regarde (**84 cas sous clearweb, 80 sous tor-onion**). Le cas discrimine — les deux listes n'ont
que **621 mots communs sur 7776**, donc un tirage anglais de six mots ne passe pas pour français :
mesuré **0 sur 2000 tirages**. Éprouvé en replantant `'en'` en dur : le banc rougit en nommant les six
mots fautifs.

⚠️ **Ce qui reste à la charge de l'intégrateur.** La méthode reste **statique** à dessein : on propose
une passphrase à l'inscription, avant qu'aucune `Recovery` n'existe. Appelée sans langue, elle tire
donc de la liste anglaise quel que soit le déploiement. Les trois chemins de la bibliothèque passent
la leur ; un appelant externe doit y penser, et le docblock le dit.

---


## [SelfRecover v0.12.1] — 10 octobre 2026

### Le profil Argon2id s'annonçait en Mo là où il coûte des Mio — 10 octobre 2026

Version corrective. Aucune signature ne bouge ; le seul changement visible d'un intégrateur est le
libellé rendu par `profilEnClair()`, qui dit « MiB » là où il disait « Mo ».

🟠 **`Hashing::profilEnClair()` sous-annonçait le coût mémoire de 5 %.** `memory_cost` vaut 65536 **Kio**,
soit **64 Mio** — 67,1 Mo. La chaîne rendue disait `m=64 Mo`, et l'erreur allait dans le sens qui rend
l'attaque hors ligne **moins chère qu'elle n'est**. Elle dit maintenant `m=64 MiB`, comme la RFC 9106
écrit les paramètres d'Argon2 : cette chaîne est un libellé technique de journal, pas de la prose
traduite, et la prose française garde « Mio ».

**Six appels l'affichent, répartis sur quatre pages servies** : les journaux de cryptographie de la démo duo
(`register.php` à trois endroits, `recover-l1.php`), sa simulation d'attaque Sybil, et le simulateur
du laboratoire — celui que lisent les chercheurs à qui le lab est ouvert. Le libellé est corrigé là où il
naît : aucun des six appels ne porte la valeur, tous concatènent le retour de la fonction.
⚠️ **Mais la page « Architecture de sécurité » du laboratoire refait le calcul sans passer par elle**
(`demo/lab/public/security.php`, unité collée dans ses fichiers de langue) : elle annonce encore des
Mo pendant que le simulateur du même laboratoire dit MiB. Ce correctif-là relève de la conv Code,
à qui `demo/lab/` appartient.

Trois commentaires qui répétaient l'unité en dur suivent (`Hashing`, et la démo duo côté
`recover_helper` et `sybil-attack`). 🔑 **Constat de la conv Code**, qui l'a vu sur la page servie du
laboratoire après une bascule — pas dans le dépôt, où il avait vécu sans paraître.

**Au passage, deux docblocks étaient posés au-dessus d'une fonction dont ils ne décrivent rien** —
PHP et les IDE ne retiennent que le dernier avant une déclaration, donc le premier est du texte mort.
« Hache un secret destiné à être stocké » est rendu à `hash()`. Et dans `Escalade`, le docblock du
faisceau — celui qui porte la forme de `$faits` **et** l'interdit « aucune addition, aucune moyenne,
aucun pourcentage » — était à quarante lignes de `faisceau()`, qui n'en avait aucun : qui étendait
cette fonction n'avait ni la signature ni la contrainte sous les yeux. Il est rendu à la sienne.
Un doublon périmé de la démo duo, qui portait « 16 caractères » en dur quand la signature défaut sur
`Protocole::LONGUEUR_MOT_DE_PASSE`, est retiré.

⚠️ **Aucun paramètre ne change.** `ARGON2` garde les siens — `memory_cost` 65536, `time_cost` 4,
`threads` 2 — et aucune empreinte déjà posée n'est affectée : seul le mot qui les décrit était faux.

Hors profil, un seul autre correctif voyage dans ce lot : le message d'une porte de CI annonçait
« 164 cas » là où elle en exige 167.

---

## [SelfRecover v0.12.0] — 9 octobre 2026

### SelfRecover v0.12.0 — un refus ne ferme plus de lui-même la dernière porte du titulaire — 9 octobre 2026

Version mineure, et elle **rompt le contrat de stockage**, qui passe de 42 à 45 méthodes :
`compterEchecsIp()` prend la liste des préfixes à peser, `ouvrirLitige()` porte sa condition et rend
un booléen, `poserGel()` prend l'auteur du gel, `purgerEchecs()` est neuve, et la table `l3_gel`
gagne une colonne. Un adaptateur existant est à recaler sur les quatre, et les migrations sont
nommées dans leurs sections. Elle rompt aussi **la signature des deux constructeurs publics** :
`Recovery` et `Device` prennent la langue du déploiement en 4ᵉ paramètre requis, et
`Duree::enClair()` en 2ᵈ. Côté déploiement, deux gestes s'ajoutent : poser le minuteur de purge
livré ici, et appeler `geler()` là où la clé `gele` servait à décider. Le niveau 3 répétait au dernier recours ce que le niveau 1 avait
corrigé deux jours plus tôt — et c'est le niveau de qui n'a plus ni mot de passe, ni passphrase, ni
feuille de codes.

Le fil conducteur est celui de la 0.11.0 : **retirer la décision du compteur, garder le signal.**

- 🔴 **Le gel automatique disparaît.** `trancher('refuse')` comptait les refus **sous le compte
  visé**, jamais sous le demandeur — et l'empreinte du sésame est choisie par l'appelant, donc
  personne n'a besoin de posséder un compte pour ouvrir un dossier dessus. Un tiers qui connaissait
  un nom affiché ouvrait trois dossiers, se faisait refuser trois fois, et l'ouverture du titulaire
  gelait sept jours. L'arbitre n'avait alors **aucun coup gagnant** : refuser gelait la victime,
  abandonner libérait la place pour la requête suivante. Le refus est désormais compté et rendu
  (`refus_dans_la_fenetre`, et `gel_suggere` au seuil) ; la clé `gele` reste, à `false`, pour ne pas
  casser un intégrateur qui la lit.
- **`Escalade::geler()`**, le geste d'un arbitre et le seul chemin qui pose un gel. Aucune méthode
  d'interface neuve : `StorageInterface::poserGel()` existait déjà.
- **Le dégel tient.** Il ne tenait pas : les refus restaient dans la fenêtre de trente jours, donc
  le refus suivant reposait un gel de sept jours **instantanément**, et le message annonçait « sept
  jours » pour une situation sans fin. Plus aucun gel ne se repose seul. L'historique des refus
  n'est pas effacé — il informe, il ne verrouille plus.
- 🔴 **Un dossier tranché contre le demandeur ne reçoit plus d'écriture.** La garde ne testait que
  `CLOS`, et `trancher()` ne clôt pas un dossier refusé : le détenteur du sésame continuait d'écrire
  dans le fil de l'arbitre qui venait de l'éconduire. ⚠️ Un dossier **accepté** reste ouvert
  exprès : le fil est le seul canal entre le demandeur et l'arbitre pendant les jours que dure la
  reprise des secrets. Aucun banc ne l'exerçait, donc rien n'aurait signalé qu'on ferme un cran de
  trop.
- **Les réponses du faisceau sont bornées** (`REPONSE_MAXIMUM`, 500 caractères), et réduites aux
  clés que `questions()` pose avant d'être validées. Le fil avait sa borne, le questionnaire aucune,
  alors que ses trois valeurs sont rangées en base et lues par un humain. Les clés surnuméraires
  n'entraient dans aucun faisceau, mais elles étaient validées : la boucle était un levier de calcul
  qu'une requête remplissait seule.
- **Le fil d'un dossier est borné** : 100 messages et 10 secondes entre deux, clé = le **dossier**,
  jamais le nom. Un plafond par compte serait une porte qu'un tiers ferme en ouvrant un dossier chez
  autrui. ⚠️ L'arbitre n'est pas borné : lui retirer son canal au moment où le fil se remplit serait
  le punir de l'abus d'un autre.
- 🔴 **Les trois refus de `recevable()` tiennent une échéance commune.** Seul `sesame_invalide`
  attendait ; `expire` et `accord_perime` partaient sans délai **et ne sont atteintes que si le
  sésame est bon** — le chronomètre disait donc ce que le message unique tait. ⚠️ **Le prix est
  assumé et va dans l'autre sens** : deux chemins qui répondaient tout de suite retiennent
  désormais un exécutant le temps du délai, comme le troisième le faisait déjà. L'échéance prise
  avant la recherche borne ce total au lieu de l'ajouter au travail, mais le coût pour le service
  augmente. Fermer un oracle qui désigne un dossier existant vaut ce prix sur deux chemins rares.
- 🔴 **Le plafond de service n'est lu que là où une adresse ne discrimine rien**, par
  `ProfilDeploiement::adresseDiscriminante()`. Sous `clearweb`, où le profil **exige** une adresse,
  le frein par adresse mord toujours : ce plafond n'ajoutait aucune protection et ajoutait un
  interrupteur général, public et sans authentification. Vingt requêtes par heure portant des noms
  **qui n'existent pas** fermaient le dernier recours de **tous** les comptes du service, depuis deux
  adresses. Sous `tor-onion` il reste tout ce qu'il y a. La ligne du compteur
  continue de s'écrire dans les deux cas.
- **`purger()` reçoit un contrat nommé, et un outil.** Rien dans la bibliothèque ne l'appelait, et
  deux intégrateurs l'ont découvert par un audit la même semaine, chacun de son côté.
  `tools/purger.php` et `deploy/bi-self/selfrecover-purger.{service,timer}` sont
  livrés. 🔑 L'outil ne demande **pas** le sel du déploiement : une purge a besoin d'une connexion,
  pas d'une identité, et la faire passer par `Escalade` aurait mis un secret de service dans
  l'environnement d'un cron. ⚠️ Les dossiers acceptés et refusés y survivent par conception : leur
  rétention reste une décision de déploiement.
- **Un reste d'attente sous la minute s'annonce en secondes.** `Duree::enClair()` arrondissait aux
  minutes : « 1 minute » pour une seconde restante — jamais plus court que le délai réel, mais six
  fois trop long. Les messages d'attente entre deux dépôts et entre deux messages du fil en passent
  couramment.
- **Les textes, et les whitepapers passent en v1.5** (`.md` et `.docx`). Douze passages affirmaient
  une propriété vraie et en tiraient une conclusion
  fausse : « le compte n'est pas touché » l'est — les secrets sont intacts — mais « il continue de
  se connecter normalement » décrit quelqu'un qui n'existe pas au niveau 3. Le pire tenait dans les
  deux whitepapers (« le gel coûte à qui insiste sans convaincre, sans rien coûter au titulaire »),
  dont **les deux moitiés** étaient fausses. Le modèle de menace reçoit la section qui manquait sur
  ce que le niveau 3 **ne ferme pas encore** ; la cartographie perd deux ancres périmées et
  l'affirmation d'un nom de compte en clair, corrigée dès la 0.11.0.

#### Les freins ne comptent plus ce qu'ils n'ont pas fait payer

🔴 **Un titulaire qui avait oublié son mot de passe ne pouvait plus se récupérer.** Il le tapait faux
douze fois, arrivait sur la récupération avec la bonne passphrase, et le frein par origine la
refusait. `compterEchecsIp()` comptait toutes les lignes d'échec d'une adresse sans regarder
laquelle des portes elles visaient — or la table ne nous appartient pas : le déploiement y range les
échecs de sa page de connexion, sous l'étiquette qu'il a choisie. Aucun attaquant dans ce scénario,
seulement le chemin pour lequel cette bibliothèque existe.

- **`Etiquette::PREFIXES`** est la liste close de ce que cette bibliothèque écrit, et
  `compterEchecsIp()` la reçoit : seules ces lignes pèsent. Les sept préfixes y vivent désormais
  **seuls** — `Recovery`, `Escalade` et `Device` les déclaraient chacun de leur côté.
- Les portes y sont pesées **ensemble**, à dessein : ce frein borne le coût Argon2id d'une origine,
  et les séparer laisserait alterner entre elles pour payer deux fois moins.
- Un appel sans préfixe **refuse** au lieu de rendre zéro : un frein muet est pire que le défaut
  qu'il corrige, et il rend vert.

#### Le geste qui ferme une porte nomme son auteur

- **`poserGel()` reçoit `$par`** et le range (colonne `gele_par`). `leverGel()` le faisait depuis
  toujours ; le seul des deux gestes qui **ferme** l'ouverture d'un compte ne le faisait pas, alors
  que `Escalade::geler()` connaissait l'auteur et le perdait en route.
- **Un gel reposé n'efface plus la trace du dégel précédent.** Le contrat de `leverGel()` l'exigeait
  déjà par écrit — « effacer la ligne effacerait la décision » — et `poserGel()` l'effaçait dix
  lignes plus haut. Sans conséquence tant qu'un compteur posait les gels ; depuis que c'est un
  bouton d'arbitre, un re-gel effaçait d'un clic la décision qui l'avait contesté. Ce qui dit si
  l'ouverture est gelée reste `gelJusqua()`, jamais la présence d'une trace.

**Migration** : la table `l3_gel` prend une colonne `gele_par TEXT`. Un déploiement existant
l'ajoute par `ALTER TABLE l3_gel ADD COLUMN gele_par TEXT;` — sans elle, `poserGel()` échoue à
l'écriture. Aucune donnée n'est perdue, et les gels déjà posés restent sans auteur connu.

Bancs : `sanity_etiquettes.php` est **neuf** (12 cas) et interroge la classe par réflexion plutôt que
de recopier sa liste — il refuse un préfixe absent de `PREFIXES`, un doublon, un préfixe qui est le
début d'un autre, et un joker `LIKE` qui élargirait le filtre d'un adaptateur sans bruit.
`banc_stockage_pdo.php` passe à **164 cas**, dont le refus sur appel sans préfixe. `sanity_recovery`
gagne le contre-témoin qui manquait — douze échecs de connexion ne ferment pas la récupération,
douze échecs de récupération la ferment.

🔑 **Un cas du banc affirmait le défaut.** « Les échecs par IP aussi » comptait des lignes étiquetées
par un nom en clair, c'est-à-dire celles d'une page de connexion. Le correctif l'a fait rougir, et
c'est ce rouge qui a montré que la propriété tenue n'était pas celle qu'on croyait.

#### Un compte ne porte plus qu'un dossier, même sous deux demandes simultanées

🔴 **Deux demandes simultanées ouvraient deux dossiers sur le même compte, et la collision ne se
comptait pas.** `ouvrir()` lisait le dossier actif, puis insérait : entre les deux, une autre requête
passait. La lecture suivante ne gardant que le dernier dossier, `compterDemandeurConcurrent()`
n'était jamais appelée et `init_collisions` restait à zéro — le fait le plus utile à l'arbitre,
perdu au moment précis où il en a besoin. La course est **reproduite** et non déduite : douze
processus, quinze essais, **deux** finissent à deux dossiers actifs. Aucun banc mono-processus ne
peut l'attraper, ce qui fait de ce chiffre un plancher.

- **`ouvrirLitige()` porte sa condition et dit ce qu'elle a fait** : elle n'insère que si le compte
  n'a aucun dossier actif, en **une** instruction que le moteur ne peut pas entrelacer, et rend un
  booléen. Un refus d'insérer est traité comme un dossier lu — collision comptée, ouverture refusée,
  même message.
- 🔑 **Un index unique ne pouvait pas tenir cet invariant**, et c'est la raison de ce choix :
  « actif » dépend de l'instant (`expires_at`), et une condition d'index ne se réévalue pas avec
  l'horloge. Un index sur les seuls statuts aurait été **plus strict que la règle** — il aurait
  bloqué l'ouverture derrière un dossier expiré, alors que le TTL libère la place.
- ⚠️ **La règle « dossier actif » est désormais écrite deux fois** — la lecture et l'insertion. Le
  contrat le dit, et `sanity_escalade.php` les confronte sur les deux cas qui les séparent : un
  dossier courant, un dossier expiré. Si elles divergent, un compte porte deux dossiers ou n'en
  ouvre plus aucun.

⚠️ **Ce que cette version ne ferme pas, et ne peut pas fermer : le squat.** Prendre la place d'un
compte avec le seul nom affiché reste possible — une requête par jour suffit. Le niveau 3 s'adresse
à qui a perdu tous ses secrets : le titulaire ne peut donc prouver aucun lien avec son compte, et un
squatteur non plus. Aucun contrôle automatique ne sépare les deux, et c'est précisément pourquoi un
humain arbitre. Ce que ce lot corrige, c'est la **fiabilité de ce que cet humain lit** : la collision
se compte désormais même quand les deux demandes arrivent ensemble. `abandonner()` reste son geste
pour libérer la place. Le modèle de menace le dit dans ces termes.

#### Le sésame se tire dans la bibliothèque

**`Escalade::engendrerSesame()`** rend 256 bits d'aléa. `ouvrir()` ne reçoit que l'empreinte du
sésame : elle en contrôle la forme, et aucune forme ne distingue un tirage d'un compteur haché. Un
sésame devinable rend le dossier d'autrui reprenable — déposer son faisceau, écrire à l'arbitre, et
si l'arbitre accorde, reposer les secrets du compte. C'est la seule pièce du niveau 3 dont la
bibliothèque ne peut pas vérifier la qualité, puisqu'elle n'en voit jamais le préimage ; elle
fournit donc le tirage au lieu de laisser l'intégrateur l'inventer.

Bancs : `sanity_escalade.php` passe de 176 à **183 cas** sous les deux profils, dont l'accord des
deux conditions, la collision comptée sur le dossier en place, et le tirage du sésame (200 valeurs
distinctes, toutes de la bonne forme). `banc_stockage_pdo.php` passe à **164** : l'exclusivité y est
éprouvée sans exception, et l'unicité du numéro de dossier a dû déménager sur **deux comptes** — sur
un seul, l'exclusivité refuse avant que l'index soit atteint.

🔑 **Deux cas du banc s'appuyaient sur le défaut.** L'un éprouvait l'unicité du numéro en ouvrant
deux dossiers sur un même compte ; l'autre en ouvrait trois pour vérifier une limite de pagination.
Les deux passaient parce que rien n'empêchait un compte d'en porter plusieurs.

#### La table des échecs a enfin une rétention, et elle épargne ce qui n'est pas à elle

🔴 **Rien n'effaçait jamais une ligne de `login_attempts`.** La bibliothèque n'a pas d'horloge, les
freins ne lisent qu'une fenêtre de quinze minutes, et aucun contrôle ne regarde la taille de la
table : elle ne faisait que croître sous son index `(username, attempted_at)`, sans qu'aucun signal
ne change. Un balayage sur la route du niveau 1 la remplit sous `l1-liste:` aussi vite qu'il le veut.

- **`purgerEchecs($avant, $prefixes)`** entre au contrat, et **n'efface que sous les préfixes
  d'`Etiquette`** : cette table est partagée, la page de connexion de l'intégrateur y écrit sous les
  siens, et les lui effacer serait prendre une décision qui n'est pas la nôtre. Le motif est celui
  qu'un intégrateur nous a formulé — *chaque préfixe a un propriétaire, et c'est lui qui le purge
  dans le geste qui l'écrit*.
- ⚠️ **Une cascade vers les comptes est impossible ici**, et le CHANGELOG précédent le supposait
  faisable : `username` ne porte pas un identifiant de compte mais un espace d'étiquettes. La table
  est la seule des dix sans clé étrangère, et ce n'est pas un oubli.
- 🔑 **Les RÉUSSITES survivent, et c'est la moitié qui compte.** La suspension du niveau 2 se réarme
  sur `dateDerniereReussite()`, qui n'a **aucune fenêtre** : effacer une réussite vieille de six mois
  rouvrirait une suspension que le titulaire avait levée, sans qu'un seul frein se comporte
  autrement entre-temps. La purge filtre donc sur l'échec, comme son nom le dit.
- **Un appel sans préfixe refuse** au lieu de rendre zéro : une purge muette passe pour une purge
  faite.

**Un seul outil, et il est neuf** : `tools/purger.php` fait les deux purges, avec `--jours=N`
(30 par défaut) et `--a-blanc`. L'unité `systemd` suit
(`deploy/bi-self/selfrecover-purger.{service,timer}`). Un seul outil parce que le déploiement ne les
pose pas — l'unité dit pourquoi — : deux scripts feraient deux poses à la main, donc deux occasions
d'en oublier une, et une purge oubliée ne rougit jamais.

⚠️ **Migration.** Le contrat de stockage passe de 42 à **45 méthodes**. Un adaptateur existant ajoute
`purgerEchecs(int $avant, array $prefixes): int`, `compterLitigesExpires(int $avant): int` et
`compterEchecsPurgeables(int $avant, array $prefixes): int` — sans elles, il ne satisfait plus l'interface.

🔑 **Les deux compteurs existent pour qu'un mode d'essai ne détruise pas.** L'outil livré annonce ce
qu'une purge ferait avant de la faire. Une première version de ce lot le faisait en exécutant les
suppressions puis en les annulant : le chiffre était exact, mais la destruction devenait
inconditionnelle et la non-destruction dépendait du moteur — sur un moteur sans transaction réelle,
« seraient effacés » s'imprimait sur une base déjà vidée. Et même annulée, la transaction prenait le
verrou d'écriture le temps des deux `DELETE`, donc une estimation pouvait faire échouer une
récupération en cours.

⚠️ **La contrepartie est écrite dans le contrat : la clause se PARTAGE, elle ne se recopie pas.** Deux
clauses parallèles divergent au premier filtre ajouté d'un seul côté, et c'est alors le mode prudent
qui annonce un chiffre faux — ce lot l'a vu arriver sur l'autre purge, dont le filtre de préfixes est
entré côté suppression seulement. L'implémentation de référence porte donc une constante pour les
dossiers et une méthode privée pour les échecs, employées par la purge **et** par son compte.

Bancs : `banc_stockage_pdo.php` à **167 cas**, dont les trois témoins épargnés — la réussite, la ligne
de la page de connexion, l'échec récent — et le refus sur appel sans préfixe. `sanity_recovery` à
**83 sous clearweb et 79 sous tor-onion** : les deux adaptateurs disent la même règle dans deux
langages, SQL d'un côté et un filtre PHP de l'autre, et rien ne les reliait. ⚠️ Les deux profils ne
comptent plus pareil — le frein par origine n'a aucun objet là où aucune adresse n'est exploitable —,
donc la porte de la CI porte un total **par profil** : un littéral unique pour les deux ne pouvait pas
tenir.

**`tests/sanity_purger.php` est neuf — 17 cas, et il lance l'OUTIL.** Rien n'éprouvait
`tools/purger.php`, le seul chemin du module qui détruit des données : ses deux purges ont tourné hors
transaction, pendant que la section « atomicité » du banc de stockage trouvait les primitives justes.
Son cas ⭐ compare ce que le mode d'essai annonce à ce que la purge efface, sur la même base ; son
décor pose trois dossiers périmés dont deux que le contrat épargne, sans quoi une clause recopiée qui
oublie l'exclusion annonce le même chiffre que la purge — mesuré, le canari restait vert. Et il **sort
en 9** si son décor n'est pas en place, parce que « rien n'a été détruit » est vrai sur une table vide.

**`scripts/check-portes.sh` entre en CI**, septième contrôle outillé : il rejoue chaque paire
(banc, porte) appariée par étape et rougit quand une porte attend un total que son banc ne rend plus.
Six portes étaient restées à leur valeur d'avant un lot. ⚠️ Il relance les bancs, donc les outils
qu'ils exigent s'installent avant lui — posé plus tôt, il rendait trois faux rouges sur des bancs
dont `cryptsetup` manquait encore, et envoyait corriger des littéraux justes.

Bancs de l'escalade, dont le total est donné plus haut : la propriété composée qui n'existait
nulle part — *un tiers ne peut pas fermer la dernière porte du titulaire* —, l'écriture statut par
statut, le plafond de service **sous les deux profils**, et deux gardes vivantes qu'aucune assertion
ne nommait (`empreinte_invalide` sur un compte sans dossier actif, `deja_tranche` dans
`soumettre()`). `fuzz_escalade.php` vérifie qu'**aucun chemin hors `geler()` ne pose un gel** —
sonde construite avec `gelSeuil: 1`, parce qu'au seuil livré elle restait verte quoi qu'on casse,
mesuré. **Quinze canaris de plus en CI**, chacun vu rouge sur sa ligne nommée.

🔑 **Deux faux verts trouvés par les canaris, dans ce lot même.** Le bloc du gel passait pour la
mauvaise raison : l'ouverture d'après était refusée par l'exclusivité du dossier encore ouvert, pas
par le gel — retirer entièrement `poserGel()` de `geler()` laissait tout vert. Et la première sonde
du fuzz ne pouvait pas rougir du tout.

### La langue est déclarée au déploiement, et plus composée en français

`Langue` (enum, `fr` / `en`) et `Messages` sont **neufs** : les **65** phrases rendues à l'utilisateur
sortent d'une table unique, les deux langues complètes — mesuré en confrontant `Messages::cles()` à
`brut()`, zéro clé manquante de part et d'autre. La langue n'est pas devinée d'une requête : elle est
**déclarée à la construction**, parce qu'un même dossier lu par le titulaire et par l'arbitre doit
porter la même phrase.

- `Recovery` et `Device` prennent `Langue $langue` en **4ᵉ paramètre requis**, après le profil.
- `Duree::enClair()` prend la sienne en **2ᵈ** : elle composait « 15 minutes » en français au cœur de
  la bibliothèque.
- 🔑 **`Escalade` n'en reçoit pas**, et c'est délibéré : elle lit celle de la `Recovery` qu'elle
  compose (`Recovery::langue()`, neuve et publique). Deux copies du même choix n'ont aucune raison de
  rester d'accord — même raison que le profil, lu au même endroit.
- `Langue::listeDiceware()` fait suivre la liste de mots : le choix de langue change la passphrase
  proposée, pas seulement l'habillage des messages.

⚠️ **Migration.** PHP ne compte les arguments qu'à l'exécution : un appelant resté à trois arguments
passe `php -l` et lève à la **première requête**. `tests/sanity_constructions.php` les énumère — et il
a fallu lui ouvrir deux yeux dans ce lot pour qu'il les voie.

### Le lab est raccordé au contrat, et une borne publiée a pu être retirée

Le geste d'arbitrage du niveau 3 — `adminFreeze()`, son endpoint, le bouton de la console — **arrive
par le lot du lab**, pas par celui-ci. Ce lot-ci l'y raccorde :

- l'adaptateur du lab passe aux **quatre méthodes** du contrat, et son `adminFreeze()` **perd un
  contournement** : il rangeait `gele_par` par un `UPDATE` après l'appel, parce que `poserGel()` ne
  recevait pas d'auteur. Il le reçoit, et l'adaptateur l'écrit au moment de la pose ;
- 🔴 **`compterEchecsIp()` y comptait les échecs de la page de connexion.** C'est le défaut que
  l'argument de préfixes existe pour fermer, et il fermait la récupération de qui vient d'oublier son
  mot de passe — le chemin pour lequel cette bibliothèque existe ;
- les trois façades qui portent une décision d'arbitre acceptent **l'horloge** que la bibliothèque
  acceptait déjà : sans elle, le seuil était **intestable** en temps simulé, les refus d'un banc
  tombant hors de la fenêtre de trente jours pour un compteur qui rendait 1 au lieu de 3.

🔑 **Une borne annoncée sur la page red team a été retirée, et le banc l'a autorisée.** Le plafond par
origine comptait toutes les lignes en échec d'une adresse sans distinguer la porte visée : une adresse
saturée d'échecs de connexion voyait sa récupération freinée, et le lab le publiait comme une faille
trouvable en cinq requêtes. Elle est fermée. Le cas qui la fixait a été retourné, et il ne vaut que
par **ses deux moitiés** : des échecs de connexion n'atteignent plus la récupération, et des échecs de
récupération l'atteignent toujours. Sans la seconde, la première passerait aussi bien si le frein
avait été supprimé au lieu d'être ciblé — ce qui rouvrirait l'énumération qu'il borne. Le texte
corrigé garde ce qui reste vrai : saturer une adresse d'échecs de récupération freine encore la
récupération qui en vient, et il faut partager l'adresse de sa cible pour l'atteindre.

**La langue du lab et celle de la bibliothèque ne pouvaient pas rester deux choses.** Le lab est
bilingue par visiteur (cookie, `Accept-Language`) ; la bibliothèque reçoit sa langue à la construction.
En l'état, un visiteur anglophone aurait lu ses pages en anglais et ses messages de récupération en
français, dans la même réponse. `langueSelfRecover()` est le **seul pont** : le lab devine, puis
déclare — la bibliothèque, elle, ne devine toujours rien. ⚠️ Et la liste des langues n'a qu'une
source : `LANGUES` sert de liste blanche à `lang()`, dont le résultat passe à `Langue::from()`, qui
**lève** sur une valeur inconnue. Une langue ajoutée d'un côté seulement rendrait un 500 sur chaque
page qui construit une `Recovery`, pas un texte non traduit ; un contrôle refuse l'écart.

Le contrôle des gardes d'endpoint **s'énumère** (`glob` sur `api/admin_*.php`, les trois gardes
exigées de qui prend un corps de requête) au lieu de nommer deux fichiers : l'endpoint de gel était né
en dehors de lui, et lui retirer son jeton CSRF ne déclenchait rien. Il couvre **six** endpoints au
lieu de deux.

Bancs du lab : `equivalence_selfrecover` **93 cas**, `sanity_l3_abandon` **16**, `sanity_frein_login`
**15**, `sanity_tc_deep` **34** ; `demo/bi-self-duo` à **37**. Canaris vus rouges : le gel automatique remis dans `trancher()`, le
relais `gel_suggere` retiré, la garde CSRF retirée de l'endpoint, une langue ajoutée à `LANGUES` sans
l'enum.

### 🔴 Ce lot a d'abord FERMÉ le frein par origine sur le niveau 2

⚠️ **Cet état n'a existé dans aucune version publiée** : la cause et son correctif entrent par le
même commit, et aucune instance ne l'a jamais servi. Ce qui suit est écrit parce qu'un intégrateur
qui adopte l'argument de préfixes rencontrera le même piège, et qu'il ne se voit pas — tous les bancs
restaient verts. Le piège se transmet ; il n'y a rien à chercher sur une instance.

`compterEchecsIp()` filtre désormais `username LIKE 'préfixe%'`. Mais un essai de niveau 2 dont le
code est **introuvable** n'est rattaché à aucun compte : son échec s'écrivait sous `null`, exprès,
pour qu'aucune étiquette ne révèle l'existence d'un compte. Et en SQL, `NULL LIKE 'l2:%'` vaut `NULL` :
la ligne sort du compte. Mesuré, seize codes bien formés et inconnus depuis une seule adresse :

| | avant ce correctif | après |
|---|---|---|
| lignes tracées | 16 | 12 |
| que le frein compte | **0** | 12 |
| essais refusés (plafond 12) | **0** | 4 |
| effacées par `purgerEchecs()` | **0** | toutes |

Ce chemin paie **deux** `Hashing::verify` Argon2id par essai, exécutés quoi qu'il arrive pour que le
temps ne dise pas lequel a échoué. Sans compteur, il devient donc un calcul gratuit,
atteignable sans soumettre un seul nom de compte. Et ces
lignes, invisibles au filtre, ne se purgeaient jamais : la croissance non bornée que cette version dit
fermer restait ouverte pour exactement la classe de lignes qu'un balayage produit le plus vite.

🔑 **La règle qui en sort : avec un filtre de préfixes, tout ce que la bibliothèque trace doit porter
un préfixe.** `Etiquette::PREFIXE_L2_INCONNU` est donc neuf — fixe, sans empreinte, le même pour tous
les codes introuvables. Il n'y a pas de nom à saler puisqu'il n'y a pas de compte, et une étiquette
identique pour tous ne dit ni le code soumis ni l'existence de quoi que ce soit. La garde du frein par
compte porte maintenant sur le **dossier trouvé**, jamais sur la nullité de l'étiquette.

⚠️ **Un banc affirmait la propriété sans la mesurer.** Celui de `sanity_recovery` disait « mais il
garde son origine, **pour le frein par origine** » et ne vérifiait que la présence de l'adresse — pas
que le frein la compte. C'est ce qui a laissé passer la régression. Les cas mesurent désormais les quatre — l'étiquette ne désigne aucun
compte, deux codes inconnus portent la même, le frein les compte, et il finit par refuser — plus la
purge en contre-témoin. Un canari de CI remet `null` et doit les faire rougir.

### 🔑 Le contrôle des appelants était aveugle deux fois

`sanity_constructions.php` rendait **56/56** pendant que des constructions levaient à l'exécution.
Deux angles morts, chacun prouvé par un canari **avant** correction :

- **La virgule finale.** `new Recovery($a, $b, $c,)` comptait quatre positionnels pour trois : le
  comptage suivait les virgules, pas les arguments. Deux appels identiquement cassés, un seul vu — et
  le second passait. On compte désormais les segments non vides.
- **Les alias d'import.** `use …\Device\Device as Protocole` rendait `new Protocole(...)` invisible :
  le nom court résolu ne figurait pas parmi les classes surveillées. Le contrôle lit maintenant les
  `use … as …` du fichier et résout l'alias vers sa cible.

Il voit **57** constructions là où il en comptait 56, et il a nommé quatre `Recovery` restées à trois
arguments : deux dans les bancs, et **les deux routes du lab en service** (`demo/lab/lib/auth.php`,
`demo/lab/lib/recover_l3.php`). La cinquième — la seule construction d'appareil du lab, écrite sous
son alias — a été révélée par l'exécution, et c'est la levée des alias qui la met sous surveillance.
Le commentaire du contrôle disait déjà que le défaut était arrivé aux deux seules routes de
récupération de la démo publique : il s'y reproduisait sans que rien ne rougisse.

⚠️ **Un garde-fou manque encore** : ce contrôle ne regarde que les **constructeurs**. La rupture de
`Duree::enClair()`, appel statique, n'a aucune sonde — ses six appels, dans trois fichiers du lab,
ont été trouvés au grep.

---

## [SelfRecover v0.11.0] — 6 octobre 2026

### SelfRecover v0.11.0 — le frein du niveau 1 ne ferme plus la porte du titulaire — 6 octobre 2026

Le frein du niveau 1 comptait les échecs sous le nom de compte **en clair**, dans la table où
atterrissent aussi les tentatives de connexion de l'intégrateur. Cinq échecs sous le nom d'un tiers
fermaient donc sa récupération par passphrase, depuis une page publique et sans rien savoir de lui —
et rien ne levait ce blocage. La voie reste ouverte, et le compteur ne sert plus qu'à classer. Aucun adaptateur de stockage ne change, aucune signature
existante ne bouge.

- **`Recovery::etiquetteEchecsL1()`** et **`Recovery::etiquetteSuspicionL1()`**, publiques comme
  celle du niveau 2 : les compteurs du niveau 1 passent sous empreinte HMAC du sel de déploiement,
  préfixes `l1:` et `l1-liste:`. Le compteur de la connexion ordinaire de l'intégrateur n'est plus
  celui du niveau 1 : il garde le sien, en clair, pour sa propre porte. ⚠️ **Rupture de contrat** :
  le niveau 1 ne rend plus « Trop de tentatives » pour un compteur par compte. Une console qui
  compte les échecs de connexion doit écarter ces deux préfixes, et les lire par ces accesseurs
  plutôt que les recopier.
- **Le frein ne refuse jamais le bon secret.** Au niveau 1 seul le frein par **origine** ferme, et
  il n'existe que sous le profil `clearweb`. ⚠️ Derrière un service caché, rien dans la bibliothèque
  ne borne le nombre d'essais : le modèle de menace le dit, et nomme ce qui le borne au-dehors — un
  lissage de débit sur la route, qui fait attendre sans rien mémoriser, et n'exclut donc aucun
  compte après coup.
- **Classement silencieux, que le déploiement vient chercher.** Un essai dont **tous les mots
  existent** dans les listes, devant une porte qui ne s'ouvre pas, est compté sous une étiquette à
  lui : les listes sont publiques, donc la déduction ne compare rien au secret.
  **`Recovery::essaisPlausiblesL1()`** rend ce compte et `ESSAIS_PLAUSIBLES_SIGNALES` dit à partir de
  combien il y a de quoi réveiller quelqu'un — la bibliothèque ne compare rien à ce seuil. Message,
  délai et nombre d'essais inchangés. ⚠️ **Le compte ne part jamais dans la réponse** : une réponse
  voyage, et qui connaît un nom de compte public y lirait qu'un tiers cherche en ce moment l'ordre de
  mots qu'il possède. ⚠️ Et ce compteur est **remplissable par qui connaît le nom** — trois requêtes
  suffisent : rien ne doit en dépendre, ni un gel, ni une notification. Le niveau 2 peut s'en
  permettre un, lui : charger le sien exige un de ses codes.
- **`MOTS_MINIMUM_CLASSEMENT`**, le plancher du classement, **ne suit pas `MOTS_PASSPHRASE`.** Celui-ci
  décrit ce qu'on émet aujourd'hui et il est passé de quatre à six, alors que les passphrases plus
  courtes émises avant restent valides. Les aligner rendait le classement aveugle sur les comptes les
  plus anciens, donc les plus faibles — et c'est le seul signal qui reste à ce niveau. Un canari le
  garde.
- **Le plafond d'octets s'applique désormais à la passphrase soumise**, et pas seulement à celle qui
  est apportée : c'est le seul refus qu'une saisie permette sans payer un Argon2id, et il est contrôlé
  avant la normalisation, qui copierait tout le corps de la requête. ⚠️ Il **nomme son motif**
  (`passphrase_trop_longue`) parce qu'il peut refuser un bon secret : l'inscription appartient à
  l'application, qui a pu ranger l'empreinte d'une passphrase plus longue que ce plafond. Le taire
  derrière le refus générique enfermerait son titulaire dehors sans lui dire quoi faire.
- **La suspension du niveau 2 borne ce qu'elle annonçait.** Son réarmement lisait les
  réussites sous le nom en clair — donc **toute connexion ordinaire** du titulaire la remettait à
  zéro, et le plafond de 20 échecs sur une feuille volée n'était jamais atteint. Il ne lit plus que
  les réussites du niveau 1 : les trois gestes que son contrat nomme sont redevenus les trois seuls.
- **`Escalade::etiquetteDepot()`**, publique : le dépôt d'un faisceau de niveau 3 ne range plus un
  nom de compte **en clair** dans une table qui n'est purgée nulle part. ⚠️ Écarter ces lignes d'un
  compteur d'échecs de connexion reste le geste du consommateur — la bibliothèque lui donne
  l'étiquette, elle ne filtre pas sa console. Celle du lab ne le fait pas encore.
- **Ce que la bibliothèque ne peut pas faire** : juger la forme d'une saisie pour la refuser. Rien ne
  garantit la forme de ce qui est rangé — l'empreinte vient de `remplacerEmpreintes()`, qu'un
  intégrateur appelle avec la passphrase de son choix, et la longueur attendue a déjà changé entre
  deux versions sans invalider les anciennes. Un contrôle de forme qui refuserait enfermerait
  dehors, en silence, les titulaires dont la passphrase ne ressemble pas à celles qu'elle engendre.
- **Migration** : les lignes déjà présentes portent le nom en clair. Elles deviennent orphelines pour
  le frein du niveau 1 et pour le classement, qui repartent de zéro — une fenêtre, soit quinze
  minutes par défaut. Rien à migrer, rien à supprimer.
  🔴 **Note ajoutée le 8 octobre**, après la mesure d'un intégrateur. Un
  déploiement qui tient **son propre** frein de niveau 2 et lit `dateDerniereReussite($nomCompte)`
  sous le nom nu voit son réarmement mourir en silence : une réussite de niveau 1 ne s'écrit plus
  jamais sous ce nom. Mesuré en temps simulé — `dateDerniereReussite(<nom nu>)` rend `null` quand
  `dateDerniereReussite(etiquetteEchecsL1($nom))` rend la date. Rien ne rougit chez lui : son banc
  passe, son frein cesse de se réarmer. Le geste est de lire par
  `Recovery::etiquetteEchecsL1()`, comme le fait `freinerNiveau2()`. La note ci-dessus annonçait
  des lignes orphelines ; elle ne disait pas qu'elle cassait du **code** chez le consommateur.
  ⚠️ **Un effet n'est pas borné par la fenêtre** : `dateDerniereReussite()` n'en a pas. Une
  récupération par passphrase réussie **avant** la montée ne réarme plus la suspension du niveau 2,
  définitivement. Un compte qui avait beaucoup d'échecs de niveau 2 avant ce réarmement peut donc se
  retrouver suspendu à l'installation. Son niveau 1 fonctionne et le réarme proprement — c'est la
  sortie, et c'est celle que le refus annonce.
- **Un seul endroit cherche** : `motsHorsListe()` sert la validation de la passphrase apportée et le
  classement, qui posaient la même question à deux endroits.

Bancs : `sanity_recovery.php` (75 cas, deux profils, dont le frein par **origine** qu'aucun banc ne
faisait mordre, et la limite assumée du profil `tor-onion`), `sanity_passphrase_apportee.php` 43,
`sanity_escalade` 130, couplage avec SelfDataGuard 10/10, parcours 21/21, stockage PDO 150. Seize
canaris en CI, dont cinq neufs : le niveau 1 n'en avait aucun, et sa seule garde était l'effet de
bord d'un autre.

---

## [SelfRecover v0.10.0] — 5 octobre 2026

### SelfRecover v0.10.0 — la passphrase apportée, tirée aux dés — 5 octobre 2026

Jusqu'ici, la passphrase du niveau 1 était toujours tirée par le serveur, à l'inscription comme à
chaque récupération. L'utilisateur peut désormais apporter la sienne, tirée aux dés dans la liste
anglaise de l'EFF ou dans la liste française d'Arthur Pons.
Rien d'apporté, le serveur tire comme avant ; aucun adaptateur de stockage ne change.

- **`Recovery::validerPassphraseApportee()`** : six mots au moins, chacun dans l'une des deux listes,
  aucun répété, un plafond d'octets contrôlé avant tout calcul. Forme rangée unique, en minuscules,
  une espace entre les mots : c'est elle qu'on hache et qu'on rend. Le refus dit la position d'un
  mot, jamais le mot. L'intégrateur l'appelle à l'inscription.
- **`parPassphrase()`, `parCode()`, `Escalade::reEnroler()`** : paramètre facultatif
  `nouvellePassphrase`. Sa forme est jugée avant les freins, sans trace ni délai : ce refus ne
  dépend que de la saisie. L'ancienne passphrase ne revient pas, jugé une fois les facteurs
  vérifiés — au niveau 1 ni telle quelle ni dans un autre ordre, aux niveaux 2 et 3 telle quelle ;
  sans historique, une passphrase plus ancienne n'est pas reconnue. Au niveau 3, elle ne peut pas non
  plus égaler le mot de passe choisi. Aucun refus de passphrase ne consomme le code du niveau 2 ni
  le dossier du niveau 3. Le retour garde la clé `passphrase`, sous la forme rangée : le re-scellement de
  SelfDataGuard ne change pas.
- **Niveau 3 — un refus unique à l'ouverture.** `Escalade::ouvrir()` rend `ouverture_refusee`, dans
  le même temps — une échéance commune, pas un délai ajouté après un travail inégal —, pour un nom inconnu, un dossier déjà ouvert et une procédure gelée : un tiers n'y lit
  plus qu'un dossier existe, ni qu'il est gelé. ⚠️ Rupture de contrat : `compte_inconnu`,
  `deja_ouvert` et `gele` ne sortent plus de l'ouverture. La tentative concurrente reste comptée et
  montrée à l'arbitre ; `compte_inconnu` reste aux autres méthodes.
- **`#[\SensitiveParameter]`** sur chaque paramètre qui porte un secret, méthodes internes et
  `Etiquette` comprises : sous PHP 8.2 et plus, une trace d'exception ne les imprime plus, ce qu'un
  banc vérifie. PHP 8.1 ignore l'attribut.
- **`Wordlist::inAnyList()`** ; **`Wordlist::validateUserPassphrase()` est retirée** : elle n'était
  appelée ni testée nulle part, acceptait quatre mots et citait le mot fautif dans son exception.
- **Ce que la bibliothèque ne peut pas faire** : mesurer le hasard. Six mots choisis de tête passent
  le contrôle et ne valent pas six mots tirés ; la même passphrase scelle une serrure du coffre
  SelfDataGuard, attaquable hors ligne. Le modèle de menace le dit.
- **Outillage** : le tutoriel des dés renvoie aux deux listes d'origine, avec leurs codes ; le
  vérificateur hors ligne accepte les mots à trait d'union, échappe ce qu'il affiche, signale un
  séparateur tiret ou point et juge l'anglais, le français ou les deux. Les fiches diceware marquent
  six mots comme le minimum de SelfRecover. Licence de la liste française corrigée : MIT, pas
  CC-BY 3.0.
- **Démo bi-self-duo** : le choix « le serveur tire / j'apporte la mienne » à l'inscription, au
  niveau 1 et au niveau 2.
- **Textes** : `CONTRIBUTING` et `SECURITY` à jour, ce dernier renvoyant au canal de signalement
  du dépôt ; la comparaison des flux décrit le code ; les mentions de MySelf-Live sont retirées.

Bancs : `sanity_passphrase_apportee.php` (42 cas, deux profils), `sanity_escalade` 129, couplage
avec SelfDataGuard 10/10, parcours 21/21, onze canaris en CI. Whitepapers en v1.3 ; les fiches diceware sont régénérées
pour la version.

---

## [SelfRecover v0.9.0] — 4 octobre 2026

### SelfRecover v0.9.0 — la garde de la route du sel entre dans la bibliothèque — 4 octobre 2026

Au niveau 2, le navigateur demande le sel du compte par le code, sur une route publique : elle ne
doit pas devenir un oracle. Sa garde existait en deux copies, dans les démonstrations, et chaque
intégrateur devait écrire la sienne.

- **`Recovery::selDeDerivation($code)`** rend toujours un sel : celui du compte pour un code connu,
  consommé ou non, quelle que soit sa casse ; sinon un faux, tiré du sel du déploiement : même forme
  qu'un vrai, stable d'un essai à l'autre, et calculé dans tous les cas pour que les deux chemins
  coûtent pareil.
- **`SelParCodeInterface`**, facultative : `selDuCompteParIndexCode()`. `StockagePdo` l'implémente.
  Sur un stockage qui ne l'implémente pas, `selDeDerivation()` lève une `LogicException` ; aucun
  adaptateur existant n'a à changer.
- La démo duo passe par la bibliothèque pour le chemin « code ». Le lab garde sa copie jusqu'à la fin
  de la saison du CTF.
- Le modèle de menace et les README disent que la bibliothèque fournit la garde, la route restant à
  l'intégrateur.

Bancs : `sanity_sel_derivation.php` (10 cas) et trois cas dans le banc du stockage PDO, avec un canari
en CI. Les fiches diceware sont régénérées pour la version.

---

## [SelfDataGuard v0.6.0] — 3 octobre 2026

### SelfDataGuard v0.6.0 — le profil Argon2id enregistré, un séquestre lié à son compte, un journal ancrable — 3 octobre 2026

Une relecture de l'architecture a relevé sept constats sur SelfDataGuard. Six sont fermés ici ;
le septième, le rejeu d'une révision antérieure du coffre, est documenté comme une limite
(whitepaper §8.1).

- **Le profil Argon2id est enregistré** avec chaque coffre et avec la clé admin scellée
  (`v2:…`). Changer les constantes ne ferme plus aucun coffre ni aucune clé admin ; un coffre
  garde son profil à chaque rescellement. Une base 0.5.x se migre en place, au profil d'avant.
  ⚠️ **Rupture** : `VaultRecord` exige le profil ; un stockage écrit par un intégrateur doit
  lire les deux colonnes neuves, sinon il échoue à sa première lecture.
- **Le scellé administrateur du séquestre nomme son compte** : recopié dans la ligne d'un
  autre compte, il est refusé. Un scellé d'avant s'ouvre encore, et `rebindEscrowAdmin()` le
  rescelle vers la clé publique qu'on lui passe. Le contenu du séquestre n'est pas authentifié
  pour autant contre qui écrit en base.
- **Le journal de la cérémonie peut s'ancrer hors de la machine** : `verify-log` affiche sa tête
  `seq:hmac`, et `--ancre` refuse ensuite un journal tronqué ou réécrit ; une option mal
  écrite sort en erreur au lieu de vérifier sans ancre.
- **La passphrase admin compte au moins 12 octets** au scellement ; **le nom de champ
  `escrow` est réservé**.
- **Des vecteurs Argon2id figés**, calculés par une seconde implémentation, vérifient les clés
  des trois serrures.
- Les textes disent que `userId` est comparé octet pour octet, et que `changePassword()` et
  `changeMemorized()` sont aussi des chemins de rescellement.

⚠️ Un retour à la 0.5.x garde l'accès aux coffres, mais l'administrateur n'ouvre plus un
séquestre que la 0.6.0 a créé ou rescellé, et la 0.5.x ne descelle pas une clé admin
générée par la 0.6.0 (mesuré). Avant de mettre à jour : aucun champ privé ne doit s'appeler
`escrow`, la 0.6.0 ne le lit plus (requête dans le CHANGELOG du module).

Bancs SelfDataGuard : 373 contrôles sur 11 suites, douze canaris de plus en CI. Le détail est
dans le CHANGELOG du module.

## [SelfRecover-LUKS v0.6.2] — 3 octobre 2026

### SelfRecover-LUKS v0.6.2 — la migration du §15 passe sur une machine équipée en août — 3 octobre 2026

Premier passage réel de `INSTALL.md` §15 v0.6.1, sur un poste équipé en raw : la migration a
tenu, prouvée par un redémarrage, mais la chaîne de l'étape 3 s'est arrêtée sur le garde-fou.
Elle ne posait ni le script de secours ni le hook, qu'une machine de cette époque n'avait pas
dans leur version courante.

- **L'étape 3 pose toutes les pièces du module avant le keyscript**, script de secours et hook
  compris, prend un filet de chaque image de `/boot`, régénère tous les noyaux, et vérifie que
  chaque image l'a bien été : un noyau plus ancien gardait sinon le keyscript raw, et son
  entrée de démarrage devenait un piège après le retrait du slot raw.
- **Le §3 pose le script de secours**, que le guide n'a jamais posé alors que la clé dropbear
  du §8b le lance. Sans lui, un serveur installé à la main restait injoignable au démarrage.
- **Le garde-fou n'exige le script de secours que d'une image qui embarque dropbear**, comme
  le hook ne l'embarque que s'il est posé, et il l'exige aussi de l'image que charge un
  Raspberry Pi. Un poste sans dropbear ne rougit plus pour une pièce qui n'a rien à y faire.
- **Le repli avant déverrouillage est écrit** : la passphrase native, au shell de l'initramfs
  ou par le choix 2 du script de secours. Les filets de `/root` vivent sur le volume chiffré et
  ne font pas démarrer. Le parcours serveur ne décrit plus de shell dropbear : la clé
  d'amorçage n'en rend plus depuis la v0.5.0.

### SelfRecover-LUKS v0.6.1 — la borne de lecture suit la clé — 3 octobre 2026

cryptsetup lit exactement autant d'octets que la borne `keyfile-size` de la crypttab en
demande. Elle doit valoir 64 pour une clé hex, 32 pour une clé brute : une borne de l'autre
format rend le slot inouvrable au démarrage. `install.sh` posait 64 en dur et acceptait une
borne déjà présente sans la comparer. Une machine passée de brut à hex par `INSTALL.md` §15
gardait donc sa borne 32, et ne redémarrait plus par la passphrase Recover.

- **`format-slot.sh` tient la longueur de clé** de chaque keyscript (`taille`), et compare
  ou corrige la borne d'une ligne de crypttab (`borne`). `install.sh` passe par lui, et le
  banc rejoue la matrice de lecture sur de vrais conteneurs LUKS.
- **Le garde-fou post-update juge la borne dans l'image produite** : chaque ligne à
  keyscript de la crypttab que l'image embarque, face au keyscript qu'elle désigne. Une
  borne raw sous un keyscript hex, ou une image qui a perdu la ligne, le fait échouer avant
  le redémarrage. `install.sh` le pose désormais avant le keyscript.
- **`INSTALL.md` §15 couvre une machine équipée avant le marqueur de format** (étape 0 bis),
  et pose filet, garde-fou, keyscript, borne et image d'amorçage d'une seule chaîne.

---

## [SelfDataGuard v0.5.1] — 2 octobre 2026

### SelfDataGuard v0.5.1 — la 0.5.0 tourne aussi sous PHP 8.1 et 8.2 — 2 octobre 2026

En PHP 8.2, la 0.5.0 laissait sa transaction ouverte : elle l'ouvrait en SQL et la refermait
par PDO, qui avant la 8.4 ne voit pas une transaction ouverte ainsi. Le premier dépôt de
séquestre échouait chez un intégrateur sous Debian 12. Le stockage referme désormais en SQL ce
qu'il ouvre en SQL, et tient lui-même l'état de sa transaction. Les bancs de SelfDataGuard,
le couplage et le parcours tournent maintenant aussi sous PHP 8.1 et 8.2 en CI.

---

## [SelfDataGuard v0.5.0] — 1er octobre 2026

### SelfDataGuard v0.5.0 — une troisième serrure, et l'archive au lieu de la destruction — 1er octobre 2026

Un coffre couplé à SelfRecover ne survivait pas à toutes les récupérations. Au niveau 1, le
serveur ne tient que la passphrase, et aucune enveloppe ne s'ouvrait avec. Au niveau 3, il ne
reste aucun ancien secret, et la seule issue était de supprimer le coffre.

- **Une troisième enveloppe, ouverte par la passphrase SelfRecover.** Aucun secret de plus pour
  l'utilisateur. Contexte de dérivation distinct de celui du mot mémorisé, normalisation
  identique à celle de SelfRecover, tenue par le banc de couplage.
- **`recover()` re-scelle le coffre à chaque récupération acceptée**, en une seule écriture
  conditionnelle : par l'ancienne passphrase au niveau 1, par l'empreinte du mot au niveau 2, et
  au prochain secret donné après un niveau 2 par appareil, où le serveur ne tient rien qui
  ouvre le coffre.
- **Au niveau 3, `reEnroll()` archive l'ancien coffre**, scellé sous ses anciennes serrures,
  sans péremption, et en crée un neuf dans la même transaction. Une ancienne serrure retrouvée
  le rouvre, depuis une session sur le coffre actuel seulement. Une archive ne se détruit que
  sur décision explicite : la suppression d'un compte ne l'emporte plus d'office.
- **Une session ouverte sur un coffre remplacé ne peut plus écrire dans le neuf**, et une
  écriture conditionnée au sel du coffre empêche une requête en vol d'écraser le neuf.
- Une base 0.4.0 se migre en place à sa première ouverture, y compris quand deux processus
  l'ouvrent en même temps. ⚠️ Un retour à la 0.4.0 ne voit pas les archives, et laisse en place
  une serrure passphrase que SelfRecover a pu remplacer depuis.
- **Deux requêtes qui se chevauchent ne corrompent rien** : écritures sous verrou immédiat, génération
  du coffre vérifiée dans l'écriture même, révision du coffre contre les mises à jour perdues.
- `aesGcmEncrypt()` et `aesGcmDecrypt()`, dépréciés en 0.4.0, sont retirés.

SelfRecover : la normalisation de la passphrase devient `Recovery::normaliserPassphrase()`, sans
changement de comportement, pour que le banc de couplage la compare à celle de SelfDataGuard. Un
banc de parcours fait traverser à un coffre chaque récupération, sur les vrais chemins des deux
bibliothèques (18 cas, en CI).

Bancs SelfDataGuard : 314 contrôles sur 10 suites. Le détail des changements est dans le CHANGELOG du module.

---

## [SelfModerate v0.4.0] — 29 septembre 2026

### SelfModerate v0.4.0 — le ban automatique revient, tracé de bout en bout — 29 septembre 2026

`R10-LAB-01` avait retiré le ban automatique à réputation zéro : un ban prononcé sur une érosion
étalée devenait une arme d'escalade à la portée de qui n'a aucun droit d'administration. Le
signalement qui l'a remplacé ne protège toutefois personne tant que l'arbitre n'est pas devant. Le
ban revient, avec les bornes qui lui manquaient.

- **Gradué et fini.** 24 h → 7 j → 30 j en service, 2 → 10 → 30 min en démonstration ; le dernier
  palier se reconduit, la machine ne prononce jamais d'exclusion définitive. Une peine en cours ne se
  rallonge pas. À la fin, la réputation revient au point de départ et les strikes restent : le ban
  suivant sera plus long.
- **Écrit au journal, ou pas du tout.** Le ban automatique ne s'arme que si l'hôte branche un
  journal (`setJournal()`) ; sans lui, une réputation à zéro reste un signalement. Début, fin,
  levée, maintien, grâce : cinq actes, toujours écrits avant la base, avec l'origine (automatique
  ou arbitre), le motif et le nom de l'arbitre.
- **Gestes d'arbitre sous plancher.** Bannir exige un motif. Avant un tiers de la peine en cours,
  une levée exige un motif écrit et s'inscrit comme levée anticipée. Une meute détectée lève seule
  le ban automatique qu'elle avait provoqué, sans plancher, et jamais un ban d'arbitre.
- **Une seule source pour les seuils.** Dix-neuf seuils existaient en constante du moteur et en
  propriété de `Config` ; le moteur lisait surtout les constantes, et `Config::prod()` ne changeait
  que les durées de ban. `Config` est désormais la seule source, pour le moteur comme pour les pages.
- **Nouveaux appels** : `estBanni()`, `bansEnCours()`, `adminMaintenir()`, `journal()`,
  `dureeEnClair()`, `Config::plancherDe()`.

⚠️ **Ruptures par rapport à la 0.3.0** : les constantes de seuil du moteur sont retirées (lire
`Moderate::config()`) ; `adminBan()` et `adminPardon()` prennent l'arbitre et le motif, et rendent
`['ok', 'message']`. Le schéma gagne trois colonnes dans `member_moderation` (`ban_debut`,
`ban_origine`, `ban_motif`) ; la migration du lab les ajoute à la première requête.

**Dans le lab** : le ban s'arme avec un journal de modération à part, chaîné et signé, dont le site
tient seul la clé — pas le journal du super-utilisateur, où le site pourrait forger une nomination
d'admin. Un compte banni ne vote plus et ne publie plus ; la connexion et les messages privés restent
ouverts. L'admin voit les bans en cours, leur plancher et l'état du journal. Les heures affichées
sont celles de Paris.

**SelfDataGuard** : deux ajouts simultanés au journal d'audit cassaient sa chaîne ; la lecture et
l'ajout tiennent maintenant sous un seul verrou (voir son CHANGELOG).

`sanity_moderate.php` passe de 24 à 45 contrôles et entre dans la CI, avec un canari.

---

## [SelfJustice v0.4.2] — 29 septembre 2026

### SelfJustice v0.4.2 — l'accueil fonctionne sous la CSP du site — 29 septembre 2026

Le vhost de `justice.my-self.fr` sert `default-src 'self'` : un navigateur n'exécute que les scripts
chargés depuis le site. Les trois scripts inline de l'accueil et l'attribut `onclick` du bouton de
copie étaient bloqués, sans une erreur côté serveur. Le bouton ne faisait rien, la grille des
consultations par IA restait sur « Chargement… », et le formulaire de retours, privé de son
JavaScript, partait en GET avec le commentaire dans l'URL, donc dans le journal d'accès.

Les trois scripts passent dans `site/selfjustice.js`. Le formulaire déclare `method="post"` et son
action : un JavaScript défaillant ne met plus le commentaire dans l'URL. Le compteur d'en-tête garde
la valeur rendue par le serveur ; le script réactivé y aurait écrit un autre chiffre sous le même mot
« consultations ». La requête copiée renvoyait à `/directives.html`, qui répond 404 : elle dit
désormais « Analyse `<domaine>` », la formule que la page enseigne.

`tests/sanity_csp_compatible.py` lit les quatre pages que sert ce vhost et échoue sur un script
inline, un gestionnaire `on*=`, une URL `javascript:` ou un script hors du site ; il échoue aussi si
une page manque. Il tourne dans `structure.yml`. Mesuré en production le 29 septembre, dans Chromium :
aucune violation de CSP sur l'accueil, copie, grille et formulaire fonctionnels.

---

## [SelfRecover-LUKS v0.6.0] — 28 septembre 2026

### SelfRecover-LUKS v0.6.0 — ce qui rendrait une machine muette se garde — 28 septembre 2026

Mineure, pas corrective : trois changements depuis la v0.5.0 obligent à relire avant de mettre à
jour une machine en service.

⚠️ **Migration.**
- **Le format enrôlé est inscrit, et `install.sh` le relit** (26/09) : il refuse de poser un
  keyscript d'un autre format que le slot, et refuse aussi de remplacer un keyscript en place
  sans marqueur `format-slot`. Une machine installée avant doit d'abord faire inscrire le format
  de son slot (`INSTALL.md` §15) — c'est le geste qu'a demandé le premier serveur migré.
- **`SKG` n'accepte plus que `/etc/selfkeyguard`**, le seul chemin que l'amorçage lit.
- **Le vérificateur d'image réclame `selfrecover-secours.sh`** : une image générée sans lui
  déclenche l'alerte.

La preuve du slot, elle, passe par le dérivateur de l'amorçage quand il est présent (28/09), sans
geste à faire.

Trois scripts dérivent la clé du slot — l'enrôlement (`setup-add-selfrecover-slot.sh`), le
démarrage (`selfrecover-keyscript.sh`), le secours (`selfrecover-unlock.sh`) — et chacun écrivait
le label `disk` en dur. Changé d'un seul côté, le slot s'enrôle sous un label et se dérive sous
l'autre : la machine ne démarre plus, et la preuve de `setup-add`, qui relit son propre label, ne
le voit pas. Chaque script déclare maintenant `LABEL_DERIVATION` une fois (le keyscript tourne
dans l'initramfs et ne peut rien sourcer du dépôt), et `tests/test_label_derivation.sh` exige
l'égalité, avec son canari en CI. Comportement inchangé.

`install.sh` rendait `SKG` réglable alors que le keyscript et le hook initramfs lisent
`/etc/selfkeyguard` en dur : il refuse désormais tout autre chemin, avant d'écrire quoi que ce
soit. Le vérificateur post-`update-initramfs` cherche aussi `selfrecover-secours.sh`, que le hook
embarque et sans lequel une clé d'amorçage portant son `command=` ne rend plus rien (banc
12 → 13 cas). `test_lecture_keyfile.sh` lit `keyfile-size` dans `install.sh` au lieu de figer 64.
Aucune machine n'est touchée : la machine de production garde son marqueur.

---

## [SelfRecover v0.8.0] — 28 septembre 2026

### SelfRecover v0.8.0 — reprendre un compte le referme vraiment, et un accord rendu a une fin — 28 septembre 2026

Deux chemins laissaient une personne devant une porte qu'aucun geste ne pouvait ouvrir ou
fermer. Ils se corrigent ensemble parce qu'ils vivent au même endroit : la reprise de compte
au niveau 3.

**Les appareils enrôlés survivaient à tout.** Aucune méthode du contrat de stockage ne savait
en retirer un. `reposerSecrets()` réécrit les empreintes et le sel ; les appareils restaient,
et `Device::cloreDefi()` ouvre le compte sur une **signature seule** — il ne vérifie pas le mot
mémorisé. L'appareil de qui détenait le compte avant signait donc encore et recevait encore un
mot de passe neuf, pendant que le titulaire croyait avoir refermé sa porte.

On atteint le niveau 3 après avoir tout perdu, et « tout perdu » veut souvent dire « quelqu'un
d'autre l'a ». C'est le seul niveau où ce qui existait avant doit être tenu pour suspect : les
niveaux 1 et 2 ne révoquent rien, et un contre-témoin du banc de récupération garde cette
frontière. Qui présente un papier, ou un code **et** son mot mémorisé, a prouvé quelque chose.

**Un accord rendu n'avait pas de fin.** Un litige accepté ne périmait jamais, `ouvrir()` refuse
tant qu'un litige est actif, et la seule clôture passait par `reEnroler()`, qui exige le sésame.
Qui perdait son sésame entre l'accord et son retour voyait le niveau 3 se fermer définitivement,
avec un message lui demandant précisément ce qu'il n'avait plus. La sortie était un `UPDATE` en
base.

Deux réponses, et il fallait les deux. `Escalade::abandonner()` rend la main tout de suite à qui
le demande : un arbitre clôt le litige, la place se libère, l'arbitrage est à refaire — il ne
décide pas à la place de celui qui tranchera. Et `ttlAccepte`, sept jours par défaut, sert de
filet quand personne ne demande rien. Le délai seul aurait laissé quelqu'un dehors une semaine ;
l'abandon seul aurait laissé la place prise pour toujours si personne n'y pensait.

⚠️ **Migration.** Le contrat de stockage passe de 41 à 42 méthodes : `revoquerAppareils(int
$compteId): int`. Un adaptateur tiers ne s'instancie plus sans elle. Les implémentations d'un
déploiement sans facteur « cet appareil » rendent 0 plutôt que de lever — cette méthode est
appelée dans la transaction de reprise, et lever y ferait échouer une récupération pour une
fonction que le déploiement n'offre pas. Les défis en vol se retirent **avant** les appareils :
ils désignent un `credential_id` et non un compte.

Trois messages disent maintenant ce qu'ils taisaient : l'acceptation annonce son délai, le refus
« une procédure est déjà en cours » dit quoi faire quand le sésame est perdu, et la reprise
annonce le nombre d'appareils retirés. `appareils_retires` est rendu à l'application.

**La passphrase du niveau 1 passe de quatre à six mots**, soit de ≈ 51,7 à ≈ 77,5 bits : le
minimum que l'entropy-lab et le guide diceware recommandent déjà. Seule la génération change. La
vérification compare une empreinte et ne compte pas les mots : une passphrase de quatre mots déjà
délivrée reste valide, et la prochaine récupération la remplace par six mots. Les trois démos qui
écrivaient `4` en dur lisent maintenant `Recovery::MOTS_PASSPHRASE`. Un intégrateur qui affiche
ou valide un nombre de mots fixe doit le relire.

**Une seule fabrique de codes de secours.** La démo bi-self-duo fabriquait les siens (boucle,
`random_bytes(5)`, `10` en dur) et le lab gardait son propre `10` : un changement de nombre ou de
format dans la bibliothèque ne leur parvenait pas. Les deux passent par `Recovery::emettreCodes()`
et `Recovery::CODES_PAR_LOT`. `Recovery::estFormeCode()` porte seule la forme `xxxxx-xxxxx` ; les
trois copies de l'expression dans les démos l'appellent.

**Ce que la documentation taisait aux intégrateurs.** Le tableau des niveaux disait « Nouveau
mot de passe » pour L1 et L2 : les deux rendent aussi une nouvelle passphrase et effacent
l'ancienne, et une application qui ne l'affiche pas fait perdre le niveau 1 à son utilisateur.
`emettreCodes()` efface le lot en place avant d'écrire le suivant. Changer le sel du déploiement
rend tous les codes émis introuvables, sans réindexation possible : la seule procédure (changer,
puis faire réémettre chaque feuille) est écrite dans le README et `SECURITY.md`. Un coffre
SelfDataGuard créé sans mot mémorisé ne survit pas à une récupération de niveau 1 ou 2 : le
README de SelfDataGuard, le contrat de `register()` et `SECURITY.md` le disent, avec la séquence
de re-scellement. Signalés par une intégration qui fait tourner les deux modules ; aucune donnée
perdue. L'enrôlement d'un appareil dit maintenant où vit sa clé.

**Les messages disent le délai réglé, pas un délai recopié.** « Réessaie dans 15 minutes » était
écrit en dur six fois dans `Recovery` et `Device`, alors que la fenêtre est un paramètre du
constructeur ; le lab la règle. Le refus des freins vient maintenant d'une seule méthode par
classe, et `Duree::enClair()` dit la fenêtre en clair — le texte reste identique entre le frein par
compte et le frein par origine. `Escalade` fait de même pour l'accord, le gel et le dépôt trop
rapproché (qui dit maintenant combien de temps attendre) ; le gel dit qu'un administrateur peut le
lever, et le refus `deja_ouvert` donne la date où la procédure en cours tombe d'elle-même.
`Escalade::reglesDuGel()` rend seuil, fenêtre et durée aux écrans d'arbitrage, qui les recopiaient.
Le lab transmet sa fenêtre de connexion au module et ses textes lisent ses constantes.

**SelfDataGuard : la démo lit la bibliothèque au lieu de la recopier.** Ses API écrivaient
`strlen(…) < 12` à côté de `UserVault::PASSWORD_MIN_LEN`, et un refus d'entrée de la bibliothèque
(`InvalidArgumentException`) n'était pas attrapé : il sortait en 500 sans JSON. Elles lisent la
constante et répondent 400. `check-plancher-secret.sh` n'acceptait qu'un chiffre en troisième
argument de `SecretInstance::lire()` — il poussait à écrire `32` en dur ; il accepte maintenant
`SecretInstance::PLANCHER`, que le lab emploie. `sanity_couplage_dataguard.php` tient d'accord le
minimum de mot de passe d'`Escalade` et celui de `UserVault` (l'un compte des caractères, l'autre
des octets : c'est dit, pas unifié), avec son canari en CI.

**Les démos cessent de recopier la bibliothèque.** Le lab et la démo duo embarquaient chacun une
copie entière de `Wordlist` (identique au module, au namespace près) : une correction du module ne
leur parvenait pas. Les deux copies sont supprimées, leurs appelants et la console SU lisent la
classe du module. `Device::LONGUEUR_MOT_DE_PASSE` nomme la longueur du mot de passe engendré, que
cinq appels écrivaient `16` ; `Hashing::profilEnClair()` dit le profil Argon2id que les journaux et
les pages recopiaient (« m=64 Mo, t=4, p=2 ») ; la forme d'une clé dérivée passe par
`Device::estCleDerivee()` dans les trois routes du duo qui la testaient à la main ; les durées de
cookie lisent la durée de session ; `recover.html` affiche `SR_DERIVE_VERSION` au lieu de `|v2`, et
`sr-kdf.js` dérive la forme du sel de `SEL_OCTETS`.

**Une sonde par copie entre langages.** La taille du sel de compte vivait à quatre endroits qui
ne peuvent pas se lire — `sr-derive.js`, `sr-kdf.js`, le serveur, le `CHECK` du schéma duo — et
deux faux sels anti-oracle en dépendaient : si elle changeait d'un seul côté, les faux sels se
distingueraient des vrais. `Recovery::SEL_OCTETS` et `Recovery::estSelCompte()` en sont la source
PHP (lue par `Escalade`, le lab et le duo), `sr-derive.js` déclare la sienne, et
`sanity_forme_sel.php` tient les quatre d'accord. `sanity_couplage_dataguard.php` compare aussi le
profil de `sr-kdf.js` à celui de SelfDataGuard, qu'il disait partager sans que rien ne le
vérifie. `derive_cli.php`, qui recopie `srDerive()` pour les scripts sans navigateur, entre dans
les vecteurs figés (`sanity_derive_cli.php`), et la simulation d'attaque l'appelle au lieu d'en
recopier la formule. Chaque sonde a son canari en CI.

**Les nombres magiques qui touchent aux comptes ont un nom.** Les bornes de l'identifiant (3 à
20 caractères) étaient écrites dans six routes de la démo duo et dans le lab, avec leurs messages ;
le jeton de session (24 octets, 48 hexadécimaux) dans quatre fichiers du lab et trois du duo ; la
longueur minimale du mot mémorisé dans le JavaScript et le texte du lab ; la longueur maximale d'un
message de litige deux fois dans `Escalade`. Chacun a maintenant une constante, lue par ses
contrôles et par ses textes (`Auth::IDENTIFIANT_MIN/MAX`, `Auth::estJeton()`,
`RecoverHelper::estIdentifiant()`, `RecoverHelper::estJeton()`, `Escalade::MESSAGE_MAXIMUM`).
L'entropie par mot de `Wordlist` se calcule depuis la taille de la liste au lieu d'être recopiée.
La démo duo garde deux règles d'identifiant — `[a-z0-9]` en récupération, `[a-z0-9_]` en
modération — : c'est noté, et tranché avec SelfModerate.

Le banc de l'escalade passe de 107 à 124 cas, celui de la récupération de 58 à 61. Le contrôle
qui affirmait qu'un accord reste actif « bien après son TTL » n'a pas été réparé mais **scindé** :
la propriété qu'il défendait tient sur la fenêtre où elle vaut, l'échéance la borne au-delà.
Trois canaris : révocation neutralisée, échéance retirée, abandon qui ne clôt plus.

---

## [SelfRecover v0.7.0] — 27 septembre 2026

### SelfRecover v0.7.0 — les chemins qui mènent au compte freinent par compte, et le déploiement déclare son profil — 27 septembre 2026

`Recovery::parCode()` ne consultait que le compteur par adresse, et seulement si une adresse lui était
passée. Il écrivait pourtant un compteur par compte à chaque échec, sous l'étiquette `code:<compte>`,
que personne ne relisait : le paramètre `maxEchecsCompte` n'avait aucun effet au niveau 2. Derrière un
service caché ou un proxy mutualisé, où l'adresse ne veut rien dire et vaut `null`, il ne restait donc
aucun frein — qui détenait une feuille de codes volée pouvait essayer des mots mémorisés sans limite.

Deux seuils désormais, tous deux paramètres de construction : `maxEchecsCompte` échecs sur
`fenetreEchecs` font attendre, et `maxEchecsL2AvantSuspension` depuis le dernier réarmement suspendent
la récupération par code de ce compte. Réarmer, c'est émettre un lot de codes ou réussir une
récupération par code. Le contrôle a lieu avant les deux Argon2id : un essai freiné ne consomme ni code
ni aucun des compteurs de la bibliothèque — le quota que la démo du duo tient par session, lui, est
pris avant l'appel. Le compteur est lu avant l'essai et écrit après, donc des requêtes simultanées passent
ensemble, au plus le seuil plus le nombre de requêtes servies en parallèle moins une — la même borne
qu'au niveau 1.

L'étiquette de ce compteur est un HMAC sous le sel du déploiement, comme celle du niveau 3 depuis
qu'une étiquette en clair y avait été mesurée remplissable depuis la page de connexion. La table des
tentatives est partagée : un nom de compte soumis y arrive tel quel. En clair, le compteur du niveau 2
d'un tiers se remplissait en échouant six fois sous son nom, et ses codes papier cessaient de
fonctionner. `etiquetteEchecsL2()` est publique pour qu'un intégrateur qui pose son propre frein lise
l'étiquette au lieu de la recopier.

Un code introuvable ne se rattache plus à aucun compte : l'étiquette est absente, là où elle valait
`code:inconnu`. Un compte de ce nom héritait du frein de toutes les fautes de frappe du service.
`login_attempts.username` devient donc facultatif, dans les trois schémas et pour les bases existantes
du lab.

Enfin `consommerCode()` écrivait `used = 1` sans condition sur l'état, alors que `parCode()` lit
`deja_utilise` avant deux Argon2id : deux requêtes portant le même code valide réussissaient toutes les
deux. La garde vit maintenant dans l'écriture, qui refuse de porter sur autre chose qu'une ligne encore
libre, et lève un `CodeDejaConsomme` — un type à elle, pour que `parCode()` rende le refus ordinaire au
perdant de la course sans confondre cette course avec une panne de la base. Un double-clic ne produit
plus d'erreur de serveur sur une route qu'on n'atteint qu'avec les deux facteurs bons.

**Ce que le refus dit, et ce qu'il taît.** Le frein par fenêtre rend le message du frein par adresse, au
mot près, et paie le même délai : nommer le compte apprendrait à qui détient un code que ce code en vise
un vrai, et l'apprendrait sans payer les deux Argon2id. La suspension, elle, doit se dire — sinon son
titulaire ne sait pas quoi faire — et c'est le seul refus de cette classe qui nomme un état. Le modèle de
menace et les whitepapers portent la concession.

⚠️ **Migration.** `login_attempts.username` devient facultatif dans les trois schémas. Sur une base créée
avant, l'ancien `NOT NULL` refuse l'insertion d'une tentative sans étiquette, et la route rend une erreur
de serveur au premier code introuvable. Le lab reprend sa base seul ; `bi-self/selfrecover/schema.sql`
porte la note pour les autres. Le contrat de stockage passe de 39 à 41 méthodes : deux lectures de date,
à implémenter dans un adaptateur tiers.

Le banc `sanity_recovery.php` passe de 31 à 51 cas et annonce son compte, que l'intégration continue
exige — l'étape ne lisait que son code de sortie. Un canari débranche le frein et vérifie que le banc
rougit sur le bon cas. Le fuzzer du niveau 3, qui construit `Recovery` et qu'aucun job ne lançait, entre
en intégration continue.

**Le profil de déploiement devient obligatoire**, sans valeur par défaut : `clearweb` ou `tor-onion`.
Il ne décrit pas un réseau mais une clé — deux appelants différents arrivent-ils sous deux origines que
cette bibliothèque peut lire ? Un service caché répond non ; une base qui ne porte pas de colonne
d'adresse répond non aussi, et se déclare pareil, ce que fait la démo `bi-self-duo` en étant servie sur
le web ordinaire.

Le profil refuse l'argument qui le contredit, aux points d'entrée de la récupération, de l'enrôlement et
de l'ouverture d'un dossier. Sans ce refus il ne serait qu'une déclaration, et les deux erreurs qu'il
attrape laissent un service qui a l'air de fonctionner : une origine partagée par tous freine tout le
monde ensemble dès les premiers échecs de n'importe qui, et une origine absente rend le frein par adresse
inerte sans que rien ne le signale. Le second a été trouvé en posant ce profil, dans notre propre lab :
son aide à l'enrôlement acceptait une origine facultative, et un appelant qui l'oubliait perdait le
frein. Elle l'exige désormais.

Le banc de la récupération se joue sous les deux profils, dans la même étape d'intégration continue : le
corps est le même, seule l'origine change. Ce que le frein par compte doit tenir des deux côtés se
mesure donc des deux côtés. Un canari neutralise le refus du profil et vérifie que le banc rougit.

**L'enrôlement d'un appareil rejoint les chemins freinés, et cesse de s'intégrer en silence.** Il mène au
compte avec le seul mot mémorisé — mesuré sur le fil le 13 août 2026, en trois requêtes, l'attaquant
apportant sa propre clé : il enrôle, s'authentifie, et reçoit un mot de passe neuf, les sessions du
titulaire coupées. Les codes de secours et la passphrase n'y servent à rien, le chemin les contourne.

`enroler()` prend désormais un `Titulaire`, obligatoire et sans défaut, et refuse `NON_VERIFIE`. Ce n'est
pas une preuve : le contrat de stockage sait révoquer des sessions, jamais en lire une, et la
bibliothèque ne vérifie pas plus l'autorisation ici qu'au niveau 3. C'est une affirmation, que
l'intégrateur doit écrire, et qui se relit en revue. Ce qu'aucune valeur ne remplace est dit dans le
type : le nom du compte vient de la session ouverte, jamais du corps de la requête.

Il reçoit aussi le frein par compte qui lui manquait — cinq échecs sur la même fenêtre, sur une étiquette
sous HMAC, sans seuil de suspension puisqu'il n'y a pas de feuille de codes à plafonner. Le refus est
celui du frein par adresse, au mot près, et paie le même délai. Sous `tor-onion`, où l'adresse ne freine
rien, ce chemin n'avait jusqu'ici aucun frein du tout.

🔑 **Son étiquette vient du nom SOUMIS, pas du compte trouvé**, et c'est ce qui distingue ce chemin de la
récupération par code. Tirée du compte, elle n'aurait existé que pour les comptes réels : le frein
n'aurait mordu que sur eux, et six requêtes sur un nom choisi auraient dit s'il existe — l'oracle que le
message unique de cette méthode existe pour refuser. La première version de ce correctif l'ouvrait ; il a
été mesuré, puis fermé. Le prix, assumé et déjà celui du niveau 1 : qui soumet un nom en boucle ferme
l'enrôlement de ce nom pendant la fenêtre. C'est un confort, pas une récupération. L'étiquette valait
`enroll:inconnu` pour tout nom introuvable, donc un compte de ce nom héritait du frein de tout le service.

⚠️ **La console du lab perd l'attribution de ces échecs** : elle affichait `enroll:<compte>`, elle affiche
maintenant un HMAC. C'est le prix que le niveau 2 paie déjà, et il se paie ici pour la même raison — une
étiquette lisible est une étiquette qu'une route publique peut écrire.

Le calcul des étiquettes quitte `Recovery` pour `Etiquette` : un seul `hash_hmac` subsiste dans la
bibliothèque, et les trois chemins qui écrivent dans ces compteurs y arrivent. Les signatures publiques ne bougent pas : `indexRecherche()` et `etiquetteEchecsL2()`
délèguent. Recopier ce calcul aurait laissé diverger deux définitions de la même règle, et le frein qui
relit serait devenu muet du côté qui bouge.

**Reste ouvert** : l'étiquette du niveau 1 est le nom saisi, donc falsifiable ; son compteur ne freine que
le compte visé, et la déplacer remettrait à zéro le frein de tous les déploiements en service.

---

## [selfright-mcp 0.4.6] — 27 septembre 2026

### selfright-mcp 0.4.6 — le renvoi « Voir « homonymes » » trouve sa cible — 27 septembre 2026

La réserve que rend `/jurisprudence/verifier` renvoie à un champ de la réponse : « Voir
« homonymes » ». L'API le peuple, et tout client HTTP le reçoit ; le serveur MCP relayait la
réserve mot pour mot et jetait le champ. L'invitation arrivait donc au modèle sans rien derrière
elle, dans les deux cas où la réserve la porte — décision trouvée à la date annoncée, et numéro
existant dont aucune décision ne porte cette date. Ce second cas est celui où la liste sert le
plus : elle montre les dates disponibles sous le même numéro à qui a mal daté la sienne.

`verifier_jurisprudence` rend désormais les homonymes, cour et date, dans l'ordre de l'index —
décroissant — et borné à dix. Aucun total n'y est recompté : la liste que rend l'API est bornée par
la limite de sa requête et peut être plus courte que le nombre annoncé par la réserve, seule à le
connaître — 49 rendus pour 60 annoncés sur `23/00039` du 5 janvier 2023.

Un garde-fou tient les deux moitiés de la phrase ensemble : tant que `api.php` renvoie à ce champ,
chaque réponse du client qui relaie une réserve doit le rendre.

---

## [selfright-mcp 0.4.5] — 27 septembre 2026

### selfright-mcp 0.4.5 — le texte d'une décision administrative sort enfin — 27 septembre 2026

`texte_decision` lisait toute réponse dans la forme de Judilibre. Pour une décision du Conseil
d'État, d'une cour administrative d'appel ou d'un tribunal administratif, il rendait « texte non
fourni » et l'attribuait à Judilibre, alors que l'API servait le texte entier depuis l'index JADE.
Il lit désormais les deux formes, nomme JADE comme provenance, relaie la réserve qui accompagne une
date aberrante, et renvoie vers Légifrance quand le texte est coupé.

L'âge annoncé de la jurisprudence ne compte plus les fonds sans décision depuis plus d'un an : les
tribunaux administratifs (arrêtés en 2009 dans JADE) et la Cour de discipline budgétaire et
financière (en 2000) lui faisaient afficher « 9657 jours ». Ces fonds restent nommés, à part, avec
leur borne. Les juridictions administratives sont nommées en toutes lettres au lieu de leur code.

---

## [SelfJustice v0.4.1] — 27 septembre 2026

### SelfJustice v0.4.1 — le Conseil d'État se vérifie, et `/verifier` ne nie plus une décision présente — 27 septembre 2026

`/verifier` prenait les cinquante décisions les plus récentes d'un numéro, puis filtrait par la date
annoncée. Une décision présente derrière plus d'homonymes récents n'était jamais examinée, et la
route la déclarait absente : mesuré en production sur `23/00039` du 5 janvier 2023, porté par 61
décisions. Les décisions du jour annoncé passent désormais en tête du tri, et le nombre d'homonymes
que lit le modèle vient du total, non de la liste bornée.

Le fonds JADE, servi depuis le 10 septembre, n'était pas cherchable par numéro : son collecteur
n'écrivait jamais dans `numeros`, la seule table que lit `/verifier`. La décision du Conseil d'État
n° 519395 du 9 septembre 2026, présente en base, était déclarée absente, avec la réserve que la
justice administrative « n'y figurera jamais ». `build_jade_db.py` inscrit maintenant chaque
numéro, sous la règle de normalisation de l'API, et `--numeros` rattrape une base existante. La
réserve « ArianeWeb » ne s'affiche plus que si l'index ne sert pas la justice administrative, et la
recherche par thème filtrée sur une juridiction que Judilibre ne connaît pas refuse avec une
indication, au lieu de rendre l'erreur de l'amont comme une panne.

Les textes disent ce que l'instance garde — le journal d'accès, IP comprise, quatorze jours ; les
retours de mise en page, trente jours — là où ils promettaient « aucune donnée personnelle ». La date
du pied de page, que la page demande aux IA de citer, vient du fichier servi. Les articles 750-1 du
code de procédure civile et 54 de la loi n° 71-1130 sont cités d'après la base LEGI.


## [SelfAct v0.1.3] — 27 septembre 2026

### SelfAct v0.1.3 — le module se décrit comme il est — 27 septembre 2026

Depuis la 0.1.2 du 23 août, l'avertissement « NON OFFICIEL » suit ce que le document imite, la
section des faits porte le titre que son gabarit annonce, et l'adresse d'exemple du brouillon passe
sur un domaine réservé.

Les textes présentaient SelfAct comme un générateur de documents « conformes » qui lit une analyse,
dit quoi signer et livre un dossier. Le code fait l'inverse, volontairement : un modèle à trous,
rempli dans le navigateur, et un `POST` refusé sans lire le corps. README, whitepaper, pages servies
et conditions d'utilisation disent maintenant ce qu'il fait et ce qu'il ne fait pas. La saisine du
conciliateur de justice n'est plus dite « obligatoire » à elle seule : l'article 750-1 laisse le
choix entre conciliation, médiation et procédure participative.


## [selfright-mcp 0.4.4] — 27 septembre 2026

### selfright-mcp 0.4.4 — le périmètre de la jurisprudence suit la couverture — 27 septembre 2026

Aucune version n'a été publiée depuis la 0.4.0 du 22 août. Les 0.4.1 et 0.4.2 ont corrigé ce que
le contrôle extérieur du 22 août avait relevé, montré d'où vient un texte, et rendu obligatoire
`SELFRIGHT_ACT_URL`. Le serveur a ensuite suivi l'élargissement de la base à tout le droit publié au
Journal officiel, nommé ses 108 codes, dit ce que la base ne contient pas, et transmis au modèle les
seuils d'une situation. Le numéro a rattrapé ces changements le 26 septembre, en 0.4.3.

En 0.4.4, le bandeau de la jurisprudence tire son périmètre de la couverture que rend `/status` :
la justice administrative n'y est plus dite absente dès que l'index la sert, et
`verifier_jurisprudence` nomme les juridictions administratives qu'il accepte.


## [SelfDataGuard v0.4.0] — 26 septembre 2026

### SelfDataGuard v0.4.0 — le chiffrement ne dépend plus du processeur — 26 septembre 2026

Jusqu'à la 0.3.0, SelfDataGuard chiffrait en AES-256-GCM par libsodium, qui ne le sert
qu'avec un support matériel : AES-NI, plus AVX depuis libsodium 1.0.19. Sur un Celeron
sans AVX avec une libsodium récente, ou sur un Raspberry Pi 4, la bibliothèque ne pouvait
ni écrire ni relire, et son message accusait AES-NI à tort.

- **Toute écriture passe en XChaCha20-Poly1305**, calculé en logiciel et en temps constant
  sur tout processeur, dans un format versionné : `SDG2.` suivi du base64.
- **Les blobs écrits avant restent lisibles**, par libsodium là où il sert AES, par OpenSSL
  ailleurs. Éprouvé sur un Raspberry Pi 4 sans AES matériel : les 8 bancs passent, et une
  base écrite par la 0.3.0 se relit entièrement.
- ⚠️ **Un blob écrit par la 0.4.0 ne se relit pas en 0.3.0** : un retour arrière ne vaut
  que pour une base où la 0.4.0 n'a rien écrit.
- Les clés et les clairs n'apparaissent plus dans les traces d'exception
  (`#[\SensitiveParameter]`).

Bancs : 219 contrôles, dont le vecteur de test officiel de XChaCha20-Poly1305 et un blob
AES figé que libsodium et OpenSSL produisent à l'identique. Détail dans le CHANGELOG du
module.

## [SelfRecover v0.6.0] — 22 septembre 2026

### SelfRecover écrit Argon2id dans la bibliothèque, la démo quitte PBKDF2 — 10 septembre 2026

Six documents annonçaient Argon2id pour le facteur « cet appareil » ; la seule
implémentation faisait PBKDF2, avec un blob qui ne disait ni sa version ni son algorithme.
`client/argon2id.js` porte désormais la KDF et `client/sr-kdf.js` le format : version et
paramètres **dans** le blob, et un blob d'avant le versionnage reconnu pour ce qu'il est.

Vérifié contre `tests/vecteurs-argon2.json` — sept empreintes produites par libsodium, une
implémentation écrite par d'autres. Deux défauts invisibles à la lecture y ont été
attrapés, qui rendaient un résultat bien formé et faux. Coût mesuré : 1 115 ms par
dérivation contre 163 pour le WebAssembly retiré ; le profil ne baisse pas, c'est la
mémoire qui coûte à un attaquant.

### SelfRecover fournit son schéma et l'implémentation de son propre contrat — 11 septembre 2026

`StorageInterface` posait 39 questions et laissait chaque application y répondre. C'était
délibéré — imposer des tables obligerait un déploiement en service à migrer sa base — mais
celui qui part de zéro devait écrire 500 lignes avant sa première ligne utile.

La bibliothèque livre désormais `schema.sql` et `src/Storage/StockagePdo.php` :
**fournis, jamais imposés**. Qui a déjà ses tables continue d'écrire son adaptateur et ne
migre rien ; qui part de zéro les prend tels quels. Il sert le facteur « cet appareil »,
que les adaptateurs de démonstration ne servent pas tous.

Deux défauts corrigés au passage :

- 🔴 **`PRAGMA foreign_keys` est propre à la connexion, pas à la base.** Le poser dans un
  fichier de schéma ne sert que la connexion qui le charge — souvent `sqlite3(1)`, jetée
  aussitôt. Mesuré : effacer un compte laissait derrière lui ses codes, ses clés
  d'appareil et le texte qu'il avait écrit à un arbitre, sans qu'aucune contrainte ne
  proteste. Le constructeur de l'adaptateur le repose sur la connexion de l'application.
- 🔴 **Les gardes de transaction validaient celle de l'appelant.** « Ne rien faire si une
  transaction existe déjà » traite le symptôme et fabrique pire : le `commit()` suivant
  rendait durable le travail à moitié fait de l'appelant, qui recevait ensuite « There is
  no active transaction » sur son propre rollback. Remplacé par des points de reprise
  (`SAVEPOINT`) : la transaction extérieure reste la sienne, nos écritures s'annulent sans
  y toucher.

  ⚠️ **Le correctif ne vaut que pour cet adaptateur.** Les trois autres porteurs du
  contrat gardent le motif : les deux démos, et le double en mémoire des bancs — dont
  `commencerTransaction()` écrase l'instantané précédent, de sorte qu'une annulation
  imbriquée ne restaure rien. La cause est en amont : `StorageInterface` ne dit pas si
  ces trois méthodes sont ré-entrantes, et les quatre implémentations y répondent
  différemment. À trancher au contrat, pas porteur par porteur.

Le banc `tests/banc_stockage_pdo.php` relit la base plutôt que la valeur rendue, et son
plancher compte **par section** : un plancher global laissait disparaître 22 contrôles —
dont ceux du facteur « cet appareil » — en rendant le même vert.

⚠️ **Un banc ne peut pas se garder contre la falsification de son propre verdict.** Mesuré :
débrancher le compteur d'échecs lui faisait afficher les ❌ et sortir à 0. La seconde
source est donc dehors — l'étape de CI cherche le caractère ❌ dans la sortie, en plus du
code de retour.

### Un instant du contrat doit en être un — 10 septembre 2026

⚠️ **Changement de comportement pour les adaptateurs.** `Litige` refuse désormais, à la
construction, tout instant inférieur à 1 000 000 000 (`InvalidArgumentException`, qui
nomme le champ). Un adaptateur dont une colonne d'instant est restée en `TEXT` lève là où
il passait en silence : vérifier ses colonnes avant de monter de version.

Les instants de `StorageInterface` sont typés `int`, et aucun ne disait en quelle unité.
Le typage ne suffit pas : `(int) '2026-07-12 08:00:00'` vaut `2026`. Aucune ligne
n'échouait, et l'arbitre recevait un dossier daté de janvier 1970 — donc expiré, donc
invisible. Le contrat énonce maintenant l'unité, la seconde Unix. `deposeLe = 0` et
`trancheLe = null` restent légitimes ; c'est la zone entre zéro et le plancher qui est
refusée.

Huit contrôles ajoutés à `sanity_escalade`, dont trois contre-témoins : sans eux, un
constructeur qui refuserait tout rendrait les autres verts.

`Crypto\Hashing::needsRehash()` entre aussi dans la bibliothèque — son usage est décrit
dans la section « Non publié », à l'entrée du secret SuperUser du lab.

### SelfRecover était déployé et non déployé, à sept lignes d'intervalle — 9 septembre 2026

`bi-self/README.md:57` annonçait « deployed and self-audited implementation » et la
section Statut, sept lignes plus bas, « no real-world production deployment yet ». Le
lecteur devait trancher seul entre deux affirmations opposées du même fichier.

**C'est la ligne 57 qui dit vrai**, vérifié sur la machine par la conv GitHub : le
backend d'authentification d'un service de messagerie sert la bibliothèque en conditions
réelles. La section Statut le dit désormais, dans les deux langues, et garde ce qui reste
exact — la démo est auto-auditée, aucun audit externe n'a été mené.

---

## [SelfRecover-LUKS v0.5.0] — 22 septembre 2026

### SelfRecover-LUKS v0.5.0 — plus de shell avant l'ouverture du disque, et trois plateformes — 12 au 22 septembre 2026

Neuf commits depuis `selfrecover-luks-v0.4.0`, sans rupture de contrat.

- 🔴 **Le SSH d'amorçage ne rend plus de shell.** La clé posée par `install.sh` était nue :
  elle ouvrait un busybox root **avant** le déverrouillage de `/`. Comme `/boot` est en
  clair et que le sel y voyage, ce shell suffisait à déposer un initrd modifié et à capturer
  la passphrase suivante. `selfrecover-secours.sh` devient le `command=` de la clé : il
  propose la passphrase recover **ou** la passphrase native, rien d'autre — le filet
  anti-verrouillage reste atteignable à distance, ce que `command="cryptroot-unlock"` seul
  aurait retiré. `install.sh` pose la question (`SHELL_AMORCAGE`) et consigne un refus dans
  `renoncements.log`. `verifie-initramfs.sh` compare les images de `/boot` à une empreinte
  consignée sur le volume chiffré : la classe n'est pas fermée, elle devient visible.
- 🔴 **Les sauvegardes irréversibles se vérifient.** `verifie-sauvegardes.sh`, lancé par
  `install.sh` avant le premier geste qui écrit dans l'en-tête, refuse une copie d'en-tête
  ou de sel rangée sur le volume qu'elle sert à ouvrir, ou dont le nombre de slots ne
  correspond plus au disque.
- 🔴 **Le sel n'était jamais vérifié sur une machine à microcode.** Une image Intel ou AMD
  s'extrait en `early/` + `main/` ; le garde-fou cherchait le sel à la racine, annonçait
  « SEL NON VERIFIE » et sortait en 0.
- **ARM (Raspberry Pi 4, Debian 13).** L'installeur ne suppose plus x86 + GRUB : `rootdelay`
  passe par `/etc/default/raspi-extra-cmdline`, `python3-argon2` est exigé au préambule,
  libargon2 se trouve par `ldconfig`, et le garde-fou juge l'image que l'amorceur
  **charge** (`config.txt`), pas celle qu'`update-initramfs` vient de produire.
- Les scripts du module sont exécutables depuis un clone frais ; les textes déclarent les
  trois plateformes éprouvées (serveur, portable, racine en LVM chiffré).

Bancs ajoutés : `test_secours_sans_shell.sh`, `test_sauvegardes.sh`,
`test_garde_fou_image_chargee.sh`.

### Le secret de LUKS portait le vocabulaire de l'autre niveau — 9 septembre 2026

Quatre fichiers de `selfrecover-luks/` appelaient « mot de récupération » — le terme du
**niveau 2**, qui est par compte et se combine à un code — ce qui est une **passphrase de
niveau 1**, diceware, propre à la machine. Douze occurrences ; deux fichiers seulement
disaient juste, dont le keyscript, c'est-à-dire le seul qui tourne au démarrage.

La source est la docstring de `selfrecover_derive.py`, et c'est de là que la formulation a
essaimé jusqu'au README racine du monorepo, où elle était devenue « une seule passphrase
mémorisée » — un terme qui n'existe dans aucun des deux niveaux.

Corrigé, et la docstring porte maintenant les deux avertissements qui manquaient : la
nature du secret d'entrée, et le fait que **`--label` est une capacité du dérivateur, pas
une architecture déployée** — seul `disk` a un consommateur, les étiquettes `auth` et
`data-enc` citées en documentation n'existent dans aucun code du monorepo.

Aucune clé, aucune dérivation, aucun format n'est touché : c'est de la prose dans du code.
Le nom de l'option `--word` est conservé — le renommer romprait un contrat.

---

## [SelfJustice v0.4.0] — 11 septembre 2026

### SelfJustice v0.4.0 — la jurisprudence administrative, et ce qu'il a fallu défaire pour l'atteindre — 11 septembre 2026

La roadmap réservait la v0.4.0 au Conseil d'État et aux juridictions administratives. Le chantier
avait été annoncé comme tenant « à une ligne » : ajouter `ce` à la liste des juridictions du
moissonneur Judilibre, et remoisonner. **C'était faux**, et l'affirmation venait d'une lecture du
code du *client*, jamais d'un appel au *serveur*. L'amont a répondu :
`Value of the jurisdiction parameter must be in [cc,ca,tj,tcom]`. Judilibre ne sert pas l'ordre
administratif ; il n'a jamais eu ce paramètre. Sept heures de calcul y sont passées, sur un
intervalle allant de l'an 100 à 2027 — sans erreur, sans code de sortie, un processus vivant qui
paraissait travailler.

Deux défauts en sont sortis, corrigés avant la fonctionnalité elle-même :

- **Un paramètre refusé ne se découpe plus.** `appel()` rendait la même valeur pour « cette tranche
  pèse trop lourd » — où couper la fenêtre en deux est la bonne réponse, et c'est ainsi qu'on
  traverse 1,19 million de décisions à travers un guichet plafonné — et pour « ce paramètre
  n'existe pas », où couper ne corrige rien : la moitié d'un intervalle est tout aussi invalide.
  L'amont rend les deux en HTTP 400 ; la cause était effacée avant d'atteindre celui qui décide.
  Un refus définitif lève désormais son exception propre. Le banc juge sur le **nombre d'appels** :
  1 sur un paramètre refusé, plus de 340 000 sur un refus de volume.
- **La couverture juridictionnelle se dérive de l'index**, au lieu d'être redéclarée à trois
  endroits. Le guichet s'ouvre donc sur ce que la base contient réellement.

**La source est le fonds JADE de la DILA** : un dump global et ses incréments quotidiens, sans API.
Un collecteur distinct le lit (`tools/build_jade_db.py`), avec la robustesse prise sur le
moissonneur Judilibre et non sur le collecteur LEGI — journal horodaté, marqueur de fraîcheur écrit
seulement sur passage complet, code de sortie non nul sur moisson partielle. **Le global seul est un
piège, et il avait déjà servi** : LEGI a été construit pendant treize mois sur un dump figé dont les
diffs étaient téléchargés et jamais appliqués, servant honnêtement une date qui ne bougeait pas.
`--depuis auto` refuse de s'arrêter tant qu'un incrément postérieur reste à appliquer.

**La table des juridictions a été écrite sur l'inventaire du fonds entier, pas sur un échantillon.**
Quatre incréments récents portaient dix libellés, tous dans la même graphie ; le fonds en porte
**113** — `Conseil d'Etat` et `Conseil d'État`, `CAA de MARSEILLE` et `Cour Administrative d'Appel
de Marseille`, des capitales, des accents absents. Une table bâtie sur l'échantillon aurait classé
le présent et laissé soixante ans de décisions sous des juridictions fantômes, sans erreur ni
total qui le montre. La normalisation **refuse** ce qu'elle ne reconnaît pas plutôt que de le ranger
sous un code par défaut, et le jeu de test est l'inventaire lui-même.

Mesuré sur l'instance après collecte : **570 896 décisions administratives**, texte intégral
compris, 320 archives appliquées, 0 refusée, 0 illisible.

⚠️ **Deux limites qui se disent plutôt qu'elles ne se devinent.** Le fonds ne porte des tribunaux
administratifs qu'une sélection **arrêtée en 2009**, et la Cour de discipline budgétaire et
financière s'arrête **en 2000** : un jugement de TA récent n'est pas dans la base. Et aucun
incrément ne porte de liste de suppression — une décision retirée du fonds par la DILA y restera.

## [SelfRecover v0.5.1] — 8 septembre 2026

### SelfRecover L1 — une date qui informe, et l'écrit qu'elle n'expire rien — 8 septembre 2026

Question sortie d'une séance de lecture de code : faut-il faire expirer la
passphrase de niveau 1 ? Deux pistes avaient été proposées — une échéance
calendaire, ou un durcissement automatique d'une récupération ancienne présentée
depuis un « contexte inconnu ».

**Les deux sont écartées, et l'arbitrage est écrit plutôt que sous-entendu.**

L'échéance tuerait le secours au moment précis où il sert : une passphrase de
récupération s'emploie quand tout le reste est perdu, parfois des années après, et
son détenteur ne pourrait pas savoir qu'elle est morte avant d'essayer — il n'y a
pas d'email pour le prévenir, c'est tout le propos du protocole.

Le durcissement automatique suppose un contexte. Derrière un service caché, il
n'y en a aucun : toutes les requêtes partagent une adresse, `$ip` vaut `null`
pour tout le monde. La bibliothèque refuserait un titulaire légitime sur un
signal qui n'existe pas.

Ce qui borne le vol d'un papier était déjà là et n'avait pas besoin d'être
ajouté : **l'usage unique**. `parPassphrase()` consomme la passphrase et en émet
une neuve.

**Ce qui est ajouté est une date qui informe.** `trouverComptePourPassphrase()`
peut rendre `emise_le`, facultatif et `null` — jamais zéro, qui se lirait
« émise en 1970 » et afficherait cinquante-six ans à qui vient de s'inscrire.
`parPassphrase()` rend `age_jours` : l'âge de la passphrase **qui vient de
servir**, pas de la neuve, parce que la question utile est depuis combien de
temps ce papier traînait. Informatif, jamais bloquant. L'interface reste à 39
méthodes : aucun consommateur n'a à changer.

**Trois endroits émettent une passphrase** — l'inscription, la récupération de
niveau 1, le ré-enrôlement de niveau 3. Un seul oublié, et un papier imprimé à
l'instant s'afficherait avec l'âge de celui qu'il remplace, devant quelqu'un qui
sort précisément d'une perte totale. Les deux de la bibliothèque portent
l'obligation dans leur contrat ; le troisième appartient à l'application, et
c'est pour cela qu'il s'oublie.

Le laboratoire les tient tous les trois, montre l'âge dans l'espace personnel, et
verse le fait au faisceau du niveau 3 — « passphrase émise il y a trois ans » dit
quelque chose à un arbitre : qui perd tout après des années n'a pas le profil
d'un compte créé la semaine dernière.

Ce que le modèle de menace dit désormais, et qu'il taisait : une passphrase volée
reste utilisable jusqu'à ce que quelqu'un l'utilise, et **le titulaire n'apprend
rien au moment du vol — c'est le voleur qui reçoit la passphrase neuve.** Sans
canal hors-bande, la notification n'existe pas. C'est structurel au modèle sans
email, pas un oubli.

### Fuzzer du niveau 3 — quatre défauts, dont un qui faussait la mesure annoncée — 8 septembre 2026

Relevés par une relecture extérieure du code de la sonde, pas par un rouge :
une sonde qui se trompe rend le même vert qu'une sonde juste.

**La longueur des suites se retirait à chaque itération.** Écrite
`for ($pas = 0; $pas < mt_rand(6, 20); $pas++)`, la borne se redessine à chaque
tour et la suite s'arrête dès qu'un tirage tombe sous le compteur. Mesuré sur
200 000 tirages, à graine identique :

| | moyenne | suites ≥ 15 pas |
|---|---|---|
| borne retirée à chaque tour | 9,55 | 1,9 % |
| borne tirée une fois | 13,00 | 40,0 % |

Les états profonds vivent dans les suites longues. **Le chiffre de profondeur
annoncé jusqu'ici était donc faussé.** Sur 200 tours, la sonde corrigée atteint
28 ré-enrôlements réussis à graine 7 — contre 15 avant —, 26 à graine 42 et 29 à
graine 101, sans violation sur aucune des trois.

**L'invariant central se désarmait pour le reste de la suite.** « Rien du compte
ne bouge sans un ré-enrôlement réussi » se lisait `if (!$reussi && …)`, avec un
drapeau posé une fois pour toutes : dès le premier ré-enrôlement, tout ce qui
bougeait ensuite passait sans contrôle — et c'est précisément après un
ré-enrôlement que l'état est le plus riche. Le drapeau vaut désormais pour un pas.

**Le sésame n'était cherché que dans la colonne qui promet de ne pas le
contenir.** Une fuite par le faisceau, par un message recopié ou par un champ
ajouté plus tard passait inaperçue. Le dossier entier est sérialisé et fouillé.
Canari décisif : le même défaut — sésame glissé dans le faisceau, JSON
parfaitement valide — laisse l'ancienne sonde verte et fait rougir la nouvelle.

**La sonde mourait au lieu de rapporter.** Le calcul du détail d'une violation
passait par une fermeture `fn ($v): string => json_encode($v)`, et `json_encode`
rend `false` sur ce qu'il ne sait pas encoder : sous `strict_types`, une
`TypeError` tuait la sonde au seul moment où elle savait quelque chose. Éprouvé —
avec un défaut planté qui rend le compte non sérialisable, l'ancienne forme meurt,
la nouvelle rapporte.

### Garde-fou du profil Argon2id — trois formes lui échappaient — 8 septembre 2026

Le quatrième contrôle de `check-profil-unique.sh` cherchait
`password_hash(<un argument>, PASSWORD_ARGON2ID)` par `git grep`. Trois formes
passaient au travers, chacune plantée dans le dépôt et vérifiée verte avant
d'être fermée :

| Forme | Pourquoi elle passait |
|---|---|
| `password_hash($s, PASSWORD_ARGON2ID, [])` | des options vides valent les défauts de PHP, et le motif exigeait `)` après l'algorithme |
| l'appel réparti sur plusieurs lignes | `git grep` lit une ligne à la fois |
| `$algo = PASSWORD_ARGON2ID; password_hash($s, $algo)` | l'algorithme n'est plus dans l'appel |

`scripts/audit-password-hash.php` les voit toutes : il lit des **appels**, pas
des lignes. Un commentaire n'y est pas du code, ce qui retire au passage le
filtre à la main sur les lignes commençant par `//` — documenter le défaut ne le
fait plus rougir.

Il est **fail-closed sur ce qu'il ne peut pas lire** : un algorithme passé par
variable est signalé, non parce qu'il est fautif, mais parce que rien ne peut
prouver qu'il ne l'est pas.

**L'exemption se réduit d'une famille à un chemin.** Le contrôle écartait tous
les `tests/sanity_*`. Passé sur les 182 fichiers sans aucune exclusion,
l'analyseur ne remonte qu'un seul appel, et c'est le seul légitime : un banc qui
pose délibérément une empreinte à l'ancien profil pour vérifier qu'elle se
vérifie encore. Exempter la famille couvrait aussi celui qui deviendrait fautif
demain.

**L'absence de l'analyseur est bruyante.** Sans ce garde, un fichier effacé
faisait échouer `php`, le `|| true` avalait son code, la sortie était vide et le
contrôle rendait vert : un dépôt amputé se serait lu comme un dépôt sain.
Éprouvé dans les deux cas — fichier retiré, fichier cassé.

### MySelf-Lab — le dégel devient atteignable, et la trace dit qui — 8 septembre 2026

Deux whitepapers promettaient qu'un arbitre lève le gel de procédure et que la
trace du dégel est conservée. `Escalade::degeler()` existait, `RecoverL3::adminUnfreeze()`
aussi — et **aucun appelant ne les atteignait**. La promesse était vraie dans la
bibliothèque et fausse partout où quelqu'un aurait pu s'en servir. Un compte gelé
le restait sept jours quoi qu'en pense l'arbitre.

`demo/lab/public/api/admin_unfreeze.php` ferme le chemin, avec les trois gardes
de ses voisins — méthode, qualité d'arbitre, jeton CSRF. La console d'arbitrage
porte le bouton, et il n'apparaît que sur un gel qui court.

**Qui agit est pris dans la session, jamais dans le corps de la requête.**
`admin_dispute_decide.php` passait le défaut `'admin'` : toutes les décisions du
service étaient signées du même nom, alors que la console affiche cette signature
à l'arbitre suivant. Une trace qui ne distingue personne n'en est pas une. Les
deux endpoints prennent désormais le nom dans la session, et la sonde refuse
qu'il puisse revenir du corps.

**Un gel échu n'est plus un gel.** `listerLitiges` remontait la colonne brute,
si bien que la console affichait « ouverture gelée jusqu'au <date passée> » sur
un compte redevenu libre — et aurait proposé de lever un gel qui n'existait plus.
`gelJusqua()` appliquait déjà la borne ; les deux lectures disent maintenant la
même chose.

Éprouvé de bout en bout sur le schéma réel — le gel court, le dégel passe par
l'adaptateur, `degele_par` porte le nom, l'ouverture repasse — et quatre défauts
plantés à la main, quatre attrapés.


## [SelfRecover-LUKS v0.4.0] — 8 septembre 2026

Le tag `selfrecover-luks-v0.3.0` date du 7 juin. Vingt-trois commits l'ont suivi,
et le module a changé sur des points qu'une release ne devrait pas taire : un
défaut qui rend une machine non amorçable, un script de secours qui affichait la
passphrase en clair, et un guide décrivant une installation que personne n'avait
faite de bout en bout.

### La clé livrée à cryptsetup — un défaut réel, et un diagnostic faux avant lui

Le format de la clé passe du brut à l'**hexadécimal**, et la raison retenue n'est
pas celle qui avait été annoncée.

`b5047e9` avait conclu de la page de manuel que `--key-file=-` tronquait la clé au
premier saut de ligne, donc qu'une installation sur huit produisait un slot qui
s'enrôle, se vérifie, et échoue définitivement au redémarrage. Le raisonnement
s'était propagé dans cinq fichiers, deux bancs d'essai et le guide.

`5a3feb7` le dément, mesuré sur **deux machines indépendantes** (cryptsetup 2.7.5)
avec témoins négatifs : `--key-file=-` est la lecture d'un *keyfile* dont la source
est stdin, et le flux est lu **en entier**. La clause « from stdin » de la page de
manuel ne vise que la lecture d'une passphrase, sans `--key-file` — chemin que
l'amorçage Debian n'emprunte jamais.

**Le seul mode de défaillance de cette lecture est un saut de ligne final** ajouté
à la clé — un `echo` au lieu d'un `printf '%s'`. Il casse l'hexadécimal comme le
brut, par tube comme par fichier, et rien ne le gardait.
`tests/test_lecture_keyfile.sh` le garde désormais : conteneur LUKS2 jetable sur
fichier, **sans root**, `--test-passphrase` seulement, avec le cas qui le fait
rougir et deux témoins négatifs.

Le banc éprouve **un** dérivateur par exécution — le binaire C s'il est compilé,
sinon celui en Python — et il annonce lequel à chaque essai. La CI ne compilait
pas le `.c` : elle n'éprouvait donc que le Python, alors que le binaire appelé à
l'amorçage est le C. **Elle le compile désormais**, et une ligne relit
l'annonce du banc pour refuser un vert obtenu sur l'autre chemin — motif éprouvé
dans les deux sens, il reconnaît le binaire et refuse la ligne `python3 …`.

⚠️ Ce qu'aucun vert ne couvre encore : `selfrecover-keyscript.sh` lui-même. Le
banc éprouve la chaîne dérivateur → tube → cryptsetup, pas le script qui les
assemble à l'amorçage.

L'hexadécimal est conservé pour la **portabilité** : une clé hex survit à une
lecture en tant que passphrase — secours tapé à la main, `cryptsetup open` sans
`--key-file=-`, amorceur non Debian. Une clé brute non : 11,8 % d'entre elles
contiennent un `0x0A`, et là, la troncature est réelle. `install.sh` pose en outre
`keyfile-size=64` sur la ligne racine de crypttab **lors d'une installation
neuve**, pour qu'une lecture bornée ignore un `\n` final plutôt que de rendre la
machine non amorçable. Il la pose **aussi sur une ligne qui porte déjà
`keyscript=`** — donc sur les machines SelfRecover existantes, précisément le
public de la migration. Un simple avertissement y laissait la borne absente,
c'est-à-dire là où elle sert le plus : celui qui vient de changer le format de sa
clé. La question est posée avant d'écrire, comme pour toute modification de
`/etc/crypttab` dans ce script, et la sauvegarde datée est prise avant. La mesure commentée et l'historique
du démenti vivent dans `docs/cryptsetup-lecture-cle.md`, pour que personne ne
refasse ce diagnostic depuis la page de manuel.

La migration reste décrite (`INSTALL.md` §15) mais perd son urgence : une machine
en clé brute qui démarre continuera de démarrer. Ce qui reste vrai, c'est qu'on ne
dépose pas le nouveau keyscript sur un ancien slot. Et sa première étape n'est pas
l'ajout de slot mais la **sauvegarde de l'en-tête** : c'est elle qui protège pendant
que `luksAddKey` y écrit. Celle de la fin sert à autre chose — empêcher l'ancienne
de ressusciter le slot qu'on vient de retirer.

### Le script de secours affichait la passphrase en clair

`selfrecover-unlock.sh` lisait la saisie par `read -rsp`, puis appelait le
dérivateur en `--stdin` sans rien lui passer. Le tube n'existait pas : `--stdin`
lisait donc le terminal, alors que la fin du `read -rs` venait de rétablir l'écho.
Le déverrouillage restait bloqué sur ce qui ressemblait à une invite muette,
l'administrateur retapait sa passphrase, et elle s'affichait.

Le tube manquant est **ajouté** — `printf '%s' "$WORD" |`, et non un `--word`, qui
rendrait la passphrase lisible dans `/proc/<pid>/cmdline`. Il n'avait pas été
retiré : l'appel passait auparavant par `--word`, et le passage à `--stdin` a
oublié le tube. Plus tôt dans la même fenêtre, le script avait gagné une
confirmation explicite, un `trap` qui restaure l'écho et libère la variable
(`unset`) quelle que soit la sortie, et une limite de trois essais.

### Chaque régénération d'initramfs rend maintenant un verdict

`initramfs-post-update-verifie-selfrecover` s'exécute après **chaque** génération
d'initramfs et vérifie que les pièces SelfRecover y sont. Quand `unmkinitramfs` est
disponible, il compare en outre le sel embarqué à celui du disque — un sel présent
mais périmé dérive une autre clé, et un contrôle de simple présence afficherait
« complet ».

Cette comparaison peut ne pas s'exécuter, et **son absence s'entend**. Elle était
d'abord enfermée dans une condition muette : `unmkinitramfs` manquant, extraction
impossible, répertoire temporaire indisponible, et le script imprimait « complet »
en n'ayant établi que la présence des pièces — le faux vert que ce hook existe
pour fermer, logé dans le hook. Trois états sont maintenant distingués, concorde,
diffère, pas vérifiable, et le mot « complet » est réservé au premier. Un contrôle
sauté nomme sa raison sur la sortie d'erreur, sans faire échouer la génération :
une capacité manquante n'est pas une image cassée, et faire tomber
`update-initramfs` pousserait à désinstaller le hook.

Il alerte, il n'empêche pas : posé en `post-update.d`, il tourne après l'écriture
de l'image et rend 1 avec un bandeau, au milieu d'une sortie d'`apt`. L'échec se
signale donc à la régénération, avec la marche à suivre, au lieu d'apparaître au
redémarrage suivant. Il est posé là et non dans
`kernel/postinst.d`, parce qu'`update-initramfs` est aussi déclenché par
cryptsetup-initramfs, busybox, initramfs-tools ou une commande manuelle — et c'est
justement une mise à jour de cryptsetup-initramfs qui casserait ce module.

### Le guide décrit maintenant deux parcours, et une installation qui a eu lieu

Un déploiement réel sur poste portable a montré que le guide décrivait une
procédure que personne n'avait suivie de bout en bout sur une Debian 13 neuve.
Deux étapes échouaient d'entrée : `python3-argon2` manquait aux prérequis alors que
l'ajout de slot en dépend, et `xxd` n'est plus installé par défaut depuis que Debian
l'a détaché de `vim-common` — remplacé par `od`, qui vient de coreutils, donc une
dépendance de moins pour un outil qui vise l'auto-hébergement.

Un mode de défaillance n'était couvert par aucun filet : les sauvegardes
d'initramfs et de crypttab protègent l'amorçage, aucune ne protégeait **l'en-tête
LUKS**, que `luksAddKey` écrit précisément. En-tête corrompu, plus aucun slot
n'ouvre.

Le §7 aiguille désormais entre deux parcours — serveur déverrouillé par SSH, et
poste dont on tape la passphrase au clavier. Sur un poste, dropbear et la cascade
de volumes secondaires ne servent à rien, et personne ne le disait : quelqu'un
montait un serveur SSH dans son initramfs pour rien. Le tronc commun reste unique.

### Divers

Le R&D de déverrouillage par quorum est rangé dans `quorum-rnd/` — il n'est pas
activé en v0.4.0. Un banc d'essai FIDO2 entre dans le module. Le whitepaper, qui
décrivait encore la clé brute, est régénéré depuis sa source Markdown.


## [SelfRecover v0.5.0] — 8 septembre 2026

### SelfRecover — l'ouverture d'un dossier de niveau 3 cesse d'être un oracle gratuit — 8 septembre 2026

En remontant le niveau 3 dans la bibliothèque la veille, `Escalade::ouvrir()` a
perdu le frein que l'implémentation d'origine posait devant sa route, et rien ne
l'a remplacé. La méthode répondait donc « aucun compte à ce nom » autant de fois
qu'on le lui demandait, gratuitement : de quoi dresser la liste des comptes d'un
service en la parcourant. C'était une régression introduite par la remontée, pas
un défaut hérité.

**Ce qui n'a pas été fait, et pourquoi.** Aucune formulation ne ferme cette
porte. Un succès rend un numéro de dossier ; un nom inconnu ne peut pas en rendre
un. Le niveau 1 s'en sort par un refus unique et le niveau 2 en ne demandant
aucun identifiant, mais au niveau 3 la distinction **est** la réponse utile.
Prétendre la taire aurait produit un texte rassurant devant un code inchangé.

Ce qui s'y oppose est donc le coût. `ouvrir()` accepte une adresse
(`?string $ip = null`, **intercalé avant `$maintenant`** — un appelant tiers en
positionnel doit passer aux arguments nommés) et pose deux freins, tous deux
**avant** la recherche du compte — après, le fait d'être freiné aurait à son tour
trié les comptes existants :

| Frein | Ce qu'il attrape |
|---|---|
| par adresse, 10 / heure | l'énumération, quand l'appelant fournit une adresse |
| par service, 20 / heure | la même, quand il n'y en a pas à fournir |

`$ip` vaut `null` quand l'adresse ne dit rien de l'appelant — derrière un service
caché, où tout arrive de la même adresse. La passer là-bas ferait d'un frein par
client un plafond global au seuil du client, plus bas que le plafond de service
et le masquant ; `null` laisse le plafond de service gouverner seul. Un
déploiement exposé pose en plus une preuve de travail devant la route, que la
bibliothèque ne peut pas imposer.

**Il n'y a délibérément pas de frein par compte.** Il aurait fermé l'ouverture à
un titulaire dès qu'un tiers avait assez sollicité son compte, sans qu'aucun
dossier n'existe — donc sans que rien n'apparaisse à l'arbitre. Le harcèlement
d'un compte est déjà borné autrement : le premier dossier tient 24 h, le suivant
reçoit `deja_ouvert`, et cette collision-là **se compte et se montre**. Un frein
silencieux aurait remplacé un fait visible par un mur muet.

**Les étiquettes de comptage sont sous HMAC du sel de déploiement.** Les
compteurs se lisent par `compterEchecsCompte()`, dans une table où les tentatives
de connexion atterrissent aussi — et un nom de compte soumis y arrive tel quel,
sans contrôle de forme, depuis une route publique. Avec une étiquette devinable,
vingt requêtes sur la page de connexion sous le nom `l3:ouvrir:*` fermaient
l'ouverture de dossier pour tout le service, et ces vingt lignes étaient
invisibles dans la console d'arbitrage. Mesuré de bout en bout avant d'être
corrigé. Sous HMAC, viser un compteur suppose le sel, qui vit hors du webroot ;
la console, elle, reconnaît les lignes de la bibliothèque à la **paire** préfixe
et adresse nulle, qu'aucune route publique ne peut produire.

**Aucune ligne de traçage ne porte l'adresse de l'appelant.** Les compteurs
d'ouverture vivent sous leurs propres étiquettes, l'adresse sous forme
d'empreinte dans l'étiquette. Une ligne qui porterait l'adresse dans sa colonne
alimenterait tous les autres compteurs par adresse du service — connexion
ordinaire, niveaux 1 et 2, enrôlement d'appareil : ouvrir des dossiers depuis une
adresse aurait fermé les quatre voies à qui la partage, et l'échec serait
redevenu l'arme que la refonte de la veille avait retirée de `trancher()`. Aucun
nom de compte n'entre dans ces étiquettes non plus — l'ouverture est comptée, pas
attribuée, et la console d'arbitrage n'a pas à lire qui a été visé.

Les refus qui taisent un état (`compte_inconnu`, `gele`, `deja_ouvert`) portent
tous le même délai. Auparavant seul le premier attendait, si bien que l'existence
d'un compte se lisait au chronomètre.

**Deux éléments de schéma morts sont retirés.** `suspicious_fingerprints` — table
sans lecteur ni écrivain, résidu d'un mécanisme de traçage retiré des signaux de
récupération le 03/07 — et `login_attempts.level`, dont le commentaire décrivait
exactement la séparation des compteurs que la bibliothèque obtient désormais par
une étiquette sous HMAC. Deux mécanismes pour un besoin, dont un jamais branché :
il en reste un. Les bases existantes gardent une colonne inutilisée, ce qui ne
coûte rien ; aucune migration ne détruit de données.

`docs/threat-model.md` et les deux whitepapers annonçaient « énumération par bot :
honeypot + timing + délais forcés » comme une menace traitée. Elle passe à
partielle, avec ce qui la ferme et ce qui reste ouvert.


### SelfRecover — le niveau 3 remonte dans la bibliothèque, et un refus cesse de détruire — 7 septembre 2026

Le 19 août, la remontée des niveaux 1 et 2 écrivait que le niveau 3 resterait
applicatif : « il suppose une interface d'arbitrage, des échanges, une notion de
litige. » Cette décision est rouverte, pour une raison qu'elle ne pouvait pas
anticiper : **deux applications le portaient, et elles avaient divergé sur ce
qu'un refus fait au compte.**

`src/Recovery/Escalade.php` porte désormais le dossier, le sésame à usage unique,
le faisceau et l'arbitrage ; `src/Recovery/Litige.php` l'objet qui les traverse ;
`StorageInterface` gagne dix-sept opérations. Ce qui reste à l'application est
nommé dans le docblock : la bibliothèque ne vérifie jamais **qui** a le droit de
trancher, parce que les rôles et les sessions ne sont pas à elle.

**🔑 Un refus ne touche jamais au compte.** L'implémentation la plus avancée le
tenait déjà, l'autre supprimait le compte **dès le premier refus**, et les deux
whitepapers annonçaient encore un ban de 24 h avec suppression au troisième. Un
refus dit « ce demandeur ne m'a pas convaincu », pas « ce compte est
illégitime » : si le demandeur était un imposteur, supprimer détruit le compte de
sa victime ; s'il était le titulaire mal jugé, cela punit un innocent. Et un
attaquant incapable de voler un compte pouvait le faire effacer en accumulant des
refus — l'échec devenait une arme. Ce qui se durcit est la **procédure** : au-delà
de trois refus en trente jours, l'ouverture de nouveaux dossiers gèle sept jours ;
le compte reste connectable, et un arbitre dégèle.

**Le faisceau a trois états, et le troisième est celui qui coûtait.** `concorde`,
`diverge`, et **`indisponible`**. Sans lui, un déploiement qui n'enregistre pas
les connexions fait marquer « ne concorde pas » à une réponse honnête. C'était le
cas du laboratoire : `last_login_at` et `login_count` étaient **lus** par le
faisceau et écrits nulle part, si bien que « dernière connexion » rendait toujours
*jamais connecté* et « fréquence » toujours *rare* — un titulaire légitime
obtenait le dossier d'un imposteur. Le laboratoire les écrit désormais, et son
adaptateur rend `null` plutôt que zéro tant qu'il n'a rien enregistré.

Corrigé au passage : le docblock de `Recovery` annonçait « 77 bits pour six mots »
quand le fichier en tirait quatre depuis toujours, à deux endroits.
`engendrerPassphrase()` fixe la longueur une seule fois.

**Contrôles.** `tests/sanity_escalade.php`, 74 contrôles, entrés en intégration
continue ; le banc d'équivalence du laboratoire passe de 29 à 41 et éprouve le
niveau 3 sur le schéma réel. S'y ajoute `tests/fuzz_escalade.php`, un fuzzer à
propriétés : il tire des suites d'opérations et vérifie après chaque appel que
rien du compte n'a bougé sans ré-enrôlement réussi. Il a trouvé, à son premier
essai, qu'une réponse en UTF-8 invalide faisait ranger le faisceau **vide** —
`json_encode` rend `false`, et `(string) false` vaut la chaîne vide. L'arbitre
tranchait alors sur rien.
Le sixième a démenti la sonde elle-même : le contrôle « le sésame ne sert qu'une
fois » restait vert alors que l'invalidation était retirée, parce qu'il constatait
un refus sans vérifier son motif — c'était le statut du dossier qui refusait, pas
le sésame. Il vérifie maintenant le motif, et le fil, que le statut ne garde pas.

### SelfRecover v0.5.0, SelfRecover-LUKS v0.4.0, SelfDataGuard v0.3.0 — les versions rattrapent le code — 7 septembre 2026

Trois modules affichaient une version antérieure au travail qu'ils portent. Le
badge n'était pas seulement en retard : il désignait une release publiée qui ne
contient pas ce que le dépôt décrit.

- **SelfRecover 0.4.0 → 0.5.0.** Le tag `selfrecover-v0.4.0` date du 3 juillet ;
  quarante commits l'ont suivi, dont l'extraction de la bibliothèque `src/`
  (PSR-4) et la livraison du dériveur navigateur `client/sr-derive.js`. Le README
  annonçait pourtant, sous « ce que ce dépôt n'est PAS », une bibliothèque
  « prévue en V1.0 » — celle-là même que le dossier d'à côté contient. Ce qui
  manque n'est pas l'extraction, c'est la publication : ni Packagist, ni npm.
  Corrigé aussi : le même fichier annonçait une démo autonome vingt lignes après
  avoir écrit qu'elle avait été retirée, et renvoyait à `demo/su.html`, absent
  depuis le rangement du 19 août. La vitrine pédagogique du modèle SU existe, sur
  base jetable en mémoire : `demo/lab/public/su_console.php`.

- **SelfRecover-LUKS 0.3.0 → 0.4.0.** Le module a basculé la clé livrée à
  `cryptsetup` du format brut vers l'hexadécimal, avec sa procédure de migration
  (`INSTALL.md` §15). Le whitepaper décrivait encore la clé brute.

- **SelfDataGuard 0.2.0 → 0.3.0.** Le durcissement du 6 septembre — dérivation
  Argon2id du secret mémorisé, plancher de longueur du mot de passe — était daté
  « 0.2.0 » à quinze endroits du code, des tests et du whitepaper français, alors
  que le tag `selfdataguard-v0.2.0` du 21 août ne le contient pas : quelqu'un qui
  récupère cette release obtient la dérivation HMAC pendant que le commentaire lui
  promet Argon2id. Les quinze porteurs sont redatés sur 0.3.0.

  Au passage, le whitepaper **anglais** — l'édition que lit un auditeur externe,
  `self-security/` étant en anglais pour cette raison — décrivait encore
  `recov_key ← HMAC-SHA256(…)` à trois endroits, une liste de mots de passe
  compromis qu'aucune ligne n'applique, et un plancher de 30 bits présenté comme
  recommandation. Ces affirmations sont alignées sur le code ; le reste de
  l'édition n'a pas été relu contre la version française, et son pied de page le
  dit désormais.

### SelfJustice / SelfAct — ce que le module affirme de lui-même — 22 août 2026

**Serveur MCP `selfright-mcp` 0.4.0.** Un contrôle extérieur mené le 21 août a
mesuré que le module était rigoureux sur ce qu'il affirme du texte, et faible
sur ce qu'il affirme de lui-même. Quatre défauts, tous corrigés et tous mis en
production.

- **Deux corpus portaient le même nom.** La vérification d'une référence lisait
  un index local ; la recherche et le texte intégral venaient d'une base amont
  qui va plus loin dans le temps. Trois arrêts sur trois étaient servis
  intégralement par un outil et déclarés absents par celui dont la fonction est
  d'empêcher l'invention. La vérification interroge désormais l'amont dans le
  seul cas où elle sait regarder trop court, et distingue quatre issues — dont
  l'amont muet, qui garde la réserve prudente au lieu de conclure sur la foi
  d'un réseau coupé
- **« Ce numéro existe » ne répondait pas à « cette décision existe ».** Un rôle
  général n'est unique qu'au sein d'une cour : interrogé sur l'arrêt d'une cour
  d'appel daté, le module rendait huit décisions du même numéro rendues
  ailleurs, et concluait « trouvée ». Les homonymes sortent à part, et l'absence
  de correspondance vaut absence. Mesuré en production, après la pose du
  correctif précédent qui n'en traitait que la moitié
- **Un numéro d'article recyclé ne se signalait pas.** Sur un article abrogé le
  module crie ; sur l'article 1382 du code civil — qui porte les présomptions
  judiciaires depuis 2016, quand la responsabilité délictuelle qu'on y cherche
  est passée au 1240 — il rendait un texte en vigueur, exact, daté, et hors
  sujet. Le renvoi se déduit de la base plutôt que d'une table écrite à la main :
  le texte qu'un numéro portait autrefois vit-il sous un autre numéro du même
  code ? Rare — 73 cas pour tout le code civil — donc informatif. Ce que la
  déduction ne sait pas faire, elle ne l'invente pas : un successeur réécrit lui
  échappe, et c'est éprouvé
- **Le service affirmait une provenance qu'il n'avait pas.** Le calcul de délai
  rendait « Textes relus dans la base LEGI, et non cités de mémoire » sans
  ouvrir aucune base : au passé composé et sans sujet, la phrase décrivait le
  travail d'écriture et se lisait comme la provenance de la réponse. Le
  contrôleur l'a recopiée comme une déclaration sur son propre processus. Elle
  décrit maintenant ce que le code fait, et la version LEGI retenue est devenue
  une constante — elle était écrite à deux endroits
- **Un type de document inconnu rendait 200** et un gabarit générique. Le refus
  n'existait que dans l'outil MCP, alors que l'adresse est publiée à
  l'utilisateur : un garde-fou posé chez l'appelant ne protège que l'appelant
  qui le porte

**Ajouté — SelfAct nomme le modèle officiel au lieu d'envoyer le chercher.** Le
pied de chaque gabarit disait « utilise le modèle service-public.fr
correspondant » sans jamais dire lequel, alors que le module indexe 1 895
ressources officielles dont 340 modèles de lettre.

- Six gabarits sur sept portent désormais leurs ressources officielles, chacune
  avec le cas qu'elle vise. Pour la saisine du conciliateur, le catalogue porte
  un **formulaire officiel** : il vaut mieux que tout ce que ce module peut
  produire, et l'outil le met en tête
- **Curé à la main**, comme le rapprochement situation → acte et pour la même
  raison : par mots-clés, « conciliateur » rend une attestation sur l'honneur et
  « Défenseur des droits » ne rend rien. Un renvoi juridique deviné coûte plus
  qu'un renvoi absent
- Deux réserves dites plutôt que tues : le Défenseur des droits n'a **aucun**
  modèle de lettre au catalogue, et il faut commencer par vérifier sa compétence
  — une saisine mal adressée ne suspend aucun délai ; aucun modèle générique de
  mise en demeure n'existe, les trois proposés visant des situations précises
- La table ne porte que des identifiants, résolus au catalogue à chaque appel.
  Un identifiant qu'il ne connaît plus est **nommé**, pas tu : sans quoi une
  ressource disparue passerait pour une démarche sans équivalent
- La liste des gabarits était écrite à deux endroits et divergeait déjà d'une
  entrée. Une seule table, servie par `/act/api/gabarits`

Garde-fous portés de 15 à 21, dont trois neufs, chacun vu rougir avant d'être
cru. Le banc du déploiement annonçait « 10/10 » depuis un chiffre écrit en dur :
il en éprouvait douze, il en compte quatorze.

## [SelfModerate v0.3.0] — 22 août 2026

### SelfModerate v0.3.0 — 21-22 août 2026

**Corrigé — la détection de meute avait le sens inverse.** Le moteur annulait les
downvotes dès que trois votants frappaient la même cible en moins d'une minute,
sans jamais vérifier qu'ils se connaissaient. Trois personnes réagissant
indépendamment au même message voyaient leurs votes annulés, la réputation de
l'auteur restituée, son bannissement levé et ses strikes retirés — un message
était donc d'autant mieux protégé qu'il choquait plus de monde à la fois.

- **Meute** — deux votants liés entre eux sur 30 jours ; le lien se propage par
  transitivité. Sur un forum, « liés » signifie un message privé dans chaque
  sens ; le contenu n'est jamais lu, seulement qui a écrit à qui
- **Salve rapide** — plusieurs votants sans lien dans la même minute : plus
  aucune annulation, la cible part en revue humaine avec sa cause (`review_reason`)
- **Convalescence** — sous 5, le score remonte d'un point par intervalle de calme
  jusqu'à 20, son point de départ. Un **état**, pas un seuil : le conditionner à
  « score < 5 » arrêterait la remontée pile au seuil qui rend le droit de vote.
  Visible sur le profil, des deux côtés
- **Motif de vote** — obligatoire au downvote, facultatif à l'upvote, validé par
  cinq règles anti-remplissage, rendu à la personne visée sans identité de votant
  et daté au jour
- Contrôles portés de 8 à 16, chacun vu rougir ; les quatre règles du motif sont
  éprouvées séparément, chaque cas n'en violant qu'une

**Corrigé — deux seuils SQL comparés à des chaînes.** `HAVING COUNT(...) >= ?`
avec un paramètre PDO : SQLite range tout INTEGER avant tout TEXT, donc la
comparaison était toujours fausse et aucune meute n'aurait été détectée.

**Ajouté — une meute démasquée ne coûtait rien à ceux qui la formaient.** La
détection annulait leurs votes et restituait la réputation de la cible, sans
jamais rien écrire sur les votants : même réputation, même droit de vote, libres
de recommencer le lendemain. Le seul coût de l'attaque était qu'elle échoue.

- **Le rang appartient au votant**, pas à la cible. Compté sur la cible, un
  groupe changeant de proie resterait au premier palier indéfiniment, et une victime visée par plusieurs groupes ferait punir des gens
  dont c'était le premier écart
- **Quatre paliers** — 1er : rien, hors l'annulation des votes et un
  avertissement ; 2e : droit de vote suspendu 7 jours ; 3e : 30 jours et 5 points
  de moins ; 4e et suivants : suspension maintenue et revue humaine. Aucune
  exclusion automatique, à aucun rang
- **Le premier épisode est gratuit** parce que le critère de meute est le message
  privé réciproque : deux amis réagissant de bonne foi au même message pénible le
  remplissent. Annuler leurs votes se défait ; leur retirer le droit de vote, non
- **La suspension a son propre compteur** (`vote_muted_until`) et ne passe pas
  par `voting_rights` : sinon la convalescence la lèverait dès 5 points, et la
  peine ne durerait pas ce qu'elle annonce
- **Un rang par 24 heures et par votant** — sans cette borne, un groupe frappant
  trois cibles dans le même passage de détection franchirait trois paliers d'un
  coup et l'avertissement ne serait jamais vu. Les cibles supplémentaires sont
  tout de même enregistrées
- **Corrigé au passage** — la remontée de réputation à 20 effaçait `needs_review`
  quelle qu'en soit la cause. Une récidive de meute disparaissait donc du tableau
  de l'admin en attendant simplement quelques jours calmes. Seul le signalement
  provoqué par la chute (`reputation_zero`) s'en va désormais avec elle
- **Corrigé au passage** — au quatrième épisode, aucune suspension n'était posée :
  le pire récidiviste retrouvait son droit de vote pendant que l'admin regardait.
  Trouvé par le contrôle n° 22, pas par relecture
- Contrôles portés de 16 à 24, chacun vu rougir. Le n° 19 ne mesurait rien à sa
  première mutation : il calculait son attendu depuis `MEUTE_PENALTY_3`, la
  constante même qu'il surveillait, et se décalait avec elle

## [v0.3.0] — 24-25 avril 2026

### Ajouté — Étage applicatif SelfFarm-Lite complet

- **Hub comptable central** (`self_agri_book`) — table SQLite
  `ecritures_comptables` alimentée par tous les modules métier
- **Journal** (`/compta`) — écritures chronologiques avec balance par compte,
  stats globales, filtres par source
- **Compte de résultat** (`/compta/resultat`) — produits classe 7 / charges
  classe 6 → résultat net (bénéfice ou déficit)
- **Bilan comptable** (`/compta/bilan`) — actif (classes 2/3/5 + 4xx débiteur)
  ↔ passif (classe 1 + 4xx créditeur + résultat) avec vérification automatique
  de l'équilibre
- **Export FEC DGFIP** (`/compta/export-fec`) — fichier 18 colonnes
  tab-separated conforme BOI-CF-IOR-60-40-10 (art. L47 A-I LPF)
- **Facture Factur-X du journal** (`/compta/facture-du-journal`) — consolide
  les ventes B2B 411/701 du journal en un seul PDF/A-3 + XML CII EN16931
- **4 sources d'auto-écritures** branchées sur le hub :
  - `self_invoice` → facture Factur-X → 411/701
  - `self_compta_manuel` → vente rapide → 411/701 (B2B facturable vs B2C non-facturable)
  - `self_achats` → achat fournisseur → 6xxx/401
  - `self_banking` → import relevé → lettrage auto 512/411, prélèvements,
    frais bancaires
- **Dédup idempotente** par `(source_module, source_id)` — retenter la même
  pièce ne crée aucun doublon
- **Validation équilibre D/C** automatique via Pydantic model validator
- **PCG Agricole 2026** officiel (ANC + arrêté 1986 + règlement ANC 2019-01) —
  9 classes, 396 comptes, 133 agri-spécifiques

### Ajouté — SelfInvoice multi-régime

- Générateur Factur-X live avec **3 régimes distincts** sur `/invoice` :
  - Franchise TVA (art. 293 B CGI) — mention obligatoire
  - Micro-BA (TVA normale)
  - Réel (simplifié ou normal — même facture légale)
- Pool B2B facturable vs B2C non-facturable
- Articles séparés du libellé comptable (nom + détail + quantité + unité + PU HT)
- Profils Factur-X dynamiques selon régime (BASIC / EN16931)

### Ajouté — self_parcelles IGN live

- Bascule vers la nouvelle API Géoplateforme IGN (`source_ign=BDP`)
- Vraie géométrie des parcelles cadastrales (fin des polygones inventés)
- Calcul de surface géodésique depuis la géométrie (si IGN ne la fournit plus)
- Mode sélection + mode déplacement + recherche par code INSEE/section/numéro

### Ajouté — Landing my-self.fr

- Section "étage applicatif" au-dessus des 3 piliers
- Module `self_agri_book` promu "hub live"
- Module `self_invoice` promu "démo live"
- Bouton "🌻 Essayer la démo" vers `https://your-instance.example`

### Ajouté — Haute disponibilité du serveur

- Watchdog matériel activé avec timeout 14 s
- Démon `watchdog` userspace installé + configuré
- Reboot automatique garanti en < 30 s si kernel panic ou driver réseau figé
- Test de non-régression passé (kill -STOP daemon → reboot auto effectif)

---

## [v0.2.0] — 19-23 avril 2026

### Ajouté — SelfInvoice beta

- Template visuel canonique (HTML/CSS factures)
- Code Python : core (Invoice, Party, Tax, Payment), builders Factur-X CII XML,
  API FastAPI (routes invoices + payments), intégration Viva Wallet (OAuth2)
- Tests unitaires (Invoice + Factur-X builder)

### Ajouté — Modules SelfFarm-Lite individuels

- `self_dnja` — moteur prévisionnel DNJA 4 ans avec PDF CDOA
- `self_aid` — catalogue d'aides JA (V1, élargissement NA/AGRI/PME en V2)
- `self_banking` — parser SG Particuliers (approche fake-first)
- `self_agri_book` (squelette) — plan comptable + modèles Pydantic
- `self_factur_x_agri` (squelette) — à fusionner avec `self_invoice`

### Ajouté — Méta-repo MySelf

- Passage de `bi-self` (nom temporaire) à `my-self` (nom définitif)
- Licence bascule MIT → **AGPL-3.0-or-later** sur tout le repo
- Référentiel sources officielles MySelf (Légifrance, BOFiP, service-public,
  FranceAgriMer, GEVES…) — ordre d'autorité strict
- Convention cadence législative bimensuelle (1er + 15 du mois)
- Convention "pattern CAF" pour les engagements sensibles
- Convention "règles IA-robustes" (pas de contre-exemples qui perversent)

### Ajouté — Self-Right opérationnel

- `SelfJustice` en prod sur `justice.my-self.fr`
- `SelfAct` index des 334 modèles officiels service-public.fr
- Compatibilité multi-IA testée (Kimi, DeepSeek, Grok, Mistral, Claude natif)

---

## [v0.1.0] — 1-18 avril 2026

### Ajouté — Les 3 piliers conceptuels

- **Bi-Self** — SelfRecover (récup sans email, HMAC par service) + SelfModerate
  (modération par raisonnement social)
- **Self-Right** — SelfJustice (directives juridiques 5 catégories droit FR) +
  SelfAct (courriers, saisines, CERFA)
- **Self-Security** — SelfGuard (destruction garantie sous contrainte) +
  SelfKeyGuard (2FA matérielle objets physiques)

### Ajouté — Tooling

- nginx reverse proxy multi-vhosts
- Auto-update opt-in via `version.json` (pattern générique)
- Versionnage systématique (toute app MySelf doit bumper version avant deploy)
- Logging full + toggle console côté user

---

## Avant v0.1.0

Projet en incubation privée — recherches, prototypes, whitepapers.
Pas de version publique.

---

## Conventions de versioning

- **vX.0.0** : jalon majeur (nouvelle dimension, rupture d'architecture)
- **vX.Y.0** : feature release (nouveau module ou refonte significative)
- **vX.Y.Z** : patch (fix, enrichissement mineur)

Chaque module a son propre versionnement sémantique, dont `modules.json` est
la source unique ; le dépôt lui-même n'a pas de version. Ce changelog racine
recense les changements de tous les modules, un titre par changement.

---

## Auteur

[Pierroons](https://github.com/Pierroons) — mainteneur.
Contact : contact@my-self.fr

Co-écrit avec **Claude** (Anthropic), dans le cadre du Pacte humain–IA de MySelf.
