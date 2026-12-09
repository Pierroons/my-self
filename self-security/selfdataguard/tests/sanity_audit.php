<?php

declare(strict_types=1);

/**
 * Sanity smoke test for AuditLog — append-only, hash-chained, HMAC-signed.
 *
 * Run:  php tests/sanity_audit.php
 * Exit: 0 on success, non-zero on first failure.
 */

require __DIR__ . '/../src/autoload.php';

use Pierroons\SelfDataGuard\Escrow\AuditLog;

$failures = 0;
$passes = 0;
function ok(string $l): void { global $passes; $passes++; echo "  ✅ {$l}\n"; }
function ko(string $l, string $d = ''): void { global $failures; $failures++; echo "  ❌ {$l}" . ($d ? " — {$d}" : '') . "\n"; }
function section(string $t): void { echo "\n→ {$t}\n"; }

$path   = tempnam(sys_get_temp_dir(), 'dg_audit_');
$secret = str_repeat('k', 32);
$log    = new AuditLog($path, $secret);

// -----------------------------------------------------------------------------

section('Append + verify a clean chain');

$log->append(['action' => 'escrow-unlock', 'target' => 'alice', 'seq_hint' => 1]);
$log->append(['action' => 'escrow-unlock-denied', 'reason' => 'no-open-litige', 'target' => 'bob']);
$log->append(['action' => 'escrow-unlock', 'target' => 'carol']);

$r = $log->verifyUnanchored();
$r['ok'] && $r['count'] === 3 ? ok('3 entries, chain + signatures valid') : ko('clean chain should verify', json_encode($r));

$entries = $log->readAll();
$entries[0]['seq'] === 0 && $entries[2]['seq'] === 2 ? ok('sequence numbers increment from 0') : ko('seq wrong');
$entries[1]['prev'] === $entries[0]['hmac'] ? ok('entry N.prev links to entry N-1.hmac') : ko('chain linkage wrong');

// -----------------------------------------------------------------------------

section('Tamper detection — edit an entry payload');

$lines = file($path, FILE_IGNORE_NEW_LINES);
$rec1  = json_decode($lines[1], true);
$rec1['event']['target'] = 'mallory';                 // forge the target
$lines[1] = json_encode($rec1, JSON_UNESCAPED_SLASHES | JSON_UNESCAPED_UNICODE);
file_put_contents($path, implode("\n", $lines) . "\n");

$r = $log->verifyUnanchored();
!$r['ok'] && $r['brokenAt'] === 1 ? ok('edited payload → chain broken at #1') : ko('tamper not detected', json_encode($r));

// -----------------------------------------------------------------------------

section('Tamper detection — delete a middle entry');

@unlink($path);
$log2 = new AuditLog($path, $secret);
$log2->append(['action' => 'a']);
$log2->append(['action' => 'b']);
$log2->append(['action' => 'c']);
$lines = file($path, FILE_IGNORE_NEW_LINES);
unset($lines[1]);                                     // drop the middle entry
file_put_contents($path, implode("\n", array_values($lines)) . "\n");

$r = $log2->verifyUnanchored();
!$r['ok'] ? ok('deleted middle entry → chain broken') : ko('deletion not detected');

// -----------------------------------------------------------------------------

section('Wrong secret cannot verify');

@unlink($path);
$log3 = new AuditLog($path, $secret);
$log3->append(['action' => 'x']);
$forged = new AuditLog($path, str_repeat('z', 32));
!$forged->verifyUnanchored()['ok'] ? ok('verification fails under a different secret') : ko('HMAC not binding the secret');

@unlink($path);

// -----------------------------------------------------------------------------

section('"Unreadable" is never answered as "no events"');

// 🔑 The defect this section pins: readAll() used to return [] both when the log was
// absent AND when it could not be read, and verify() reads through readAll() — so an
// unreadable chain answered {ok: true, count: 0}. The tamper detector reassured itself
// about a file it had never opened. Met on an integrator deployment, 15/09/2026.

$secret32 = str_repeat('k', 32);

// A log that is genuinely absent, in a directory we CAN see, is still an empty log.
$vide = sys_get_temp_dir() . '/dg_absent_' . bin2hex(random_bytes(4)) . '.jsonl';
try {
    (new AuditLog($vide, $secret32))->readAll() === []
        ? ok('a genuinely absent log still reads as empty')
        : ko('an absent log should read as empty');
} catch (Throwable $e) {
    ko('an absent log should not throw', $e->getMessage());
}

// The directory case — the one met in the field: the file exists, the directory is not
// traversable, and is_file() answers false for a file that is really there.
// Running as root bypasses the permission, so the case is NOT silently skipped:
// it is announced, because a check that quietly does not run is the very fault
// this section exists to close.
if (posix_getuid() === 0) {
    echo "  ⏭️  répertoire non traversable : NON ÉPROUVÉ ici (lancé en root, qui outrepasse les droits)\n";
} else {
    $dir = sys_get_temp_dir() . '/dg_opaque_' . bin2hex(random_bytes(4));
    mkdir($dir, 0700);
    $cache = $dir . '/audit.jsonl';
    (new AuditLog($cache, $secret32))->append(['action' => 'escrow-unlock', 'target' => 'dave']);
    chmod($dir, 0000);
    try {
        $r = (new AuditLog($cache, $secret32))->readAll();
        ko('an unreadable directory must not read as empty', 'got ' . count($r) . ' entries');
    } catch (RuntimeException $e) {
        str_contains($e->getMessage(), 'not traversable')
            ? ok('an unreadable directory throws instead of answering "no events"')
            : ko('threw, but not on the traversability cause', $e->getMessage());
    }
    // And the consequence that made the defect severe: verify() must not answer ok.
    try {
        (new AuditLog($cache, $secret32))->verifyUnanchored();
        ko('verify() must not report a valid chain it could not read');
    } catch (RuntimeException) {
        ok('verify() refuses instead of reporting {ok: true, count: 0}');
    }
    chmod($dir, 0700);
    @unlink($cache);
    @rmdir($dir);
}

section('One declared floor for a deployment secret');

try {
    new AuditLog($vide, str_repeat('k', AuditLog::PLANCHER_SECRET - 1));
    ko('a secret below the floor must be refused');
} catch (InvalidArgumentException $e) {
    str_contains($e->getMessage(), (string) AuditLog::PLANCHER_SECRET)
        ? ok('a secret below the floor is refused, and the message names the floor')
        : ko('refused, but the message does not name the floor', $e->getMessage());
}
AuditLog::PLANCHER_SECRET === 32
    ? ok('the floor is 32 — the value every other consumer already required')
    : ko('floor drifted', (string) AuditLog::PLANCHER_SECRET);

// -----------------------------------------------------------------------------

section('Concurrent writers keep one chain');

// Four processes append to the same log at once. Without the lock around the
// read-then-append, two of them read the same tail and write the same `seq`:
// the chain breaks at the first collision.
$shared  = tempnam(sys_get_temp_dir(), 'dg_audit_conc_');
$writers = 4;
$each    = 150;
$child   = sprintf(
    'require %s; $l = new Pierroons\SelfDataGuard\Escrow\AuditLog(%s, %s);'
    . ' for ($i = 0; $i < %d; $i++) { $l->append(["writer" => getmypid(), "n" => $i]); }',
    var_export(realpath(__DIR__ . '/../src/autoload.php'), true),
    var_export($shared, true),
    var_export($secret, true),
    $each
);
$procs = [];
for ($w = 0; $w < $writers; $w++) {
    $procs[] = proc_open([PHP_BINARY, '-r', $child], [1 => ['pipe', 'w'], 2 => ['pipe', 'w']], $pipes);
}
$childFailures = 0;
foreach ($procs as $proc) {
    $childFailures += proc_close($proc) === 0 ? 0 : 1;
}
$r = (new AuditLog($shared, $secret))->verifyUnanchored();
$childFailures === 0 && $r['ok'] && $r['count'] === $writers * $each
    ? ok(sprintf('%d writers × %d appends: one unbroken chain of %d entries', $writers, $each, $r['count']))
    : ko('concurrent appends broke the chain', json_encode($r + ['child_failures' => $childFailures]));
@unlink($shared);

// -----------------------------------------------------------------------------

section('The anchor sees what the chain cannot: a cut tail, a deleted log');

