<?php

declare(strict_types=1);

/**
 * Bootstrap shared by every demo API endpoint.
 *
 * - Loads the SelfDataGuard library autoloader
 * - Sets a JSON content-type
 * - Constructs (and caches) a SelfDataGuard façade backed by a local SQLite DB
 * - Generates and persists a stable blindKey on first run
 */

require __DIR__ . '/../../../self-security/selfdataguard/src/autoload.php';

use Pierroons\SelfDataGuard\Crypto\Primitives;
use Pierroons\SelfDataGuard\Pepper\LocalPepperFile;
use Pierroons\SelfDataGuard\Pepper\Pepper;
use Pierroons\SelfDataGuard\Pepper\PepperFileException;
use Pierroons\SelfDataGuard\SelfDataGuard;
use Pierroons\SelfDataGuard\Storage\SqliteAdapter;
use Pierroons\SelfDataGuard\Throttle\NoThrottle;
use Pierroons\SelfDataGuard\Vault\PepperForms;
use Pierroons\SelfDataGuard\Vault\StaleVaultException;
use Pierroons\SelfDataGuard\Vault\VaultNotFoundException;
use Pierroons\SelfDataGuard\Vault\VaultTamperedException;
use Pierroons\SelfDataGuard\Vault\WrongSecretException;

require_once __DIR__ . '/_adresse.php';

header('Content-Type: application/json; charset=utf-8');
header('Cache-Control: no-store');

/** Une valeur de configuration : l'environnement, puis ce que nginx passe à PHP (fastcgi_param). */
function demo_conf(string $nom): string
{
    return (string) (getenv($nom) ?: ($_SERVER[$nom] ?? ''));
}

// Une base par visiteur, désignée par un cookie : personne ne voit, ne cherche ni
// n'ouvre les coffres d'un autre. Les bases vivent dans `sessions/`, à côté de
// DATAGUARD_DB_PATH. Une base naît d'une inscription valide seulement
// (demo_base_neuve()) ; tout ce que contient `sessions/` s'efface après
// DEMO_TTL_SECONDES sans action, par la première requête venue et par le minuteur
// de l'instance (deploy/selfdataguard/demo-sessions-purge.service, qui porte la durée).
const DEMO_TTL_SECONDES       = 30 * 60;
const DEMO_BASES_MAX          = 1000;
const DEMO_BASES_PAR_ADRESSE  = 5;
// Les comptes d'une base : sans plafond, une base existante grandit à chaque inscription.
const DEMO_COMPTES_PAR_BASE   = 20;
// Passphrase de la clé d'administration de démo (documentée dans le README). En prod :
// dans la tête de l'admin, jamais dans le code.
const DEMO_ADMIN_PASSPHRASE   = 'demo-admin-recovery-passphrase-2026';

// ⚠️ Secure par défaut : une détection de HTTPS se trompe derrière un frontal et
// retirerait l'attribut sans que personne le voie. DATAGUARD_DEMO_HTTP=1 ne sert
// qu'aux essais locaux en clair. En HTTPS, le préfixe __Host- interdit à un
// sous-domaine voisin d'imposer son cookie à la démo.
$enClair   = demo_conf('DATAGUARD_DEMO_HTTP') === '1';
$nomCookie = $enClair ? 'sdg_demo' : '__Host-sdg_demo';

// Une instance désigne sa base par DATAGUARD_DB_PATH, et nomme alors aussi sa clé d'index
// et son poivre : par les replis, la clé s'écrirait dans l'arbre servi, et le poivre dans
// un dossier temporaire que le service peut vider à son redémarrage. Les replis ne
// servent qu'aux essais locaux (run.sh), qui ne nomment rien.
$chemins  = ['DATAGUARD_DB_PATH', 'DATAGUARD_BLINDKEY_PATH', 'DATAGUARD_PEPPER_PATH'];
$nommes   = array_values(array_filter($chemins, static fn (string $nom): bool => demo_conf($nom) !== ''));
if ($nommes !== [] && count($nommes) !== count($chemins)) {
    http_response_code(500);
    echo json_encode(['error' => implode(', ', array_diff($chemins, $nommes)) . ' missing: an instance names where its database, its blind-index key and its pepper live, all three']);
    exit;
}
$repertoireInstance = dirname(demo_conf('DATAGUARD_DB_PATH') ?: (__DIR__ . '/../storage/demo.sqlite'));
$repertoireBases = $repertoireInstance . '/sessions';
if (!is_dir($repertoireBases) && !@mkdir($repertoireBases, 0700, true) && !is_dir($repertoireBases)) {
    http_response_code(500);
    echo json_encode(['error' => 'Failed to create the demo sessions directory']);
    exit;
}

