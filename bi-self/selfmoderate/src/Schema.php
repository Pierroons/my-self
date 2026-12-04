<?php

/**
 * Le schéma du moteur, décrit à un seul endroit : ses tables, les colonnes
 * qu'il a ajoutées depuis la 0.6, ses index. `Moderate::monter()` le pose et le
 * complète ; le moteur le vérifie à la première écriture d'une connexion.
 *
 * Les tables n'ont aucune clé vers `accounts`, que l'hôte peut exposer par une
 * vue. Un hôte qui veut ses clés crée ses tables lui-même, avant `monter()`,
 * et doit alors les reprises (`migrerSignaux()`, `migrerBans()`).
 *
 * Tout se lit dans la base principale : une table du moteur temporaire ou
 * attachée est un refus, pas un objet à compléter.
 *
 * @internal
 */

declare(strict_types=1);

namespace Pierroons\SelfModerate;

use PDO;

final class Schema
{
    /** Chaque table, ses colonnes dans l'ordre où elles se créent. */
    private const TABLES = [
        'member_moderation' => [
            'account_id'        => 'INTEGER PRIMARY KEY',
            'reputation'        => 'INTEGER NOT NULL DEFAULT 20',
            'strikes'           => 'INTEGER NOT NULL DEFAULT 0',
            'strikes_admin'     => 'INTEGER NOT NULL DEFAULT 0',
            'voting_rights'     => 'INTEGER NOT NULL DEFAULT 1',
            'banned_until'      => 'INTEGER NOT NULL DEFAULT 0',
            'ban_debut'         => 'INTEGER NOT NULL DEFAULT 0',
            'ban_origine'       => 'TEXT',
            'ban_motif'         => 'TEXT',
            'needs_review'      => 'INTEGER NOT NULL DEFAULT 0',
            'review_reason'     => 'TEXT',
            'convalescent'      => 'INTEGER NOT NULL DEFAULT 0',
            'last_regen_at'     => 'INTEGER NOT NULL DEFAULT 0',
            'vote_muted_until'  => 'INTEGER NOT NULL DEFAULT 0',
            'vote_retire_par_id'  => 'INTEGER',
            'vote_retire_par_nom' => 'TEXT',
            'vote_retire_motif'   => 'TEXT',
            'vote_retire_le'      => 'INTEGER NOT NULL DEFAULT 0',
            'gracie_peine'      => 'INTEGER NOT NULL DEFAULT 0',
            'strikes_remis_peine' => 'INTEGER NOT NULL DEFAULT 0',
            'strikes_repris_le' => 'INTEGER NOT NULL DEFAULT 0',
            'gestes'            => 'INTEGER NOT NULL DEFAULT 0',
            'chute_soldee_le'   => 'INTEGER NOT NULL DEFAULT 0',
            'chute_soldee_vote' => 'INTEGER NOT NULL DEFAULT 0',
            'soutien_lu_le'     => 'INTEGER NOT NULL DEFAULT 0',
            'updated_at'        => 'INTEGER NOT NULL',
        ],
        'mod_votes' => [
            'id'               => 'INTEGER PRIMARY KEY AUTOINCREMENT',
            'voter_id'         => 'INTEGER NOT NULL',
            'target_type'      => "TEXT NOT NULL CHECK (target_type IN ('post','member'))",
            'target_id'        => 'INTEGER NOT NULL',
            'target_author'    => 'INTEGER NOT NULL',
            'value'            => 'INTEGER NOT NULL CHECK (value IN (-1, 1))',
            'reason'           => 'TEXT',
            'reason_code'      => 'TEXT',
            'blocked'          => 'INTEGER NOT NULL DEFAULT 0',
            'blocked_reason'   => 'TEXT',
            'effet'            => 'INTEGER',
            'voter_created_at' => 'INTEGER',
            'created_at'       => 'INTEGER NOT NULL',
        ],
        'mod_pack_flags' => [
            'id'            => 'INTEGER PRIMARY KEY AUTOINCREMENT',
            'voter_id'      => 'INTEGER NOT NULL',
            'target_author' => 'INTEGER NOT NULL',
            'rang'          => 'INTEGER NOT NULL',
            'action'        => 'TEXT NOT NULL',
            'vote_ids'      => 'TEXT',
            'detected_at'   => 'INTEGER NOT NULL',
        ],
        'mod_sweeps' => [
            'slot' => 'INTEGER PRIMARY KEY',
        ],
        'mod_horloge' => [
            'id'      => 'INTEGER PRIMARY KEY CHECK (id = 1)',
            'instant' => 'INTEGER NOT NULL',
        ],
        'mod_signaux' => [
            'id'          => 'INTEGER PRIMARY KEY AUTOINCREMENT',
            'account_id'  => 'INTEGER NOT NULL',
            'cause'       => 'TEXT NOT NULL',
            'ouvert_le'   => 'INTEGER NOT NULL',
            'derniere_le' => 'INTEGER NOT NULL',
            'occurrences' => 'INTEGER NOT NULL DEFAULT 1',
            'detections'  => 'INTEGER NOT NULL DEFAULT 1',
            'vu_le'       => 'INTEGER',
        ],
        'mod_peines' => [
            'id'                => 'INTEGER PRIMARY KEY AUTOINCREMENT',
            'account_id'        => 'INTEGER NOT NULL',
            'origine'           => 'TEXT',
            'episode'           => 'INTEGER NOT NULL',
            'motif'             => 'TEXT',
            'arbitre_id'        => 'INTEGER',
            'arbitre_nom'       => 'TEXT',
            'debut'             => 'INTEGER NOT NULL',
            'echeance_initiale' => 'INTEGER NOT NULL',
            'echeance'          => 'INTEGER NOT NULL',
            'decide_le'         => 'INTEGER NOT NULL',
            'decide_par_id'     => 'INTEGER',
            'decide_par_nom'    => 'TEXT',
            'prolongations'     => 'INTEGER NOT NULL DEFAULT 0',
            'fin'               => 'INTEGER',
            'fin_cause'         => 'TEXT',
            'fin_arbitre_id'    => 'INTEGER',
            'fin_arbitre_nom'   => 'TEXT',
            'reprise'           => 'INTEGER NOT NULL DEFAULT 0',
        ],
        'mod_peine_causes' => [
            'peine_id' => 'INTEGER NOT NULL',
            'vote_id'  => 'INTEGER NOT NULL',
            'voter_id' => 'INTEGER NOT NULL',
            'effet'    => 'INTEGER NOT NULL',
            'vote_le'  => 'INTEGER NOT NULL',
        ],
        // Un recours par ligne : le premier devant un arbitre (rang 1), le second
        // devant un autre (rang 2). `fenetre_debut` est l'instant où s'ouvre la
        // fenêtre de six mois qui le porte : la dernière décision sur la peine, plus
        // autant de fenêtres pleines que la peine en a déjà courues.
        'mod_recours' => [
            'id'            => 'INTEGER PRIMARY KEY AUTOINCREMENT',
            'peine_id'      => 'INTEGER NOT NULL',
            'account_id'    => 'INTEGER NOT NULL',
            'rang'          => 'INTEGER NOT NULL CHECK (rang IN (1, 2))',
            'fenetre_debut' => 'INTEGER NOT NULL',
            'depose_le'     => 'INTEGER NOT NULL',
            'texte'         => 'TEXT NOT NULL',
            'repondu_le'    => 'INTEGER',
            'arbitre_id'    => 'INTEGER',
            'arbitre_nom'   => 'TEXT',
            'issue'         => 'INTEGER CHECK (issue BETWEEN 0 AND 3)',
            'reponse'       => 'TEXT',
            'clos_cause'    => "TEXT CHECK (clos_cause IN ('reponse', 'sans_objet'))",
            // Ce que la réponse a réellement appliqué : rien de ce qui était déjà
            // accordé, ou déjà à zéro, ne s'y compte.
            'leve'              => 'INTEGER',
            'strike_rendu'      => 'INTEGER',
            'reputation_rendue' => 'INTEGER',
        ],
        // Chaque arbitre qui a décidé d'une peine — l'a prononcée ou prolongée — : tous
        // sont récusés au second recours.
        'mod_peine_decideurs' => [
            'peine_id'   => 'INTEGER NOT NULL',
            'arbitre_id' => 'INTEGER NOT NULL',
        ],
    ];

