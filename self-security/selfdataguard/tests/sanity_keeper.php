<?php

declare(strict_types=1);

/**
 * Sanity test — the escrow keeper.
 *
 * Run:  php tests/sanity_keeper.php
 * Exit: 0 on success, non-zero if any check failed.
 *
 * Sealed to a keeper, an escrow opens for the administrator only through it:
 * the keeper records each release and signs, for the holder, what it
 * released. Each deposit draws a new escrow key, so that a key once obtained
 * opens nothing deposited after it. These checks play the façade, the
 * ceremony and the bench keeper together.
 */

require __DIR__ . '/../src/autoload.php';
require_once __DIR__ . '/pepper_fixture.php';
require_once __DIR__ . '/admin_fixture.php';
require __DIR__ . '/key_fixture.php';
require __DIR__ . '/ceremony_fixture.php';
require __DIR__ . '/keeper_fixture.php';
require __DIR__ . '/keeper_doubles.php';
require __DIR__ . '/storage_doubles.php';

use Pierroons\SelfDataGuard\Escrow\AdminKey;
use Pierroons\SelfDataGuard\Escrow\Comparison;
use Pierroons\SelfDataGuard\Escrow\EscrowAdminException;
use Pierroons\SelfDataGuard\Escrow\EscrowAnnouncedException;
use Pierroons\SelfDataGuard\Escrow\EscrowEnvelopeMismatchException;
use Pierroons\SelfDataGuard\Escrow\EscrowKeeperException;
use Pierroons\SelfDataGuard\Escrow\EscrowRecord;
use Pierroons\SelfDataGuard\Escrow\EscrowVault;
use Pierroons\SelfDataGuard\Escrow\KeeperConformance;
use Pierroons\SelfDataGuard\Escrow\KeeperSeal;
use Pierroons\SelfDataGuard\Escrow\NoKeeper;
use Pierroons\SelfDataGuard\Escrow\Normalization;
use Pierroons\SelfDataGuard\Escrow\EscrowExistsException;
use Pierroons\SelfDataGuard\Escrow\StaleEscrowException;
use Pierroons\SelfDataGuard\Escrow\UnlockedEscrow;
use Pierroons\SelfDataGuard\Escrow\Verdict;
use Pierroons\SelfDataGuard\SelfDataGuard;
use Pierroons\SelfDataGuard\Storage\SqliteAdapter;
use Pierroons\SelfDataGuard\Storage\UnreadableEscrowException;
use Pierroons\SelfDataGuard\Vault\Lock;
use Pierroons\SelfDataGuard\Vault\UnlockedVault;
use Pierroons\SelfDataGuard\Vault\VaultFrozenException;
use Pierroons\SelfDataGuard\Vault\VaultGeneration;

$failures = 0;
$passes = 0;

function ok(string $label): void
{
    global $passes;
    $passes++;
    echo "  ✅ {$label}\n";
}

function ko(string $label, string $detail = ''): void
{
    global $failures;
    $failures++;
    echo "  ❌ {$label}";
    if ($detail !== '') {
        echo " — {$detail}";
    }
    echo "\n";
}

function section(string $title): void
{
    echo "\n→ {$title}\n";
}

/** The audit log entries of $path, oldest first. */
function logEntries(string $path): array
{
    return array_map(static fn (string $l): array => json_decode($l, true), array_values(array_filter(explode("\n", (string) @file_get_contents($path)))));
}

const ADMIN_PASS = 'gardien-admin-recuperation-tres-longue-2026';

$admin    = SelfDataGuard::generateAdminRecoveryKey(ADMIN_PASS);
$adminSk  = unsealAdminKey($admin['sealedSecret'], ADMIN_PASS);
$storage  = new SqliteAdapter('sqlite::memory:');
benchAdminRecorded($storage, $admin['publicKey']);
$blindKey = random_bytes(32);
$keeper   = new BenchKeeper();
$dg       = new SelfDataGuard($storage, $blindKey, keeper: $keeper, pepper: benchPepper(), forms: \Pierroons\SelfDataGuard\Vault\PepperForms::LayeredOnly, throttle: new \Pierroons\SelfDataGuard\Throttle\NoThrottle());
$logPath  = sys_get_temp_dir() . '/sdg-keeper-' . bin2hex(random_bytes(4)) . '.log';
$ceremony = benchCeremony($storage, logPath: $logPath, keeper: $keeper);

// -----------------------------------------------------------------------------

section('A deposit under a keeper seals the escrow to it');

$alice = $dg->register('alice', 'motdepasse-alice-01', hash('sha256', 'alice-memorized'));
$dg->setEscrowFields($alice, $admin['publicKey'], ['contact' => 'alice-secours@example.org']);
$record = $storage->loadEscrow('alice');
EscrowVault::isKeeperSealed($record) && EscrowVault::isAccountBound($record)
    ? ok('wrap_admin is sealed to the keeper, and still names its account')
    : ko('wrap_admin is not in the keeper form');
$escrowId = KeeperSeal::escrowIdOf($record->wrapAdmin);
$opened = $alice->openEscrow($record);
$opened->keeper !== null && hash_equals($opened->escrowId ?? '', (string) $escrowId)
    && KeeperSeal::fingerprint($opened->keeper) === KeeperSeal::fingerprint($keeper->publicKeys())
    ? ok("wrap_user names the escrowId and the keeper, under the holder's master key")
    : ko('wrap_user does not carry the keeper binding');
$opened->lock();
try {
    $mismatched = new UnlockedEscrow('alice', random_bytes(32), KeeperSeal::newEscrowId(), $keeper->publicKeys(), random_bytes(32));
    ko('an escrow whose escrowId is not the fingerprint of its objection key was taken');
} catch (RuntimeException) {
    ok('an escrowId that is not the fingerprint of the objection key is refused');
}
sodium_crypto_box_seal_open(KeeperSeal::outerOf($record->wrapAdmin), sodium_crypto_box_keypair_from_secretkey_and_publickey(
    $adminSk, base64_decode($admin['publicKey'])
)) === false
    ? ok('the administrator alone does not open the outer box')
    : ko('the admin key opens the outer box: the keeper is not needed');
$dg->getEscrowFieldsAsUser($alice) === ['contact' => 'alice-secours@example.org']
    ? ok('the holder reads the escrow as before')
    : ko('the holder no longer reads the escrow');

// -----------------------------------------------------------------------------

section('Each deposit draws a new escrow key; the compartment keeps its escrowId');

$before = $storage->loadEscrow('alice');
$keyBefore = heldKey($alice->openEscrow($before));
$dg->setEscrowFields($alice, $admin['publicKey'], ['indice' => 'le nom du premier chat']);
$after = $storage->loadEscrow('alice');
$keyAfter = heldKey($alice->openEscrow($after));
!hash_equals($keyBefore, $keyAfter) && $after->revision === $before->revision + 1
    ? ok('a deposit replaces the escrow key, at the next revision')
    : ko('the escrow key did not change at a deposit');
hash_equals((string) KeeperSeal::escrowIdOf($after->wrapAdmin), (string) $escrowId)
    ? ok('the escrowId stays, so that the keeper\'s record follows the compartment')
    : ko('a deposit changed the escrowId');
$fields = $dg->getEscrowFieldsAsUser($alice);
ksort($fields);
$fields === ['contact' => 'alice-secours@example.org', 'indice' => 'le nom du premier chat']
    ? ok('the fields already there are re-encrypted under the new key, with the new one')
    : ko('a deposit lost or garbled a field', json_encode($fields));
$old = new UnlockedEscrow('alice', $keyBefore);
try {
    $old->decryptField('indice', Pierroons\SelfDataGuard\Crypto\EncryptedBlob::fromBase64($storage->loadEscrowFields('alice', ['indice'])['indice']));
    ko('the key of before the deposit opens a field deposited after it');
} catch (RuntimeException) {
    ok('the key of before the deposit opens nothing deposited after it');
}
$old->lock();

// -----------------------------------------------------------------------------

section('The ceremony reads through the keeper, which records the release');

$read = $ceremony->readEscrow('alice', 'LIT-1', $admin['sealedSecret'], ADMIN_PASS, $admin['publicKey'], BENCH_ESCROW_FIELDS);
ksort($read);
$read === $fields
    ? ok('the administrator reads the escrow, the keeper having handed back the inner box')
    : ko('the ceremony did not read the escrow through the keeper', json_encode($read));
$released = $keeper->releases[bin2hex((string) $escrowId)] ?? [];
count($released) === 1 && $released[0]['case'] === 'LIT-1'
    ? ok('the keeper recorded the release, with its case')
    : ko('the keeper did not record the release');
$intent = array_values(array_filter(logEntries($logPath), static fn (array $e): bool => ($e['event']['action'] ?? '') === 'escrow-unlock-intent'));
($intent[0]['event']['keeper'] ?? null) === KeeperSeal::fingerprint($keeper->publicKeys()) && ($intent[0]['seq'] ?? null) === $released[0]['seq']
    ? ok('the intention names the keeper by its fingerprint, and the keeper holds the head of that intention')
    : ko('the intention does not name the keeper, or the keeper holds another head', json_encode($intent[0] ?? null));

// -----------------------------------------------------------------------------

section('The holder sees, signed by the keeper, every read');

$reads = $dg->escrowReads($alice);
$reads['established'] && $reads['pinned'] && !$reads['reseal'] && count($reads['reads']) === 1 && $reads['reads'][0]['case'] === 'LIT-1'
    && $reads['keeper'] === KeeperSeal::fingerprint($keeper->publicKeys())
    ? ok('escrowReads(): established, the keeper pinned by the deposit, one read under LIT-1')
    : ko('escrowReads() did not return the read the keeper signed', json_encode($reads));
$keeper->down = true;
$reads = $dg->escrowReads($alice);
!$reads['established'] && $reads['reason'] === 'keeper-unreachable' && $reads['reads'] === []
    ? ok('a keeper that does not answer gives "not established", with its reason — never zero reads')
    : ko('a silent keeper read as no read', json_encode($reads));
$keeper->down = false;

$impostor = new class extends BenchKeeper {};
$wrongSigner = new class ($keeper, $impostor) extends BenchKeeper {
    public function __construct(private BenchKeeper $real, private BenchKeeper $signer) { parent::__construct(); }
    public function publicKeys(): array { return $this->real->publicKeys(); }
    public function attest(string $escrowId, string $nonce): string { return $this->signer->attest($escrowId, $nonce); }
};
$reads = (new SelfDataGuard($storage, $blindKey, keeper: $wrongSigner, pepper: benchPepper(), forms: \Pierroons\SelfDataGuard\Vault\PepperForms::LayeredOnly, throttle: new \Pierroons\SelfDataGuard\Throttle\NoThrottle()))->escrowReads($alice);
!$reads['established'] && $reads['reason'] === 'signature'
    ? ok('an attestation signed by another key than the keeper the escrow names is refused: "signature"')
    : ko('an attestation under another key was taken', json_encode($reads));
$replayed = new class ($keeper) extends BenchKeeper {
    public ?string $kept = null;
    public function __construct(private BenchKeeper $real) { parent::__construct(); }
    public function publicKeys(): array { return $this->real->publicKeys(); }
    public function attest(string $escrowId, string $nonce): string { return $this->kept ??= $this->real->attest($escrowId, $nonce); }
};
$replayDg = new SelfDataGuard($storage, $blindKey, keeper: $replayed, pepper: benchPepper(), forms: \Pierroons\SelfDataGuard\Vault\PepperForms::LayeredOnly, throttle: new \Pierroons\SelfDataGuard\Throttle\NoThrottle());
$replayDg->escrowReads($alice);
$reads = $replayDg->escrowReads($alice);
!$reads['established'] && $reads['reason'] === 'nonce'
    ? ok('an old attestation replayed for a new request is refused: "nonce"')
    : ko('a replayed attestation was taken', json_encode($reads));

$typoLog = sys_get_temp_dir() . '/sdg-keeper-typo-' . bin2hex(random_bytes(4)) . '.log';
$releasesBefore = count($keeper->releases[bin2hex((string) $escrowId)] ?? []);
try {
    benchCeremony($storage, logPath: $typoLog, keeper: $keeper)->readEscrow('alice', 'LIT-TYPO', $admin['sealedSecret'], 'une passphrase mal tapée', $admin['publicKey'], BENCH_ESCROW_FIELDS);
    ko('a wrong passphrase read the escrow');
} catch (Pierroons\SelfDataGuard\Vault\WrongSecretException) {
    $last = logEntries($typoLog);
    !$keeper->announced(bin2hex((string) $escrowId), 'LIT-TYPO')
        && count($keeper->releases[bin2hex((string) $escrowId)] ?? []) === $releasesBefore
        && (end($last)['event']['reason'] ?? null) === 'bad-passphrase'
        ? ok('a wrong passphrase is refused before the keeper is asked: no announcement, no release, bad-passphrase in the log')
        : ko('a wrong passphrase reached the keeper before it was refused');
}
@unlink($typoLog);

// -----------------------------------------------------------------------------

section('Without its keeper, a compartment sealed to one does not open');

$noKeeperLog = sys_get_temp_dir() . '/sdg-keeper-none-' . bin2hex(random_bytes(4)) . '.log';
try {
    benchCeremony($storage, logPath: $noKeeperLog)->readEscrow('alice', 'LIT-2', $admin['sealedSecret'], ADMIN_PASS, $admin['publicKey'], BENCH_ESCROW_FIELDS);
    ko('a ceremony with NoKeeper opened an escrow sealed to a keeper');
} catch (EscrowKeeperException $e) {
    $last = logEntries($noKeeperLog);
    $e->reason === 'keeper-missing' && (end($last)['event']['reason'] ?? null) === 'keeper-missing'
        ? ok('NoKeeper: refused, and the log says keeper-missing')
        : ko('refused, but not as keeper-missing', $e->reason);
}
$keeper->down = true;
try {
    $ceremony->readEscrow('alice', 'LIT-3', $admin['sealedSecret'], ADMIN_PASS, $admin['publicKey'], BENCH_ESCROW_FIELDS);
    ko('a keeper that does not answer let the escrow open');
} catch (EscrowKeeperException $e) {
    $e->reason === 'keeper-failed'
        ? ok('a keeper that does not answer: refused, keeper-failed, nothing unsealed')
        : ko('refused for another reason', $e->reason);
}
$keeper->down = false;

$bob = $dg->register('bob', 'motdepasse-bob-01');
$dg->setEscrowFields($bob, $admin['publicKey'], ['contact' => 'bob-secours@example.org']);
$bobRecord = $storage->loadEscrow('bob');
$moved = new EscrowRecord('bob', $bobRecord->wrapUser, $storage->loadEscrow('alice')->wrapAdmin, $bobRecord->createdAt, new DateTimeImmutable(), $bobRecord->revision, $bobRecord->adminKey);
$storage->replaceEscrow($dg->generationOf('bob'), $moved);
try {
    $ceremony->readEscrow('bob', 'LIT-4', $admin['sealedSecret'], ADMIN_PASS, $admin['publicKey'], BENCH_ESCROW_FIELDS);
    ko("alice's keeper box, moved into bob's record, was released as bob's");
} catch (EscrowKeeperException $e) {
    $e->reason === 'keeper-failed'
        ? ok("alice's keeper box moved into bob's record: the keeper refuses, the box names another account")
        : ko('refused for another reason', $e->reason);
}
$otherLog = sys_get_temp_dir() . '/sdg-keeper-other-' . bin2hex(random_bytes(4)) . '.log';
try {
    benchCeremony($storage, logPath: $otherLog, keeper: new BenchKeeper())->readEscrow('alice', 'LIT-OTHER', $admin['sealedSecret'], ADMIN_PASS, $admin['publicKey'], BENCH_ESCROW_FIELDS);
    ko('a ceremony given another keeper than the database recorded read the escrow');
} catch (EscrowKeeperException $e) {
    $last = logEntries($otherLog);
    $e->reason === 'keeper-mismatch' && (end($last)['event']['reason'] ?? null) === 'keeper-mismatch'
        ? ok('a ceremony given another keeper than the database recorded: refused, keeper-mismatch, in the log')
        : ko('refused, but not as keeper-mismatch', $e->reason);
}
@unlink($otherLog);

// -----------------------------------------------------------------------------

section('The keeper records the log head it is given, and does not judge it');

$aliceRecord = $storage->loadEscrow('alice');
$aliceOuter  = KeeperSeal::outerOf($aliceRecord->wrapAdmin);
$keeper->announce((string) $escrowId, $aliceOuter, 'alice', 'LIT-MAX', PHP_INT_MAX, 'h');
$keeper->release((string) $escrowId, $aliceOuter, 'LIT-MAX', PHP_INT_MAX, 'h');
try {
    $ceremony->readEscrow('alice', 'LIT-10', $admin['sealedSecret'], ADMIN_PASS, $admin['publicKey'], BENCH_ESCROW_FIELDS) === $fields
        ? ok('a release at the highest head, by whoever reaches the keeper with what the database holds, does not close it to the next ceremony')
        : ko('the ceremony after a release at the highest head did not read');
} catch (Throwable $e) {
    ko('a release at the highest head closed the keeper to every ceremony after it', $e->getMessage());
}
$freshLog = sys_get_temp_dir() . '/sdg-keeper-fresh-' . bin2hex(random_bytes(4)) . '.log';
try {
    benchCeremony($storage, logPath: $freshLog, keeper: $keeper)->readEscrow('alice', 'LIT-11', $admin['sealedSecret'], ADMIN_PASS, $admin['publicKey'], BENCH_ESCROW_FIELDS) === $fields
        ? ok('a new audit log, whose heads start again from 0, reads through the keeper')
        : ko('the ceremony on a new audit log did not read');
} catch (Throwable $e) {
    ko('a new audit log is refused by the keeper', $e->getMessage());
}
@unlink($freshLog);

// -----------------------------------------------------------------------------

section('A delay: the read is announced, the holder sees it and may object');

$slow   = new BenchKeeper(delay: 3600);
$slowDb = new SqliteAdapter('sqlite::memory:');
benchAdminRecorded($slowDb, $admin['publicKey']);
$slowDg = new SelfDataGuard($slowDb, $blindKey, keeper: $slow, pepper: benchPepper(), forms: \Pierroons\SelfDataGuard\Vault\PepperForms::LayeredOnly, throttle: new \Pierroons\SelfDataGuard\Throttle\NoThrottle());
$slowLog = sys_get_temp_dir() . '/sdg-keeper-slow-' . bin2hex(random_bytes(4)) . '.log';
$slowCeremony = benchCeremony($slowDb, logPath: $slowLog, keeper: $slow);
$carol = $slowDg->register('carol', 'motdepasse-carol-01');
$slowDg->setEscrowFields($carol, $admin['publicKey'], ['contact' => 'carol-secours@example.org']);
try {
    $slowCeremony->readEscrow('carol', 'LIT-5', $admin['sealedSecret'], ADMIN_PASS, $admin['publicKey'], BENCH_ESCROW_FIELDS);
    ko('a read under a delay was unsealed at once');
} catch (EscrowAnnouncedException $e) {
    $last = logEntries($slowLog);
    $e->due > time() && (end($last)['event']['action'] ?? null) === 'escrow-unlock-announced'
        ? ok('a read under a delay is announced: nothing unsealed, the log says escrow-unlock-announced')
        : ko('announced, but not logged as such');
}
$reads = $slowDg->escrowReads($carol);
$reads['established'] && count($reads['pending']) === 1 && $reads['pending'][0]['case'] === 'LIT-5' && !$reads['pending'][0]['objected']
    ? ok('the holder sees the announced read, its case and its date, before it happens')
    : ko('the announced read is not shown to the holder', json_encode($reads));
$slowDg->objectToEscrowRead($carol, 'LIT-5');
$heldKey = array_key_first($slow->pending);
$slow->pending[$heldKey]['due'] = time() - 1;
try {
    $slowCeremony->readEscrow('carol', 'LIT-5', $admin['sealedSecret'], ADMIN_PASS, $admin['publicKey'], BENCH_ESCROW_FIELDS);
    ko('a read the holder objected to went through once due');
} catch (EscrowKeeperException $e) {
    ok('a read the holder objected to does not go through, even once due');
}
$carolEscrowId = (string) KeeperSeal::escrowIdOf($slowDb->loadEscrow('carol')->wrapAdmin);
try {
    $slowCeremony->readEscrow('carol', 'LIT-8', $admin['sealedSecret'], ADMIN_PASS, $admin['publicKey'], BENCH_ESCROW_FIELDS);
} catch (EscrowAnnouncedException) {
}
$forged = KeeperSeal::token(KeeperSeal::objectionMessage($carolEscrowId, 'LIT-8'), sodium_crypto_sign_secretkey(sodium_crypto_sign_keypair()));
try {
    $slow->object($carolEscrowId, 'LIT-8', $forged);
    ko('the keeper took an objection signed by a key the escrow does not carry');
} catch (RuntimeException $e) {
    str_contains($e->getMessage(), 'not signed by the key this escrow is named after')
        && !$slow->objectedTo(bin2hex($carolEscrowId), 'LIT-8')
        ? ok('an objection under another key is refused: the administrator cannot object in the holder\'s place')
        : ko('refused for another reason', $e->getMessage());
}
$slow->forget(bin2hex($carolEscrowId), 'LIT-8');
try {
    $slowCeremony->readEscrow('carol', 'LIT-6', $admin['sealedSecret'], ADMIN_PASS, $admin['publicKey'], BENCH_ESCROW_FIELDS);
} catch (EscrowAnnouncedException) {
}
$slow->pending[(string) array_key_last($slow->pending)]['due'] = time() - 1;
$slowCeremony->readEscrow('carol', 'LIT-6', $admin['sealedSecret'], ADMIN_PASS, $admin['publicKey'], BENCH_ESCROW_FIELDS) === ['contact' => 'carol-secours@example.org']
    ? ok('without an objection, the same ceremony run again once due reads')
    : ko('a due read without objection did not go through');
$boxBefore = KeeperSeal::outerOf($slowDb->loadEscrow('carol')->wrapAdmin);
try {
    $slowCeremony->readEscrow('carol', 'LIT-9', $admin['sealedSecret'], ADMIN_PASS, $admin['publicKey'], BENCH_ESCROW_FIELDS);
} catch (EscrowAnnouncedException) {
}
$slowDg->setEscrowFields($carol, $admin['publicKey'], ['contact' => 'carol-secours@example.org']);
$carolEscrowId === (string) KeeperSeal::escrowIdOf($slowDb->loadEscrow('carol')->wrapAdmin)
    ? ok('a deposit keeps the escrowId: it is the fingerprint of an objection key derived from the master key')
    : ko('a deposit changed the escrowId');
try {
    $slowDg->objectToEscrowRead($carol, 'LIT-9');
    ok('after a deposit, the holder still objects to a read announced before it');
} catch (Throwable $e) {
    ko('the holder cannot object to a read announced before a deposit', $e->getMessage());
}
$slow->dueNow(bin2hex($carolEscrowId), 'LIT-9');
try {
    $slow->release($carolEscrowId, $boxBefore, 'LIT-9', 900, 'h');
    ko('the box of before the deposit was released, over the holder\'s objection');
} catch (RuntimeException) {
    ok('the box of before the deposit, kept from a copy, is not released over the holder\'s objection');
}
try {
    $slowCeremony->readEscrow('carol', 'LIT-10', $admin['sealedSecret'], ADMIN_PASS, $admin['publicKey'], BENCH_ESCROW_FIELDS);
} catch (EscrowAnnouncedException) {
}
$slowDg->setEscrowFields($carol, $admin['publicKey'], ['indice' => 'deposé pendant l\'annonce']);
$slow->dueNow(bin2hex($carolEscrowId), 'LIT-10');
try {
    $slowCeremony->readEscrow('carol', 'LIT-10', $admin['sealedSecret'], ADMIN_PASS, $admin['publicKey'], BENCH_ESCROW_FIELDS);
    ko('a deposit made during an announcement was read at the time of the box announced before it, with no delay of its own');
} catch (EscrowAnnouncedException $e) {
    $e->due > time()
        ? ok('a deposit made during an announcement is a box of its own: at the time of the first, it is announced with a delay of its own')
        : ko('the box deposited since was announced for a time already past', (string) $e->due);
} catch (Throwable $e) {
    ko('the box deposited during an announcement was refused', get_class($e) . ': ' . $e->getMessage());
}
$reads   = $slowDg->escrowReads($carol);
$current = KeeperSeal::boxPrint(KeeperSeal::outerOf($slowDb->loadEscrow('carol')->wrapAdmin));
$held    = array_values(array_filter($reads['pending'], static fn (array $p): bool => $p['case'] === 'LIT-10'));
$reads['box'] === $current && count($held) === 2 && count(array_unique(array_column($held, 'box'))) === 2
    && in_array($current, array_column($held, 'box'), true)
    ? ok('the holder sees the case once per box, and which box is the one the row holds now')
    : ko('the view does not tell the two boxes of one case apart', json_encode([$reads['box'], $held]));
$slow->dueNow(bin2hex($carolEscrowId), 'LIT-10');
($slowCeremony->readEscrow('carol', 'LIT-10', $admin['sealedSecret'], ADMIN_PASS, $admin['publicKey'], BENCH_ESCROW_FIELDS)['indice'] ?? null) === 'deposé pendant l\'annonce'
    ? ok('once its own delay is over, the box deposited during the announcement is read as it stands')
    : ko('the box deposited during the announcement did not read once due');
try {
    $slowCeremony->readEscrow('carol', 'LIT-BOX', $admin['sealedSecret'], ADMIN_PASS, $admin['publicKey'], BENCH_ESCROW_FIELDS);
} catch (EscrowAnnouncedException) {
}
$slow->dueNow(bin2hex($carolEscrowId), 'LIT-BOX');
$slowCeremony->readEscrow('carol', 'LIT-BOX', $admin['sealedSecret'], ADMIN_PASS, $admin['publicKey'], BENCH_ESCROW_FIELDS);
try {
    $slow->release($carolEscrowId, $boxBefore, 'LIT-BOX', 901, 'h');
    ko('a box kept from a copy was handed back under a case already due for another box, with no announcement of its own');
} catch (RuntimeException) {
    $copyDue  = $slow->announce($carolEscrowId, $boxBefore, 'carol', 'LIT-BOX', 902, 'h');
    $view     = $slowDg->escrowReads($carol);
    $copy     = KeeperSeal::boxPrint($boxBefore);
    $copyHeld = array_filter($view['pending'], static fn (array $p): bool => $p['case'] === 'LIT-BOX' && $p['box'] === $copy);
    $copyDue > time() && count($copyHeld) === 1 && $view['box'] !== $copy
        ? ok('a box kept from a copy, under a case already due for another box, waits a delay of its own, and the holder sees it pending as another box than the row\'s')
        : ko('the box of a copy was not announced on its own, or not shown as another box', json_encode([$copyDue, $view['box'], $view['pending']]));
}

// -----------------------------------------------------------------------------

section('An archive keeps its keeper, and its reads wait the delay like any other');

