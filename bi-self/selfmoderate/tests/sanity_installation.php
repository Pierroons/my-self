<?php

/**
 * L'installation du module se relance-t-elle ?
 *
 * `Moderate::monter()` pose le schéma du moteur dans la base d'un hôte, ou
 * complète celui d'une version publiée depuis la 0.6. Ce banc lui demande ce
 * qu'un installateur doit : relancé, il finit et n'écrit plus rien ; à blanc,
 * il dit ce qu'il ferait sans rien écrire ; il refuse avant toute écriture une
 * base qu'il ne sait pas monter, et le dit ; un échec en cours de passe laisse
 * la base comme elle était ; il ne touche à rien de ce que l'hôte possède, et
 * ne répare rien en silence — ce qu'il ne déduit pas, il le compte.
 *
 * Les bases anciennes sont celles de `fixtures/` : le schéma de modération des
 * versions publiées, recopié de leurs tags. La 0.6.1 porte celui de la 0.6.0 ;
 * la 0.7.0 et la 0.7.1, celui de la 0.8.0.
 *
 * Usage  : php tests/sanity_installation.php
 *          SM_SRC=<copie de src> php tests/sanity_installation.php    (canari)
 * Sortie : 0 si tous les contrôles passent, 1 sinon.
 */

declare(strict_types=1);

$racine = getenv('SM_SRC') ?: dirname(__DIR__) . '/src';   // surchargeable : canari
require $racine . '/autoload.php';

use Pierroons\SelfModerate\Config;
use Pierroons\SelfModerate\Journal;
use Pierroons\SelfModerate\Messagerie;
use Pierroons\SelfModerate\Moderate;

$echecs = 0; $reussites = 0;
function ok(string $m): void  { global $reussites; echo "  ✓ $m\n"; $reussites++; }
function nok(string $m): void { global $echecs; fwrite(STDERR, "  ✗ $m\n"); $echecs++; }
function dit(mixed $v): string { return (string) json_encode($v, JSON_UNESCAPED_UNICODE | JSON_UNESCAPED_SLASHES); }

/** Ce qu'un cas lève hors de ses propres mesures est son échec, pas la fin du banc. */
function casse(string $rouge, Throwable $t): void
{
    nok($rouge . ' : ' . get_class($t) . ' : ' . $t->getMessage());
}

$dossier = sys_get_temp_dir() . '/sm-installation-' . bin2hex(random_bytes(6));
mkdir($dossier, 0700);
register_shutdown_function(static function () use ($dossier): void {
    array_map('unlink', glob($dossier . '/*') ?: []);
    @rmdir($dossier);
});

/** Une connexion d'hôte : ses comptes, dont la date n'a pas de type, et ses messages. */
function hote(string $chemin = ':memory:', string $classe = PDO::class): PDO
{
    $p = new $classe('sqlite:' . $chemin);
    $p->setAttribute(PDO::ATTR_ERRMODE, PDO::ERRMODE_EXCEPTION);
    $p->setAttribute(PDO::ATTR_DEFAULT_FETCH_MODE, PDO::FETCH_ASSOC);
    $p->exec('CREATE TABLE IF NOT EXISTS accounts (id INTEGER PRIMARY KEY, username TEXT NOT NULL, created_at)');
    $p->exec('CREATE TABLE IF NOT EXISTS posts (id INTEGER PRIMARY KEY, account_id INTEGER NOT NULL)');
    // Ici, tout compte arbitre : le banc éprouve la montée, pas le choix des arbitres.
    $p->exec('CREATE VIEW IF NOT EXISTS arbitres AS SELECT id AS account_id FROM accounts');

    return $p;
}

/** Le texte de création d'une table du moteur, tel que `monter()` le pose sur une base nue. */
function creationPar(string $table): string
{
    static $modele = null;
    if ($modele === null) {
        $modele = hote();
        Moderate::monter($modele);
    }

    return (string) $modele->query("SELECT sql FROM main.sqlite_master WHERE type = 'table' AND name = '$table'")->fetchColumn();
}

function schemaDe(string $version): string
{
    return (string) file_get_contents(__DIR__ . '/fixtures/moderation-' . $version . '.sql');
}

/** Une base d'une version publiée, peuplée (`peupler()`). */
function ancienne(string $version, string $chemin = ':memory:'): PDO
{
    $p = hote($chemin);
    $p->exec(schemaDe($version));
    peupler($p, $version);

    return $p;
}

/**
 * Cinq comptes : trois votants datés en entier, en chiffres et en clair ; le
 * compte 4, banni par la machine ; le compte 5, signalé. La 0.8.0 porte déjà
 * leurs signaux, la 0.6.0 n'a que la case.
 */
function peupler(PDO $p, string $version): void
{
    $t = time();
    $p->exec(sprintf(
        "INSERT INTO accounts (id, username, created_at) VALUES (1, 'un', %d), (2, 'deux', '%d'), (3, 'trois', 'hier'), (4, 'quatre', %d), (5, 'cinq', %d)",
        $t - 90 * 86400,
        $t - 80 * 86400,
        $t - 70 * 86400,
        $t - 60 * 86400
    ));
    $p->exec(sprintf(
        "INSERT INTO member_moderation (account_id, reputation, strikes, voting_rights, banned_until, ban_debut, ban_origine, ban_motif,
                                        needs_review, review_reason, convalescent, updated_at)
         VALUES (4, 0, 1, 0, %d, %d, 'auto', 'reputation_zero', 1, 'ban_auto', 1, %d),
                (5, 20, 0, 1, 0, 0, NULL, NULL, 1, 'salve_rapide', 0, %d)",
        $t + 3600,
        $t - 60,
        $t - 60,
        $t - 30
    ));
    $vote = $p->prepare("INSERT INTO mod_votes (voter_id, target_type, target_id, target_author, value, reason, reason_code, effet, created_at)
                         VALUES (?, 'member', 4, 4, -1, 'un motif de banc assez long pour passer la borne', 'agressif', -7, ?)");
    foreach ([1, 2, 3] as $votant) {
        $vote->execute([$votant, $t - 100]);
    }
    if ($version !== '0.6.0') {
        $p->exec(sprintf(
            "INSERT INTO mod_signaux (account_id, cause, ouvert_le, derniere_le) VALUES (4, 'ban_auto', %d, %d), (5, 'salve_rapide', %d, %d)",
            $t - 60,
            $t - 60,
            $t - 30,
            $t - 30
        ));
    }
}

/** Tout ce que la base principale porte, schéma et lignes : deux empreintes égales disent une base intacte. */
function empreinte(PDO $p): string
{
    $tout = $p->query('SELECT type, name, tbl_name, sql FROM main.sqlite_master ORDER BY name')->fetchAll();
    foreach ($p->query("SELECT name FROM main.sqlite_master WHERE type = 'table' ORDER BY name")->fetchAll(PDO::FETCH_COLUMN) as $table) {
        $tout[] = [$table, $p->query('SELECT * FROM main."' . $table . '" ORDER BY rowid')->fetchAll()];
    }

    return md5((string) json_encode($tout));
}

/**
 * La forme des tables du moteur : colonnes par nom, index par nom. Deux bases de
 * même forme ont le même schéma, quel que soit l'ordre où leurs colonnes sont nées.
 */
function forme(PDO $p): array
{
    $forme = [];
    foreach ($p->query("SELECT name FROM main.sqlite_master WHERE type = 'table' AND (name = 'member_moderation' OR name LIKE 'mod\\_%' ESCAPE '\\') ORDER BY name")
                 ->fetchAll(PDO::FETCH_COLUMN) as $table) {
        $forme[$table] = ['colonnes' => [], 'index' => []];
        foreach ($p->query("PRAGMA main.table_info($table)")->fetchAll() as $c) {
            $forme[$table]['colonnes'][$c['name']] = [strtoupper((string) $c['type']), (int) $c['notnull'], $c['dflt_value'], (int) $c['pk']];
        }
        ksort($forme[$table]['colonnes']);
        foreach ($p->query("PRAGMA main.index_list($table)")->fetchAll() as $i) {
            if (str_starts_with((string) $i['name'], 'sqlite_autoindex_')) {
                continue;
            }
            $forme[$table]['index'][$i['name']] = [(int) $i['unique'], (int) $i['partial'],
                $p->query('PRAGMA main.index_info(' . $i['name'] . ')')->fetchAll(PDO::FETCH_COLUMN, 2)];
        }
        ksort($forme[$table]['index']);
    }

    return $forme;
}

/** @return list<string> les étapes d'un rapport de `monter()`, « étape:objet », pour les sortes demandées */
function etapes(array $rapport, string ...$sortes): array
{
    $dites = [];
    foreach ($rapport as $e) {
        if ($sortes === [] || in_array($e['etape'], $sortes, true)) {
            $dites[] = $e['etape'] . ':' . $e['objet'];
        }
    }

    return $dites;
}

/** Le message de ce que lève `$geste`, ou null s'il ne lève rien. */
function leve(callable $geste): ?string
{
    try {
        $geste();
    } catch (Throwable $t) {
        return get_class($t) . ' : ' . $t->getMessage();
    }

    return null;
}

/** Les rapports de `monter()`, comparés sans le drapeau `fait`. */
function sansFait(array $rapport): array
{
    return array_map(static fn (array $e): array => ['etape' => $e['etape'], 'objet' => $e['objet']], $rapport);
}

const SERVICE_HORS_MOTEUR = Messagerie::HORS_MOTEUR;

/** Les colonnes que la 0.9.0 ajoute à `member_moderation` après `strikes_admin` : la suspension visible, la grâce, la remise des strikes, les gestes. */
const VOTE_RETIRE = ['vote_retire_par_id', 'vote_retire_par_nom', 'vote_retire_motif', 'vote_retire_le', 'gracie_peine', 'strikes_remis_peine', 'strikes_repris_le', 'gestes'];

/** Une connexion qui répond comme PDO avant PHP 8.4 : elle ne voit que les transactions ouvertes par `beginTransaction()`. */
final class PdoDAvant extends PDO
{
    private bool $ouverteParPdo = false;

    public function beginTransaction(): bool
    {
        return $this->ouverteParPdo = parent::beginTransaction();
    }

    public function commit(): bool
    {
        $this->ouverteParPdo = false;

        return parent::commit();
    }

    public function rollBack(): bool
    {
        $this->ouverteParPdo = false;

        return parent::rollBack();
    }

    public function inTransaction(): bool
    {
        return $this->ouverteParPdo;
    }
}

/** Une connexion qu'une autre double : ce qu'on lui confie se joue juste avant qu'elle prenne le verrou d'écriture. */
final class ConnexionDoublee extends PDO
{
    /** @var (callable(): void)|null */
    public $avantLeVerrou = null;

    public function exec(string $statement): int|false
    {
        if ($statement === 'BEGIN IMMEDIATE' && $this->avantLeVerrou !== null) {
            $doubler = $this->avantLeVerrou;
            $this->avantLeVerrou = null;
            $doubler();
        }

        return parent::exec($statement);
    }
}

// ── ⭐ 1. Une base nue reçoit tout le schéma, sans configuration, et la relance n'écrit rien ──
try {
Moderate::setConfig(null);
$nue = new PDO('sqlite::memory:');
$nue->setAttribute(PDO::ATTR_ERRMODE, PDO::ERRMODE_EXCEPTION);
$nue->setAttribute(PDO::ATTR_DEFAULT_FETCH_MODE, PDO::FETCH_ASSOC);
$aBlanc1 = Moderate::monter($nue, true);
$vide1   = empreinte($nue);
$fait1   = Moderate::monter($nue);
$montee1 = empreinte($nue);
$relance1 = Moderate::monter($nue);
$tables1 = count(etapes($fait1, 'table'));
$index1  = count(etapes($fait1, 'index'));
$tables1 === 10 && $index1 === 14 && etapes($fait1, 'colonne', 'reprise', 'constat', 'refus', 'prealable') === []
    && !in_array(false, array_column($fait1, 'fait'), true) && $relance1 === [] && empreinte($nue) === $montee1
    ? ok('⭐ une base nue reçoit les dix tables et les quatorze index du moteur, sans configuration ni reprise ; relancée, monter() ne dit rien et n\'écrit rien')
    : nok('⭐ une base nue n\'est pas montée d\'un coup, ou la relance écrit encore : ' . dit(['tables' => $tables1, 'index' => $index1, 'relance' => $relance1, 'intacte' => empreinte($nue) === $montee1]));

// ── 2. À blanc, elle dit ce qu'elle fera et n'écrit rien ──────────────────────
sansFait($aBlanc1 ?? []) === sansFait($fait1 ?? [['etape' => '?', 'objet' => '?']]) && !in_array(true, array_column($aBlanc1 ?? [], 'fait'), true)
    && ($vide1 ?? null) === md5((string) json_encode([]))
    ? ok('à blanc, monter() annonce les étapes que la passe réelle fait ensuite, dans le même ordre, et laisse la base vide')
    : nok('l\'à-blanc ne dit pas ce que la passe fait, ou il écrit : ' . dit([etapes($aBlanc1 ?? []), etapes($fait1 ?? [])]));
} catch (Throwable $t) {
    casse('⭐ une base nue n\'est pas montée d\'un coup, ou la relance écrit encore', $t);
}