$maintenant = time();
foreach (glob($repertoireBases . '/*') ?: [] as $fichier) {
    if (is_file($fichier) && @filemtime($fichier) < $maintenant - DEMO_TTL_SECONDES) {
        @unlink($fichier);
    }
}

$idVisiteur = $_COOKIE[$nomCookie] ?? '';
$cookieRecu = is_string($idVisiteur) && preg_match('/^[a-f0-9]{32}\z/', $idVisiteur) === 1;
if (!$cookieRecu) {
    $idVisiteur = bin2hex(random_bytes(16));
}
$baseVisiteur = $repertoireBases . '/' . $idVisiteur . '.sqlite';
$baseExiste   = is_file($baseVisiteur);

/**
 * Le cookie qui désigne la base du visiteur : posé à l'inscription qui la crée,
 * rafraîchi à chaque requête qui le porte. Une requête qui n'en porte pas — une
 * navigation venue d'un autre site, que SameSite=Strict prive du cookie — n'en
 * reçoit pas de neuf : il remplacerait celui du visiteur, et sa base deviendrait
 * injoignable.
 */
function demo_cookie(): void
{
    global $nomCookie, $idVisiteur, $maintenant, $enClair;
    setcookie($nomCookie, $idVisiteur, [
        'expires'  => $maintenant + DEMO_TTL_SECONDES,
        'path'     => '/',
        'secure'   => !$enClair,
        'httponly' => true,
        'samesite' => 'Strict',
    ]);
}
if ($cookieRecu) {
    demo_cookie();
}
if ($baseExiste) {
    // Une lecture compte comme une action : sans elle, la base expirerait après la
    // dernière écriture, au milieu d'une visite qui inspecte.
    @touch($baseVisiteur);
}

// define() (et pas const) : la valeur se calcule ; reste une constante utilisable
// par tous les endpoints (inspect_db, etc.).
define('DEMO_DB_PATH', $baseVisiteur);

// blindKey (index aveugle) : DATAGUARD_BLINDKEY_PATH la désigne, hors de
// l'arborescence servie par le serveur web ; le repli dans storage/ sert aux essais locaux.
$blindKeyPath = demo_conf('DATAGUARD_BLINDKEY_PATH') ?: (__DIR__ . '/../storage/blindkey.bin');

// Une clé neuve rendrait chaque coffre scellé sous l'ancienne « falsifié » : elle
// ne naît que tant qu'aucune base n'existe.
if (!is_file($blindKeyPath)) {
    if ((glob($repertoireBases . '/*.sqlite') ?: []) !== []) {
        http_response_code(500);
        echo json_encode(['error' => 'The blind-index key is missing while demo bases sealed under it exist: restore it']);
        exit;
    }
    file_put_contents($blindKeyPath, Primitives::randomBytes(32));
    chmod($blindKeyPath, 0600);
}
$blindKey = file_get_contents($blindKeyPath);
if ($blindKey === false || strlen($blindKey) < 32) {
    http_response_code(500);
    echo json_encode(['error' => 'Failed to load blindKey']);
    exit;
}

// Le poivre : hors de la base, et hors de la racine que le serveur web sert —
// LocalPepperFile refuse un fichier sous DOCUMENT_ROOT. En production,
// DATAGUARD_PEPPER_PATH le désigne ; le repli, pour les essais locaux, vit dans le
// dossier temporaire du système, un fichier par instance. Comme la clé d'index, il
// ne naît que tant qu'aucune base n'existe : un poivre neuf fermerait les autres.
$pepperPath = demo_conf('DATAGUARD_PEPPER_PATH')
    ?: (sys_get_temp_dir() . '/selfdataguard-demo-pepper-' . substr(hash('sha256', $repertoireInstance), 0, 12));
if (!is_file($pepperPath)) {
    if ((glob($repertoireBases . '/*.sqlite') ?: []) !== []) {
        http_response_code(500);
        echo json_encode(['error' => 'The pepper file is missing while demo bases sealed under it exist: restore it']);
        exit;
    }
    // En exclusif : un fichier posé là entre la vérification et l'écriture, ou un lien,
    // fait échouer la création au lieu d'être écrit — le repli vit dans un dossier partagé.
    $ancien = umask(0o077);
    $fichierPoivre = @fopen($pepperPath, 'x');
    umask($ancien);
    if ($fichierPoivre === false) {
        http_response_code(500);
        echo json_encode(['error' => 'The pepper file could not be created: another file stands at its path']);
        exit;
    }
    fwrite($fichierPoivre, Pepper::TAG . ':' . bin2hex(random_bytes(32)) . "\n");
    fclose($fichierPoivre);
}
try {
    $pepper = new LocalPepperFile($pepperPath);
} catch (PepperFileException $e) {
    http_response_code(500);
    echo json_encode(['error' => "The pepper file is refused: {$e->reason}"]);
    exit;
}