$anchored = tempnam(sys_get_temp_dir(), 'dg_audit_anchor_');
$alog = new AuditLog($anchored, $secret);
foreach (['un', 'deux', 'trois'] as $n) {
    $alog->append(['action' => 'escrow-unlock', 'target' => $n]);
}
$head = $alog->verifyUnanchored()['head'];
$head !== null && $head['seq'] === 2 ? ok('verify() returns the head of the chain') : ko('no head returned', json_encode($head));
$anchor = $head['seq'] . ':' . $head['hmac'];

$alog->verify($anchor)['ok'] ? ok('an intact log matches its anchor') : ko('intact log refused by its own anchor');

// Cut the last entry: the remaining two still form a valid chain.
$lines = file($anchored, FILE_IGNORE_NEW_LINES | FILE_SKIP_EMPTY_LINES);
file_put_contents($anchored, implode("\n", array_slice($lines, 0, 2)) . "\n");
$r = $alog->verifyUnanchored();
$r['ok'] && $r['count'] === 2
    ? ok('without the anchor, a cut tail still verifies (the limit the anchor closes)')
    : ko('the chain was expected to verify once cut', json_encode($r));
$r = $alog->verify($anchor);
!$r['ok'] && $r['reason'] === 'truncated'
    ? ok('with the anchor, the cut tail is refused as truncated')
    : ko('a truncated log passed its anchor', json_encode($r));
try {
    $alog->append(['action' => 'after the cut'], $anchor);
    ko('an entry was appended to a log that no longer holds the anchor it was given');
} catch (RuntimeException $e) {
    count(file($anchored, FILE_IGNORE_NEW_LINES | FILE_SKIP_EMPTY_LINES)) === 2 && str_contains($e->getMessage(), 'truncated')
        ? ok('append() given the anchor writes nothing to a log cut before it, and says how it lost it')
        : ko('append() refused for another reason, or wrote', $e->getMessage());
}

unlink($anchored);
$r = $alog->verify($anchor);
!$r['ok'] && $r['reason'] === 'truncated'
    ? ok('with the anchor, a deleted log is refused, not read as empty')
    : ko('a deleted log passed its anchor', json_encode($r));

try {
    $alog->verify('2:not-a-hmac');
    ko('a malformed anchor was accepted');
} catch (InvalidArgumentException) {
    ok('a malformed anchor is refused');
}

section('A tail a crash leaves is quarantined; an entry that does not hold, or a break in the middle, is not');

$qpath = tempnam(sys_get_temp_dir(), 'dg_audit_q_');
register_shutdown_function(static fn () => @unlink($qpath));
$qlog = new AuditLog($qpath, $secret);
$qlog->append(['action' => 'a']);
$qlog->append(['action' => 'b']);
$lines = static fn (): int => count(file($qpath, FILE_IGNORE_NEW_LINES | FILE_SKIP_EMPTY_LINES));
$signedTwo = file_get_contents($qpath);

file_put_contents($qpath, json_encode(['seq' => 2, 'ts' => 'x', 'event' => ['action' => 'forged'], 'prev' => 'p', 'hmac' => str_repeat('0', 64)]) . "\n", FILE_APPEND);
$r = $qlog->verifyUnanchored();
!$r['ok'] && $r['reason'] === 'chain' && $r['brokenAt'] === 2
    ? ok('an entry whose signature does not hold, at the end: a break at line 2, not a tail')
    : ko('a forged entry at the end was reported as something else', json_encode($r));
try {
    $qlog->append(['action' => 'over it']);
    ko('an entry was appended over a forged one: the forgery would have been set aside in silence');
} catch (RuntimeException) {
    $lines() === 3
        ? ok('nothing is appended over it: no crash writes an entry whose signature does not hold')
        : ko('the refused append wrote to the log');
}

file_put_contents($qpath, $signedTwo . '{"seq":2,"ts":"cut sho');
$r = $qlog->verifyUnanchored();
!$r['ok'] && $r['reason'] === 'unsigned-tail' && $r['brokenAt'] === 2 && ($r['head']['seq'] ?? null) === 1
    ? ok('a write cut short by a crash, without its end of line: unsigned-tail, from line 2, the head still the last signed entry')
    : ko('a cut tail was not reported as such', json_encode($r));

$act = $qlog->append(['action' => 'c']);
$r = $qlog->verifyUnanchored();
$act['seq'] === 3 && $r['ok'] && $r['quarantined'] === 1 && $r['count'] === 4 && $lines() === 5
    ? ok('the next append ends the cut line, quarantines it in a signed entry, then writes its act: the log verifies, and says one line was set aside')
    : ko('the cut tail was not quarantined on its own line', json_encode($r));
try {
    $qlog->append(['action' => 'c2']);
    $qlog->verifyUnanchored()['ok']
        ? ok('and the append after it goes on: the log is not broken for good')
        : ko('the log broke after the quarantine of a cut line');
} catch (RuntimeException $e) {
    ko('the log broke after the quarantine of a cut line', $e->getMessage());
}

file_put_contents($qpath, '{"seq":5,"ts":"cut' . "\n" . '{"seq":5,"ts":"cut again', FILE_APPEND);
$qlog->append(['action' => 'd']);
$r = $qlog->verifyUnanchored();
$r['ok'] && $r['quarantined'] === 3
    ? ok('two crashes in a row — a cut line, then a cut write after it — are quarantined together')
    : ko('two cut lines blocked the log', json_encode($r));

try {
    count($qlog->readAll()) === $r['count']
        ? ok('readAll() lists the chain: the lines a quarantine sets aside are not entries, and do not stop it')
        : ko('readAll() does not list the chain verify() walks');
} catch (RuntimeException $e) {
    ko('readAll() does not list the chain verify() walks', $e->getMessage());
}

$all = file($qpath, FILE_IGNORE_NEW_LINES);
$all[2] = str_replace('cut sho', 'cut shx', $all[2]);
file_put_contents($qpath, implode("\n", $all) . "\n");
$r = $qlog->verifyUnanchored();
!$r['ok'] && $r['reason'] === 'chain'
    ? ok('a quarantined line changed afterwards breaks the chain: a second incident, not the first one again')
    : ko('a change to quarantined bytes went unnoticed', json_encode($r));
try {
    $qlog->readAll();
    ko('readAll() listed a log broken mid-chain');
} catch (RuntimeException) {
    ok('readAll() refuses a log broken mid-chain, as append() does');
}

$mpath = tempnam(sys_get_temp_dir(), 'dg_audit_m_');
register_shutdown_function(static fn () => @unlink($mpath));
$mlog = new AuditLog($mpath, $secret);
foreach (['a', 'b', 'c'] as $action) {
    $mlog->append(['action' => $action]);
}
$all = file($mpath, FILE_IGNORE_NEW_LINES);
$all[1] = str_replace('"b"', '"B"', $all[1]);
file_put_contents($mpath, implode("\n", $all) . "\n");
try {
    $mlog->append(['action' => 'over it']);
    ko('an entry was appended over a break in the middle of the chain');
} catch (RuntimeException $e) {
    $r = $mlog->verifyUnanchored();
    count(file($mpath, FILE_IGNORE_NEW_LINES | FILE_SKIP_EMPTY_LINES)) === 3 && !$r['ok'] && $r['reason'] === 'chain' && $r['brokenAt'] === 1
        ? ok('a signed entry after a changed one is a break in the middle: never quarantined, nothing appended, reported at line 1')
        : ko('the break in the middle was handled as a tail', json_encode($r));
}

try {
    $qlog->append([AuditLog::RESERVED_KEY => 'quarantine', 'lines' => 1]);
    ko('an application event carried the key the log reserves for itself');
} catch (InvalidArgumentException) {
    ok('an application event cannot carry the key the log reserves for itself');
}

// -----------------------------------------------------------------------------
section('An entry that cannot be forced to disk is reported as failed');

/**
 * A stream over a real file that does everything the log needs except fsync():
 * PHP refuses fsync() on any userspace stream. An append that never asks for
 * the disk passes through it unnoticed; one that does fails, and must say so.
 */
final class NoSyncStream
{
    /** @var resource|null */
    public $context;
    /** @var resource */
    private $h;

    private static function file(string $url): string
    {
        return substr($url, strlen('nosync://'));
    }

    public function stream_open(string $url, string $mode, int $options, ?string &$opened): bool
    {
        $h = @fopen(self::file($url), $mode);
        if ($h === false) {
            return false;
        }
        $this->h = $h;

        return true;
    }