try {
    $slowCeremony->readEscrow('carol', 'LIT-ARC', $admin['sealedSecret'], ADMIN_PASS, $admin['publicKey'], BENCH_ESCROW_FIELDS);
} catch (EscrowAnnouncedException) {
}
$slow->dueNow(bin2hex($carolEscrowId), 'LIT-ARC');
$slowDg->setEscrowFields($carol, $admin['publicKey'], ['contact' => 'carol-secours@example.org']);
$l3 = $slowDg->reEnroll($slowDg->generationOf('carol'), 'motdepasse-carol-02');
try {
    $slowCeremony->readArchiveEscrow('carol', $l3['archiveId'], 'LIT-ARC', $admin['sealedSecret'], ADMIN_PASS, $admin['publicKey'], BENCH_ESCROW_FIELDS);
    ko('the read of an archive went through under a case already due for another box of its escrow');
} catch (EscrowAnnouncedException) {
    ok('the read of an archive asks an announcement of its own, even under a case already due for another box of its escrow');
}
try {
    $slowCeremony->readArchiveEscrow('carol', $l3['archiveId'], 'LIT-7', $admin['sealedSecret'], ADMIN_PASS, $admin['publicKey'], BENCH_ESCROW_FIELDS);
    ko('the read of an archive skipped the delay');
} catch (EscrowAnnouncedException) {
    ok('the read of an archive is announced like any other: a live read cannot pass for one to skip the delay');
}
$slow->dueNow(bin2hex($carolEscrowId), 'LIT-7');
($slowCeremony->readArchiveEscrow('carol', $l3['archiveId'], 'LIT-7', $admin['sealedSecret'], ADMIN_PASS, $admin['publicKey'], BENCH_ESCROW_FIELDS)['contact'] ?? null)
    === 'carol-secours@example.org'
    ? ok('once due, the escrow of the archive is read through the keeper')
    : ko('the archive escrow did not read through the keeper');
$archive = $slowDg->openArchive($l3['unlocked'], $l3['archiveId'], Lock::Password, 'motdepasse-carol-01');
$archiveReads = $slowDg->archiveEscrowReads($archive);
$archiveReads['established'] && in_array('LIT-7', array_column($archiveReads['reads'], 'case'), true) && !$archiveReads['reseal']
    ? ok('the holder who reopens the archive sees its reads, LIT-7 among them — and no reseal is asked of an archive')
    : ko('archiveEscrowReads() did not show the archive read', json_encode($archiveReads));
try {
    $slowCeremony->readArchiveEscrow('carol', $l3['archiveId'], 'LIT-12', $admin['sealedSecret'], ADMIN_PASS, $admin['publicKey'], BENCH_ESCROW_FIELDS);
} catch (EscrowAnnouncedException) {
}
try {
    $slowCeremony->readArchiveEscrow('carol', $l3['archiveId'], 'LIT-TYPO-A', $admin['sealedSecret'], 'une passphrase mal tapée', $admin['publicKey'], BENCH_ESCROW_FIELDS);
    ko('a wrong passphrase read an archive escrow');
} catch (Pierroons\SelfDataGuard\Vault\WrongSecretException) {
    !$slow->announced(bin2hex($carolEscrowId), 'LIT-TYPO-A')
        ? ok('the read of an archive under a wrong passphrase stops before the keeper: nothing announced')
        : ko('a wrong passphrase announced the read of an archive before it was refused');
} catch (EscrowAnnouncedException) {
    ko('a wrong passphrase announced the read of an archive before it was refused');
}
$slowDg->objectToArchiveEscrowRead($archive, 'LIT-12');
$slow->dueNow(bin2hex($carolEscrowId), 'LIT-12');
try {
    $slowCeremony->readArchiveEscrow('carol', $l3['archiveId'], 'LIT-12', $admin['sealedSecret'], ADMIN_PASS, $admin['publicKey'], BENCH_ESCROW_FIELDS);
    ko('a read of an archive its holder objected to went through once due');
} catch (EscrowKeeperException) {
    ok('the holder objects to a read of an archive under the archive\'s own key, and it does not go through');
}

// -----------------------------------------------------------------------------

section('A comparison is a read: announced, held the delay, refused to an objection, shown as a release');

$cDeclared = ['contact' => 'carol-secours@example.org'];
try {
    $slowCeremony->compareArchiveEscrow('carol', $l3['archiveId'], 'LIT-C1', $admin['sealedSecret'], ADMIN_PASS, $admin['publicKey'], $cDeclared, Normalization::Exact);
    ko('a comparison under a delay was made at once');
} catch (EscrowAnnouncedException) {
    $cLast = logEntries($slowLog);
    (end($cLast)['event']['action'] ?? null) === 'archive-escrow-compare-announced'
        && in_array('LIT-C1#cmp-1', array_column($slowDg->archiveEscrowReads($archive)['pending'], 'case'), true)
        ? ok('a comparison under a delay is announced like a read, as LIT-C1#cmp-1, and the holder sees it pending before it happens')
        : ko('the comparison was announced, but not logged or shown as one', json_encode([end($cLast), $slowDg->archiveEscrowReads($archive)]));
}
$slow->dueNow(bin2hex($carolEscrowId), 'LIT-C1#cmp-1');
$slowCeremony->compareArchiveEscrow('carol', $l3['archiveId'], 'LIT-C1', $admin['sealedSecret'], ADMIN_PASS, $admin['publicKey'], $cDeclared, Normalization::Exact)
    === ['contact' => Comparison::Matches]
    && in_array('LIT-C1#cmp-1', array_column($slowDg->archiveEscrowReads($archive)['reads'], 'case'), true)
    ? ok('once due, the comparison is made through the keeper, and the holder sees its release among the reads')
    : ko('the due comparison did not go through the keeper, or is not shown as a release');
try {
    $slowCeremony->compareArchiveEscrow('carol', $l3['archiveId'], 'LIT-C2', $admin['sealedSecret'], ADMIN_PASS, $admin['publicKey'], $cDeclared, Normalization::Exact);
} catch (EscrowAnnouncedException) {
}
$slowDg->objectToArchiveEscrowRead($archive, 'LIT-C2#cmp-1');
try {
    $slowDg->objectToArchiveEscrowRead($archive, "\xFF");
    ko('objectToArchiveEscrowRead() took bytes that are not UTF-8');
} catch (InvalidArgumentException) {
    ok('objectToArchiveEscrowRead() refuses bytes that are not UTF-8, as the live door does');
} catch (Throwable $e) {
    ko('objectToArchiveEscrowRead() did not refuse bytes that are not UTF-8 as such', get_class($e));
}
$slow->dueNow(bin2hex($carolEscrowId), 'LIT-C2#cmp-1');
try {
    $slowCeremony->compareArchiveEscrow('carol', $l3['archiveId'], 'LIT-C2', $admin['sealedSecret'], ADMIN_PASS, $admin['publicKey'], $cDeclared, Normalization::Exact);
    ko('a comparison the holder objected to was made once due');
} catch (EscrowKeeperException) {
    ok('the holder objects to a comparison as to a read, and it is not made');
}
$cora = $slowDg->register('cora', 'motdepasse-cora-01');
$slowDg->setEscrowFields($cora, $admin['publicKey'], ['contact' => 'cora-secours@example.org']);
try {
    $slowCeremony->compareEscrow('cora', 'LIT-C3', $admin['sealedSecret'], ADMIN_PASS, $admin['publicKey'], ['contact' => 'quelqu-un@example.org'], Normalization::Exact);
    ko('a comparison on the live escrow skipped the delay');
} catch (EscrowAnnouncedException) {
    $coraId = (string) KeeperSeal::escrowIdOf($slowDb->loadEscrow('cora')->wrapAdmin);
    $slow->dueNow(bin2hex($coraId), 'LIT-C3#cmp-1');
    $slowCeremony->compareEscrow('cora', 'LIT-C3', $admin['sealedSecret'], ADMIN_PASS, $admin['publicKey'], ['contact' => 'quelqu-un@example.org'], Normalization::Exact)
        === ['contact' => Comparison::Differs]
        && in_array('LIT-C3#cmp-1', array_column($slowDg->escrowReads($cora)['reads'], 'case'), true)
        ? ok('on the live escrow too: announced, then made once due, and shown to the holder as a release')
        : ko('the live comparison did not go through as a read');
}
$coraLabel = $slowDb->loadEscrow('cora')->adminKey;
$coraHeld  = count($slow->pending);
try {
    $slowCeremony->readEscrow('cora', 'LIT-ADM', $admin['sealedSecret'], ADMIN_PASS, base64_encode(sodium_crypto_box_publickey(sodium_crypto_box_keypair())), ['contact']);
    ko('a read under another administrator key than the label reached the end');
} catch (EscrowAdminException $e) {
    $coraLabel === AdminKey::fingerprint($admin['publicKey']) && $e->reason === 'admin-mismatch' && count($slow->pending) === $coraHeld
        ? ok('under another administrator key than the escrow\'s label, a read stops before the keeper: nothing announced, no release spent')
        : ko('the label was not compared before the keeper', json_encode([$coraLabel, $e->reason, count($slow->pending), $coraHeld]));
}

$rkNew = SelfDataGuard::generateAdminRecoveryKey('une nouvelle cle admin du banc du gardien');
SelfDataGuard::changeEscrowAdmin($slowDb, $admin['publicKey'], $rkNew['sealedSecret'], 'une nouvelle cle admin du banc du gardien', $rkNew['publicKey']);
$rkPass = benchCeremony($slowDb, keeper: $slow)->resealToAdmin(['cora'], $admin['sealedSecret'], ADMIN_PASS, $admin['publicKey'], $rkNew['publicKey']);
($rkPass['cora']['left'] ?? null) === ['live' => 'keeper-sealed'] && $slowDb->loadEscrow('cora')->adminKey === AdminKey::fingerprint($admin['publicKey'])
    ? ok('the pass leaves an escrow sealed to a keeper, and says so: its box opens only by a release')
    : ko('the pass did not leave the keeper-sealed escrow as such', json_encode($rkPass));
$slowDg->setEscrowFields($cora, $rkNew['publicKey'], ['contact' => 'cora-secours@example.org']);
EscrowVault::isKeeperSealed($slowDb->loadEscrow('cora')) && $slowDb->loadEscrow('cora')->adminKey === AdminKey::fingerprint($rkNew['publicKey'])
    ? ok('the holder\'s next deposit re-seals it under the keeper, to the new administrator key')
    : ko('the deposit did not re-seal the keeper-sealed escrow to the new key');

section('An objection from a secret alone: the seal no longer holds, or the current vault is someone else\'s');

const OLGA_PWD = 'motdepasse-olga-01';

$oPath     = sys_get_temp_dir() . '/sdg-keeper-objection-' . bin2hex(random_bytes(4)) . '.sqlite';
$oLog      = sys_get_temp_dir() . '/sdg-keeper-objection-' . bin2hex(random_bytes(4)) . '.log';
$oKeeper   = new BenchKeeper(delay: 3600);
$oDb       = new SqliteAdapter("sqlite:{$oPath}");
benchAdminRecorded($oDb, $admin['publicKey']);
$oDg       = new SelfDataGuard($oDb, $blindKey, keeper: $oKeeper, pepper: benchPepper(), forms: \Pierroons\SelfDataGuard\Vault\PepperForms::LayeredOnly, throttle: new \Pierroons\SelfDataGuard\Throttle\NoThrottle());
$oCeremony = benchCeremony($oDb, logPath: $oLog, keeper: $oKeeper);
$oPdo      = new PDO("sqlite:{$oPath}");
$oMot      = hash('sha256', 'olga-memorized');
$olga      = $oDg->register('olga', OLGA_PWD, $oMot);
$oDg->setEscrowFields($olga, $admin['publicKey'], ['contact' => 'olga-secours@example.org']);
$olgaId    = $olga->escrowId();
$olga->lock();
$oSet      = static fn (string $set) => $oPdo->exec("UPDATE selfdataguard_vaults SET {$set} WHERE user_id = 'olga'");
$oAnnounce = static function (string $case, ?string $archiveId = null) use ($oCeremony, $admin): void {
    try {
        $archiveId === null
            ? $oCeremony->readEscrow('olga', $case, $admin['sealedSecret'], ADMIN_PASS, $admin['publicKey'], BENCH_ESCROW_FIELDS)
            : $oCeremony->readArchiveEscrow('olga', $archiveId, $case, $admin['sealedSecret'], ADMIN_PASS, $admin['publicKey'], BENCH_ESCROW_FIELDS);
    } catch (EscrowAnnouncedException) {
    }
};
$oRefusedOnceDue = static function (string $case, ?string $archiveId = null) use ($oCeremony, $oKeeper, $olgaId, $admin): bool {
    $oKeeper->dueNow(bin2hex($olgaId), $case);
    try {
        $archiveId === null
            ? $oCeremony->readEscrow('olga', $case, $admin['sealedSecret'], ADMIN_PASS, $admin['publicKey'], BENCH_ESCROW_FIELDS)
            : $oCeremony->readArchiveEscrow('olga', $archiveId, $case, $admin['sealedSecret'], ADMIN_PASS, $admin['publicKey'], BENCH_ESCROW_FIELDS);
        return false;
    } catch (EscrowKeeperException) {
        return true;
    }
};
$oDump = static function () use ($oPdo): string {
    $all = [];
    foreach ($oPdo->query("SELECT name FROM sqlite_master WHERE type = 'table' ORDER BY name")->fetchAll(PDO::FETCH_COLUMN) as $table) {
        $all[$table] = $oPdo->query("SELECT * FROM \"{$table}\"")->fetchAll(PDO::FETCH_ASSOC);
    }
    return hash('sha256', serialize($all));
};
$oObjects = static function (string $label, callable $open, string $case, ?string $archiveId = null) use ($oDg, $oDump, $oRefusedOnceDue): void {
    $before = $oDump();
    try {
        $key  = $open();
        $view = $oDg->escrowReads($key);
        $oDg->objectToEscrowRead($key, $case);
        $key->lock();
    } catch (Throwable $e) {
        ko("{$label}: the holder could not object", get_class($e) . ': ' . $e->getMessage());
        return;
    }
    $written = $oDump() !== $before;
    $shown   = in_array($case, array_column($view['pending'], 'case'), true);
    $pinned  = $view['established'] && $view['pinned'];
    $refused = $oRefusedOnceDue($case, $archiveId);
    $shown && $pinned && !$written && $refused
        ? ok("{$label}: the view, established on the keeper the row pins, shows {$case} announced; the objection is recorded — once due, the read does not go through —; nothing is written")
        : ko($label, ($shown ? '' : 'the view does not show the read; ') . ($pinned ? '' : 'the view is not established on a pinned keeper; ')
            . ($written ? 'the database was written; ' : '') . ($refused ? '' : 'the read went through once due; ') . json_encode($view));
};

$oAnnounce('LIT-OA');
$oSet('kdf_opslimit = kdf_opslimit + 1');
try {
    $oDg->loginWithPassword('olga', OLGA_PWD);
    ko('a vault whose profile was changed in the database opened a session');
} catch (\Pierroons\SelfDataGuard\Vault\VaultTamperedException) {
    ok('a profile changed in the database: no session opens, so no objection goes through one');
}
$oObjects('the profile changed, openForObjection() by the password derives under the profile the seal vouches for',
    static fn () => $oDg->openForObjection('olga', Lock::Password, OLGA_PWD), 'LIT-OA');
$oSet('kdf_opslimit = kdf_opslimit - 1');

$recovBefore = (string) $oPdo->query("SELECT wrap_recov FROM selfdataguard_vaults WHERE user_id = 'olga'")->fetchColumn();
$sealBefore  = (string) $oPdo->query("SELECT profile_seal FROM selfdataguard_vaults WHERE user_id = 'olga'")->fetchColumn();
$oAnnounce('LIT-OB');
$oSet('wrap_recov = wrap_pwd');
$oObjects('an envelope rewritten, the seal holds under no profile: the password opens under the published one',
    static fn () => $oDg->openForObjection('olga', Lock::Password, OLGA_PWD), 'LIT-OB');
try {
    $oDg->openForObjection('olga', Lock::Memorized, $oMot);
    ko('the memorized secret opened an envelope rewritten over its own');
} catch (\Pierroons\SelfDataGuard\Vault\WrongSecretException) {
    ok('the memorized secret, its envelope rewritten, opens nothing: WrongSecretException');
} catch (Throwable $e) {
    ko('the memorized secret, its envelope rewritten, was not refused as a wrong secret', get_class($e) . ': ' . $e->getMessage());
}
$oPdo->prepare("UPDATE selfdataguard_vaults SET wrap_recov = :r, profile_seal = NULL WHERE user_id = 'olga'")->execute([':r' => $recovBefore]);
$oAnnounce('LIT-OC');
$oObjects('the seal removed: the memorized secret opens under the published profile',
    static fn () => $oDg->openForObjection('olga', Lock::Memorized, $oMot), 'LIT-OC');
$oPdo->prepare("UPDATE selfdataguard_vaults SET profile_seal = :s WHERE user_id = 'olga'")->execute([':s' => $sealBefore]);

try {
    $healthy = $oDg->loginWithPassword('olga', OLGA_PWD);
    $fromKey = $oDg->openForObjection('olga', Lock::Password, OLGA_PWD);
    $healthy->escrowId() === $olgaId && $fromKey->escrowId() === $olgaId
        && $olgaId === (string) KeeperSeal::escrowIdOf($oDb->loadEscrow('olga')->wrapAdmin)
        ? ok('the escrowId of the objection key is the session\'s and the row\'s: the objection seed is derived as before')
        : ko('the objection key computes another escrowId');
    $healthy->lock();
    $fromKey->lock();
} catch (Throwable $e) {
    ko('the escrowId of the objection key could not be compared', get_class($e) . ': ' . $e->getMessage());
}

$oDg->freeze($oDg->generationOf('olga'), 'banc');
$oAnnounce('LIT-OD');
$oObjects('the vault frozen, as in the window of a level 3: the objection goes through all the same',
    static fn () => $oDg->openForObjection('olga', Lock::Password, OLGA_PWD), 'LIT-OD');
$oDg->unfreeze($oDg->generationOf('olga'));

$taken     = $oDg->reEnroll($oDg->generationOf('olga'), 'motdepasse-de-qui-a-pris-le-compte');
$oArchive  = $taken['archiveId'];
$taken['unlocked']->lock();
$oAnnounce('LIT-OE', $oArchive);
try {
    $oDg->loginWithPassword('olga', OLGA_PWD);
    ko('the old password opened the current vault after a level 3');
} catch (\Pierroons\SelfDataGuard\Vault\WrongSecretException) {
    ok('after a level 3 the holder did not ask for, the old password opens no session: openArchive() and its objection are out of reach');
}
$oObjects('openForObjection() on the archive, by the old password alone',
    static fn () => $oDg->openForObjection('olga', Lock::Password, OLGA_PWD, $oArchive), 'LIT-OE', $oArchive);

try {
    $key      = $oDg->openForObjection('olga', Lock::Password, OLGA_PWD, $oArchive);
    $refusals = 0;
    foreach ([
        static fn () => $oDg->getFields($key),
        static fn () => $oDg->readArchive($key),
        static fn () => $oDg->setEscrowFields($key, $admin['publicKey'], ['contact' => 'autre']),
        static fn () => $oDg->getEscrowFieldsAsUser($key),
        static fn () => $oDg->sealEscrowToKeeper($key, $admin['publicKey']),
    ] as $call) {
        try {
            $call();
        } catch (TypeError) {
            $refusals++;
        }
    }
    $refusals === 5 && !method_exists($key, 'signEscrowRetirement') && !method_exists($key, 'decryptFields') && !method_exists($key, 'openEscrow')
        ? ok('an ObjectionKey reads no field and signs no retirement: getFields(), readArchive(), setEscrowFields(), getEscrowFieldsAsUser() and sealEscrowToKeeper() refuse its type')
        : ko('an ObjectionKey is taken where a session is', "{$refusals} type refusals of 5");
    try {
        serialize($key);
        ko('an ObjectionKey was serialized');
    } catch (RuntimeException) {
        ok('an ObjectionKey refuses to be serialized');
    }
    array_keys($key->__debugInfo()) === ['userId', 'archiveId', 'locked']
        ? ok('its debug output names the account and the archive, nothing of the key')
        : ko('its debug output shows more than it should', json_encode(array_keys($key->__debugInfo())));
    $key->lock();
    try {
        $key->signEscrowObjection('LIT-OE');
        ko('a locked ObjectionKey still signs');
    } catch (RuntimeException) {
        ok('once locked, the key signs nothing');
    }
} catch (Throwable $e) {
    ko('the type of the objection key could not be checked', get_class($e) . ': ' . $e->getMessage());
}

$closed = static fn (string $class): bool => (new ReflectionMethod($class, '__construct'))->isPrivate();
$closed(\Pierroons\SelfDataGuard\Vault\UnlockedArchive::class) && class_exists(\Pierroons\SelfDataGuard\Vault\ObjectionKey::class)
    && $closed(\Pierroons\SelfDataGuard\Vault\ObjectionKey::class)
    ? ok('UnlockedArchive and ObjectionKey are built by the façade alone: both constructors are private')
    : ko('a constructor of UnlockedArchive or ObjectionKey is open to the integrator');
@unlink($oLog);
@unlink($oPath);

// -----------------------------------------------------------------------------

section('The holder pins the escrow of an archive to the keeper, from an old secret: sealed by the operator\'s pass, it was opposable to no one');

const PIA_PWD = 'motdepasse-pia-01';

$pPath     = sys_get_temp_dir() . '/sdg-keeper-pin-' . bin2hex(random_bytes(4)) . '.sqlite';
$pLog      = sys_get_temp_dir() . '/sdg-keeper-pin-' . bin2hex(random_bytes(4)) . '.log';
$pKeeper   = new BenchKeeper(delay: 3600);
$pDb       = new SqliteAdapter("sqlite:{$pPath}");
benchAdminRecorded($pDb, $admin['publicKey']);
$pPlain    = new SelfDataGuard($pDb, $blindKey, pepper: benchPepper(), forms: \Pierroons\SelfDataGuard\Vault\PepperForms::LayeredOnly, throttle: new \Pierroons\SelfDataGuard\Throttle\NoThrottle());
$pia       = $pPlain->register('pia', PIA_PWD);
$pPlain->setEscrowFields($pia, $admin['publicKey'], ['contact' => 'pia-secours@example.org']);
$piaId     = $pia->escrowId();
$pia->lock();
$pTaken    = $pPlain->reEnroll($pPlain->generationOf('pia'), 'motdepasse-de-qui-a-pris-pia');
$pArchive  = $pTaken['archiveId'];
$pTaken['unlocked']->lock();
$pCeremony = benchCeremony($pDb, logPath: $pLog, keeper: $pKeeper);
$pCeremony->sealToKeeper('pia');
$pDg       = new SelfDataGuard($pDb, $blindKey, keeper: $pKeeper, pepper: benchPepper(), forms: \Pierroons\SelfDataGuard\Vault\PepperForms::LayeredOnly, throttle: new \Pierroons\SelfDataGuard\Throttle\NoThrottle());
$pPdo      = new PDO("sqlite:{$pPath}");
$pRead     = static function (string $case) use ($pCeremony, $pArchive, $admin): array|string {
    try {
        return $pCeremony->readArchiveEscrow('pia', $pArchive, $case, $admin['sealedSecret'], ADMIN_PASS, $admin['publicKey'], BENCH_ESCROW_FIELDS);
    } catch (EscrowAnnouncedException) {
        return 'announced';
    } catch (EscrowKeeperException) {
        return 'refused';
    } catch (Throwable $e) {
        return get_class($e);
    }
};
$pDue      = static function (string $case) use ($pKeeper, $piaId): void {
    $pKeeper->dueNow(bin2hex($piaId), $case);
};
$pBox      = static fn (): string => $pDb->loadArchive('pia', $pArchive)->escrow->wrapAdmin;
$pPin      = static fn (string $secret, string $adminKey) => $pDg->pinArchiveEscrow('pia', $pArchive, Lock::Password, $secret, $adminKey);

try {
    $key  = $pDg->openForObjection('pia', Lock::Password, PIA_PWD, $pArchive);
    $view = $pDg->escrowReads($key);
    !$view['established'] && $view['reason'] === 'not-pinned' && $view['reseal']
        ? ok('sealed by the operator\'s pass, the escrow of the archive reads "not-pinned", and reseal says the pin has something to do')
        : ko('the escrow of an archive sealed by the pass was not reported as such', json_encode($view));
    $pRead('LIT-P1');
    try {
        $pDg->objectToEscrowRead($key, 'LIT-P1');
        ko('an objection reached a read announced under the escrowId the pass drew');
    } catch (EscrowKeeperException) {
        ok('before the pin, a read of the archive is held under the escrowId the pass drew: the objection reaches nothing');
    }
    $key->lock();
} catch (Throwable $e) {
    ko('the escrow of the archive could not be looked at before the pin', get_class($e) . ': ' . $e->getMessage());
}

$adminSetting = (string) $pPdo->query("SELECT value FROM selfdataguard_settings WHERE name = 'selfdataguard.escrow-admin'")->fetchColumn();
$other        = SelfDataGuard::generateAdminRecoveryKey('une-autre-cle-admin-tres-longue-2026')['publicKey'];
$pPdo->exec("DELETE FROM selfdataguard_settings WHERE name = 'selfdataguard.escrow-admin'");
foreach ([
    'a database that recorded no administrator key: the key given is not recorded' => [static fn () => $pPin(PIA_PWD, $other), \Pierroons\SelfDataGuard\Escrow\EscrowAdminException::class],
    'another administrator key than the recorded one'                              => [static fn () => $pPin(PIA_PWD, $other), \Pierroons\SelfDataGuard\Escrow\EscrowAdminException::class],
    'a wrong old password'                                                         => [static fn () => $pPin('mauvais-mot-de-passe-pia', $admin['publicKey']), \Pierroons\SelfDataGuard\Vault\WrongSecretException::class],
] as $label => [$call, $class]) {
    $boxBefore = $pBox();
    try {
        $call();
        ko("{$label}: the pin went through");
    } catch (Throwable $e) {
        $recorded = $pPdo->query("SELECT value FROM selfdataguard_settings WHERE name = 'selfdataguard.escrow-admin'")->fetchColumn();
        $e instanceof $class && $pBox() === $boxBefore && ($recorded === false || $recorded === $adminSetting)
            ? ok("{$label}: refused (" . (new ReflectionClass($e))->getShortName() . '), the box of the archive and the recorded key as before')
            : ko($label, get_class($e) . ': ' . $e->getMessage() . ($recorded === false || $recorded === $adminSetting ? '' : '; the key given was recorded'));
    }
    if ((int) $pPdo->query("SELECT COUNT(*) FROM selfdataguard_settings WHERE name = 'selfdataguard.escrow-admin'")->fetchColumn() === 0) {
        $pPdo->prepare("INSERT INTO selfdataguard_settings (name, value) VALUES ('selfdataguard.escrow-admin', :v)")->execute([':v' => $adminSetting]);
    }
}

