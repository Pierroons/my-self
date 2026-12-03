-- MySelf-Lab — schéma SQLite (PDO)
-- Forum vitrine : auth SelfRecover + DM chiffrés SelfDataGuard.
-- Version prod-like : AUCUN secret en clair (pas de recovery_word clair contrairement à la démo péda).

PRAGMA foreign_keys = ON;

-- Comptes (modèle SelfRecover)
CREATE TABLE IF NOT EXISTS accounts (
    id              INTEGER PRIMARY KEY AUTOINCREMENT,
    username        TEXT UNIQUE NOT NULL,
    pw_hash         TEXT NOT NULL,          -- Argon2id(password)
    pass_hash       TEXT NOT NULL,          -- Argon2id(passphrase diceware L1)
    recovery_hash   TEXT NOT NULL,          -- Argon2id(derived_key) — L2 recovery
    -- 🔑 Le sel de dérivation, propre à ce compte, engendré par le NAVIGATEUR à
    -- l'inscription. Il n'est pas secret. Sans lui, deux personnes qui
    -- choisissent le même mot mémorisé produisent la même empreinte, et une
    -- table précalculée sert alors pour tout le service — ce que le whitepaper
    -- exige depuis toujours (`user_salt`, §68) et que ce lab n'avait pas.
    recovery_salt   TEXT NOT NULL DEFAULT '',
    is_admin        INTEGER NOT NULL DEFAULT 0,  -- panel admin (promotion par `selfrecover-su`, jamais en base directement)
    created_at      INTEGER NOT NULL,
    -- 🔑 Date d'émission de la passphrase L1. Elle INFORME, elle n'expire rien :
    -- une passphrase de récupération sert quand tout le reste est perdu, parfois
    -- des années après, et l'expiration la tuerait au moment précis où elle sert.
    -- Nullable exprès — un compte antérieur à la colonne rend `null`, jamais
    -- zéro, qui se lirait « émise en 1970 ».
    pass_emise_le INTEGER,
    -- Traces d'usage, lues par le faisceau du niveau 3 : elles disent si le
    -- compte vivait, sans rien révéler de ses secrets.
    last_login_at INTEGER,
    login_count   INTEGER NOT NULL DEFAULT 0,
    -- Héritée, sans lecteur : la peine d'un compte vit dans `member_moderation`.
    -- Ne pas s'y fier.
    banned_until  INTEGER,
    -- 🔑 Tirée au hasard à la création du compte, elle entre dans le contexte de ses
    -- chiffrés : un numéro de compte se réattribue, une graine non.
    graine        TEXT NOT NULL DEFAULT (lower(hex(randomblob(16))))
);

-- Sessions applicatives (token cookie)
-- Le numéro de cette base, tiré au hasard à sa naissance par `Db::migrate()` : il
-- entre dans le contexte de chaque chiffré, pour qu'un blob d'une base effacée ne
-- s'ouvre pas dans la suivante, dont les comptes repartent de 1. Une seule ligne.
CREATE TABLE IF NOT EXISTS lab_generation (
    id      INTEGER PRIMARY KEY CHECK (id = 1),
    valeur  TEXT NOT NULL,
    nee_le  INTEGER NOT NULL          -- ce qui est plus ancien a été écrit sans ce numéro
);

-- Les migrations qui ne doivent jouer qu'une fois, et dont la trace évite qu'elles
-- réparent en silence ce qu'un chemin régressé abîmerait de nouveau.
CREATE TABLE IF NOT EXISTS lab_migrations (
    nom      TEXT PRIMARY KEY,
    faite_le INTEGER NOT NULL,
    valeur   TEXT                     -- ce que la migration a fixé, quand il faut pouvoir le vérifier
);

CREATE TABLE IF NOT EXISTS app_sessions (
    id          INTEGER PRIMARY KEY AUTOINCREMENT,
    account_id  INTEGER NOT NULL,
    token       TEXT UNIQUE NOT NULL,      -- empreinte du jeton (Db::empreinteJeton), jamais le jeton du cookie
    created_at  INTEGER NOT NULL,
    FOREIGN KEY (account_id) REFERENCES accounts(id) ON DELETE CASCADE
);
CREATE INDEX IF NOT EXISTS idx_app_sessions_token ON app_sessions(token);

-- Rate-limit login (anti-bruteforce applicatif)
CREATE TABLE IF NOT EXISTS login_attempts (
    id           INTEGER PRIMARY KEY AUTOINCREMENT,
    username     TEXT,
    success      INTEGER NOT NULL,
    ip           TEXT,
    attempted_at INTEGER NOT NULL
);
CREATE INDEX IF NOT EXISTS idx_login_attempts ON login_attempts(username, attempted_at);
-- Le frein par adresse filtre sur `ip`, que l'index ci-dessus ne couvre pas : il
-- balayait la table entière à chaque connexion, chaque récupération et chaque
-- ouverture de dossier — une table que ces mêmes appels font grossir.
CREATE INDEX IF NOT EXISTS idx_login_attempts_ip ON login_attempts(ip, attempted_at);