    public function stream_read(int $n): string|false { return fread($this->h, $n); }
    public function stream_write(string $d): int { return (int) fwrite($this->h, $d); }
    public function stream_flush(): bool { return fflush($this->h); }
    public function stream_eof(): bool { return feof($this->h); }
    public function stream_lock(int $op): bool { return flock($this->h, $op); }
    public function stream_stat(): array|false { return fstat($this->h); }
    public function stream_close(): void { fclose($this->h); }

    public function url_stat(string $url, int $flags): array|false
    {
        $f = self::file($url);

        return file_exists($f) ? stat($f) : false;
    }
}

stream_wrapper_register('nosync', NoSyncStream::class);
$durable = tempnam(sys_get_temp_dir(), 'dg_audit_sync_');
(new AuditLog($durable, $secret))->append(['action' => 'before']);
$viaStream = new AuditLog('nosync://' . $durable, $secret);
count($viaStream->readAll()) === 1
    ? ok('control: the log reads through the stream')
    : ko('the stream does not read the log — the check below would prove nothing');
try {
    $viaStream->append(['action' => 'after']);
    ko('an append was reported written on a stream that cannot be synced');
} catch (RuntimeException $e) {
    str_starts_with($e->getMessage(), 'Cannot sync audit log')
        ? ok('an append that cannot be forced to disk is reported as failed')
        : ko('the append failed, but not on the sync', $e->getMessage());
}
unlink($durable);

section('The audit secret does not ride an exception trace');

/**
 * The arguments a stack trace keeps for the frame that called `$function`, or
 * null when the runtime drops them. `zend.exception_ignore_args` is On in a
 * production php.ini: left alone, the check below would read an empty frame and
 * pass on nothing, so the setting is forced off and the frame must carry the
 * public argument before the secret one is looked for.
 */
function traceArgs(callable $call, string $function): ?array
{
    ini_set('zend.exception_ignore_args', '0');
    try {
        $call();
    } catch (Throwable $e) {
        foreach ($e->getTrace() as $frame) {
            if (($frame['function'] ?? '') === $function) {
                return $frame['args'] ?? null;
            }
        }
    }

    return null;
}

$dumpedLog = print_r($log, true);
str_contains($dumpedLog, $path)
    ? ok('precondition: the AuditLog dump names its file')
    : ko('precondition: the AuditLog dump does not name its file — the check below would measure nothing');
!str_contains($dumpedLog, $secret)
    ? ok('print_r() of an AuditLog does not carry auditSecret')
    : ko('auditSecret is readable in a dump of the AuditLog');

$tooShort = 'short-audit-secret';
$args = traceArgs(static fn () => new AuditLog($path, $tooShort), '__construct');
if ($args === null || !in_array($path, $args, true)) {
    ko('precondition: the trace does not show the log path — nothing below would be measured');
} elseif (PHP_VERSION_ID < 80200) {
    // #[\SensitiveParameter] only takes effect from PHP 8.2; the library runs on 8.1.
    echo '  ↷ PHP ' . PHP_VERSION . ': #[\SensitiveParameter] only takes effect from 8.2 — '
        . "on this runtime the trace still carries auditSecret (declared limit, not counted)\n";
} else {
    !in_array($tooShort, $args, true)
        ? ok('the AuditLog constructor hides auditSecret from the trace')
        : ko('auditSecret is readable in the trace of a refused constructor');
}

// -----------------------------------------------------------------------------

/** A directory of its own for one rotating log, removed when the bench ends. */
function rotationDir(): string
{
    $dir = sys_get_temp_dir() . '/dg_audit_rot_' . bin2hex(random_bytes(4));
    mkdir($dir, 0700);
    register_shutdown_function(static function () use ($dir): void {
        @chmod($dir, 0700);
        array_map('unlink', glob("{$dir}/*") ?: []);
        @rmdir($dir);
    });
    return $dir;
}

/** @return list<string> the names in $dir, sorted */
function namesIn(string $dir): array
{
    $names = array_map('basename', glob("{$dir}/*") ?: []);
    sort($names);
    return $names;
}

/** @return list<int> the number of lines of each file of $files */
function lineCounts(string ...$files): array
{
    return array_map(static fn (string $f): int => is_file($f) ? count(file($f, FILE_IGNORE_NEW_LINES | FILE_SKIP_EMPTY_LINES)) : -1, $files);
}

section('Rotation — files numbered once, and a chain that goes on across them');

$rdir  = rotationDir();
$rpath = "{$rdir}/journal.log";
$rlog  = new AuditLog($rpath, $secret, rotateAfter: 3);
$acts  = [];
for ($i = 0; $i < 7; $i++) {
    $acts[] = $rlog->append(['action' => "a{$i}"]);
}
namesIn($rdir) === ['journal.1.log', 'journal.2.log', 'journal.log', 'journal.log.gate', 'journal.log.lock']
    ? ok('rotateAfter 3, seven acts: two archives numbered before the extension, the current file at the path given, the lock and the gate in files of their own')
    : ko('the files of a rotating log are not the ones announced', json_encode(namesIn($rdir)));
array_column($acts, 'seq') === [0, 1, 2, 4, 5, 7, 8]
    ? ok('seq goes on across files: the acts carry 0, 1, 2, 4, 5, 7, 8 — 3 and 6 open the new files')
    : ko('seq does not go on across files', json_encode(array_column($acts, 'seq')));
$opening = json_decode((string) strtok((string) file_get_contents($rpath), "\n"), true);
($opening['event'] ?? null) === [AuditLog::RESERVED_KEY => 'segment', 'previous' => 'journal.2.log', 'head' => '5:' . $acts[4]['hmac'], 'count' => 3, 'witnessed' => false]
    && ($opening['prev'] ?? null) === $acts[4]['hmac'] && ($opening['seq'] ?? null) === 6
    ? ok('the new file opens on the archive: its name, its head and its count, chained on its last entry')
    : ko('the opening entry does not seal the archive it follows', json_encode($opening));
$r = $rlog->verifyAll();
$r['ok'] && $r['count'] === 9 && $r['total'] === 9 && $r['segments'] === 3 && ($r['head']['seq'] ?? null) === 8
    ? ok('verifyAll() walks the three files and their links: 9 entries, total 9')
    : ko('verifyAll() does not verify the whole rotated log', json_encode($r));
$r = $rlog->verifyUnanchored();
$r['ok'] && $r['count'] === 3 && $r['total'] === 9
    ? ok('verifyUnanchored() reads the current file alone: 3 entries verified, total 9')
    : ko('verifyUnanchored() did not read the current file alone', json_encode($r));
array_column($rlog->readAll(), 'seq') === range(0, 8)
    ? ok('readAll() lists every entry of every file, in order')
    : ko('readAll() does not list the whole log', json_encode(array_column($rlog->readAll(), 'seq')));
$oldAnchor = '1:' . $acts[1]['hmac'];
$r = $rlog->verify($oldAnchor);
$r['ok'] && $r['count'] === 9
    ? ok('an anchor taken two rotations ago is found in its archive, each link checked on the way')
    : ko('an anchor in an archive was not found', json_encode($r));
$firstArchive = md5_file("{$rdir}/journal.1.log");
try {
    $rlog->append(['action' => 'anchored'], $oldAnchor);
    is_file("{$rdir}/journal.3.log") && md5_file("{$rdir}/journal.1.log") === $firstArchive && $rlog->verifyAll()['ok']
        ? ok('append() given an anchor from an archive writes, rotates as due, and never renumbers: journal.1.log is byte for byte what it was')
        : ko('the anchored append did not rotate, or renumbered an archive');
} catch (RuntimeException $e) {
    ko('append() refused an anchor held by an archive', $e->getMessage());
}

section('Rotation — a rotation that fails writes the act nowhere, and the next one finishes it');

/** Append to $log until its current file $path holds $upTo entries: the next append rotates. */
function fillTo(AuditLog $log, string $path, int $upTo): void
{
    while (lineCounts($path)[0] < $upTo) {
        $log->append(['action' => 'fill']);
    }
}

/** The archive the next rotation of `journal.log` in $dir names. */
function nextArchiveIn(string $dir): string
{
    $numbers = array_map(static fn (string $f): int => (int) explode('.', basename($f))[1], glob("{$dir}/journal.*.log") ?: []);
    return sprintf('%s/journal.%d.log', $dir, ($numbers === [] ? 0 : max($numbers)) + 1);
}