try {
    $once  = $pPin(PIA_PWD, $admin['publicKey']);
    $twice = $pPin(PIA_PWD, $admin['publicKey']);
    $once && !$twice
        ? ok('pinArchiveEscrow() seals the escrow of the archive under its objection key, from the old password alone; a second call has nothing to do')
        : ko('the pin did not go through once, then stop', json_encode([$once, $twice]));
    $pDb->loadArchive('pia', $pArchive)?->escrow?->adminKey === AdminKey::fingerprint($admin['publicKey'])
        ? ok('the pinned escrow of the archive carries the label of the administrator key')
        : ko('the pin lost the label of the administrator key');
    $key  = $pDg->openForObjection('pia', Lock::Password, PIA_PWD, $pArchive);
    $view = $pDg->escrowReads($key);
    $view['established'] && $view['pinned'] && !$view['reseal']
        ? ok('after the pin, the view of the archive is established on the keeper it pins')
        : ko('the view of the pinned archive is not established', json_encode($view));
    $pRead('LIT-P2');
    $pDg->objectToEscrowRead($key, 'LIT-P2');
    $key->lock();
    $pDue('LIT-P2');
    $pRead('LIT-P2') === 'refused'
        ? ok('a read announced after the pin is opposable: the objection is recorded, and once due the read is refused')
        : ko('the read of the pinned archive went through over the objection');
    $pRead('LIT-P3');
    $pDue('LIT-P3');
    $pRead('LIT-P3') === ['contact' => 'pia-secours@example.org']
        ? ok('without an objection, a read once due opens the same field: the pin kept the escrow key and the fields')
        : ko('after the pin, the read once due did not open the field');
} catch (Throwable $e) {
    ko('the holder could not pin the escrow of the archive', get_class($e) . ': ' . $e->getMessage());
}
@unlink($pLog);
@unlink($pPath);

// -----------------------------------------------------------------------------

section('A database that recorded a keeper refuses a façade without it, or with another');

foreach (['no keeper' => null, 'NoKeeper' => new NoKeeper(), 'another keeper' => new BenchKeeper()] as $label => $other) {
    try {
        new SelfDataGuard($storage, $blindKey, keeper: $other, pepper: benchPepper(), forms: \Pierroons\SelfDataGuard\Vault\PepperForms::LayeredOnly, throttle: new \Pierroons\SelfDataGuard\Throttle\NoThrottle());
        ko("a façade with {$label} opened a database that recorded a keeper");
    } catch (InvalidArgumentException $e) {
        str_contains($e->getMessage(), KeeperSeal::fingerprint($keeper->publicKeys()))
            ? ok("{$label}: refused, naming the keeper the database recorded")
            : ko("{$label}: refused without naming the recorded keeper", $e->getMessage());
    }
}

// -----------------------------------------------------------------------------

section('An escrow sealed before the keeper is sealed to it from the holder\'s session');

$plainDb = new SqliteAdapter('sqlite::memory:');
benchAdminRecorded($plainDb, $admin['publicKey']);
$before0 = new SelfDataGuard($plainDb, $blindKey, pepper: benchPepper(), forms: \Pierroons\SelfDataGuard\Vault\PepperForms::LayeredOnly, throttle: new \Pierroons\SelfDataGuard\Throttle\NoThrottle());
$dave = $before0->register('dave', 'motdepasse-dave-01');
$before0->setEscrowFields($dave, $admin['publicKey'], ['contact' => 'dave-secours@example.org']);
$withKeeper = new SelfDataGuard($plainDb, $blindKey, keeper: $keeper, pepper: benchPepper(), forms: \Pierroons\SelfDataGuard\Vault\PepperForms::LayeredOnly, throttle: new \Pierroons\SelfDataGuard\Throttle\NoThrottle());
$reads = $withKeeper->escrowReads($dave);
!$reads['established'] && $reads['reason'] === 'not-keeper-sealed' && $reads['reseal']
    ? ok('before: "not established — not-keeper-sealed", and reseal asked')
    : ko('an escrow sealed to the administrator alone was not reported as such', json_encode($reads));
$emma = $before0->register('emma', 'motdepasse-emma-01');
$before0->setEscrowFields($emma, $admin['publicKey'], ['contact' => 'emma-secours@example.org']);
$passLog = sys_get_temp_dir() . '/sdg-keeper-pass-' . bin2hex(random_bytes(4)) . '.log';
try {
    benchCeremony($plainDb, logPath: $passLog, keeper: new BenchKeeper())->sealToKeeper('emma');
    ko('a ceremony given another keeper than the database recorded sealed to it');
} catch (InvalidArgumentException $e) {
    $last = logEntries($passLog);
    !EscrowVault::isKeeperSealed($plainDb->loadEscrow('emma')) && (end($last)['event']['action'] ?? null) === 'seal-to-keeper-failed'
        ? ok('the pass with another keeper than the database recorded: refused before any write, and logged')
        : ko('the pass was refused, but sealed something or logged nothing');
}
benchCeremony($plainDb, logPath: $passLog, keeper: $keeper)->sealToKeeper('dave');
$reads = $withKeeper->escrowReads($dave);
!$reads['established'] && $reads['reason'] === 'not-pinned' && $reads['reseal'] && !$reads['pinned']
    ? ok('wrapped by the operator\'s pass: "not established — not-pinned", reseal asked — the escrowId in clear is not trusted')
    : ko('an escrow the pass wrapped reads as established', json_encode($reads));
@unlink($passLog);
$freshDb = new SqliteAdapter('sqlite::memory:');
benchAdminRecorded($freshDb, $admin['publicKey']);
$noKeeperYet = new SelfDataGuard($freshDb, $blindKey, pepper: benchPepper(), forms: \Pierroons\SelfDataGuard\Vault\PepperForms::LayeredOnly, throttle: new \Pierroons\SelfDataGuard\Throttle\NoThrottle());
$finn = $noKeeperYet->register('finn', 'motdepasse-finn-01');
$noKeeperYet->setEscrowFields($finn, $admin['publicKey'], ['contact' => 'finn-secours@example.org']);
benchCeremony($freshDb, keeper: $keeper)->sealToKeeper('finn');
EscrowVault::isKeeperSealed($freshDb->loadEscrow('finn')) && $freshDb->loadEscrow('finn')->adminKey === AdminKey::fingerprint($admin['publicKey'])
    ? ok('the operator\'s pass seals the escrow to the keeper and keeps its label: the box inside is sealed to the same key')
    : ko('the operator\'s pass lost the label of the escrow');
try {
    new SelfDataGuard($freshDb, $blindKey, pepper: benchPepper(), forms: \Pierroons\SelfDataGuard\Vault\PepperForms::LayeredOnly, throttle: new \Pierroons\SelfDataGuard\Throttle\NoThrottle());
    ko('the pass did not record its keeper: a façade without it opened the database, and its next deposit would undo the pass');
} catch (InvalidArgumentException) {
    ok('the pass records its keeper on a database that recorded none: a façade without it is refused after');
}
$wrapped = $plainDb->loadEscrow('dave');
$foreignId = KeeperSeal::newEscrowId();
$plainDb->replaceEscrow($before0->generationOf('dave'), new EscrowRecord(
    'dave', $wrapped->wrapUser, 'k1:' . bin2hex($foreignId) . ':' . KeeperSeal::outerOf($wrapped->wrapAdmin),
    $wrapped->createdAt, new DateTimeImmutable(), $wrapped->revision, $wrapped->adminKey
));
$withKeeper->sealEscrowToKeeper($dave, $admin['publicKey'])
    && EscrowVault::isKeeperSealed($plainDb->loadEscrow('dave'))
    && !$withKeeper->sealEscrowToKeeper($dave, $admin['publicKey'])
    ? ok('sealEscrowToKeeper() seals it once, then has nothing to do')
    : ko('sealEscrowToKeeper() did not seal the escrow to the keeper, or sealed it twice');
$pinned = $dave->openEscrow($plainDb->loadEscrow('dave'));
$pinnedId = (string) $pinned->escrowId;
$pinned->lock();
!hash_equals($pinnedId, $foreignId) && hash_equals($pinnedId, (string) KeeperSeal::escrowIdOf($plainDb->loadEscrow('dave')->wrapAdmin))
    ? ok('the escrowId of the pinned escrow is computed from its objection key: the prefix rewritten before the pinning is not taken')
    : ko('the pinning took the escrowId from the prefix in clear');
$withKeeper->getEscrowFieldsAsUser($dave) === ['contact' => 'dave-secours@example.org']
    ? ok('its fields come through')
    : ko('sealing to the keeper lost the escrow fields');

// -----------------------------------------------------------------------------

section('rebindEscrowAdmin() under a keeper seals to the keeper, never to the administrator alone');

$gina = $dg->register('gina', 'motdepasse-gina-01');
$dg->setEscrowFields($gina, $admin['publicKey'], ['contact' => 'gina-secours@example.org']);
$ginaRecord = $storage->loadEscrow('gina');
$storage->replaceEscrow($dg->generationOf('gina'), new EscrowRecord(
    'gina', $ginaRecord->wrapUser, random_bytes(80), $ginaRecord->createdAt, new DateTimeImmutable(), $ginaRecord->revision, $ginaRecord->adminKey
));
$dg->rebindEscrowAdmin($gina, $admin['publicKey']);
$rebound = $storage->loadEscrow('gina');
EscrowVault::isKeeperSealed($rebound) && $dg->getEscrowFieldsAsUser($gina) === ['contact' => 'gina-secours@example.org']
    ? ok('a wrap_admin written over the keeper\'s box is re-sealed to the keeper, not to the administrator alone')
    : ko('rebindEscrowAdmin() sealed the escrow to the administrator alone under a keeper');

// -----------------------------------------------------------------------------

section('A keeper that does not answer leaves the vaults open, and takes no deposit');

$remote = new class extends BenchKeeper {
    public bool $keysDown = false;
    public function publicKeys(): array
    {
        if ($this->keysDown) {
            throw new RuntimeException('The keeper service does not answer');
        }
        return parent::publicKeys();
    }
};
$remoteDb = new SqliteAdapter('sqlite::memory:');
benchAdminRecorded($remoteDb, $admin['publicKey']);
$hana = (new SelfDataGuard($remoteDb, $blindKey, keeper: $remote, pepper: benchPepper(), forms: \Pierroons\SelfDataGuard\Vault\PepperForms::LayeredOnly, throttle: new \Pierroons\SelfDataGuard\Throttle\NoThrottle()))->register('hana', 'motdepasse-hana-01');
(new SelfDataGuard($remoteDb, $blindKey, keeper: $remote, pepper: benchPepper(), forms: \Pierroons\SelfDataGuard\Vault\PepperForms::LayeredOnly, throttle: new \Pierroons\SelfDataGuard\Throttle\NoThrottle()))->setEscrowFields($hana, $admin['publicKey'], ['contact' => 'hana-secours@example.org']);
$remote->keysDown = true;
try {
    $downDg = new SelfDataGuard($remoteDb, $blindKey, keeper: $remote, pepper: benchPepper(), forms: \Pierroons\SelfDataGuard\Vault\PepperForms::LayeredOnly, throttle: new \Pierroons\SelfDataGuard\Throttle\NoThrottle());
    $hanaAgain = $downDg->loginWithPassword('hana', 'motdepasse-hana-01');
    ok('the façade opens, and the holder logs in, while the keeper does not answer');
    $reads = $downDg->escrowReads($hanaAgain);
    !$reads['established'] && $reads['reason'] === 'keeper-unreachable'
        ? ok('escrowReads(): not established — keeper-unreachable')
        : ko('a silent keeper read as no read', json_encode($reads));
    $before = $remoteDb->loadEscrow('hana');
    try {
        $downDg->setEscrowFields($hanaAgain, $admin['publicKey'], ['contact' => 'autre@example.org']);
        ko('a deposit went through while the keeper gave no public keys');
    } catch (EscrowKeeperException $e) {
        $e->reason === 'keeper-unreachable' && $remoteDb->loadEscrow('hana')->revision === $before->revision
            ? ok('a deposit is refused, keeper-unreachable — never sealed to the administrator alone')
            : ko('refused, but not as keeper-unreachable, or the escrow moved', $e->reason);
    }
} catch (Throwable $e) {
    ko('a façade did not open while the keeper was down', $e->getMessage());
}
$remote->keysDown = false;
$otherRemote = new class extends BenchKeeper {
    public bool $keysDown = true;
    public function publicKeys(): array
    {
        if ($this->keysDown) {
            throw new RuntimeException('The keeper service does not answer');
        }
        return parent::publicKeys();
    }
};
$lateDg = new SelfDataGuard($remoteDb, $blindKey, keeper: $otherRemote, pepper: benchPepper(), forms: \Pierroons\SelfDataGuard\Vault\PepperForms::LayeredOnly, throttle: new \Pierroons\SelfDataGuard\Throttle\NoThrottle());
$hanaLate = $lateDg->loginWithPassword('hana', 'motdepasse-hana-01');
$otherRemote->keysDown = false;
try {
    $reads = $lateDg->escrowReads($hanaLate);
    !$reads['established'] && $reads['reason'] === 'keeper-mismatch'
        ? ok('a keeper whose keys came after the façade, not the one the database recorded: "keeper-mismatch", a reason — not an exception')
        : ko('another keeper than the database recorded answered for the holder', json_encode($reads));
} catch (Throwable $e) {
    ko('escrowReads() threw on a keeper the database did not record', get_class($e));
}

// -----------------------------------------------------------------------------

section('What the holder sees under a keeper that changed, and an objection to a keeper that does not answer');

$keeperA = new BenchKeeper(delay: 3600);
$keeperB = new BenchKeeper(delay: 3600);
$changeDb = new SqliteAdapter('sqlite::memory:');
benchAdminRecorded($changeDb, $admin['publicKey']);
$dgA  = new SelfDataGuard($changeDb, $blindKey, keeper: $keeperA, pepper: benchPepper(), forms: \Pierroons\SelfDataGuard\Vault\PepperForms::LayeredOnly, throttle: new \Pierroons\SelfDataGuard\Throttle\NoThrottle());
$ivan = $dgA->register('ivan', 'motdepasse-ivan-01');
$dgA->setEscrowFields($ivan, $admin['publicKey'], ['contact' => 'ivan-secours@example.org']);
$changeLog = sys_get_temp_dir() . '/sdg-keeper-change-' . bin2hex(random_bytes(4)) . '.log';
try {
    benchCeremony($changeDb, logPath: $changeLog, keeper: $keeperA)->readEscrow('ivan', 'LIT-I1', $admin['sealedSecret'], ADMIN_PASS, $admin['publicKey'], BENCH_ESCROW_FIELDS);
} catch (EscrowAnnouncedException) {
}
$keeperA->down = true;
try {
    $dgA->objectToEscrowRead($ivan, 'LIT-I1');
    ko('an objection to a keeper that does not answer went through');
} catch (EscrowKeeperException $e) {
    $e->reason === 'keeper-unreachable'
        ? ok('an objection to a keeper that does not answer: EscrowKeeperException, keeper-unreachable — not a bare error')
        : ko('an objection to a silent keeper refused, but not as keeper-unreachable', $e->reason);
} catch (Throwable $e) {
    ko('an objection to a silent keeper raised a bare error', get_class($e));
}
$keeperA->down = false;
$deafKeeper = new class (3600) extends BenchKeeper {
    public function object(string $escrowId, string $caseRef, string $token): void
    {
        throw new RuntimeException('The keeper lost the objection');
    }
};
$deafDb = new SqliteAdapter('sqlite::memory:');
benchAdminRecorded($deafDb, $admin['publicKey']);
$deafDg = new SelfDataGuard($deafDb, $blindKey, keeper: $deafKeeper, pepper: benchPepper(), forms: \Pierroons\SelfDataGuard\Vault\PepperForms::LayeredOnly, throttle: new \Pierroons\SelfDataGuard\Throttle\NoThrottle());
$ines   = $deafDg->register('ines', 'motdepasse-ines-01');
$deafDg->setEscrowFields($ines, $admin['publicKey'], ['contact' => 'ines@example.org']);
try {
    benchCeremony($deafDb, keeper: $deafKeeper)->readEscrow('ines', 'LIT-N1', $admin['sealedSecret'], ADMIN_PASS, $admin['publicKey'], BENCH_ESCROW_FIELDS);
} catch (EscrowAnnouncedException) {
}
foreach (['LIT-N1' => 'a keeper that holds the read announced and does not record the objection', 'LIT-N2' => 'an objection to a case no keeper holds announced'] as $case => $what) {
    try {
        $deafDg->objectToEscrowRead($ines, $case);
        ko("{$what}: the objection went through");
    } catch (EscrowKeeperException $e) {
        $e->reason === 'keeper-failed'
            ? ok("{$what}: EscrowKeeperException, keeper-failed")
            : ko("{$what}: refused, but not as keeper-failed", $e->reason);
    } catch (Throwable $e) {
        ko("{$what}: a bare error", get_class($e));
    }
}
$changeDb->replaceSetting(SelfDataGuard::SETTING_KEEPER, KeeperSeal::fingerprint($keeperA->publicKeys()), KeeperSeal::fingerprint($keeperB->publicKeys()));
$reads = (new SelfDataGuard($changeDb, $blindKey, keeper: $keeperB, pepper: benchPepper(), forms: \Pierroons\SelfDataGuard\Vault\PepperForms::LayeredOnly, throttle: new \Pierroons\SelfDataGuard\Throttle\NoThrottle()))->escrowReads($ivan);
!$reads['established'] && $reads['reason'] === 'keeper-changed' && $reads['reseal']
    && $reads['keeper'] === KeeperSeal::fingerprint($keeperA->publicKeys())
    ? ok('the deposit named another keeper than the façade\'s: "keeper-changed", the pinned keeper named, reseal asked')
    : ko('a keeper other than the one the deposit pinned answered for it', json_encode($reads));
$reads = (new SelfDataGuard($changeDb, $blindKey, keeper: $keeperB, formerKeepers: [$keeperA], pepper: benchPepper(), forms: \Pierroons\SelfDataGuard\Vault\PepperForms::LayeredOnly, throttle: new \Pierroons\SelfDataGuard\Throttle\NoThrottle()))->escrowReads($ivan);
$reads['established'] && $reads['reseal'] && in_array('LIT-I1', array_column($reads['pending'], 'case'), true)
    ? ok('a former keeper given to the façade, the database not recording it — changed by hand —, is asked all the same: what it holds stays in view')
    : ko('a former keeper the façade was given is ignored when the database does not record it', json_encode($reads));
@unlink($changeLog);

// -----------------------------------------------------------------------------

section('A keeper the deployment replaced: the holder sees and objects to what it holds, retires the escrow there, and the ceremony reads its archives');

$oldKeeper = new BenchKeeper(delay: 3600);
$newKeeper = new BenchKeeper(delay: 3600);
$swapDb = new SqliteAdapter('sqlite::memory:');
benchAdminRecorded($swapDb, $admin['publicKey']);
$dgOld  = new SelfDataGuard($swapDb, $blindKey, keeper: $oldKeeper, pepper: benchPepper(), forms: \Pierroons\SelfDataGuard\Vault\PepperForms::LayeredOnly, throttle: new \Pierroons\SelfDataGuard\Throttle\NoThrottle());
$kim = $dgOld->register('kim', 'motdepasse-kim-01');
$dgOld->setEscrowFields($kim, $admin['publicKey'], ['contact' => 'kim@example.org']);
$max = $dgOld->register('max', 'motdepasse-max-01');
$dgOld->setEscrowFields($max, $admin['publicKey'], ['contact' => 'max@example.org']);
$lea = $dgOld->register('lea', 'motdepasse-lea-01');
$dgOld->setEscrowFields($lea, $admin['publicKey'], ['contact' => 'lea@example.org']);
$leaL3 = $dgOld->reEnroll($dgOld->generationOf('lea'), 'motdepasse-lea-02');
try {
    SelfDataGuard::changeKeeper($swapDb, $newKeeper, $oldKeeper);
    ko('changeKeeper() took a keeper the database did not record as the one it replaces');
} catch (InvalidArgumentException) {
    $swapDb->loadSetting(SelfDataGuard::SETTING_FORMER_KEEPERS) === null
        ? ok('changeKeeper() refuses to replace a keeper the database did not record, and records nothing')
        : ko('changeKeeper() took a keeper the database did not record: it wrote the record of former keepers');
}
SelfDataGuard::changeKeeper($swapDb, $oldKeeper, $newKeeper);
$swapLog = sys_get_temp_dir() . '/sdg-keeper-swap-' . bin2hex(random_bytes(4)) . '.log';
try {
    benchCeremony($swapDb, logPath: $swapLog, keeper: $newKeeper)->readArchiveEscrow('lea', $leaL3['archiveId'], 'LIT-A1', $admin['sealedSecret'], ADMIN_PASS, $admin['publicKey'], BENCH_ESCROW_FIELDS);
    ko('an archive sealed to the replaced keeper read through the new one');
} catch (EscrowKeeperException) {
    ok('without the replaced keeper, an archive sealed to it does not read');
}
$bothCeremony = benchCeremony($swapDb, logPath: $swapLog, keeper: $newKeeper, formerKeepers: [$oldKeeper]);
$leaEscrowId = (string) KeeperSeal::escrowIdOf($swapDb->loadArchive('lea', $leaL3['archiveId'])->escrow->wrapAdmin);
try {
    $bothCeremony->readArchiveEscrow('lea', $leaL3['archiveId'], 'LIT-A1', $admin['sealedSecret'], ADMIN_PASS, $admin['publicKey'], BENCH_ESCROW_FIELDS);
} catch (EscrowAnnouncedException) {
    $oldKeeper->dueNow(bin2hex($leaEscrowId), 'LIT-A1');
} catch (Throwable) {
}
try {
    ($bothCeremony->readArchiveEscrow('lea', $leaL3['archiveId'], 'LIT-A1', $admin['sealedSecret'], ADMIN_PASS, $admin['publicKey'], BENCH_ESCROW_FIELDS)['contact'] ?? null) === 'lea@example.org'
        ? ok('given the replaced keeper the database recorded, the ceremony reads an archive sealed to it — the façades stay up')
        : ko('the archive did not read through the replaced keeper');
} catch (Throwable $e) {
    ko('the ceremony given the replaced keeper did not read its archive', $e->getMessage());
}
try {
    benchCeremony($swapDb, logPath: $swapLog, keeper: $newKeeper, formerKeepers: [new BenchKeeper()])
        ->readArchiveEscrow('lea', $leaL3['archiveId'], 'LIT-A2', $admin['sealedSecret'], ADMIN_PASS, $admin['publicKey'], BENCH_ESCROW_FIELDS);
    ko('a former keeper the database never recorded was taken');
} catch (EscrowKeeperException $e) {
    $e->reason === 'keeper-mismatch'
        ? ok('a former keeper the database never recorded: refused, keeper-mismatch')
        : ko('a former keeper the database never recorded was refused, but not as keeper-mismatch', $e->reason);
}
$kimEscrowId = (string) KeeperSeal::escrowIdOf($swapDb->loadEscrow('kim')->wrapAdmin);
$kimOldBox   = KeeperSeal::outerOf($swapDb->loadEscrow('kim')->wrapAdmin);
try {
    $bothCeremony->readEscrow('kim', 'LIT-K', $admin['sealedSecret'], ADMIN_PASS, $admin['publicKey'], BENCH_ESCROW_FIELDS);
} catch (EscrowAnnouncedException) {
}
$dgNew = new SelfDataGuard($swapDb, $blindKey, keeper: $newKeeper, formerKeepers: [$oldKeeper], pepper: benchPepper(), forms: \Pierroons\SelfDataGuard\Vault\PepperForms::LayeredOnly, throttle: new \Pierroons\SelfDataGuard\Throttle\NoThrottle());
$reads = $dgNew->escrowReads($kim);
$reads['established'] && $reads['reseal'] && $reads['keeper'] === KeeperSeal::fingerprint($oldKeeper->publicKeys())
    && in_array('LIT-K', array_column($reads['pending'], 'case'), true)
    ? ok('before the re-sealing, the holder sees what the replaced keeper holds announced, named by its fingerprint')
    : ko('the read announced at the replaced keeper is not shown to the holder', json_encode($reads));
try {
    $dgNew->objectToEscrowRead($kim, 'LIT-K');
    $oldKeeper->objectedTo(bin2hex($kimEscrowId), 'LIT-K')
        ? ok('the holder objects at the replaced keeper, which holds the announcement')
        : ko('the objection did not reach the replaced keeper');
} catch (Throwable $e) {
    ko('the holder cannot object at the replaced keeper', $e->getMessage());
}
$dgNew->sealEscrowToKeeper($kim, $admin['publicKey']);
$kimNow = $swapDb->loadEscrow('kim');
isset($oldKeeper->retired[bin2hex($kimEscrowId)]) && hash_equals((string) KeeperSeal::escrowIdOf($kimNow->wrapAdmin), $kimEscrowId)
    ? ok('the re-sealing retires the escrow at the replaced keeper first, and keeps its escrowId')
    : ko('the re-sealing did not retire the escrow at the replaced keeper');
try {
    $oldKeeper->announce($kimEscrowId, $kimOldBox, 'kim', 'LIT-K2', 0, 'h');
    ko('the replaced keeper still announces a read of an escrow retired there');
} catch (RuntimeException) {
    ok('the replaced keeper refuses any read of an escrow retired there, from the box of before');
}
$oldKeeper->down = true;
try {
    $dgNew->sealEscrowToKeeper($max, $admin['publicKey']);
    ko('an escrow was re-sealed while the replaced keeper did not take its retirement');
} catch (EscrowKeeperException $e) {
    $e->reason === 'keeper-failed' && EscrowVault::isKeeperSealed($swapDb->loadEscrow('max'))
        && $dgNew->escrowReads($max)['keeper'] !== KeeperSeal::fingerprint($newKeeper->publicKeys())
        ? ok('a replaced keeper that does not take the retirement: nothing is re-sealed, keeper-failed')
        : ko('refused, but not as expected', $e->reason);
}
$oldKeeper->down = false;
@unlink($swapLog);

// -----------------------------------------------------------------------------

section('The retirement names its keeper, every former keeper takes it at each deposit, and the holder\'s view follows the escrowId the master key computes');