// Sans base, une lecture passe par une base vide en mémoire : rien n'est écrit, et
// chaque page vue n'occupe pas une place jusqu'à son expiration.
$storage     = new SqliteAdapter($baseExiste ? 'sqlite:' . DEMO_DB_PATH : 'sqlite::memory:');
// Le frein de la démo est celui de nginx, par adresse, devant chaque `.php`
// (deploy/selfdataguard/nginx-dataguard.conf) : la façade reçoit NoThrottle, qui le dit.
try {
    $dataGuard = new SelfDataGuard($storage, $blindKey, $pepper, PepperForms::LayeredOnly, throttle: new NoThrottle());
} catch (InvalidArgumentException) {
    // La base a été ouverte sous une autre clé d'index ou un autre poivre : chaque
    // coffre s'y dirait falsifié, ou ne s'ouvrirait plus.
    http_response_code(500);
    echo json_encode(['error' => 'The blind-index key or the pepper is not the one this demo base was opened with: restore them']);
    exit;
}

// Une action sur un coffre suppose une base : sans elle, le dire, plutôt qu'un
// « mauvais mot de passe » qui enverrait chercher une faute de frappe.
if (!$baseExiste && in_array(basename((string) ($_SERVER['SCRIPT_FILENAME'] ?? '')),
        ['login.php', 'coffre_open.php', 'escrow_set.php', 'change_password.php', 'delete.php'], true)) {
    http_response_code(404);
    echo json_encode(['error' => sprintf(
        'No demo database for you yet — register first. It is erased after %d minutes without action.',
        intdiv(DEMO_TTL_SECONDES, 60)
    )]);
    exit;
}

/**
 * Ouvre la base du visiteur pour une inscription déjà validée, et la crée. Refuse
 * au plafond global (503) et au quota par adresse (429), compté sous un HMAC de
 * l'adresse pour ne pas l'écrire en clair. Le compte, la création et
 * l'inscription tiennent sous un même verrou, que demo_creation_faite() ou
 * demo_effacer_base_neuve() relâche : deux inscriptions simultanées ne lisent pas
 * le même compte, et une inscription refusée ne consomme rien du quota.
 */
function demo_base_neuve(): SelfDataGuard
{
    global $repertoireInstance, $repertoireBases, $baseVisiteur, $blindKey, $maintenant;
    // Hors de sessions/, que la purge vide : un verrou effacé là pendant qu'il est tenu en laisserait prendre un second.
    $verrou = @fopen($repertoireInstance . '/.creations.lock', 'c');
    if ($verrou === false || !flock($verrou, LOCK_EX)) {
        fail('The demo cannot take a new database now — come back in a few minutes', 503);
    }
    $GLOBALS['verrouCreation'] = $verrou;
    if (count(glob($repertoireBases . '/*.sqlite') ?: []) >= DEMO_BASES_MAX) {
        demo_relacher_creation();
        fail('The demo is full — come back in a few minutes', 503);
    }
    $quota = $repertoireBases . '/adresse-' . substr(hash_hmac('sha256', demo_adresse((string) ($_SERVER['REMOTE_ADDR'] ?? '')), $blindKey), 0, 32);
    $creations = array_filter(
        array_map('intval', is_file($quota) ? (file($quota, FILE_IGNORE_NEW_LINES) ?: []) : []),
        static fn (int $quand): bool => $quand > $maintenant - DEMO_TTL_SECONDES
    );
    if (count($creations) >= DEMO_BASES_PAR_ADRESSE) {
        demo_relacher_creation();
        fail('Too many demo databases from your address — come back later', 429);
    }
    $GLOBALS['quotaCreation'] = [$quota, [...$creations, $maintenant]];
    $GLOBALS['storage'] = new SqliteAdapter('sqlite:' . $baseVisiteur);
    // L'exploitant inscrit sa clé d'administration dans chaque base qu'il ouvre, en
    // prouvant qu'il la tient : aucun dépôt ne l'inscrit, et un dépôt sans elle est refusé.
    SelfDataGuard::adoptEscrowAdmin($GLOBALS['storage'], (string) file_get_contents($GLOBALS['adminSealPath']), DEMO_ADMIN_PASSPHRASE, $GLOBALS['adminRecoveryPubKey']);
    return new SelfDataGuard($GLOBALS['storage'], $blindKey, $GLOBALS['pepper'], PepperForms::LayeredOnly, throttle: new NoThrottle());
}