// ── ⭐ 3. Une base de la 0.6 se monte en une passe, reprises comprises ─────────
// Sans configuration, la passe est refusée avant toute écriture : des bans
// attendent leur peine. Configurée, elle ajoute les colonnes et leurs valeurs,
// crée les tables neuves, et joue les deux reprises qu'elle doit.
try {
Moderate::setConfig(null);
$v06 = ancienne('0.6.0');
$avant3 = empreinte($v06);
$aBlanc3 = Moderate::monter($v06, true);
$refus3 = leve(static fn () => Moderate::monter($v06));
$intacte3 = empreinte($v06) === $avant3;
Moderate::setConfig(Config::prod(SERVICE_HORS_MOTEUR));
$fait3 = Moderate::monter($v06);
$montee3 = empreinte($v06);
$relance3 = Moderate::monter($v06);
$dates3 = $v06->query('SELECT voter_id, voter_created_at FROM mod_votes ORDER BY voter_id')->fetchAll(PDO::FETCH_KEY_PAIR);
$reprises3 = array_column(array_filter($fait3, static fn (array $e): bool => $e['etape'] === 'reprise'), 'comptes', 'objet');
$bans3 = leve(static function () use ($v06, &$lus3): void { $lus3 = Moderate::bansEnCours($v06); });
in_array('prealable:config', etapes($aBlanc3), true) && str_contains((string) $refus3, 'setConfig') && str_contains((string) $refus3, 'Rien n\'a été écrit') && $intacte3
    ? ok('sans configuration, une base ancienne qui porte des bans est refusée avant toute écriture, et l\'à-blanc nomme le préalable')
    : nok('une base ancienne se monte sans configuration, ou le refus écrit : ' . dit(['a_blanc' => etapes($aBlanc3), 'refus' => $refus3, 'intacte' => $intacte3]));
etapes($aBlanc3, 'reprise') === ['reprise:signaux', 'reprise:bans'] && etapes($aBlanc3, 'reprise') === etapes($fait3, 'reprise')
    ? ok('à blanc, une base de la 0.6 s\'entend annoncer les deux reprises que la passe joue ensuite')
    : nok('l\'à-blanc tait une reprise que la passe joue : ' . dit(['a_blanc' => etapes($aBlanc3, 'reprise'), 'passe' => etapes($fait3, 'reprise')]));
etapes($fait3, 'colonne') === ['colonne:member_moderation.strikes_admin', ...array_map(static fn (string $c): string => "colonne:member_moderation.$c", VOTE_RETIRE),
                                'colonne:member_moderation.chute_soldee_le', 'colonne:member_moderation.chute_soldee_vote',
                                'colonne:member_moderation.soutien_lu_le', 'colonne:mod_votes.voter_created_at']
    && etapes($fait3, 'table') === ['table:mod_horloge', 'table:mod_signaux', 'table:mod_peines', 'table:mod_peine_causes', 'table:mod_recours', 'table:mod_peine_decideurs']
    && $reprises3 === ['signaux' => 2, 'bans' => 1] && etapes($fait3, 'constat') === []
    && $relance3 === [] && empreinte($v06) === $montee3 && $bans3 === null && count($lus3 ?? []) === 1
    ? ok('⭐ une base de la 0.6 reçoit ses colonnes et ses six tables, les signaux et les bans sont repris dans la même passe, l\'arbitre lit le ban ; relancée, rien')
    : nok('⭐ une base de la 0.6 n\'est pas montée en une passe : ' . dit(['faites' => etapes($fait3), 'reprises' => $reprises3, 'relance' => $relance3, 'bans' => $bans3]));
$remplies3 = array_column(array_filter($fait3, static fn (array $e): bool => $e['etape'] === 'colonne' && isset($e['comptes'])), 'comptes', 'objet');
is_int($dates3[1] ?? null) && is_int($dates3[2] ?? null) && $dates3[1] > 0 && $dates3[2] > 0 && array_key_exists(3, $dates3) && $dates3[3] === null
    && $remplies3 === ['member_moderation.strikes_repris_le' => 1, 'member_moderation.chute_soldee_vote' => 0, 'mod_votes.voter_created_at' => 2]
    ? ok('la date de création des votants est reprise des comptes dans la passe qui ajoute la colonne : un entier, des chiffres en texte ; une date en clair ne donne rien ; les strikes repris se datent de la montée')
    : nok('la date des votants n\'est pas reprise, une date en clair passe, ou le rapport ne dit pas combien de lignes sont remplies : ' . dit([$dates3, $remplies3]));
} catch (Throwable $t) {
    casse('⭐ une base de la 0.6 n\'est pas montée en une passe', $t);
}

// ── 4. Une base de la 0.8.0 ne rejoue pas la reprise des signaux ──────────────
try {
$v08 = ancienne('0.8.0');
$signaux4 = (int) $v08->query('SELECT COUNT(*) FROM mod_signaux')->fetchColumn();
$fait4 = Moderate::monter($v08);
$reprises4 = array_column(array_filter($fait4, static fn (array $e): bool => $e['etape'] === 'reprise'), 'comptes', 'objet');
$reprises4 === ['bans' => 1] && (int) $v08->query('SELECT COUNT(*) FROM mod_signaux')->fetchColumn() === $signaux4
    && etapes($fait4, 'table') === ['table:mod_horloge', 'table:mod_peines', 'table:mod_peine_causes', 'table:mod_recours', 'table:mod_peine_decideurs'] && Moderate::monter($v08) === []
    ? ok('une base de la 0.8.0, qui porte déjà ses signaux, ne les reprend pas : seuls les bans le sont, avec la table que monter() crée')
    : nok('la reprise des signaux est rejouée sur une base qui les porte, ou celle des bans manque : ' . dit(['reprises' => $reprises4, 'faites' => etapes($fait4)]));
} catch (Throwable $t) {
    casse('la reprise des signaux est rejouée sur une base qui les porte, ou celle des bans manque', $t);
}

// ── 4 bis. Une chute soldée avant la colonne garde son solde ─────────────────
// La colonne du vote soldé s'ajoute à une base qui portait déjà la date du solde :
// elle reçoit le dernier vote inscrit à cette date, dans la même passe.
try {
    $v4b = ancienne('0.8.0');
    $v4b->exec('ALTER TABLE member_moderation ADD COLUMN chute_soldee_le INTEGER NOT NULL DEFAULT 0');
    $v4b->exec('UPDATE member_moderation SET chute_soldee_le = ' . (time() - 50) . ' WHERE account_id = 5');
    Moderate::monter($v4b);
    $soldes4b = $v4b->query('SELECT account_id, chute_soldee_vote FROM member_moderation ORDER BY account_id')->fetchAll(PDO::FETCH_KEY_PAIR);
    $soldes4b === [4 => 0, 5 => 3]
        ? ok('une chute soldée avant la colonne reçoit pour borne le dernier vote inscrit à sa date, dans la passe qui ajoute la colonne ; un compte sans chute soldée garde zéro')
        : nok('une chute soldée avant la colonne perd son solde : ' . dit($soldes4b));
} catch (Throwable $t) {
    casse('une chute soldée avant la colonne perd son solde', $t);
}

// ── ⭐ 5. Chaque âge arrive à la forme d'une base neuve ────────────────────────
try {
$neuve5 = forme($nue);
$ecarts5 = [];
foreach (['0.6.0' => $v06, '0.8.0' => $v08] as $version => $base) {
    if (forme($base) != $neuve5) {
        $ecarts5[] = $version;
    }
}
$ecarts5 === [] && count($neuve5) === 10
    ? ok('⭐ montées, les bases de la 0.6 et de la 0.8.0 ont les colonnes et les index d\'une base neuve, comparés par nom')
    : nok('⭐ une base montée n\'a pas la forme d\'une base neuve : ' . dit($ecarts5));
} catch (Throwable $t) {
    casse('⭐ une base montée n\'a pas la forme d\'une base neuve', $t);
}

// ── ⭐ 6. Ce qu'elle ne sait pas monter est refusé avant toute écriture ────────
try {
$refuses = [
    'avant la 0.6' => [
        static function (PDO $p): void { $p->exec('CREATE TABLE member_moderation (account_id INTEGER PRIMARY KEY, reputation INTEGER NOT NULL DEFAULT 20, updated_at INTEGER NOT NULL)'); },
        'que la 0.6 portait déjà',
    ],
    'sans AUTOINCREMENT' => [
        static function (PDO $p): void { $p->exec(str_replace('PRIMARY KEY AUTOINCREMENT,', 'PRIMARY KEY,', schemaDe('0.8.0'))); },
        '« mod_votes.id » n\'est pas AUTOINCREMENT',
    ],
    'table temporaire' => [
        static function (PDO $p): void { $p->exec('CREATE TEMP TABLE mod_sweeps (slot INTEGER PRIMARY KEY)'); },
        'hors de la base principale',
    ],
    'doublons' => [
        static function (PDO $p): void {
            $p->exec(preg_replace('/^CREATE UNIQUE INDEX IF NOT EXISTS idx_modvotes_unique.*$/m', '', schemaDe('0.8.0')));
            $p->exec("INSERT INTO mod_votes (voter_id, target_type, target_id, target_author, value, created_at) VALUES (1, 'post', 7, 2, -1, 1), (1, 'post', 7, 2, -1, 2)");
        },
        'porte des doublons sur (voter_id, target_type, target_id) — voter_id = 1, target_type = post, target_id = 7 (2 lignes)',
    ],
    'index d\'une autre définition' => [
        static function (PDO $p): void {
            Moderate::monter($p);
            $p->exec('DROP INDEX idx_peines_ouverte');
            $p->exec('CREATE UNIQUE INDEX idx_peines_ouverte ON mod_peines(account_id)');
        },
        '« idx_peines_ouverte » existe avec une autre définition',
    ],
    'index unique qui n\'indexe rien, son filtre collé' => [
        static function (PDO $p): void {
            Moderate::monter($p);
            $p->exec('DROP INDEX idx_modvotes_unique');
            $p->exec('CREATE UNIQUE INDEX idx_modvotes_unique ON mod_votes(voter_id, target_type, target_id)WHERE 0');
        },
        '« idx_modvotes_unique » existe avec une autre définition',
    ],
    'filtre d\'index caché dans une chaîne' => [
        static function (PDO $p): void {
            Moderate::monter($p);
            $p->exec('DROP INDEX idx_peines_ouverte');
            $p->exec('CREATE UNIQUE INDEX idx_peines_ouverte ON mod_peines(account_id) WHERE 0 AND "x" = " WHERE fin IS NULL"');
        },
        '« idx_peines_ouverte » existe avec une autre définition',
    ],
    'double temporaire d\'une table montée' => [
        static function (PDO $p): void {
            Moderate::monter($p);
            $p->exec('CREATE TEMP TABLE mod_votes AS SELECT * FROM main.mod_votes');
        },
        'la table « mod_votes » du moteur a un double temporaire',
    ],
    'avant la 0.6, sans les colonnes d\'un index unique' => [
        static function (PDO $p): void {
            $p->exec('CREATE TABLE mod_votes (id INTEGER PRIMARY KEY AUTOINCREMENT, voter_id INTEGER NOT NULL, target_id INTEGER NOT NULL, value INTEGER NOT NULL, created_at INTEGER NOT NULL)');
        },
        'que la 0.6 portait déjà',
    ],
    'colonne de l\'hôte sans défaut' => [
        static function (PDO $p): void {
            $creation = creationPar('member_moderation');
            $p->exec(substr($creation, 0, (int) strrpos($creation, ')')) . ', locataire INTEGER NOT NULL)');
        },
        'porte « locataire », hors du schéma du moteur, NOT NULL et sans valeur par défaut',
    ],
];
Moderate::setConfig(null);
$mal6 = [];
foreach ($refuses as $nom => [$preparer, $attendu]) {
    $p = hote();
    $preparer($p);
    $avant = empreinte($p);
    $dit = implode(' | ', array_column(array_filter(Moderate::monter($p, true), static fn (array $e): bool => $e['etape'] === 'refus'), 'detail'));
    $leve = (string) leve(static fn () => Moderate::monter($p));
    if (!str_contains($dit, $attendu) || !str_contains($leve, $attendu) || !str_contains($leve, 'Rien n\'a été écrit') || empreinte($p) !== $avant) {
        $mal6[$nom] = ['a_blanc' => $dit, 'leve' => $leve, 'intacte' => empreinte($p) === $avant];
    }
}
$mal6 === []
    ? ok('⭐ une base d\'avant la 0.6, un identifiant de vote sans AUTOINCREMENT, une table du moteur temporaire ou doublée d\'une temporaire, des doublons sous un index unique, un index d\'une autre définition — son filtre collé ou caché compris —, une colonne d\'hôte sans défaut : refusés, nommés, base intacte')
    : nok('⭐ une base qu\'elle ne sait pas monter est montée quand même, ou le refus ne dit pas pourquoi : ' . dit($mal6));
$hote6 = hote();
$hote6->beginTransaction();
$dans6 = (string) leve(static fn () => Moderate::monter($hote6));
$hote6->rollBack();
str_contains($dans6, 'ne se joue pas dans la transaction d\'un hôte')
    ? ok('monter() refuse de se jouer dans la transaction d\'un hôte')
    : nok('monter() crée ses tables dans la transaction d\'un hôte : ' . dit($dans6));
} catch (Throwable $t) {
    casse('⭐ une base qu\'elle ne sait pas monter est montée quand même, ou le refus ne dit pas pourquoi', $t);
}

// ── ⭐ 7. Un échec en cours de passe défait tout, et la relance finit ──────────
// Une base montée dont on retire les peines : la passe les recrée et reprend le
// ban, puis l'hôte refuse l'écriture de l'horloge. Rien ne reste de la passe, la
// connexion ne tient plus le schéma pour vérifié, et sans le refus, elle finit.
try {
Moderate::setConfig(Config::prod(SERVICE_HORS_MOTEUR));
$v7 = ancienne('0.8.0');
Moderate::monter($v7);
$v7->exec('DROP TABLE mod_peine_causes');
$v7->exec('DROP TABLE mod_peines');
$v7->exec('UPDATE mod_horloge SET instant = 0');
$v7->exec("CREATE TRIGGER hote_refuse BEFORE UPDATE ON mod_horloge BEGIN SELECT RAISE(ABORT, 'refus de l''hôte'); END");
$avant7 = empreinte($v7);
$echec7 = (string) leve(static fn () => Moderate::monter($v7));
$intacte7 = empreinte($v7) === $avant7;
$apres7 = (string) leve(static fn () => Moderate::migrerBans($v7));
$v7->exec('DROP TRIGGER hote_refuse');
$fini7 = Moderate::monter($v7);
str_contains($echec7, 'refus de l\'hôte') && $intacte7
    && str_contains($apres7, 'n\'est pas au schéma du moteur') && str_contains($apres7, 'mod_peines') && str_contains($apres7, 'Moderate::monter')
    && etapes($fini7, 'table', 'reprise') === ['table:mod_peines', 'table:mod_peine_causes', 'reprise:bans'] && Moderate::monter($v7) === []
    ? ok('⭐ un échec en cours de passe remonte tel quel et laisse la base comme elle était ; la connexion ne croit plus son schéma vérifié, et le moteur nomme monter() ; relancée, la passe finit')
    : nok('⭐ un échec en cours de passe laisse une trace, se tait, ou marque la connexion : ' . dit(['echec' => $echec7, 'intacte' => $intacte7, 'apres' => $apres7, 'fini' => etapes($fini7)]));
} catch (Throwable $t) {
    casse('⭐ un échec en cours de passe laisse une trace, se tait, ou marque la connexion', $t);
}

// ── 8. Sous un PDO silencieux, un ordre refusé n'est pas validé ───────────────
try {
$v8 = ancienne('0.8.0');
$v8->exec("CREATE TRIGGER hote_refuse BEFORE UPDATE ON mod_votes BEGIN SELECT RAISE(ABORT, 'refus de l''hôte'); END");
$v8->setAttribute(PDO::ATTR_ERRMODE, PDO::ERRMODE_SILENT);
$avant8 = empreinte($v8);
$echec8 = (string) leve(static fn () => Moderate::monter($v8));
str_contains($echec8, 'refus de l\'hôte') && empreinte($v8) === $avant8 && $v8->getAttribute(PDO::ATTR_ERRMODE) === PDO::ERRMODE_SILENT
    ? ok('sous un PDO silencieux, le remplissage que l\'hôte refuse fait échouer la passe au lieu d\'être validé, et la connexion retrouve son mode')
    : nok('sous un PDO silencieux, un ordre refusé est validé, ou la connexion change de mode : ' . dit(['echec' => $echec8, 'intacte' => empreinte($v8) === $avant8, 'mode' => $v8->getAttribute(PDO::ATTR_ERRMODE)]));
} catch (Throwable $t) {
    casse('sous un PDO silencieux, un ordre refusé est validé, ou la connexion change de mode', $t);
}