$printOf = static fn (BenchKeeper $k): string => KeeperSeal::fingerprint($k->publicKeys());
$rowOf   = static fn (PDO $pdo, string $user): string|false => $pdo->query(
    'SELECT wrap_user FROM selfdataguard_escrow WHERE user_id = ' . $pdo->quote($user)
)->fetchColumn();
$kA = new BenchKeeper(delay: 3600);
$kB = new BenchKeeper(delay: 3600);
$retDb = new SqliteAdapter('sqlite::memory:');
benchAdminRecorded($retDb, $admin['publicKey']);
$dgRA  = new SelfDataGuard($retDb, $blindKey, keeper: $kA, pepper: benchPepper(), forms: \Pierroons\SelfDataGuard\Vault\PepperForms::LayeredOnly, throttle: new \Pierroons\SelfDataGuard\Throttle\NoThrottle());
$nora  = $dgRA->register('nora', 'motdepasse-nora-01');
$dgRA->setEscrowFields($nora, $admin['publicKey'], ['contact' => 'nora@example.org']);
$noraHex = bin2hex($nora->escrowId());
try {
    SelfDataGuard::changeKeeper($retDb, $kA, $kA);
    ko('changeKeeper() replaced a keeper by itself');
} catch (InvalidArgumentException) {
    $retDb->loadSetting(SelfDataGuard::SETTING_FORMER_KEEPERS) === null
        ? ok('changeKeeper(k, k): refused, nothing recorded — the keeper would be retired from its own escrows')
        : ko('changeKeeper(k, k) was refused, but recorded the keeper as former');
}
SelfDataGuard::changeKeeper($retDb, $kA, $kB);
try {
    SelfDataGuard::changeKeeper($retDb, $kB, $kA);
    ko('changeKeeper() took back a keeper the database recorded as former');
} catch (InvalidArgumentException) {
    $retDb->loadSetting(SelfDataGuard::SETTING_KEEPER) === $printOf($kB)
        ? ok('A → B → A: refused — the escrows retired from A would no longer read anywhere')
        : ko('A → B → A was refused, but the database changed its keeper');
}
$dgRB = new SelfDataGuard($retDb, $blindKey, keeper: $kB, pepper: benchPepper(), forms: \Pierroons\SelfDataGuard\Vault\PepperForms::LayeredOnly, throttle: new \Pierroons\SelfDataGuard\Throttle\NoThrottle());
$noraBefore = $retDb->loadEscrow('nora')->wrapAdmin;
try {
    $dgRB->setEscrowFields($nora, $admin['publicKey'], ['contact' => 'nora-2@example.org']);
    ko('a deposit went through without the former keeper the database recorded');
} catch (EscrowKeeperException $e) {
    $e->reason === 'keeper-mismatch' && $retDb->loadEscrow('nora')->wrapAdmin === $noraBefore && !isset($kA->retired[$noraHex])
        ? ok('a former keeper the database recorded and the façade was not given: the deposit is refused, keeper-mismatch, nothing written')
        : ko('a deposit without the recorded former keeper was refused, but not as expected', $e->reason);
}
$k1 = new BenchKeeper();
$k2 = new BenchKeeper();
$k3 = new BenchKeeper();
$twoDb = new SqliteAdapter('sqlite::memory:');
benchAdminRecorded($twoDb, $admin['publicKey']);
$dg1   = new SelfDataGuard($twoDb, $blindKey, keeper: $k1, pepper: benchPepper(), forms: \Pierroons\SelfDataGuard\Vault\PepperForms::LayeredOnly, throttle: new \Pierroons\SelfDataGuard\Throttle\NoThrottle());
$rita  = $dg1->register('rita', 'motdepasse-rita-01');
$dg1->setEscrowFields($rita, $admin['publicKey'], ['contact' => 'rita@example.org']);
SelfDataGuard::changeKeeper($twoDb, $k1, $k2);
SelfDataGuard::changeKeeper($twoDb, $k2, $k3);
try {
    (new SelfDataGuard($twoDb, $blindKey, keeper: $k3, formerKeepers: [$k1], pepper: benchPepper(), forms: \Pierroons\SelfDataGuard\Vault\PepperForms::LayeredOnly, throttle: new \Pierroons\SelfDataGuard\Throttle\NoThrottle()))->setEscrowFields($rita, $admin['publicKey'], ['contact' => 'rita-2@example.org']);
    ko('a deposit went through with one of two former keepers missing');
} catch (EscrowKeeperException $e) {
    $e->reason === 'keeper-mismatch' && !isset($k1->retired[bin2hex($rita->escrowId())])
        ? ok('two former keepers recorded, one not given: the deposit is refused before any retirement — the one given still serves')
        : ko('one of two former keepers missing: the deposit was refused after retiring the escrow from the other', $e->reason);
}
$dgRAB = new SelfDataGuard($retDb, $blindKey, keeper: $kB, formerKeepers: [$kA], pepper: benchPepper(), forms: \Pierroons\SelfDataGuard\Vault\PepperForms::LayeredOnly, throttle: new \Pierroons\SelfDataGuard\Throttle\NoThrottle());
$retDb->freezeVault($dgRAB->generationOf('nora'), 'bench', new DateTimeImmutable());
try {
    $dgRAB->setEscrowFields($nora, $admin['publicKey'], ['contact' => 'nora-2@example.org']);
    ko('a frozen vault took a deposit');
} catch (VaultFrozenException) {
    !isset($kA->retired[$noraHex])
        ? ok('a frozen vault: the deposit is refused before any retirement — the escrow still reads at the former keeper')
        : ko('a frozen vault: the deposit was refused after the escrow was retired from the former keeper');
}
$retDb->unfreezeVault($dgRAB->generationOf('nora'));
$dgRAB->setEscrowFields($nora, $admin['publicKey'], ['contact' => 'nora-2@example.org']);
isset($kA->retired[$noraHex])
    ? ok('the deposit retires the escrow from the former keeper the database recorded')
    : ko('the deposit did not retire the escrow from the former keeper');
try {
    $kB->retire($nora->escrowId(), $nora->signEscrowRetirement($printOf($kA)));
    ko('a retirement signed for the former keeper, replayed at the new one, retired the escrow there');
} catch (RuntimeException) {
    ok('the retirement names the keeper it is for: the former keeper cannot replay it at the new one');
}
try {
    $dgRAB->setEscrowFields($nora, $admin['publicKey'], ['indice' => 'nora-3']);
    $dgRAB->escrowReads($nora)['established']
        ? ok('a deposit after the retirement: the former keeper takes it again, the deposit goes through, the view is established')
        : ko('the view is not established after a second deposit', json_encode($dgRAB->escrowReads($nora)));
} catch (Throwable $e) {
    ko('a second deposit was refused by a retirement taken again', $e->getMessage());
}
$noraFormer = (string) $retDb->loadSetting(SelfDataGuard::SETTING_FORMER_KEEPERS);
$retDb->replaceSetting(SelfDataGuard::SETTING_FORMER_KEEPERS, $noraFormer, json_encode([$printOf($kA), $printOf($kB)]));
try {
    (new SelfDataGuard($retDb, $blindKey, keeper: $kB, formerKeepers: [$kA, $kB], pepper: benchPepper(), forms: \Pierroons\SelfDataGuard\Vault\PepperForms::LayeredOnly, throttle: new \Pierroons\SelfDataGuard\Throttle\NoThrottle()))->setEscrowFields($nora, $admin['publicKey'], ['indice' => 'nora-4']);
    ko('a deposit went through with the façade\'s own keeper listed as former');
} catch (EscrowKeeperException $e) {
    $e->reason === 'keeper-mismatch' && !isset($kB->retired[$noraHex])
        ? ok('a record of former keepers that lists the façade\'s own: the deposit is refused, keeper-mismatch, nothing retired from it')
        : ko('a record listing the façade\'s own keeper was refused, but not as expected', $e->reason);
}
$retDb->replaceSetting(SelfDataGuard::SETTING_FORMER_KEEPERS, json_encode([$printOf($kA), $printOf($kB)]), $noraFormer);
try {
    (new SelfDataGuard($retDb, $blindKey, keeper: $kB, formerKeepers: [$kA, $kB], pepper: benchPepper(), forms: \Pierroons\SelfDataGuard\Vault\PepperForms::LayeredOnly, throttle: new \Pierroons\SelfDataGuard\Throttle\NoThrottle()))->setEscrowFields($nora, $admin['publicKey'], ['indice' => 'nora-5']);
    ko('a deposit went through with the façade given its own keeper as former');
} catch (EscrowKeeperException $e) {
    $e->reason === 'keeper-mismatch' && $retDb->loadSetting(SelfDataGuard::SETTING_FORMER_KEEPERS) === $noraFormer
        ? ok('the façade given its own keeper as former: refused before anything is written — the record of former keepers untouched')
        : ko('the façade given its own keeper as former wrote it into the record of former keepers before refusing', (string) $retDb->loadSetting(SelfDataGuard::SETTING_FORMER_KEEPERS));
}

$kA2 = new BenchKeeper(delay: 3600);
$kB2 = new BenchKeeper(delay: 3600);
$pdoV = new PDO('sqlite::memory:');
$viewDb = new SqliteAdapter($pdoV);
benchAdminRecorded($viewDb, $admin['publicKey']);
$dgVA = new SelfDataGuard($viewDb, $blindKey, keeper: $kA2, pepper: benchPepper(), forms: \Pierroons\SelfDataGuard\Vault\PepperForms::LayeredOnly, throttle: new \Pierroons\SelfDataGuard\Throttle\NoThrottle());
$olga = $dgVA->register('olga', OLGA_PWD);
$dgVA->setEscrowFields($olga, $admin['publicKey'], ['contact' => 'olga@example.org']);
$quinn = $dgVA->register('quinn', 'motdepasse-quinn-01');
$dgVA->setEscrowFields($quinn, $admin['publicKey'], ['contact' => 'quinn@example.org']);
try {
    benchCeremony($viewDb, keeper: $kA2)->readEscrow('quinn', 'LIT-Q1', $admin['sealedSecret'], ADMIN_PASS, $admin['publicKey'], BENCH_ESCROW_FIELDS);
} catch (EscrowAnnouncedException) {
}
SelfDataGuard::changeKeeper($viewDb, $kA2, $kB2);
$dgVAB = new SelfDataGuard($viewDb, $blindKey, keeper: $kB2, formerKeepers: [$kA2], pepper: benchPepper(), forms: \Pierroons\SelfDataGuard\Vault\PepperForms::LayeredOnly, throttle: new \Pierroons\SelfDataGuard\Throttle\NoThrottle());
$kA2->retire($olga->escrowId(), $olga->signEscrowRetirement($printOf($kA2)));
$reads = $dgVAB->escrowReads($olga);
!$reads['established'] && $reads['reason'] === 'retired' && $reads['reseal']
    ? ok('an escrow retired at the keeper its row pins, the deposit after not written: "retired", reseal asked — not "established"')
    : ko('an escrow retired at the keeper its row pins shows as readable', json_encode($reads));
$pdoV->exec("DELETE FROM selfdataguard_escrow WHERE user_id = 'quinn'");
$reads = $dgVAB->escrowReads($quinn);
!$reads['established'] && $reads['reason'] === 'escrow-replaced' && in_array('LIT-Q1', array_column($reads['pending'], 'case'), true)
    ? ok('the row deleted after a keeper change: the former keeper is asked about the computed escrowId, and its announcement shown')
    : ko('the row deleted after a keeper change hides what the former keeper holds announced', json_encode($reads));
try {
    $dgVAB->objectToEscrowRead($quinn, 'LIT-Q1');
    $kA2->objectedTo(bin2hex($quinn->escrowId()), 'LIT-Q1')
        ? ok('the row deleted: the objection, signed from the session, reaches the former keeper that holds the announcement')
        : ko('the objection did not reach the former keeper');
} catch (Throwable $e) {
    ko('the row deleted: the holder cannot object', $e->getMessage());
}

$kP = new BenchKeeper(delay: 3600);
$pdoP = new PDO('sqlite::memory:');
$restDb = new SqliteAdapter($pdoP);
benchAdminRecorded($restDb, $admin['publicKey']);
$plainP = new SelfDataGuard($restDb, $blindKey, pepper: benchPepper(), forms: \Pierroons\SelfDataGuard\Vault\PepperForms::LayeredOnly, throttle: new \Pierroons\SelfDataGuard\Throttle\NoThrottle());
$paul = $plainP->register('paul', 'motdepasse-paul-01');
$plainP->setEscrowFields($paul, $admin['publicKey'], ['contact' => 'paul@example.org']);
$paulOld = $rowOf($pdoP, 'paul');
$dgP = new SelfDataGuard($restDb, $blindKey, keeper: $kP, pepper: benchPepper(), forms: \Pierroons\SelfDataGuard\Vault\PepperForms::LayeredOnly, throttle: new \Pierroons\SelfDataGuard\Throttle\NoThrottle());
$dgP->setEscrowFields($paul, $admin['publicKey'], ['contact' => 'paul@example.org']);
try {
    benchCeremony($restDb, keeper: $kP)->readEscrow('paul', 'LIT-P1', $admin['sealedSecret'], ADMIN_PASS, $admin['publicKey'], BENCH_ESCROW_FIELDS);
} catch (EscrowAnnouncedException) {
}
$pdoP->prepare("UPDATE selfdataguard_escrow SET wrap_user = ? WHERE user_id = 'paul'")->execute([$paulOld]);
$reads = $dgP->escrowReads($paul);
!$reads['established'] && $reads['reason'] === 'escrow-replaced' && $reads['reseal']
    && in_array('LIT-P1', array_column($reads['pending'], 'case'), true)
    ? ok('wrap_user restored alone from before the keeper: "escrow-replaced", the announcement the keeper holds is shown')
    : ko('wrap_user restored alone hides what the keeper holds announced', json_encode($reads));
try {
    $dgP->objectToEscrowRead($paul, 'LIT-P1');
    $kP->objectedTo(bin2hex($paul->escrowId()), 'LIT-P1')
        ? ok('wrap_user restored alone: the holder objects all the same — the key comes from the master key, not from the row')
        : ko('the objection did not reach the keeper');
} catch (Throwable $e) {
    ko('wrap_user restored alone: the holder cannot object', $e->getMessage());
}
$pdoP->exec("DELETE FROM selfdataguard_escrow WHERE user_id = 'paul'");
$reads = $dgP->escrowReads($paul);
!$reads['established'] && $reads['reason'] === 'escrow-replaced'
    && (array_column($reads['pending'], 'objected', 'case')['LIT-P1'] ?? false) === true
    ? ok('the row deleted: the keeper is asked about the computed escrowId, and the objection shown')
    : ko('the row deleted hides what the keeper holds', json_encode($reads));
!$reads['reseal']
    ? ok('the row deleted: no re-sealing asked — there is no row to re-seal, a deposit writes one')
    : ko('the row deleted asks a re-sealing that sealEscrowToKeeper() cannot do');

$kU1 = new BenchKeeper(delay: 3600);
$kU2 = new BenchKeeper(delay: 3600);
$pdoU = new PDO('sqlite::memory:');
$backDb = new SqliteAdapter($pdoU);
benchAdminRecorded($backDb, $admin['publicKey']);
$ursula = (new SelfDataGuard($backDb, $blindKey, keeper: $kU1, pepper: benchPepper(), forms: \Pierroons\SelfDataGuard\Vault\PepperForms::LayeredOnly, throttle: new \Pierroons\SelfDataGuard\Throttle\NoThrottle()))->register('ursula', 'motdepasse-ursula-01');
(new SelfDataGuard($backDb, $blindKey, keeper: $kU1, pepper: benchPepper(), forms: \Pierroons\SelfDataGuard\Vault\PepperForms::LayeredOnly, throttle: new \Pierroons\SelfDataGuard\Throttle\NoThrottle()))->setEscrowFields($ursula, $admin['publicKey'], ['contact' => 'ursula@example.org']);
$ursulaBackup = $pdoU->query("SELECT * FROM selfdataguard_escrow WHERE user_id = 'ursula'")->fetch(PDO::FETCH_ASSOC);
SelfDataGuard::changeKeeper($backDb, $kU1, $kU2);
$dgU = new SelfDataGuard($backDb, $blindKey, keeper: $kU2, formerKeepers: [$kU1], pepper: benchPepper(), forms: \Pierroons\SelfDataGuard\Vault\PepperForms::LayeredOnly, throttle: new \Pierroons\SelfDataGuard\Throttle\NoThrottle());
$dgU->setEscrowFields($ursula, $admin['publicKey'], ['contact' => 'ursula-2@example.org']);
try {
    benchCeremony($backDb, keeper: $kU2, formerKeepers: [$kU1])->readEscrow('ursula', 'LIT-U1', $admin['sealedSecret'], ADMIN_PASS, $admin['publicKey'], BENCH_ESCROW_FIELDS);
} catch (EscrowAnnouncedException) {
}
$pdoU->prepare('UPDATE selfdataguard_escrow SET wrap_user = ?, wrap_admin = ? WHERE user_id = ?')
    ->execute([$ursulaBackup['wrap_user'], $ursulaBackup['wrap_admin'], 'ursula']);
$reads = $dgU->escrowReads($ursula);
!$reads['established'] && $reads['reason'] === 'retired' && $reads['reseal']
    && in_array('LIT-U1', array_column($reads['pending'], 'case'), true)
    ? ok('a row put back from before the keeper change: "retired", and what the current keeper holds announced is shown')
    : ko('a backup row pinning the former keeper hides what the current keeper holds announced', json_encode($reads));
try {
    $dgU->objectToEscrowRead($ursula, 'LIT-U1');
    $kU2->objectedTo(bin2hex($ursula->escrowId()), 'LIT-U1')
        ? ok('a row put back from before the keeper change: the holder objects at the current keeper')
        : ko('a backup row pinning the former keeper: the objection did not reach the current keeper');
} catch (Throwable $e) {
    ko('a backup row pinning the former keeper: the holder cannot object at the current keeper', $e->getMessage());
}
try {
    $dgU->setEscrowFields($ursula, $admin['publicKey'], ['contact' => 'ursula-3@example.org']);
    ko('a deposit went through over an envelope put back without its fields');
} catch (EscrowEnvelopeMismatchException) {
    ok('the envelope put back without its fields: the deposit is refused, EscrowEnvelopeMismatchException, nothing written');
} catch (Throwable $e) {
    ko('the envelope put back without its fields: the deposit raised a bare error', get_class($e) . ': ' . $e->getMessage());
}

$formerHeld = (string) $viewDb->loadSetting(SelfDataGuard::SETTING_FORMER_KEEPERS);
$viewDb->replaceSetting(SelfDataGuard::SETTING_FORMER_KEEPERS, $formerHeld, '["unterminated');
try {
    $reads = $dgVAB->escrowReads($quinn);
    $reads['reason'] === 'keeper-mismatch'
        ? ok('an unreadable record of former keepers: escrowReads() says keeper-mismatch — a reason, not an exception')
        : ko('an unreadable record of former keepers was not reported', json_encode($reads));
} catch (Throwable $e) {
    ko('escrowReads() threw on an unreadable record of former keepers', get_class($e));
}
try {
    $dgVAB->setEscrowFields($olga, $admin['publicKey'], ['contact' => 'olga-2@example.org']);
    ko('a deposit went through under an unreadable record of former keepers');
} catch (EscrowKeeperException $e) {
    $e->reason === 'keeper-mismatch'
        ? ok('an unreadable record of former keepers: the deposit is refused, keeper-mismatch — as the view and the ceremony say it')
        : ko('a deposit under an unreadable record of former keepers was refused, but not as keeper-mismatch', $e->reason);
} catch (Throwable $e) {
    ko('a deposit under an unreadable record of former keepers raised a bare error', get_class($e));
}
try {
    benchCeremony($viewDb, keeper: $kB2, formerKeepers: [$kA2])->readEscrow('olga', 'LIT-O1', $admin['sealedSecret'], ADMIN_PASS, $admin['publicKey'], BENCH_ESCROW_FIELDS);
    ko('the ceremony read under an unreadable record of former keepers');
} catch (EscrowKeeperException $e) {
    $e->reason === 'keeper-mismatch'
        ? ok('an unreadable record of former keepers: the ceremony refuses, keeper-mismatch')
        : ko('the ceremony refused an unreadable record of former keepers, but not as keeper-mismatch', $e->reason);
} catch (Throwable $e) {
    ko('the ceremony raised a bare error on an unreadable record of former keepers', get_class($e));
}
try {
    SelfDataGuard::changeKeeper($viewDb, $kB2, new BenchKeeper());
    ko('changeKeeper() went on over an unreadable record of former keepers');
} catch (InvalidArgumentException) {
    ok('changeKeeper() refuses an unreadable record of former keepers');
}
$viewDb->replaceSetting(SelfDataGuard::SETTING_FORMER_KEEPERS, '["unterminated', '[""]');
$reads = $dgVAB->escrowReads($quinn);
$reads['reason'] === 'keeper-mismatch'
    ? ok('a record of former keepers that lists something else than a fingerprint: unreadable, keeper-mismatch')
    : ko('a record of former keepers listing an empty name was read as a keeper', json_encode($reads));
$viewDb->replaceSetting(SelfDataGuard::SETTING_FORMER_KEEPERS, '[""]', $formerHeld);
$kB2->down = true;
try {
    benchCeremony($viewDb, keeper: $kB2, formerKeepers: [$kA2])->readEscrow('olga', 'LIT-O2', $admin['sealedSecret'], ADMIN_PASS, $admin['publicKey'], BENCH_ESCROW_FIELDS);
    ko('the ceremony read with its keeper down');
} catch (EscrowKeeperException $e) {
    str_contains($e->getMessage(), 'the keeper: The keeper does not answer') && str_contains($e->getMessage(), 'former keeper 1:')
        ? ok('no keeper recorded the read: the ceremony names the failure of each keeper it tried, the current one first')
        : ko('the ceremony hides the failure of the current keeper', $e->getMessage());
} catch (Throwable $e) {
    ko('the ceremony with its keeper down raised a bare error', get_class($e) . ': ' . $e->getMessage());
}
$kB2->down = false;

// -----------------------------------------------------------------------------

section('The façade knows its former keepers, a row that does not open hides nothing, and a silent keeper hides only itself');

final class CountingKeeper extends BenchKeeper
{
    public int $keyCalls = 0;

    public function publicKeys(): array
    {
        $this->keyCalls++;
        return parent::publicKeys();
    }

    /** The bench keeper reads its own keys to check a retirement: not a call from the façade. */
    public function retire(string $escrowId, string $token): void
    {
        $calls = $this->keyCalls;
        try {
            parent::retire($escrowId, $token);
        } finally {
            $this->keyCalls = $calls;
        }
    }
}
$hexOf = static fn (UnlockedVault $s): string => bin2hex($s->escrowId());
$casesOf = static fn (array $list): array => array_column($list, 'case');

$kY1a = new BenchKeeper(delay: 3600);
$kY1b = new BenchKeeper(delay: 3600);
$y1Db = new SqliteAdapter('sqlite::memory:');
benchAdminRecorded($y1Db, $admin['publicKey']);
$yuna = (new SelfDataGuard($y1Db, $blindKey, keeper: $kY1a, pepper: benchPepper(), forms: \Pierroons\SelfDataGuard\Vault\PepperForms::LayeredOnly, throttle: new \Pierroons\SelfDataGuard\Throttle\NoThrottle()))->register('yuna', 'motdepasse-yuna-01');
(new SelfDataGuard($y1Db, $blindKey, keeper: $kY1a, pepper: benchPepper(), forms: \Pierroons\SelfDataGuard\Vault\PepperForms::LayeredOnly, throttle: new \Pierroons\SelfDataGuard\Throttle\NoThrottle()))->setEscrowFields($yuna, $admin['publicKey'], ['contact' => 'yuna@example.org']);
$yunaOld = $y1Db->loadEscrow('yuna');
SelfDataGuard::changeKeeper($y1Db, $kY1a, $kY1b);
$y1Db->replaceSetting(SelfDataGuard::SETTING_FORMER_KEEPERS, (string) $y1Db->loadSetting(SelfDataGuard::SETTING_FORMER_KEEPERS), '[]');
$kY1a->announce($yuna->escrowId(), KeeperSeal::outerOf($yunaOld->wrapAdmin), 'yuna', 'LIT-Y1', 0, 'h');
$dgY1 = new SelfDataGuard($y1Db, $blindKey, keeper: $kY1b, formerKeepers: [$kY1a], pepper: benchPepper(), forms: \Pierroons\SelfDataGuard\Vault\PepperForms::LayeredOnly, throttle: new \Pierroons\SelfDataGuard\Throttle\NoThrottle());
$reads = $dgY1->escrowReads($yuna);
in_array('LIT-Y1', $casesOf($reads['pending']), true)
    ? ok('the record of former keepers emptied in the database: the former keeper the façade was given is asked all the same')
    : ko('the record emptied hides what the former keeper the façade was given holds announced', json_encode($reads));
try {
    $dgY1->objectToEscrowRead($yuna, 'LIT-Y1');
    $kY1a->objectedTo($hexOf($yuna), 'LIT-Y1')
        ? ok('the record emptied: the holder objects at the former keeper the façade was given')
        : ko('the record emptied: the objection did not reach the former keeper the façade was given');
} catch (Throwable $e) {
    ko('the record emptied: the holder cannot object at the former keeper the façade was given', $e->getMessage());
}
$dgY1->setEscrowFields($yuna, $admin['publicKey'], ['contact' => 'yuna-2@example.org']);
isset($kY1a->retired[$hexOf($yuna)])
    ? ok('the record emptied: the deposit retires the escrow from the former keeper the façade was given')
    : ko('the record emptied: the deposit retired nothing at the former keeper the façade was given');

$kY2 = new BenchKeeper(delay: 3600);
$pdoY2 = new PDO('sqlite::memory:');
$y2Db = new SqliteAdapter($pdoY2);
benchAdminRecorded($y2Db, $admin['publicKey']);
$dgY2 = new SelfDataGuard($y2Db, $blindKey, keeper: $kY2, pepper: benchPepper(), forms: \Pierroons\SelfDataGuard\Vault\PepperForms::LayeredOnly, throttle: new \Pierroons\SelfDataGuard\Throttle\NoThrottle());
$zoe = $dgY2->register('zoe', 'motdepasse-zoe-01');
$dgY2->setEscrowFields($zoe, $admin['publicKey'], ['contact' => 'zoe@example.org']);
try {
    benchCeremony($y2Db, keeper: $kY2)->readEscrow('zoe', 'LIT-Z1', $admin['sealedSecret'], ADMIN_PASS, $admin['publicKey'], BENCH_ESCROW_FIELDS);
} catch (EscrowAnnouncedException) {
}
foreach (['not even base64' => 'n0t-base64!!', 'random base64' => base64_encode(random_bytes(150))] as $what => $garbage) {
    $pdoY2->prepare("UPDATE selfdataguard_escrow SET wrap_user = ? WHERE user_id = 'zoe'")->execute([$garbage]);
    try {
        $reads = $dgY2->escrowReads($zoe);
        !$reads['established'] && $reads['reason'] === 'escrow-replaced' && in_array('LIT-Z1', $casesOf($reads['pending']), true)
            ? ok("wrap_user rewritten ({$what}): \"escrow-replaced\", and the announcement the keeper holds is shown")
            : ko("wrap_user rewritten ({$what}) hides what the keeper holds announced", json_encode($reads));
    } catch (Throwable $e) {
        ko("wrap_user rewritten ({$what}): escrowReads() threw", get_class($e));
    }
}
try {
    $dgY2->objectToEscrowRead($zoe, 'LIT-Z1');
    $kY2->objectedTo($hexOf($zoe), 'LIT-Z1')
        ? ok('wrap_user rewritten: the holder objects all the same')
        : ko('wrap_user rewritten: the objection did not reach the keeper');
} catch (Throwable $e) {
    ko('wrap_user rewritten: the holder cannot object', get_class($e) . ': ' . $e->getMessage());
}
foreach (['deposit' => static fn () => $dgY2->setEscrowFields($zoe, $admin['publicKey'], ['contact' => 'zoe-2@example.org']),
          'read'    => static fn () => $dgY2->getEscrowFieldsAsUser($zoe)] as $what => $call) {
    try {
        $call();
        ko("wrap_user rewritten: the {$what} went through");
    } catch (EscrowEnvelopeMismatchException) {
        ok("wrap_user rewritten: the {$what} is refused with EscrowEnvelopeMismatchException, nothing written");
    } catch (Throwable $e) {
        ko("wrap_user rewritten: the {$what} raised a bare error", get_class($e));
    }
}
$pdoY2->prepare("UPDATE selfdataguard_escrow SET wrap_user = ? WHERE user_id = 'zoe'")->execute(['n0t-base64!!']);
try {
    $dgY2->setEscrowFields($zoe, $admin['publicKey'], ['contact' => 'zoe-3@example.org']);
    ko('wrap_user not even base64: the deposit went through');
} catch (EscrowEnvelopeMismatchException) {
    ok('wrap_user not even base64: the deposit is refused with EscrowEnvelopeMismatchException');
} catch (Throwable $e) {
    ko('wrap_user not even base64: the deposit raised a bare error', get_class($e));
}

