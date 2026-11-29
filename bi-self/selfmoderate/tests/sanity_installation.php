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
function hote(string $chemin = ':memory:'): PDO
{
    $p = new PDO('sqlite:' . $chemin);
    $p->setAttribute(PDO::ATTR_ERRMODE, PDO::ERRMODE_EXCEPTION);
    $p->setAttribute(PDO::ATTR_DEFAULT_FETCH_MODE, PDO::FETCH_ASSOC);
    $p->exec('CREATE TABLE IF NOT EXISTS accounts (id INTEGER PRIMARY KEY, username TEXT NOT NULL, created_at)');
    $p->exec('CREATE TABLE IF NOT EXISTS posts (id INTEGER PRIMARY KEY, account_id INTEGER NOT NULL)');

    return $p;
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
$tables1 === 8 && $index1 === 10 && etapes($fait1, 'colonne', 'reprise', 'constat', 'refus', 'prealable') === []
    && !in_array(false, array_column($fait1, 'fait'), true) && $relance1 === [] && empreinte($nue) === $montee1
    ? ok('⭐ une base nue reçoit les huit tables et les dix index du moteur, sans configuration ni reprise ; relancée, monter() ne dit rien et n\'écrit rien')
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
etapes($fait3, 'colonne') === ['colonne:member_moderation.strikes_admin', 'colonne:member_moderation.chute_soldee_le',
                                'colonne:member_moderation.chute_soldee_vote', 'colonne:member_moderation.soutien_lu_le', 'colonne:mod_votes.voter_created_at']
    && etapes($fait3, 'table') === ['table:mod_horloge', 'table:mod_signaux', 'table:mod_peines', 'table:mod_peine_causes']
    && $reprises3 === ['signaux' => 2, 'bans' => 1] && etapes($fait3, 'constat') === []
    && $relance3 === [] && empreinte($v06) === $montee3 && $bans3 === null && count($lus3 ?? []) === 1
    ? ok('⭐ une base de la 0.6 reçoit ses cinq colonnes et ses quatre tables, les signaux et les bans sont repris dans la même passe, l\'arbitre lit le ban ; relancée, rien')
    : nok('⭐ une base de la 0.6 n\'est pas montée en une passe : ' . dit(['faites' => etapes($fait3), 'reprises' => $reprises3, 'relance' => $relance3, 'bans' => $bans3]));
is_int($dates3[1] ?? null) && is_int($dates3[2] ?? null) && $dates3[1] > 0 && $dates3[2] > 0 && array_key_exists(3, $dates3) && $dates3[3] === null
    ? ok('la date de création des votants est reprise des comptes dans la passe qui ajoute la colonne : un entier, des chiffres en texte ; une date en clair ne donne rien')
    : nok('la date des votants n\'est pas reprise, ou une date en clair passe : ' . dit($dates3));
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
    && etapes($fait4, 'table') === ['table:mod_horloge', 'table:mod_peines', 'table:mod_peine_causes'] && Moderate::monter($v08) === []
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
$ecarts5 === [] && count($neuve5) === 8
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
    ? ok('⭐ une base d\'avant la 0.6, un identifiant de vote sans AUTOINCREMENT, une table du moteur temporaire, des doublons sous un index unique, un index d\'une autre définition : refusés, nommés, base intacte')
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
$dansMain9 === 8 && $aLHote9 === ['accounts créée' => 0, 'index sur dm' => 0, 'marque de l\'hôte' => 1, 'clés du moteur' => 0]
    && is_int($date9) && etapes($fait9, 'reprise') === ['reprise:bans'] && $autre9 === []
    ? ok('⭐ chez un hôte sans clé, aux comptes en vue temporaire d\'une base attachée, monter() pose ses huit tables dans la base principale, lit les comptes par la vue, et ne crée ni table de comptes, ni index sur dm, ni clé ; une autre connexion n\'a plus rien à faire')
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

Moderate::setConfig(null);
$total = $reussites + $echecs;
echo "\n" . ($echecs === 0
    ? "✅ $total/$total contrôles passés\n"
    : "❌ $echecs échec(s) sur $total\n");
exit($echecs === 0 ? 0 : 1);
