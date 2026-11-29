<?php

declare(strict_types=1);

/**
 * Sanity test — the pepper on the locks, and the upgrade from 0.9.x.
 *
 * Run:  php tests/sanity_upgrade.php
 * Exit: 0 on success, non-zero if any check failed.
 *
 * A new installation seals wrap_pwd and wrap_recov with the pepper in their
 * Argon2id input. A database written by 0.9.x is laid over by the operator's
 * pass, with no secret of the users in hand; the end of the upgrade refuses a
 * lock without the pepper; the inverse pass gives back what 0.9.x opens. The
 * locks without the pepper are sealed here by UserVault without a pepper,
 * which seals them as 0.9.x did.
 */

require __DIR__ . '/../src/autoload.php';
require_once __DIR__ . '/pepper_fixture.php';
require_once __DIR__ . '/blob_v2_fixture.php';
require_once __DIR__ . '/storage_doubles.php';

use Pierroons\SelfDataGuard\Crypto\Primitives;
use Pierroons\SelfDataGuard\Fields\BlindIndex;
use Pierroons\SelfDataGuard\Pepper\LocalPepperFile;
use Pierroons\SelfDataGuard\Pepper\Pepper;
use Pierroons\SelfDataGuard\Pepper\PepperSource;
use Pierroons\SelfDataGuard\Pepper\RemotePepperSource;
use Pierroons\SelfDataGuard\SelfDataGuard;
use Pierroons\SelfDataGuard\Storage\SqliteAdapter;
use Pierroons\SelfDataGuard\Throttle\NoThrottle;
use Pierroons\SelfDataGuard\Vault\Lock;
use Pierroons\SelfDataGuard\Vault\LockPepper;
use Pierroons\SelfDataGuard\Vault\PepperForms;
use Pierroons\SelfDataGuard\Vault\ProfileSeal;
use Pierroons\SelfDataGuard\Vault\UnlayeredLockException;
use Pierroons\SelfDataGuard\Vault\UnlockedArchive;
use Pierroons\SelfDataGuard\Vault\UserVault;
use Pierroons\SelfDataGuard\Vault\VaultRecord;
use Pierroons\SelfDataGuard\Vault\WrongSecretException;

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

/** The class of what $call throws, or null. */
function thrown(callable $call): ?string
{
    try {
        $call();
        return null;
    } catch (Throwable $e) {
        return get_class($e);
    }
}

/**
 * One case standing alone: $case returns true, or the detail of the failure;
 * whatever it throws is a failure named by its class and message.
 */
function verdict(string $label, string $failure, callable $case): void
{
    try {
        $result = $case();
    } catch (Throwable $e) {
        ko($failure, get_class($e) . ': ' . $e->getMessage());
        return;
    }
    $result === true ? ok($label) : ko($failure, is_string($result) ? $result : (string) json_encode($result));
}

/**
 * A vault as SelfDataGuard wrote it before 0.7.0: v2 envelopes, the legacy
 * profile, no seal. $before03 seals wrap_recov under the HMAC derivation
 * written before 0.3.0.
 */
function vaultBefore07(string $userId, string $password, string $memorized, bool $before03 = false): VaultRecord
{
    $base = (new UserVault())->register($userId, $password)['record'];
    $mk   = random_bytes(Primitives::KEY_LEN);
    [$ops, $mem] = [Primitives::LEGACY_OPSLIMIT, Primitives::LEGACY_MEMLIMIT];
    $recovKey = $before03
        ? Primitives::deriveFromMemorizedLegacyV1($memorized, $base->userSalt . UserVault::HMAC_CONTEXT_SUFFIX)
        : UserVault::keyFor(Lock::Memorized, $memorized, $base->userSalt, $ops, $mem);
    return new VaultRecord(
        userId: $userId, userSalt: $base->userSalt,
        wrapPwd: blobV2($mk, UserVault::keyFor(Lock::Password, $password, $base->userSalt, $ops, $mem), $userId),
        wrapRecov: blobV2($mk, $recovKey, $userId),
        wrapAdmin: null, createdAt: $base->createdAt, updatedAt: $base->updatedAt, wrapPhrase: null,
        kdfOpslimit: $ops, kdfMemlimit: $mem
    );
}

$work = sys_get_temp_dir() . '/sdg-upgrade-' . bin2hex(random_bytes(4));
mkdir($work, 0o700);
register_shutdown_function(static function () use ($work): void {
    array_map('unlink', glob("{$work}/*") ?: []);
    @rmdir($work);
});

const PWD    = 'upgrade-password-01';
const PHRASE = 'cheval agrafe batterie correct moulin ivoire';
$memo = static fn (string $who): string => hash('sha256', "{$who}-memorized");
$key  = random_bytes(32);

/** $record at another revision. */
function atRevision(VaultRecord $r, int $revision): VaultRecord
{
    return new VaultRecord(
        userId: $r->userId, userSalt: $r->userSalt, wrapPwd: $r->wrapPwd, wrapRecov: $r->wrapRecov, wrapAdmin: $r->wrapAdmin,
        createdAt: $r->createdAt, updatedAt: $r->updatedAt, wrapPhrase: $r->wrapPhrase, revision: $revision,
        kdfOpslimit: $r->kdfOpslimit, kdfMemlimit: $r->kdfMemlimit, profileSeal: $r->profileSeal
    );
}

/** A database as 0.9.x leaves it: bare locks, sealed, the blind-index key recorded. */
function oldStore(string $path, string $key, array $users): SqliteAdapter
{
    $store = new SqliteAdapter('sqlite:' . $path);
    $store->claimSetting(SelfDataGuard::SETTING_BLIND_KEY, BlindIndex::keyCheck($key));
    foreach ($users as $user) {
        $store->saveVault(sealedBare($key, $user));
    }
    return $store;
}

function sealedBare(string $key, string $user): VaultRecord
{
    $r = (new UserVault())->register($user, PWD, hash('sha256', "{$user}-memorized"), PHRASE)['record'];
    return $r->withProfileSeal(ProfileSeal::of(ProfileSeal::key($key), $r, $r->kdfOpslimit, $r->kdfMemlimit));
}

/** A pepper source on another machine: the computations of $inner, checked at the first use. */
final class RemoteBench implements RemotePepperSource
{
    public function __construct(private readonly PepperSource $inner)
    {
    }

    public function mac(string $usage, string $data): string
    {
        return $this->inner->mac($usage, $data);
    }
}