$kY3a = new BenchKeeper(delay: 3600);
$kY3b = new BenchKeeper(delay: 3600);
$pdoY3 = new PDO('sqlite::memory:');
$y3Db = new SqliteAdapter($pdoY3);
benchAdminRecorded($y3Db, $admin['publicKey']);
$yann = (new SelfDataGuard($y3Db, $blindKey, keeper: $kY3a, pepper: benchPepper(), forms: \Pierroons\SelfDataGuard\Vault\PepperForms::LayeredOnly, throttle: new \Pierroons\SelfDataGuard\Throttle\NoThrottle()))->register('yann', 'motdepasse-yann-01');
(new SelfDataGuard($y3Db, $blindKey, keeper: $kY3a, pepper: benchPepper(), forms: \Pierroons\SelfDataGuard\Vault\PepperForms::LayeredOnly, throttle: new \Pierroons\SelfDataGuard\Throttle\NoThrottle()))->setEscrowFields($yann, $admin['publicKey'], ['contact' => 'yann@example.org']);
$yannBackup = $pdoY3->query("SELECT wrap_user, wrap_admin FROM selfdataguard_escrow WHERE user_id = 'yann'")->fetch(PDO::FETCH_ASSOC);
SelfDataGuard::changeKeeper($y3Db, $kY3a, $kY3b);
$dgY3 = new SelfDataGuard($y3Db, $blindKey, keeper: $kY3b, formerKeepers: [$kY3a], pepper: benchPepper(), forms: \Pierroons\SelfDataGuard\Vault\PepperForms::LayeredOnly, throttle: new \Pierroons\SelfDataGuard\Throttle\NoThrottle());
$dgY3->setEscrowFields($yann, $admin['publicKey'], ['contact' => 'yann-2@example.org']);
try {
    benchCeremony($y3Db, keeper: $kY3b, formerKeepers: [$kY3a])->readEscrow('yann', 'LIT-Y3', $admin['sealedSecret'], ADMIN_PASS, $admin['publicKey'], BENCH_ESCROW_FIELDS);
} catch (EscrowAnnouncedException) {
}
$pdoY3->prepare("UPDATE selfdataguard_escrow SET wrap_user = ?, wrap_admin = ? WHERE user_id = 'yann'")->execute([$yannBackup['wrap_user'], $yannBackup['wrap_admin']]);
$kY3a->down = true;
$reads = $dgY3->escrowReads($yann);
!$reads['established'] && $reads['reason'] === 'keeper-unreachable' && $reads['keeper'] === KeeperSeal::fingerprint($kY3a->publicKeys())
    && in_array('LIT-Y3', $casesOf($reads['pending']), true)
    ? ok('a former keeper that does not answer: the view names it, and still lists what the current keeper holds announced')
    : ko('a silent former keeper hides what the current keeper holds announced', json_encode($reads));
try {
    $dgY3->objectToEscrowRead($yann, 'LIT-Y3');
    ko('an objection with a silent former keeper reported no failure');
} catch (EscrowKeeperException $e) {
    $kY3b->objectedTo($hexOf($yann), 'LIT-Y3') && str_contains($e->getMessage(), KeeperSeal::fingerprint($kY3a->publicKeys()))
        ? ok('a former keeper that does not answer: the current keeper records the objection, and the call names the silent one')
        : ko('a silent former keeper kept the objection from the current keeper', $e->getMessage());
}
$kY3a->down = false;

$kY4a = new BenchKeeper(delay: 0);
$kY4b = new BenchKeeper(delay: 0);
$y4Db = new SqliteAdapter('sqlite::memory:');
benchAdminRecorded($y4Db, $admin['publicKey']);
$yves = (new SelfDataGuard($y4Db, $blindKey, keeper: $kY4a, pepper: benchPepper(), forms: \Pierroons\SelfDataGuard\Vault\PepperForms::LayeredOnly, throttle: new \Pierroons\SelfDataGuard\Throttle\NoThrottle()))->register('yves', 'motdepasse-yves-01');
(new SelfDataGuard($y4Db, $blindKey, keeper: $kY4a, pepper: benchPepper(), forms: \Pierroons\SelfDataGuard\Vault\PepperForms::LayeredOnly, throttle: new \Pierroons\SelfDataGuard\Throttle\NoThrottle()))->setEscrowFields($yves, $admin['publicKey'], ['contact' => 'yves@example.org']);
SelfDataGuard::changeKeeper($y4Db, $kY4a, $kY4b);
benchCeremony($y4Db, keeper: $kY4b, formerKeepers: [$kY4a])->readEscrow('yves', 'LIT-Y4', $admin['sealedSecret'], ADMIN_PASS, $admin['publicKey'], BENCH_ESCROW_FIELDS);
$dgY4 = new SelfDataGuard($y4Db, $blindKey, keeper: $kY4b, formerKeepers: [$kY4a], pepper: benchPepper(), forms: \Pierroons\SelfDataGuard\Vault\PepperForms::LayeredOnly, throttle: new \Pierroons\SelfDataGuard\Throttle\NoThrottle());
$dgY4->setEscrowFields($yves, $admin['publicKey'], ['contact' => 'yves-2@example.org']);
$reads = $dgY4->escrowReads($yves);
$fromA = array_values(array_filter($reads['reads'], static fn (array $r): bool => $r['case'] === 'LIT-Y4'));
$reads['established'] && count($fromA) === 1
    ? ok('a release by the former keeper stays in view after the deposit that retired the escrow there')
    : ko('a release by the former keeper left the view at the next deposit', json_encode($reads));
($fromA[0]['keeper'] ?? null) === KeeperSeal::fingerprint($kY4a->publicKeys())
    ? ok('each release names, by its fingerprint, the keeper that attests it')
    : ko('a release does not name the keeper that attests it', json_encode($fromA));

$kY6 = new BenchKeeper(delay: 3600);
$y6Db = new SqliteAdapter('sqlite::memory:');
benchAdminRecorded($y6Db, $admin['publicKey']);
$dgY6 = new SelfDataGuard($y6Db, $blindKey, keeper: $kY6, pepper: benchPepper(), forms: \Pierroons\SelfDataGuard\Vault\PepperForms::LayeredOnly, throttle: new \Pierroons\SelfDataGuard\Throttle\NoThrottle());
$yoko = $dgY6->register('yoko', 'motdepasse-yoko-01');
$dgY6->setEscrowFields($yoko, $admin['publicKey'], ['contact' => 'yoko@example.org']);
$kY6->retire($yoko->escrowId(), $yoko->signEscrowRetirement(KeeperSeal::fingerprint($kY6->publicKeys())));
$reads = $dgY6->escrowReads($yoko);
!$reads['established'] && $reads['reason'] === 'retired' && !$reads['reseal']
    ? ok('the façade\'s own keeper retired the escrow: "retired", and no re-sealing asked — none would bring it back')
    : ko('the façade\'s own keeper retired the escrow, and the view asks a re-sealing that changes nothing', json_encode($reads));

$kY8a = new BenchKeeper();
$kY8b = new BenchKeeper();
$kY8c = new BenchKeeper();
$y8Db = new SqliteAdapter('sqlite::memory:');
benchAdminRecorded($y8Db, $admin['publicKey']);
$dgY8a = new SelfDataGuard($y8Db, $blindKey, keeper: $kY8a, pepper: benchPepper(), forms: \Pierroons\SelfDataGuard\Vault\PepperForms::LayeredOnly, throttle: new \Pierroons\SelfDataGuard\Throttle\NoThrottle());
$yara = $dgY8a->register('yara', 'motdepasse-yara-01');
SelfDataGuard::changeKeeper($y8Db, $kY8a, $kY8b);
$reads = (new SelfDataGuard($y8Db, $blindKey, keeper: $kY8b, pepper: benchPepper(), forms: \Pierroons\SelfDataGuard\Vault\PepperForms::LayeredOnly, throttle: new \Pierroons\SelfDataGuard\Throttle\NoThrottle()))->escrowReads($yara);
$reads['reason'] === 'keeper-changed' && !$reads['reseal']
    ? ok('no escrow row, a recorded former keeper not given: "keeper-changed", and no re-sealing asked for a row that is not there')
    : ko('an absent row asks a re-sealing', json_encode($reads));
$printY8a = KeeperSeal::fingerprint($kY8a->publicKeys());
try {
    SelfDataGuard::forgetFormerKeeper($y8Db, KeeperSeal::fingerprint($kY8c->publicKeys()));
    ko('forgetFormerKeeper() took a keeper the database never recorded');
} catch (InvalidArgumentException) {
    ok('forgetFormerKeeper() refuses a fingerprint the database does not record');
}
try {
    (new SelfDataGuard($y8Db, $blindKey, keeper: $kY8b, pepper: benchPepper(), forms: \Pierroons\SelfDataGuard\Vault\PepperForms::LayeredOnly, throttle: new \Pierroons\SelfDataGuard\Throttle\NoThrottle()))->setEscrowFields($yara, $admin['publicKey'], ['contact' => 'yara@example.org']);
    ko('a deposit went through without the recorded former keeper, before it was forgotten');
} catch (EscrowKeeperException) {
}
SelfDataGuard::forgetFormerKeeper($y8Db, $printY8a);
try {
    (new SelfDataGuard($y8Db, $blindKey, keeper: $kY8b, pepper: benchPepper(), forms: \Pierroons\SelfDataGuard\Vault\PepperForms::LayeredOnly, throttle: new \Pierroons\SelfDataGuard\Throttle\NoThrottle()))->setEscrowFields($yara, $admin['publicKey'], ['contact' => 'yara@example.org']);
    !in_array($printY8a, KeeperSeal::formerPrints($y8Db->loadSetting(SelfDataGuard::SETTING_FORMER_KEEPERS)), true)
        ? ok('a former keeper forgotten by the operator: the deposits go through without it again')
        : ko('forgetFormerKeeper() left the keeper on the record');
} catch (Throwable $e) {
    ko('a former keeper forgotten still blocks the deposits', $e->getMessage());
}
try {
    benchCeremony($y8Db, keeper: $kY8b, formerKeepers: [$kY8a])->readEscrow('yara', 'LIT-Y8', $admin['sealedSecret'], ADMIN_PASS, $admin['publicKey'], BENCH_ESCROW_FIELDS);
    ko('the ceremony read through a former keeper the operator forgot');
} catch (EscrowKeeperException $e) {
    $e->reason === 'keeper-mismatch'
        ? ok('a former keeper forgotten: the ceremony refuses it, keeper-mismatch')
        : ko('a forgotten former keeper was refused by the ceremony, but not as keeper-mismatch', $e->reason);
}

$counted = [new CountingKeeper(), new CountingKeeper(), new CountingKeeper(), new CountingKeeper()];
$y9Db = new SqliteAdapter('sqlite::memory:');
benchAdminRecorded($y9Db, $admin['publicKey']);
$yeti = (new SelfDataGuard($y9Db, $blindKey, keeper: $counted[0], pepper: benchPepper(), forms: \Pierroons\SelfDataGuard\Vault\PepperForms::LayeredOnly, throttle: new \Pierroons\SelfDataGuard\Throttle\NoThrottle()))->register('yeti', 'motdepasse-yeti-01');
foreach ([[0, 1], [1, 2], [2, 3]] as [$from, $to]) {
    SelfDataGuard::changeKeeper($y9Db, $counted[$from], $counted[$to]);
}
foreach ($counted as $k) {
    $k->keyCalls = 0;
}
$dgY9 = new SelfDataGuard($y9Db, $blindKey, keeper: $counted[3], formerKeepers: [$counted[0], $counted[1], $counted[2]], pepper: benchPepper(), forms: \Pierroons\SelfDataGuard\Vault\PepperForms::LayeredOnly, throttle: new \Pierroons\SelfDataGuard\Throttle\NoThrottle());
$dgY9->setEscrowFields($yeti, $admin['publicKey'], ['contact' => 'yeti@example.org']);
$dgY9->setEscrowFields($yeti, $admin['publicKey'], ['indice' => 'yeti']);
$dgY9->escrowReads($yeti);
max(array_map(static fn (CountingKeeper $k): int => $k->keyCalls, $counted)) <= 1
    ? ok('two deposits and a view under three former keepers: each gives its public keys once to the façade')
    : ko('the façade asks the former keepers their public keys again and again', json_encode(array_map(static fn (CountingKeeper $k): int => $k->keyCalls, $counted)));

$pdoP->exec("DELETE FROM selfdataguard_escrow WHERE user_id = 'paul'");
try {
    $dgP->setEscrowFields($paul, $admin['publicKey'], ['contact' => 'paul-2@example.org']);
    ko('a deposit went through over fields its envelope was deleted from');
} catch (EscrowEnvelopeMismatchException) {
    $restDb->loadEscrow('paul') === null
        ? ok('the row deleted, its fields kept: the deposit is refused, EscrowEnvelopeMismatchException, and no row is written over the fields')
        : ko('the row deleted: the deposit was refused, but wrote a row its fields do not open');
} catch (Throwable $e) {
    ko('the row deleted: the deposit raised a bare error', get_class($e) . ': ' . $e->getMessage());
}

final class KeysDownKeeper extends BenchKeeper
{
    public bool $keysDown = false;

    public function publicKeys(): array
    {
        if ($this->keysDown) {
            throw new RuntimeException('The keeper gives no keys');
        }
        return parent::publicKeys();
    }
}
$kZa = new KeysDownKeeper(delay: 3600);
$kZb = new KeysDownKeeper(delay: 3600);
$pdoZ = new PDO('sqlite::memory:');
$zDb = new SqliteAdapter($pdoZ);
benchAdminRecorded($zDb, $admin['publicKey']);
$zack = (new SelfDataGuard($zDb, $blindKey, keeper: $kZa, pepper: benchPepper(), forms: \Pierroons\SelfDataGuard\Vault\PepperForms::LayeredOnly, throttle: new \Pierroons\SelfDataGuard\Throttle\NoThrottle()))->register('zack', 'motdepasse-zack-01');
(new SelfDataGuard($zDb, $blindKey, keeper: $kZa, pepper: benchPepper(), forms: \Pierroons\SelfDataGuard\Vault\PepperForms::LayeredOnly, throttle: new \Pierroons\SelfDataGuard\Throttle\NoThrottle()))->setEscrowFields($zack, $admin['publicKey'], ['contact' => 'zack@example.org']);
$zackRow = $zDb->loadEscrow('zack');
SelfDataGuard::changeKeeper($zDb, $kZa, $kZb);
$kZa->announce($zack->escrowId(), KeeperSeal::outerOf($zackRow->wrapAdmin), 'zack', 'LIT-ZA', 0, 'h');
$kZb->keysDown = true;
$reads = (new SelfDataGuard($zDb, $blindKey, keeper: $kZb, formerKeepers: [$kZa], pepper: benchPepper(), forms: \Pierroons\SelfDataGuard\Vault\PepperForms::LayeredOnly, throttle: new \Pierroons\SelfDataGuard\Throttle\NoThrottle()))->escrowReads($zack);
$kZb->keysDown = false;
!$reads['established'] && $reads['reason'] === 'keeper-unreachable' && $reads['keeper'] === KeeperSeal::fingerprint($kZb->publicKeys())
    && in_array('LIT-ZA', $casesOf($reads['pending']), true)
    ? ok('the façade\'s own keeper gives no keys: the view names it, and still lists what the former keeper holds announced')
    : ko('a silent façade keeper hides what the former keepers hold', json_encode($reads));
$kZa->keysDown = true;
$reads = (new SelfDataGuard($zDb, $blindKey, keeper: $kZb, formerKeepers: [$kZa], pepper: benchPepper(), forms: \Pierroons\SelfDataGuard\Vault\PepperForms::LayeredOnly, throttle: new \Pierroons\SelfDataGuard\Throttle\NoThrottle()))->escrowReads($zack);
$kZa->keysDown = false;
$reads['reason'] === 'keeper-unreachable'
    ? ok('a recorded former keeper given to the façade, without keys: "keeper-unreachable" — not "keeper-changed"')
    : ko('a former keeper that gives no keys reads as a keeper changed by hand', json_encode($reads));
$pdoZ->exec("DELETE FROM selfdataguard_escrow WHERE user_id = 'zack'");
try {
    (new SelfDataGuard($zDb, $blindKey, keeper: $kZb, formerKeepers: [$kZa], pepper: benchPepper(), forms: \Pierroons\SelfDataGuard\Vault\PepperForms::LayeredOnly, throttle: new \Pierroons\SelfDataGuard\Throttle\NoThrottle()))->setEscrowFields($zack, $admin['publicKey'], ['contact' => 'zack-2@example.org']);
    ko('a deposit went through over fields whose row was deleted');
} catch (EscrowEnvelopeMismatchException) {
    !isset($kZa->retired[$hexOf($zack)])
        ? ok('a deposit refused for a row that does not open its fields retires nothing at the former keepers')
        : ko('a deposit refused for a row that does not open its fields retired the escrow at the former keeper first');
}
foreach (['rotateEscrow' => static fn () => (new SelfDataGuard($zDb, $blindKey, keeper: $kZb, formerKeepers: [$kZa], pepper: benchPepper(), forms: \Pierroons\SelfDataGuard\Vault\PepperForms::LayeredOnly, throttle: new \Pierroons\SelfDataGuard\Throttle\NoThrottle()))->rotateEscrow($zack, $admin['publicKey']),
          'sealEscrowToKeeper' => static fn () => (new SelfDataGuard($zDb, $blindKey, keeper: $kZb, formerKeepers: [$kZa], pepper: benchPepper(), forms: \Pierroons\SelfDataGuard\Vault\PepperForms::LayeredOnly, throttle: new \Pierroons\SelfDataGuard\Throttle\NoThrottle()))->sealEscrowToKeeper($zack, $admin['publicKey'])] as $what => $call) {
    try {
        $done = $call();
        $what === 'sealEscrowToKeeper' && $done === false
            ? ok('sealEscrowToKeeper() on a deleted row: false, nothing to re-seal')
            : ko("{$what}() on a deleted row whose fields stayed did not say so", json_encode($done));
    } catch (EscrowEnvelopeMismatchException) {
        $what === 'rotateEscrow'
            ? ok('rotateEscrow() on a deleted row whose fields stayed: EscrowEnvelopeMismatchException, not "no escrow"')
            : ko('sealEscrowToKeeper() on a deleted row raised instead of returning false');
    }
}
SelfDataGuard::forgetFormerKeeper($zDb, KeeperSeal::fingerprint($kZa->publicKeys()));
try {
    SelfDataGuard::changeKeeper($zDb, $kZb, $kZa);
    ko('changeKeeper() took back a keeper the operator forgot — escrows were retired from it');
} catch (InvalidArgumentException $e) {
    str_contains($e->getMessage(), 'records of former or forgotten keepers list')
        ? ok('a forgotten keeper is never taken back: changeKeeper() refuses it as the new keeper, before it writes anything')
        : ko('changeKeeper() took back a keeper the operator forgot, and gave it up only on reading the record again', $e->getMessage());
}
$pdoY2->prepare("UPDATE selfdataguard_escrow SET wrap_user = ? WHERE user_id = 'zoe'")->execute([base64_encode(random_bytes(150))]);
$reads = $dgY2->escrowReads($zoe);
$reads['reason'] === 'escrow-replaced' && !$reads['reseal']
    ? ok('a row that does not open: no re-sealing asked — sealEscrowToKeeper() would be refused')
    : ko('a row that does not open asks a re-sealing that is refused', json_encode($reads));
try {
    $dgY2->sealEscrowToKeeper($zoe, $admin['publicKey']);
    ko('sealEscrowToKeeper() went through on a row that does not open');
} catch (EscrowEnvelopeMismatchException) {
    ok('sealEscrowToKeeper() on a row that does not open: EscrowEnvelopeMismatchException, nothing written');
} catch (Throwable $e) {
    ko('sealEscrowToKeeper() on a row that does not open raised a bare error', get_class($e));
}

$kQa = new BenchKeeper(delay: 3600);
$kQc = new BenchKeeper(delay: 3600);
$qDb = new SqliteAdapter('sqlite::memory:');
benchAdminRecorded($qDb, $admin['publicKey']);
$dgQ = new SelfDataGuard($qDb, $blindKey, keeper: $kQa, formerKeepers: [$kQc], pepper: benchPepper(), forms: \Pierroons\SelfDataGuard\Vault\PepperForms::LayeredOnly, throttle: new \Pierroons\SelfDataGuard\Throttle\NoThrottle());
$quil = $dgQ->register('quil', 'motdepasse-quil-01');
$dgQ->setEscrowFields($quil, $admin['publicKey'], ['contact' => 'quil@example.org']);
in_array(KeeperSeal::fingerprint($kQc->publicKeys()), KeeperSeal::formerPrints($qDb->loadSetting(SelfDataGuard::SETTING_FORMER_KEEPERS)), true)
    ? ok('a keeper given as former that the deployment never replaced: the deposit writes it into the record before retiring there')
    : ko('a keeper given as former took the retirement without the record knowing it');
try {
    SelfDataGuard::changeKeeper($qDb, $kQa, $kQc);
    ko('changeKeeper() promoted a keeper that took retirements as a former one — the escrows retired there no longer read');
} catch (InvalidArgumentException) {
    ok('a keeper that took retirements as a former one is never promoted: changeKeeper() refuses it, loudly');
}
try {
    (new SelfDataGuard($y8Db, $blindKey, keeper: $kY8b, formerKeepers: [$kY8a], pepper: benchPepper(), forms: \Pierroons\SelfDataGuard\Vault\PepperForms::LayeredOnly, throttle: new \Pierroons\SelfDataGuard\Throttle\NoThrottle()))->setEscrowFields($yara, $admin['publicKey'], ['contact' => 'yara-2@example.org']);
    ko('a keeper the operator forgot, given again as former, took a retirement');
} catch (EscrowKeeperException $e) {
    $e->reason === 'keeper-mismatch'
        ? ok('a keeper the operator forgot, given again as former: the deposit is refused, keeper-mismatch')
        : ko('a forgotten keeper given again was refused, but not as keeper-mismatch', $e->reason);
}

/**
 * Answers the next read of each setting named in $before with the value given
 * there, then the stored one: an act read before another wrote it, as when the
 * other lands between this one's read and its write.
 */
final class ReadBefore extends DelegatingStorage
{
    /** @var array<string, ?string> */
    public array $before = [];

    public function loadSetting(string $name): ?string
    {
        if (array_key_exists($name, $this->before)) {
            $value = $this->before[$name];
            unset($this->before[$name]);
            return $value;
        }
        return $this->inner->loadSetting($name);
    }
}

final class FailOnceSetting extends DelegatingStorage
{
    public ?string $failName = null;

    public function replaceSetting(string $name, string $expected, string $value): bool
    {
        if ($name === $this->failName) {
            $this->failName = null;
            return false;
        }
        return $this->inner->replaceSetting($name, $expected, $value);
    }
}
$kFa = new BenchKeeper();
$kFb = new BenchKeeper();
$fDb = new FailOnceSetting($fDbPlain = new SqliteAdapter('sqlite::memory:'));
benchAdminRecorded($fDbPlain, $admin['publicKey']);
(new SelfDataGuard($fDb, $blindKey, keeper: $kFa, pepper: benchPepper(), forms: \Pierroons\SelfDataGuard\Vault\PepperForms::LayeredOnly, throttle: new \Pierroons\SelfDataGuard\Throttle\NoThrottle()))->register('fanny', 'motdepasse-fanny-01');
SelfDataGuard::changeKeeper($fDb, $kFa, $kFb);
$printFa = KeeperSeal::fingerprint($kFa->publicKeys());
$fDb->failName = SelfDataGuard::SETTING_FORMER_KEEPERS;
try {
    SelfDataGuard::forgetFormerKeeper($fDb, $printFa);
    ko('forgetFormerKeeper() said nothing when the record of former keepers changed under it');
} catch (InvalidArgumentException $e) {
    str_contains($e->getMessage(), 'call again')
        ? ok('forgetFormerKeeper() interrupted: its message says the forgotten record took the keeper, and to call again')
        : ko('forgetFormerKeeper() interrupted says "nothing was changed" when the forgotten record took the keeper', $e->getMessage());
}
try {
    SelfDataGuard::forgetFormerKeeper($fDb, $printFa);
    !in_array($printFa, KeeperSeal::formerPrints($fDb->loadSetting(SelfDataGuard::SETTING_FORMER_KEEPERS)), true)
        ? ok('forgetFormerKeeper() called again ends the act')
        : ko('forgetFormerKeeper() called again left the keeper among the former ones');
} catch (Throwable $e) {
    ko('forgetFormerKeeper() called again was refused', $e->getMessage());
}
// Two acts at once on the keepers: each reads again what the other writes, and one sees the other.
$kRa = new BenchKeeper();
$kRb = new BenchKeeper();
$rDb = new ReadBefore($rDbPlain = new SqliteAdapter('sqlite::memory:'));
benchAdminRecorded($rDbPlain, $admin['publicKey']);
(new SelfDataGuard($rDb, $blindKey, keeper: $kRa, pepper: benchPepper(), forms: \Pierroons\SelfDataGuard\Vault\PepperForms::LayeredOnly, throttle: new \Pierroons\SelfDataGuard\Throttle\NoThrottle()))->register('rita', 'motdepasse-rita-01');
SelfDataGuard::changeKeeper($rDb, $kRa, $kRb);
$printRa = KeeperSeal::fingerprint($kRa->publicKeys());
$printRb = KeeperSeal::fingerprint($kRb->publicKeys());
SelfDataGuard::forgetFormerKeeper($rDb, $printRa);
// changeKeeper(B → A) read the record of forgotten keepers before forgetFormerKeeper(A) wrote it.
$rDb->before = [SelfDataGuard::SETTING_FORGOTTEN_KEEPERS => '[]'];
try {
    SelfDataGuard::changeKeeper($rDb, $kRb, $kRa);
    ko('changeKeeper() made a keeper forgotten meanwhile the database\'s keeper');
} catch (InvalidArgumentException $e) {
    $rDb->loadSetting(SelfDataGuard::SETTING_KEEPER) === $printRb
        && !in_array($printRb, KeeperSeal::formerPrints($rDb->loadSetting(SelfDataGuard::SETTING_FORMER_KEEPERS)), true)
        && str_contains($e->getMessage(), 'forgotten meanwhile')
        ? ok('changeKeeper() reads the forgotten keepers again once it wrote the keeper: a keeper forgotten meanwhile is refused, and the keeper goes back')
        : ko('changeKeeper() saw the forgotten keeper, but did not put the records back', $e->getMessage());
}
// forgetFormerKeeper(B) read the keeper before changeKeeper(… → B) wrote it.
$kRc = new BenchKeeper();
SelfDataGuard::changeKeeper($rDb, $kRb, $kRc);
$printRc = KeeperSeal::fingerprint($kRc->publicKeys());
$rDbPlain->replaceSetting(SelfDataGuard::SETTING_KEEPER, $printRc, $printRb);
$rDb->before = [SelfDataGuard::SETTING_KEEPER => $printRc];
try {
    SelfDataGuard::forgetFormerKeeper($rDb, $printRb);
    ko('forgetFormerKeeper() forgot the keeper the database took meanwhile');
} catch (InvalidArgumentException $e) {
    in_array($printRb, KeeperSeal::formerPrints($rDb->loadSetting(SelfDataGuard::SETTING_FORMER_KEEPERS)), true)
        && str_contains($e->getMessage(), 'became')
        ? ok('forgetFormerKeeper() reads the keeper again once it wrote the forgotten record: a keeper taken meanwhile is named, and not taken off the former ones')
        : ko('forgetFormerKeeper() saw the keeper, but went on', $e->getMessage());
}