// ── ⭐ 9. Chez un hôte sans clé, dont les comptes sont une vue d'une autre base ─
// Ses tables de modération sans clé étrangère, ses propres tables dans la base
// principale, `accounts` en vue temporaire sur une base attachée, une `dm` sans
// index que le moteur ne lit pas. Avant la vue, la passe est refusée ; après,
// elle monte sans toucher à ce qui est à l'hôte, et une autre connexion n'a plus rien à faire.
try {
$sansCle = preg_replace('/,(\s*(?:--[^\n]*\n\s*)*)FOREIGN KEY \(\w+\) REFERENCES accounts\(id\) ON DELETE CASCADE/', '$1', schemaDe('0.8.0'), -1, $retirees9);
$ouvrir9 = static function (bool $vue) use ($dossier, $sansCle): PDO {
    $p = new PDO('sqlite:' . $dossier . '/moderation.sqlite');
    $p->setAttribute(PDO::ATTR_ERRMODE, PDO::ERRMODE_EXCEPTION);
    $p->setAttribute(PDO::ATTR_DEFAULT_FETCH_MODE, PDO::FETCH_ASSOC);
    $p->exec('CREATE TABLE IF NOT EXISTS hote_marques (nom TEXT PRIMARY KEY, le INTEGER NOT NULL)');
    $p->exec('CREATE TABLE IF NOT EXISTS hote_messages (id INTEGER PRIMARY KEY, auteur_id INTEGER NOT NULL)');
    $p->exec('CREATE VIEW IF NOT EXISTS posts AS SELECT id, auteur_id AS account_id FROM hote_messages');
    $p->exec('CREATE TABLE IF NOT EXISTS dm (id INTEGER PRIMARY KEY AUTOINCREMENT, sender_id INTEGER NOT NULL, recipient_id INTEGER NOT NULL, created_at INTEGER NOT NULL)');
    $p->exec((string) $sansCle);
    if ($vue) {
        $p->exec("ATTACH DATABASE '" . $dossier . "/comptes.sqlite' AS sr");
        $p->exec('CREATE TEMP VIEW IF NOT EXISTS accounts AS SELECT id, username, created_at FROM sr.users');
    }

    return $p;
};
$comptes9 = new PDO('sqlite:' . $dossier . '/comptes.sqlite');
$comptes9->exec('CREATE TABLE users (id INTEGER PRIMARY KEY, username TEXT NOT NULL, created_at INTEGER NOT NULL)');
$comptes9->exec(sprintf("INSERT INTO users VALUES (1, 'un', %d), (4, 'quatre', %d)", time() - 90 * 86400, time() - 70 * 86400));
$comptes9 = null;
$sansVue9 = $ouvrir9(false);
$sansVue9->exec("INSERT OR IGNORE INTO hote_marques VALUES ('naissance', 1)");
$sansVue9->exec(sprintf(
    "INSERT INTO member_moderation (account_id, reputation, strikes, strikes_admin, voting_rights, banned_until, ban_debut, ban_origine, ban_motif, updated_at)
     VALUES (4, 5, 1, 1, 0, %d, %d, 'admin', 'un motif d''arbitre', %d)",
    time() + 3600,
    time() - 60,
    time() - 60
));
$sansVue9->exec(sprintf("INSERT INTO mod_votes (voter_id, target_type, target_id, target_author, value, effet, created_at) VALUES (1, 'member', 4, 4, -1, -1, %d)", time() - 100));
$avant9 = empreinte($sansVue9);
$refus9 = (string) leve(static fn () => Moderate::monter($sansVue9));
$intacte9 = empreinte($sansVue9) === $avant9;
$sansVue9 = null;
$hote9 = $ouvrir9(true);
$fait9 = Moderate::monter($hote9);
$dansMain9 = (int) $hote9->query("SELECT COUNT(*) FROM main.sqlite_master WHERE type = 'table' AND (name = 'member_moderation' OR name LIKE 'mod\\_%' ESCAPE '\\')")->fetchColumn();
$aLHote9 = [
    'accounts créée'   => (int) $hote9->query("SELECT COUNT(*) FROM main.sqlite_master WHERE name = 'accounts'")->fetchColumn(),
    'index sur dm'     => count($hote9->query('PRAGMA main.index_list(dm)')->fetchAll()),
    'marque de l\'hôte' => (int) $hote9->query("SELECT le FROM hote_marques WHERE nom = 'naissance'")->fetchColumn(),
    'clés du moteur'   => count($hote9->query('PRAGMA main.foreign_key_list(mod_peines)')->fetchAll()),
];
$date9 = $hote9->query('SELECT voter_created_at FROM mod_votes')->fetchColumn();
$autre9 = Moderate::monter($ouvrir9(true));
$retirees9 === 4 && str_contains($refus9, '« accounts » ne se lit pas') && $intacte9
    ? ok('avant que l\'hôte ait exposé ses comptes, la passe qui doit reprendre la date des votants est refusée, base intacte')
    : nok('monter() ajoute la colonne des dates sans pouvoir lire les comptes : ' . dit(['clés retirées' => $retirees9, 'refus' => $refus9, 'intacte' => $intacte9]));
$dansMain9 === 10 && $aLHote9 === ['accounts créée' => 0, 'index sur dm' => 0, 'marque de l\'hôte' => 1, 'clés du moteur' => 0]
    && is_int($date9) && etapes($fait9, 'reprise') === ['reprise:bans'] && $autre9 === []
    ? ok('⭐ chez un hôte sans clé, aux comptes en vue temporaire d\'une base attachée, monter() pose ses dix tables dans la base principale, lit les comptes par la vue, et ne crée ni table de comptes, ni index sur dm, ni clé ; une autre connexion n\'a plus rien à faire')
    : nok('⭐ monter() touche à ce qui est à l\'hôte, ou ne monte pas sa base : ' . dit(['tables' => $dansMain9, 'hôte' => $aLHote9, 'date' => $date9, 'faites' => etapes($fait9), 'autre' => $autre9]));
$hote9 = null;
} catch (Throwable $t) {
    casse('⭐ monter() touche à ce qui est à l\'hôte, ou ne monte pas sa base', $t);
}

// ── ⭐ 10. Ce qui ne se déduit pas est compté, et rien n'est réparé ─────────────
// Sur un schéma complet : une case ouverte sans signal, un ban sans peine, une
// peine sans ban, une peine qui ne dit plus son ban, un ban automatique sans son
// signal, une chute soldée sans vote soldé, un vote sans la date de son votant,
// et l'index de la paire que la configuration posée demande.
try {
Moderate::setConfig(null);
$c10 = hote();
Moderate::monter($c10);
$t10 = time();
$c10->exec(sprintf("INSERT INTO accounts (id, username, created_at) VALUES (1, 'un', %d)", $t10 - 90 * 86400));
$c10->exec('CREATE TABLE dm (id INTEGER PRIMARY KEY, sender_id INTEGER NOT NULL, recipient_id INTEGER NOT NULL, created_at INTEGER NOT NULL)');
$c10->exec(sprintf(
    "INSERT INTO member_moderation (account_id, needs_review, review_reason, banned_until, ban_debut, ban_origine, chute_soldee_le, updated_at)
     VALUES (10, 1, 'salve_rapide', 0, 0, NULL, 0, %1\$d), (11, 0, NULL, %2\$d, %3\$d, 'admin', 0, %1\$d), (13, 0, NULL, %2\$d, %3\$d, 'admin', 0, %1\$d),
            (14, 0, NULL, 0, 0, NULL, %4\$d, %1\$d), (15, 0, NULL, %2\$d, %3\$d, 'auto', 0, %1\$d)",
    $t10,
    $t10 + 3600,
    $t10 - 10,
    $t10 - 50
));
$c10->exec(sprintf(
    "INSERT INTO mod_peines (account_id, episode, debut, echeance_initiale, echeance, decide_le)
     VALUES (12, 1, %1\$d, %2\$d, %2\$d, %1\$d), (13, 1, %1\$d, %3\$d, %3\$d, %1\$d), (15, 1, %1\$d, %2\$d, %2\$d, %1\$d)",
    $t10 - 10,
    $t10 + 3600,
    $t10 + 7200
));
$c10->exec(sprintf("INSERT INTO mod_votes (voter_id, target_type, target_id, target_author, value, effet, created_at) VALUES (1, 'member', 14, 14, -1, -1, %d)", $t10 - 100));
Moderate::setConfig(Config::demo());
$avant10 = empreinte($c10);
$constats10 = Moderate::monter($c10, true);
$comptes10 = array_column($constats10, 'comptes', 'objet');
$attendus10 = ['reprise_signaux' => 1, 'reprise_peines' => 1, 'reprise_orpheline' => 1, 'reprise_divergente' => 1, 'bans_sans_signal' => 1,
               'chutes_sans_vote_solde' => 1, 'votes_sans_date' => 1];
$comptes10 === $attendus10 && etapes($constats10) === [...array_map(static fn (string $o): string => 'constat:' . $o, array_keys($attendus10)), 'constat:index_dm']
    && Moderate::monter($c10) === [] && empreinte($c10) === $avant10
    ? ok('⭐ sur un schéma complet, monter() à blanc compte les désaccords d\'une reprise oubliée, le ban automatique sans son signal, les colonnes ajoutées sans leurs valeurs et l\'index de la paire absent ; la passe réelle, qui n\'a rien à faire, ne lit que le schéma et n\'en répare aucun')
    : nok('⭐ monter() tait un désaccord, ou le répare en silence : ' . dit(['constats' => etapes($constats10), 'comptes' => $comptes10, 'intacte' => empreinte($c10) === $avant10]));
} catch (Throwable $t) {
    casse('⭐ monter() tait un désaccord, ou le répare en silence', $t);
}

// ── ⭐ 11. Rien à faire : aucun verrou n'est demandé ───────────────────────────
// Une autre connexion tient le verrou d'écriture. Sur la base montée, monter()
// rend sa réponse sans l'attendre ; sur une base à monter, elle le demande.
try {
Moderate::setConfig(null);
$ouvrir11 = static function (string $nom) use ($dossier): PDO {
    $p = new PDO('sqlite:' . $dossier . '/' . $nom);
    $p->setAttribute(PDO::ATTR_ERRMODE, PDO::ERRMODE_EXCEPTION);
    $p->setAttribute(PDO::ATTR_DEFAULT_FETCH_MODE, PDO::FETCH_ASSOC);
    $p->setAttribute(PDO::ATTR_TIMEOUT, 0);

    return $p;
};
Moderate::monter($ouvrir11('montee.sqlite'));
$ouvrir11('a-monter.sqlite')->exec('CREATE TABLE hote_marques (nom TEXT PRIMARY KEY)');
$libre11 = [];
foreach (['montee.sqlite', 'a-monter.sqlite'] as $nom) {
    $tient = $ouvrir11($nom);
    $tient->exec('BEGIN IMMEDIATE');
    $libre11[$nom] = leve(static fn () => Moderate::monter($ouvrir11($nom)));
    $tient->exec('ROLLBACK');
}
$libre11['montee.sqlite'] === null && str_contains((string) $libre11['a-monter.sqlite'], 'locked')
    ? ok('⭐ quand rien ne manque, monter() répond sous le verrou d\'écriture d\'une autre connexion ; quand il reste à faire, elle le demande')
    : nok('⭐ monter() prend le verrou d\'écriture sans rien avoir à écrire, ou écrit sans lui : ' . dit($libre11));
} catch (Throwable $t) {
    casse('⭐ monter() prend le verrou d\'écriture sans rien avoir à écrire, ou écrit sans lui', $t);
}

// ── ⭐ 12. Le moteur refuse une base incomplète, et nomme ce qui manque ────────
// Une table, une colonne ou un index unique absents : la première écriture du
// moteur lève, avec le nom de ce qui manque et celui de monter(). Un index de
// lecture absent ne l'arrête pas, et monter() le repose.
try {
Moderate::setConfig(Config::prod(SERVICE_HORS_MOTEUR));
$manques12 = [];
foreach ([
    'mod_votes.voter_created_at' => static fn (): PDO => ancienne('0.8.0'),
    'idx_modvotes_unique'        => static function (): PDO { $p = hote(); Moderate::monter($p); $p->exec('DROP INDEX idx_modvotes_unique'); return $p; },
    'mod_sweeps'                 => static function (): PDO { $p = hote(); Moderate::monter($p); $p->exec('DROP TABLE mod_sweeps'); return $p; },
] as $objet => $base) {
    $p = $base();
    $leve = (string) leve(static fn () => Moderate::migrerBans($p));
    if (!str_contains($leve, 'n\'est pas au schéma du moteur') || !str_contains($leve, '« ' . $objet . ' »') || !str_contains($leve, 'Moderate::monter')) {
        $manques12[$objet] = $leve;
    }
}
$refusee12 = hote();
Moderate::monter($refusee12);
$refusee12->exec('DROP INDEX idx_modvotes_target');
$refusee12->exec('CREATE INDEX idx_modvotes_target ON mod_votes(target_id)');
$ecrit12 = (string) leve(static fn () => Moderate::migrerBans($refusee12));
str_contains($ecrit12, 'n\'est pas au schéma du moteur') && str_contains($ecrit12, '« idx_modvotes_target » existe avec une autre définition')
    ? ok('le moteur n\'écrit pas sur une base que monter() refuse : un index d\'une autre définition arrête la première écriture, et il est nommé')
    : nok('le moteur écrit sur une base que monter() refuse : ' . dit($ecrit12));
$sansMontee12 = ancienne('0.8.0');
$vote12 = (string) leve(static fn () => Moderate::applyVote($sansMontee12, 1, 'member', 5, -1, 'un motif de banc assez long pour passer la borne', 'agressif'));
Moderate::setJournal(new class implements Journal {
    public function inscrire(array $acte): void
    {
    }
});
$geste12 = (string) leve(static fn () => Moderate::adminBan($sansMontee12, 5, 1, 'un motif de banc assez long pour passer la borne', 600));
Moderate::setJournal(null);
$nomme12 = static fn (string $leve): bool => str_contains($leve, 'LogicException') && str_contains($leve, 'il manque la table « mod_peines »') && str_contains($leve, 'Moderate::monter');
$nomme12($vote12) && $nomme12($geste12)
    ? ok('⭐ sur une base que monter() n\'a pas vue, un vote et un geste d\'arbitre lèvent en nommant ce qui manque et monter(), pas l\'erreur de la base')
    : nok('⭐ un vote ou un geste d\'arbitre sur une base non montée rend l\'erreur de la base : ' . dit(['vote' => $vote12, 'geste' => $geste12]));
$lecture12 = hote();
Moderate::monter($lecture12);
$lecture12->exec('DROP INDEX idx_modvotes_target');
$passe12 = leve(static fn () => Moderate::migrerBans($lecture12));
$repose12 = etapes(Moderate::monter($lecture12));
$manques12 === [] && $passe12 === null && $repose12 === ['index:idx_modvotes_target']
    ? ok('⭐ sans une colonne, une table ou un index unique, la première écriture du moteur lève en nommant ce qui manque et monter() ; un index de lecture absent ne l\'arrête pas, et monter() le repose')
    : nok('⭐ le moteur écrit sur une base incomplète, ou ne dit pas ce qui manque : ' . dit(['tus' => $manques12, 'index de lecture' => $passe12, 'reposé' => $repose12]));
} catch (Throwable $t) {
    casse('⭐ le moteur écrit sur une base incomplète, ou ne dit pas ce qui manque', $t);
}