fillTo($rlog, $rpath, 3);
$inTheWay = nextArchiveIn($rdir);
file_put_contents($inTheWay, "not an archive\n");
$rlog->append(['action' => 'past a file in the way']);
$r    = $rlog->verifyAll();
$past = sprintf('%s/journal.%d.log', $rdir, (int) explode('.', basename($inTheWay))[1] + 1);
file_get_contents($inTheWay) === "not an archive\n" && is_file($past) && !$r['ok'] && $r['reason'] === 'segment-mismatch'
    ? ok('a file in the way of the numbering is never overwritten: the rotation numbers past it, and verifyAll() names it, outside the chain')
    : ko('a file in the way of the numbering was overwritten, or went unseen', json_encode($r));
unlink($inTheWay);
$rlog->verifyAll()['ok']
    ? ok('once it is gone the log verifies: an archive is found by the name its opening entry gives, not by counting')
    : ko('a gap in the numbering broke the log', json_encode($rlog->verifyAll()));

fillTo($rlog, $rpath, 3);
if (posix_getuid() === 0) {
    echo "  ⏭️  rotation refusée par le répertoire : NON ÉPROUVÉ ici (lancé en root, qui outrepasse les droits)\n";
} else {
    $before = lineCounts($rpath);
    $next   = nextArchiveIn($rdir);
    chmod($rdir, 0500);
    try {
        $rlog->append(['action' => 'in a closed directory']);
        ko('a rotation went through in a directory that cannot be written');
    } catch (RuntimeException) {
        chmod($rdir, 0700);
        lineCounts($rpath) === $before && !is_file($next)
            ? ok('a rename that fails fails the append: no archive, no act')
            : ko('a failed rename left an archive or an act');
    }
    chmod($rdir, 0700);
}

$cutArchive = nextArchiveIn($rdir);
rename($rpath, $cutArchive);
$lastSeq = (int) json_decode((string) array_slice(file($cutArchive, FILE_IGNORE_NEW_LINES), -1)[0], true)['seq'];
$r = $rlog->verifyUnanchored();
$r['ok'] && ($r['head']['seq'] ?? null) === $lastSeq && $r['total'] === $lastSeq + 1
    ? ok('a rotation cut short — the archive renamed, no current file — reads as its last archive, never as an empty log')
    : ko('a rotation cut short read as something else', json_encode($r));
$cutDone = $rlog->append(['action' => 'after the cut']);
$first   = json_decode((string) strtok((string) file_get_contents($rpath), "\n"), true);
($first['event']['previous'] ?? null) === basename($cutArchive) && ($first['seq'] ?? null) === $lastSeq + 1
    && $cutDone['seq'] === $lastSeq + 2 && $rlog->verifyAll()['ok']
    ? ok('the next append finishes it: the new file opens on that archive, and seq goes on, never back to 0')
    : ko('a rotation cut short was not finished', json_encode([$first, $cutDone['seq'], $rlog->verifyAll()]));

$cutArchive = nextArchiveIn($rdir);
rename($rpath, $cutArchive);
file_put_contents($rpath, '{"seq":99,"ts":"cut');
$rlog->append(['action' => 'after a cut first write']);
$first = json_decode((string) (file($rpath, FILE_IGNORE_NEW_LINES)[1] ?? ''), true);
$r     = $rlog->verifyAll();
($first['event']['lines'] ?? null) === 1 && ($first['event']['previous'] ?? null) === basename($cutArchive) && $r['ok'] && $r['quarantined'] === 1
    ? ok('a new file whose first write was cut short: its opening entry quarantines the line in front of it')
    : ko('a cut first write of a new file was not covered', json_encode([$first, $r]));
$covered = file($rpath, FILE_IGNORE_NEW_LINES);
$covered[0] = str_replace('cut', 'cux', $covered[0]);
file_put_contents($rpath, implode("\n", $covered) . "\n");
$r = $rlog->verifyAll();
!$r['ok'] && $r['reason'] === 'chain'
    ? ok('the line an opening entry covers, changed afterwards, breaks the chain')
    : ko('a change to the line an opening entry covers went unseen', json_encode($r));

$qdir  = rotationDir();
$qrot  = "{$qdir}/journal.log";
$qrlog = new AuditLog($qrot, $secret, rotateAfter: 3);
$qrlog->append(['action' => 'q0']);
$qrlog->append(['action' => 'q1']);
file_put_contents($qrot, '{"seq":2,"ts":"cut', FILE_APPEND);
$qrlog->append(['action' => 'q2']);
$lastOfArchive = json_decode((string) array_slice(file("{$qdir}/journal.1.log", FILE_IGNORE_NEW_LINES), -1)[0], true);
($lastOfArchive['event'][AuditLog::RESERVED_KEY] ?? null) === 'quarantine' && ($r = $qrlog->verifyAll())['ok'] && $r['quarantined'] === 1
    ? ok('a cut tail is quarantined in the file it covers, before the rotation')
    : ko('the quarantine did not stay in the file it covers', json_encode([$lastOfArchive, $qrlog->verifyAll()]));

section('Rotation — what verifyAll() sees that the current file cannot');

/** @return array{0: string, 1: string, 2: AuditLog, 3: list<array<string, mixed>>} nine entries over three files */
function rotatedLog(string $secret): array
{
    $dir  = rotationDir();
    $path = "{$dir}/journal.log";
    $log  = new AuditLog($path, $secret, rotateAfter: 3);
    $acts = [];
    for ($i = 0; $i < 7; $i++) {
        $acts[] = $log->append(['action' => "a{$i}"]);
    }
    return [$dir, $path, $log, $acts];
}

[$tdir, $tpath, $tlog] = rotatedLog($secret);
file_put_contents("{$tdir}/journal.1.log", str_replace('"a1"', '"A1"', (string) file_get_contents("{$tdir}/journal.1.log")));
$r = $tlog->verifyAll();
!$r['ok'] && $r['reason'] === 'chain' && $r['brokenAt'] === 1 && $tlog->verifyUnanchored()['ok']
    ? ok('an archive edited: verifyAll() breaks at seq 1, while verifyUnanchored(), on the current file alone, cannot see it')
    : ko('an edited archive was not seen by verifyAll()', json_encode($r));
try {
    $tlog->readAll();
    ko('readAll() listed a log with an edited archive');
} catch (RuntimeException) {
    ok('readAll() refuses a log with an edited archive');
}

[$tdir, $tpath, $tlog, $tacts] = rotatedLog($secret);
unlink("{$tdir}/journal.2.log");
$r = $tlog->verifyAll();
!$r['ok'] && $r['reason'] === 'segment-missing' && $r['brokenAt'] === 5
    ? ok('an archive deleted: segment-missing, before seq 6 that opened on it')
    : ko('a deleted archive was not reported missing', json_encode($r));
try {
    $tlog->append(['action' => 'over a gap'], '1:' . $tacts[1]['hmac']);
    ko('append() given an anchor that only a deleted archive held wrote');
} catch (Pierroons\SelfDataGuard\Escrow\AuditAnchorException $e) {
    $e->found === 'truncated'
        ? ok('append() given an anchor held only by a deleted archive refuses it as truncated')
        : ko('refused, but not as truncated', $e->found);
}

[$tdir, $tpath, $tlog] = rotatedLog($secret);
copy("{$tdir}/journal.1.log", "{$tdir}/journal.7.log");
$r = $tlog->verifyAll();
!$r['ok'] && $r['reason'] === 'segment-mismatch' && $r['brokenAt'] === null
    ? ok('an archive on disk that the chain does not reach: segment-mismatch')
    : ko('a stray archive went unseen', json_encode($r));

[$tdir, $tpath, $tlog] = rotatedLog($secret);
$one = (string) file_get_contents("{$tdir}/journal.1.log");
file_put_contents("{$tdir}/journal.1.log", (string) file_get_contents("{$tdir}/journal.2.log"));
file_put_contents("{$tdir}/journal.2.log", $one);
$r = $tlog->verifyAll();
!$r['ok'] && $r['reason'] === 'segment-mismatch' && $r['brokenAt'] === 6
    ? ok('two archives swapped: the file opening on journal.2.log finds another one there — segment-mismatch at seq 6')
    : ko('swapped archives went unseen', json_encode($r));