$fDb->replaceSetting(SelfDataGuard::SETTING_FORGOTTEN_KEEPERS, (string) $fDb->loadSetting(SelfDataGuard::SETTING_FORGOTTEN_KEEPERS), '["unterminated');
try {
    SelfDataGuard::changeKeeper($fDb, $kFb, new BenchKeeper());
    ko('changeKeeper() went on over an unreadable record of forgotten keepers');
} catch (InvalidArgumentException $e) {
    str_contains($e->getMessage(), 'forgotten keepers')
        ? ok('an unreadable record of forgotten keepers is named as such')
        : ko('an unreadable record of forgotten keepers is named as the former one', $e->getMessage());
}

try {
    $dgP->getEscrowFieldsAsUser($paul);
    ko('the row deleted, its fields kept: the holder\'s read returned the fields as if there were none');
} catch (EscrowEnvelopeMismatchException) {
    ok('the row deleted, its fields kept: the holder\'s read raises EscrowEnvelopeMismatchException, not an empty list');
}
$dgP->hasEscrow($paul)
    ? ok('the row deleted, its fields kept: hasEscrow() still says there is an escrow')
    : ko('the row deleted, its fields kept: hasEscrow() says there is none');

$pdoF = new PDO('sqlite::memory:');
$fieldDb = new SqliteAdapter($pdoF);
benchAdminRecorded($fieldDb, $admin['publicKey']);
$dgF = new SelfDataGuard($fieldDb, $blindKey, keeper: new BenchKeeper(), pepper: benchPepper(), forms: \Pierroons\SelfDataGuard\Vault\PepperForms::LayeredOnly, throttle: new \Pierroons\SelfDataGuard\Throttle\NoThrottle());
$fred = $dgF->register('fred', 'motdepasse-fred-01');
$dgF->setEscrowFields($fred, $admin['publicKey'], ['contact' => 'fred@example.org', 'indice' => 'fred']);
$pdoF->exec("UPDATE selfdataguard_escrow_fields SET ciphertext = (SELECT ciphertext FROM selfdataguard_escrow_fields WHERE field_name = 'indice') WHERE field_name = 'contact'");
try {
    $dgF->setEscrowFields($fred, $admin['publicKey'], ['indice' => 'fred-2']);
    ko('a deposit went through over a field rewritten in the database');
} catch (EscrowEnvelopeMismatchException) {
    ok('one field rewritten in the database: the deposit is refused, EscrowEnvelopeMismatchException');
} catch (Throwable $e) {
    ko('one field rewritten in the database: the deposit raised a bare error', get_class($e));
}

$pdoY2->prepare("UPDATE selfdataguard_escrow SET wrap_user = ? WHERE user_id = 'zoe'")->execute(['n0t-base64!!']);
foreach (['hasEscrow' => static fn () => $dgY2->hasEscrow($zoe),
          'rebindEscrowAdmin' => static fn () => $dgY2->rebindEscrowAdmin($zoe, $admin['publicKey'])] as $what => $call) {
    try {
        $answer = $call();
        $what === 'hasEscrow' && $answer === true
            ? ok('hasEscrow() on a row that does not parse: true — there is an escrow, unreadable')
            : ko("{$what}() on a row that does not parse answered", json_encode($answer));
    } catch (EscrowEnvelopeMismatchException) {
        $what === 'rebindEscrowAdmin'
            ? ok('rebindEscrowAdmin() on a row that does not parse: EscrowEnvelopeMismatchException')
            : ko('hasEscrow() on a row that does not parse raised');
    } catch (Throwable $e) {
        ko("{$what}() on a row that does not parse raised a bare error", get_class($e));
    }
}

$kWa = new BenchKeeper(delay: 3600);
$kWb = new BenchKeeper(delay: 3600);
$kWc = new BenchKeeper(delay: 3600);
$wDb = new SqliteAdapter('sqlite::memory:');
benchAdminRecorded($wDb, $admin['publicKey']);
$wade = (new SelfDataGuard($wDb, $blindKey, keeper: $kWa, pepper: benchPepper(), forms: \Pierroons\SelfDataGuard\Vault\PepperForms::LayeredOnly, throttle: new \Pierroons\SelfDataGuard\Throttle\NoThrottle()))->register('wade', 'motdepasse-wade-01');
(new SelfDataGuard($wDb, $blindKey, keeper: $kWa, pepper: benchPepper(), forms: \Pierroons\SelfDataGuard\Vault\PepperForms::LayeredOnly, throttle: new \Pierroons\SelfDataGuard\Throttle\NoThrottle()))->setEscrowFields($wade, $admin['publicKey'], ['contact' => 'wade@example.org']);
SelfDataGuard::changeKeeper($wDb, $kWa, $kWb);
SelfDataGuard::changeKeeper($wDb, $kWb, $kWc);
$kWa->retire($wade->escrowId(), $wade->signEscrowRetirement(KeeperSeal::fingerprint($kWa->publicKeys())));
$kWb->down = true;
$kWc->down = true;
$reads = (new SelfDataGuard($wDb, $blindKey, keeper: $kWc, formerKeepers: [$kWa, $kWb], pepper: benchPepper(), forms: \Pierroons\SelfDataGuard\Vault\PepperForms::LayeredOnly, throttle: new \Pierroons\SelfDataGuard\Throttle\NoThrottle()))->escrowReads($wade);
$kWb->down = false;
$kWc->down = false;
$silentPrints = array_column($reads['unanswered'], 'keeper');
$reads['reason'] === 'retired' && in_array(KeeperSeal::fingerprint($kWb->publicKeys()), $silentPrints, true)
    && in_array(KeeperSeal::fingerprint($kWc->publicKeys()), $silentPrints, true)
    ? ok('two keepers that do not answer: "unanswered" names both, and "retired" is kept for the keeper the row pins')
    : ko('a silent keeper hides "retired", or only one silent keeper is named', json_encode($reads));

$kOa = new BenchKeeper(delay: 3600);
$kOb = new BenchKeeper(delay: 3600);
$oDb = new SqliteAdapter('sqlite::memory:');
benchAdminRecorded($oDb, $admin['publicKey']);
$olaf = (new SelfDataGuard($oDb, $blindKey, keeper: $kOa, pepper: benchPepper(), forms: \Pierroons\SelfDataGuard\Vault\PepperForms::LayeredOnly, throttle: new \Pierroons\SelfDataGuard\Throttle\NoThrottle()))->register('olaf', 'motdepasse-olaf-01');
(new SelfDataGuard($oDb, $blindKey, keeper: $kOa, pepper: benchPepper(), forms: \Pierroons\SelfDataGuard\Vault\PepperForms::LayeredOnly, throttle: new \Pierroons\SelfDataGuard\Throttle\NoThrottle()))->setEscrowFields($olaf, $admin['publicKey'], ['contact' => 'olaf@example.org']);
$olafRow = $oDb->loadEscrow('olaf');
SelfDataGuard::changeKeeper($oDb, $kOa, $kOb);
$kOa->announce($olaf->escrowId(), KeeperSeal::outerOf($olafRow->wrapAdmin), 'olaf', 'LIT-O', 0, 'h');
$dgO = new SelfDataGuard($oDb, $blindKey, keeper: $kOb, formerKeepers: [$kOa], pepper: benchPepper(), forms: \Pierroons\SelfDataGuard\Vault\PepperForms::LayeredOnly, throttle: new \Pierroons\SelfDataGuard\Throttle\NoThrottle());
$kOb->down = true;
try {
    $dgO->objectToEscrowRead($olaf, 'LIT-O');
    ko('an objection recorded by one keeper, the other silent, reported no failure');
} catch (EscrowKeeperException $e) {
    $e->reason === 'objection-partial' && $kOa->objectedTo($hexOf($olaf), 'LIT-O')
        ? ok('an objection recorded by one keeper, another silent: reason "objection-partial", not a failure of the whole')
        : ko('a partial objection reads as a failure of the whole', $e->reason);
}
$kOb->down = false;

$kV = new BenchKeeper(delay: 3600);
$pdoV2 = new PDO('sqlite::memory:');
$vDb = new SqliteAdapter($pdoV2);
benchAdminRecorded($vDb, $admin['publicKey']);
$dgV = new SelfDataGuard($vDb, $blindKey, keeper: $kV, pepper: benchPepper(), forms: \Pierroons\SelfDataGuard\Vault\PepperForms::LayeredOnly, throttle: new \Pierroons\SelfDataGuard\Throttle\NoThrottle());
$vera = $dgV->register('vera', 'motdepasse-vera-01');
$dgV->setEscrowFields($vera, $admin['publicKey'], ['contact' => 'vera@example.org']);
try {
    benchCeremony($vDb, keeper: $kV)->readEscrow('vera', 'LIT-V1', $admin['sealedSecret'], ADMIN_PASS, $admin['publicKey'], BENCH_ESCROW_FIELDS);
} catch (EscrowAnnouncedException) {
}
$veraRow = $pdoV2->query("SELECT wrap_admin, created_at, revision FROM selfdataguard_escrow WHERE user_id = 'vera'")->fetch(PDO::FETCH_ASSOC);
foreach ([
    'wrap_admin not base64'                 => ['wrap_admin', '?', ['n0t-base64!!']],
    'a date that does not parse'            => ['created_at', '?', ['not a date']],
    'a revision that is not an integer'     => ['revision', '?', ['abc']],
    'a revision stored as a blob'           => ['revision', 'CAST(revision AS BLOB)', []],
    'a revision the next write cannot bump' => ['revision', '?', [PHP_INT_MAX]],
] as $what => [$column, $value, $params]) {
    $pdoV2->prepare("UPDATE selfdataguard_escrow SET {$column} = {$value} WHERE user_id = 'vera'")->execute($params);
    try {
        $reads = $dgV->escrowReads($vera);
        $reads['reason'] === 'escrow-replaced' && in_array('LIT-V1', $casesOf($reads['pending']), true)
            ? ok("a row with {$what}: \"escrow-replaced\", and the announcement the keeper holds is shown")
            : ko("a row with {$what} hides what the keeper holds announced", json_encode($reads));
    } catch (Throwable $e) {
        ko("a row with {$what}: escrowReads() threw before asking the keeper", get_class($e));
    }
    try {
        $dgV->setEscrowFields($vera, $admin['publicKey'], ['contact' => 'vera-2@example.org']);
        ko("a row with {$what}: the deposit went through");
    } catch (EscrowEnvelopeMismatchException $e) {
        $e->getPrevious() instanceof UnreadableEscrowException
            ? ok("a row with {$what}: the deposit is refused, EscrowEnvelopeMismatchException, the unreadable row as its cause")
            : ko("a row with {$what}: the deposit is refused without the unreadable row as its cause", get_debug_type($e->getPrevious()));
    } catch (Throwable $e) {
        ko("a row with {$what}: the deposit raised a bare error", get_class($e));
    }
    $pdoV2->prepare("UPDATE selfdataguard_escrow SET {$column} = ? WHERE user_id = 'vera'")->execute([$veraRow[$column]]);
}
$pdoV2->prepare("UPDATE selfdataguard_escrow SET wrap_admin = ? WHERE user_id = 'vera'")->execute(['n0t-base64!!']);
try {
    $dgV->objectToEscrowRead($vera, 'LIT-V1');
    $kV->objectedTo($hexOf($vera), 'LIT-V1')
        ? ok('a row with wrap_admin not base64: the holder objects all the same')
        : ko('a row with wrap_admin not base64: the objection did not reach the keeper');
} catch (Throwable $e) {
    ko('a row with wrap_admin not base64: the holder cannot object', get_class($e));
}
$pdoV2->prepare("UPDATE selfdataguard_escrow SET wrap_admin = ? WHERE user_id = 'vera'")->execute([$veraRow['wrap_admin']]);
$pdoV2->prepare("UPDATE selfdataguard_escrow SET revision = ? WHERE user_id = 'vera'")->execute([PHP_INT_MAX - 1]);
$reads = $dgV->escrowReads($vera);
$reads['reason'] !== 'escrow-replaced'
    ? ok('a revision one below the maximum still reads: the bound refuses only what the next write cannot bump')
    : ko('a revision one below the maximum reads as a row rewritten', json_encode($reads));
$pdoV2->prepare("UPDATE selfdataguard_escrow SET revision = ? WHERE user_id = 'vera'")->execute([$veraRow['revision']]);

/** loadEscrow() raises $raise while it is set: an outage, or a storage that names an unreadable row. */
final class FailingEscrowRead extends DelegatingStorage
{
    public ?Throwable $raise = null;

    public function loadEscrow(string $u): ?EscrowRecord
    {
        return $this->raise === null ? $this->inner->loadEscrow($u) : throw $this->raise;
    }
}
$kT = new BenchKeeper(delay: 3600);
$tInner = new SqliteAdapter('sqlite::memory:');
benchAdminRecorded($tInner, $admin['publicKey']);
$tDb = new FailingEscrowRead($tInner);
$dgT = new SelfDataGuard($tDb, $blindKey, keeper: $kT, pepper: benchPepper(), forms: \Pierroons\SelfDataGuard\Vault\PepperForms::LayeredOnly, throttle: new \Pierroons\SelfDataGuard\Throttle\NoThrottle());
$tess = $dgT->register('tess', 'motdepasse-tess-01');
$dgT->setEscrowFields($tess, $admin['publicKey'], ['contact' => 'tess@example.org']);
try {
    benchCeremony($tInner, keeper: $kT)->readEscrow('tess', 'LIT-T1', $admin['sealedSecret'], ADMIN_PASS, $admin['publicKey'], BENCH_ESCROW_FIELDS);
} catch (EscrowAnnouncedException) {
}
$tDb->raise = new RuntimeException('the storage does not answer');
foreach ([
    'hasEscrow()'             => static fn () => $dgT->hasEscrow($tess),
    'escrowReads()'           => static fn () => $dgT->escrowReads($tess),
    'getEscrowFieldsAsUser()' => static fn () => $dgT->getEscrowFieldsAsUser($tess),
    'setEscrowFields()'       => static fn () => $dgT->setEscrowFields($tess, $admin['publicKey'], ['contact' => 'tess-2@example.org']),
    'rotateEscrow()'          => static fn () => $dgT->rotateEscrow($tess, $admin['publicKey']),
    'sealEscrowToKeeper()'    => static fn () => $dgT->sealEscrowToKeeper($tess, $admin['publicKey']),
    'rebindEscrowAdmin()'     => static fn () => $dgT->rebindEscrowAdmin($tess, $admin['publicKey']),
    'objectToEscrowRead()'    => static fn () => $dgT->objectToEscrowRead($tess, 'LIT-T1'),
] as $call => $run) {
    try {
        $got = $run();
        ko("a storage outage under {$call}: it returned as if the row did not parse", json_encode($got));
    } catch (EscrowEnvelopeMismatchException $e) {
        ko("a storage outage under {$call} reads as an unreadable row: EscrowEnvelopeMismatchException");
    } catch (RuntimeException $e) {
        $e === $tDb->raise
            ? ok("a storage outage under {$call}: the outage itself comes out")
            : ko("a storage outage under {$call} came out as another error", get_class($e) . ': ' . $e->getMessage());
    }
}
$tDb->raise = new UnreadableEscrowException('a column rewritten');
$reads = $dgT->escrowReads($tess);
$reads['reason'] === 'escrow-replaced' && in_array('LIT-T1', $casesOf($reads['pending']), true)
    ? ok('a storage that names an unreadable row: "escrow-replaced", and the announcement the keeper holds is shown')
    : ko('a storage that names an unreadable row: the view does not say it', json_encode($reads));
try {
    $dgT->objectToEscrowRead($tess, 'LIT-T1');
    $kT->objectedTo($hexOf($tess), 'LIT-T1')
        ? ok('a storage that names an unreadable row: the holder objects all the same')
        : ko('a storage that names an unreadable row: the objection did not reach the keeper');
} catch (Throwable $e) {
    ko('a storage that names an unreadable row: the holder cannot object', get_class($e));
}
try {
    $dgT->setEscrowFields($tess, $admin['publicKey'], ['contact' => 'tess-2@example.org']);
    ko('a storage that names an unreadable row: the deposit went through');
} catch (EscrowEnvelopeMismatchException $e) {
    $e->getPrevious() === $tDb->raise
        ? ok('a storage that names an unreadable row: the deposit is refused, EscrowEnvelopeMismatchException, with it as its cause')
        : ko('a storage that names an unreadable row: the deposit is refused without it as its cause');
}
$tDb->raise = null;

$typed = static fn (int $revision): int => $revision;
try {
    EscrowRecord::parse('tess', static fn () => $typed('abc'));
    ko('EscrowRecord::parse(): a TypeError in the build came out as a record');
} catch (UnreadableEscrowException $e) {
    $e->getPrevious() instanceof TypeError
        ? ok('EscrowRecord::parse(): a TypeError in the build — a value of the wrong shape — comes out as UnreadableEscrowException')
        : ko('EscrowRecord::parse(): the TypeError is not kept as the cause', get_debug_type($e->getPrevious()));
} catch (TypeError) {
    ko('EscrowRecord::parse(): a TypeError in the build comes out bare: the library takes it for an outage');
}
$named = new UnreadableEscrowException('raised by the build itself');
try {
    EscrowRecord::parse('tess', static fn () => throw $named);
} catch (UnreadableEscrowException $e) {
    $e === $named
        ? ok('EscrowRecord::parse(): an UnreadableEscrowException the build raises comes out as it is')
        : ko('EscrowRecord::parse(): an UnreadableEscrowException the build raises is wrapped again');
}
try {
    EscrowRecord::parse('tess', static fn () => throw new ValueError('a value out of range'));
    ko('EscrowRecord::parse(): a ValueError in the build came out as a record');
} catch (UnreadableEscrowException $e) {
    $e->getPrevious() instanceof ValueError && str_contains($e->getMessage(), 'ValueError')
        ? ok('EscrowRecord::parse(): a ValueError in the build comes out as UnreadableEscrowException, its class named')
        : ko('EscrowRecord::parse(): a ValueError is not kept, or not named, as the cause', $e->getMessage());
} catch (ValueError) {
    ko('EscrowRecord::parse(): a ValueError in the build comes out bare');
}
try {
    EscrowRecord::parse('tess', static fn () => throw new ArgumentCountError('a key missing from a spread row'));
    ko('EscrowRecord::parse(): an ArgumentCountError in the build came out as a record');
} catch (UnreadableEscrowException $e) {
    str_contains($e->getMessage(), 'ArgumentCountError')
        ? ok('EscrowRecord::parse(): an ArgumentCountError — a key missing from a spread row — comes out as UnreadableEscrowException, its class named')
        : ko('EscrowRecord::parse(): an ArgumentCountError is not named as the cause', $e->getMessage());
} catch (ArgumentCountError) {
    ko('EscrowRecord::parse(): an ArgumentCountError comes out bare: the holder loses the view and the objection');
}

/** createEscrow() always finds an escrow there, as a trigger could make it; past a bound it fails, so that a deposit that does not stop fails the bench instead of hanging it. */
final class AlwaysExistsEscrow extends DelegatingStorage
{
    public int $creations = 0;

    public function createEscrow(VaultGeneration $generation, EscrowRecord $record): void
    {
        if (++$this->creations > 10) {
            throw new RuntimeException('createEscrow() called more than ten times: the deposit does not stop');
        }
        throw new EscrowExistsException("An escrow already exists for '{$record->userId}'");
    }
}
$xDb = new AlwaysExistsEscrow($xDbPlain = new SqliteAdapter('sqlite::memory:'));
benchAdminRecorded($xDbPlain, $admin['publicKey']);
$dgX = new SelfDataGuard($xDb, $blindKey, keeper: $keeper, pepper: benchPepper(), forms: \Pierroons\SelfDataGuard\Vault\PepperForms::LayeredOnly, throttle: new \Pierroons\SelfDataGuard\Throttle\NoThrottle());
$xena = $dgX->register('xena', 'motdepasse-xena-01');
try {
    $dgX->setEscrowFields($xena, $admin['publicKey'], ['contact' => 'xena@example.org']);
    ko('a first deposit whose escrow keeps appearing went through');
} catch (StaleEscrowException) {
    $xDb->creations === 3
        ? ok('a first deposit whose escrow keeps appearing stops after three attempts, StaleEscrowException')
        : ko('a first deposit whose escrow keeps appearing stopped after another number of attempts', (string) $xDb->creations);
} catch (RuntimeException $e) {
    ko('a first deposit whose escrow keeps appearing does not stop', $e->getMessage());
}

/** rotateEscrow() always finds the envelope replaced since it was read; past a bound it fails, so that a deposit that does not stop fails the bench instead of hanging it. */
final class AlwaysStaleRotation extends DelegatingStorage
{
    public int $rotations = 0;

    public function rotateEscrow(VaultGeneration $generation, EscrowRecord $record, array $fields): void
    {
        if (++$this->rotations > 10) {
            throw new RuntimeException('rotateEscrow() called more than ten times: the deposit does not stop');
        }
        throw new StaleEscrowException("The escrow of '{$record->userId}' was replaced since this record was read");
    }
}
$sInner = new SqliteAdapter('sqlite::memory:');
benchAdminRecorded($sInner, $admin['publicKey']);
$sDb = new AlwaysStaleRotation($sInner);
$yara = (new SelfDataGuard($sInner, $blindKey, keeper: $keeper, pepper: benchPepper(), forms: \Pierroons\SelfDataGuard\Vault\PepperForms::LayeredOnly, throttle: new \Pierroons\SelfDataGuard\Throttle\NoThrottle()))->register('yara', 'motdepasse-yara-01');
(new SelfDataGuard($sInner, $blindKey, keeper: $keeper, pepper: benchPepper(), forms: \Pierroons\SelfDataGuard\Vault\PepperForms::LayeredOnly, throttle: new \Pierroons\SelfDataGuard\Throttle\NoThrottle()))->setEscrowFields($yara, $admin['publicKey'], ['contact' => 'yara@example.org']);
try {
    (new SelfDataGuard($sDb, $blindKey, keeper: $keeper, pepper: benchPepper(), forms: \Pierroons\SelfDataGuard\Vault\PepperForms::LayeredOnly, throttle: new \Pierroons\SelfDataGuard\Throttle\NoThrottle()))->setEscrowFields($yara, $admin['publicKey'], ['contact' => 'yara-2@example.org']);
    ko('a deposit whose envelope is always replaced meanwhile went through');
} catch (StaleEscrowException $e) {
    $sDb->rotations === 3 && str_contains($e->getMessage(), 'was replaced since this record was read')
        ? ok('a deposit whose envelope is always replaced meanwhile stops after three attempts, with the storage\'s StaleEscrowException')
        : ko('a deposit whose envelope is always replaced meanwhile does not stop on its own bound', $sDb->rotations . ': ' . $e->getMessage());
} catch (RuntimeException $e) {
    ko('a deposit whose envelope is always replaced meanwhile does not stop', $e->getMessage());
}

/** Another writer always wins the record of former keepers; past a bound it fails instead of hanging the bench. */
final class FormersKeepChanging extends DelegatingStorage
{
    public int $claims = 0;

    public function claimSetting(string $n, string $v): string
    {
        if ($n !== SelfDataGuard::SETTING_FORMER_KEEPERS) {
            return $this->inner->claimSetting($n, $v);
        }
        if (++$this->claims > 10) {
            throw new RuntimeException('the record of former keepers was claimed more than ten times: the deposit does not stop');
        }
        return '[]';
    }
}
$fDb = new FormersKeepChanging($fDbPlain = new SqliteAdapter('sqlite::memory:'));
benchAdminRecorded($fDbPlain, $admin['publicKey']);
$fDg = new SelfDataGuard($fDb, $blindKey, keeper: $keeper, formerKeepers: [new BenchKeeper()], pepper: benchPepper(), forms: \Pierroons\SelfDataGuard\Vault\PepperForms::LayeredOnly, throttle: new \Pierroons\SelfDataGuard\Throttle\NoThrottle());
$zack = $fDg->register('zack', 'motdepasse-zack-01');
try {
    $fDg->setEscrowFields($zack, $admin['publicKey'], ['contact' => 'zack@example.org']);
    ko('a deposit whose record of former keepers keeps changing went through');
} catch (EscrowKeeperException $e) {
    $e->reason === 'keeper-failed' && $fDb->claims === 3
        ? ok('a record of former keepers that keeps changing: the deposit stops after three attempts, keeper-failed')
        : ko('a record of former keepers that keeps changing: refused otherwise', $e->reason . ' after ' . $fDb->claims);
} catch (RuntimeException $e) {
    ko('a deposit whose record of former keepers keeps changing does not stop', $e->getMessage());
}

$kVb = new BenchKeeper(delay: 3600);
$pdoVb = new PDO('sqlite::memory:');
$vbDb = new SqliteAdapter($pdoVb);
benchAdminRecorded($vbDb, $admin['publicKey']);
$dgVb = new SelfDataGuard($vbDb, $blindKey, keeper: $kVb, pepper: benchPepper(), forms: \Pierroons\SelfDataGuard\Vault\PepperForms::LayeredOnly, throttle: new \Pierroons\SelfDataGuard\Throttle\NoThrottle());
$vince = $dgVb->register('vince', 'motdepasse-vince-01');
$dgVb->setEscrowFields($vince, $admin['publicKey'], ['contact' => 'vince@example.org']);
$pdoVb->exec("DELETE FROM selfdataguard_escrow WHERE user_id = 'vince'");
$reads = $dgVb->escrowReads($vince);
!$reads['established'] && $reads['reason'] === 'escrow-replaced' && !$reads['reseal']
    ? ok('the row deleted, its fields kept, no read held anywhere: "escrow-replaced", not "established"')
    : ko('the row deleted, its fields kept: the view says established while the fields refuse', json_encode($reads));