/** A second pepper, another file. */
function otherPepper(string $work, string $name = 'other-pepper'): LocalPepperFile
{
    $path = "{$work}/{$name}";
    file_put_contents($path, Pepper::TAG . ':' . bin2hex(random_bytes(32)) . "\n");
    chmod($path, 0o600);
    return new LocalPepperFile($path, '');
}

// -----------------------------------------------------------------------------

section('A new installation: the pepper in the Argon2id input of wrap_pwd and wrap_recov');

$fresh = new SqliteAdapter('sqlite:' . "{$work}/fresh.sqlite");
$dg = new SelfDataGuard($fresh, $key, benchPepper(), PepperForms::LayeredOnly, throttle: new \Pierroons\SelfDataGuard\Throttle\NoThrottle());
$dg->register('alice', PWD, $memo('alice'), PHRASE);
[$dg->lockState('alice', Lock::Password), $dg->lockState('alice', Lock::Memorized), $dg->lockState('alice', Lock::Passphrase)]
    === ['native', 'native', 'bare']
    ? ok('register(): wrap_pwd and wrap_recov native, the passphrase without the pepper')
    : ko('the locks of a new vault are not in the forms expected', json_encode([$dg->lockState('alice', Lock::Password), $dg->lockState('alice', Lock::Memorized)]));
$opens = 0;
foreach ([[Lock::Password, PWD], [Lock::Memorized, $memo('alice')], [Lock::Passphrase, PHRASE]] as [$lock, $secret]) {
    $opens += thrown(fn () => $dg->recover('alice', $lock, $secret, PWD)) === null ? 1 : 0;
}
$opens === 3
    ? ok('each of the three locks opens the vault')
    : ko('a lock of the new vault does not open it', "{$opens}/3");
is_a((string) thrown(fn () => $dg->loginWithPassword('alice', 'not-the-password-1')), WrongSecretException::class, true)
    ? ok('a wrong password is a wrong secret')
    : ko('a wrong password was not refused as a wrong secret');
$sealedRow = $fresh->loadVault('alice');
is_a((string) thrown(fn () => (new UserVault())->unlockWithPassword($sealedRow, PWD)), WrongSecretException::class, true)
    ? ok('without the pepper, the right password opens nothing: the database alone is not enough')
    : ko('the database and the password opened the vault without the pepper');
is_a((string) thrown(fn () => new SelfDataGuard($fresh, $key, otherPepper($work), PepperForms::LayeredOnly, throttle: new \Pierroons\SelfDataGuard\Throttle\NoThrottle())), InvalidArgumentException::class, true)
    ? ok('a façade given another pepper is refused')
    : ko('a façade with another pepper was built on the database');

section('The memorized secret is sealed as its fingerprint only');

thrown(fn () => $dg->register('bob', PWD, 'le mot lui-même', PHRASE)) === InvalidArgumentException::class
    ? ok('the word itself is refused at register()')
    : ko('the word itself was sealed');
$s = $dg->loginWithPassword('alice', PWD);
thrown(fn () => $dg->setLock($s, Lock::Memorized, strtoupper($memo('alice')))) === InvalidArgumentException::class
    ? ok('the fingerprint in capitals is refused at setLock()')
    : ko('the fingerprint in capitals was sealed');

// -----------------------------------------------------------------------------

section('The upgrade: the operator lays the pepper over every lock, with no secret in hand');

$old = oldStore("{$work}/old.sqlite", $key, ['u1', 'u2', 'u3']);
$u1Before = $old->loadVault('u1');
$old->replaceWithArchive($old->loadVault('u2')->generation(), sealedBare($key, 'u2'));
$old->freezeVault($old->loadVault('u3')->generation(), 'arbiter', new DateTimeImmutable());

$refused = thrown(fn () => new SelfDataGuard($old, $key, benchPepper(), PepperForms::AcceptBare, throttle: new \Pierroons\SelfDataGuard\Throttle\NoThrottle()));
$message = '';
try {
    new SelfDataGuard($old, $key, benchPepper(), PepperForms::AcceptBare, throttle: new \Pierroons\SelfDataGuard\Throttle\NoThrottle());
} catch (InvalidArgumentException $e) {
    $message = $e->getMessage();
}
str_contains($message, 'bin/pepper.php adopt')
    ? ok('a database written by 0.9.x is refused until the pass, and the refusal names it')
    : ko('a database without the pepper recorded was opened, or refused without naming the pass', (string) $refused);

$r = SelfDataGuard::adoptPepper($old, $key, benchPepper());
$r['vaults'] === 2 && $r['archives'] === 1 && $r['frozen'] === ['u3'] && $r['refused'] === []
    ? ok('the pass lays two live vaults and one archive, and names the frozen one')
    : ko('the pass did not report what it laid', json_encode($r));
$r = SelfDataGuard::adoptPepper($old, $key, benchPepper());
$r['vaults'] === 0 && $r['archives'] === 0 && $r['frozen'] === ['u3']
    ? ok('run again, it lays nothing more')
    : ko('a second pass laid again', json_encode($r));
$st = SelfDataGuard::pepperStatus($old, $key, benchPepper());
$st['layer'] === 6 && $st['bare'] === 2 && $st['native'] === 0 && $st['unreadable'] === 0
    ? ok('status: six locks under the layer, the frozen vault\'s two still bare')
    : ko('status does not count the forms', json_encode($st));

$accept = new SelfDataGuard($old, $key, benchPepper(), PepperForms::AcceptBare, throttle: new \Pierroons\SelfDataGuard\Throttle\NoThrottle());
$accept->lockState('u1', Lock::Password) === 'layer'
    && $accept->loginWithPassword('u1', PWD)->userId === 'u1'
    && $accept->loginWithMemorized('u1', $memo('u1'))->userId === 'u1'
    && $accept->loginWithPassword('u3', PWD)->userId === 'u3'
    ? ok('under AcceptBare: a layered lock opens with its secret, and so does a bare one')
    : ko('a lock did not open during the upgrade');

$layered = new SelfDataGuard($old, $key, benchPepper(), PepperForms::LayeredOnly, throttle: new \Pierroons\SelfDataGuard\Throttle\NoThrottle());
$layered->loginWithPassword('u1', PWD)->userId === 'u1'
    ? ok('under LayeredOnly: a layered lock opens with its secret')
    : ko('a layered lock did not open once the upgrade was declared over');