[$tdir, $tpath, $tlog] = rotatedLog($secret);
$cur = file($tpath, FILE_IGNORE_NEW_LINES);
$cur[1] = str_replace('"a5"', '"A5"', $cur[1]);
file_put_contents($tpath, implode("\n", $cur) . "\n");
$r = $tlog->verifyUnanchored();
!$r['ok'] && $r['reason'] === 'chain' && $r['brokenAt'] === 7 && $r['total'] === 7
    ? ok('brokenAt is a seq of the whole log: 7, not the line 1 of the current file — and total counts up to it')
    : ko('brokenAt is not in the seq of the whole log', json_encode($r));

section('Rotation — the mode, the lock, and a log that does not rotate');

$mdir = rotationDir();
$mlogr = new AuditLog("{$mdir}/journal.log", $secret, rotateAfter: 2, mode: 0o640);
foreach (['m0', 'm1', 'm2'] as $m) {
    $mlogr->append(['action' => $m]);
}
clearstatcache();
(fileperms("{$mdir}/journal.log") & 0o777) === 0o640 && (fileperms("{$mdir}/journal.1.log") & 0o777) === 0o640
    ? ok('with mode 0640, every file the log creates takes it, its first one included')
    : ko('a file of the log did not take the mode given', sprintf('%o %o', fileperms("{$mdir}/journal.log") & 0o777, fileperms("{$mdir}/journal.1.log") & 0o777));

$ndir = rotationDir();
$nlog = new AuditLog("{$ndir}/journal.log", $secret, rotateAfter: 2);
$nlog->append(['action' => 'n0']);
chmod("{$ndir}/journal.log", 0o600);
$lockInode = fileinode("{$ndir}/journal.log.lock");
$nlog->append(['action' => 'n1']);
$nlog->append(['action' => 'n2']);
clearstatcache();
(fileperms("{$ndir}/journal.log") & 0o777) === 0o600
    ? ok('without mode, a new file takes the mode of the file it follows')
    : ko('a new file did not take the mode of the one it follows', sprintf('%o', fileperms("{$ndir}/journal.log") & 0o777));
is_file("{$ndir}/journal.1.log") && fileinode("{$ndir}/journal.log.lock") === $lockInode
    ? ok('the lock file stays the same file across a rotation: a writer waiting through it locks what the next one locks')
    : ko('the lock file changed across a rotation');

$pdir = rotationDir();
$plog = new AuditLog("{$pdir}/journal.log", $secret);
for ($i = 0; $i < 12; $i++) {
    $plog->append(['action' => "p{$i}"]);
}
namesIn($pdir) === ['journal.log'] && $plog->verifyAll()['ok'] && $plog->verifyAll()['count'] === 12
    ? ok('without rotateAfter, nothing rotates and no lock file appears: a log of before 0.10.0 keeps its behaviour')
    : ko('a log without rotateAfter rotated, or left a lock file', json_encode(namesIn($pdir)));

$refused = 0;
foreach ([static fn () => new AuditLog($path, $secret, rotateAfter: 1), static fn () => new AuditLog($path, $secret, mode: 0o400), static fn () => new AuditLog($path, $secret, mode: 0o1777)] as $make) {
    try {
        $make();
    } catch (InvalidArgumentException) {
        $refused++;
    }
}
$refused === 3
    ? ok('rotateAfter under 2, a mode that takes the owner\'s write, or one past 0777, are refused')
    : ko('a rotation or a mode that cannot work was taken', "{$refused}/3 refused");

$cdir   = rotationDir();
$cpath  = "{$cdir}/journal.log";
$cwrite = 4;
$ceach  = 100;
$child  = sprintf(
    'require %s; $l = new Pierroons\SelfDataGuard\Escrow\AuditLog(%s, %s, rotateAfter: 25);'
    . ' for ($i = 0; $i < %d; $i++) { $l->append(["writer" => getmypid(), "n" => $i]); }',
    var_export(realpath(__DIR__ . '/../src/autoload.php'), true),
    var_export($cpath, true),
    var_export($secret, true),
    $ceach
);
$procs = [];
for ($w = 0; $w < $cwrite; $w++) {
    $procs[] = proc_open([PHP_BINARY, '-r', $child], [1 => ['pipe', 'w'], 2 => ['pipe', 'w']], $pipes);
}
$childFailures = 0;
foreach ($procs as $proc) {
    $childFailures += proc_close($proc) === 0 ? 0 : 1;
}
$r = (new AuditLog($cpath, $secret))->verifyAll();
try {
    $owned = array_filter((new AuditLog($cpath, $secret))->readAll(), static fn (array $e): bool => isset($e['event']['writer']));
    $pairs = array_unique(array_map(static fn (array $e): string => $e['event']['writer'] . '/' . $e['event']['n'], $owned));
} catch (RuntimeException) {
    $pairs = [];
}
$childFailures === 0 && $r['ok'] && count($pairs) === $cwrite * $ceach && $r['segments'] > 10
    ? ok(sprintf('%d writers × %d appends, rotateAfter 25: one unbroken chain over %d files, every act there once', $cwrite, $ceach, $r['segments']))
    : ko('concurrent appends across rotations broke the chain or lost an act', json_encode($r + ['acts' => count($pairs), 'child_failures' => $childFailures]));

section('Rotation — a number given once, the lock under the mode, the witness carried past a retention');

$nDir  = rotationDir();
$nPath = "{$nDir}/journal.log";
$nLog  = new AuditLog($nPath, $secret, rotateAfter: 3);
for ($i = 0; $i < 9; $i++) {
    $nLog->append(['action' => "numbered-{$i}"]);
}
$nArchives = array_values(array_filter(namesIn($nDir), static fn (string $n): bool => preg_match('/\A journal\.\d+\.log\z/x', $n) === 1));
$nHighest  = max(array_map(static fn (string $n): int => (int) explode('.', $n)[1], $nArchives));
unlink("{$nDir}/journal.{$nHighest}.log");
for ($i = 0; $i < 3; $i++) {
    $nLog->append(['action' => "after-retention-{$i}"]);
}
!is_file("{$nDir}/journal.{$nHighest}.log") && is_file("{$nDir}/journal." . ($nHighest + 1) . '.log')
    && $nLog->verifyAll()['reason'] === 'segment-missing'
    ? ok('the highest archive taken away, the next rotation numbers on: a retention reads as an archive missing, not as a forgery')
    : ko('a rotation gave again the number of an archive a retention took', json_encode([namesIn($nDir), $nLog->verifyAll()['reason']]));

$mDir  = rotationDir();
$umask = umask(0o000);
try {
    (new AuditLog("{$mDir}/journal.log", $secret, rotateAfter: 3, mode: 0o640))->append(['action' => 'locked']);
} finally {
    umask($umask);
}
clearstatcache();
(fileperms("{$mDir}/journal.log.lock") & 0o777) === 0o640 && (fileperms("{$mDir}/journal.log.gate") & 0o777) === 0o640
    ? ok('the lock and the gate the log creates take its mode, whatever the umask')
    : ko('the lock or the gate the log creates ignores its mode', sprintf('%o %o', fileperms("{$mDir}/journal.log.lock") & 0o777, @fileperms("{$mDir}/journal.log.gate") & 0o777));

$wDir  = rotationDir();
$wPath = "{$wDir}/journal.log";
$wLog  = new AuditLog($wPath, $secret, rotateAfter: 3);
$wLog->append(['action' => 'escrow-unlock-intent', 'witness' => 'SomeHeadWitness']);
$wIntent = (int) array_key_last($wLog->readAll());
for ($i = 0; $i < 7; $i++) {
    $wLog->append(['action' => "after-intent-{$i}"]);
}
$wHolder = $wLog->fileHolding($wIntent);
foreach (glob("{$wDir}/journal.*.log") ?: [] as $archive) {
    unlink($archive);
}
$wHolder !== null && basename($wHolder) === 'journal.1.log' && $wLog->fileHolding($wIntent) === null
    ? ok('fileHolding() names the archive that holds an entry, and none once it is gone')
    : ko('fileHolding() does not name the file of an entry', json_encode([$wHolder, $wLog->fileHolding($wIntent)]));
AuditLog::witnessedIn($wLog->readAll())
    ? ok('every archive removed, the log still says a witness took a head: the opening entry carries it')
    : ko('a retention erased the trace that a witness took a head', json_encode($wLog->readAll()));