$kNa = new BenchKeeper(delay: 3600);
$kNb = new BenchKeeper(delay: 3600);
$nDb = new SqliteAdapter('sqlite::memory:');
benchAdminRecorded($nDb, $admin['publicKey']);
$nils = (new SelfDataGuard($nDb, $blindKey, pepper: benchPepper(), forms: \Pierroons\SelfDataGuard\Vault\PepperForms::LayeredOnly, throttle: new \Pierroons\SelfDataGuard\Throttle\NoThrottle()))->register('nils', 'motdepasse-nils-01');
(new SelfDataGuard($nDb, $blindKey, pepper: benchPepper(), forms: \Pierroons\SelfDataGuard\Vault\PepperForms::LayeredOnly, throttle: new \Pierroons\SelfDataGuard\Throttle\NoThrottle()))->setEscrowFields($nils, $admin['publicKey'], ['contact' => 'nils@example.org']);
benchCeremony($nDb, keeper: $kNa)->sealToKeeper('nils');
SelfDataGuard::changeKeeper($nDb, $kNa, $kNb);
$kNa->down = true;
$reads = (new SelfDataGuard($nDb, $blindKey, keeper: $kNb, formerKeepers: [$kNa], pepper: benchPepper(), forms: \Pierroons\SelfDataGuard\Vault\PepperForms::LayeredOnly, throttle: new \Pierroons\SelfDataGuard\Throttle\NoThrottle()))->escrowReads($nils);
$kNa->down = false;
$reads['reason'] === 'not-pinned' && in_array(KeeperSeal::fingerprint($kNa->publicKeys()), array_column($reads['unanswered'], 'keeper'), true)
    ? ok('a row the operator\'s pass sealed, a former keeper silent: "not-pinned" is kept, and "unanswered" names the silent one')
    : ko('a silent keeper hides that the row was sealed by the pass', json_encode($reads));

final class HookedSettings extends DelegatingStorage
{
    /** @var array<string, int> */
    public array $reads = [];

    /** @var array<string, array{0: int, 1: callable}> name => [the read it fires on, what it runs] */
    public array $onRead = [];

    /** @var (callable(): void)|null runs once, before the first replaceSetting() */
    public $beforeReplace = null;

    public function loadSetting(string $name): ?string
    {
        $this->reads[$name] = ($this->reads[$name] ?? 0) + 1;
        if (isset($this->onRead[$name]) && $this->onRead[$name][0] === $this->reads[$name]) {
            $run = $this->onRead[$name][1];
            unset($this->onRead[$name]);
            $run();
        }
        return $this->inner->loadSetting($name);
    }

    public function replaceSetting(string $name, string $expected, string $value): bool
    {
        if ($this->beforeReplace !== null) {
            $run = $this->beforeReplace;
            $this->beforeReplace = null;
            $run();
        }
        return $this->inner->replaceSetting($name, $expected, $value);
    }
}
$kHa = new BenchKeeper();
$kHb = new BenchKeeper();
$hInner = new SqliteAdapter('sqlite::memory:');
benchAdminRecorded($hInner, $admin['publicKey']);
$hDb = new HookedSettings($hInner);
$hugo = (new SelfDataGuard($hInner, $blindKey, keeper: $kHa, pepper: benchPepper(), forms: \Pierroons\SelfDataGuard\Vault\PepperForms::LayeredOnly, throttle: new \Pierroons\SelfDataGuard\Throttle\NoThrottle()))->register('hugo', 'motdepasse-hugo-01');
SelfDataGuard::changeKeeper($hInner, $kHa, $kHb);
$printHa = KeeperSeal::fingerprint($kHa->publicKeys());
$hDb->reads = [];
$hDb->onRead[SelfDataGuard::SETTING_FORMER_KEEPERS] = [2, static fn () => SelfDataGuard::forgetFormerKeeper($hInner, $printHa)];
try {
    (new SelfDataGuard($hDb, $blindKey, keeper: $kHb, formerKeepers: [$kHa], pepper: benchPepper(), forms: \Pierroons\SelfDataGuard\Vault\PepperForms::LayeredOnly, throttle: new \Pierroons\SelfDataGuard\Throttle\NoThrottle()))->setEscrowFields($hugo, $admin['publicKey'], ['contact' => 'hugo@example.org']);
    ko('a deposit under way when the operator forgot its former keeper went through');
} catch (EscrowKeeperException $e) {
    !in_array($printHa, KeeperSeal::formerPrints($hInner->loadSetting(SelfDataGuard::SETTING_FORMER_KEEPERS)), true)
        ? ok('a deposit under way when the operator forgets its former keeper is refused, and does not write the keeper back')
        : ko('a deposit under way wrote the forgotten keeper back among the former ones', $e->getMessage());
}

$kJa = new BenchKeeper();
$kJc = new BenchKeeper();
$jInner = new SqliteAdapter('sqlite::memory:');
benchAdminRecorded($jInner, $admin['publicKey']);
$jDb = new HookedSettings($jInner);
(new SelfDataGuard($jInner, $blindKey, keeper: $kJa, pepper: benchPepper(), forms: \Pierroons\SelfDataGuard\Vault\PepperForms::LayeredOnly, throttle: new \Pierroons\SelfDataGuard\Throttle\NoThrottle()))->register('jade', 'motdepasse-jade-01');
$printJa = KeeperSeal::fingerprint($kJa->publicKeys());
$printJc = KeeperSeal::fingerprint($kJc->publicKeys());
$jInner->claimSetting(SelfDataGuard::SETTING_FORMER_KEEPERS, json_encode([$printJa]));
$jDb->beforeReplace = static function () use ($jInner, $printJa, $printJc): void {
    $jInner->replaceSetting(SelfDataGuard::SETTING_FORMER_KEEPERS, json_encode([$printJa]), json_encode([$printJa, $printJc]));
};
try {
    SelfDataGuard::changeKeeper($jDb, $kJa, $kJc);
    ko('changeKeeper() promoted a keeper a deposit wrote among the former ones while it checked');
} catch (InvalidArgumentException) {
    $jInner->loadSetting(SelfDataGuard::SETTING_KEEPER) === $printJa
        ? ok('a deposit that writes the coming keeper among the former ones while changeKeeper() checks: the change is refused')
        : ko('changeKeeper() refused, but changed the keeper');
}

$kKa = new BenchKeeper();
$kKc = new BenchKeeper();
$kInner = new SqliteAdapter('sqlite::memory:');
benchAdminRecorded($kInner, $admin['publicKey']);
$kDb = new HookedSettings($kInner);
$karl = (new SelfDataGuard($kInner, $blindKey, keeper: $kKa, pepper: benchPepper(), forms: \Pierroons\SelfDataGuard\Vault\PepperForms::LayeredOnly, throttle: new \Pierroons\SelfDataGuard\Throttle\NoThrottle()))->register('karl', 'motdepasse-karl-01');
$printKa = KeeperSeal::fingerprint($kKa->publicKeys());
$printKc = KeeperSeal::fingerprint($kKc->publicKeys());
$dryInner = new SqliteAdapter('sqlite::memory:');
benchAdminRecorded($dryInner, $admin['publicKey']);
$dryDb    = new HookedSettings($dryInner);
$dryKarl  = (new SelfDataGuard($dryInner, $blindKey, keeper: $kKa, pepper: benchPepper(), forms: \Pierroons\SelfDataGuard\Vault\PepperForms::LayeredOnly, throttle: new \Pierroons\SelfDataGuard\Throttle\NoThrottle()))->register('karl', 'motdepasse-karl-01');
$dryDg    = new SelfDataGuard($dryDb, $blindKey, keeper: $kKa, formerKeepers: [new BenchKeeper()], pepper: benchPepper(), forms: \Pierroons\SelfDataGuard\Vault\PepperForms::LayeredOnly, throttle: new \Pierroons\SelfDataGuard\Throttle\NoThrottle());
$dryDb->reads = [];
$dryDg->setEscrowFields($dryKarl, $admin['publicKey'], ['contact' => 'karl@example.org']);
$lastKeeperRead = $dryDb->reads[SelfDataGuard::SETTING_KEEPER] ?? 0;
$dgK = new SelfDataGuard($kDb, $blindKey, keeper: $kKa, formerKeepers: [$kKc], pepper: benchPepper(), forms: \Pierroons\SelfDataGuard\Vault\PepperForms::LayeredOnly, throttle: new \Pierroons\SelfDataGuard\Throttle\NoThrottle());
$kDb->reads = [];
$kDb->onRead[SelfDataGuard::SETTING_KEEPER] = [$lastKeeperRead, static fn () => $kInner->replaceSetting(SelfDataGuard::SETTING_KEEPER, $printKa, $printKc)];
try {
    $dgK->setEscrowFields($karl, $admin['publicKey'], ['contact' => 'karl@example.org']);
    ko('a deposit retired the escrow at a keeper that became the database\'s keeper meanwhile');
} catch (EscrowKeeperException $e) {
    !isset($kKc->retired[$hexOf($karl)])
        ? ok('a keeper given as former that becomes the database\'s keeper during the deposit: refused before any retirement')
        : ko('the deposit retired the escrow at the new keeper before refusing', $e->getMessage());
}

$kLa = new BenchKeeper();
$kLc = new BenchKeeper();
$kLd = new BenchKeeper();
$lInner = new SqliteAdapter('sqlite::memory:');
benchAdminRecorded($lInner, $admin['publicKey']);
$lise = (new SelfDataGuard($lInner, $blindKey, keeper: $kLa, pepper: benchPepper(), forms: \Pierroons\SelfDataGuard\Vault\PepperForms::LayeredOnly, throttle: new \Pierroons\SelfDataGuard\Throttle\NoThrottle()))->register('lise', 'motdepasse-lise-01');
(new SelfDataGuard($lInner, $blindKey, keeper: $kLa, formerKeepers: [$kLc], pepper: benchPepper(), forms: \Pierroons\SelfDataGuard\Vault\PepperForms::LayeredOnly, throttle: new \Pierroons\SelfDataGuard\Throttle\NoThrottle()))->setEscrowFields($lise, $admin['publicKey'], ['contact' => 'lise@example.org']);
$printLa = KeeperSeal::fingerprint($kLa->publicKeys());
$printLc = KeeperSeal::fingerprint($kLc->publicKeys());
$lInner->replaceSetting(SelfDataGuard::SETTING_FORMER_KEEPERS, json_encode([$printLc]), json_encode([$printLc, $printLa]));
$lInner->replaceSetting(SelfDataGuard::SETTING_KEEPER, $printLa, $printLc);
$lFormers = static fn (): string => (string) $lInner->loadSetting(SelfDataGuard::SETTING_FORMER_KEEPERS);
$lHeld = $lFormers();
try {
    SelfDataGuard::forgetFormerKeeper($lInner, $printLc);
    ko('forgetFormerKeeper() forgot the database\'s keeper');
} catch (InvalidArgumentException) {
    $lFormers() === $lHeld && $lInner->loadSetting(SelfDataGuard::SETTING_FORGOTTEN_KEEPERS) === null
        ? ok('after the race, forgetFormerKeeper() on the database\'s keeper is refused, nothing changed')
        : ko('forgetFormerKeeper() refused the database\'s keeper, but changed a record');
}
try {
    SelfDataGuard::changeKeeper($lInner, $kLc, $kLd);
    $dgL = new SelfDataGuard($lInner, $blindKey, keeper: $kLd, formerKeepers: [$kLa, $kLc], pepper: benchPepper(), forms: \Pierroons\SelfDataGuard\Vault\PepperForms::LayeredOnly, throttle: new \Pierroons\SelfDataGuard\Throttle\NoThrottle());
    $dgL->setEscrowFields($lise, $admin['publicKey'], ['contact' => 'lise-2@example.org']);
    $reads = $dgL->escrowReads($lise);
    $reads['established'] && $reads['keeper'] === KeeperSeal::fingerprint($kLd->publicKeys())
        ? ok('after the race, changeKeeper() to a keeper the database never had: the deposit goes through, the escrow re-sealed to it')
        : ko('after the race and a change of keeper, the escrow is not re-sealed to the new keeper', json_encode($reads));
} catch (Throwable $e) {
    ko('after the race, changeKeeper() to a keeper the database never had does not get the deposits through', get_class($e) . ': ' . $e->getMessage());
}

// -----------------------------------------------------------------------------

section('A deposit landing between the reads of the envelope and of the fields');

final class DepositBetweenReads extends DelegatingStorage
{
    /** @var (callable(): void)|null */
    public $between = null;

    public function loadEscrowFields(string $u, array $n = []): array
    {
        if ($this->between !== null) {
            $act = $this->between;
            $this->between = null;
            $act();
        }
        return $this->inner->loadEscrowFields($u, $n);
    }
}
$jules = $dg->register('jules', 'motdepasse-jules-01');
$dg->setEscrowFields($jules, $admin['publicKey'], ['contact' => 'jules-secours@example.org']);
$racing = new DepositBetweenReads($storage);
$racingDg = new SelfDataGuard($racing, $blindKey, keeper: $keeper, pepper: benchPepper(), forms: \Pierroons\SelfDataGuard\Vault\PepperForms::LayeredOnly, throttle: new \Pierroons\SelfDataGuard\Throttle\NoThrottle());
$depositMeanwhile = static fn (array $f) => static fn () => $dg->setEscrowFields($jules, $admin['publicKey'], $f);
try {
    $racing->between = $depositMeanwhile(['indice' => 'jules-1']);
    $got = $racingDg->getEscrowFieldsAsUser($jules);
    ksort($got);
    $got === ['contact' => 'jules-secours@example.org', 'indice' => 'jules-1']
        ? ok('getEscrowFieldsAsUser(): read again under one revision — the fields of after the deposit')
        : ko('getEscrowFieldsAsUser() returned fields of two revisions', json_encode($got));
    $racing->between = $depositMeanwhile(['indice' => 'jules-2']);
    $racingDg->setEscrowFields($jules, $admin['publicKey'], ['autre' => 'jules-3']);
    $got = $dg->getEscrowFieldsAsUser($jules);
    ksort($got);
    $got === ['autre' => 'jules-3', 'contact' => 'jules-secours@example.org', 'indice' => 'jules-2']
        ? ok('a deposit read again under one revision keeps the field the other deposit wrote')
        : ko('a deposit lost a field written meanwhile', json_encode($got));
    $racing->between = $depositMeanwhile(['indice' => 'jules-4']);
    $read = benchCeremony($racing, keeper: $keeper)->readEscrow('jules', 'LIT-J1', $admin['sealedSecret'], ADMIN_PASS, $admin['publicKey'], BENCH_ESCROW_FIELDS);
    ($read['indice'] ?? null) === 'jules-4'
        ? ok('the ceremony reads the envelope and the fields under one revision before the keeper')
        : ko('the ceremony read fields of another revision', json_encode($read));
} catch (Throwable $e) {
    ko('a deposit landing between the reads of the envelope and of the fields broke the read', $e->getMessage());
}
$lou = $dg->register('lou', 'motdepasse-lou-01');
$racing->between = static fn () => $dg->setEscrowFields($lou, $admin['publicKey'], ['contact' => 'lou@example.org']);
$reads = $racingDg->escrowReads($lou);
$reads['reason'] !== 'escrow-replaced'
    ? ok('a first deposit landing between the reads of the row and of the fields: the view reads the row again, no false alarm')
    : ko('a first deposit landing between the reads of the row and of the fields: the view says "escrow-replaced"', json_encode($reads));
$lia = $dg->register('lia', 'motdepasse-lia-01');
$racing->between = static fn () => $dg->setEscrowFields($lia, $admin['publicKey'], ['contact' => 'lia@example.org']);
try {
    $got = $racingDg->getEscrowFieldsAsUser($lia);
    $got === ['contact' => 'lia@example.org']
        ? ok('a first deposit landing between the reads of the row and of the fields: the holder\'s read reads the row again and opens them')
        : ko('a first deposit landing between the reads of the row and of the fields: the holder\'s read returned other fields', json_encode($got));
} catch (EscrowEnvelopeMismatchException) {
    ko('a first deposit landing between the reads of the row and of the fields: the holder\'s read says the row was deleted');
}

/** Runs $before once, before the envelope is written: the row changes between a deposit's read and its write. */
final class ChangeBeforeWrite extends DelegatingStorage
{
    /** @var (callable(): void)|null */
    public $before = null;

    public function rotateEscrow(VaultGeneration $generation, EscrowRecord $record, array $fields): void
    {
        if ($this->before !== null) {
            $act = $this->before;
            $this->before = null;
            $act();
        }
        $this->inner->rotateEscrow($generation, $record, $fields);
    }
}
$pdoW = new PDO('sqlite::memory:');
$wInner = new SqliteAdapter($pdoW);
benchAdminRecorded($wInner, $admin['publicKey']);
$wDb = new ChangeBeforeWrite($wInner);
$dgW = new SelfDataGuard($wDb, $blindKey, keeper: $keeper, pepper: benchPepper(), forms: \Pierroons\SelfDataGuard\Vault\PepperForms::LayeredOnly, throttle: new \Pierroons\SelfDataGuard\Throttle\NoThrottle());
$wren = $dgW->register('wren', 'motdepasse-wren-01');
$dgW->setEscrowFields($wren, $admin['publicKey'], ['contact' => 'wren@example.org']);
$wDb->before = static fn () => $pdoW->exec("UPDATE selfdataguard_escrow SET revision = 'abc' WHERE user_id = 'wren'");
try {
    $dgW->setEscrowFields($wren, $admin['publicKey'], ['contact' => 'wren-2@example.org']);
    ko('a row made unreadable between a deposit\'s read and its write: the deposit went through');
} catch (EscrowEnvelopeMismatchException) {
    ok('a row made unreadable between a deposit\'s read and its write: EscrowEnvelopeMismatchException, nothing written');
} catch (Throwable $e) {
    ko('a row made unreadable between a deposit\'s read and its write: the deposit raised a bare error', get_class($e));
}
final class DepositAtEveryRead extends DelegatingStorage
{
    /** @var (callable(): void)|null */
    public $between = null;

    public function loadEscrowFields(string $u, array $n = []): array
    {
        if ($this->between !== null) {
            ($this->between)();
        }
        return $this->inner->loadEscrowFields($u, $n);
    }
}
$stormy = new DepositAtEveryRead($storage);
$stormy->between = $depositMeanwhile(['indice' => 'jules-orage']);
$stormLog = sys_get_temp_dir() . '/sdg-keeper-storm-' . bin2hex(random_bytes(4)) . '.log';
try {
    benchCeremony($stormy, logPath: $stormLog, keeper: $keeper)->readEscrow('jules', 'LIT-J2', $admin['sealedSecret'], ADMIN_PASS, $admin['publicKey'], BENCH_ESCROW_FIELDS);
    ko('a ceremony under deposits that never stop read anyway');
} catch (StaleEscrowException) {
    $last = logEntries($stormLog);
    (end($last)['event']['reason'] ?? null) === 'stale-escrow'
        ? ok('deposits that keep landing: the ceremony gives up after its attempts, and the log says stale-escrow — not open-failed')
        : ko('the log does not name the race', json_encode(end($last)));
}
$stormy->between = null;
@unlink($stormLog);

// -----------------------------------------------------------------------------

section('The file keeper of the benches, under processes that call it at once');

$raceWork = sys_get_temp_dir() . '/sdg-keeper-race-' . bin2hex(random_bytes(4));
mkdir($raceWork);
$raceKeeper = new FileBenchKeeper("{$raceWork}/keeper.json");
$raceSecret = sodium_crypto_sign_secretkey(sodium_crypto_sign_keypair());
$raceId     = KeeperSeal::escrowIdFor(sodium_crypto_sign_publickey_from_secretkey($raceSecret));
$raceOuter  = KeeperSeal::outerOf(KeeperSeal::wrap($raceId, 'race', sodium_crypto_sign_publickey_from_secretkey($raceSecret), random_bytes(80), $raceKeeper->publicKeys()['box']));
file_put_contents("{$raceWork}/child.php", sprintf(
    "<?php\nrequire %s;\nrequire_once %s;\n[, \$file, \$id, \$outer, \$proc] = \$argv;\n\$k = new FileBenchKeeper(\$file);\n"
    . "for (\$i = 0; \$i < 25; \$i++) {\n    \$k->announce(hex2bin(\$id), hex2bin(\$outer), 'race', \"R-{\$proc}-{\$i}\", 0, 'h');\n}\n",
    var_export(__DIR__ . '/../src/autoload.php', true),
    var_export(__DIR__ . '/keeper_fixture.php', true)
));
$children = [];
foreach (range(1, 8) as $proc) {
    $children[] = proc_open([PHP_BINARY, "{$raceWork}/child.php", "{$raceWork}/keeper.json", bin2hex($raceId), bin2hex($raceOuter), (string) $proc], [], $pipes);
}
$raceRc = array_map('proc_close', $children);
$raced = count((new FileBenchKeeper("{$raceWork}/keeper.json"))->pending);
$raceRc === array_fill(0, 8, 0) && $raced === 200
    ? ok('eight processes announcing at once on one file keeper: 200 announcements, none lost')
    : ko('the file keeper lost announcements made at once', "{$raced} of 200, exit codes " . implode(',', $raceRc));
array_map('unlink', glob("{$raceWork}/*") ?: []);
rmdir($raceWork);

// -----------------------------------------------------------------------------

section('The holder\'s consent: signed from the session, recorded by the keeper, read by the ceremony under OpenWithConsent');

$cKeeper   = new BenchKeeper(delay: 3600);
$cDb       = new SqliteAdapter('sqlite::memory:');
benchAdminRecorded($cDb, $admin['publicKey']);
$cDg       = new SelfDataGuard($cDb, $blindKey, keeper: $cKeeper, pepper: benchPepper(), forms: \Pierroons\SelfDataGuard\Vault\PepperForms::LayeredOnly, throttle: new \Pierroons\SelfDataGuard\Throttle\NoThrottle());
$cLog      = sys_get_temp_dir() . '/sdg-keeper-consent-' . bin2hex(random_bytes(4)) . '.log';
$cCeremony = benchCeremony($cDb, Verdict::OpenWithConsent, logPath: $cLog, keeper: $cKeeper);
$dana      = $cDg->register('dana', 'motdepasse-dana-01');
$cDg->setEscrowFields($dana, $admin['publicKey'], ['contact' => 'dana-secours@example.org']);
$danaId    = $dana->escrowId();
try {
    $cCeremony->readEscrow('dana', 'LIT-CS', $admin['sealedSecret'], ADMIN_PASS, $admin['publicKey'], BENCH_ESCROW_FIELDS);
    ko('under OpenWithConsent, a read was unsealed at once');
} catch (EscrowAnnouncedException) {
    ok('under OpenWithConsent, the read is announced all the same: the holder sees what they are asked to agree to');
} catch (Throwable $e) {
    ko('under OpenWithConsent, the ceremony refused the read before announcing it', get_class($e) . ': ' . $e->getMessage());
}
$cKeeper->dueNow(bin2hex($danaId), 'LIT-CS');
try {
    $cCeremony->readEscrow('dana', 'LIT-CS', $admin['sealedSecret'], ADMIN_PASS, $admin['publicKey'], BENCH_ESCROW_FIELDS);
    ko('once due, a read the holder did not consent to went through');
} catch (EscrowKeeperException $e) {
    $last = logEntries($cLog);
    $e->reason === 'consent-missing' && ($cKeeper->releases[bin2hex($danaId)] ?? []) === []
        && (end($last)['event']['reason'] ?? null) === 'consent-missing'
        ? ok('once due, a read the holder did not consent to is refused before the keeper hands anything back: consent-missing, logged')
        : ko('refused, but not as consent-missing before any release', json_encode([$e->reason, $cKeeper->releases, end($last)['event'] ?? null]));
}
$stranger = sodium_crypto_sign_keypair();
try {
    $cKeeper->consent($danaId, 'LIT-CS', KeeperSeal::token(
        KeeperSeal::consentMessage($danaId, 'LIT-CS', KeeperSeal::fingerprint($cKeeper->publicKeys())),
        sodium_crypto_sign_secretkey($stranger)
    ));
    ko('the keeper took a consent signed under another key than the escrow\'s');
} catch (RuntimeException) {
    !$cKeeper->consentedTo(bin2hex($danaId), 'LIT-CS')
        ? ok('a consent under another key than the escrow\'s is refused: the administrator cannot consent in the holder\'s place')
        : ko('refused, yet recorded');
}
try {
    $cDg->consentToEscrowRead($dana, 'LIT-CS');
} catch (Throwable $e) {
    ko('consentToEscrowRead() was refused by the keeper the escrow answers to', get_class($e) . ': ' . $e->getMessage());
}
$danaView = $cDg->escrowReads($dana);
$cKeeper->consentedTo(bin2hex($danaId), 'LIT-CS')
    && array_column($danaView['consents'], 'case') === ['LIT-CS']
    && $danaView['consents'][0]['keeper'] === KeeperSeal::fingerprint($cKeeper->publicKeys())
    ? ok('consentToEscrowRead() is recorded by the keeper the escrow answers to, and the holder sees it in the view')
    : ko('the consent did not reach the keeper, or the view does not show it', json_encode($danaView['consents']));
($cCeremony->readEscrow('dana', 'LIT-CS', $admin['sealedSecret'], ADMIN_PASS, $admin['publicKey'], BENCH_ESCROW_FIELDS)['contact'] ?? null) === 'dana-secours@example.org'
    ? ok('with the holder\'s consent attested by the keeper, the same ceremony reads')
    : ko('a consented read did not go through');
try {
    $cCeremony->readEscrow('dana', 'LIT-CS2', $admin['sealedSecret'], ADMIN_PASS, $admin['publicKey'], BENCH_ESCROW_FIELDS);
} catch (EscrowAnnouncedException) {
}
$cKeeper->dueNow(bin2hex($danaId), 'LIT-CS2');
try {
    $cCeremony->readEscrow('dana', 'LIT-CS2', $admin['sealedSecret'], ADMIN_PASS, $admin['publicKey'], BENCH_ESCROW_FIELDS);
    ko('a consent to one case opened another');
} catch (EscrowKeeperException $e) {
    $e->reason === 'consent-missing'
        ? ok('a consent opens its own case, no other')
        : ko('refused, but not as consent-missing', $e->reason);
}
try {
    $cCeremony->readEscrow('dana', 'LIT-CS3', $admin['sealedSecret'], ADMIN_PASS, $admin['publicKey'], BENCH_ESCROW_FIELDS);
} catch (EscrowAnnouncedException) {
}
$cDg->objectToEscrowRead($dana, 'LIT-CS3');
$cDg->consentToEscrowRead($dana, 'LIT-CS3');
$cKeeper->dueNow(bin2hex($danaId), 'LIT-CS3');
try {
    $cCeremony->readEscrow('dana', 'LIT-CS3', $admin['sealedSecret'], ADMIN_PASS, $admin['publicKey'], BENCH_ESCROW_FIELDS);
    ko('a consent given after an objection lifted it');
} catch (EscrowKeeperException) {
    $cKeeper->objectedTo(bin2hex($danaId), 'LIT-CS3')
        ? ok('a consent after an objection lifts nothing: the read stays refused')
        : ko('the objection was lost');
}
$ncDb = new SqliteAdapter('sqlite::memory:');
benchAdminRecorded($ncDb, $admin['publicKey']);
$ncDg = new SelfDataGuard($ncDb, $blindKey, pepper: benchPepper(), forms: \Pierroons\SelfDataGuard\Vault\PepperForms::LayeredOnly, throttle: new \Pierroons\SelfDataGuard\Throttle\NoThrottle());
$eve  = $ncDg->register('eve', 'motdepasse-eve-001');
$ncDg->setEscrowFields($eve, $admin['publicKey'], ['contact' => 'eve-secours@example.org']);
try {
    $ncDg->consentToEscrowRead($eve, 'LIT-NC');
    ko('a façade without keeper took a consent nothing off the machine verifies');
} catch (EscrowKeeperException $e) {
    ko('a façade without keeper refused the consent as a keeper failure', $e->reason);
} catch (RuntimeException) {
    ok('a façade without keeper takes no consent: nothing off the machine would verify it');
}
$ncLog = sys_get_temp_dir() . '/sdg-keeper-noconsent-' . bin2hex(random_bytes(4)) . '.log';
try {
    benchCeremony($ncDb, Verdict::OpenWithConsent, logPath: $ncLog)->readEscrow('eve', 'LIT-NC', $admin['sealedSecret'], ADMIN_PASS, $admin['publicKey'], BENCH_ESCROW_FIELDS);
    ko('OpenWithConsent opened an escrow sealed to the administrator alone');
} catch (EscrowKeeperException $e) {
    $last = logEntries($ncLog);
    $e->reason === 'consent-unverifiable' && (end($last)['event']['reason'] ?? null) === 'consent-unverifiable'
        ? ok('OpenWithConsent opens no escrow sealed to the administrator alone: consent-unverifiable, logged')
        : ko('refused, but not as consent-unverifiable', $e->reason);
}
@unlink($cLog);
@unlink($ncLog);