thrown(fn () => $layered->loginWithPassword('u3', PWD)) === UnlayeredLockException::class
    && is_a(UnlayeredLockException::class, WrongSecretException::class, true)
    ? ok('under LayeredOnly: a bare lock is refused, as a wrong secret, by a class the operator can log')
    : ko('a bare lock opened once the upgrade was declared over');

$old->updateVault(atRevision($u1Before, $old->loadVault('u1')->revision));
thrown(fn () => $layered->loginWithPassword('u1', PWD)) === UnlayeredLockException::class
    ? ok('a row put back from a copy taken before the pass passes its seal, and is refused all the same')
    : ko('a row restored from before the pass opened under LayeredOnly');

$median = static function (callable $f): float {
    $t = [];
    for ($i = 0; $i < 5; $i++) {
        $start = hrtime(true);
        try {
            $f();
        } catch (Throwable) {
        }
        $t[] = (hrtime(true) - $start) / 1e6;
    }
    sort($t);
    return $t[2];
};
$bare  = $median(fn () => $layered->loginWithPassword('u1', PWD));
$wrong = $median(fn () => $layered->loginWithPassword('u2', 'not-the-password-1'));
$ratio = $bare / max($wrong, 0.001);
$ratio > 0.67 && $ratio < 1.5
    ? ok(sprintf('the refusal of a bare lock takes the time of a wrong secret: %.1f ms and %.1f ms (median of five)', $bare, $wrong))
    : ko('the refusal of a bare lock does not take the time of a wrong secret', sprintf('%.1f ms against %.1f ms', $bare, $wrong));

$layered->recover('u2', Lock::Memorized, $memo('u2'), 'upgrade-password-02');
$layered->lockState('u2', Lock::Memorized) === 'native' && $layered->lockState('u2', Lock::Password) === 'native'
    && $layered->loginWithMemorized('u2', $memo('u2'))->userId === 'u2'
    ? ok('recover() by the memorized secret, once the upgrade is over: both locks native, and the memorized secret still opens')
    : ko('recover() did not seal the locks native', $layered->lockState('u2', Lock::Memorized));
verdict('the inverse pass names a vault whose lock is native, and leaves it', 'the inverse pass took a native lock for a layered one',
    fn () => in_array(true, array_map(static fn (string $u): bool => str_starts_with($u, 'u2 '),
        ($r = SelfDataGuard::unlayPepper($old, $key, benchPepper()))['refused']), true) ? true : $r);

// -----------------------------------------------------------------------------

section('The return to 0.9.x, before the end of the upgrade');

$back = oldStore("{$work}/back.sqlite", $key, ['v1', 'v2']);
SelfDataGuard::adoptPepper($back, $key, benchPepper());
is_a((string) thrown(fn () => (new UserVault())->unlockWithPassword($back->loadVault('v1'), PWD)), WrongSecretException::class, true)
    ? ok('laid over, a lock no longer opens as 0.9.x opens it: the right password answers as a wrong one')
    : ko('0.9.x would still open a layered lock');
$r = SelfDataGuard::unlayPepper($back, $key, benchPepper());
$asOld = new UserVault();
$r['vaults'] === 2 && $r['refused'] === []
    && $asOld->unlockWithPassword($back->loadVault('v1'), PWD)->userId === 'v1'
    && $asOld->unlockWithMemorized($back->loadVault('v2'), $memo('v2'))->userId === 'v2'
    ? ok('the inverse pass takes every layer off: 0.9.x opens by the password and by the memorized secret')
    : ko('the inverse pass did not give back what 0.9.x opens', json_encode($r));
SelfDataGuard::pepperStatus($back, $key, benchPepper())['bare'] === 4
    && (new SelfDataGuard($back, $key, benchPepper(), PepperForms::AcceptBare, throttle: new \Pierroons\SelfDataGuard\Throttle\NoThrottle()))->loginWithPassword('v1', PWD)->userId === 'v1'
    ? ok('the check of the pepper stays: a façade of 0.10.0 opens the database again, the locks bare')
    : ko('after the inverse pass, the database does not reopen under 0.10.0');

section('The pass refuses what would close the locks');

thrown(fn () => SelfDataGuard::adoptPepper($back, $key, otherPepper($work))) === InvalidArgumentException::class
    ? ok('a pass under another pepper is refused once a pass ran')
    : ko('a pass under another pepper laid over layers of the first');
$cut = oldStore("{$work}/cut.sqlite", $key, ['x1']);
$cut->claimSetting(SelfDataGuard::SETTING_PEPPER_PASS, Pepper::check(benchPepper()));
$cutMessage = '';
try {
    SelfDataGuard::adoptPepper($cut, $key, otherPepper($work));
} catch (InvalidArgumentException $e) {
    $cutMessage = $e->getMessage();
}
str_contains($cutMessage, 'A pass under another pepper') && $cut->loadSetting(SelfDataGuard::SETTING_PEPPER) === null
    ? ok('a pass cut short before it recorded its pepper: a second one under another pepper is refused, and records nothing')
    : ko('a pass under another pepper went on over a pass cut short', $cutMessage);
verdict('two passes begun at once under two peppers: the second finds the first one\'s at its claim, and is refused',
    'a pass went on under another pepper than the one claimed meanwhile',
    fn () => thrown(fn () => SelfDataGuard::adoptPepper(new PassRecordedMeanwhileStorage($cut), $key, otherPepper($work))) === InvalidArgumentException::class
        && $cut->loadSetting(SelfDataGuard::SETTING_PEPPER) === null);
thrown(fn () => SelfDataGuard::adoptPepper($back, random_bytes(32), benchPepper())) === InvalidArgumentException::class
    ? ok('a pass with another blind-index key is refused: every seal would read as tampered')
    : ko('a pass ran under another blind-index key');

section('A pass cut short before it recorded its pepper: status and unlayer under another one are refused');

$cutAll = oldStore("{$work}/cut-all.sqlite", $key, ['c1']);
SelfDataGuard::adoptPepper($cutAll, $key, benchPepper());
(new PDO('sqlite:' . "{$work}/cut-all.sqlite"))->exec(
    "DELETE FROM selfdataguard_settings WHERE name = '" . SelfDataGuard::SETTING_PEPPER . "'"
);
verdict('status under another pepper is refused', 'status under another pepper counted the layers as something else',
    fn () => thrown(fn () => SelfDataGuard::pepperStatus($cutAll, $key, otherPepper($work))) === InvalidArgumentException::class);