-- Forum : sujets
CREATE TABLE IF NOT EXISTS threads (
    id          INTEGER PRIMARY KEY AUTOINCREMENT,
    account_id  INTEGER NOT NULL,
    titre       TEXT NOT NULL,
    categorie   TEXT NOT NULL DEFAULT 'general',  -- general / libre / rgpd / autohebergement / crypto
    created_at  INTEGER NOT NULL,
    FOREIGN KEY (account_id) REFERENCES accounts(id) ON DELETE CASCADE
);
CREATE INDEX IF NOT EXISTS idx_threads_cat ON threads(categorie, created_at);

-- Forum : messages (posts)
CREATE TABLE IF NOT EXISTS posts (
    id          INTEGER PRIMARY KEY AUTOINCREMENT,
    thread_id   INTEGER NOT NULL,
    account_id  INTEGER NOT NULL,
    contenu     TEXT NOT NULL,
    created_at  INTEGER NOT NULL,
    FOREIGN KEY (thread_id) REFERENCES threads(id) ON DELETE CASCADE,
    FOREIGN KEY (account_id) REFERENCES accounts(id) ON DELETE CASCADE
);
CREATE INDEX IF NOT EXISTS idx_posts_thread ON posts(thread_id, created_at);

-- Messages privés — contenu CHIFFRÉ at-rest (XChaCha20-Poly1305 via SelfDataGuard Primitives).
-- Un dump SQL ne révèle QUE le ciphertext : illisible sans la blind key serveur.
CREATE TABLE IF NOT EXISTS dm (
    id            INTEGER PRIMARY KEY AUTOINCREMENT,
    sender_id     INTEGER NOT NULL,
    recipient_id  INTEGER NOT NULL,
    ciphertext    TEXT NOT NULL,         -- blob SelfDataGuard — JAMAIS de plaintext
    created_at    INTEGER NOT NULL,
    lu            INTEGER NOT NULL DEFAULT 0,
    FOREIGN KEY (sender_id) REFERENCES accounts(id) ON DELETE CASCADE,
    FOREIGN KEY (recipient_id) REFERENCES accounts(id) ON DELETE CASCADE
);
CREATE INDEX IF NOT EXISTS idx_dm_recipient ON dm(recipient_id, created_at);
-- La lecture des liens du quorum de SelfModerate : une recherche par sens, quel que soit le volume des messages.
CREATE INDEX IF NOT EXISTS idx_dm_paire ON dm(recipient_id, sender_id, created_at);

-- Blocage des messages privés : entre deux membres dont l'un a bloqué l'autre, l'envoi
-- est refusé, dans les deux sens, et rien n'entre dans `dm` — SelfModerate y lit les
-- liens entre votants, et un message sous blocage en fabriquerait un entre un
-- harceleur et sa victime. Le blocage ne touche jamais l'historique de `dm`.
CREATE TABLE IF NOT EXISTS dm_blocages (
    bloqueur_id INTEGER NOT NULL,
    bloque_id   INTEGER NOT NULL,
    created_at  INTEGER NOT NULL,
    PRIMARY KEY (bloqueur_id, bloque_id),
    FOREIGN KEY (bloqueur_id) REFERENCES accounts(id) ON DELETE CASCADE,
    FOREIGN KEY (bloque_id) REFERENCES accounts(id) ON DELETE CASCADE
);

-- Profil membre — champs perso CHIFFRÉS at-rest (XChaCha20-Poly1305 via SelfDataGuard).
-- Un dump SQL ne révèle que des blobs : aucune donnée personnelle en clair.
CREATE TABLE IF NOT EXISTS profiles (
    account_id   INTEGER PRIMARY KEY,
    ciphertext   TEXT NOT NULL,        -- blob SelfDataGuard du JSON {bio, localisation, lien}
    updated_at   INTEGER NOT NULL,
    FOREIGN KEY (account_id) REFERENCES accounts(id) ON DELETE CASCADE
);

-- SelfModerate — les tables du moteur, jusqu'aux index partiels de `member_moderation`.
-- Leur schéma est celui du module (`bi-self/selfmoderate/src/Schema.php`), que
-- `Moderate::monter()` complète sur une base ancienne. Le lab les crée ici pour
-- leurs clés vers `accounts`, que le module ne pose pas ; `sanity_moderate.php`
-- tient les deux d'accord, clés comprises.