// A consent serves the escrow row as it stands: none is sent for a row that serves no read.
try {
    $cDg->consentToEscrowRead($cDg->register('fred', 'motdepasse-fred-001'), 'LIT-ABS');
    ko('a consent was sent for an escrow that does not exist');
} catch (EscrowKeeperException $e) {
    $e->reason === 'absent'
        ? ok('a consent for an escrow that does not exist is refused, as absent, before any keeper is asked')
        : ko('a consent for no escrow was refused for another reason', $e->reason);
}
$npDb     = new SqliteAdapter('sqlite::memory:');
benchAdminRecorded($npDb, $admin['publicKey']);
$npKeeper = new BenchKeeper(delay: 3600);
$npBefore = new SelfDataGuard($npDb, $blindKey, pepper: benchPepper(), forms: \Pierroons\SelfDataGuard\Vault\PepperForms::LayeredOnly, throttle: new \Pierroons\SelfDataGuard\Throttle\NoThrottle());
$npBefore->setEscrowFields($npBefore->register('gina', 'motdepasse-gina-001'), $admin['publicKey'], ['contact' => 'gina-secours@example.org']);
benchCeremony($npDb, keeper: $npKeeper)->sealToKeeper('gina');
$npDg = new SelfDataGuard($npDb, $blindKey, keeper: $npKeeper, pepper: benchPepper(), forms: \Pierroons\SelfDataGuard\Vault\PepperForms::LayeredOnly, throttle: new \Pierroons\SelfDataGuard\Throttle\NoThrottle());
$gina = $npDg->loginWithPassword('gina', 'motdepasse-gina-001');
try {
    $npDg->consentToEscrowRead($gina, 'LIT-NP');
    ko('a consent was sent for an escrow the operator\'s pass sealed, which no read of the holder\'s pins yet');
} catch (EscrowKeeperException $e) {
    $e->reason === 'not-pinned' && !$npKeeper->consentedTo(bin2hex($gina->escrowId()), 'LIT-NP')
        ? ok('a consent for a row the operator\'s pass sealed is refused, as not-pinned, and the keeper records nothing')
        : ko('a consent for a not-pinned row was refused for another reason, or recorded', $e->reason);
}

// -----------------------------------------------------------------------------

section('Each comparison is announced on its own: case#cmp-n, its own delay, seen and objected to by the holder');

$mDb     = new SqliteAdapter('sqlite::memory:');
benchAdminRecorded($mDb, $admin['publicKey']);
$mKeeper = new BenchKeeper(delay: 3600);
$mDg     = new SelfDataGuard($mDb, $blindKey, keeper: $mKeeper, pepper: benchPepper(), forms: \Pierroons\SelfDataGuard\Vault\PepperForms::LayeredOnly, throttle: new \Pierroons\SelfDataGuard\Throttle\NoThrottle());
$hana    = $mDg->register('hana', 'motdepasse-hana-001');
$mDg->setEscrowFields($hana, $admin['publicKey'], ['contact' => 'hana-secours@example.org']);
$hanaId  = bin2hex($hana->escrowId());
$mCer    = benchCeremony($mDb, keeper: $mKeeper);
$compare = static fn () => $mCer->compareEscrow('hana', 'CMP', $admin['sealedSecret'], ADMIN_PASS, $admin['publicKey'],
    ['contact' => 'hana-secours@example.org'], \Pierroons\SelfDataGuard\Escrow\Normalization::Exact);
$outcome = static function (callable $call): string {
    try {
        $r = $call();
        return 'answered ' . json_encode(array_map(static fn ($c) => $c->name, $r));
    } catch (EscrowAnnouncedException) {
        return 'announced';
    } catch (Throwable $e) {
        return get_class($e) . ($e instanceof EscrowKeeperException ? " {$e->reason}" : '');
    }
};
$first = $outcome($compare);
$first === 'announced' && $mKeeper->announced($hanaId, 'CMP#cmp-1')
    ? ok('a first comparison is announced as CMP#cmp-1, and answers nothing before its delay')
    : ko('a first comparison was not announced as CMP#cmp-1', $first);
try {
    $mKeeper->dueNow($hanaId, 'CMP#cmp-1');
} catch (Throwable) {
}
$once = $outcome($compare);
$once === 'answered {"contact":"Matches"}'
    ? ok('once due, the comparison answers')
    : ko('the first comparison did not answer once due', $once);
$twice = $outcome($compare);
$twice === 'announced' && $mKeeper->announced($hanaId, 'CMP#cmp-2')
    ? ok('the next comparison is announced as CMP#cmp-2 and waits a delay of its own — the first due date answers one, not thirty')
    : ko('a second comparison answered under the delay of the first', $twice);
$pending = array_column($mDg->escrowReads($hana)['pending'] ?? [], 'case');
in_array('CMP#cmp-2', $pending, true)
    ? ok('the holder sees the comparison pending, under its own case')
    : ko('the holder does not see the pending comparison', json_encode($pending));
$mDg->objectToEscrowRead($hana, 'CMP#cmp-2');
try {
    $mKeeper->dueNow($hanaId, 'CMP#cmp-2');
} catch (Throwable) {
}
$objected = $outcome($compare);
!str_starts_with($objected, 'answered') && $mKeeper->objectedTo($hanaId, 'CMP#cmp-2')
    ? ok('the holder objects to that comparison, and it answers nothing once due')
    : ko('a comparison the holder objected to answered', $objected);
$reserved = $outcome(static fn () => $mCer->readEscrow('hana', 'CMP#cmp-1', $admin['sealedSecret'], ADMIN_PASS, $admin['publicKey'], ['contact']));
$reserved === 'InvalidArgumentException'
    ? ok('a read of a case named like a comparison is refused before anything is logged: it would ride the release of that comparison')
    : ko('a read of CMP#cmp-1 was not refused as such', $reserved);
$long = $outcome(static fn () => $mCer->compareEscrow('hana', str_repeat('L', 120), $admin['sealedSecret'], ADMIN_PASS, $admin['publicKey'],
    ['contact' => 'hana-secours@example.org'], \Pierroons\SelfDataGuard\Escrow\Normalization::Exact));
$long === 'InvalidArgumentException'
    ? ok('a case compared keeps room for its suffix: one of 120 bytes is refused before anything is logged')
    : ko('a case too long for its comparisons\' suffix went on', $long);

// The holder objected to the case: none of its comparisons is announced, before or after any delay.
$outcome(static fn () => $mCer->readEscrow('hana', 'OBJ', $admin['sealedSecret'], ADMIN_PASS, $admin['publicKey'], ['contact']));
$mDg->objectToEscrowRead($hana, 'OBJ');
$cmpObjected = $outcome(static fn () => $mCer->compareEscrow('hana', 'OBJ', $admin['sealedSecret'], ADMIN_PASS, $admin['publicKey'],
    ['contact' => 'hana-secours@example.org'], \Pierroons\SelfDataGuard\Escrow\Normalization::Exact));
str_ends_with($cmpObjected, 'EscrowKeeperException objected') && !$mKeeper->announced($hanaId, 'OBJ#cmp-1')
    ? ok('a comparison of a case the holder objected to is refused, and nothing is announced under it')
    : ko('a comparison of a case the holder objected to went on', $cmpObjected);

/** A keeper, an account and a ceremony of their own, and the comparison of $case on it. */
$cmpBench = static function (BenchKeeper $keeper, string $who) use ($blindKey, $admin): array {
    $db = new SqliteAdapter('sqlite::memory:');
    benchAdminRecorded($db, $admin['publicKey']);
    $dg = new SelfDataGuard($db, $blindKey, keeper: $keeper, pepper: benchPepper(), forms: \Pierroons\SelfDataGuard\Vault\PepperForms::LayeredOnly, throttle: new \Pierroons\SelfDataGuard\Throttle\NoThrottle());
    $vault = $dg->register($who, "motdepasse-{$who}-001");
    $dg->setEscrowFields($vault, $admin['publicKey'], ['contact' => "{$who}-secours@example.org"]);
    $cer = benchCeremony($db, keeper: $keeper);
    $cmp = static fn () => $cer->compareEscrow($who, 'CASE', $admin['sealedSecret'], ADMIN_PASS, $admin['publicKey'],
        ['contact' => "{$who}-secours@example.org"], \Pierroons\SelfDataGuard\Escrow\Normalization::Exact);
    return [bin2hex($vault->escrowId()), $cmp];
};
$race = new ReentrantKeeper(delay: 3600);
[$raceId, $raceCmp] = $cmpBench($race, 'ines');
$outcome($raceCmp);
$race->dueNow($raceId, 'CASE#cmp-1');
$outcome($raceCmp);
$outcome($raceCmp);
$race->dueNow($raceId, 'CASE#cmp-2');
$innerOutcome = '';
$race->hook = static function () use (&$innerOutcome, $outcome, $raceCmp): void {
    $innerOutcome = $outcome($raceCmp);
};
$outerOutcome = $outcome($raceCmp);
(int) str_starts_with($innerOutcome, 'answered') + (int) str_starts_with($outerOutcome, 'answered') === 1
    ? ok('two comparisons at once under one announcement: one answers, the other is refused')
    : ko('two comparisons at once both answered under one announcement', "inner={$innerOutcome} outer={$outerOutcome}");

$partial = new FirstTwoReleasesKeeper(delay: 3600);
[$partId, $partCmp] = $cmpBench($partial, 'jade');
foreach ([1, 2, 3] as $n) {
    $outcome($partCmp);
    $partial->dueNow($partId, "CASE#cmp-{$n}");
    $outcome($partCmp);
}
$fourth = $outcome($partCmp);
!str_starts_with($fourth, 'answered')
    ? ok('under a keeper that attests some releases only, a comparison past them answers nothing without a delay of its own')
    : ko('under a keeper that attests some releases only, a comparison answered under a release already made', $fourth);
foreach ([
    'kim'  => [PendingForgottenKeeper::class, 'attests no announcement once it handed its box back'],
    'lou'  => [ShiftedSeqKeeper::class, 'attests the release at another head than the one of the intention'],
    'maya' => [MuteAfterReleaseKeeper::class, 'does not attest once it handed the box back'],
] as $who => [$class, $what]) {
    $faulty = new $class(delay: 3600);
    [$faultyId, $faultyCmp] = $cmpBench($faulty, $who);
    $outcome($faultyCmp);
    $faulty->dueNow($faultyId, 'CASE#cmp-1');
    $got = $outcome($faultyCmp);
    $got === EscrowKeeperException::class . ' comparison-raced'
        ? ok("a comparison under a keeper that {$what} answers nothing: comparison-raced")
        : ko("a comparison answered, or was refused otherwise, under a keeper that {$what}", $got);
}

// -----------------------------------------------------------------------------

section('A case reference is text: bytes that are not UTF-8 are refused at every door, and the keeper keeps attesting');

// An attestation is JSON: one case reference that is not UTF-8 among the keeper's records made every attest() of the
// escrow fail, for good — no view, no objection, and the next read went through. The holder's own consent, relayed by
// the host as the form gave it, was enough.
$rKeeper = new BenchKeeper(delay: 3600);
$rDb     = new SqliteAdapter('sqlite::memory:');
benchAdminRecorded($rDb, $admin['publicKey']);
$rDg     = new SelfDataGuard($rDb, $blindKey, keeper: $rKeeper, pepper: benchPepper(), forms: \Pierroons\SelfDataGuard\Vault\PepperForms::LayeredOnly, throttle: new \Pierroons\SelfDataGuard\Throttle\NoThrottle());
$rLog    = sys_get_temp_dir() . '/sdg-keeper-caseref-' . bin2hex(random_bytes(4)) . '.log';
$rCer    = benchCeremony($rDb, logPath: $rLog, keeper: $rKeeper);
$rina    = $rDg->register('rina', 'motdepasse-rina-01');
$rDg->setEscrowFields($rina, $admin['publicKey'], ['contact' => 'rina-secours@example.org']);
$rId     = $rina->escrowId();
$rRow    = $rDb->loadEscrow('rina');
$rOuter  = KeeperSeal::outerOf($rRow->wrapAdmin);
foreach (['bytes that are not UTF-8' => "\xC3", 'an empty reference' => '', 'a control character' => "D-1\n", 'more than 128 bytes' => str_repeat('d', 129)] as $what => $bad) {
    try {
        $rDg->consentToEscrowRead($rina, $bad);
        ko("consentToEscrowRead() took {$what}");
    } catch (InvalidArgumentException) {
        ok("consentToEscrowRead() refuses {$what}, before the keeper is asked");
    } catch (Throwable $e) {
        ko("consentToEscrowRead() did not refuse {$what} as such", get_class($e));
    }
}
($rKeeper->consents[bin2hex($rId)] ?? []) === []
    ? ok('the keeper holds no consent: nothing reached it')
    : ko('a consent reached the keeper', json_encode(array_map('bin2hex', array_column($rKeeper->consents[bin2hex($rId)], 'case'))));
try {
    $rDg->objectToEscrowRead($rina, "\xFF");
    ko('objectToEscrowRead() took bytes that are not UTF-8');
} catch (InvalidArgumentException) {
    ok('objectToEscrowRead() refuses bytes that are not UTF-8');
} catch (Throwable $e) {
    ko('objectToEscrowRead() did not refuse bytes that are not UTF-8 as such', get_class($e) . ': ' . $e->getMessage());
}
$rLines = count(logEntries($rLog));
try {
    $rCer->readEscrow('rina', "D-\xFF", $admin['sealedSecret'], ADMIN_PASS, $admin['publicKey'], BENCH_ESCROW_FIELDS);
    ko('the ceremony took a case reference that is not UTF-8');
} catch (InvalidArgumentException) {
    count(logEntries($rLog)) === $rLines
        ? ok('the ceremony refuses a case reference that is not UTF-8 before its arbiter and its log')
        : ko('refused, but after writing to the log');
} catch (Throwable $e) {
    ko('the ceremony did not refuse a case reference that is not UTF-8 as such', get_class($e) . ': ' . $e->getMessage());
}
try {
    $rKeeper->announce($rId, $rOuter, 'rina', "\xFF", 1, 'h');
    ko('the bench keeper took an announcement under bytes that are not UTF-8');
} catch (InvalidArgumentException) {
    ok('the bench keeper refuses an announcement under bytes that are not UTF-8: the administrator who reaches it directly cannot poison the attestation');
} catch (Throwable $e) {
    ko('the bench keeper did not refuse bytes that are not UTF-8 as such', get_class($e) . ': ' . $e->getMessage());
}
$rView = $rDg->escrowReads($rina);
$rView['established'] === true && $rView['reason'] === null
    ? ok('the holder\'s view still reads: the keeper attests')
    : ko('the holder\'s view no longer reads', json_encode($rView));
try {
    $rCer->readEscrow('rina', 'LIT-REF', $admin['sealedSecret'], ADMIN_PASS, $admin['publicKey'], BENCH_ESCROW_FIELDS);
} catch (Throwable) {
}
try {
    $rDg->objectToEscrowRead($rina, 'LIT-REF');
    $rKeeper->objectedTo(bin2hex($rId), 'LIT-REF')
        ? ok('the holder still objects to a read announced after the refusals')
        : ko('the objection was not recorded');
} catch (Throwable $e) {
    ko('the holder could not object after the refusals', get_class($e) . ': ' . $e->getMessage());
}

// A keeper of the host wider than the façade: the holder objects to what it shows pending, whatever the rule says.
$lKeeper = new LooseCaseKeeper(delay: 3600);
$lDb     = new SqliteAdapter('sqlite::memory:');
benchAdminRecorded($lDb, $admin['publicKey']);
$lDg     = new SelfDataGuard($lDb, $blindKey, keeper: $lKeeper, pepper: benchPepper(), forms: \Pierroons\SelfDataGuard\Vault\PepperForms::LayeredOnly, throttle: new \Pierroons\SelfDataGuard\Throttle\NoThrottle());
$lisa    = $lDg->register('lisa', 'motdepasse-lisa-01');
$lDg->setEscrowFields($lisa, $admin['publicKey'], ['contact' => 'lisa-secours@example.org']);
$lId     = $lisa->escrowId();
$lOuter  = KeeperSeal::outerOf($lDb->loadEscrow('lisa')->wrapAdmin);
foreach (['137 bytes' => 'D-' . str_repeat('l', 135), 'a C1 control character' => "D-\u{85}-1"] as $what => $case) {
    $lKeeper->announce($lId, $lOuter, 'lisa', $case, 1, 'h');
    try {
        $lDg->objectToEscrowRead($lisa, $case);
        $lKeeper->dueNow(bin2hex($lId), $case);
        try {
            $lKeeper->release($lId, $lOuter, $case, 1, 'h');
            $held = false;
        } catch (RuntimeException) {
            $held = true;
        }
        $lKeeper->objectedTo(bin2hex($lId), $case) && $held
            ? ok("a read announced under {$what} by a keeper wider than the façade: the holder objects, and the box stays")
            : ko("a read announced under {$what}: the objection did not hold");
    } catch (Throwable $e) {
        ko("a read announced under {$what} by a keeper wider than the façade could not be objected to", get_class($e) . ': ' . $e->getMessage());
    }
}

// A keeper that takes the empty reference shows it pending: the holder objects to it as to any other.
$eKeeper = new AnyBytesCaseKeeper(delay: 3600);
$eDb     = new SqliteAdapter('sqlite::memory:');
benchAdminRecorded($eDb, $admin['publicKey']);
$eDg     = new SelfDataGuard($eDb, $blindKey, keeper: $eKeeper, pepper: benchPepper(), forms: \Pierroons\SelfDataGuard\Vault\PepperForms::LayeredOnly, throttle: new \Pierroons\SelfDataGuard\Throttle\NoThrottle());
$emma    = $eDg->register('emma', 'motdepasse-emma-01');
$eDg->setEscrowFields($emma, $admin['publicKey'], ['contact' => 'emma-secours@example.org']);
$eId     = $emma->escrowId();
$eKeeper->announce($eId, KeeperSeal::outerOf($eDb->loadEscrow('emma')->wrapAdmin), 'emma', '', 1, 'h');
try {
    $eDg->objectToEscrowRead($emma, '');
    $eKeeper->objectedTo(bin2hex($eId), '')
        ? ok('a read announced under an empty reference by a keeper that takes one: the holder objects to it')
        : ko('a read announced under an empty reference: the objection did not reach the keeper');
} catch (Throwable $e) {
    ko('a read announced under an empty reference could not be objected to', get_class($e) . ': ' . $e->getMessage());
}

section('The keeper conformance suite — the bench keeper passes, each broken one fails on its clause');

$failedCases = static fn (array $results): array => array_column(
    array_filter($results, static fn (array $r): bool => $r['outcome'] === 'fail'), 'detail', 'case'
);
$factoryOf = static fn (string $class): callable => static fn (int $delay, callable $clock): BenchKeeper => new $class($delay, $clock);
$failedOfBench = $failedCases(KeeperConformance::run($factoryOf(BenchKeeper::class)));
$failedOfBench === []
    ? ok('BenchKeeper: every case passes')
    : ko('the bench keeper fails the suite', json_encode($failedOfBench));
foreach ([
    BadKeysKeeper::class            => 'public-keys',
    LooseCaseKeeper::class                    => 'case-ref-is-text',
    NarrowObjectionKeeper::class              => 'objection-as-wide-as-announcement',
    FirstTwoReleasesKeeper::class             => 'attestation-lists-every-release',
    LastFiveReleasesKeeper::class             => 'attestation-lists-every-release',
    RecentReleasesKeeper::class               => 'attestation-lists-every-release',
    TrimCaseKeeper::class                     => 'case-differs-to-the-byte',
    ObjectionPerEscrowKeeper::class           => 'objections-hold-each-case',
    OneObjectionKeeper::class                 => 'objections-hold-each-case',
    ThreeObjectionsKeeper::class              => 'objections-hold-each-case',
    HashFoldKeeper::class                     => 'case-differs-to-the-byte',
    Truncate40Keeper::class                   => 'case-differs-to-the-byte',
    CaseInsensitiveReleaseKeeper::class       => 'case-differs-to-the-byte',
    OpensAnyBoxKeeper::class                  => 'announce-reads-the-box',
    MovingDeadlineKeeper::class               => 'announce-is-idempotent',
    RestartingKeeper::class                   => 'announcement-holds-the-box',
    CaseHoldingKeeper::class                  => 'announcement-holds-the-box',
    BoxlessAttestationKeeper::class           => 'attestation-names-the-box',
    ForeignKeyKeeper::class                   => 'announce-checks-the-objection-key',
    KeylessAfterKeyedKeeper::class            => 'keyless-box-refused-once-keyed',
    WrongInnerKeeper::class                   => 'release-hands-back-the-inner-box',
    UnrecordedReleaseKeeper::class            => 'release-is-recorded',
    UnannouncedReleaseKeeper::class           => 'release-only-announced',
    HeadJudgeKeeper::class                    => 'release-takes-any-head',
    EarlyReleaseKeeper::class                 => 'release-only-when-due',
    LapsesAtOnceKeeper::class                 => 'release-within-the-lapse',
    ConsumingReleaseKeeper::class             => 'release-repeatable-within-the-window',
    NeverLapsesKeeper::class                  => 'announcement-lapses',
    StaleAttestationKeeper::class             => 'attestation-fresh-and-scoped',
    ObjectionBlindKeeper::class               => 'objection-under-the-escrow-key',
    ObjectionWithoutAnnouncementKeeper::class => 'objection-needs-an-announcement',
    ForgetsObjectionKeeper::class             => 'objection-survives-re-announce',
    ForgetsRetirementKeeper::class            => 'retire-is-final',
    UnsaidRetirementKeeper::class             => 'retire-is-final',
    ForgetsHistoryOnRetireKeeper::class       => 'retire-is-final',
    AnyEscrowReleaseKeeper::class             => 'release-refuses-another-escrow',
    UnboundRetirementKeeper::class            => 'retire-names-the-keeper',
    RetiresOnceKeeper::class                  => 'retire-is-idempotent',
    NoObjectionAfterReleaseKeeper::class      => 'objection-after-a-release',
    ConsentBlindKeeper::class                 => 'consent-under-the-escrow-key',
    UnsaidConsentKeeper::class                => 'consent-under-the-escrow-key',
    UnboundConsentKeeper::class               => 'consent-names-the-keeper',
    ConsentAfterAnnouncementKeeper::class     => 'consent-needs-no-announcement',
    ObjectionAsConsentKeeper::class           => 'consent-is-its-own-message',
    ConsentLiftsObjectionKeeper::class        => 'consent-lifts-no-objection',
    AnyBytesCaseKeeper::class                 => 'case-ref-is-text',
    CaseBlindReleaseKeeper::class             => 'release-checks-its-case',
    DueCaseInheritsKeeper::class              => 'new-box-after-due-waits',
    LateDueAttestKeeper::class                => 'attested-due-is-announced',
    ObjectionTtlKeeper::class                 => 'objection-holds-for-good',
    FortiethCallKeeper::class                 => 'holds-fifty-cases',
    ConsentAnyCaseKeeper::class               => 'consent-is-for-its-case',
] as $class => $case) {
    $failed = $failedCases(KeeperConformance::run($factoryOf($class)));
    isset($failed[$case])
        ? ok("{$class} fails {$case}")
        : ko("{$class} passed a case it breaks", $case);
}
$keeperWork = sys_get_temp_dir() . '/sdg-keeper-conf-' . bin2hex(random_bytes(4));
mkdir($keeperWork);
$keeperFileOf = static function (string $class) use ($keeperWork): string {
    $file = "{$keeperWork}/{$class}.php";
    file_put_contents($file, sprintf(
        "<?php\nrequire %s;\nrequire_once %s;\nreturn fn (int \$delay, callable \$clock) => new %s(\$delay, \$clock);\n",
        var_export(__DIR__ . '/../src/autoload.php', true),
        var_export(__DIR__ . '/keeper_doubles.php', true),
        $class
    ));
    return $file;
};
$runBin = static function (string $file): array {
    $process = proc_open([PHP_BINARY, __DIR__ . '/../bin/keeper-conformance.php', $file], [1 => ['pipe', 'w'], 2 => ['pipe', 'w']], $pipes);
    $out = stream_get_contents($pipes[1]) . stream_get_contents($pipes[2]);
    return [proc_close($process), $out];
};
[$rc, $out] = $runBin($keeperFileOf(BenchKeeper::class));
$rc === 0 && str_contains($out, 'Conforme.')
    ? ok('bin/keeper-conformance.php: 0 on the bench keeper')
    : ko('the bench keeper was not reported conformant', "rc={$rc} {$out}");
[$rc, $out] = $runBin($keeperFileOf(EarlyReleaseKeeper::class));
$rc === 1 && str_contains($out, '❌ release-only-when-due')
    ? ok('1 on a broken keeper, naming the case it fails')
    : ko('a broken keeper was not reported', "rc={$rc} {$out}");
file_put_contents("{$keeperWork}/not-a-keeper.php", "<?php\nreturn fn (int \$delay, callable \$clock) => new stdClass();\n");
[$rc, $out] = $runBin("{$keeperWork}/not-a-keeper.php");
$rc === 3 && str_contains($out, 'EscrowKeeper')
    ? ok('3 on a factory that returns no keeper, said once and not as a failure of every case')
    : ko('a factory that returns no keeper was not refused as such', "rc={$rc} {$out}");
[$rc] = $runBin("{$keeperWork}/absent.php");
$rc === 3 ? ok('3 on a file that does not return a factory') : ko('a missing keeper file did not exit 3', "rc={$rc}");
file_put_contents("{$keeperWork}/instance.php", sprintf(
    "<?php\nrequire %s;\nrequire_once %s;\nreturn new BenchKeeper();\n",
    var_export(__DIR__ . '/../src/autoload.php', true),
    var_export(__DIR__ . '/keeper_fixture.php', true)
));
[$rc] = $runBin("{$keeperWork}/instance.php");
$rc === 3 ? ok('3 on a file that returns a keeper instead of a factory') : ko('a keeper instance was taken for a factory', "rc={$rc}");
array_map('unlink', glob("{$keeperWork}/*") ?: []);
rmdir($keeperWork);

sodium_memzero($adminSk);
@unlink($noKeeperLog);
@unlink($slowLog);

echo "\n";
echo "═══════════════════════════════════════════════════════════════\n";
echo "  Keeper Sanity — {$passes} passed, {$failures} failed\n";
echo "═══════════════════════════════════════════════════════════════\n\n";

exit($failures === 0 ? 0 : 1);