verdict('unlayer under another pepper is refused, and the layers stay', 'unlayer under another pepper went through',
    fn () => thrown(fn () => SelfDataGuard::unlayPepper($cutAll, $key, otherPepper($work))) === InvalidArgumentException::class
        && SelfDataGuard::pepperStatus($cutAll, $key, benchPepper())['layer'] === 2);

// -----------------------------------------------------------------------------

section('A pepper lost while a pass was cut short: replaced, then the pass finishes under the new one');

$cutLost  = oldStore("{$work}/cut-lost.sqlite", $key, ['k1']);
$cutCheck = Pepper::check(benchPepper());
$cutLost->claimSetting(SelfDataGuard::SETTING_PEPPER_PASS, $cutCheck);
$found = otherPepper($work, 'found-after-cut');
verdict('replace takes the pepper of a pass cut short for the one lost, and records the new one for the pass',
    'a pepper lost while its pass was cut short could not be replaced',
    fn () => ($r = SelfDataGuard::replaceLostPepper($cutLost, $key, $found, $cutCheck))['check'] === Pepper::check($found)
        && $cutLost->loadSetting(SelfDataGuard::SETTING_PEPPER_PASS) === Pepper::check($found)
        && $cutLost->loadSetting(SelfDataGuard::SETTING_PEPPER) === null
        && array_column(SelfDataGuard::lostPeppers($cutLost), 'check') === [$cutCheck] ? true : $r);
verdict('run again, replace finishes and records nothing twice', 'replace run again did not answer as done',
    fn () => SelfDataGuard::replaceLostPepper($cutLost, $key, $found, $cutCheck)['check'] === Pepper::check($found)
        && count(SelfDataGuard::lostPeppers($cutLost)) === 1);
verdict('the pass then runs under the new pepper, lays the lock and records the pepper', 'the pass could not finish under the new pepper',
    fn () => ($r = SelfDataGuard::adoptPepper($cutLost, $key, $found))['vaults'] === 1 && $r['refused'] === []
        && $cutLost->loadSetting(SelfDataGuard::SETTING_PEPPER) === Pepper::check($found) ? true : $r);

section('An archive written before 0.7.0: the pass seals it, and lays the pepper over it');

$a07 = oldStore("{$work}/a07.sqlite", $key, []);
$a07->saveVault(vaultBefore07('olga', 'olga-old-password-1', $memo('olga')));
$a07Id = $a07->replaceWithArchive($a07->loadVault('olga')->generation(), sealedBare($key, 'olga'));
verdict('the pass lays the archive, and names nothing', 'the pass left the archive written before 0.7.0 bare',
    fn () => ($r = SelfDataGuard::adoptPepper($a07, $key, benchPepper()))['archives'] === 1 && $r['refused'] === [] ? true : $r);
verdict('status counts its two locks under the layer, nothing bare, nothing unsealed', 'status left the archive out',
    fn () => ($s = SelfDataGuard::pepperStatus($a07, $key, benchPepper()))['layer'] === 4 && $s['bare'] === 0 && $s['unsealed'] === [] ? true : $s);
verdict('in the database, the archive is sealed and its password lock is a layer: the database alone tries nothing',
    'the archive in the database is still the one 0.6.x wrote',
    function () use ($a07, $a07Id): bool|string {
        $rec = $a07->loadArchive('olga', $a07Id)->record;
        return $rec->profileSeal !== null
            && (new LockPepper(benchPepper(), PepperForms::AcceptBare))->formOf(Lock::Password, $rec->wrapPwd, 'olga', $rec->userSalt) === 'layer'
            ?: 'seal ' . ($rec->profileSeal === null ? 'absent' : 'present');
    });
verdict('under LayeredOnly, the archive opens by its old password and by its old word', 'the archive closed once the upgrade was declared over',
    function () use ($a07, $a07Id, $key, $memo): bool {
        $dg  = new SelfDataGuard($a07, $key, benchPepper(), PepperForms::LayeredOnly, throttle: new NoThrottle());
        $cur = $dg->loginWithPassword('olga', PWD);
        return $dg->openArchive($cur, $a07Id, Lock::Password, 'olga-old-password-1') instanceof UnlockedArchive
            && $dg->openArchive($cur, $a07Id, Lock::Memorized, $memo('olga')) instanceof UnlockedArchive;
    });

section('A vault from before 0.3.0, laid over: the right word is named as such, not as a wrong one');

$a03 = oldStore("{$work}/a03.sqlite", $key, []);
$a03->saveVault(vaultBefore07('oscar', 'oscar-old-password-1', $memo('oscar'), before03: true));
SelfDataGuard::adoptPepper($a03, $key, benchPepper());
verdict('under LayeredOnly, the right word on the layered lock names the derivation of before 0.3.0',
    'the right word on a layered lock from before 0.3.0 answered as a wrong one',
    function () use ($a03, $key, $memo): string|bool {
        $dg = new SelfDataGuard($a03, $key, benchPepper(), PepperForms::LayeredOnly, throttle: new NoThrottle());
        try {
            $dg->loginWithMemorized('oscar', $memo('oscar'));
            return 'it opened';
        } catch (Throwable $e) {
            return str_contains($e->getMessage(), 'predates the Argon2id recovery derivation') ?: get_class($e) . ': ' . $e->getMessage();
        }
    });

// -----------------------------------------------------------------------------

section('A row the pass cannot read is named, and the pass goes on');

$rows = oldStore("{$work}/rows.sqlite", $key, ['r1', 'r2', 'r3', 'r4', 'r5']);
$rows->replaceWithArchive($rows->loadVault('r3')->generation(), sealedBare($key, 'r3'));
$rows->replaceWithArchive($rows->loadVault('r4')->generation(), sealedBare($key, 'r4'));
$rowsPdo = new PDO('sqlite:' . "{$work}/rows.sqlite");
// A revision rewritten, an envelope rewritten, in a live vault, in an archive the list reads and in one it cannot.
$rowsPdo->exec("UPDATE selfdataguard_vaults SET revision = 'two' WHERE user_id = 'r2'");
$rowsPdo->exec("UPDATE selfdataguard_archives SET package = json_set(package, '$.vault.wrap_pwd', 'not base64 !') WHERE user_id = 'r3'");
$rowsPdo->exec("UPDATE selfdataguard_archives SET package = '{' WHERE user_id = 'r4'");
$rowsPdo->exec("UPDATE selfdataguard_vaults SET wrap_pwd = 'not base64 !' WHERE user_id = 'r5'");
verdict('adopt lays every row it reads, and names each vault, archive and list of archives it cannot read', 'one unreadable row stopped the pass',
    fn () => ($r = SelfDataGuard::adoptPepper($rows, $key, benchPepper()))['vaults'] === 3 && count($r['unread']) === 4
        && str_starts_with($r['unread'][0], 'r2 (') && str_starts_with($r['unread'][1], 'r3/') && !str_starts_with($r['unread'][1], 'r3/*')
        && str_starts_with($r['unread'][2], 'r4/* (') && str_starts_with($r['unread'][3], 'r5 (') ? true : $r);