-- Réputation + sanctions par membre
CREATE TABLE IF NOT EXISTS member_moderation (
    account_id     INTEGER PRIMARY KEY,
    reputation     INTEGER NOT NULL DEFAULT 20,
    strikes        INTEGER NOT NULL DEFAULT 0,
    strikes_admin  INTEGER NOT NULL DEFAULT 0,  -- dont des bans d'arbitre : l'acte de début de ban dit d'où vient son palier
    voting_rights  INTEGER NOT NULL DEFAULT 1,
    banned_until   INTEGER NOT NULL DEFAULT 0,
    ban_debut      INTEGER NOT NULL DEFAULT 0,  -- début de la peine en cours : le plancher en dépend
    ban_origine    TEXT,                        -- 'auto' | 'admin'
    ban_motif      TEXT,                        -- le même au journal, au début et à la fin
    needs_review   INTEGER NOT NULL DEFAULT 0,  -- résumé de mod_signaux, tenu par le moteur pour qui lit la base :
    review_reason  TEXT,                        -- un signal à voir existe ; le premier comportement, sinon le dernier état
    convalescent   INTEGER NOT NULL DEFAULT 0,  -- posé sous le seuil du vote, levé au point de départ
    last_regen_at  INTEGER NOT NULL DEFAULT 0,
    vote_muted_until INTEGER NOT NULL DEFAULT 0, -- suspension du droit de vote, à échéance : séparée de
                                                 -- voting_rights, que la convalescence rendrait dès 5 points
    vote_retire_par_id  INTEGER,                -- l'arbitre de la suspension en cours, pour que les autres la voient
    vote_retire_par_nom TEXT,
    vote_retire_motif   TEXT,
    vote_retire_le      INTEGER NOT NULL DEFAULT 0,
    gracie_peine   INTEGER NOT NULL DEFAULT 0,  -- la dernière peine que la grâce a trouvée : elle et celles d'avant ne se contestent plus
    strikes_remis_peine INTEGER NOT NULL DEFAULT 0,  -- la dernière peine qu'a trouvée la remise à zéro des strikes : une issue 2 n'y rend plus de strike
    strikes_repris_le INTEGER NOT NULL DEFAULT 0,  -- l'instant de la montée, pour des strikes d'avant la 0.9.0 sans peine en base : leur remise se compte de là
    gestes         INTEGER NOT NULL DEFAULT 0,  -- les gestes faits sur le compte, que le jeton d'une console porte
    chute_soldee_le INTEGER NOT NULL DEFAULT 0, -- instant de la dernière chute soldée (fin de ban, grâce, levée)
    chute_soldee_vote INTEGER NOT NULL DEFAULT 0, -- identifiant du dernier vote inscrit à ce solde : le quorum ne
                                                  -- lit que les votes d'après, quelle que soit leur date
    soutien_lu_le  INTEGER NOT NULL DEFAULT 0,  -- dernière recherche du quorum tenu par des soutiens :
                                                 -- une par tranche de balayage, que le balayage refait
    updated_at     INTEGER NOT NULL,
    FOREIGN KEY (account_id) REFERENCES accounts(id) ON DELETE CASCADE
);

-- SelfModerate — votes (sur un post OU un membre)
CREATE TABLE IF NOT EXISTS mod_votes (
    id             INTEGER PRIMARY KEY AUTOINCREMENT,
    voter_id       INTEGER NOT NULL,
    target_type    TEXT NOT NULL CHECK (target_type IN ('post','member')),
    target_id      INTEGER NOT NULL,        -- post.id ou account.id
    target_author  INTEGER NOT NULL,        -- account dont la réputation est affectée
    value          INTEGER NOT NULL CHECK (value IN (-1, 1)),
    reason         TEXT,                     -- motif rédigé — obligatoire au downvote
    reason_code    TEXT,                     -- code de la liste de la plateforme
    blocked        INTEGER NOT NULL DEFAULT 0,
    blocked_reason TEXT,
    effet          INTEGER,                  -- ce que le vote a changé à la réputation : 0 s'il a buté sur une
                                             -- borne, remis à 0 quand la réputation revient au départ
    voter_created_at INTEGER,                -- la date de création du votant, gardée au vote : sa classe,
                                             -- récent ou établi, ne dépend plus de son compte
    created_at     INTEGER NOT NULL,
    FOREIGN KEY (voter_id) REFERENCES accounts(id) ON DELETE CASCADE
);
CREATE INDEX IF NOT EXISTS idx_modvotes_target ON mod_votes(target_type, target_id);
CREATE INDEX IF NOT EXISTS idx_modvotes_author ON mod_votes(target_author, created_at);
CREATE UNIQUE INDEX IF NOT EXISTS idx_modvotes_unique ON mod_votes(voter_id, target_type, target_id);

-- SelfModerate — épisodes de meute consignés avant la 0.9.0, une ligne par votant
-- et par cible ; le rang appartient au VOTANT. Seule la grâce y écrit encore : sa
-- ligne efface le rang qui la précède.
CREATE TABLE IF NOT EXISTS mod_pack_flags (
    id            INTEGER PRIMARY KEY AUTOINCREMENT,
    voter_id      INTEGER NOT NULL,
    target_author INTEGER NOT NULL,
    rang          INTEGER NOT NULL,   -- palier atteint par ce votant lors de cet épisode
    action        TEXT NOT NULL,      -- 'avertissement' | 'revue_admin' | 'grace' (rang effacé par un arbitre) ;
                                      -- 'suspension_7j' | 'suspension_30j' ne sont plus posées
    vote_ids      TEXT,               -- JSON des votes annulés, pour que l'admin voie sur quoi on s'appuie
    detected_at   INTEGER NOT NULL,
    FOREIGN KEY (voter_id) REFERENCES accounts(id) ON DELETE CASCADE
);
CREATE INDEX IF NOT EXISTS idx_packflags_voter ON mod_pack_flags(voter_id, detected_at);