// ── ⭐ 13. Entre sa lecture et son verrou, une autre connexion a monté la base ──
// La passe lit ce qui manque, puis demande le verrou d'écriture. Une autre
// connexion monte la base entre les deux : sous le verrou, la passe relit, et n'a
// plus rien à créer.
try {
    Moderate::setConfig(null);
    $lente13 = new ConnexionDoublee('sqlite:' . $dossier . '/doublee.sqlite');
    $lente13->setAttribute(PDO::ATTR_ERRMODE, PDO::ERRMODE_EXCEPTION);
    $lente13->setAttribute(PDO::ATTR_DEFAULT_FETCH_MODE, PDO::FETCH_ASSOC);
    $lente13->avantLeVerrou = static function () use ($dossier): void {
        $autre = new PDO('sqlite:' . $dossier . '/doublee.sqlite');
        $autre->setAttribute(PDO::ATTR_ERRMODE, PDO::ERRMODE_EXCEPTION);
        $autre->setAttribute(PDO::ATTR_DEFAULT_FETCH_MODE, PDO::FETCH_ASSOC);
        Moderate::monter($autre);
    };
    $rendu13 = null;
    $doublee13 = leve(static function () use ($lente13, &$rendu13): void { $rendu13 = Moderate::monter($lente13); });
    $doublee13 === null && $rendu13 === [] && $lente13->avantLeVerrou === null && Moderate::monter($lente13, true) === []
        ? ok('⭐ une base qu\'une autre connexion monte entre la lecture et le verrou n\'est pas montée deux fois : sous le verrou, la passe relit et ne crée rien')
        : nok('⭐ la passe crée sous le verrou ce qu\'elle avait lu absent avant lui : ' . dit(['leve' => $doublee13, 'rendu' => $rendu13]));
} catch (Throwable $t) {
    casse('⭐ la passe crée sous le verrou ce qu\'elle avait lu absent avant lui', $t);
}

// ── ⭐ 13 bis. Sous le verrou, ce qui empêche la passe est relu aussi ──────────
// Entre la lecture et le verrou, une autre connexion inscrit deux votes égaux là
// où l'index unique manque : la passe relit, refuse, et ne crée rien.
try {
    Moderate::setConfig(null);
    $chemin13b = $dossier . '/empechee.sqlite';
    $temoin13b = hote($chemin13b);
    $temoin13b->exec(creationPar('mod_votes'));
    $lente13b = hote($chemin13b, ConnexionDoublee::class);
    $lente13b->avantLeVerrou = static function () use ($chemin13b): void {
        $autre = new PDO('sqlite:' . $chemin13b);
        $autre->setAttribute(PDO::ATTR_ERRMODE, PDO::ERRMODE_EXCEPTION);
        $autre->exec("INSERT INTO mod_votes (voter_id, target_type, target_id, target_author, value, created_at) VALUES (1, 'post', 7, 2, -1, 1), (1, 'post', 7, 2, -1, 2)");
    };
    $leve13b = (string) leve(static fn () => Moderate::monter($lente13b));
    $creees13b = (int) $temoin13b->query("SELECT COUNT(*) FROM main.sqlite_master WHERE name IN ('mod_sweeps', 'idx_modvotes_target')")->fetchColumn();
    str_contains($leve13b, 'porte des doublons') && str_contains($leve13b, 'Rien n\'a été écrit') && $creees13b === 0 && $lente13b->avantLeVerrou === null
        ? ok('⭐ un empêchement apparu entre la lecture et le verrou est relu sous lui : la passe refuse en le nommant, et ne crée rien')
        : nok('⭐ la passe monte une base qu\'un empêchement apparu avant son verrou interdit : ' . dit(['leve' => $leve13b, 'créés' => $creees13b]));
} catch (Throwable $t) {
    casse('⭐ la passe monte une base qu\'un empêchement apparu avant son verrou interdit', $t);
}

// ── ⭐ 14. Les noms se lisent comme la base les lit : sans la casse ─────────────
// Une table et un index que l'hôte a écrits en capitales sont ceux du moteur : la
// passe complète la base, au lieu d'annoncer une création que SQLite refuse.
try {
    Moderate::setConfig(Config::prod(SERVICE_HORS_MOTEUR));
    $maj14 = ancienne('0.8.0');
    $maj14->exec('ALTER TABLE member_moderation RENAME TO renommee14');
    $maj14->exec('ALTER TABLE renommee14 RENAME TO MEMBER_MODERATION');
    $maj14->exec('DROP INDEX idx_modvotes_unique');
    $maj14->exec('CREATE UNIQUE INDEX IDX_MODVOTES_UNIQUE ON mod_votes(voter_id, target_type, target_id)');
    $prevu14 = etapes(Moderate::monter($maj14, true));
    $fait14 = [];
    $leve14 = leve(static function () use ($maj14, &$fait14): void { $fait14 = Moderate::monter($maj14); });
    $leve14 === null && !in_array('table:member_moderation', $prevu14, true) && !in_array('index:idx_modvotes_unique', $prevu14, true)
        && etapes($fait14, 'reprise') === ['reprise:bans'] && Moderate::monter($maj14) === []
        ? ok('⭐ une table et un index écrits en capitales par l\'hôte sont reconnus : la passe complète la base, bans repris ; relancée, rien')
        : nok('⭐ un nom écrit dans une autre casse est pris pour un objet absent : ' . dit(['prévu' => $prevu14, 'leve' => $leve14, 'fait' => etapes($fait14)]));
} catch (Throwable $t) {
    casse('⭐ un nom écrit dans une autre casse est pris pour un objet absent', $t);
}

// ── 15. Ce qui n'empêche rien n'est pas refusé ───────────────────────────────
// Un déclencheur de l'hôte au nom d'une table du moteur, deux signaux sans cause
// sous l'index unique à créer, deux peines fermées d'un même compte : aucun
// n'interdit la passe. Deux peines ouvertes d'un même compte, si.
try {
    Moderate::setConfig(null);
    $decl15 = hote();
    Moderate::monter($decl15);
    $decl15->exec('CREATE TRIGGER mod_votes AFTER INSERT ON posts BEGIN SELECT 1; END');
    $declencheur15 = etapes(Moderate::monter($decl15, true));
    $nuls15 = hote();
    $nuls15->exec((string) preg_replace('/\bcause\s+TEXT\s+NOT\s+NULL/i', 'cause TEXT', creationPar('mod_signaux'), 1, $assouplie15));
    $nuls15->exec('INSERT INTO mod_signaux (account_id, cause, ouvert_le, derniere_le) VALUES (1, NULL, 1, 1), (1, NULL, 2, 2)');
    $sansCause15 = etapes(Moderate::monter($nuls15, true), 'refus');
    $peines15 = hote();
    $peines15->exec(creationPar('mod_peines'));
    $peines15->exec('INSERT INTO mod_peines (account_id, episode, debut, echeance_initiale, echeance, decide_le, fin) VALUES (1, 1, 1, 9, 9, 1, 5), (1, 2, 6, 19, 19, 6, 8)');
    $fermees15 = etapes(Moderate::monter($peines15, true), 'refus');
    $peines15->exec('INSERT INTO mod_peines (account_id, episode, debut, echeance_initiale, echeance, decide_le) VALUES (2, 1, 1, 9, 9, 1), (2, 2, 6, 19, 19, 6)');
    $ouvertes15 = etapes(Moderate::monter($peines15, true), 'refus');
    $declencheur15 === [] && $assouplie15 === 1 && $sansCause15 === [] && $fermees15 === [] && $ouvertes15 === ['refus:idx_peines_ouverte']
        ? ok('un déclencheur de l\'hôte au nom d\'une table, deux signaux sans cause, deux peines fermées d\'un même compte n\'interdisent pas la passe ; deux peines ouvertes d\'un même compte, si')
        : nok('la passe est refusée à tort, ou des doublons vrais passent : '
              . dit(['déclencheur' => $declencheur15, 'sans cause' => $sansCause15, 'fermées' => $fermees15, 'ouvertes' => $ouvertes15]));
} catch (Throwable $t) {
    casse('la passe est refusée à tort, ou des doublons vrais passent', $t);
}

// ── ⭐ 16. Une base montée à moitié à la main se finit ─────────────────────────
// La date du solde est là, la table des votes non : les tables se créent avant
// que les colonnes se remplissent, et la relance n'a plus rien à faire.
try {
    Moderate::setConfig(Config::prod(SERVICE_HORS_MOTEUR));
    $moitie16 = hote();
    $moitie16->exec(schemaDe('0.8.0'));
    $moitie16->exec('ALTER TABLE member_moderation ADD COLUMN chute_soldee_le INTEGER NOT NULL DEFAULT 0');
    $moitie16->exec('DROP TABLE mod_votes');
    $sortes16 = array_map(static fn (string $e): string => (string) strstr($e, ':', true), etapes(Moderate::monter($moitie16, true), 'table', 'colonne', 'index'));
    $fait16 = [];
    $leve16 = leve(static function () use ($moitie16, &$fait16): void { $fait16 = Moderate::monter($moitie16); });
    $rangees16 = $sortes16;
    usort($rangees16, static fn (string $a, string $b): int => array_search($a, ['table', 'colonne', 'index'], true) <=> array_search($b, ['table', 'colonne', 'index'], true));
    $leve16 === null && $sortes16 === $rangees16 && in_array('table:mod_votes', etapes($fait16), true)
        && in_array('colonne:member_moderation.chute_soldee_vote', etapes($fait16), true) && Moderate::monter($moitie16) === []
        ? ok('⭐ une base où la colonne d\'un solde précède la table des votes se monte : les tables d\'abord, puis les colonnes, puis les index ; relancée, rien')
        : nok('⭐ la passe remplit une colonne depuis une table qu\'elle n\'a pas encore créée : ' . dit(['ordre' => $sortes16, 'leve' => $leve16]));
} catch (Throwable $t) {
    casse('⭐ la passe remplit une colonne depuis une table qu\'elle n\'a pas encore créée', $t);
}

// ── ⭐ 17. Un compte qui ne peut pas se faire est dit, pas rendu à zéro ─────────
// Un vote sans la date de son votant, sur une connexion où `accounts` ne se lit
// pas : le constat le dit. Sans vote sans date, il n'y a rien à compter, ni à dire.
try {
    Moderate::setConfig(null);
    $muette17 = static function (): PDO {
        $p = new PDO('sqlite::memory:');
        $p->setAttribute(PDO::ATTR_ERRMODE, PDO::ERRMODE_EXCEPTION);
        $p->setAttribute(PDO::ATTR_DEFAULT_FETCH_MODE, PDO::FETCH_ASSOC);
        Moderate::monter($p);

        return $p;
    };
    $calme17 = Moderate::monter($muette17(), true);
    $sans17 = $muette17();
    $sans17->exec("INSERT INTO mod_votes (voter_id, target_type, target_id, target_author, value, created_at) VALUES (1, 'member', 2, 2, 1, 1)");
    $dit17 = Moderate::monter($sans17, true);
    $calme17 === [] && etapes($dit17) === ['constat:accounts'] && str_contains((string) ($dit17[0]['detail'] ?? ''), 'ne sont pas comptés')
        ? ok('⭐ quand « accounts » ne se lit pas, monter() dit que les votes sans date ne sont pas comptés, au lieu de n\'en rendre aucun ; sans vote sans date, elle ne dit rien')
        : nok('⭐ un compte que la base refuse est rendu à zéro : ' . dit(['sans vote' => etapes($calme17), 'avec' => $dit17]));
} catch (Throwable $t) {
    casse('⭐ un compte que la base refuse est rendu à zéro', $t);
}

// ── ⭐ 18. La transaction qu'un hôte ouvre en SQL ──────────────────────────────
// Sous PHP 8.4, PDO la voit : monter() la refuse et le dit, une reprise et un vote
// s'inscrivent derrière un point de reprise, un geste d'arbitre la refuse. Avant
// 8.4, PDO ne la voit pas, et le moteur non plus : il la rencontre en ouvrant la
// sienne, et lève en nommant la cause et beginTransaction(), sans rien avoir
// écrit, ni en base ni au journal. `PdoDAvant` répond comme PDO avant 8.4 ; la
// connexion ordinaire, comme le PHP qui joue le banc. Ouverte par
// beginTransaction(), la transaction de l'hôte reçoit la reprise sur les deux.
final class JournalCompte implements Journal
{
    public int $actes = 0;

    /** @var list<string> */
    public array $noms = [];

    public function inscrire(array $acte): void
    {
        $this->actes++;
        $this->noms[] = (string) ($acte['acte'] ?? '');
    }
}
try {
    Moderate::setConfig(Config::prod(SERVICE_HORS_MOTEUR));
    $journal18 = new JournalCompte();
    Moderate::setJournal($journal18);
    $mal18 = [];
    foreach ([PDO::class, PdoDAvant::class] as $classe) {
        $neuve = hote(':memory:', $classe);
        $neuve->exec('BEGIN IMMEDIATE');
        $vue = $neuve->inTransaction();
        $refus = (string) leve(static fn () => Moderate::monter($neuve));
        $neuve->exec('ROLLBACK');
        $posees = (int) $neuve->query("SELECT COUNT(*) FROM main.sqlite_master WHERE name LIKE 'mod%'")->fetchColumn();

        $montee = hote(':memory:', $classe);
        Moderate::monter($montee);
        $t = time();
        $montee->exec(sprintf("INSERT INTO accounts (id, username, created_at) VALUES (1, 'un', %d), (2, 'deux', %d)", $t - 90 * 86400, $t - 90 * 86400));
        $montee->exec(sprintf(
            "INSERT INTO member_moderation (account_id, banned_until, ban_debut, ban_origine, updated_at) VALUES (11, %d, %d, 'admin', %d)",
            $t + 3600,
            $t - 10,
            $t
        ));
        $peines = static fn (): int => (int) $montee->query('SELECT COUNT(*) FROM mod_peines')->fetchColumn();
        $avant = empreinte($montee);
        $journal18->actes = 0;
        $montee->exec('BEGIN IMMEDIATE');
        $reprises = $vote = $ban = null;
        $dans  = leve(static function () use ($montee, &$reprises): void { $reprises = Moderate::migrerBans($montee); });
        $voter = leve(static function () use ($montee, &$vote): void { $vote = Moderate::applyVote($montee, 1, 'member', 2, 1); });
        $geste = leve(static function () use ($montee, &$ban): void { $ban = Moderate::adminBan($montee, 2, 1, 'un motif de banc assez long pour passer la borne', 600); });
        $dedans = empreinte($montee);
        $actes = $journal18->actes;
        $montee->exec('ROLLBACK');
        $annulee = $peines();
        $montee->beginTransaction();
        Moderate::migrerBans($montee);
        $montee->commit();
        $validee = $peines();
        $libre = leve(static function () use ($montee): void { $montee->exec('BEGIN IMMEDIATE'); $montee->exec('ROLLBACK'); });
        $nomme = static fn (?string $leve): bool => str_contains((string) $leve, 'LogicException') && str_contains((string) $leve, 'PDO ne la voit pas')
            && str_contains((string) $leve, 'beginTransaction()') && str_contains((string) $leve, 'Rien n\'a été écrit');
        $tenu = $vue
            ? str_contains($refus, 'ne se joue pas dans la transaction d\'un hôte') && $dans === null && $reprises === 1
              && $voter === null && ($vote['ok'] ?? null) === true && $geste === null && ($ban['ok'] ?? null) === false
            : $nomme($refus) && $nomme($dans) && $nomme($voter) && $nomme($geste) && $dedans === $avant && $actes === 0;
        if (!$tenu || $posees !== 0 || $annulee !== 0 || $validee !== 1 || $libre !== null) {
            $mal18[$classe] = ['vue' => $vue, 'monter' => $refus, 'reprise' => $dans ?? $reprises, 'vote' => $voter ?? $vote, 'geste' => $geste ?? $ban,
                'écrit avant le refus' => $dedans !== $avant, 'actes' => $actes, 'posées' => $posees, 'annulée' => $annulee, 'validée' => $validee, 'libre' => $libre];
        }
    }
    Moderate::setJournal(null);
    $chaine18 = hote(':memory:', PdoDAvant::class);
    $chaine18->exec('BEGIN IMMEDIATE');
    try {
        Moderate::monter($chaine18);
        $mal18['cause chaînée'] = 'aucune erreur';
    } catch (LogicException $e) {
        if (!$e->getPrevious() instanceof PDOException || !str_contains($e->getPrevious()->getMessage(), 'within a transaction')) {
            $mal18['cause chaînée'] = $e->getPrevious() === null ? null : get_class($e->getPrevious());
        }
    }
    $chaine18->exec('ROLLBACK');
    $mal18 === []
        ? ok('⭐ dans une transaction que l\'hôte ouvre en SQL : vue de PDO, monter() la refuse, la reprise et le vote s\'y inscrivent, le geste la refuse ; invisible, la première écriture lève en nommant beginTransaction(), sans rien avoir écrit ; ouverte par beginTransaction(), elle reçoit la reprise')
        : nok('⭐ le moteur ne reconnaît pas la transaction qu\'un hôte ouvre en SQL : ' . dit($mal18));
} catch (Throwable $t) {
    Moderate::setJournal(null);
    casse('⭐ le moteur ne reconnaît pas la transaction qu\'un hôte ouvre en SQL', $t);
}