verdict('status counts what it reads, and names what it cannot', 'one unreadable row stopped status',
    fn () => ($s = SelfDataGuard::pepperStatus($rows, $key, benchPepper()))['layer'] === 6 && count($s['unread']) === 4 ? true : $s);
$dates = oldStore("{$work}/dates.sqlite", $key, ['t1', 't2']);
(new PDO('sqlite:' . "{$work}/dates.sqlite"))->exec("UPDATE selfdataguard_vaults SET created_at = 'pas une date' WHERE user_id = 't1'");
verdict('a vault whose date is not a date is named, and the pass lays the others', 'a date that is not one stopped the whole pass',
    fn () => ($r = SelfDataGuard::adoptPepper($dates, $key, benchPepper()))['vaults'] === 1 && count($r['unread']) === 1
        && str_starts_with($r['unread'][0], 't1 (') ? true : $r);

// -----------------------------------------------------------------------------

section('The end of the upgrade is recorded: the pass no longer lays a bare lock');

$end = oldStore("{$work}/end.sqlite", $key, ['e1', 'e2']);
$e1Before = $end->loadVault('e1');
SelfDataGuard::adoptPepper($end, $key, benchPepper());
new SelfDataGuard($end, $key, benchPepper(), PepperForms::AcceptBare, throttle: new NoThrottle());
verdict('a façade under AcceptBare records nothing', 'a façade under AcceptBare recorded the end of the upgrade',
    fn () => $end->loadSetting(SelfDataGuard::SETTING_LAYERED_ONLY) === null);
$endLayered = new SelfDataGuard($end, $key, benchPepper(), PepperForms::LayeredOnly, throttle: new NoThrottle());
verdict('the first façade under LayeredOnly records the end of the upgrade', 'a façade under LayeredOnly recorded nothing',
    fn () => $end->loadSetting(SelfDataGuard::SETTING_LAYERED_ONLY) !== null);
$end->updateVault(atRevision($e1Before, $end->loadVault('e1')->revision));
verdict('a row put back from a copy, then the pass run again: nothing laid, the row named', 'the pass laid a row put back after the end of the upgrade',
    fn () => ($r = SelfDataGuard::adoptPepper($end, $key, benchPepper()))['vaults'] === 0 && count($r['refused']) === 1
        && str_starts_with($r['refused'][0], 'e1 (') ? true : $r);
verdict('the row stays refused under LayeredOnly', 'the row put back opened once the pass ran again',
    fn () => thrown(fn () => $endLayered->loginWithPassword('e1', PWD)) === UnlayeredLockException::class);
verdict('status names the end of the upgrade beside the bare locks', 'status does not say the upgrade was declared over',
    fn () => ($s = SelfDataGuard::pepperStatus($end, $key, benchPepper()))['over'] !== null && $s['bare'] === 2 ? true : $s);

// -----------------------------------------------------------------------------

section('A pepper lost: replaced, its locks named lost, the passphrase opens and seals them again');

$lostStore = new SqliteAdapter('sqlite:' . "{$work}/lost.sqlite");
$before    = new SelfDataGuard($lostStore, $key, benchPepper(), PepperForms::LayeredOnly, throttle: new NoThrottle());
$before->register('lena', PWD, $memo('lena'), PHRASE);
$before->register('max', PWD, $memo('max'));
$lostCheck = Pepper::check(benchPepper());
$newPepper = otherPepper($work, 'new-pepper');
$newCheck  = Pepper::check($newPepper);
verdict('before the replacement, a façade under the new pepper is refused', 'a façade under another pepper was built',
    fn () => thrown(fn () => new SelfDataGuard($lostStore, $key, $newPepper, PepperForms::LayeredOnly, throttle: new NoThrottle())) === InvalidArgumentException::class);
verdict('the replacement refuses a check that is not the one recorded, and writes nothing', 'the replacement went on under a check it was not given',
    fn () => thrown(fn () => SelfDataGuard::replaceLostPepper($lostStore, $key, $newPepper, str_repeat('0', 32))) === InvalidArgumentException::class
        && $lostStore->loadSetting(SelfDataGuard::SETTING_PEPPER) === $lostCheck);
verdict('the replacement records the new pepper, and the check of the lost one with its date', 'the pepper was not replaced',
    fn () => ($r = SelfDataGuard::replaceLostPepper($lostStore, $key, $newPepper, $lostCheck)) === ['lost' => $lostCheck, 'check' => $newCheck]
        && $lostStore->loadSetting(SelfDataGuard::SETTING_PEPPER) === $newCheck
        && array_column(SelfDataGuard::lostPeppers($lostStore), 'check') === [$lostCheck] ? true : $r);
$after = null;
verdict('a façade under the new pepper is built', 'no façade is built under the new pepper',
    function () use (&$after, $lostStore, $key, $newPepper): bool {
        $after = new SelfDataGuard($lostStore, $key, $newPepper, PepperForms::LayeredOnly, throttle: new NoThrottle());
        return true;
    });
verdict('lockState names the locks of the lost pepper lost, and the passphrase bare', 'lockState does not name the locks lost',
    fn () => ($f = [$after->lockState('lena', Lock::Password), $after->lockState('lena', Lock::Memorized), $after->lockState('lena', Lock::Passphrase)])
        === ['lost', 'lost', 'bare'] ? true : $f);
verdict('the password of the lost pepper answers as a wrong one, not as a bare lock put back', 'the password of the lost pepper did not answer as a wrong one',
    fn () => ($c = thrown(fn () => $after->loginWithPassword('lena', PWD))) === WrongSecretException::class ?: (string) $c);
verdict('recover() by the passphrase seals the password again under the new pepper', 'the passphrase did not give the password back',
    fn () => $after->recover('lena', Lock::Passphrase, PHRASE, 'lena-new-password-1') !== null
        && $after->lockState('lena', Lock::Password) === 'native'
        && $after->loginWithPassword('lena', 'lena-new-password-1')->userId === 'lena');