-- SelfModerate — une ligne par tranche de `balayagePeriodeSecondes` déjà balayée.
-- Le premier downvote d'une tranche l'insère et balaie tout le site ; les autres
-- la trouvent et ne regardent que leur cible. La clé primaire arbitre deux premiers
-- votes simultanés : la base en refuse un, un seul balaie.
CREATE TABLE IF NOT EXISTS mod_sweeps (
    slot INTEGER PRIMARY KEY   -- intdiv(heure du vote, balayagePeriodeSecondes)
);

-- SelfModerate — l'instant le plus avancé que les écritures du moteur ont inscrit :
-- l'état du site dit quand l'horloge est en deçà (`horloge_en_retard`). Une ligne,
-- celle du site.
CREATE TABLE IF NOT EXISTS mod_horloge (
    id      INTEGER PRIMARY KEY CHECK (id = 1),
    instant INTEGER NOT NULL
);

-- SelfModerate — les signaux OUVERTS à l'arbitre, une ligne par compte et par cause.
-- Un signal clos n'y est plus : un comportement, l'acte qui l'a classé le nomme au
-- journal ; un état tombe avec son état. Un tiers qui recommence sans fin fait monter
-- `occurrences`, il n'ajoute pas de ligne.
CREATE TABLE IF NOT EXISTS mod_signaux (
    id          INTEGER PRIMARY KEY AUTOINCREMENT,  -- jamais réutilisé : un geste nomme l'instance qu'il a vue
    account_id  INTEGER NOT NULL,
    cause       TEXT NOT NULL,     -- état : 'reputation_zero' | 'ban_auto' | 'journal_en_panne' |
                                   -- 'ban_en_attente' | 'droit_de_vote_perdu' | 'perte_du_vote_due' |
                                   -- 'ban_sans_fin' | 'chute_sans_quorum' | 'quorum_tenu' ; comportement :
                                   -- 'salve_rapide' | 'votant_etendu' | 'comptes_recents' | 'bans_arbitre' ;
                                   -- avant la 0.9.0 : 'levee_en_attente' (état), 'meute_recidive' et
                                   -- 'votants_tronques' (comportements) ;
                                   -- 'signal_anterieur' : une case ouverte sans cause, reprise à la migration
    ouvert_le   INTEGER NOT NULL,
    derniere_le INTEGER NOT NULL,  -- dernière occurrence comptée ; pour `journal_en_panne`, le dernier refus
    occurrences INTEGER NOT NULL DEFAULT 1,
    detections  INTEGER NOT NULL DEFAULT 1,  -- chaque détection qui peut porter un vote neuf, et chaque
                                             -- occurrence comptée : un geste fondé sur l'affichage
                                             -- d'avant refuse dès qu'elle a bougé
    vu_le       INTEGER,           -- un état vu par l'arbitre, qui court encore : hors de la file
    FOREIGN KEY (account_id) REFERENCES accounts(id) ON DELETE CASCADE
);
CREATE UNIQUE INDEX IF NOT EXISTS idx_signaux_compte ON mod_signaux(account_id, cause);
CREATE INDEX IF NOT EXISTS idx_signaux_file ON mod_signaux(cause, ouvert_le);

-- SelfModerate — l'historique des peines, une ligne écrite au début de chacune.
-- `member_moderation` porte l'état du moment et l'efface à la fin ; ici, la peine
-- reste, avec qui l'a prononcée et comment elle a fini. L'arbitre est copié
-- (identifiant et nom) sans clé étrangère : la trace survit à son compte. Le
-- compte puni, lui, l'emporte : sa suppression efface son historique, et le
-- journal reste la trace.
CREATE TABLE IF NOT EXISTS mod_peines (
    id                INTEGER PRIMARY KEY AUTOINCREMENT,
    account_id        INTEGER NOT NULL,
    origine           TEXT,              -- 'auto' | 'admin' ; NULL : ban d'origine inconnue, repris
    episode           INTEGER NOT NULL,  -- le numéro d'épisode (`strikes`) que la peine a pris
    motif             TEXT,
    arbitre_id        INTEGER,           -- NULL : la machine, ou une reprise
    arbitre_nom       TEXT,
    debut             INTEGER NOT NULL,  -- 0 : début inconnu d'une peine reprise
    echeance_initiale INTEGER NOT NULL,
    echeance          INTEGER NOT NULL,  -- prolongations comprises ; Moderate::SANS_FIN pour un ban sans fin
    decide_le         INTEGER NOT NULL,  -- la dernière décision : le début, ou la dernière prolongation
    decide_par_id     INTEGER,           -- l'arbitre de cette décision ; NULL : la machine, ou une reprise
    decide_par_nom    TEXT,
    prolongations     INTEGER NOT NULL DEFAULT 0,
    fin               INTEGER,           -- NULL tant qu'elle court ; l'échéance quand le temps l'a close
    fin_cause         TEXT,              -- 'echeance' | 'levee' | 'grace' | 'recours' | 'meute_detectee' (avant la 0.9.0) |
                                         -- 'hors_moteur' : fermée par migrerBans(), sa fin réelle inconnue
    fin_arbitre_id    INTEGER,
    fin_arbitre_nom   TEXT,
    reprise           INTEGER NOT NULL DEFAULT 0,  -- 1 : ouverte par migrerBans(), ce que la base ignorait reste inconnu
    FOREIGN KEY (account_id) REFERENCES accounts(id) ON DELETE CASCADE
);
CREATE UNIQUE INDEX IF NOT EXISTS idx_peines_ouverte ON mod_peines(account_id) WHERE fin IS NULL;
CREATE INDEX IF NOT EXISTS idx_peines_compte ON mod_peines(account_id, id);