// ── ⭐ 19. Un script qui meurt dans la passe : le moteur défait sa transaction ──
// Un autre processus monte une base nue et s'arrête par `exit()` au premier index
// unique : ni `catch` ni `finally` ne tournent. Sa connexion répond comme PDO avant
// PHP 8.4, qui ne voit pas la transaction ouverte en SQL. Les derniers ordres qu'elle
// reçoit sont ceux du moteur — le retour à son point de garde, puis `ROLLBACK` —, et
// la base reste nue.
try {
    $enfant19 = $dossier . '/mourant.php';
    $base19   = $dossier . '/mourante.sqlite';
    $ordres19 = $dossier . '/mourante.ordres';
    file_put_contents($enfant19, <<<'ENFANT'
        <?php
        declare(strict_types=1);
        require $argv[1] . '/autoload.php';
        final class Mourante extends PDO
        {
            public string $ordres = '';

            public function exec(string $statement): int|false
            {
                file_put_contents($this->ordres, strtok($statement, " \n") . "\n", FILE_APPEND);
                if (str_starts_with($statement, 'CREATE UNIQUE INDEX')) {
                    exit(0);
                }

                return parent::exec($statement);
            }

            public function inTransaction(): bool
            {
                return false;
            }
        }
        $p = new Mourante('sqlite:' . $argv[2]);
        $p->ordres = $argv[3];
        $p->setAttribute(PDO::ATTR_ERRMODE, PDO::ERRMODE_EXCEPTION);
        Pierroons\SelfModerate\Moderate::monter($p);
        ENFANT);
    exec(implode(' ', array_map('escapeshellarg', [PHP_BINARY, '-d', 'memory_limit=256M', $enfant19, $racine, $base19, $ordres19])) . ' 2>&1', $sortie19, $code19);
    $ordres19 = array_values(array_filter(explode("\n", (string) @file_get_contents($ordres19))));
    $restes19 = (int) hote($base19)->query("SELECT COUNT(*) FROM main.sqlite_master WHERE name LIKE 'mod%' OR name = 'member_moderation'")->fetchColumn();
    $code19 === 0 && in_array('BEGIN', $ordres19, true) && in_array('SAVEPOINT', $ordres19, true)
        && array_slice($ordres19, -3) === ['CREATE', 'ROLLBACK', 'ROLLBACK'] && $restes19 === 0
        ? ok('⭐ un script arrêté par exit() au milieu de la passe : le moteur envoie lui-même le ROLLBACK de sa transaction, et la base reste nue')
        : nok('⭐ la transaction du moteur survit au script qui meurt dedans : ' . dit(['code' => $code19, 'derniers ordres' => array_slice($ordres19, -3), 'restes' => $restes19, 'sortie' => $sortie19]));
} catch (Throwable $t) {
    casse('⭐ la transaction du moteur survit au script qui meurt dedans', $t);
}

// ── ⭐ 19 bis. Mort une fois la base validée : le moteur ne défait rien de l'hôte ──
// Le moteur valide sa passe, et le script meurt aussitôt. À l'arrêt, une fonction
// de l'hôte armée avant le moteur ouvre une transaction, qu'une autre, armée après
// lui, valide : la passe est faite, et la ligne de l'hôte reste.
try {
    $enfant19b = $dossier . '/validee.php';
    $base19b   = $dossier . '/validee.sqlite';
    file_put_contents($enfant19b, <<<'ENFANT'
        <?php
        declare(strict_types=1);
        require $argv[1] . '/autoload.php';
        final class Validee extends PDO
        {
            private bool $morte = false;

            public function exec(string $statement): int|false
            {
                $rendu = parent::exec($statement);
                if ($statement === 'COMMIT' && !$this->morte) {
                    $this->morte = true;
                    exit(0);
                }

                return $rendu;
            }

            public function inTransaction(): bool
            {
                return false;
            }
        }
        $p = new Validee('sqlite:' . $argv[2]);
        $p->setAttribute(PDO::ATTR_ERRMODE, PDO::ERRMODE_EXCEPTION);
        $p->exec('CREATE TABLE notes (id INTEGER PRIMARY KEY, texte TEXT)');
        register_shutdown_function(static function () use ($p): void {
            $p->exec('BEGIN');
            $p->exec("INSERT INTO notes (texte) VALUES ('arrêt')");
            register_shutdown_function(static function () use ($p): void {
                try {
                    $p->exec('COMMIT');
                } catch (Throwable $t) {
                    file_put_contents($GLOBALS['argv'][3], get_class($t) . ' : ' . $t->getMessage());
                }
            });
        });
        Pierroons\SelfModerate\Moderate::monter($p);
        ENFANT);
    $refus19b = $dossier . '/validee.refus';
    exec(implode(' ', array_map('escapeshellarg', [PHP_BINARY, '-d', 'memory_limit=256M', $enfant19b, $racine, $base19b, $refus19b])) . ' 2>&1', $sortie19b, $code19b);
    $lue19b = hote($base19b);
    $notes19b = (int) $lue19b->query('SELECT COUNT(*) FROM notes')->fetchColumn();
    $montee19b = Moderate::monter($lue19b, true);
    $commit19b = (string) @file_get_contents($refus19b);
    $code19b === 0 && $notes19b === 1 && $commit19b === '' && etapes($montee19b, 'table', 'colonne', 'index') === []
        ? ok('⭐ un script qui meurt une fois la passe validée : la passe est faite, et la transaction que l\'hôte ouvre ensuite à l\'arrêt n\'est pas défaite par le moteur')
        : nok('⭐ le moteur défait à l\'arrêt une transaction de l\'hôte, après avoir validé la sienne : '
              . dit(['code' => $code19b, 'notes' => $notes19b, 'validation de l\'hôte' => $commit19b, 'à faire' => etapes($montee19b)]));
} catch (Throwable $t) {
    casse('⭐ le moteur défait à l\'arrêt une transaction de l\'hôte, après avoir validé la sienne', $t);
}

// ── ⭐ 19 ter. Mort dans la passe : le moteur ne défait pas ce que l'hôte rouvre ──
// Le script meurt dans la transaction du moteur. Une fonction d'arrêt de l'hôte, armée
// avant, la défait elle-même puis ouvre la sienne, qu'une autre, armée après le moteur,
// valide : sans son point de garde, la transaction n'est plus celle du moteur, qui n'y
// touche pas. La ligne de l'hôte reste, la base du moteur est nue.
try {
    $enfant19t = $dossier . '/rouverte.php';
    $base19t   = $dossier . '/rouverte.sqlite';
    $refus19t  = $dossier . '/rouverte.refus';
    file_put_contents($enfant19t, <<<'ENFANT'
        <?php
        declare(strict_types=1);
        require $argv[1] . '/autoload.php';
        final class Rouverte extends PDO
        {
            public function exec(string $statement): int|false
            {
                if (str_starts_with($statement, 'CREATE UNIQUE INDEX')) {
                    exit(0);
                }

                return parent::exec($statement);
            }

            public function inTransaction(): bool
            {
                return false;
            }
        }
        $p = new Rouverte('sqlite:' . $argv[2]);
        $p->setAttribute(PDO::ATTR_ERRMODE, PDO::ERRMODE_EXCEPTION);
        $p->exec('CREATE TABLE notes (id INTEGER PRIMARY KEY, texte TEXT)');
        register_shutdown_function(static function () use ($p): void {
            $p->exec('ROLLBACK');
            $p->exec('BEGIN');
            $p->exec("INSERT INTO notes (texte) VALUES ('arrêt')");
            register_shutdown_function(static function () use ($p): void {
                try {
                    $p->exec('COMMIT');
                } catch (Throwable $t) {
                    file_put_contents($GLOBALS['argv'][3], get_class($t) . ' : ' . $t->getMessage());
                }
            });
        });
        Pierroons\SelfModerate\Moderate::monter($p);
        ENFANT);
    exec(implode(' ', array_map('escapeshellarg', [PHP_BINARY, '-d', 'memory_limit=256M', $enfant19t, $racine, $base19t, $refus19t])) . ' 2>&1', $sortie19t, $code19t);
    $lue19t = hote($base19t);
    $notes19t = (int) $lue19t->query('SELECT COUNT(*) FROM notes')->fetchColumn();
    $restes19t = (int) $lue19t->query("SELECT COUNT(*) FROM main.sqlite_master WHERE name LIKE 'mod%' OR name = 'member_moderation'")->fetchColumn();
    $commit19t = (string) @file_get_contents($refus19t);
    $code19t === 0 && $notes19t === 1 && $restes19t === 0 && $commit19t === ''
        ? ok('⭐ un script qui meurt dans la passe, dont l\'hôte défait la transaction et en rouvre une à l\'arrêt : le moteur ne la touche pas, la ligne de l\'hôte reste')
        : nok('⭐ le moteur défait à l\'arrêt une transaction que l\'hôte a rouverte : '
              . dit(['code' => $code19t, 'notes' => $notes19t, 'restes' => $restes19t, 'validation de l\'hôte' => $commit19t]));
} catch (Throwable $t) {
    casse('⭐ le moteur défait à l\'arrêt une transaction que l\'hôte a rouverte', $t);
}

// ── 20. La reprise des signaux dit les cases qu'elle referme ──────────────────
// Une case ouverte dont l'état ne tient plus — une chute à zéro hors convalescence
// — est refermée sans signal : le rapport la compte, à côté des signaux repris.
try {
    Moderate::setConfig(Config::prod(SERVICE_HORS_MOTEUR));
    $cases20 = ancienne('0.6.0');
    $cases20->exec(sprintf(
        "INSERT INTO member_moderation (account_id, reputation, strikes, voting_rights, banned_until, ban_debut, ban_origine, ban_motif,
                                        needs_review, review_reason, convalescent, updated_at)
         VALUES (3, 0, 0, 1, 0, 0, NULL, NULL, 1, 'reputation_zero', 0, %d)",
        time()
    ));
    $reprise20 = array_values(array_filter(Moderate::monter($cases20), static fn (array $e): bool => $e['etape'] . ':' . $e['objet'] === 'reprise:signaux'))[0] ?? [];
    $case20 = (int) $cases20->query('SELECT needs_review FROM member_moderation WHERE account_id = 3')->fetchColumn();
    ($reprise20['comptes'] ?? null) === 2 && ($reprise20['cases_fermees'] ?? null) === 1 && $case20 === 0
        ? ok('la reprise des signaux rend, avec les signaux repris, le nombre de cases qu\'elle referme parce que leur état ne tient plus')
        : nok('la reprise des signaux referme une case sans le dire : ' . dit(['reprise' => $reprise20, 'case' => $case20]));
} catch (Throwable $t) {
    casse('la reprise des signaux referme une case sans le dire', $t);
}

// ── ⭐ 21. Une lecture que la base refuse n'est pas « aucun désaccord » ─────────
// Une case ouverte sans signal, que la liste de l'arbitre refuse de taire. Sous un
// PDO silencieux, pendant qu'une autre connexion tient la base : la liste lève,
// elle ne rend pas « rien à revoir », et dit la cause que la base a rendue. Le moteur
// passe la connexion en mode exception le temps de l'appel, et rend à l'hôte son mode.
try {
    Moderate::setConfig(null);
    $chemin21 = $dossier . '/silencieuse.sqlite';
    $arbitre21 = hote($chemin21);
    Moderate::monter($arbitre21);
    $arbitre21->exec(sprintf("INSERT INTO member_moderation (account_id, needs_review, review_reason, updated_at) VALUES (10, 1, 'salve_rapide', %d)", time()));
    $vue21 = (string) leve(static fn () => Moderate::flaggedForReview($arbitre21));
    $arbitre21->setAttribute(PDO::ATTR_ERRMODE, PDO::ERRMODE_SILENT);
    $arbitre21->setAttribute(PDO::ATTR_TIMEOUT, 0);
    $tient21 = new PDO('sqlite:' . $chemin21);
    $tient21->exec('BEGIN EXCLUSIVE');
    $rendu21 = null;
    $sous21 = (string) leve(static function () use ($arbitre21, &$rendu21): void { $rendu21 = Moderate::flaggedForReview($arbitre21); });
    $mode21 = $arbitre21->getAttribute(PDO::ATTR_ERRMODE);
    $tient21->exec('ROLLBACK');
    str_contains($vue21, 'migrerSignaux') && $rendu21 === null && str_contains($sous21, 'locked') && $mode21 === PDO::ERRMODE_SILENT
        ? ok('⭐ sous un PDO silencieux, une liste de l\'arbitre que la base refuse de lire lève : elle ne rend pas « rien à revoir » sur une reprise oubliée')
        : nok('⭐ une lecture refusée se lit « aucun désaccord » : ' . dit(['lisible' => $vue21, 'refusée' => $sous21, 'rendu' => $rendu21, 'mode rendu' => $mode21]));
} catch (Throwable $t) {
    casse('⭐ une lecture refusée se lit « aucun désaccord »', $t);
}