    /** Les contraintes de table, là où une table en porte. */
    private const CONTRAINTES = [
        'mod_peine_causes' => [
            'PRIMARY KEY (peine_id, vote_id)',
            'FOREIGN KEY (peine_id) REFERENCES mod_peines(id) ON DELETE CASCADE',
        ],
        'mod_recours' => [
            'FOREIGN KEY (peine_id) REFERENCES mod_peines(id) ON DELETE CASCADE',
        ],
        'mod_peine_decideurs' => [
            'PRIMARY KEY (peine_id, arbitre_id)',
            'FOREIGN KEY (peine_id) REFERENCES mod_peines(id) ON DELETE CASCADE',
        ],
    ];

    /** Les colonnes ajoutées depuis la 0.6 : celles qu'une table plus ancienne reçoit. */
    private const AJOUTEES = [
        'member_moderation' => [
            'strikes_admin', 'chute_soldee_le', 'chute_soldee_vote', 'soutien_lu_le',
            'vote_retire_par_id', 'vote_retire_par_nom', 'vote_retire_motif', 'vote_retire_le', 'gracie_peine', 'strikes_remis_peine',
            'strikes_repris_le', 'gestes',
        ],
        'mod_votes'         => ['voter_created_at'],
    ];

    /** Les tables que la 0.6 portait déjà : une autre colonne qui y manque dit une base plus ancienne. */
    private const DE_LA_0_6 = ['member_moderation', 'mod_votes', 'mod_pack_flags', 'mod_sweeps'];