-- Les causes d'une peine, figées à son début : les votes reçus dont l'effet était
-- négatif. Une copie, sans clé vers `mod_votes` : la remise au départ met l'effet
-- à zéro, un compte supprimé emporte ses votes, la cause reste.
CREATE TABLE IF NOT EXISTS mod_peine_causes (
    peine_id  INTEGER NOT NULL,
    vote_id   INTEGER NOT NULL,
    voter_id  INTEGER NOT NULL,
    effet     INTEGER NOT NULL,
    vote_le   INTEGER NOT NULL,
    PRIMARY KEY (peine_id, vote_id),
    FOREIGN KEY (peine_id) REFERENCES mod_peines(id) ON DELETE CASCADE
);

-- Le recours d'un membre contre sa peine : le premier devant un arbitre (rang 1),
-- le second devant un autre (rang 2), un parcours par fenêtre de six mois ouverte
-- à la dernière décision. Un seul ouvert à la fois par peine.
CREATE TABLE IF NOT EXISTS mod_recours (
    id            INTEGER PRIMARY KEY AUTOINCREMENT,
    peine_id      INTEGER NOT NULL,
    account_id    INTEGER NOT NULL,
    rang          INTEGER NOT NULL CHECK (rang IN (1, 2)),
    fenetre_debut INTEGER NOT NULL,
    depose_le     INTEGER NOT NULL,
    texte         TEXT NOT NULL,
    repondu_le    INTEGER,
    arbitre_id    INTEGER,
    arbitre_nom   TEXT,
    issue         INTEGER CHECK (issue BETWEEN 0 AND 3),  -- 0 rien · 1 reste levé · 2 + strike rendu · 3 + réputation
    reponse       TEXT,
    clos_cause    TEXT CHECK (clos_cause IN ('reponse', 'sans_objet')),
    leve              INTEGER,                   -- ce que la réponse a réellement appliqué
    strike_rendu      INTEGER,
    reputation_rendue INTEGER,
    FOREIGN KEY (peine_id) REFERENCES mod_peines(id) ON DELETE CASCADE,
    FOREIGN KEY (account_id) REFERENCES accounts(id) ON DELETE CASCADE
);
CREATE UNIQUE INDEX IF NOT EXISTS idx_recours_ouvert ON mod_recours(peine_id) WHERE clos_cause IS NULL;
CREATE UNIQUE INDEX IF NOT EXISTS idx_recours_parcours ON mod_recours(peine_id, fenetre_debut, rang);
CREATE INDEX IF NOT EXISTS idx_recours_compte ON mod_recours(account_id, id);
CREATE INDEX IF NOT EXISTS idx_recours_file ON mod_recours(depose_le) WHERE clos_cause IS NULL;

-- Chaque arbitre qui a décidé d'une peine — l'a prononcée ou prolongée — : tous sont
-- récusés au second recours.
CREATE TABLE IF NOT EXISTS mod_peine_decideurs (
    peine_id   INTEGER NOT NULL,
    arbitre_id INTEGER NOT NULL,
    PRIMARY KEY (peine_id, arbitre_id),
    FOREIGN KEY (peine_id) REFERENCES mod_peines(id) ON DELETE CASCADE
);

-- Les arbitres de la modération : la vue que le moteur exige pour signer un geste
-- (`Moderate::arbitres()`), sur la colonne que la console lit pour ouvrir ses pages.
-- SQLite ne lit ses colonnes qu'à l'usage : une base ancienne la reçoit avant
-- `is_admin`, que `Db` lui ajoute ensuite, et avant tout geste.
CREATE VIEW IF NOT EXISTS arbitres AS SELECT id AS account_id FROM accounts WHERE is_admin = 1;

-- Les listes de l'arbitre et `bansEnCours()` filtrent sur ces colonnes ; le
-- balayage, qui lit aussi la convalescence, parcourt la table.
CREATE INDEX IF NOT EXISTS idx_modmod_revue ON member_moderation(account_id) WHERE needs_review = 1;
CREATE INDEX IF NOT EXISTS idx_modmod_ban ON member_moderation(banned_until) WHERE banned_until > 0;