// ── ⭐ 22. Les constats suivent aussi une passe qui a écrit ────────────────────
// Un index de lecture manque, et une case est ouverte sans signal : la passe
// repose l'index, et dit le désaccord qu'elle ne répare pas.
try {
    Moderate::setConfig(null);
    $fin22 = hote();
    Moderate::monter($fin22);
    $fin22->exec('DROP INDEX idx_modvotes_target');
    $fin22->exec(sprintf("INSERT INTO member_moderation (account_id, needs_review, review_reason, updated_at) VALUES (10, 1, 'salve_rapide', %d)", time()));
    $rendu22 = etapes(Moderate::monter($fin22));
    $rendu22 === ['index:idx_modvotes_target', 'constat:reprise_signaux']
        ? ok('⭐ une passe qui a écrit rend aussi ses constats : l\'index reposé, et la case ouverte sans signal qu\'elle ne répare pas')
        : nok('⭐ une passe qui a écrit tait ce qu\'elle ne répare pas : ' . dit($rendu22));
} catch (Throwable $t) {
    casse('⭐ une passe qui a écrit tait ce qu\'elle ne répare pas', $t);
}

// ── 23. Le schéma posé garde ses contraintes ──────────────────────────────────
try {
    Moderate::setConfig(null);
    $neuve23 = hote();
    Moderate::monter($neuve23);
    $valeur23 = (string) leve(static fn () => $neuve23->exec("INSERT INTO mod_votes (voter_id, target_type, target_id, target_author, value, created_at) VALUES (1, 'member', 2, 2, 2, 1)"));
    $cible23 = (string) leve(static fn () => $neuve23->exec("INSERT INTO mod_votes (voter_id, target_type, target_id, target_author, value, created_at) VALUES (1, 'fil', 2, 2, 1, 1)"));
    $horloge23 = (string) leve(static fn () => $neuve23->exec('INSERT INTO mod_horloge (id, instant) VALUES (2, 1)'));
    str_contains($valeur23, 'CHECK') && str_contains($cible23, 'CHECK') && str_contains($horloge23, 'CHECK')
        ? ok('sur une base que monter() a posée, un vote d\'une autre valeur que -1 ou 1, une cible d\'un autre type, une seconde ligne d\'horloge sont refusés par la base')
        : nok('le schéma posé par monter() a perdu une contrainte : ' . dit(['valeur' => $valeur23, 'cible' => $cible23, 'horloge' => $horloge23]));
} catch (Throwable $t) {
    casse('le schéma posé par monter() a perdu une contrainte', $t);
}

// ── ⭐ 24. Le filtre d'un index partiel se lit comme SQLite le lit ─────────────
// Entre guillemets doubles, un nom de colonne de la table est cette colonne ;
// autre chose est une chaîne. `WHERE ""` fait un index partiel qui n'exclut rien,
// `fin IS "NULL"` un index qui n'indexe rien : refusés, comme un index d'une autre
// définition. Les commentaires se lisent de gauche à droite : un `/*` dans un `--`
// n'ouvre rien. Une collation dont le nom cache `)WHERE` laisse lire un filtre à un
// index qui n'en a pas : seul le drapeau partiel le refuse. Le filtre du moteur écrit
// autrement — collé à la parenthèse, sur deux lignes, en minuscules, le nom de sa
// colonne entre guillemets ou crochets, suivi d'un commentaire non fermé — est le sien.
try {
    Moderate::setConfig(null);
    $mal24 = [];
    foreach ([
        'votes, WHERE ""'      => ['idx_modvotes_unique', 'CREATE UNIQUE INDEX idx_modvotes_unique ON mod_votes(voter_id, target_type, target_id) WHERE ""', true],
        'signaux, WHERE ""'    => ['idx_signaux_compte', 'CREATE UNIQUE INDEX idx_signaux_compte ON mod_signaux(account_id, cause) WHERE ""', true],
        'fin IS "NULL"'        => ['idx_peines_ouverte', 'CREATE UNIQUE INDEX idx_peines_ouverte ON mod_peines(account_id) WHERE fin IS "NULL"', true],
        '"fin IS NULL"'        => ['idx_peines_ouverte', 'CREATE UNIQUE INDEX idx_peines_ouverte ON mod_peines(account_id) WHERE "fin IS NULL"', true],
        '"fin" IS NULL'        => ['idx_peines_ouverte', 'CREATE UNIQUE INDEX idx_peines_ouverte ON mod_peines(account_id) WHERE "fin" IS NULL', false],
        'collé'                => ['idx_peines_ouverte', 'CREATE UNIQUE INDEX idx_peines_ouverte ON mod_peines(account_id)WHERE fin IS NULL', false],
        'deux lignes, [FIN]'   => ['idx_peines_ouverte', "CREATE UNIQUE INDEX idx_peines_ouverte ON mod_peines(account_id)\n  where [FIN]\n  is null", false],
        'commentaire non fermé' => ['idx_peines_ouverte', 'CREATE UNIQUE INDEX idx_peines_ouverte ON mod_peines(account_id) WHERE fin IS NULL /* note', false],
        'commentaires croisés' => ['idx_peines_ouverte', "CREATE UNIQUE INDEX idx_peines_ouverte ON mod_peines(account_id) WHERE (fin IS NULL -- /*\n AND 0 -- */\n)", true],
        'filtre en commentaire' => ['idx_modvotes_unique', "CREATE UNIQUE INDEX idx_modvotes_unique ON mod_votes(voter_id, target_type, target_id) -- /*\n WHERE 0 -- */", true],
        'collation qui cache un filtre' => ['idx_peines_ouverte', 'CREATE UNIQUE INDEX idx_peines_ouverte ON mod_peines(account_id COLLATE "x)WHERE fin IS NULL--")', true],
    ] as $cas => [$index, $sql, $refuse]) {
        $p = hote();
        $p->sqliteCreateCollation('x)WHERE fin IS NULL--', 'strcmp');
        Moderate::monter($p);
        $p->exec('DROP INDEX ' . $index);
        $p->exec($sql);
        $refuse24 = in_array('refus:' . $index, etapes(Moderate::monter($p, true), 'refus'), true);
        if ($refuse24 !== $refuse) {
            $mal24[$cas] = $refuse24 ? 'refusé à tort' : 'accepté';
        }
    }
    $mal24 === []
        ? ok('⭐ un filtre d\'index qui cache une chaîne entre guillemets doubles est refusé ; le filtre du moteur collé, sur deux lignes, en minuscules ou son nom entre guillemets est reconnu')
        : nok('⭐ le filtre d\'un index se lit autrement que SQLite le lit : ' . dit($mal24));
} catch (Throwable $t) {
    casse('⭐ le filtre d\'un index se lit autrement que SQLite le lit', $t);
}

// ── ⭐ 25. Une colonne de l'hôte sur une table du moteur ───────────────────────
// `NOT NULL` sans défaut — `DEFAULT NULL` n'en est pas un —, ou dans une clé
// primaire composée : le moteur n'y inscrirait aucune ligne, monter() la refuse et
// l'écriture lève. Avec un défaut, ou admettant `NULL`, elle ne gêne rien ; l'alias
// du rowid non plus, que la base numérote seule — pas `INT`, pas `DESC`, pas une clé
// d'une table `WITHOUT ROWID`. Ce que la lecture ne peut pas juger — une colonne
// générée à `NULL`, un `CHECK` — lève à l'écriture, sur les trois tables où le moteur
// pose une ligne sans la nommer : les comptes, les signaux, l'horloge ; et sur celle des
// tranches de balayage, dont seul un refus d'unicité se lit « tranche prise ». Une colonne générée qui vaut `NULL` sous `NOT NULL` échappe à
// la lecture du schéma : la ligne d'un compte qui ne s'inscrit pas lève en le disant.
try {
    Moderate::setConfig(Config::prod(SERVICE_HORS_MOTEUR));
    $mal25 = [];
    foreach ([
        'DEFAULT NULL'   => ['x INTEGER NOT NULL DEFAULT NULL', true],
        'DEFAULT (NULL)' => ['x INTEGER NOT NULL DEFAULT (NULL)', true],
        'DEFAULT 0'      => ['x INTEGER NOT NULL DEFAULT 0', false],
        "DEFAULT ''"     => ["x TEXT NOT NULL DEFAULT ''", false],
        'NULL admis'     => ['x INTEGER', false],
    ] as $cas => [$colonne, $refuse]) {
        $p = hote();
        Moderate::monter($p);
        $p->exec('ALTER TABLE member_moderation ADD COLUMN ' . $colonne);
        $refuse25 = in_array('refus:member_moderation', etapes(Moderate::monter($p, true), 'refus'), true);
        $ecrit25  = leve(static fn () => Moderate::migrerBans($p));
        $ligne25  = $refuse ? null : leve(static fn () => Moderate::ensureRow($p, 9));
        $tenu25   = $refuse
            ? $refuse25 && str_contains((string) $ecrit25, 'NOT NULL et sans valeur par défaut')
            : !$refuse25 && $ecrit25 === null && $ligne25 === null
              && (int) $p->query('SELECT COUNT(*) FROM member_moderation WHERE account_id = 9')->fetchColumn() === 1;
        if (!$tenu25) {
            $mal25[$cas] = ['refusée' => $refuse25, 'écriture' => $ecrit25, 'ligne' => $ligne25];
        }
    }
    $cle25 = hote();
    $cle25->exec((string) preg_replace(
        '/\)\s*$/',
        ', PRIMARY KEY (account_id, locataire))',
        str_replace('account_id INTEGER PRIMARY KEY', 'account_id INTEGER NOT NULL, locataire TEXT NOT NULL', creationPar('member_moderation'))
    ));
    if (!in_array('refus:member_moderation', etapes(Moderate::monter($cle25, true), 'refus'), true)) {
        $mal25['clé composée'] = etapes(Moderate::monter($cle25, true));
    }
    $alias25 = hote();
    $alias25->exec('CREATE TABLE mod_sweeps (rid INTEGER PRIMARY KEY NOT NULL, slot INTEGER UNIQUE)');
    if (etapes(Moderate::monter($alias25, true), 'refus') !== []) {
        $mal25['alias du rowid'] = etapes(Moderate::monter($alias25, true), 'refus');
    }
    $generee25 = hote();
    Moderate::monter($generee25);
    $generee25->exec('ALTER TABLE member_moderation ADD COLUMN g INTEGER AS (NULL) NOT NULL');
    $ligneG25 = (string) leve(static fn () => Moderate::ensureRow($generee25, 9));
    if (!str_contains($ligneG25, 'LogicException') || !str_contains($ligneG25, 'member_moderation (account_id = 9) ne s\'inscrit pas')) {
        $mal25['générée'] = $ligneG25;
    }
    foreach ([
        'clé (rid, slot)'          => ['CREATE TABLE mod_sweeps (rid INTEGER NOT NULL, slot INTEGER NOT NULL, PRIMARY KEY (rid, slot))', true],
        'INT PRIMARY KEY'          => ['CREATE TABLE mod_sweeps (rid INT PRIMARY KEY NOT NULL, slot INTEGER UNIQUE)', true],
        'INTEGER PRIMARY KEY DESC' => ['CREATE TABLE mod_sweeps (rid INTEGER PRIMARY KEY DESC NOT NULL, slot INTEGER UNIQUE)', true],
        'WITHOUT ROWID'            => ['CREATE TABLE mod_sweeps (rid INTEGER PRIMARY KEY NOT NULL, slot INTEGER UNIQUE) WITHOUT ROWID', true],
        'PRIMARY KEY (rid DESC)'   => ['CREATE TABLE mod_sweeps (rid INTEGER NOT NULL, slot INTEGER UNIQUE, PRIMARY KEY (rid DESC))', false],
    ] as $cas => [$sql, $refuse]) {
        $sw25 = hote();
        $sw25->exec($sql);
        if (in_array('refus:mod_sweeps', etapes(Moderate::monter($sw25, true), 'refus'), true) !== $refuse) {
            $mal25[$cas] = etapes(Moderate::monter($sw25, true), 'refus');
        }
    }
    $minuscules25 = hote();
    Moderate::monter($minuscules25);
    $minuscules25->exec('ALTER TABLE member_moderation ADD COLUMN x INTEGER NOT NULL DEFAULT null');
    if (!in_array('refus:member_moderation', etapes(Moderate::monter($minuscules25, true), 'refus'), true)) {
        $mal25['DEFAULT null'] = etapes(Moderate::monter($minuscules25, true));
    }
    // Les deux autres `INSERT OR IGNORE` du moteur : le signal d'une salve, et la ligne d'horloge.
    $t25 = time();
    $salve25 = hote();
    Moderate::monter($salve25);
    $salve25->exec('ALTER TABLE mod_signaux ADD COLUMN g INTEGER AS (NULL) NOT NULL');
    foreach ([4, 5, 6] as $k => $v) {
        $salve25->exec(sprintf(
            "INSERT INTO mod_votes (voter_id, target_type, target_id, target_author, value, reason, reason_code, effet, created_at)
             VALUES (%d, 'member', 3, 3, -1, 'un motif de banc assez long pour passer la borne', 'agressif', 0, %d)",
            $v,
            $t25 - 30 + $k
        ));
    }
    $signal25 = (string) leve(static fn () => Moderate::detectPackVoting($salve25, 3));
    if (!str_contains($signal25, 'mod_signaux (account_id = 3, cause = salve_rapide) ne s\'inscrit pas')) {
        $mal25['signal'] = $signal25;
    }
    $tranche25 = hote();
    Moderate::monter($tranche25);
    $tranche25->exec('ALTER TABLE mod_sweeps ADD COLUMN g INTEGER AS (NULL) NOT NULL');
    $tranche25->exec(sprintf("INSERT INTO accounts (id, username, created_at) VALUES (1, 'un', %d), (2, 'deux', %d)", $t25 - 90 * 86400, $t25 - 90 * 86400));
    $balaye25 = (string) leve(static fn () => Moderate::applyVote($tranche25, 1, 'member', 2, -1, 'un motif de banc assez long pour passer la borne', 'agressif'));
    if (!str_contains($balaye25, 'NOT NULL constraint failed: mod_sweeps.g')) {
        $mal25['tranche du balayage'] = $balaye25;
    }
    $lecture25 = hote();
    Moderate::monter($lecture25);
    $lecture25->setAttribute(PDO::ATTR_ERRMODE, PDO::ERRMODE_SILENT);
    $lecture25->exec('PRAGMA query_only = 1');
    $seule25 = (string) leve(static fn () => Moderate::ensureRow($lecture25, 9));
    if (!str_contains($seule25, 'readonly') || $lecture25->getAttribute(PDO::ATTR_ERRMODE) !== PDO::ERRMODE_SILENT) {
        $mal25['refus silencieux'] = [$seule25, $lecture25->getAttribute(PDO::ATTR_ERRMODE)];
    }
    $horloge25 = hote();
    $horloge25->exec('CREATE TABLE mod_horloge (id INTEGER PRIMARY KEY CHECK (id = 1), instant INTEGER NOT NULL CHECK (instant < 0))');
    $instant25 = (string) leve(static fn () => Moderate::monter($horloge25));
    if (!str_contains($instant25, 'mod_horloge (id = 1) ne s\'inscrit pas')) {
        $mal25['horloge'] = $instant25;
    }
    $mal25 === []
        ? ok('⭐ une colonne de l\'hôte NOT NULL sans défaut, DEFAULT NULL ou dans une clé composée est refusée ; avec un défaut, admettant NULL ou alias du rowid, elle ne gêne rien ; générée à NULL, la ligne qui ne s\'inscrit pas lève')
        : nok('⭐ une colonne de l\'hôte qui interdit les lignes du moteur passe, ou une colonne inoffensive est refusée : ' . dit($mal25));
} catch (Throwable $t) {
    casse('⭐ une colonne de l\'hôte qui interdit les lignes du moteur passe, ou une colonne inoffensive est refusée', $t);
}

