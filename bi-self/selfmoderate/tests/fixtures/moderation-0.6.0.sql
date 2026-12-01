-- Le schéma de modération de la 0.6.0, tel que le lab le créait : les ordres de
-- `git show selfmoderate-v0.6.0:demo/lab/schema.sql` qui visent `member_moderation` et
-- les tables `mod_*`, recopiés sans retouche, commentaires compris.

CREATE TABLE IF NOT EXISTS member_moderation (
    account_id     INTEGER PRIMARY KEY,
    reputation     INTEGER NOT NULL DEFAULT 20,
    strikes        INTEGER NOT NULL DEFAULT 0,
    voting_rights  INTEGER NOT NULL DEFAULT 1,
    banned_until   INTEGER NOT NULL DEFAULT 0,
    ban_debut      INTEGER NOT NULL DEFAULT 0,  -- début de la peine en cours : le plancher en dépend
    ban_origine    TEXT,                        -- 'auto' | 'admin' — seul un ban 'auto' se lève sur meute détectée
    ban_motif      TEXT,                        -- le même au journal, au début et à la fin
    needs_review   INTEGER NOT NULL DEFAULT 0,  -- signalé à un admin
    review_reason  TEXT,                        -- état : 'reputation_zero' | 'ban_auto' ; comportement :
                                                -- 'salve_rapide' | 'meute_recidive' | 'votants_tronques' | 'votant_etendu' ;
                                                -- 'journal_en_panne' : une fin de peine attend sa trace
    convalescent   INTEGER NOT NULL DEFAULT 0,  -- posé sous le seuil du vote, levé au point de départ
    last_regen_at  INTEGER NOT NULL DEFAULT 0,
    vote_muted_until INTEGER NOT NULL DEFAULT 0, -- suspension du droit de vote, à échéance : séparée de
                                                 -- voting_rights, que la convalescence rendrait dès 5 points
    updated_at     INTEGER NOT NULL,
    FOREIGN KEY (account_id) REFERENCES accounts(id) ON DELETE CASCADE
);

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
    created_at     INTEGER NOT NULL,
    FOREIGN KEY (voter_id) REFERENCES accounts(id) ON DELETE CASCADE
);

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

CREATE TABLE IF NOT EXISTS mod_sweeps (
    slot INTEGER PRIMARY KEY   -- intdiv(heure du vote, balayagePeriodeSecondes)
);

CREATE INDEX IF NOT EXISTS idx_modvotes_target ON mod_votes(target_type, target_id);

CREATE INDEX IF NOT EXISTS idx_modvotes_author ON mod_votes(target_author, created_at);

CREATE UNIQUE INDEX IF NOT EXISTS idx_modvotes_unique ON mod_votes(voter_id, target_type, target_id);

CREATE INDEX IF NOT EXISTS idx_packflags_voter ON mod_pack_flags(voter_id, detected_at);