-- Rapports red team — soumis via formulaire public. Le corps du rapport
-- (titre, description, repro, contact) est chiffré en PGP dans le navigateur :
-- la base ne révèle qu'un message PGP. handle/severity/target restent en clair (tri + hall of fame).
-- L'IP n'est jamais stockée en clair : seulement un HMAC (rate-limit anti-spam).
CREATE TABLE IF NOT EXISTS redteam_reports (
    id          INTEGER PRIMARY KEY AUTOINCREMENT,
    handle      TEXT,                              -- pseudo public (hall of fame), peut être vide
    severity    TEXT NOT NULL DEFAULT 'info',      -- info|faible|moyen|eleve|critique
    target      TEXT,                              -- scénario ciblé (memo|auth|dm|moderation|web|autre)
    ciphertext  TEXT NOT NULL,                     -- message PGP armuré, chiffré côté client — jamais le rapport en clair
    status      TEXT NOT NULL DEFAULT 'nouveau',   -- nouveau|valide|rejete
    ip_hash     TEXT,                              -- HMAC-SHA256 de l'IP (rate-limit), jamais l'IP en clair
    created_at  INTEGER NOT NULL,
    graine      TEXT NOT NULL DEFAULT (lower(hex(randomblob(16))))  -- entre dans le jeton de suivi, comme celle d'un compte
);
CREATE INDEX IF NOT EXISTS idx_redteam_status ON redteam_reports(status, created_at);
CREATE INDEX IF NOT EXISTS idx_redteam_iphash ON redteam_reports(ip_hash, created_at);