// ── ⭐ 26. Une table du moteur doublée, déplacée, ou nommée dans une autre casse ──
// Une table temporaire en capitales, ou une vue temporaire, qui double une table du
// moteur ; une table du moteur absente de la base principale et présente, en
// capitales, dans la base temporaire : refusées. Une colonne du moteur que l'hôte a
// posée dans une autre casse est la sienne : la passe ne la recrée pas.
try {
    Moderate::setConfig(null);
    $mal26 = [];
    foreach ([
        'table temporaire en capitales' => ['CREATE TEMP TABLE MOD_VOTES (id INTEGER)', null, 'refus:mod_votes'],
        'vue temporaire'                => ['CREATE TEMP VIEW mod_votes AS SELECT * FROM main.mod_votes', null, 'refus:mod_votes'],
        'ailleurs, en capitales'        => ['CREATE TEMP TABLE MOD_SIGNAUX (id INTEGER)', 'mod_signaux', 'refus:mod_signaux'],
    ] as $cas => [$sql, $retiree, $attendu]) {
        $p = hote();
        Moderate::monter($p);
        if ($retiree !== null) {
            $p->exec('DROP TABLE ' . $retiree);
        }
        $p->exec($sql);
        $refus26 = etapes(Moderate::monter($p, true), 'refus');
        if (!in_array($attendu, $refus26, true)) {
            $mal26[$cas] = $refus26;
        }
    }
    Moderate::setConfig(Config::prod(SERVICE_HORS_MOTEUR));
    $casse26 = ancienne('0.8.0');
    $casse26->exec('ALTER TABLE member_moderation ADD COLUMN Chute_Soldee_Le INTEGER NOT NULL DEFAULT 0');
    $prevu26 = etapes(Moderate::monter($casse26, true), 'colonne');
    $leve26  = leve(static fn () => Moderate::monter($casse26));
    if (in_array('colonne:member_moderation.chute_soldee_le', $prevu26, true) || $leve26 !== null || Moderate::monter($casse26) !== []) {
        $mal26['colonne en capitales'] = ['prévu' => $prevu26, 'leve' => $leve26];
    }
    $mal26 === []
        ? ok('⭐ une table temporaire en capitales ou une vue temporaire qui double une table du moteur, une table du moteur hors de la base principale, sont refusées ; une colonne du moteur posée dans une autre casse n\'est pas recréée')
        : nok('⭐ un double, un déplacement ou une autre casse échappent à la lecture du schéma : ' . dit($mal26));
} catch (Throwable $t) {
    casse('⭐ un double, un déplacement ou une autre casse échappent à la lecture du schéma', $t);
}

// ── ⭐ 27. Sur une base non montée, les lectures de l'arbitre et le balayage nomment monter() ──
// Sur une base 0.6.0 ou 0.8.0, les listes de l'arbitre et le balayage lèvent en
// nommant ce qui manque et monter(), pas l'erreur de la base — table ou colonne
// absente ; le balayage aussi quand aucun compte n'est dû, dans sa relecture des
// quorums, et sur une base montée qui a perdu une colonne. Les listes aussi sur une
// base montée qui a perdu `mod_peines`.
try {
    Moderate::setConfig(Config::prod(SERVICE_HORS_MOTEUR));
    $mal27 = [];
    $bases27 = [
        '0.6.0'         => static fn (): PDO => ancienne('0.6.0'),
        '0.8.0'         => static fn (): PDO => ancienne('0.8.0'),
        '0.8.0, aucun compte dû' => static function (): PDO { $p = hote(); $p->exec(schemaDe('0.8.0')); return $p; },
        'sans mod_peines' => static function (): PDO { $p = hote(); Moderate::monter($p); $p->exec('DROP TABLE mod_peines'); return $p; },
    ];
    foreach ($bases27 as $base => $ouvrir) {
        foreach (['flaggedForReview', 'bansEnCours', 'signauxOuverts', ...($base === 'sans mod_peines' ? [] : ['balayerBansEchus'])] as $entree) {
            $p = $ouvrir();
            $leve27 = (string) leve(static fn () => Moderate::$entree($p));
            if (!str_contains($leve27, 'n\'est pas au schéma du moteur') || !str_contains($leve27, 'Moderate::monter')) {
                $mal27[$base . ' ' . $entree] = $leve27;
            }
        }
    }
    foreach ([
        'migrerSignaux() sur une 0.6.0' => static fn () => Moderate::migrerSignaux(ancienne('0.6.0')),
        'ensureRow() sur une base nue'  => static fn () => Moderate::ensureRow(hote(), 9),
        // Toutes ses tables, une colonne en moins : la relecture des quorums la rencontre.
        'balayerBansEchus() sur une base montée qui a perdu une colonne' => static function (): void {
            $p = hote();
            Moderate::monter($p);
            $p->exec('ALTER TABLE member_moderation DROP COLUMN soutien_lu_le');
            Moderate::balayerBansEchus($p);
        },
    ] as $cas => $jouer) {
        $leve27 = (string) leve($jouer);
        if (!str_contains($leve27, 'n\'est pas au schéma du moteur') || !str_contains($leve27, 'Moderate::monter')) {
            $mal27[$cas] = $leve27;
        }
    }
    $mal27 === []
        ? ok('⭐ sur une base 0.6.0, 0.8.0 ou privée d\'une table, les listes de l\'arbitre, le balayage, la reprise des signaux et la ligne d\'un compte nomment ce qui manque et monter(), pas l\'erreur de la base')
        : nok('⭐ une lecture de l\'arbitre ou le balayage rend l\'erreur de la base sur une base non montée : ' . dit($mal27));
} catch (Throwable $t) {
    casse('⭐ une lecture de l\'arbitre ou le balayage rend l\'erreur de la base sur une base non montée', $t);
}

// ── ⭐ 28. Une écriture de l'hôte encore en cours n'est pas défaite en silence ──
// L'hôte inscrit une ligne par `INSERT … RETURNING`, lit son identifiant et garde
// la requête ouverte, puis appelle le moteur sur une connexion neuve. Ce qui
// n'écrit rien — monter() sur une base montée, à blanc ou non, un balayage sans
// compte dû, un vote refusé — laisse sa ligne. Ce qui écrit — un vote compté, la
// détection des salves sans cible — se voit refuser son point de garde, défait la ligne
// avec la transaction qu'il venait d'ouvrir, et lève en nommant la requête ouverte : pas
// en silence.
try {
    Moderate::setConfig(Config::prod(SERVICE_HORS_MOTEUR));
    $chemin28 = $dossier . '/en-vol.sqlite';
    $base28 = hote($chemin28);
    Moderate::monter($base28);
    $base28->exec(sprintf("INSERT INTO accounts (id, username, created_at) VALUES (1, 'un', %d)", time() - 90 * 86400));
    $base28 = null;
    $mal28 = [];
    foreach ([
        'monter()'         => static fn (PDO $p): mixed => Moderate::monter($p),
        'monter() à blanc' => static fn (PDO $p): mixed => Moderate::monter($p, true),
        'balayage'         => static fn (PDO $p): mixed => Moderate::balayerBansEchus($p),
        'vote refusé'      => static fn (PDO $p): mixed => Moderate::applyVote($p, 1, 'member', 1, 1),
    ] as $appel => $jouer) {
        $p = hote($chemin28);
        $enVol = $p->prepare('INSERT INTO posts (account_id) VALUES (1) RETURNING id');
        $enVol->execute();
        $id28 = (int) $enVol->fetchColumn();
        $leve28 = leve(static fn () => $jouer($p));
        $enVol = null;
        $la28 = (int) $p->query('SELECT COUNT(*) FROM posts WHERE id = ' . $id28)->fetchColumn();
        if ($la28 !== 1 || $leve28 !== null) {
            $mal28[$appel] = ['ligne' => $la28, 'leve' => $leve28];
        }
        $p->exec('DELETE FROM posts');
        $p = null;
    }
    $t28 = time();
    $salve28 = hote($chemin28);
    $salve28->exec(sprintf("INSERT INTO accounts (id, username, created_at) VALUES (2, 'deux', %d)", $t28 - 90 * 86400));
    foreach ([4, 5, 6] as $k => $v) {
        $salve28->exec(sprintf(
            "INSERT INTO mod_votes (voter_id, target_type, target_id, target_author, value, reason, reason_code, effet, created_at)
             VALUES (%d, 'member', 3, 3, -1, 'un motif de banc assez long pour passer la borne', 'agressif', 0, %d)",
            $v,
            $t28 - 30 + $k
        ));
    }
    $salve28 = null;
    foreach ([
        'vote compté'        => static fn (PDO $p): mixed => Moderate::applyVote($p, 1, 'member', 2, 1),
        'salves sans cible'  => static fn (PDO $p): mixed => Moderate::detectPackVoting($p),
    ] as $appel => $jouer) {
        $p = hote($chemin28);
        $enVol = $p->prepare('INSERT INTO posts (account_id) VALUES (1) RETURNING id');
        $enVol->execute();
        $enVol->fetchColumn();
        $leve28 = (string) leve(static fn () => $jouer($p));
        $enVol = null;
        if (!str_contains($leve28, 'LogicException') || !str_contains($leve28, 'une requête reste ouverte sur cette connexion')) {
            $mal28[$appel] = $leve28;
        }
        $p = null;
    }
    $mal28 === []
        ? ok('⭐ une écriture de l\'hôte encore en cours survit à monter(), à blanc ou non, à un balayage sans compte dû et à un vote refusé ; un vote compté et la détection des salves sans cible lèvent en nommant la requête ouverte')
        : nok('⭐ le moteur défait en silence une écriture de l\'hôte encore en cours : ' . dit($mal28));
} catch (Throwable $t) {
    casse('⭐ le moteur défait en silence une écriture de l\'hôte encore en cours', $t);
}

// ── 29. Un préalable qui manque se dit une fois ────────────────────────────────
// La passe qui reprend des bans sous `Messagerie::DM` exige l'index de la paire : son
// refus entre dans celui de monter() sans son préfixe ni son point final.
try {
    Moderate::setConfig(Config::prod(Messagerie::DM));
    $dm29 = ancienne('0.6.0');
    $dm29->exec('CREATE TABLE dm (sender_id INTEGER, recipient_id INTEGER, created_at INTEGER)');
    $leve29 = (string) leve(static fn () => Moderate::monter($dm29));
    substr_count($leve29, 'SelfModerate :') === 1 && !str_contains($leve29, '..') && str_contains($leve29, 'paire')
        && str_contains($leve29, 'Rien n\'a été écrit')
        ? ok('le préalable de l\'index de la paire entre dans le refus de monter() sans son préfixe ni son point final')
        : nok('le refus de monter() emboîte le message d\'un préalable : ' . dit($leve29));
} catch (Throwable $t) {
    casse('le refus de monter() emboîte le message d\'un préalable', $t);
}

// ── ⭐ 30. Sous un PDO silencieux ou qui avertit, la transaction invisible se nomme aussi ──
// Une connexion qui répond comme PDO avant 8.4, une transaction de l'hôte ouverte en
// SQL, la connexion en mode silencieux, puis en avertissements qu'un gestionnaire change
// en exceptions : un vote, un geste et la détection des salves sans cible lèvent l'erreur
// nommée — la détection ne l'avale pas en sautant le compte —, rien n'est écrit, ni en
// base ni au journal, et la connexion garde son mode.
try {
    Moderate::setConfig(Config::prod(SERVICE_HORS_MOTEUR));
    $journal30 = new JournalCompte();
    Moderate::setJournal($journal30);
    $mal30 = [];
    foreach (['silencieux' => PDO::ERRMODE_SILENT, 'avertissements' => PDO::ERRMODE_WARNING] as $nom30 => $mode30) {
        $p = hote(':memory:', PdoDAvant::class);
        Moderate::monter($p);
        $t30 = time();
        $p->exec(sprintf("INSERT INTO accounts (id, username, created_at) VALUES (1, 'un', %d), (2, 'deux', %d)", $t30 - 90 * 86400, $t30 - 90 * 86400));
        foreach ([4, 5, 6] as $k => $v) {
            $p->exec(sprintf(
                "INSERT INTO mod_votes (voter_id, target_type, target_id, target_author, value, reason, reason_code, effet, created_at)
                 VALUES (%d, 'member', 3, 3, -1, 'un motif de banc assez long pour passer la borne', 'agressif', 0, %d)",
                $v,
                $t30 - 30 + $k
            ));
        }
        $avant30 = empreinte($p);
        $journal30->actes = 0;
        $p->exec('BEGIN');
        $p->setAttribute(PDO::ATTR_ERRMODE, $mode30);
        if ($mode30 === PDO::ERRMODE_WARNING) {
            set_error_handler(static function (int $n, string $m): bool { throw new ErrorException($m, 0, $n); });
        }
        try {
            $vote30  = (string) leve(static fn () => Moderate::applyVote($p, 1, 'member', 2, 1));
            $geste30 = (string) leve(static fn () => Moderate::adminBan($p, 2, 1, 'un motif de banc assez long pour passer la borne', 600));
            $salves30 = (string) leve(static fn () => Moderate::detectPackVoting($p));
        } finally {
            if ($mode30 === PDO::ERRMODE_WARNING) {
                restore_error_handler();
            }
        }
        $rendu30 = $p->getAttribute(PDO::ATTR_ERRMODE);
        $p->setAttribute(PDO::ATTR_ERRMODE, PDO::ERRMODE_EXCEPTION);
        $dedans30 = empreinte($p);
        $p->exec('ROLLBACK');
        $nomme30 = static fn (string $leve): bool => str_contains($leve, 'LogicException') && str_contains($leve, 'PDO ne la voit pas');
        if (!$nomme30($vote30) || !$nomme30($geste30) || !$nomme30($salves30) || $dedans30 !== $avant30 || $journal30->actes !== 0 || $rendu30 !== $mode30) {
            $mal30[$nom30] = ['vote' => $vote30, 'geste' => $geste30, 'salves' => $salves30, 'écrit' => $dedans30 !== $avant30, 'actes' => $journal30->actes, 'mode' => $rendu30];
        }
    }
    Moderate::setJournal(null);
    $mal30 === []
        ? ok('⭐ sous un PDO silencieux, ou qui avertit sous un gestionnaire qui lève, la transaction que l\'hôte ouvre en SQL fait lever l\'erreur nommée — à la détection des salves aussi —, sans rien écrire, et la connexion garde son mode')
        : nok('⭐ sous un PDO silencieux ou qui avertit, la transaction invisible ne se nomme pas, ou quelque chose s\'écrit : ' . dit($mal30));
} catch (Throwable $t) {
    Moderate::setJournal(null);
    casse('⭐ sous un PDO silencieux ou qui avertit, la transaction invisible ne se nomme pas, ou quelque chose s\'écrit', $t);
}

