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
    ];

    /** Les contraintes de table, là où une table en porte. */
    private const CONTRAINTES = [
        'mod_peine_causes' => [
            'PRIMARY KEY (peine_id, vote_id)',
            'FOREIGN KEY (peine_id) REFERENCES mod_peines(id) ON DELETE CASCADE',
        ],
    ];

    /** Les colonnes ajoutées depuis la 0.6 : celles qu'une table plus ancienne reçoit. */
    private const AJOUTEES = [
        'member_moderation' => ['strikes_admin', 'chute_soldee_le', 'chute_soldee_vote', 'soutien_lu_le'],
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
        'idx_modmod_revue'    => ['member_moderation', ['account_id'], false, 'needs_review = 1'],
        'idx_modmod_ban'      => ['member_moderation', ['banned_until'], false, 'banned_until > 0'],
    ];

    /**
     * L'état du schéma dans la base principale, lu sans rien écrire : les tables
     * présentes, ce qu'il reste à faire dans l'ordre où cela se fait — table par
     * table, sa création ou ses colonnes, puis les index —, et ce que `monter()`
     * refuse de toucher.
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
        $dans   = static fn (array $noms): string => implode(', ', array_fill(0, count($noms), '?'));
        $maitre = array_column(self::lignes(
            $pdo,
            'SELECT type, name, tbl_name, sql FROM main.sqlite_master WHERE name IN (' . $dans([...$tables, ...array_keys(self::INDEX)]) . ')',
            [...$tables, ...array_keys(self::INDEX)]
        ), null, 'name');
        $colonnes = [];
        foreach (self::lignes(
            $pdo,
            "SELECT m.name AS t, p.name AS c FROM main.sqlite_master m, pragma_table_info(m.name, 'main') p
              WHERE m.type = 'table' AND m.name IN (" . $dans($tables) . ')',
            $tables
        ) as $l) {
            $colonnes[$l['t']][] = $l['c'];
        }
        $index = [];
        foreach (self::lignes(
            $pdo,
            "SELECT l.name AS i, l.\"unique\" AS u, l.partial AS p, x.name AS c
               FROM main.sqlite_master m, pragma_index_list(m.name, 'main') l, pragma_index_info(l.name, 'main') x
              WHERE m.type = 'table' AND m.name IN (" . $dans($tables) . ')
              ORDER BY l.name, x.seqno',
            $tables
        ) as $l) {
            $index[$l['i']]['unique']     = (int) $l['u'] === 1;
            $index[$l['i']]['partiel']    = (int) $l['p'] === 1;
            $index[$l['i']]['colonnes'][] = $l['c'];
        }

        $presentes = $aFaire = $refus = [];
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
                    $aFaire[] = ['etape' => 'table', 'objet' => $table, 'sql' => self::creation($table)];
                }
                continue;
            }
            if ($objet['type'] !== 'table') {
                $refus[] = ['objet' => $table, 'detail' => sprintf('« %s » existe dans la base principale et n\'est pas une table : le moteur y écrit', $table)];
                continue;
            }
            $presentes[] = $table;
            $inconnues   = [];
            foreach ($declarees as $colonne => $declaration) {
                if (in_array($colonne, $colonnes[$table] ?? [], true)) {
                    continue;
                }
                if (in_array($colonne, self::AJOUTEES[$table] ?? [], true)) {
                    $aFaire[] = [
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
                $doublons = $unique && in_array($table, $presentes, true) ? self::doublons($pdo, $table, $sur, $filtre) : [];
                if ($doublons !== []) {
                    $refus[] = ['objet' => $nom, 'detail' => sprintf(
                        'l\'index unique « %s » ne peut pas être créé : « %s » porte des doublons sur (%s) — %s',
                        $nom,
                        $table,
                        implode(', ', $sur),
                        implode(' ; ', $doublons)
                    )];
                } else {
                    $aFaire[] = ['etape' => 'index', 'objet' => $nom, 'sql' => sprintf(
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
            $conforme = $objet['type'] === 'index' && $objet['tbl_name'] === $table && $lu !== null
                && $lu['colonnes'] === $sur && $lu['unique'] === $unique
                && self::filtreDe((string) $objet['sql']) === self::filtreNormal($filtre);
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

        return ['presentes' => $presentes, 'a_faire' => $aFaire, 'refus' => $refus];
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
            if (self::lignes($pdo, "SELECT 1 FROM $maitre WHERE name = ? LIMIT 1", [$nom]) !== []) {
                return (string) $base;
            }
        }

        return null;
    }

    /**
     * Les premiers groupes de lignes qui interdisent un index unique.
     *
     * @param list<string> $sur
     * @return list<string>
     */
    private static function doublons(PDO $pdo, string $table, array $sur, ?string $filtre): array
    {
        $colonnes = implode(', ', $sur);
        $trouves  = [];
        foreach (self::lignes(
            $pdo,
            "SELECT $colonnes, COUNT(*) AS fois FROM main.$table" . ($filtre !== null ? " WHERE $filtre" : '')
            . " GROUP BY $colonnes HAVING COUNT(*) > 1 LIMIT 3"
        ) as $l) {
            $fois = (int) $l['fois'];
            unset($l['fois']);
            $trouves[] = implode(', ', array_map(static fn (string $c, mixed $v): string => $c . ' = ' . $v, array_keys($l), $l)) . ' (' . $fois . ' lignes)';
        }

        return $trouves;
    }

    /** Le filtre d'un index partiel, tel que la base le garde, ramené à une forme comparable. */
    private static function filtreDe(string $sql): string
    {
        $sql = (string) preg_replace('/\s+/', ' ', self::sansCommentaires($sql));
        $ou  = strripos($sql, ' WHERE ');

        return $ou === false ? '' : self::filtreNormal(substr($sql, $ou + 7));
    }

    private static function filtreNormal(?string $filtre): string
    {
        return strtolower((string) preg_replace('/[\s()"`\[\]]+/', '', (string) $filtre));
    }

    /** `sqlite_master` garde le texte de création tel qu'il a été écrit, commentaires compris. */
    private static function sansCommentaires(string $sql): string
    {
        return (string) preg_replace(['~/\*.*?\*/~s', '~--[^\n]*~'], ' ', $sql);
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