$fDir  = rotationDir();
$fLog  = new AuditLog("{$fDir}/journal.log", $secret, rotateAfter: 3);
foreach (['first', 'second', 'escrow-unlock-intent'] as $act) {
    $fLog->append($act === 'escrow-unlock-intent' ? ['action' => $act, 'witness' => 'SomeHeadWitness'] : ['action' => $act]);
}
$fLog->append(['action' => 'escrow-unlock-denied', 'reason' => 'witness-failed']);
!AuditLog::witnessedIn($fLog->readAll())
    ? ok('an intention whose witness failed, the rotation landing between the two: no head is read as taken')
    : ko('a rotation between an intention and its refusal reads as a head taken', json_encode($fLog->readAll()));

$oDir = rotationDir();
$oLog = new AuditLog("{$oDir}/journal.log", $secret, rotateAfter: 3);
for ($i = 0; $i < 12; $i++) {
    $oLog->append(['action' => "off-chain-{$i}"]);
}
unlink("{$oDir}/journal.1.log");
copy("{$oDir}/journal.2.log", "{$oDir}/journal.9.log");
$oLog->verifyAll()['reason'] === 'segment-mismatch'
    ? ok('an archive standing outside the chain is seen even once an older one is missing')
    : ko('past an archive missing, verifyAll() no longer looks for one outside the chain', (string) $oLog->verifyAll()['reason']);

// -----------------------------------------------------------------------------

section('entriesSince() — the entries after a head, judged as append() judges it');

/** @param array<string, mixed> $entry */
function headOf(array $entry): string
{
    return $entry['seq'] . ':' . $entry['hmac'];
}

/**
 * What entriesSince() did with $anchor: the seqs it listed, or what it threw.
 *
 * @return array{list: list<int>}|array{throw: string}
 */
function since(AuditLog $log, string $anchor): array
{
    try {
        return ['list' => array_column($log->entriesSince($anchor), 'seq')];
    } catch (Pierroons\SelfDataGuard\Escrow\AuditAnchorException $e) {
        return ['throw' => 'anchor:' . $e->found];
    } catch (Pierroons\SelfDataGuard\Escrow\AuditLogBrokenException) {
        return ['throw' => 'broken'];
    } catch (InvalidArgumentException) {
        return ['throw' => 'malformed'];
    } catch (RuntimeException) {
        return ['throw' => 'unreadable'];
    }
}

/**
 * The entries entriesSince() lists after $anchor, or null when it throws: a
 * defect that throws reads red on its own line, not as a death of the bench.
 *
 * @return list<array<string, mixed>>|null
 */
function listed(AuditLog $log, string $anchor): ?array
{
    try {
        return $log->entriesSince($anchor);
    } catch (RuntimeException) {
        return null;
    }
}

/**
 * What verify($anchor) — a reader that shares no code with the verdict of
 * append() — says entriesSince($anchor) owes, on a log whose current file holds
 * together; $all: the entries the log held before it was tampered with.
 *
 * @param list<array<string, mixed>> $all
 * @return array{list: list<int>}|array{throw: string}
 */
function owed(AuditLog $log, string $anchor, array $all): array
{
    $r   = $log->verify($anchor);
    $seq = (int) explode(':', $anchor)[0];
    return match (true) {
        $r['ok'], $r['reason'] === 'unsigned-tail' => ['list' => array_values(array_filter(array_column($all, 'seq'), static fn (int $s): bool => $s > $seq))],
        in_array($r['reason'], ['truncated', 'segment-missing'], true) => ['throw' => 'anchor:truncated'],
        default => ['throw' => 'anchor:rewritten'],
    };
}

/**
 * The anchors of $all for which entriesSince() and verify() disagree.
 *
 * @param list<array<string, mixed>> $all
 * @return list<string>
 */
function disagreements(AuditLog $log, array $all): array
{
    $out = [];
    foreach ($all as $entry) {
        $got  = since($log, headOf($entry));
        $owed = owed($log, headOf($entry), $all);
        if ($got !== $owed) {
            $out[] = $entry['seq'] . ' → ' . json_encode($got) . ' owed ' . json_encode($owed);
        }
    }
    return $out;
}

/** Poll $ready every 10 ms for up to 5 s. */
function waitFor(callable $ready): bool
{
    for ($i = 0; $i < 500; $i++) {
        clearstatcache();
        if ($ready()) {
            return true;
        }
        usleep(10_000);
    }
    return false;
}

/** The line of $file that holds entry $seq rewritten by $edit, its signature left as it was. */
function editLine(string $file, int $seq, callable $edit): void
{
    $lines = file($file, FILE_IGNORE_NEW_LINES);
    foreach ($lines as $i => $line) {
        $rec = json_decode($line, true);
        if (is_array($rec) && ($rec['seq'] ?? null) === $seq) {
            $lines[$i] = $edit($line);
        }
    }
    file_put_contents($file, implode("\n", $lines) . "\n");
}

// A rotating log that holds what segments() knows: a quarantine, a rotation cut
// short and finished, opening entries — and, once listed, its oldest archive
// taken away by the host.
$sDir  = rotationDir();
$sPath = "{$sDir}/journal.log";
$sLog  = new AuditLog($sPath, $secret, rotateAfter: 3);
for ($i = 0; $i < 5; $i++) {
    $sLog->append(['action' => "s{$i}"]);
}
file_put_contents($sPath, '{"seq":99,"ts":"cut', FILE_APPEND);
$sLog->append(['action' => 'after-cut']);
for ($i = 5; $i < 8; $i++) {
    $sLog->append(['action' => "s{$i}"]);
}
$sNumbers = array_map(static fn (string $n): int => (int) explode('.', $n)[1], array_filter(namesIn($sDir), static fn (string $n): bool => preg_match('/\Ajournal\.\d+\.log\z/', $n) === 1));
rename($sPath, "{$sDir}/journal." . (max($sNumbers) + 1) . '.log');
for ($i = 8; $i < 11; $i++) {
    $sLog->append(['action' => "s{$i}"]);
}
$sAll   = $sLog->readAll();
$sKinds = array_count_values(array_map(static fn (array $e): string => (string) ($e['event'][AuditLog::RESERVED_KEY] ?? 'act'), $sAll));
unlink("{$sDir}/journal.1.log");
$sLeft  = $sLog->readAll();
($sKinds['quarantine'] ?? 0) === 1 && ($sKinds['segment'] ?? 0) >= 4 && count($sLeft) === count($sAll) - 3
    ? ok(sprintf('the log under test holds %d entries: a quarantine, %d opening entries one of which finishes a rotation cut short, and an archive removed', count($sAll), $sKinds['segment']))
    : ko('the log under test does not hold the states it is meant to', json_encode([$sKinds, count($sAll), count($sLeft)]));

$sBad = disagreements($sLog, $sAll);
$sBad === []
    ? ok(sprintf('for each of the %d heads, entriesSince() lists what verify() says the log holds after it, or refuses as it does — an anchor in the removed archive, or its head, reads truncated', count($sAll)))
    : ko('entriesSince() and verify() disagree on an anchor', implode(' · ', $sBad));

$sSlices = [];
foreach ($sLeft as $k => $entry) {
    if (listed($sLog, headOf($entry)) !== array_slice($sLeft, $k + 1)) {
        $sSlices[] = $entry['seq'];
    }
}
$sSlices === []
    ? ok('for each head still on disk, entriesSince() returns the very entries readAll() lists after it, quarantine and opening entries included')
    : ko('entriesSince() is not the slice of readAll() after its anchor', json_encode($sSlices));

$sHead = end($sLeft);
$sPrev = $sLeft[count($sLeft) - 2];
since($sLog, headOf($sHead)) === ['list' => []]
    && since($sLog, ($sHead['seq'] + 1) . ':' . $sHead['hmac']) === ['throw' => 'anchor:truncated']
    && since($sLog, $sHead['seq'] . ':' . $sPrev['hmac']) === ['throw' => 'anchor:rewritten']
    ? ok('the head lists nothing; a head past it reads truncated; a head with the hmac of another entry reads rewritten')
    : ko('the edges of the anchor are not judged', json_encode([since($sLog, headOf($sHead)), since($sLog, ($sHead['seq'] + 1) . ':' . $sHead['hmac']), since($sLog, $sHead['seq'] . ':' . $sPrev['hmac'])]));