// ── ⭐ 31. Sous un PDO d'avant 8.4, le moteur reconnaît sa propre transaction ──────
// Un geste d'arbitre sur un compte dont la peine est échue la referme, puis pose la
// sienne : le moteur tient sa transaction par son marqueur, pas par ce que PDO montre,
// et ne la prend pas pour celle d'un hôte. Le geste passe, le journal porte la fin puis
// le début. Un vote négatif sur un autre compte dont la peine est échue passe aussi.
try {
    Moderate::setConfig(Config::prod(SERVICE_HORS_MOTEUR));
    $journal31 = new JournalCompte();
    Moderate::setJournal($journal31);
    $p31 = hote(':memory:', PdoDAvant::class);
    Moderate::monter($p31);
    $t31 = time();
    $p31->exec(sprintf("INSERT INTO accounts (id, username, created_at) VALUES (1, 'arbitre', %d), (2, 'deux', %d)", $t31 - 90 * 86400, $t31 - 90 * 86400));
    $p31->exec(sprintf(
        "INSERT INTO member_moderation (account_id, reputation, strikes, voting_rights, banned_until, ban_debut, ban_origine, ban_motif, convalescent, updated_at)
         VALUES (2, 0, 1, 0, %d, %d, 'admin', 'motif', 1, %d)",
        $t31 - 10,
        $t31 - 3600,
        $t31 - 3600
    ));
    $p31->exec(sprintf(
        "INSERT INTO mod_peines (account_id, origine, episode, motif, debut, echeance_initiale, echeance, decide_le) VALUES (2, 'admin', 1, 'motif', %d, %d, %d, %d)",
        $t31 - 3600,
        $t31 - 10,
        $t31 - 10,
        $t31 - 3600
    ));
    $rendu31 = null;
    $leve31 = leve(static function () use ($p31, &$rendu31): void {
        $rendu31 = Moderate::adminBan($p31, 2, 1, 'un motif de banc assez long pour passer la borne', 600);
    });
    $vote31 = null;
    $voteLeve31 = leve(static function () use ($p31, $t31, &$vote31): void {
        $p31->exec(sprintf("INSERT INTO accounts (id, username, created_at) VALUES (3, 'trois', %d), (4, 'quatre', %d)", $t31 - 90 * 86400, $t31 - 90 * 86400));
        $p31->exec(sprintf(
            "INSERT INTO member_moderation (account_id, reputation, strikes, voting_rights, banned_until, ban_debut, ban_origine, ban_motif, convalescent, updated_at)
             VALUES (4, 0, 1, 0, %d, %d, 'admin', 'motif', 1, %d)",
            $t31 - 10,
            $t31 - 3600,
            $t31 - 3600
        ));
        $p31->exec(sprintf(
            "INSERT INTO mod_peines (account_id, origine, episode, motif, debut, echeance_initiale, echeance, decide_le) VALUES (4, 'admin', 1, 'motif', %d, %d, %d, %d)",
            $t31 - 3600,
            $t31 - 10,
            $t31 - 10,
            $t31 - 3600
        ));
        $vote31 = Moderate::applyVote($p31, 3, 'member', 4, -1, 'un motif de banc assez long pour passer la borne', 'agressif');
    });
    Moderate::setJournal(null);
    $fin31 = array_search('ban_fin', $journal31->noms, true);
    $debut31 = array_search('ban_debut', $journal31->noms, true);
    $leve31 === null && ($rendu31['ok'] ?? null) === true && $fin31 !== false && $debut31 !== false && $fin31 < $debut31
        && $voteLeve31 === null && ($vote31['ok'] ?? null) === true
        ? ok('⭐ sous un PDO d\'avant 8.4, un geste qui referme une peine échue puis pose la sienne passe : le moteur ne prend pas sa propre transaction pour celle d\'un hôte')
        : nok('⭐ sous un PDO d\'avant 8.4, le moteur prend sa propre transaction pour celle d\'un hôte : '
              . dit(['leve' => $leve31, 'rendu' => $rendu31, 'journal' => $journal31->noms, 'vote' => $voteLeve31 ?? $vote31]));
} catch (Throwable $t) {
    Moderate::setJournal(null);
    casse('⭐ sous un PDO d\'avant 8.4, le moteur prend sa propre transaction pour celle d\'un hôte', $t);
}

// ── ⭐ 32. Une validation refusée arrête le balayage, et se nomme ──────────────
// Un journal d'hôte laisse une écriture ouverte sur la connexion du moteur pendant que
// le balayage referme une peine échue : la base refuse la validation. Le balayage ne
// saute pas le compte comme un refus ordinaire : il lève, en nommant la requête
// ouverte, et la peine reste à refermer. La détection des salves sans cible, dont la
// validation d'un signal est refusée — un lecteur tient la base —, lève de même au lieu
// de sauter le compte.
final class JournalQuiEcrit implements Journal
{
    public ?PDOStatement $ouverte = null;

    public function __construct(private PDO $pdo)
    {
    }

    public function inscrire(array $acte): void
    {
        $this->ouverte = $this->pdo->prepare('INSERT INTO posts (account_id) VALUES (2) RETURNING id');
        $this->ouverte->execute();
        $this->ouverte->fetchColumn();
    }
}
try {
    Moderate::setConfig(Config::prod(SERVICE_HORS_MOTEUR));
    $p32 = hote();
    Moderate::monter($p32);
    $t32 = time();
    $p32->exec(sprintf("INSERT INTO accounts (id, username, created_at) VALUES (2, 'deux', %d)", $t32 - 90 * 86400));
    $p32->exec(sprintf(
        "INSERT INTO member_moderation (account_id, reputation, strikes, voting_rights, banned_until, ban_debut, ban_origine, ban_motif, convalescent, updated_at)
         VALUES (2, 0, 1, 0, %d, %d, 'admin', 'motif', 1, %d)",
        $t32 - 10,
        $t32 - 3600,
        $t32 - 3600
    ));
    $p32->exec(sprintf(
        "INSERT INTO mod_peines (account_id, origine, episode, motif, debut, echeance_initiale, echeance, decide_le) VALUES (2, 'admin', 1, 'motif', %d, %d, %d, %d)",
        $t32 - 3600,
        $t32 - 10,
        $t32 - 10,
        $t32 - 3600
    ));
    $journal32 = new JournalQuiEcrit($p32);
    Moderate::setJournal($journal32);
    $leve32 = (string) leve(static fn () => Moderate::balayerBansEchus($p32));
    Moderate::setJournal(null);
    $journal32->ouverte = null;
    $ouverte32 = (int) $p32->query('SELECT COUNT(*) FROM mod_peines WHERE account_id = 2 AND fin IS NULL')->fetchColumn();
    // Une salve à signaler, et un lecteur qui tient la base : la validation du signal est refusée.
    $chemin32 = $dossier . '/salve-tenue.sqlite';
    $salve32 = hote($chemin32);
    Moderate::monter($salve32);
    foreach ([4, 5, 6] as $k => $v) {
        $salve32->exec(sprintf(
            "INSERT INTO mod_votes (voter_id, target_type, target_id, target_author, value, reason, reason_code, effet, created_at)
             VALUES (%d, 'member', 3, 3, -1, 'un motif de banc assez long pour passer la borne', 'agressif', 0, %d)",
            $v,
            $t32 - 30 + $k
        ));
    }
    $salve32->setAttribute(PDO::ATTR_TIMEOUT, 0);
    $lecteur32 = hote($chemin32);
    $lecteur32->exec('BEGIN');
    $lecteur32->query('SELECT COUNT(*) FROM accounts')->fetchColumn();
    $salves32 = (string) leve(static fn () => Moderate::detectPackVoting($salve32));
    $lecteur32->exec('ROLLBACK');
    str_contains($leve32, 'LogicException') && str_contains($leve32, 'une requête reste ouverte sur cette connexion')
        && str_contains($leve32, 'Il défait sa transaction') && $ouverte32 === 1 && str_contains($salves32, 'locked')
        ? ok('⭐ une validation refusée — une requête de l\'hôte restée ouverte pendant le balayage, un lecteur qui tient la base pendant la détection des salves — arrête la passe : le compte n\'est pas sauté en silence')
        : nok('⭐ une validation refusée pendant le balayage est avalée, ou ne se nomme pas : ' . dit(['leve' => $leve32, 'peines ouvertes' => $ouverte32, 'salves' => $salves32]));
} catch (Throwable $t) {
    Moderate::setJournal(null);
    casse('⭐ une validation refusée pendant le balayage est avalée, ou ne se nomme pas', $t);
}

// ── 33. L'instant inscrit ne redescend pas ─────────────────────────────────────
// Une écriture sous une horloge en avance d'un jour, puis une autre à l'heure : la
// base garde l'instant le plus avancé.
try {
    Moderate::setConfig(Config::prod(SERVICE_HORS_MOTEUR));
    $p33 = hote();
    Moderate::monter($p33);
    $t33 = time();
    Moderate::setHorloge(static fn (): int => $t33 + 86400);
    Moderate::migrerBans($p33);
    Moderate::setHorloge(static fn (): int => $t33);
    Moderate::migrerBans($p33);
    Moderate::setHorloge(null);
    $instant33 = $p33->query('SELECT instant, typeof(instant) FROM mod_horloge WHERE id = 1')->fetch(PDO::FETCH_NUM);
    (int) $instant33[0] === $t33 + 86400 && $instant33[1] === 'integer'
        ? ok('l\'instant inscrit dans la base garde le plus avancé, en entier')
        : nok('l\'instant inscrit redescend, ou change de type : ' . dit($instant33));
} catch (Throwable $t) {
    Moderate::setHorloge(null);
    casse('l\'instant inscrit redescend, ou change de type', $t);
}

// ── ⭐ 34. Une base montée depuis la 0.8.0 remet les strikes de ses comptes sans peine ──
// La 0.8.0 ne porte pas l'historique des peines : un compte à strikes sans ban en cours n'a
// aucune fin d'où compter. Ses strikes se comptent depuis la montée : une seconde avant le
// délai, rien ; au délai, la lecture et le balayage les remettent à zéro, avec leur acte.
try {
    Moderate::setConfig(Config::prod(SERVICE_HORS_MOTEUR));
    $p34 = ancienne('0.8.0');
    $p34->exec('UPDATE member_moderation SET strikes = 2 WHERE account_id = 5');
    $journal34 = new class implements Journal {
        /** @var list<array<string, mixed>> */
        public array $actes = [];

        public function inscrire(array $acte): void
        {
            $this->actes[] = $acte;
        }
    };
    Moderate::setJournal($journal34);
    $t34 = time();
    $h34 = $t34;
    Moderate::setHorloge(static function () use (&$h34): int { return $h34; });
    Moderate::monter($p34);
    $remise34 = Moderate::config()->remiseStrikesSecondes;
    $h34 = $t34 + $remise34 - 1;
    $avant34 = Moderate::getReputation($p34, 5)['strikes'];
    Moderate::balayerBansEchus($p34);
    $base34 = (int) $p34->query('SELECT strikes FROM member_moderation WHERE account_id = 5')->fetchColumn();
    $h34 = $t34 + $remise34;
    $lu34 = Moderate::getReputation($p34, 5)['strikes'];
    Moderate::balayerBansEchus($p34);
    $apres34 = (int) $p34->query('SELECT strikes FROM member_moderation WHERE account_id = 5')->fetchColumn();
    $remises34 = array_values(array_filter($journal34->actes, static fn (array $a): bool => $a['acte'] === 'strikes_remis' && $a['compte'] === 5));
    Moderate::setHorloge(null);
    Moderate::setJournal(null);
    $avant34 === 2 && $base34 === 2 && $lu34 === 0 && $apres34 === 0 && count($remises34) === 1 && ($remises34[0]['debut'] ?? null) === $t34
        ? ok('⭐ une base montée depuis la 0.8.0 compte depuis la montée les strikes d\'un compte sans peine : au délai, la lecture et le balayage les remettent à zéro, avec leur acte')
        : nok('⭐ une base montée depuis la 0.8.0 ne remet jamais les strikes d\'un compte sans peine : ' . dit([$avant34, $base34, $lu34, $apres34, $remises34]));
} catch (Throwable $t) {
    Moderate::setHorloge(null);
    Moderate::setJournal(null);
    casse('⭐ une base montée depuis la 0.8.0 ne remet jamais les strikes d\'un compte sans peine', $t);
}

// ── ⭐ 35. Chaque entrée publique qui reçoit une connexion prend le garde du mode exception ──
// Lu dans le source : la première instruction de chaque méthode publique de Moderate qui
// reçoit un PDO passe la connexion en mode exception. Une entrée oubliée lirait `false`
// sous un PDO silencieux, et les branches qui le traitaient ne sont plus là.
try {
    $classe35 = new ReflectionClass(Moderate::class);
    $source35 = file((string) $classe35->getFileName(), FILE_IGNORE_NEW_LINES);
    $sans35 = [];
    $vues35 = 0;
    foreach ($classe35->getMethods(ReflectionMethod::IS_PUBLIC) as $m35) {
        $pdo35 = array_values(array_filter($m35->getParameters(), static fn (ReflectionParameter $p): bool => (string) $p->getType() === 'PDO'))[0] ?? null;
        if (!$m35->isStatic() || $m35->getDeclaringClass()->getName() !== Moderate::class || $pdo35 === null) {
            continue;
        }
        $vues35++;
        $corps35 = array_slice($source35, $m35->getStartLine() - 1, $m35->getEndLine() - $m35->getStartLine() + 1);
        $ouverture35 = null;
        foreach ($corps35 as $n35 => $ligne35) {
            if (preg_match('/^    (\{|\).*\{)$/', $ligne35) === 1) {
                $ouverture35 = $n35;
                break;
            }
        }
        if ($ouverture35 === null || trim($corps35[$ouverture35 + 1] ?? '') !== '$garde = self::enExceptions($' . $pdo35->getName() . ');') {
            $sans35[] = $m35->getName();
        }
    }
    $sans35 === [] && $vues35 >= 40
        ? ok('⭐ chaque entrée publique de Moderate qui reçoit une connexion la passe d\'abord en mode exception (' . $vues35 . ' entrées)')
        : nok('⭐ une entrée publique lit ou écrit sans le garde du mode exception : ' . dit(['sans' => $sans35, 'vues' => $vues35]));
} catch (Throwable $t) {
    casse('⭐ une entrée publique lit ou écrit sans le garde du mode exception', $t);
}

Moderate::setJournal(null);
Moderate::setConfig(null);
$total = $reussites + $echecs;
echo "\n" . ($echecs === 0
    ? "✅ $total/$total contrôles passés\n"
    : "❌ $echecs échec(s) sur $total\n");
exit($echecs === 0 ? 0 : 1);
