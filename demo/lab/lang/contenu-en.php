<?php
/**
 * MySelf-Lab — English CONTENT dictionary, indexed by the French source text.
 *
 * Interface labels live in `en.php`, keyed by identifier. This file covers what
 * the content classes compose at runtime — the attack simulator, the SU
 * console, the moderation engine. Those build arrays of sentences, and giving
 * each one an identifier would scatter a hundred and sixty strings away from
 * the code that assembles them and alone gives them meaning.
 *
 * Indexing by the source text is the gettext convention. A sentence with no
 * entry here renders in French: the page stays readable, never hollow.
 *
 * ⚠️ Change a French sentence and its entry stops matching — the page silently
 * falls back to French. Grep this file whenever you reword a content class.
 */

declare(strict_types=1);

return [

    // ── SU console: user role ─────────────────────────────────────────────
    'Un membre lambda — le socle du modèle' => 'An ordinary member — the baseline of the model',
    'Ouvre SON mémo chiffré' => 'Opens THEIR OWN encrypted memo',
    'déchiffré côté client avec SA clé (jamais sur le serveur)' => 'decrypted client-side with THEIR key (never on the server)',
    'Tente de voir la file des promotions admin' => 'Tries to view the admin promotion queue',
    'refusé — réservé aux admins' => 'denied — admins only',
    'Tente de lire le mémo d\'un autre membre' => 'Tries to read another member\'s memo',
    'refusé — chiffré E2E, ce n\'est pas sa clé' => 'denied — end-to-end encrypted, not their key',
    'Ce qu\'un user PEUT' => 'What a user CAN do',
    'Lire et écrire SON propre mémo (chiffré E2E côté client)' => 'Read and write THEIR OWN memo (end-to-end encrypted client-side)',
    'Publier, voter, ouvrir un litige de récupération' => 'Post, vote, open a recovery case',
    'Gérer son profil' => 'Manage their profile',
    'Modérer, bannir, gracier' => 'Moderate, ban, pardon',
    'Voir ou trancher les demandes de promotion' => 'View or decide promotion requests',
    'Lire les mémos / DM des autres membres' => 'Read other members\' memos or private messages',
    'Un compte lambda n\'a AUCUN pouvoir sur les autres — la séparation des pouvoirs commence ici.'
        => 'An ordinary account holds NO power over anyone else — separation of powers starts here.',

    // ── SU console: admin role ────────────────────────────────────────────
    'Modère et PROPOSE — mais ne tranche pas les rôles' => 'Moderates and PROPOSES — but does not decide roles',
    'Bannit temporairement un membre abusif' => 'Temporarily bans an abusive member',
    'OK — action de modération' => 'OK — moderation action',
    'PROPOSE la promotion de user_lambda en admin' => 'PROPOSES promoting user_lambda to admin',
    'OK — demande créée, en attente du SU' => 'OK — request created, awaiting the SU',
    'Tente de s\'auto-promouvoir SU' => 'Tries to self-promote to SU',
    'refusé — un admin ne se promeut pas lui-même' => 'denied — an admin cannot promote themselves',
    'Tente de lire le mémo E2E de user_lambda' => 'Tries to read user_lambda\'s end-to-end encrypted memo',
    'chiffré, illisible' => 'encrypted, unreadable',
    'Rôle inconnu.' => 'Unknown role.',
    'Ce qu\'un admin PEUT' => 'What an admin CAN do',
    'Ce qu\'il NE PEUT PAS' => 'What they CANNOT do',
    'Modérer : ban / grâce, arbitrer les litiges L3' => 'Moderate: ban and pardon, arbitrate L3 cases',
    'PROPOSER une promotion (jamais l\'appliquer seul)' => 'PROPOSE a promotion (never apply it alone)',
    'Consulter les signaux de modération' => 'Review moderation signals',
    'Trancher une promotion (c\'est le rôle du SU)' => 'Decide a promotion (that is the SU\'s role)',
    'Se promouvoir lui-même / fabriquer un admin' => 'Promote themselves or manufacture an admin',
    'Lire le mémo E2E d\'un membre (blob chiffré)' => 'Read a member\'s end-to-end encrypted memo (ciphertext blob)',
    'L\'admin propose, il ne dispose pas : impossible de fabriquer de nouveaux admins seul.'
        => 'The admin proposes but does not dispose: no one can manufacture admins alone.',

    // ── SU console: admin panel preview ───────────────────────────────────
    'Ce que voit un admin dans /admin.php' => 'What an admin sees in /admin.php',
    'Reproduction fidèle, données fictives. À retenir : l\'admin déchiffre profils et messages privés, mais bute sur le mémo.'
        => 'Faithful reproduction, fictitious data. The point: an admin decrypts profiles and private messages, but hits a wall at the memo.',
    'comptes' => 'accounts',
    'nouveaux 24h' => 'new in 24h',
    'sujets/posts' => 'threads/posts',
    'échecs login 24h' => 'login failures 24h',
    'votes bloqués' => 'blocked votes',
    'rapports neufs' => 'new reports',
    '🔓 Échecs de login récents' => '🔓 Recent login failures',
    'Compte visé' => 'Target account',
    'Quand' => 'When',
    '🗳️ Votes neutralisés' => '🗳️ Neutralised votes',
    'Votant' => 'Voter',
    'Cible' => 'Target',
    'Raison' => 'Reason',
    'hier' => 'yesterday',
    '👥 Comptes' => '👥 Accounts',
    'Identifiant' => 'Identifier',
    'Réputation' => 'Reputation',
    'Créé' => 'Created',
    'Profil déchiffré' => 'Decrypted profile',
    'Modération' => 'Moderation',
    'voir (mémo)' => 'view (memo)',
    'bannir · gracier' => 'ban · pardon',
    '⚠️ Le profil EST lisible : clé serveur, pas clé utilisateur. Limite assumée.'
        => '⚠️ The profile IS readable: server key, not user key. An acknowledged limit.',
    '🧑‍⚖️ Litiges — récupération niveau 3' => '🧑‍⚖️ Cases — level 3 recovery',
    'Litige' => 'Case',
    'Compte revendiqué' => 'Claimed account',
    'Statut' => 'Status',
    'Actions' => 'Actions',
    'confirmer · refuser' => 'confirm · refuse',
    'Confirmer n\'ouvre aucun accès : le propriétaire repose lui-même ses secrets.'
        => 'Confirming grants no access: the owner sets their own secrets afterwards.',
    '📨 Rapports red team' => '📨 Red team reports',
    'Pseudo' => 'Handle',
    'Sévérité' => 'Severity',
    'Reçu' => 'Received',
    'lire · valider' => 'read · validate',
    'moyen' => 'medium',
    'nouveau' => 'new',
    '⚠️ Section la plus sensible : failles non corrigées. D\'où cette reproduction fictive.'
        => '⚠️ The most sensitive section: unfixed vulnerabilities. Hence this fictitious reproduction.',
    'bruteforce ?' => 'brute force?',
    'Sybil / plafonds' => 'Sybil / caps',

    // ── SU console: L3 bundle of signals ──────────────────────────────────
    'IP déjà utilisée par ce compte' => 'IP already used by this account',
    'IP jamais vue pour ce compte' => 'IP never seen for this account',
    'Année de création' => 'Creation year',
    'Dernière connexion (mois)' => 'Last login (month)',
    'jamais connecté' => 'never logged in',
    'Fréquence d\'usage' => 'Usage frequency',
    'intensif' => 'heavy',
    'rare (~0 connexions)' => 'rare (~0 logins)',
    '0/1 passifs · 1/3 déclaratifs concordants' => '0/1 passive · 1/3 declarative signals matching',

    // ── SU console: what the admin cannot reach ───────────────────────────
    'Ce sur quoi l\'admin bute' => 'What the admin hits a wall on',
    'Mémo E2E : illisible même pour lui' => 'End-to-end encrypted memo: unreadable even to them',
    'Mot de récupération → jamais reçu, seule sa dérivée circule'
        => 'Recovery word → never received, only its derived key travels',
    'Codes de secours → Argon2id, aucun moyen de les relire'
        => 'Backup codes → Argon2id, no way to read them back',

    // ── SU console: superuser role ────────────────────────────────────────
    'Le juge de dernier recours — CLI / hors-ligne, jamais sur le web'
        => 'The court of last resort — command line, offline, never on the web',
    'Approuve la promotion de user_lambda' => 'Approves user_lambda\'s promotion',
    'OK — user_lambda devient admin (action tracée)' => 'OK — user_lambda becomes admin (action logged)',
    'Révoque un admin compromis' => 'Revokes a compromised admin',
    'OK — is_admin=0 + sessions coupées (tracé)' => 'OK — is_admin=0 and sessions cut (logged)',
    'Chaque action est écrite au journal' => 'Every action is written to the log',
    'MÊME le SU ne le déchiffre pas' => 'EVEN the SU cannot decrypt it',
    'Ce que le SU PEUT' => 'What the SU CAN do',
    'Approuver / rejeter les promotions (créer les admins)' => 'Approve or reject promotions (create admins)',
    'Nommer le premier admin — une seule fois, à l\'installation' => 'Name the first admin — once, at installation',
    'Révoquer un admin + couper ses sessions — jamais le dernier' => 'Revoke an admin and cut their sessions — never the last one',
    'Auditer : tout est tracé, 0 admin fantôme' => 'Audit: everything is logged, no phantom admins',
    'Ce que MÊME le SU NE PEUT PAS' => 'What EVEN the SU CANNOT do',
    'Lire ton mémo chiffré E2E (la clé n\'a jamais touché le serveur)'
        => 'Read your end-to-end encrypted memo (the key never touched the server)',
    'Agir sans laisser de trace (log append-only + HMAC)'
        => 'Act without leaving a trace (append-only log, HMAC-chained)',
    'Exister sur le web : il vit en CLI, hors-ligne' => 'Exist on the web: it lives in the command line, offline',
    'Même le super-admin ne lit pas ton secret. Le pouvoir maximal reste borné par la crypto E2E et tracé par l\'audit.'
        => 'Even the super-admin cannot read your secret. Maximum power stays bounded by end-to-end encryption and bounded by the audit log.',
    // ── Attack simulator: database exfiltration ───────────────────────────
    'Exfiltration de la base de données' => 'Database exfiltration',
    'Voler les messages privés et données personnelles en dumpant la base SQLite.'
        => 'Steal private messages and personal data by dumping the SQLite database.',
    'Bob envoie un DM contenant son RIB à Alice' => 'Bob sends Alice a private message containing his bank details',
    'message chiffré XChaCha20-Poly1305 avant insertion' => 'message encrypted with XChaCha20-Poly1305 before insertion',
    'profil chiffré at-rest' => 'profile encrypted at rest',
    'L\'attaquant exfiltre la base et lit les tables dm + profiles'
        => 'The attacker exfiltrates the database and reads the dm and profiles tables',
    'il n\'obtient que des blobs illisibles, chacun scellé sous la ligne où il a été écrit' => 'all they get are unreadable blobs, each sealed to the row it was written in',
    'Dump SQL brut (ce que voit l\'attaquant)' => 'Raw SQL dump (what the attacker sees)',
    'Alice connectée (ce que conserve le propriétaire)' => 'Alice logged in (what the owner still holds)',
    'neutralisé' => 'neutralised',
    'atténué' => 'mitigated',
    'non atténué' => 'not mitigated',
    'SelfDataGuard (XChaCha20-Poly1305, clé dérivée d\'un secret serveur hors base)'
        => 'SelfDataGuard (XChaCha20-Poly1305, key derived from a server secret held outside the database)',

    // ── Attack simulator: Sybil and pile-on ────────────────────────────────
    'Sybil + meute (enterrement coordonné)' => 'Sybil and pile-on (coordinated burial)',
    'Créer de faux comptes pour faire chuter la réputation d\'un membre par un downvote coordonné.'
        => 'Create fake accounts to sink a member\'s reputation through coordinated downvotes.',
    'Un membre honnête soutient la cible (+1)' => 'An honest member supports the target (+1)',
    'réputation : %d' => 'reputation: %d',
    '7 faux comptes, tous liés par des messages privés, downvotent chacun des 3 messages de la cible avec un motif'
        => '7 fake accounts, all linked by private messages, each downvote the target\'s 3 posts with a reason',
    '%1$d votes acceptés sur %2$d ; réputation : %3$d' => '%1$d votes accepted out of %2$d; reputation: %3$d',
    'Quorum aux seuils : les votants sans lien entre eux' => 'Quorum at the thresholds: voters with no link between them',
    '%1$d voix sans lien, il en faut %2$d pour bannir : ni ban ni perte du vote, et la chute est signalée à un arbitre'
        => '%1$d unlinked voice(s), %2$d needed for a ban: no ban, no loss of voting rights, and the fall is flagged to an arbiter',
    '%1$d voix sans lien : une sanction est tombée' => '%1$d unlinked voice(s): a sanction was applied',
    'Un compte créé à l\'instant tente de voter' => 'A freshly created account tries to vote',
    'Modération communautaire honnête' => 'Honest community moderation',
    'La chute est signalée à un arbitre, qui décide' => 'The fall is flagged to an arbiter, who decides',
    'Aucun signal à l\'arbitre' => 'No flag to an arbiter',
    'Aucun vote n\'est annulé : un lien ne retire rien à personne.' => 'No vote is cancelled: a link takes nothing away from anyone.',
    'SelfModerate (quorum de votants sans lien aux seuils + anti-Sybil par ancienneté)'
        => 'SelfModerate (a quorum of unlinked voters at the thresholds, and age-based anti-Sybil)',

    // ── Attack simulator: CSRF and recovery phishing ──────────────────────
    'CSRF + phishing de récupération' => 'CSRF and recovery phishing',
    'Forcer une action au nom de la victime (CSRF) ou détourner sa récupération de compte (phishing).'
        => 'Force an action in the victim\'s name (CSRF) or hijack their account recovery (phishing).',
    'Un site tiers tente une action POST sans jeton CSRF' => 'A third-party site attempts a POST with no CSRF token',
    'rejetée (403)' => 'rejected (403)',
    'acceptée (!)' => 'accepted (!)',
    'Avec un faux jeton CSRF' => 'With a forged CSRF token',
    'Un site de phishing imite le forum pour dériver la clé de récupération'
        => 'A phishing site imitates the forum to derive the recovery key',
    'obtient une clé totalement différente' => 'gets a completely different key',
    'Tentatives de l\'attaquant' => 'Attacker attempts',
    'POST sans jeton CSRF : REJETÉ (403)' => 'POST with no CSRF token: REJECTED (403)',
    'POST avec faux jeton : REJETÉ (403)' => 'POST with forged token: REJECTED (403)',
    'Clé dérivée sur un faux site : %s' => 'Key derived on a fake site: %s',
    'Usage légitime' => 'Legitimate use',
    'POST avec le bon jeton CSRF : ✓ accepté' => 'POST with the correct CSRF token: ✓ accepted',
    'Clé dérivée sur le vrai site : %s' => 'Key derived on the real site: %s',
    'Les deux clés diffèrent tant que le faux site ne recopie pas le vrai label ; avec ce label en dur, il reproduit la bonne.'
        => 'The two keys differ as long as the fake site does not copy the real label; with that label hard-coded, it reproduces the right one.',

    // ── Attack simulator: remaining strings ──────────────────────────────
    'Recherche "RIB" / "Acacias" dans le dump : 0 résultat'
        => 'Searching the dump for "IBAN" or "Acacias": 0 results',
    'DM reçu : « Mon RIB : FR76 0000 0000 0000 0000 0000 000 — règlement marché »'
        => 'Private message received: "My IBAN: FR76 0000 0000 0000 0000 0000 000 — market payment"',
    'Profil bio : « Adresse réelle : 15 rue des Acacias, 33000 Bordeaux »'
        => 'Profile bio: "Real address: 15 rue des Acacias, 33000 Bordeaux"',
    'La donnée est intégralement conservée et utilisable par Alice — mais l\'attaquant ne récupère que du bruit chiffré.'
        => 'The data stays whole and usable for Alice — the attacker walks away with encrypted noise.',
    'Vote du membre établi : ✓ conservé (+1)' => 'Established member\'s vote: ✓ kept (+1)',
    'Une meute de comptes liés fait tomber sa cible sans la faire sanctionner : chaque seuil exige assez de votants sans lien entre eux, et un arbitre est saisi de la chute.'
        => 'A pile-on of linked accounts brings its target down without getting it sanctioned: each threshold requires enough voters with no link between them, and an arbiter is notified of the fall.',
    'L\'action légitime passe ; l\'attaquant cross-site échoue, et un clone qui ne recopie pas le vrai label dérive une clé inutile.'
        => 'The legitimate action goes through; the cross-site attacker fails, and a clone that does not copy the real label derives a useless key.',

    // ── Remaining content strings ────────────────────────────────────────
    '%1$d downvotes coordonnés → réputation %2$d, sans ban ni perte du vote' => '%1$d coordinated downvotes → reputation %2$d, with no ban and no loss of voting rights',
    'Sept comptes liés pèsent une voix au quorum : %d votants sans lien sont exigés pour un ban'
        => 'Seven linked accounts weigh one voice at the quorum: %d unlinked voters are required for a ban',
    'Faux compte neuf → %s' => 'Brand-new fake account → %s',
    'a pu voter' => 'was able to vote',
    'BLOQUÉ (anti-Sybil)' => 'BLOCKED (anti-Sybil)',
    '👤 Utilisateur (user_lambda)' => '👤 User (user_lambda)',
    '🛡️ Administrateur (admin_demo)' => '🛡️ Administrator (admin_demo)',
    '🔑 SuperUser (SU)' => '🔑 SuperUser (SU)',
    'log append-only + HMAC — infalsifiable' => 'append-only log, HMAC-chained — tamper-evident',
    'Alice renseigne son adresse dans son profil' => 'Alice fills in her address on her profile',

    // ── Moderation messages ──────────────────────────────────────────────
    'Paramètres de vote invalides.' => 'Invalid vote parameters.',
    'Tu ne peux pas voter pour toi-même.' => 'You cannot vote for yourself.',
    'Tu as déjà voté ici.' => 'You have already voted here.',
    'Cible introuvable.' => 'Target not found.',
    'Motif inconnu de cette plateforme.' => 'Reason unknown on this platform.',
    'Vote enregistré.' => 'Vote recorded.',
    'Vote enregistré mais neutralisé : trop d\'upvotes répétés vers ce membre (anti-farming).'
        => 'Vote recorded but neutralised: too many repeated upvotes towards this member (anti-farming).',
    'Vote enregistré mais neutralisé : trop de downvotes répétés vers ce membre (anti-farming).'
        => 'Vote recorded but neutralised: too many repeated downvotes towards this member (anti-farming).',
    'Compte trop récent : publie au moins un message ou attends encore %s pour pouvoir voter (anti-Sybil).'
        => 'Account too new: post at least once, or wait another %s, before you can vote (anti-Sybil).',
    'Compte trop récent : attends encore %s pour pouvoir voter (anti-Sybil).'
        => 'Account too new: wait another %s before you can vote (anti-Sybil).',
    'Compte trop récent : publie au moins %1$d messages ou attends encore %2$s pour pouvoir voter (anti-Sybil).'
        => 'Account too new: post at least %1$d messages, or wait another %2$s, before you can vote (anti-Sybil).',
    'Date de création du compte illisible : le vote attend un horodatage en secondes.'
        => 'Unreadable account creation date: voting expects a timestamp in seconds.',
    'jour' => 'day', 'jours' => 'days', 'heure' => 'hour', 'heures' => 'hours',
    'minute' => 'minute', 'minutes' => 'minutes',
    'Compte banni jusqu\'au %s.' => 'Account banned until %s.',
    'Compte banni jusqu\'au %s au plus tard.' => 'Account banned until %s at the latest.',
    '%s au plus tard' => '%s at the latest',
    'Aucun signalement en cours sur ce compte.'
        => 'No flag pending on this account.',
    'Signalement classé.'
        => 'Flag closed.',
    'Motif trop long : %d caractères au plus, il y en a %d.'
        => 'Reason too long: %d characters at most, this one has %d.',
    'Vote enregistré mais neutralisé : tu as déjà voté contre %d membres établis différents ces %d derniers jours.'
        => 'Vote recorded but neutralised: you have already voted against %d different established members over the last %d days.',
    'Droit de vote suspendu par un arbitre jusqu\'au %s.'
        => 'Voting rights suspended by an arbiter until %s.',
    'Ce motif n\'est pas du texte lisible : réécris-le.' => 'This reason is not readable text: write it again.',
    'Explique en %d caractères au moins : il en manque %d.' => 'Explain in at least %d characters: %d more needed.',
    'Un caractère est répété en rafale : écris une phrase.' => 'A character is repeated in a burst: write a sentence.',
    'Ce motif tourne sur trop peu de caractères différents.' => 'This reason uses too few different characters.',
    'Il faut au moins %d mots différents.' => 'At least %d different words are needed.',
    'Un mot revient trop souvent : dis ce que tu reproches.' => 'A word comes back too often: say what you object to.',
    'Durée de ban invalide.' => 'Invalid ban duration.',
    'Un geste d\'arbitre ne se fait pas dans la transaction de l\'hôte : le journal ne se défait pas avec elle.'
        => 'An arbiter action is not taken inside the host\'s transaction: the journal is not rolled back with it.',
    'La peine précédente attend que le journal inscrive sa fin : aucun geste ne passe avant.'
        => 'The previous penalty is waiting for the journal to record its end: no action goes through before that.',
    'Aucun journal de modération n\'est branché : un geste d\'arbitre ne se fait pas sans trace.'
        => 'No moderation journal is plugged in: an arbiter action is never taken without a trace.',
    'Déjà banni jusqu\'au %s : lève ce ban avant d\'en poser un autre.'
        => 'Already banned until %s: lift this ban before setting another.',
    'Levée anticipée : sans motif écrit, ce ban ne se lève qu\'à partir du %s.'
        => 'Early lift: without a written reason, this ban can only be lifted from %s.',
    'Ban levé avant son plancher : la levée anticipée et son motif sont au journal.'
        => 'Ban lifted before its floor: the early lift and its reason are in the journal.',
    'Ban levé.' => 'Ban lifted.',
    'Réputation remise au point de départ.' => 'Reputation reset to its starting point.',
    'Aucun ban en cours sur ce compte.' => 'No ban in progress on this account.',
    'Compte introuvable.' => 'Account not found.',
    'Compte banni sans fin.' => 'Account banned with no end.',
    'Déjà banni sans fin : lève ce ban avant d\'en poser un autre.'
        => 'Already banned with no end: lift this ban before setting another.',
    'Aucun ban en cours à lever.' => 'No current ban to lift.',
    'Ban levé : la peine s\'arrête ici, la récidive reste comptée.'
        => 'Ban lifted: the penalty stops here, and the repeat offence still counts.',
    'Durée de prolongation invalide.' => 'Invalid extension length.',
    'Aucun ban en cours à rallonger.' => 'No current ban to extend.',
    'Ce ban est déjà sans fin.' => 'This ban already has no end.',
    'Seul un ban d\'arbitre se rallonge : lève celui-ci — la récidive reste comptée —, puis pose le tien.'
        => 'Only an arbiter ban is extended: lift this one — the repeat offence still counts —, then set your own.',
    'Durée trop longue : au-delà d\'un siècle, un ban se pose sans fin.'
        => 'Duration too long: beyond a century, a ban is set with no end.',
    'L\'arbitre doit être un compte de l\'instance : cet identifiant n\'en désigne aucun.'
        => 'The arbiter must be an account of this instance: this identifier designates none.',
    'Un arbitre sous peine ne fait aucun geste d\'arbitre.'
        => 'An arbiter under a penalty takes no arbiter action.',
    'Un arbitre ne fait aucun geste sur son propre compte.'
        => 'An arbiter takes no action on their own account.',
    'Ban prolongé sans fin.' => 'Ban extended with no end.',
    'Ban prolongé jusqu\'au %s.' => 'Ban extended until %s.',
    'Durée de suspension invalide : strictement positive, et d\'au plus un siècle.'
        => 'Invalid suspension length: strictly positive, and a century at most.',
    'Vote déjà suspendu jusqu\'au %s : rends-le avant d\'en poser une autre suspension.'
        => 'Vote already suspended until %s: give it back before setting another suspension.',
    'Vote suspendu jusqu\'au %s.' => 'Vote suspended until %s.',
    'Aucune suspension du vote en cours sur ce compte.' => 'No vote suspension in progress on this account.',
    'Vote rendu.' => 'Vote given back.',
    'Ce compte ne figure pas parmi les arbitres que l\'instance déclare.'
        => 'This account is not among the arbiters the instance declares.',
    'Le compte a changé depuis l\'affichage : un autre geste est passé. Relis son état avant d\'agir.'
        => 'The account changed since it was displayed: another action went through. Read its state again before acting.',
    'Cette peine a été graciée : il n\'y a plus rien à contester.'
        => 'This penalty was pardoned: there is nothing left to appeal.',
    'Le délai de recours contre cette peine est passé.' => 'The time to appeal this penalty has passed.',
    'Une grâce a remis ton compte au départ après cette peine : il n\'y a plus rien à contester.'
        => 'A pardon reset your account to its starting point after this penalty: there is nothing left to appeal.',
    'Un recours contre cette peine attend déjà sa réponse.' => 'An appeal against this penalty is already waiting for its answer.',
    'Un recours a déjà tout accordé pour cette peine.' => 'An appeal has already granted everything for this penalty.',
    'Les deux recours de cette période ont eu leur réponse : un nouveau s\'ouvrira à la suivante, si la peine court encore.'
        => 'Both appeals of this period have been answered: a new one will open with the next period, if the penalty is still running.',
    'Le premier recours a eu sa réponse ; un second arbitre ne se saisit que pour les peines les plus longues.'
        => 'The first appeal has been answered; a second arbiter is only brought in for the longest penalties.',
    'Aucune peine à contester.' => 'No penalty to appeal.',
    'Recours déposé : un arbitre y répond, en principe avant le %s. Ta peine continue pendant ce temps.'
        => 'Appeal filed: an arbiter answers it, normally before %s. Your penalty continues in the meantime.',
    'Issue inconnue : 0 (rien), 1 (reste levé), 2 (+ strike rendu) ou 3 (+ réputation rendue).'
        => 'Unknown outcome: 0 (nothing), 1 (rest lifted), 2 (+ strike given back) or 3 (+ reputation given back).',
    'Recours introuvable.' => 'Appeal not found.',
    'Ce recours n\'attend plus de réponse.' => 'This appeal no longer waits for an answer.',
    'Au second recours, répond un arbitre qui n\'a ni prononcé ni prolongé la peine, ni répondu au premier.'
        => 'The second appeal is answered by an arbiter who neither imposed nor extended the penalty, nor answered the first.',
    'Cette peine est finie : il n\'en reste rien à lever. Le strike se rend par l\'issue 2.'
        => 'This penalty is over: nothing is left to lift. The strike is given back by outcome 2.',
    'Réponse inscrite : la peine est maintenue.' => 'Answer recorded: the penalty is upheld.',
    'Réponse inscrite : un recours précédent avait déjà accordé cela.' => 'Answer recorded: an earlier appeal had already granted that.',
    'Réponse inscrite : il n\'y avait rien à rendre.' => 'Answer recorded: there was nothing to give back.',
    'Réponse inscrite, et son issue appliquée.' => 'Answer recorded, and its outcome applied.',
    'Un recours contre cette peine attend sa réponse : réponds-y (l\'issue 1 lève le reste) plutôt que de changer la peine par un autre geste.'
        => 'An appeal against this penalty is waiting for its answer: answer it (outcome 1 lifts the rest) rather than changing the penalty through another action.',
    'SelfModerate attend sa configuration : l\'hôte appelle Moderate::setConfig() avec Config::prod(Messagerie::DM ou Messagerie::HORS_MOTEUR), ou Config::demo() pour une démonstration, avant tout appel au moteur.'
        => 'SelfModerate is waiting for its configuration: the host calls Moderate::setConfig() with Config::prod(Messagerie::DM or Messagerie::HORS_MOTEUR), or Config::demo() for a demonstration, before any call to the engine.',
    'Un ban sans fin ne se lève qu\'avec un motif écrit.' => 'An endless ban is only lifted with a written reason.',
    'La fin de ta peine attend que le journal l\'inscrive : ton vote reprendra dès qu\'elle le sera.' => 'The end of your penalty is waiting for the journal to record it: you can vote again as soon as it is.',
    'Ban maintenu ; la revue est close.' => 'Ban maintained; the review is closed.',
    'Ce ban n\'attend aucune revue : un signalement se classe.'
        => 'This ban awaits no review: a flag is closed instead.',
    'Ce signal ne se classe pas : un ban automatique se maintient ; une fin de peine, un ban dû ou, en démonstration, une perte du vote due attendent le journal.'
        => 'This flag cannot be closed: an automatic ban is maintained; a penalty end, a due ban or, in a demonstration, a due loss of the vote wait for the journal.',
    'Ce signalement a changé depuis ton affichage : recharge la console.'
        => 'This flag has changed since it was displayed: reload the console.',
    'Ce signalement n\'est plus ouvert : recharge la console.'
        => 'This flag is no longer open: reload the console.',
    'Plusieurs signalements sont ouverts sur ce compte (%s) : nomme celui que tu fermes.'
        => 'Several flags are open on this account (%s): name the one you are closing.',
    'Droit de vote retiré (réputation trop basse).' => 'Voting rights withdrawn (reputation too low).',

    // ── Red team report encryption ───────────────────────────────────────
    'Rapport vide ou chiffrement absent.' => 'Empty report, or encryption missing.',
    'Le rapport doit être chiffré. Recharge la page et réessaie.'
        => 'Reports must be encrypted. Reload the page and try again.',
    'Rapport trop volumineux.' => 'Report too large.',
    'Premier sang. Personne n\'avait sorti celui-là avant toi.' => 'First blood. Nobody had pulled that one before you.',
    'Drapeau valide.' => 'Valid flag.',
    'Ce n\'est pas un drapeau du challenge.' => 'That is not a challenge flag.',
    'Soumission vide ou trop longue.' => 'Empty or oversized submission.',
    'Pseudo invalide.' => 'Invalid handle.',
    'Numero ou jeton de suivi invalide.' => 'Invalid number or tracking token.',
    'Trop de soumissions récentes. Réessaie dans une heure.' => 'Too many recent submissions. Try again in an hour.',

    // Scénario 2 du simulateur d'attaques, réécrit le 07/10/2026 : les deux
    // phrases précédentes affirmaient que le titulaire n'était pas gêné, alors
    // que le verrou refuse aussi le bon mot de passe.
    'Utilisateur légitime (bon mot de passe, base vierge)'
        => 'Legitimate user (correct password, clean database)',
    'Mesuré sur une base vierge. Sur le compte attaqué, le verrou refuse AUSSI le bon mot de passe.'
        => 'Measured on a clean database. On the account under attack, the lock refuses the correct password TOO.',
    'Le bruteforce est bloqué après %1$s essais — et le verrou refuse le titulaire avec lui pendant %2$s : '
    . 'un tiers ferme donc la connexion d\'un compte en %1$s requêtes. La récupération, elle, reste ouverte.'
        => 'Brute force is stopped after %1$s attempts — and the lock shuts out the owner along with it for %2$s: '
         . 'a third party therefore closes an account\'s login in %1$s requests. Recovery stays open.',
];