    /** Les index, par leur nom : table, colonnes, unicité, filtre d'un index partiel. */
    private const INDEX = [
        'idx_modvotes_target' => ['mod_votes', ['target_type', 'target_id'], false, null],
        'idx_modvotes_author' => ['mod_votes', ['target_author', 'created_at'], false, null],
        'idx_modvotes_unique' => ['mod_votes', ['voter_id', 'target_type', 'target_id'], true, null],
        'idx_packflags_voter' => ['mod_pack_flags', ['voter_id', 'detected_at'], false, null],
        'idx_signaux_compte'  => ['mod_signaux', ['account_id', 'cause'], true, null],
        'idx_signaux_file'    => ['mod_signaux', ['cause', 'ouvert_le'], false, null],
        'idx_peines_ouverte'  => ['mod_peines', ['account_id'], true, 'fin IS NULL'],
        'idx_peines_compte'   => ['mod_peines', ['account_id', 'id'], false, null],
        'idx_recours_ouvert'  => ['mod_recours', ['peine_id'], true, 'clos_cause IS NULL'],
        'idx_recours_parcours' => ['mod_recours', ['peine_id', 'fenetre_debut', 'rang'], true, null],
        'idx_recours_compte'  => ['mod_recours', ['account_id', 'id'], false, null],
        'idx_recours_file'    => ['mod_recours', ['depose_le'], false, 'clos_cause IS NULL'],
        'idx_modmod_revue'    => ['member_moderation', ['account_id'], false, 'needs_review = 1'],
        'idx_modmod_ban'      => ['member_moderation', ['banned_until'], false, 'banned_until > 0'],
    ];