-- Coffre E2E du mémo perso (POC chiffrement de bout en bout côté client).
-- Le serveur ne fait AUCUNE crypto : il stocke des blobs opaques produits par le
-- navigateur. Aucune clé, aucun plaintext ne touche jamais le serveur.
--   memo_ct  : le mémo chiffré par une vault_key aléatoire (AES-256-GCM)
--   wrap_pw  : la vault_key chiffrée par la clé dérivée du PASSWORD (enveloppe A)
--   wrap_rec : la vault_key chiffrée par la clé dérivée de la PASSPHRASE (enveloppe B)
-- Tous les champs *_ct/*_iv sont en base64. kdf_salt : le sel (16 octets) ; kdf : les
-- paramètres Argon2id du scellement, en JSON. kdf_iter ne sert plus et vaut 0.
CREATE TABLE IF NOT EXISTS memo_vault (
    account_id   INTEGER PRIMARY KEY,
    kdf_salt     TEXT NOT NULL,
    kdf_iter     INTEGER NOT NULL,
    kdf          TEXT,
    memo_iv      TEXT NOT NULL,
    memo_ct      TEXT NOT NULL,
    wrap_pw_iv   TEXT NOT NULL,
    wrap_pw_ct   TEXT NOT NULL,
    wrap_rec_iv  TEXT NOT NULL,
    wrap_rec_ct  TEXT NOT NULL,
    updated_at   INTEGER NOT NULL,
    FOREIGN KEY (account_id) REFERENCES accounts(id) ON DELETE CASCADE
);

-- ─────────────────────────────────────────────────────────────────────────────
-- Litiges — niveau 3, escalade humaine.
--
-- Aucun secret n'est demandé à ce niveau : le demandeur a tout perdu, lui en
-- réclamer un reviendrait à exiger ce qu'il n'a plus. On collecte un faisceau
-- de FAITS qu'un humain lit, jamais un score — un nombre invite le relecteur à
-- l'entériner au lieu de lire.
--
-- claim_hash : le demandeur n'a par définition aucune session. Le SHA-256 d'un
-- sésame généré dans SON navigateur devient la capability qui protège le fil ;
-- l'identifiant, semi-public, ne doit pas suffire à y lire ni à y écrire.
-- ─────────────────────────────────────────────────────────────────────────────
CREATE TABLE IF NOT EXISTS disputes (
    id              INTEGER PRIMARY KEY AUTOINCREMENT,
    dispute_number  TEXT UNIQUE NOT NULL,          -- LIT-XXXX (non énumérable)
    account_id      INTEGER NOT NULL,
    status          TEXT NOT NULL DEFAULT 'open',  -- open|awaiting_admin|accepted|refused|closed
    refusal_count   INTEGER NOT NULL DEFAULT 0,
    signals_json    TEXT,                          -- faisceau de faits bruts pour l'admin (jamais un score chiffré)
    claim_hash      TEXT,                          -- SHA-256 du sésame généré côté demandeur (autorise le fil)
    expires_at      INTEGER,                       -- TTL de la capability (défaut +24h)
    init_collisions INTEGER NOT NULL DEFAULT 0,    -- inits concurrentes = signal multi-demandeur
    source_ip       TEXT,
    submitted_at    INTEGER NOT NULL DEFAULT 0,    -- dernier dépôt de réponses
    decided_at      INTEGER,                       -- quand un arbitre a tranché
    decided_by      TEXT,                          -- et qui
    -- Toute colonne vit aux DEUX endroits : ici pour les bancs, qui montent
    -- leur base depuis ce fichier seul, et dans `db.php` pour une base en
    -- service, qui ne relit pas ce fichier.
    abandonne_par   TEXT,                          -- qui a clos sans compter
    abandonne_le    INTEGER,                       -- et quand
    created_at      INTEGER NOT NULL,
    updated_at      INTEGER NOT NULL,
    FOREIGN KEY (account_id) REFERENCES accounts(id) ON DELETE CASCADE
);

-- Gel de PROCÉDURE, posé par un arbitre. Il ne touche jamais au compte : un
-- refus dit « ce demandeur ne m'a pas convaincu », pas « ce compte est
-- illégitime ». Sans ce partage, un attaquant incapable de voler un compte
-- pourrait le faire effacer en accumulant des refus.
-- La ligne est gardée après un dégel : les deux gestes ferment une porte ou la
-- rendent, et chacun dit qui l'a fait et quand.
CREATE TABLE IF NOT EXISTS l3_gel (
    account_id   INTEGER PRIMARY KEY REFERENCES accounts(id) ON DELETE CASCADE,
    gele_jusqu_a INTEGER NOT NULL,
    pose_le      INTEGER NOT NULL,
    gele_par     TEXT,                          -- qui a fermé la porte
    degele_par   TEXT,
    degele_le    INTEGER
);

-- Une épreuve du niveau 3 ne se sert qu'une fois : la clé primaire le tient.
CREATE TABLE IF NOT EXISTS l3_epreuves (
    empreinte TEXT PRIMARY KEY,
    expire_at INTEGER NOT NULL
);

-- La fenêtre d'après un niveau 3 : les secrets d'avant la reprise, pour un seul retour.
CREATE TABLE IF NOT EXISTS l3_fenetres (
    account_id      INTEGER PRIMARY KEY REFERENCES accounts(id) ON DELETE CASCADE,
    ouverte_le      INTEGER NOT NULL,
    ferme_le        INTEGER NOT NULL,
    passphrase_hash TEXT,
    recovery_hash   TEXT,
    recovery_salt   TEXT,
    reprise_le      INTEGER,
    close_le        INTEGER,
    close_par       TEXT,
    ticket_niveau3  TEXT
);
CREATE TABLE IF NOT EXISTS l3_tickets (
    ticket     TEXT    PRIMARY KEY,
    account_id INTEGER NOT NULL REFERENCES accounts(id) ON DELETE CASCADE,
    genre      TEXT    NOT NULL,
    emis_le    INTEGER NOT NULL
);
CREATE TABLE IF NOT EXISTS l3_anciens_codes (
    id          INTEGER PRIMARY KEY AUTOINCREMENT,
    account_id  INTEGER NOT NULL REFERENCES accounts(id) ON DELETE CASCADE,
    code_lookup TEXT    NOT NULL,
    code_hash   TEXT    NOT NULL
);
CREATE INDEX IF NOT EXISTS idx_anciens_codes_lookup ON l3_anciens_codes(code_lookup);
CREATE INDEX IF NOT EXISTS idx_disputes_account ON disputes(account_id);
CREATE INDEX IF NOT EXISTS idx_disputes_number ON disputes(dispute_number);
CREATE INDEX IF NOT EXISTS idx_disputes_status ON disputes(status);

-- Fil de discussion du litige. L'admin y confirme l'identité ; sa décision
-- n'ouvre PAS le compte, le propriétaire se ré-enrôle ensuite lui-même.
CREATE TABLE IF NOT EXISTS dispute_messages (
    id         INTEGER PRIMARY KEY AUTOINCREMENT,
    dispute_id INTEGER NOT NULL,
    sender     TEXT NOT NULL,                       -- user | admin
    body       TEXT NOT NULL,
    created_at INTEGER NOT NULL,
    FOREIGN KEY (dispute_id) REFERENCES disputes(id) ON DELETE CASCADE
);
CREATE INDEX IF NOT EXISTS idx_dispute_msg ON dispute_messages(dispute_id);

-- ─────────────────────────────────────────────────────────────────────────────
-- Codes de récupération — facteur de possession du niveau 2.
--
-- Deux colonnes pour deux métiers que l'une ne peut pas cumuler :
--   code_lookup = HMAC(code, sel serveur)  → retrouve le compte en O(1) SANS
--                 identifiant, ce qui retire l'oracle d'énumération
--   code_hash   = Argon2id(code)           → résiste à une fuite de la base
-- Argon2id seul imposerait de hacher chaque ligne à 64 Mio pour trouver la
-- correspondance ; HMAC seul tomberait à la première attaque hors ligne.
--
-- ⚠️ Cette table existait en production sans figurer ici : une réinstallation
-- depuis ce fichier produisait un lab où l'inscription plantait.
-- ─────────────────────────────────────────────────────────────────────────────
CREATE TABLE IF NOT EXISTS recovery_codes (
    id          INTEGER PRIMARY KEY AUTOINCREMENT,
    account_id  INTEGER NOT NULL,
    code_lookup TEXT NOT NULL,
    code_hash   TEXT NOT NULL,
    used        INTEGER NOT NULL DEFAULT 0,
    used_at     INTEGER,
    created_at  INTEGER NOT NULL,
    -- La cascade est indispensable : sans elle, supprimer un compte viole la
    -- contrainte et échoue. Toutes les autres tables liées à accounts la
    -- portent ; l'oubli ici faisait échouer la suppression au refus d'un
    -- litige, après que le message annonçant cette suppression avait déjà
    -- été écrit dans le fil.
    FOREIGN KEY (account_id) REFERENCES accounts(id) ON DELETE CASCADE
);
CREATE INDEX IF NOT EXISTS idx_codes_lookup ON recovery_codes(code_lookup);
CREATE INDEX IF NOT EXISTS idx_codes_account ON recovery_codes(account_id, used);

-- ─────────────────────────────────────────────────────────────────────────────
-- Appareil de confiance — facteur de possession alternatif au code, en L2.
--
-- Le navigateur génère une paire ECDSA P-256 à l'enrôlement : seule la clé
-- PUBLIQUE arrive ici. La privée est chiffrée par le mot mémorisé et ne quitte
-- jamais l'appareil, ce qui lie les deux facteurs cryptographiquement : un
-- appareil volé ne signe rien sans le mot.
-- ─────────────────────────────────────────────────────────────────────────────
CREATE TABLE IF NOT EXISTS device_credentials (
    id            INTEGER PRIMARY KEY AUTOINCREMENT,
    account_id    INTEGER NOT NULL,
    credential_id TEXT NOT NULL UNIQUE,  -- id aléatoire, localise le compte (comme un recovery code)
    public_key    TEXT NOT NULL,         -- clé publique ECDSA P-256 (SPKI DER, base64url)
    created_at    INTEGER NOT NULL,
    FOREIGN KEY (account_id) REFERENCES accounts(id) ON DELETE CASCADE
);
CREATE TABLE IF NOT EXISTS device_challenges (
    challenge     TEXT PRIMARY KEY,      -- base64url, usage unique, TTL court
    credential_id TEXT,
    created_at    INTEGER NOT NULL
);
-- La purge des défis expirés tourne en tête de CHAQUE demande de défi : sans cet
-- index elle balaie tout, et son coût croît avec ce que ces demandes accumulent.
CREATE INDEX IF NOT EXISTS idx_device_challenges_date ON device_challenges(created_at);
CREATE INDEX IF NOT EXISTS idx_devcred_cid ON device_credentials(credential_id);
CREATE INDEX IF NOT EXISTS idx_devcred_account ON device_credentials(account_id);

-- Demandes de promotion admin. Un admin ne se promeut pas lui-même : il propose,
-- le SU tranche avec observation obligatoire (`selfrecover-su approve-request`).
--
-- Les comptes sont désignés par leur nom, sans clé étrangère, contrairement au
-- reste du schéma : une décision de gouvernance doit rester lisible après la
-- suppression du compte concerné. La promotion elle-même reste sûre —
-- `approve-request` résout le nom dans `accounts` et échoue s'il a disparu.
CREATE TABLE IF NOT EXISTS admin_requests (
    id                 INTEGER PRIMARY KEY AUTOINCREMENT,
    requester_username TEXT NOT NULL,
    target_username    TEXT NOT NULL,
    reason             TEXT,
    status             TEXT NOT NULL DEFAULT 'pending',  -- pending|approved|rejected
    su_note            TEXT,                             -- observation du SU, obligatoire à la décision
    created_at         INTEGER NOT NULL,
    decided_at         INTEGER
);
CREATE INDEX IF NOT EXISTS idx_admin_requests_status ON admin_requests(status);

-- Drapeaux du challenge : validation immédiate et premier sang.
-- 🔑 La valeur d'un drapeau ne vit JAMAIS ici, seulement son empreinte HMAC-SHA256
-- clée par le secret d'instance. Un dump de cette table ne rend donc pas les
-- drapeaux et ne permet pas de les retrouver hors ligne, contrairement à un
-- SHA-256 nu qui tomberait au dictionnaire dès que le format est connu.
CREATE TABLE IF NOT EXISTS flag_digests (
    code     TEXT PRIMARY KEY,          -- FLAG-DM | FLAG-E2E
    digest   TEXT NOT NULL,             -- HMAC-SHA256(drapeau, secret d'instance)
    pose_le  INTEGER NOT NULL
);

-- Une capture par ligne. Le pseudo est libre : on peut gagner sans se nommer.
-- Le premier sang se lit d'un MIN(captured_at), il ne se stocke pas — un drapeau
-- re-posé ne doit pas laisser deux « premiers ».
CREATE TABLE IF NOT EXISTS flag_captures (
    id          INTEGER PRIMARY KEY AUTOINCREMENT,
    code        TEXT NOT NULL,
    handle      TEXT,                   -- pseudo public, peut être vide
    ip_hash     TEXT,                   -- HMAC-SHA256 de l'IP (frein), jamais l'IP en clair
    captured_at INTEGER NOT NULL
);
CREATE INDEX IF NOT EXISTS idx_flag_captures_code ON flag_captures(code, captured_at);
CREATE INDEX IF NOT EXISTS idx_flag_captures_iphash ON flag_captures(ip_hash, captured_at);