verdict('the memorized word, set again, opens', 'the memorized word set again does not open',
    function () use ($after, $memo): bool {
        $after->setLock($after->loginWithPassword('lena', 'lena-new-password-1'), Lock::Memorized, $memo('lena'));
        return $after->lockState('lena', Lock::Memorized) === 'native' && $after->loginWithMemorized('lena', $memo('lena'))->userId === 'lena';
    });
verdict('the pass lays nothing over the locks lost, names them, and status counts them', 'the pass laid a second layer over a lost one',
    fn () => ($r = SelfDataGuard::adoptPepper($lostStore, $key, $newPepper))['vaults'] === 0 && count($r['lost']) === 2
        && ($s = SelfDataGuard::pepperStatus($lostStore, $key, $newPepper))['lost'] === 2 && $s['native'] === 2 && $s['bare'] === 0
        && $after->lockState('max', Lock::Password) === 'lost' ? true : [$r, $s ?? null]);
verdict('run again, the replacement finishes without recording the loss twice', 'a second run did not finish, or recorded the loss twice',
    fn () => SelfDataGuard::replaceLostPepper($lostStore, $key, $newPepper, $lostCheck) === ['lost' => $lostCheck, 'check' => $newCheck]
        && count(SelfDataGuard::lostPeppers($lostStore)) === 1);
verdict('a pepper declared lost is not taken back', 'a pepper declared lost was recorded again',
    fn () => thrown(fn () => SelfDataGuard::replaceLostPepper($lostStore, $key, benchPepper(), $newCheck)) === InvalidArgumentException::class
        && $lostStore->loadSetting(SelfDataGuard::SETTING_PEPPER) === $newCheck);
verdict('a replacement cut before its last write: the new pepper still refused, and a second run finishes', 'a replacement cut short was left half done',
    function () use ($work, $key, $memo): bool|string {
        $store = new SqliteAdapter('sqlite:' . "{$work}/lost-cut.sqlite");
        (new SelfDataGuard($store, $key, benchPepper(), PepperForms::LayeredOnly, throttle: new NoThrottle()))->register('nina', PWD, $memo('nina'), PHRASE);
        $found = otherPepper($work, 'cut-pepper');
        $cut   = thrown(fn () => SelfDataGuard::replaceLostPepper(new PepperCheckCutStorage($store), $key, $found, Pepper::check(benchPepper())));
        $still = thrown(fn () => new SelfDataGuard($store, $key, $found, PepperForms::LayeredOnly, throttle: new NoThrottle()));
        SelfDataGuard::replaceLostPepper($store, $key, $found, Pepper::check(benchPepper()));
        (new SelfDataGuard($store, $key, $found, PepperForms::LayeredOnly, throttle: new NoThrottle()))->recover('nina', Lock::Passphrase, PHRASE, 'nina-new-password-1');
        return $cut === RuntimeException::class && $still === InvalidArgumentException::class && count(SelfDataGuard::lostPeppers($store)) === 1
            ?: "cut={$cut} still={$still}";
    });

section('The end of the upgrade waits for the pepper, and for the pass to have laid everything');

$newInstall = new SqliteAdapter('sqlite::memory:');
new SelfDataGuard($newInstall, $key, benchPepper(), PepperForms::LayeredOnly, throttle: new NoThrottle());
verdict('a new installation under LayeredOnly records the end of the upgrade at once: no pass is ever to run',
    'a new installation under LayeredOnly left the end of the upgrade unrecorded',
    fn () => $newInstall->loadSetting(SelfDataGuard::SETTING_LAYERED_ONLY) !== null);

$remote = oldStore("{$work}/end-remote.sqlite", $key, ['m1', 'm2']);
$early  = new SelfDataGuard($remote, $key, new RemoteBench(benchPepper()), PepperForms::LayeredOnly, throttle: new NoThrottle());
verdict('a façade on a remote source, built before the pass, is refused at its first use and records nothing',
    'a façade on a remote source recorded the end of the upgrade before the pass',
    fn () => thrown(fn () => $early->loginWithPassword('m1', PWD)) === InvalidArgumentException::class
        && $remote->loadSetting(SelfDataGuard::SETTING_LAYERED_ONLY) === null);
verdict('the pass then lays every lock of that database', 'the pass refused the locks of a database a remote façade had touched',
    fn () => ($r = SelfDataGuard::adoptPepper($remote, $key, benchPepper()))['vaults'] === 2 && $r['refused'] === [] ? true : $r);
verdict('once everything is laid, a remote façade under LayeredOnly records the end at its first use',
    'a remote façade recorded nothing once the pass was done',
    fn () => (new SelfDataGuard($remote, $key, new RemoteBench(benchPepper()), PepperForms::LayeredOnly, throttle: new NoThrottle()))
        ->loginWithPassword('m1', PWD)->userId === 'm1'
        && $remote->loadSetting(SelfDataGuard::SETTING_LAYERED_ONLY) !== null);

$left = oldStore("{$work}/end-left.sqlite", $key, ['f1', 'f2']);
$left->freezeVault($left->loadVault('f2')->generation(), 'arbiter', new DateTimeImmutable());
SelfDataGuard::adoptPepper($left, $key, benchPepper());
new SelfDataGuard($left, $key, benchPepper(), PepperForms::LayeredOnly, throttle: new NoThrottle());
verdict('a vault the pass left frozen holds the end back: a façade under LayeredOnly records nothing',
    'the end of the upgrade was recorded while a frozen vault was left bare',
    fn () => $left->loadSetting(SelfDataGuard::SETTING_LAYERED_ONLY) === null);
$left->unfreezeVault($left->loadVault('f2')->generation());
verdict('the window closed, the pass run again lays the vault it had left', 'the pass took the vault it had left for a row put back',
    fn () => ($r = SelfDataGuard::adoptPepper($left, $key, benchPepper()))['vaults'] === 1 && $r['refused'] === [] ? true : $r);
new SelfDataGuard($left, $key, benchPepper(), PepperForms::LayeredOnly, throttle: new NoThrottle());
verdict('then the first façade under LayeredOnly records the end', 'nothing recorded the end once the pass had laid everything',
    fn () => $left->loadSetting(SelfDataGuard::SETTING_LAYERED_ONLY) !== null);