/** L'inscription a créé la base : le quota la compte, le verrou se relâche, et le cookie la désigne. */
function demo_creation_faite(): void
{
    [$quota, $creations] = $GLOBALS['quotaCreation'];
    file_put_contents($quota, implode("\n", $creations) . "\n");
    demo_relacher_creation();
    demo_cookie();
}

function demo_relacher_creation(): void
{
    if (isset($GLOBALS['verrouCreation'])) {
        flock($GLOBALS['verrouCreation'], LOCK_UN);
        fclose($GLOBALS['verrouCreation']);
        unset($GLOBALS['verrouCreation']);
    }
}

/** Efface la base qu'une inscription refusée vient de créer : le quota n'en compte rien. */
function demo_effacer_base_neuve(): void
{
    global $baseVisiteur;
    foreach (['', '-journal', '-wal', '-shm'] as $suffixe) {
        @unlink($baseVisiteur . $suffixe);
    }
    demo_relacher_creation();
}

// Clé de récupération ADMIN pour le compartiment escrow (démo). La clé PUBLIQUE
// scelle l'escrow au dépôt ; la clé privée SCELLÉE par passphrase ne sert qu'à
// la cérémonie de récup (bin/escrow-ceremony.php). Générée une fois, persistée
// hors DB. En prod, elle vit sur le serveur de déploiement (VPS/NAS), scellée.
$adminPubPath  = dirname($blindKeyPath) . '/admin-recovery.pub';
$adminSealPath = dirname($blindKeyPath) . '/admin-recovery.sealed';
if (!is_file($adminPubPath)) {
    // Passphrase de démo (documentée dans README). En prod : dans la tête de l'admin.
    $ar = SelfDataGuard::generateAdminRecoveryKey(DEMO_ADMIN_PASSPHRASE);
    // Les DEUX moitiés, ou aucune. Si la publique s'écrit et que la scellée échoue,
    // l'escrow scellera vers une clé dont la partie privée n'existe nulle part : chaque
    // scellement produirait alors une donnée définitivement irrécupérable, sans un mot.
    $ecrites = @file_put_contents($adminPubPath, $ar['publicKey']) !== false
        && @file_put_contents($adminSealPath, $ar['sealedSecret']) !== false;
    if (!$ecrites) {
        @unlink($adminPubPath);
        @unlink($adminSealPath);
        http_response_code(500);
        echo json_encode(['error' => 'Failed to write admin recovery key pair']);
        exit;
    }
    chmod($adminSealPath, 0600);
}
// Même garde que pour la blindKey ci-dessus : une écriture qui a échoué rend la
// chaîne vide, et une clé publique vide n'échoue nulle part en aval — l'escrow
// accepterait de sceller vers un destinataire qui n'existe pas.
$adminRecoveryPubKey = trim((string) @file_get_contents($adminPubPath));
// Longueur exigée et non « non vide » : `file_put_contents` rend un entier court sur
// une écriture partielle, jamais `false` — un fichier tronqué passe un test de vacuité.
if (strlen($adminRecoveryPubKey) < 32 || !is_file($adminSealPath)) {
    http_response_code(500);
    echo json_encode(['error' => 'Failed to load admin recovery public key']);
    exit;
}

/**
 * Decode a JSON body, return [] if absent or malformed.
 *
 * @return array<string, mixed>
 */
function json_input(): array
{
    $raw = file_get_contents('php://input');
    if (!is_string($raw) || $raw === '') {
        return [];
    }
    $decoded = json_decode($raw, true);
    return is_array($decoded) ? $decoded : [];
}

function fail(string $message, int $status = 400): never
{
    http_response_code($status);
    echo json_encode(['error' => $message]);
    exit;
}

/**
 * La réponse à un refus du coffre, selon ce qu'il veut dire. Un secret faux et un
 * compte inconnu se répondent pareil ; un coffre dit falsifié, une session qu'un
 * niveau 3 a dépassée ou un coffre illisible se disent tels quels : pris pour un
 * secret faux, ils enverraient le titulaire chercher un mot de passe qu'il a juste.
 */
function fail_vault(Throwable $e): never
{
    match (true) {
        $e instanceof VaultTamperedException => fail('Vault tampered: its Argon2id profile does not match its seal — an operator repairs it', 409),
        $e instanceof StaleVaultException    => fail('The vault was replaced since this session opened: log in again', 409),
        $e instanceof WrongSecretException, $e instanceof VaultNotFoundException => fail('Authentication failed', 401),
        default                              => fail('The vault could not be read', 500),
    };
}

function ok(array $data): never
{
    echo json_encode(['ok' => true] + $data);
    exit;
}