    /**
     * L'état du schéma dans la base principale, lu sans rien écrire : les tables
     * présentes, ce qu'il reste à faire dans l'ordre où cela se fait — les tables,
     * puis les colonnes, dont le remplissage peut lire une table créée dans la même
     * passe, puis les index —, et ce que `monter()` refuse de toucher. Les noms se
     * comparent sans la casse, comme SQLite les compare.
     *
     * @return array{
     *     presentes: list<string>,
     *     a_faire: list<array{etape: string, objet: string, sql: string}>,
     *     refus: list<array{objet: string, detail: string}>
     * }
     */
    public static function lire(PDO $pdo): array
    {
        $tables = array_keys(self::TABLES);
        $noms   = [...$tables, ...array_keys(self::INDEX)];
        $dans   = static fn (array $noms): string => implode(', ', array_fill(0, count($noms), '?'));
        // Un déclencheur a son propre espace de noms : lu ici, il prendrait la place de la table
        // qui porte le sien. Une table ou une vue temporaire, elle, recouvre celle de `main` pour
        // toute écriture sans schéma.
        $maitre = $doubles = [];
        foreach (self::lignes(
            $pdo,
            "SELECT 'main' AS base, type, name, tbl_name, sql FROM main.sqlite_master
              WHERE type IN ('table', 'view', 'index') AND lower(name) IN (" . $dans($noms) . ")
              UNION ALL
             SELECT 'temp', type, name, tbl_name, NULL FROM sqlite_temp_master
              WHERE type IN ('table', 'view') AND lower(name) IN (" . $dans($tables) . ')',
            [...$noms, ...$tables]
        ) as $l) {
            if ($l['base'] === 'temp') {
                $doubles[] = strtolower((string) $l['name']);
            } else {
                $maitre[strtolower((string) $l['name'])] = $l;
            }
        }
        // Une colonne `NOT NULL` sans défaut refuse toute ligne que le moteur inscrit sans
        // la nommer. `DEFAULT NULL` n'est pas un défaut ; la seule colonne qui s'en passe
        // est l'alias du rowid, l'unique clé primaire déclarée `INTEGER`. Une colonne
        // générée n'est pas lue ici : son refus lève à l'écriture (`ensureRow()`).
        $colonnes = $candidates = $cles = [];
        foreach (self::lignes(
            $pdo,
            "SELECT m.name AS t, p.name AS c, p.type AS y, p.\"notnull\" AS n, p.dflt_value AS d, p.pk AS k
               FROM main.sqlite_master m, pragma_table_info(m.name, 'main') p
              WHERE m.type = 'table' AND lower(m.name) IN (" . $dans($tables) . ')',
            $tables
        ) as $l) {
            $table = strtolower((string) $l['t']);
            $colonnes[$table][] = strtolower((string) $l['c']);
            if ((int) $l['k'] > 0) {
                $cles[$table] = ($cles[$table] ?? 0) + 1;
            }
            if ((int) $l['n'] === 1 && ($l['d'] === null || preg_match('/^[\s(]*NULL[\s)]*$/i', (string) $l['d']) === 1)) {
                $candidates[$table][] = $l;
            }
        }
        $sansDefaut = [];
        foreach ($candidates as $table => $lues) {
            // Une table `WITHOUT ROWID` n'a pas de rowid, et `INTEGER PRIMARY KEY DESC` n'en est pas l'alias.
            $creation  = self::sansCommentaires((string) ($maitre[$table]['sql'] ?? ''));
            $sansRowid = preg_match('/\)\s*WITHOUT\s+ROWID\b/i', $creation) === 1;
            foreach ($lues as $l) {
                $aliasDuRowid = (int) $l['k'] === 1 && $cles[$table] === 1 && strtoupper(trim((string) $l['y'])) === 'INTEGER';
                $aliasDuRowid = $aliasDuRowid && !$sansRowid && !self::cleDecroissante($creation, (string) $l['c']);
                if (!$aliasDuRowid) {
                    $sansDefaut[$table][] = strtolower((string) $l['c']);
                }
            }
        }
        $index = [];
        foreach (self::lignes(
            $pdo,
            "SELECT l.name AS i, l.\"unique\" AS u, l.partial AS p, x.name AS c
               FROM main.sqlite_master m, pragma_index_list(m.name, 'main') l, pragma_index_info(l.name, 'main') x
              WHERE m.type = 'table' AND lower(m.name) IN (" . $dans($tables) . ')
              ORDER BY l.name, x.seqno',
            $tables
        ) as $l) {
            $nom = strtolower((string) $l['i']);
            $index[$nom]['unique']     = (int) $l['u'] === 1;
            $index[$nom]['partiel']    = (int) $l['p'] === 1;
            $index[$nom]['colonnes'][] = strtolower((string) $l['c']);
        }

        $presentes = $completes = $creer = $ajouter = $indexer = $refus = [];
        foreach (self::TABLES as $table => $declarees) {
            $objet = $maitre[$table] ?? null;
            if ($objet === null) {
                $ou = self::ailleurs($pdo, $table);
                if ($ou !== null) {
                    $refus[] = ['objet' => $table, 'detail' => sprintf(
                        'la table « %s » du moteur est dans « %s », hors de la base principale : monter() ne crée ni ne complète rien là',
                        $table,
                        $ou
                    )];
                } else {
                    $creer[] = ['etape' => 'table', 'objet' => $table, 'sql' => self::creation($table)];
                }
                continue;
            }
            if ($objet['type'] !== 'table') {
                $refus[] = ['objet' => $table, 'detail' => sprintf('« %s » existe dans la base principale et n\'est pas une table : le moteur y écrit', $table)];
                continue;
            }
            if (in_array($table, $doubles, true)) {
                $refus[] = ['objet' => $table, 'detail' => sprintf(
                    'la table « %s » du moteur a un double temporaire sur cette connexion : une écriture sans schéma y partirait, et se perdrait avec elle',
                    $table
                )];
            }
            $presentes[] = $table;
            $inconnues   = [];
            foreach ($declarees as $colonne => $declaration) {
                if (in_array($colonne, $colonnes[$table] ?? [], true)) {
                    continue;
                }
                if (in_array($colonne, self::AJOUTEES[$table] ?? [], true)) {
                    $ajouter[] = [
                        'etape' => 'colonne',
                        'objet' => $table . '.' . $colonne,
                        'sql'   => sprintf('ALTER TABLE main.%s ADD COLUMN %s %s', $table, $colonne, $declaration),
                    ];
                    continue;
                }
                $inconnues[] = $colonne;
            }
            if ($inconnues !== []) {
                $refus[] = ['objet' => $table, 'detail' => sprintf(
                    in_array($table, self::DE_LA_0_6, true)
                        ? 'la table « %s » n\'a pas « %s », que la 0.6 portait déjà : la base est plus ancienne, monte-la d\'abord jusqu\'à la 0.6'
                        : 'la table « %s » n\'a pas « %s » : elle a été créée hors du moteur, incomplète',
                    $table,
                    implode(' », « ', $inconnues)
                )];
            } else {
                $completes[] = $table;
            }
            $deLHote = array_values(array_diff($sansDefaut[$table] ?? [], array_keys($declarees)));
            if ($deLHote !== []) {
                $refus[] = ['objet' => $table, 'detail' => sprintf(
                    'la table « %s » porte « %s », hors du schéma du moteur, NOT NULL et sans valeur par défaut : le moteur ne peut pas y inscrire '
                    . 'une ligne — donne-lui un défaut',
                    $table,
                    implode(' », « ', $deLHote)
                )];
            }
            if (str_contains(implode(' ', $declarees), 'AUTOINCREMENT')
                && preg_match('/\bAUTOINCREMENT\b/i', self::sansCommentaires((string) $objet['sql'])) !== 1) {
                $refus[] = ['objet' => $table . '.id', 'detail' => sprintf(
                    '« %s.id » n\'est pas AUTOINCREMENT : un identifiant libéré par une suppression serait rendu à une autre ligne, '
                    . 'et le moteur borne et ordonne par lui',
                    $table
                )];
            }
        }
        foreach (self::INDEX as $nom => [$table, $sur, $unique, $filtre]) {
            $objet = $maitre[$nom] ?? null;
            if ($objet === null) {
                // Sur une table incomplète, les colonnes de l'index peuvent manquer : son refus est déjà rendu.
                $doublons = $unique && in_array($table, $completes, true) ? self::doublons($pdo, $table, $sur, $filtre) : [];
                if ($doublons !== []) {
                    $refus[] = ['objet' => $nom, 'detail' => sprintf(
                        'l\'index unique « %s » ne peut pas être créé : « %s » porte des doublons sur (%s) — %s',
                        $nom,
                        $table,
                        implode(', ', $sur),
                        implode(' ; ', $doublons)
                    )];
                } else {
                    $indexer[] = ['etape' => 'index', 'objet' => $nom, 'sql' => sprintf(
                        'CREATE %sINDEX main.%s ON %s(%s)%s',
                        $unique ? 'UNIQUE ' : '',
                        $nom,
                        $table,
                        implode(', ', $sur),
                        $filtre !== null ? ' WHERE ' . $filtre : ''
                    )];
                }
                continue;
            }
            $lu = $index[$nom] ?? null;
            $conforme = $objet['type'] === 'index' && strtolower((string) $objet['tbl_name']) === $table && $lu !== null
                && $lu['colonnes'] === $sur && $lu['unique'] === $unique && $lu['partiel'] === ($filtre !== null)
                && self::filtreDe((string) $objet['sql'], $table) === self::filtreNormal($filtre, $table);
            if (!$conforme) {
                $refus[] = ['objet' => $nom, 'detail' => sprintf(
                    '« %s » existe avec une autre définition que celle du moteur (%s%s(%s)%s) : retire-le ou renomme-le, monter() pose le sien',
                    $nom,
                    $unique ? 'unique, ' : '',
                    $table,
                    implode(', ', $sur),
                    $filtre !== null ? ' WHERE ' . $filtre : ''
                )];
            }
        }

        return ['presentes' => $presentes, 'a_faire' => [...$creer, ...$ajouter, ...$indexer], 'refus' => $refus];
    }

    /**
     * Ce dont l'absence fausse le moteur sans le faire échouer, ou le fait échouer
     * après un acte déjà inscrit au journal : les tables, les colonnes, les index
     * uniques, et tout refus. Un index de lecture absent ralentit, il ne fausse rien.
     *
     * @param array{a_faire: list<array{etape: string, objet: string}>, refus: list<array{detail: string}>} $lu
     * @return list<string>
     */
    public static function exiges(array $lu): array
    {
        $manque = array_column($lu['refus'], 'detail');
        foreach ($lu['a_faire'] as $etape) {
            if ($etape['etape'] === 'index' && !self::INDEX[$etape['objet']][2]) {
                continue;
            }
            $manque[] = sprintf(match ($etape['etape']) {
                'table'   => 'il manque la table « %s »',
                'colonne' => 'il manque la colonne « %s »',
                default   => 'il manque l\'index unique « %s »',
            }, $etape['objet']);
        }

        return $manque;
    }

    private static function creation(string $table): string
    {
        $lignes = [];
        foreach (self::TABLES[$table] as $colonne => $declaration) {
            $lignes[] = $colonne . ' ' . $declaration;
        }

        return sprintf('CREATE TABLE main.%s (%s)', $table, implode(', ', [...$lignes, ...(self::CONTRAINTES[$table] ?? [])]));
    }

    /** Le schéma, autre que le principal, qui porte un objet de ce nom ; null s'il n'y en a pas. */
    private static function ailleurs(PDO $pdo, string $nom): ?string
    {
        foreach (array_column(self::lignes($pdo, 'PRAGMA database_list'), 'name') as $base) {
            if ($base === 'main') {
                continue;
            }
            $maitre = $base === 'temp' ? 'sqlite_temp_master' : '"' . str_replace('"', '""', (string) $base) . '".sqlite_master';
            if (self::lignes($pdo, "SELECT 1 FROM $maitre WHERE lower(name) = ? LIMIT 1", [$nom]) !== []) {
                return (string) $base;
            }
        }

        return null;
    }

    /**
     * Les premiers groupes de lignes qui interdisent un index unique. Une ligne
     * qui porte un `NULL` n'en est jamais : un index unique en admet plusieurs.
     *
     * @param list<string> $sur
     * @return list<string>
     */
    private static function doublons(PDO $pdo, string $table, array $sur, ?string $filtre): array
    {
        $colonnes = implode(', ', $sur);
        $portees  = implode(' AND ', array_map(static fn (string $c): string => $c . ' IS NOT NULL', $sur));
        $trouves  = [];
        foreach (self::lignes(
            $pdo,
            "SELECT $colonnes, COUNT(*) AS fois FROM main.$table WHERE $portees" . ($filtre !== null ? " AND ($filtre)" : '')
            . " GROUP BY $colonnes HAVING COUNT(*) > 1 LIMIT 3"
        ) as $l) {
            $fois = (int) $l['fois'];
            unset($l['fois']);
            $trouves[] = implode(', ', array_map(static fn (string $c, mixed $v): string => $c . ' = ' . $v, array_keys($l), $l)) . ' (' . $fois . ' lignes)';
        }

        return $trouves;
    }

    /**
     * Le filtre d'un index partiel, tel que la base le garde, ramené à une forme
     * comparable. Il se lit à la parenthèse qui ferme les colonnes, avec ou sans
     * espace : un `WHERE` écrit plus loin, dans une chaîne, n'est pas le filtre.
     */
    private static function filtreDe(string $sql, string $table): string
    {
        return preg_match('/\)\s*WHERE\b(.*)$/is', self::sansCommentaires($sql), $lu) === 1 ? self::filtreNormal($lu[1], $table) : '';
    }

    /**
     * Sans espaces, sans parenthèses, sans casse, et sans les guillemets d'un nom
     * de colonne de la table. Les autres restent : SQLite lit `"NULL"`, ou `""`,
     * comme une chaîne quand aucune colonne ne porte ce nom.
     */
    private static function filtreNormal(?string $filtre, string $table): string
    {
        $colonnes = array_keys(self::TABLES[$table]);
        $noms = (string) preg_replace_callback(
            '/\'(?:[^\']|\'\')*\'|"((?:[^"]|"")*)"|`((?:[^`]|``)*)`|\[([^\]]*)\]/',
            static function (array $m) use ($colonnes): string {
                $nom = $m[1] ?? $m[2] ?? $m[3];
                if ($nom === null) {
                    return $m[0];
                }
                $nom = str_replace(['""', '``'], ['"', '`'], $nom);

                return in_array(strtolower($nom), $colonnes, true) ? $nom : $m[0];
            },
            (string) $filtre,
            flags: PREG_UNMATCHED_AS_NULL
        );

        return strtolower((string) preg_replace('/[\s()]+/', '', $noms));
    }

    /**
     * `sqlite_master` garde le texte de création tel qu'il a été écrit, commentaires compris.
     * Ils se lisent de gauche à droite, comme SQLite les lit : un `/*` écrit dans un
     * commentaire `--` n'ouvre rien, et un bloc que rien ne ferme court jusqu'à la fin.
     */
    private static function sansCommentaires(string $sql): string
    {
        return (string) preg_replace('~--[^\n]*|/\*.*?(?:\*/|$)~s', ' ', $sql);
    }

    /** La colonne est-elle déclarée `PRIMARY KEY DESC` dans sa propre définition ? */
    private static function cleDecroissante(string $creation, string $colonne): bool
    {
        $nom = preg_quote($colonne, '/');

        return preg_match('/(?:^|[(,])\s*(?:"' . $nom . '"|`' . $nom . '`|\[' . $nom . '\]|' . $nom . ')\s([^,]*)/i', $creation, $lu) === 1
            && preg_match('/\bPRIMARY\s+KEY\s+DESC\b/i', $lu[1]) === 1;
    }

    /**
     * Une lecture, dont le refus ne passe pas inaperçu sous un PDO silencieux.
     *
     * @param list<string> $valeurs
     * @return list<array<string, mixed>>
     */
    private static function lignes(PDO $pdo, string $sql, array $valeurs = []): array
    {
        $stmt = $pdo->prepare($sql);
        if ($stmt === false || $stmt->execute($valeurs) === false) {
            throw new \RuntimeException('SelfModerate : la base a refusé une lecture de son schéma (' . implode(' ', $pdo->errorInfo()) . ').');
        }
        $lues = $stmt->fetchAll(PDO::FETCH_ASSOC);
        $stmt->closeCursor();

        return $lues;
    }
}