verdict('the inverse pass is refused once the end is recorded, and the layers stay', 'the inverse pass ran after the end of the upgrade',
    fn () => thrown(fn () => SelfDataGuard::unlayPepper($left, $key, benchPepper())) === InvalidArgumentException::class
        && ($st = SelfDataGuard::pepperStatus($left, $key, benchPepper()))['bare'] === 0 && $st['layer'] === 4 ? true : ($st ?? null));

$undone = oldStore("{$work}/end-undone.sqlite", $key, ['g1']);
SelfDataGuard::adoptPepper($undone, $key, benchPepper());
SelfDataGuard::unlayPepper($undone, $key, benchPepper());
new SelfDataGuard($undone, $key, benchPepper(), PepperForms::LayeredOnly, throttle: new NoThrottle());
verdict('after the inverse pass, a façade under LayeredOnly records nothing until the pass runs again',
    'the end was recorded over locks the inverse pass had left bare',
    fn () => $undone->loadSetting(SelfDataGuard::SETTING_LAYERED_ONLY) === null);

$wiped    = oldStore("{$work}/end-wiped.sqlite", $key, ['h1', 'h2']);
$h1Before = $wiped->loadVault('h1');
SelfDataGuard::adoptPepper($wiped, $key, benchPepper());
new SelfDataGuard($wiped, $key, benchPepper(), PepperForms::LayeredOnly, throttle: new NoThrottle());
$wiped->updateVault(atRevision($h1Before, $wiped->loadVault('h1')->revision));
(new PDO('sqlite:' . "{$work}/end-wiped.sqlite"))->exec(
    "DELETE FROM selfdataguard_settings WHERE name = '" . SelfDataGuard::SETTING_LAYERED_ONLY . "'"
);
verdict('the end declared by the operator holds without its setting: a row put back is named, and nothing is laid',
    'with its setting removed, the pass laid a row put back although the operator declared the end',
    fn () => ($r = SelfDataGuard::adoptPepper($wiped, $key, benchPepper(), declaredOver: true))['vaults'] === 0
        && count($r['refused']) === 1 && str_starts_with($r['refused'][0], 'h1 (') ? true : $r);

// -----------------------------------------------------------------------------

section('replace refuses what is not a pepper lost, and writes nothing');

$same = oldStore("{$work}/replace-same.sqlite", $key, ['q1']);
SelfDataGuard::adoptPepper($same, $key, benchPepper());
verdict('replace by the pepper the database recorded is refused: it is not lost, and nothing is declared',
    'replace took the pepper the database recorded for a pepper lost',
    fn () => thrown(fn () => SelfDataGuard::replaceLostPepper($same, $key, benchPepper(), Pepper::check(benchPepper()))) === InvalidArgumentException::class
        && SelfDataGuard::lostPeppers($same) === []);
$third = oldStore("{$work}/replace-third.sqlite", $key, ['q2']);
SelfDataGuard::adoptPepper($third, $key, benchPepper());
(new PDO('sqlite:' . "{$work}/replace-third.sqlite"))->exec("UPDATE selfdataguard_settings SET value = '"
    . Pepper::check(otherPepper($work, 'third-pass')) . "' WHERE name = '" . SelfDataGuard::SETTING_PEPPER_PASS . "'");
verdict('replace on a database whose pass ran under a third pepper is refused, and writes nothing',
    'replace went on over a pass under a third pepper',
    fn () => thrown(fn () => SelfDataGuard::replaceLostPepper($third, $key, otherPepper($work, 'third-new'), Pepper::check(benchPepper()))) === InvalidArgumentException::class
        && $third->loadSetting(SelfDataGuard::SETTING_PEPPER) === Pepper::check(benchPepper()) && SelfDataGuard::lostPeppers($third) === []);

// -----------------------------------------------------------------------------

section('two passes at once: the one that lost says so');

$twice = oldStore("{$work}/two-passes.sqlite", $key, ['r1']);
SelfDataGuard::adoptPepper($twice, $key, benchPepper());
try {
    SelfDataGuard::adoptPepper(new PassLeftRaceStorage($twice), $key, benchPepper());
    ko('a pass whose record of what it left was rewritten meanwhile said nothing', (string) $twice->loadSetting(SelfDataGuard::SETTING_PEPPER_PASS_LEFT));
} catch (RuntimeException $e) {
    str_contains($e->getMessage(), 'Another pass ran meanwhile')
        ? ok('a pass whose record of what it left was rewritten meanwhile throws: run it again')
        : ko('a pass whose record of what it left was rewritten meanwhile threw something else', $e->getMessage());
}

// -----------------------------------------------------------------------------

section('bin/pepper.php adopt, status and unlayer');

$pepperFile = "{$work}/bin-pepper";
$keyFile    = "{$work}/bin-key";
file_put_contents($keyFile, $key);
$run = static function (array $args, array $env) : array {
    $process = proc_open([PHP_BINARY, __DIR__ . '/../bin/pepper.php', ...$args], [1 => ['pipe', 'w'], 2 => ['pipe', 'w']], $pipes, null, $env + ['PATH' => getenv('PATH') ?: '/usr/bin:/bin']);
    $out = stream_get_contents($pipes[1]) . stream_get_contents($pipes[2]);
    return [proc_close($process), $out];
};
$run(['new', $pepperFile], []);
$binStore = oldStore("{$work}/bin.sqlite", $key, ['w1']);
$binStore->freezeVault($binStore->loadVault('w1')->generation(), 'arbiter', new DateTimeImmutable());
$env = ['DATAGUARD_DB' => "{$work}/bin.sqlite", 'DATAGUARD_BLINDKEY_PATH' => $keyFile];
[$rc, $out] = $run(['adopt', $pepperFile], $env);
$rc === 2 && str_contains($out, 'w1')
    ? ok('adopt: 2 while a frozen vault is left, which it names')
    : ko('adopt did not report the frozen vault', "rc={$rc} {$out}");
[$rc, $out] = $run(['status', $pepperFile], $env);
$rc === 2 && str_contains($out, 'nue 2')
    ? ok('status: 2 while locks are bare')
    : ko('status did not report the bare locks', "rc={$rc} {$out}");
$binStore->unfreezeVault($binStore->loadVault('w1')->generation());
[$rc] = $run(['adopt', $pepperFile], $env);
[$rc2, $out] = $run(['status', $pepperFile], $env);
$rc === 0 && $rc2 === 0 && str_contains($out, 'nue 0')
    ? ok('once the vault is unfrozen, adopt then status: 0 — nothing bare, the end of the upgrade can be declared')
    : ko('adopt after the closure did not finish', "adopt={$rc} status={$rc2} {$out}");