$sForms = [(string) $sHead['seq'], '0' . headOf($sHead), headOf($sHead) . "\n", strtoupper(headOf($sHead)), ' ' . headOf($sHead)];
$sRefused = array_filter($sForms, static fn (string $a): bool => since($sLog, $a) === ['throw' => 'malformed']);
try {
    $sLog->verify('0' . headOf($sHead));
    $sVerifyRefuses = false;
} catch (InvalidArgumentException) {
    $sVerifyRefuses = true;
}
count($sRefused) === count($sForms) && $sVerifyRefuses
    ? ok('a bare seq, a leading zero, an end of line, an hmac in capitals, a leading space: refused as malformed — and by verify() as well')
    : ko('an anchor of another spelling is taken', json_encode(array_values(array_diff($sForms, $sRefused))) . ' verify: ' . var_export($sVerifyRefuses, true));

$eDir = rotationDir();
since(new AuditLog("{$eDir}/journal.log", $secret), '0:' . str_repeat('a', 64)) === ['throw' => 'anchor:truncated']
    ? ok('a log with no file reads truncated against a head: what was witnessed is no longer there')
    : ko('an absent log is not refused against a head', json_encode(since(new AuditLog("{$eDir}/journal.log", $secret), '0:' . str_repeat('a', 64))));

// The form the lab writes: no rotation, a quarantine.
$lDir  = rotationDir();
$lPath = "{$lDir}/journal.log";
$lLog  = new AuditLog($lPath, $secret);
for ($i = 0; $i < 4; $i++) {
    $lLog->append(['action' => "l{$i}"]);
}
file_put_contents($lPath, '{"seq":99,"ts":"cut', FILE_APPEND);
for ($i = 4; $i < 7; $i++) {
    $lLog->append(['action' => "l{$i}"]);
}
$lAll = $lLog->readAll();
$lBad = disagreements($lLog, $lAll);
$lBad === [] && count($lAll) === 8
    ? ok('a log that does not rotate, with a quarantine: each of its 8 heads lists what verify() says follows it')
    : ko('on a log that does not rotate, entriesSince() and verify() disagree', json_encode([$lBad, count($lAll)]));

// A tail that does not have the shape of an entry is not listed, and does not refuse.
$tLeft = [];
foreach ([[$sLog, $sPath], [$lLog, $lPath]] as [$tLog, $tPath]) {
    $tHead = headOf(array_slice($tLog->readAll(), -1)[0]);
    $tMid  = headOf(array_slice($tLog->readAll(), -3)[0]);
    file_put_contents($tPath, '{"seq":99,"ts":"cut', FILE_APPEND);
    $tLeft[] = [since($tLog, $tHead), count(since($tLog, $tMid)['list'] ?? [])];
    $tLog->append(['action' => 'after-tail']);
    $tLeft[] = array_map(static fn (array $e): string => (string) ($e['event'][AuditLog::RESERVED_KEY] ?? $e['event']['action']), listed($tLog, $tHead) ?? []);
}
// The rotating log's current file is full: its quarantine stays in the file it covers, and the act opens the next one.
$tLeft === [[['list' => []], 2], ['quarantine', 'segment', 'after-tail'], [['list' => []], 2], ['quarantine', 'after-tail']]
    ? ok('a cut tail, rotating or not: listed up to the head, no exception — and once the next append() quarantines it, the quarantine is listed')
    : ko('a tail without the shape of an entry is listed or refused', json_encode($tLeft));

// A current file broken mid-chain is an incident, whatever the anchor.
$bDir  = rotationDir();
$bPath = "{$bDir}/journal.log";
$bLog  = new AuditLog($bPath, $secret, rotateAfter: 3);
for ($i = 0; $i < 7; $i++) {
    $bLog->append(['action' => "b{$i}"]);
}
$bAll = $bLog->readAll();
editLine($bPath, 7, static fn (string $l): string => str_replace('"b5"', '"bX"', $l));
try {
    $bLog->append(['action' => 'over-it'], headOf($bAll[1]));
    $bAppend = 'appended';
} catch (RuntimeException $e) {
    $bAppend = $e instanceof Pierroons\SelfDataGuard\Escrow\AuditLogBrokenException ? 'broken' : get_class($e);
}
since($bLog, headOf($bAll[1])) === ['throw' => 'broken'] && since($bLog, headOf(end($bAll))) === ['throw' => 'broken'] && $bAppend === 'broken'
    ? ok('a current file broken mid-chain: AuditLogBrokenException for an anchor before the break and after it, as append() — never "rewritten"')
    : ko('a current file broken mid-chain is not told as an incident', json_encode([since($bLog, headOf($bAll[1])), since($bLog, headOf(end($bAll))), $bAppend]));

// An archive falsified, two archives swapped: refused from the first anchor whose walk crosses them, never a list.
$fDir2 = rotationDir();
$fPath2 = "{$fDir2}/journal.log";
$fLog2 = new AuditLog($fPath2, $secret, rotateAfter: 3);
for ($i = 0; $i < 7; $i++) {
    $fLog2->append(['action' => "f{$i}"]);
}
$fAll2 = $fLog2->readAll();
editLine("{$fDir2}/journal.2.log", 4, static fn (string $l): string => str_replace('"f3"', '"fX"', $l));
$fBad2   = disagreements($fLog2, $fAll2);
$fWalked = since($fLog2, headOf($fAll2[3]));
$sw      = rotationDir();
$swLog   = new AuditLog("{$sw}/journal.log", $secret, rotateAfter: 3);
for ($i = 0; $i < 10; $i++) {
    $swLog->append(['action' => "w{$i}"]);
}
$swAll = $swLog->readAll();
rename("{$sw}/journal.2.log", "{$sw}/journal.x.log");
rename("{$sw}/journal.3.log", "{$sw}/journal.2.log");
rename("{$sw}/journal.x.log", "{$sw}/journal.3.log");
$swBad = disagreements($swLog, $swAll);
$fBad2 === [] && $fWalked === ['throw' => 'anchor:rewritten'] && $swBad === [] && since($swLog, headOf($swAll[1])) === ['throw' => 'anchor:rewritten']
    ? ok('an archive falsified after the anchor, or two archives swapped: rewritten, never a list with a gap — and the anchors past them still list')
    : ko('an archive that does not hold is listed through', json_encode([$fBad2, $fWalked, $swBad]));

// The gain, without a stopwatch: an archive older than the anchor is not read.
$gDir2 = rotationDir();
$gLog2 = new AuditLog("{$gDir2}/journal.log", $secret, rotateAfter: 3);
for ($i = 0; $i < 7; $i++) {
    $gLog2->append(['action' => "o{$i}"]);
}
$gAll2 = $gLog2->readAll();
editLine("{$gDir2}/journal.1.log", 1, static fn (string $l): string => str_replace('"o1"', '"oX"', $l));
try {
    $gLog2->readAll();
    $gReadAll = 'listed';
} catch (Pierroons\SelfDataGuard\Escrow\AuditLogBrokenException) {
    $gReadAll = 'broken';
}
$gReadAll === 'broken' && since($gLog2, headOf($gAll2[5])) === ['list' => [6, 7, 8]]
    ? ok('an archive older than the anchor falsified: readAll() refuses, entriesSince() answers — it reads from the file that holds the anchor, no older one')
    : ko('entriesSince() reads past the file that holds its anchor', json_encode([$gReadAll, since($gLog2, headOf($gAll2[5]))]));

// What a line carries outside its signature does not come back.
$kDir  = rotationDir();
$kPath = "{$kDir}/journal.log";
$kLog  = new AuditLog($kPath, $secret);
foreach (['k0', 'k1', 'k2'] as $k) {
    $kLog->append(['action' => $k]);
}
editLine($kPath, 1, static fn (string $l): string => substr($l, 0, -1) . ',"note":"added after"}');
$kFields = ['seq', 'ts', 'event', 'prev', 'hmac'];
$kLog->verifyAll()['ok'] && array_keys($kLog->readAll()[1]) === $kFields && array_keys((listed($kLog, headOf($kLog->readAll()[0])) ?? [[]])[0]) === $kFields
    ? ok('a key added to a line outside its signature: the chain holds, and neither readAll() nor entriesSince() returns it')
    : ko('a key the signature does not cover comes back with the entry', json_encode($kLog->readAll()[1]));

// A file that cannot be read establishes nothing.
if (posix_getuid() === 0) {
    echo "  ⏭️  fichier illisible : NON ÉPROUVÉ ici (lancé en root, qui outrepasse les droits)\n";
} else {
    $uDir  = rotationDir();
    $uLog  = new AuditLog("{$uDir}/journal.log", $secret, rotateAfter: 3);
    for ($i = 0; $i < 4; $i++) {
        $uLog->append(['action' => "u{$i}"]);
    }
    $uHead = headOf($uLog->readAll()[0]);
    chmod("{$uDir}/journal.log", 0o000);
    $uGot = since($uLog, $uHead);
    chmod("{$uDir}/journal.log", 0o600);
    $uGot === ['throw' => 'unreadable']
        ? ok('a file of the log that cannot be read: RuntimeException — neither an anchor lost nor an incident')
        : ko('an unreadable file is answered as something established', json_encode($uGot));
}

// The gate. A read under way holds the lock shared; a writer arrives, takes the
// gate and waits for the lock; a reader arriving then waits for that writer.
/** Whether a process holds the gate of $path exclusively. */
function gateHeld(string $path): bool
{
    $g = @fopen("{$path}.gate", 'r');
    if ($g === false) {
        return false;
    }
    $free = flock($g, LOCK_SH | LOCK_NB);
    if ($free) {
        flock($g, LOCK_UN);
    }
    fclose($g);
    return !$free;
}

$wgDir  = rotationDir();
$wgPath = "{$wgDir}/journal.log";
$wgLog  = new AuditLog($wgPath, $secret, rotateAfter: 50);
for ($i = 0; $i < 3; $i++) {
    $wgLog->append(['action' => "g{$i}"]);
}
$wgHead = headOf(array_slice($wgLog->readAll(), -1)[0]);
$wgHeld = "{$wgDir}/reader-holds";
$wgPipe = [1 => ['pipe', 'w'], 2 => ['pipe', 'w']];
$wgReader = proc_open(['timeout', '20', PHP_BINARY, '-r', sprintf(
    '$f = fopen(%s, "r"); flock($f, LOCK_SH); touch(%s); usleep(1_500_000); flock($f, LOCK_UN);',
    var_export("{$wgPath}.lock", true),
    var_export($wgHeld, true)
)], $wgPipe, $wgPipes1);
$wgReading = waitFor(static fn (): bool => is_file($wgHeld));
$wgWriter = proc_open(['timeout', '20', PHP_BINARY, '-r', sprintf(
    'require %s; (new Pierroons\SelfDataGuard\Escrow\AuditLog(%s, %s, rotateAfter: 50))->append(["action" => "gated"]);',
    var_export(realpath(__DIR__ . '/../src/autoload.php'), true),
    var_export($wgPath, true),
    var_export($secret, true)
)], $wgPipe, $wgPipes2);
$wgWritten = static fn (): bool => str_contains((string) @file_get_contents($wgPath), '"gated"');
$wgArrived = $wgReading && waitFor(static fn (): bool => gateHeld($wgPath) || $wgWritten());
usleep(200_000);
$wgWaited  = $wgArrived && !$wgWritten();
$wgGate    = $wgWaited && gateHeld($wgPath);
$wgListed  = [];
if ($wgGate) {
    // In a child under a time limit: readers and writers that lock in opposite orders hang there, and read red here.
    $wgArriving = proc_open(['timeout', '10', PHP_BINARY, '-r', sprintf(
        'require %s; echo json_encode(array_column(array_column((new Pierroons\SelfDataGuard\Escrow\AuditLog(%s, %s, rotateAfter: 50))->entriesSince(%s), "event"), "action"));',
        var_export(realpath(__DIR__ . '/../src/autoload.php'), true),
        var_export($wgPath, true),
        var_export($secret, true),
        var_export($wgHead, true)
    )], $wgPipe, $wgPipes3);
    $wgOut     = (string) stream_get_contents($wgPipes3[1]);
    $wgArrived = proc_close($wgArriving);
    $wgListed  = $wgArrived === 0 ? json_decode($wgOut, true) : ['exit' => $wgArrived];
}
$wgCodes   = [proc_close($wgReader), proc_close($wgWriter)];
$wgWaited
    ? ok('a writer of a rotating log waits for the read under way: its line is not written while a reader holds the lock')
    : ko('a writer of a rotating log wrote while a read was under way', json_encode(['reading' => $wgReading, 'arrived' => $wgArrived]));
$wgGate && $wgListed === ['gated'] && $wgCodes === [0, 0]
    ? ok('a reader that arrives while that writer waits at the gate waits for it in turn, and lists its entry')
    : ko('a reader that arrives while a writer waits went ahead of it', json_encode(['gate held' => $wgGate, 'listed' => $wgListed, 'codes' => $wgCodes]));

// The gate is crossed, not held: while a reader reads, the gate is free for the next writer.
$xgDir  = rotationDir();
$xgPath = "{$xgDir}/journal.log";
$xgLog  = new AuditLog($xgPath, $secret, rotateAfter: 100_000);
$xgRecord = new ReflectionMethod(AuditLog::class, 'record');
$xgLine   = new ReflectionMethod(AuditLog::class, 'line');
$xgOut  = '';
$xgPrev = '';
for ($i = 0; $i < 40_000; $i++) {
    $rec    = $xgRecord->invoke($xgLog, $i, ['action' => "x{$i}"], $xgPrev);
    $xgPrev = (string) $rec['hmac'];
    $xgOut .= $xgLine->invoke($xgLog, $rec);
}
file_put_contents($xgPath, $xgOut);
unset($xgOut);
$xgHead = headOf($xgLog->append(['action' => 'x-last']));
/** Whether a process holds $file locked, as the mode $how would conflict with. */
function lockedAgainst(string $file, int $how): bool
{
    $h = @fopen($file, 'r');
    if ($h === false) {
        return false;
    }
    $free = flock($h, $how | LOCK_NB);
    if ($free) {
        flock($h, LOCK_UN);
    }
    fclose($h);
    return !$free;
}
$xgReader = proc_open(['timeout', '20', PHP_BINARY, '-d', 'memory_limit=512M', '-r', sprintf(
    'require %s; (new Pierroons\SelfDataGuard\Escrow\AuditLog(%s, %s, rotateAfter: 100_000))->entriesSince(%s);',
    var_export(realpath(__DIR__ . '/../src/autoload.php'), true),
    var_export($xgPath, true),
    var_export($secret, true),
    var_export($xgHead, true)
)], [1 => ['pipe', 'w'], 2 => ['pipe', 'w']], $xgPipes);
$xgReading = false;
for ($i = 0; $i < 5000 && !$xgReading; $i++) {
    $xgReading = lockedAgainst("{$xgPath}.lock", LOCK_EX);
    $xgReading || usleep(1_000);
}
usleep(10_000);
$xgGateHeld  = lockedAgainst("{$xgPath}.gate", LOCK_EX);
$xgStill     = lockedAgainst("{$xgPath}.lock", LOCK_EX);
$xgCode      = proc_close($xgReader);
$xgReading && $xgStill && !$xgGateHeld && $xgCode === 0
    ? ok('a reader crosses the gate: once it holds the lock and reads, the gate is free for the next writer')
    : ko('a reader holds the gate while it reads', json_encode(['reading' => $xgReading, 'still reading' => $xgStill, 'gate held' => $xgGateHeld, 'code' => $xgCode]));

// A writer that cannot open the gate appends nothing — it does not write without it.
$ngDir  = rotationDir();
$ngPath = "{$ngDir}/journal.log";
$ngLog  = new AuditLog($ngPath, $secret, rotateAfter: 50);
$ngLog->append(['action' => 'before']);
unlink("{$ngPath}.gate");
mkdir("{$ngPath}.gate");
$ngBefore = md5_file($ngPath);
try {
    $ngLog->append(['action' => 'without-gate']);
    $ngGot = 'appended';
} catch (RuntimeException $e) {
    $ngGot = str_contains($e->getMessage(), 'Cannot open the gate') ? 'refused' : $e->getMessage();
}
$ngUnchanged = md5_file($ngPath) === $ngBefore;
rmdir("{$ngPath}.gate");
$ngLog->append(['action' => 'after']);
$ngGot === 'refused' && $ngUnchanged && array_column(array_column($ngLog->readAll(), 'event'), 'action') === ['before', 'after']
    ? ok('a writer that cannot open the gate is refused and writes nothing; the gate back, the next append goes through')
    : ko('a writer that cannot open the gate wrote anyway', json_encode([$ngGot, $ngUnchanged]));

// -----------------------------------------------------------------------------

echo "\n";
echo "═══════════════════════════════════════════════════════════════\n";
echo "  AuditLog Sanity — {$passes} passed, {$failures} failed\n";
echo "═══════════════════════════════════════════════════════════════\n\n";

exit($failures === 0 ? 0 : 1);