[$rc] = $run(['unlayer', $pepperFile], $env);
[$rc2, $out] = $run(['status', $pepperFile], $env);
$rc === 0 && $rc2 === 2 && str_contains($out, 'nue 2')
    ? ok('unlayer: 0, and status counts the locks bare again')
    : ko('unlayer did not take the layers off', "unlayer={$rc} status={$rc2} {$out}");
[$rc] = $run(['adopt', $pepperFile], ['DATAGUARD_DB' => "{$work}/nowhere.sqlite", 'DATAGUARD_BLINDKEY_PATH' => $keyFile]);
$rc === 3 ? ok('3 when the database it is given does not exist') : ko('a missing database did not exit 3', "rc={$rc}");
file_put_contents("{$work}/not-a-database.sqlite", str_repeat("not a database\n", 64));
[$rc, $out] = $run(['status', $pepperFile], ['DATAGUARD_DB' => "{$work}/not-a-database.sqlite", 'DATAGUARD_BLINDKEY_PATH' => $keyFile]);
$rc === 3 && str_contains($out, '⛔')
    ? ok('3, with its message, when the file it is given is not a database')
    : ko('a file that is not a database did not exit 3 with a message', "rc={$rc} {$out}");
$binRows = oldStore("{$work}/bin-rows.sqlite", $key, ['y1', 'y2']);
(new PDO('sqlite:' . "{$work}/bin-rows.sqlite"))->exec("UPDATE selfdataguard_vaults SET revision = 'two' WHERE user_id = 'y1'");
[$rc, $out] = $run(['adopt', $pepperFile], ['DATAGUARD_DB' => "{$work}/bin-rows.sqlite"] + $env);
[$rc2, $out2] = $run(['status', $pepperFile], ['DATAGUARD_DB' => "{$work}/bin-rows.sqlite"] + $env);
$rc === 2 && str_contains($out, 'y1') && str_contains($out, 'coffre(s) vivant(s)') && $rc2 === 2 && str_contains($out2, 'y1')
    ? ok('adopt and status: 2, naming the row they cannot read, after laying and counting the others')
    : ko('a row adopt cannot read was not named', "adopt={$rc} {$out} status={$rc2} {$out2}");

section('bin/pepper.php: the end of the upgrade, declared by the operator');

$declStore = oldStore("{$work}/bin-decl.sqlite", $key, ['d1', 'd2']);
$declEnv   = ['DATAGUARD_DB' => "{$work}/bin-decl.sqlite", 'DATAGUARD_BLINDKEY_PATH' => $keyFile];
$d1Before  = $declStore->loadVault('d1');
[$rc] = $run(['adopt', $pepperFile], $declEnv + ['DATAGUARD_PEPPER_FORMS' => 'peut-etre']);
$rc === 3 && $declStore->loadSetting(SelfDataGuard::SETTING_PEPPER) === null
    ? ok('adopt with DATAGUARD_PEPPER_FORMS neither layered-only nor accept-bare: 3, nothing written')
    : ko('adopt ran under a declaration it does not know', "rc={$rc}");
$run(['adopt', $pepperFile], $declEnv);
$filePepper = new LocalPepperFile($pepperFile, '');
new SelfDataGuard($declStore, $key, $filePepper, PepperForms::LayeredOnly, throttle: new NoThrottle());
[$rc, $out] = $run(['unlayer', $pepperFile], $declEnv);
$rc === 2 && SelfDataGuard::pepperStatus($declStore, $key, $filePepper)['bare'] === 0
    ? ok('unlayer once the end of the upgrade is recorded: 2, and the layers stay')
    : ko('unlayer ran after the end of the upgrade', "rc={$rc} {$out}");
$declStore->updateVault(atRevision($d1Before, $declStore->loadVault('d1')->revision));
(new PDO('sqlite:' . "{$work}/bin-decl.sqlite"))->exec(
    "DELETE FROM selfdataguard_settings WHERE name = '" . SelfDataGuard::SETTING_LAYERED_ONLY . "'"
);
[$rc, $out] = $run(['adopt', $pepperFile], $declEnv + ['DATAGUARD_PEPPER_FORMS' => 'layered-only']);
$rc === 2 && str_contains($out, 'd1') && SelfDataGuard::pepperStatus($declStore, $key, $filePepper)['bare'] === 2
    ? ok('adopt under DATAGUARD_PEPPER_FORMS=layered-only, the setting removed: 2, the row put back named and left bare')
    : ko('adopt laid a row put back although the operator declared the end', "rc={$rc} {$out}");

section('bin/pepper.php replace, once the pepper is lost');

$lostFile = "{$work}/bin-pepper-found";
$run(['new', $lostFile], []);
$run(['adopt', $pepperFile], $env);
$recorded = $binStore->loadSetting(SelfDataGuard::SETTING_PEPPER);
[$rc] = $run(['replace', $lostFile], $env);
$rc === 3 ? ok('replace without the check it declares lost: 3') : ko('replace ran without the check it declares lost', "rc={$rc}");
[$rc, $out] = $run(['replace', $lostFile, '--perdu', str_repeat('0', 32)], $env);
$rc === 2 && str_contains($out, (string) $recorded) && $binStore->loadSetting(SelfDataGuard::SETTING_PEPPER) === $recorded
    ? ok('replace naming another check: 2, the check recorded named, nothing written')
    : ko('replace went on under a check that is not the one recorded', "rc={$rc} {$out}");
[$rc, $out] = $run(['replace', $lostFile, '--perdu', (string) $recorded], $env);
$found = Pepper::check(new LocalPepperFile($lostFile, ''));
$rc === 0 && str_contains($out, $found) && $binStore->loadSetting(SelfDataGuard::SETTING_PEPPER) === $found
    ? ok('replace: 0, the new pepper recorded and its check given')
    : ko('replace did not record the new pepper', "rc={$rc} {$out}");
[$rc, $out] = $run(['status', $lostFile], $env);
$rc === 0 && str_contains($out, (string) $recorded)
    ? ok('status under the new pepper: 0, and the pepper lost named')
    : ko('status under the new pepper does not name the pepper lost', "rc={$rc} {$out}");

echo "\n";
echo "═══════════════════════════════════════════════════════════════\n";
echo "  Upgrade Sanity — {$passes} passed, {$failures} failed\n";
echo "═══════════════════════════════════════════════════════════════\n\n";

exit($failures === 0 ? 0 : 1);
