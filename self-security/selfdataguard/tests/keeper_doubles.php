<?php

declare(strict_types=1);

/**
 * Keepers that each break one clause of the EscrowKeeper contract: what the
 * keeper conformance suite must fail, on the case that names the clause.
 */

require_once __DIR__ . '/keeper_fixture.php';

use Pierroons\SelfDataGuard\Escrow\KeeperSeal;

/** Gives public keys that are not keys. */
final class BadKeysKeeper extends BenchKeeper
{
    public function publicKeys(): array
    {
        return ['sign' => 'not a key', 'box' => 'not a key'];
    }
}

/** Takes any box for any read: a box moved from one record to another is released as the other's. */
final class OpensAnyBoxKeeper extends BenchKeeper
{
    public function announce(string $escrowId, string $outerBox, string $userId, string $caseRef, int $seq, string $hmac): int
    {
        $this->pending[$this->keyOf($escrowId, $caseRef, $outerBox)] ??= ['case' => $caseRef, 'due' => $this->time(), 'box' => KeeperSeal::boxPrint($outerBox)];
        return $this->time();
    }
}

/** Moves the deadline of a read announced again with the same box. */
final class MovingDeadlineKeeper extends BenchKeeper
{
    public function announce(string $escrowId, string $outerBox, string $userId, string $caseRef, int $seq, string $hmac): int
    {
        $due = parent::announce($escrowId, $outerBox, $userId, $caseRef, $seq, $hmac);
        $this->pending[$this->keyOf($escrowId, $caseRef, $outerBox)]['due'] = $due + 1;
        return $due + 1;
    }
}

/** Drops the announcement of a case when another box of the escrow is announced for it: whoever holds one more box puts the read off for ever. */
final class RestartingKeeper extends BenchKeeper
{
    public function announce(string $escrowId, string $outerBox, string $userId, string $caseRef, int $seq, string $hmac): int
    {
        $print = KeeperSeal::boxPrint($outerBox);
        foreach ($this->keysOfCase(bin2hex($escrowId), $caseRef) as $key) {
            if ($this->pending[$key]['box'] !== $print) {
                unset($this->pending[$key]);
            }
        }
        return parent::announce($escrowId, $outerBox, $userId, $caseRef, $seq, $hmac);
    }
}

/** Holds the case, not the box — the contract before 0.10.0: a box kept from a copy is handed back under the time of another, with no delay of its own. */
final class CaseHoldingKeeper extends BenchKeeper
{
    protected function keyOf(string $escrowId, string $caseRef, string $outerBox): string
    {
        return bin2hex($escrowId) . '|' . $caseRef . '|';
    }
}

/** Records no box in what it signs: two boxes read under one case look alike to the holder. */
final class BoxlessAttestationKeeper extends BenchKeeper
{
    public function attest(string $escrowId, string $nonce): string
    {
        [$pending, $releases] = [$this->pending, $this->releases];
        $this->pending  = array_map(static fn (array $p): array => ['box' => ''] + $p, $pending);
        $this->releases = array_map(static fn (array $list): array => array_map(static fn (array $r): array => ['box' => ''] + $r, $list), $releases);
        try {
            return parent::attest($escrowId, $nonce);
        } finally {
            [$this->pending, $this->releases] = [$pending, $releases];
        }
    }
}

/** Takes a box whose objection key is not the one its escrowId names: whoever forges a box objects in the holder's place. */
final class ForeignKeyKeeper extends BenchKeeper
{
    protected function fits(array $box, string $escrowId): bool
    {
        return hash_equals($box['escrowId'], $escrowId);
    }
}

/** Takes a box without objection key for an escrow sealed with one. */
final class KeylessAfterKeyedKeeper extends BenchKeeper
{
    protected function refusesKeyless(string $escrowIdHex): bool
    {
        return false;
    }
}

/** Hands back another inner box than the one the outer box holds. */
final class WrongInnerKeeper extends BenchKeeper
{
    public function release(string $escrowId, string $outerBox, string $caseRef, int $seq, string $hmac): string
    {
        return strrev(parent::release($escrowId, $outerBox, $caseRef, $seq, $hmac));
    }
}

/** Hands the box back and records nothing: the holder never sees the read. */
final class UnrecordedReleaseKeeper extends BenchKeeper
{
    public function release(string $escrowId, string $outerBox, string $caseRef, int $seq, string $hmac): string
    {
        $inner = parent::release($escrowId, $outerBox, $caseRef, $seq, $hmac);
        array_pop($this->releases[bin2hex($escrowId)]);
        return $inner;
    }
}

/** Releases what was never announced. */
final class UnannouncedReleaseKeeper extends BenchKeeper
{
    public function release(string $escrowId, string $outerBox, string $caseRef, int $seq, string $hmac): string
    {
        $this->pending[$this->keyOf($escrowId, $caseRef, $outerBox)] ??= ['case' => $caseRef, 'due' => $this->time(), 'box' => KeeperSeal::boxPrint($outerBox)];
        return parent::release($escrowId, $outerBox, $caseRef, $seq, $hmac);
    }
}

/** Refuses a log head that is not above the last one it took: a new audit log, or one head forced high, closes it. */
final class HeadJudgeKeeper extends BenchKeeper
{
    private int $lastSeq = -1;

    public function release(string $escrowId, string $outerBox, string $caseRef, int $seq, string $hmac): string
    {
        if ($seq <= $this->lastSeq) {
            throw new RuntimeException("The log head {$seq} is not above the last one this keeper took ({$this->lastSeq})");
        }
        $this->lastSeq = $seq;
        return parent::release($escrowId, $outerBox, $caseRef, $seq, $hmac);
    }
}

/** Hands the box back before the delay ends. */
final class EarlyReleaseKeeper extends BenchKeeper
{
    public function release(string $escrowId, string $outerBox, string $caseRef, int $seq, string $hmac): string
    {
        $key = $this->keyOf($escrowId, $caseRef, $outerBox);
        if (isset($this->pending[$key])) {
            $this->pending[$key]['due'] = min($this->pending[$key]['due'], $this->time());
        }
        return parent::release($escrowId, $outerBox, $caseRef, $seq, $hmac);
    }
}

/** Lets an announcement lapse as soon as it falls due: a ceremony run again a minute late never reads. */
final class LapsesAtOnceKeeper extends BenchKeeper
{
    protected function lapsed(array $held): bool
    {
        return $this->time() > $held['due'];
    }
}

/** Ends the announcement at its first release: whoever releases a box of their own first leaves the operator nothing. */
final class ConsumingReleaseKeeper extends BenchKeeper
{
    public function release(string $escrowId, string $outerBox, string $caseRef, int $seq, string $hmac): string
    {
        $inner = parent::release($escrowId, $outerBox, $caseRef, $seq, $hmac);
        unset($this->pending[$this->keyOf($escrowId, $caseRef, $outerBox)]);
        return $inner;
    }
}

/** Never lets an announcement lapse: one made months ago is released today. */
final class NeverLapsesKeeper extends BenchKeeper
{
    protected function lapsed(array $held): bool
    {
        return false;
    }
}

/** Signs once per escrow, and hands that attestation back for every later request. */
final class StaleAttestationKeeper extends BenchKeeper
{
    /** @var array<string, string> */
    private array $signed = [];

    public function attest(string $escrowId, string $nonce): string
    {
        return $this->signed[$escrowId] ??= parent::attest($escrowId, $nonce);
    }
}

/** Takes any objection: the administrator objects in the holder's place. */
final class ObjectionBlindKeeper extends BenchKeeper
{
    public function object(string $escrowId, string $caseRef, string $token): void
    {
        if ($this->caseHeld($escrowId, $caseRef)) {
            $this->objections[bin2hex($escrowId) . '|' . $caseRef] = true;
        }
    }
}

/** Takes an objection to a case nothing announced: the holder is told "objected" for a read that goes on elsewhere. */
final class ObjectionWithoutAnnouncementKeeper extends BenchKeeper
{
    protected function caseHeld(string $escrowId, string $caseRef): bool
    {
        return true;
    }
}

/** Clears an objection when the read is announced again. */
final class ForgetsObjectionKeeper extends BenchKeeper
{
    public function announce(string $escrowId, string $outerBox, string $userId, string $caseRef, int $seq, string $hmac): int
    {
        unset($this->objections[bin2hex($escrowId) . '|' . $caseRef]);
        return parent::announce($escrowId, $outerBox, $userId, $caseRef, $seq, $hmac);
    }
}

/** Takes a retirement and keeps serving the escrow: the keeper the deployment replaced stays a door. */
final class ForgetsRetirementKeeper extends BenchKeeper
{
    public function retire(string $escrowId, string $token): void
    {
        parent::retire($escrowId, $token);
        unset($this->retired[bin2hex($escrowId)]);
    }
}

/** Holds an announcement by case and box, whatever the escrow, and hands back any box it opens: a box of another escrow reads under this one's announcement. */
final class AnyEscrowReleaseKeeper extends BenchKeeper
{
    protected function keyOf(string $escrowId, string $caseRef, string $outerBox): string
    {
        return $caseRef . '|' . KeeperSeal::boxPrint($outerBox);
    }

    protected function releasedBox(string $escrowId, string $outerBox): array
    {
        return $this->openForBench($outerBox);
    }
}

/** Checks which key a retirement token carries, not its signature nor the keeper it names: a former keeper replays it here. */
final class UnboundRetirementKeeper extends BenchKeeper
{
    public function retire(string $escrowId, string $token): void
    {
        if (!hash_equals(KeeperSeal::escrowIdFor(substr($token, 0, SODIUM_CRYPTO_SIGN_PUBLICKEYBYTES)), $escrowId)) {
            throw new RuntimeException('This retirement is not signed by the key this escrow is named after');
        }
        $this->retired[bin2hex($escrowId)] = true;
    }
}

/** Refuses a retirement it already took: the next deposit cannot go through. */
final class RetiresOnceKeeper extends BenchKeeper
{
    public function retire(string $escrowId, string $token): void
    {
        if (isset($this->retired[bin2hex($escrowId)])) {
            throw new RuntimeException('This escrow is already retired here');
        }
        parent::retire($escrowId, $token);
    }
}

/** Takes no objection to a read once released: the holder who sees the release cannot stop the next one. */
final class NoObjectionAfterReleaseKeeper extends BenchKeeper
{
    public function object(string $escrowId, string $caseRef, string $token): void
    {
        if (in_array($caseRef, array_column($this->releases[bin2hex($escrowId)] ?? [], 'case'), true)) {
            throw new RuntimeException('This read was released already');
        }
        parent::object($escrowId, $caseRef, $token);
    }
}

/** Takes a retirement and never says so: the holder whose re-sealing did not land sees an escrow that reads. */
final class UnsaidRetirementKeeper extends BenchKeeper
{
    public function attest(string $escrowId, string $nonce): string
    {
        $retired = $this->retired;
        $this->retired = [];
        try {
            return parent::attest($escrowId, $nonce);
        } finally {
            $this->retired = $retired;
        }
    }
}

/** Forgets what it released and holds announced when it takes a retirement: the holder loses the record of past reads. */
final class ForgetsHistoryOnRetireKeeper extends BenchKeeper
{
    public function retire(string $escrowId, string $token): void
    {
        parent::retire($escrowId, $token);
        $hex = bin2hex($escrowId);
        unset($this->releases[$hex]);
        foreach (array_keys($this->pending) as $key) {
            if (str_starts_with($key, $hex . '|')) {
                unset($this->pending[$key]);
            }
        }
    }
}

/** Takes any consent: the administrator consents in the holder's place. */
final class ConsentBlindKeeper extends BenchKeeper
{
    protected function consentVerifies(string $token, string $escrowId, string $caseRef): bool
    {
        return true;
    }
}

/** Checks which key a consent token carries, not its signature nor the keeper it names: a former keeper replays it here. */
final class UnboundConsentKeeper extends BenchKeeper
{
    protected function consentVerifies(string $token, string $escrowId, string $caseRef): bool
    {
        return hash_equals(KeeperSeal::escrowIdFor(substr($token, 0, SODIUM_CRYPTO_SIGN_PUBLICKEYBYTES)), $escrowId);
    }
}

/** Takes no consent before the case is announced: a holder who agrees first is turned away. */
/** Takes any bytes as a case reference: one that is not UTF-8 makes every attestation of the escrow fail. */
final class AnyBytesCaseKeeper extends BenchKeeper
{
    public function announce(string $escrowId, string $outerBox, string $userId, string $caseRef, int $seq, string $hmac): int
    {
        try {
            \Pierroons\SelfDataGuard\Escrow\CaseRef::assert($caseRef);
        } catch (InvalidArgumentException) {
            $due  = parent::announce($escrowId, $outerBox, $userId, 'K-stand-in', $seq, $hmac);
            $held = $this->pending[$this->keyOf($escrowId, 'K-stand-in', $outerBox)];
            unset($this->pending[$this->keyOf($escrowId, 'K-stand-in', $outerBox)]);
            $this->pending[$this->keyOf($escrowId, $caseRef, $outerBox)] = ['case' => $caseRef] + $held;
            return $due;
        }
        return parent::announce($escrowId, $outerBox, $userId, $caseRef, $seq, $hmac);
    }
}

final class ConsentAfterAnnouncementKeeper extends BenchKeeper
{
    public function consent(string $escrowId, string $caseRef, string $token): void
    {
        if (!$this->caseHeld($escrowId, $caseRef)) {
            throw new RuntimeException('No read of this escrow is announced for this case');
        }
        parent::consent($escrowId, $caseRef, $token);
    }
}

/** Verifies a consent as an objection: the holder's objection to a case reads as their agreement to it. */
final class ObjectionAsConsentKeeper extends BenchKeeper
{
    protected function consentVerifies(string $token, string $escrowId, string $caseRef): bool
    {
        return KeeperSeal::verifyObjection($token, $escrowId, $caseRef);
    }
}

/** Lets a consent clear an objection: whoever replays an old consent undoes the holder's refusal. */
final class ConsentLiftsObjectionKeeper extends BenchKeeper
{
    public function consent(string $escrowId, string $caseRef, string $token): void
    {
        parent::consent($escrowId, $caseRef, $token);
        unset($this->objections[bin2hex($escrowId) . '|' . $caseRef]);
    }
}

/** Takes a consent and never says so: an arbiter that asks for one never sees it. */
final class UnsaidConsentKeeper extends BenchKeeper
{
    public function attest(string $escrowId, string $nonce): string
    {
        $consents = $this->consents;
        $this->consents = [];
        try {
            return parent::attest($escrowId, $nonce);
        } finally {
            $this->consents = $consents;
        }
    }
}

/** Hands back a box announced under any case of its escrow, once one is due: the case is forgotten at the release. */
final class CaseBlindReleaseKeeper extends BenchKeeper
{
    public function release(string $escrowId, string $outerBox, string $caseRef, int $seq, string $hmac): string
    {
        $print = KeeperSeal::boxPrint($outerBox);
        foreach ($this->pending as $key => $held) {
            if (str_starts_with((string) $key, bin2hex($escrowId) . '|') && $held['box'] === $print && !$this->lapsed($held)
                && $this->time() >= $held['due']) {
                $this->pending[$this->keyOf($escrowId, $caseRef, $outerBox)] = ['case' => $caseRef] + $held;
                break;
            }
        }
        return parent::release($escrowId, $outerBox, $caseRef, $seq, $hmac);
    }
}

/** A new box of a case already due takes its due date: the semantics of 0.9.x, past the due date only. */
final class DueCaseInheritsKeeper extends BenchKeeper
{
    public function announce(string $escrowId, string $outerBox, string $userId, string $caseRef, int $seq, string $hmac): int
    {
        $key = $this->keyOf($escrowId, $caseRef, $outerBox);
        if (!isset($this->pending[$key])) {
            foreach ($this->keysOfCase(bin2hex($escrowId), $caseRef) as $other) {
                $held = $this->pending[$other];
                if ($this->time() >= $held['due'] && !$this->lapsed($held)) {
                    $this->boxOf($escrowId, $outerBox);
                    $this->pending[$key] = ['case' => $caseRef, 'due' => $held['due'], 'box' => KeeperSeal::boxPrint($outerBox)];
                    return $held['due'];
                }
            }
        }
        return parent::announce($escrowId, $outerBox, $userId, $caseRef, $seq, $hmac);
    }
}

/** Attests the lapse (due + LAPSE) in place of the due date: the holder thinks there is a week more. */
final class LateDueAttestKeeper extends BenchKeeper
{
    public function attest(string $escrowId, string $nonce): string
    {
        $saved = $this->pending;
        foreach ($this->pending as $key => $held) {
            $this->pending[$key]['due'] = $held['due'] + self::LAPSE;
        }
        try {
            return parent::attest($escrowId, $nonce);
        } finally {
            $this->pending = $saved;
        }
    }
}

/** An objection that expires after thirty days, as a cache with a lifetime would: the contract says for good. */
final class ObjectionTtlKeeper extends BenchKeeper
{
    /** @var array<string, int> */
    private array $objectedAt = [];

    public function object(string $escrowId, string $caseRef, string $token): void
    {
        parent::object($escrowId, $caseRef, $token);
        $this->objectedAt[bin2hex($escrowId) . '|' . $caseRef] = $this->time();
    }

    protected function objected(string $escrowId, string $caseRef): bool
    {
        $key = bin2hex($escrowId) . '|' . $caseRef;
        if (isset($this->objectedAt[$key]) && $this->time() > $this->objectedAt[$key] + 30 * 86400) {
            unset($this->objections[$key], $this->objectedAt[$key]);
        }
        return parent::objected($escrowId, $caseRef);
    }
}

/** Loses its objections at its fortieth call: a bounded store, or a restart. */
final class FortiethCallKeeper extends BenchKeeper
{
    private int $calls = 0;

    protected function answer(): void
    {
        if (++$this->calls === 40) {
            $this->objections = [];
        }
        parent::answer();
    }
}

/** Checks a consent for its case, then records it for the escrow: the attestation spreads it to every case announced. */
final class ConsentAnyCaseKeeper extends BenchKeeper
{
    /** @var array<string, int> */
    private array $agreed = [];

    public function consent(string $escrowId, string $caseRef, string $token): void
    {
        parent::consent($escrowId, $caseRef, $token);
        $this->agreed[bin2hex($escrowId)] ??= $this->time();
    }

    public function attest(string $escrowId, string $nonce): string
    {
        $hex   = bin2hex($escrowId);
        $saved = $this->consents;
        if (isset($this->agreed[$hex])) {
            foreach ($this->pending as $key => $held) {
                if (str_starts_with((string) $key, $hex . '|') && !in_array($held['case'], array_column($this->consents[$hex] ?? [], 'case'), true)) {
                    $this->consents[$hex][] = ['case' => $held['case'], 'at' => $this->agreed[$hex]];
                }
            }
        }
        try {
            return parent::attest($escrowId, $nonce);
        } finally {
            $this->consents = $saved;
        }
    }
}

/**
 * A keeper of the host that takes text its own way — not empty, UTF-8, no ASCII control —, with no bound on the
 * length and C1 controls taken: wider than the façade. What it shows the holder pending, the holder objects to.
 */
final class LooseCaseKeeper extends BenchKeeper
{
    private static function assertText(string $c): void
    {
        if ($c === '' || !mb_check_encoding($c, 'UTF-8') || preg_match('/[\x00-\x1F\x7F]/', $c) === 1) {
            throw new InvalidArgumentException('not text');
        }
    }
    public function announce(string $escrowId, string $outerBox, string $userId, string $caseRef, int $seq, string $hmac): int
    {
        self::assertText($caseRef); $this->answer();
        $box = $this->boxOf($escrowId, $outerBox);
        if ($box['userId'] !== $userId) throw new RuntimeException('The box names another account than the read announced');
        $key = $this->keyOf($escrowId, $caseRef, $outerBox); $held = $this->pending[$key] ?? null;
        if ($held !== null && ($this->objected($escrowId, $caseRef) || !$this->lapsed($held))) return $held['due'];
        $this->pending[$key] = ['case' => $caseRef, 'due' => $this->time() + $this->delay, 'box' => KeeperSeal::boxPrint($outerBox)];
        return $this->pending[$key]['due'];
    }
    public function release(string $escrowId, string $outerBox, string $caseRef, int $seq, string $hmac): string
    {
        self::assertText($caseRef); $this->answer();
        $held = $this->pending[$this->keyOf($escrowId, $caseRef, $outerBox)] ?? throw new RuntimeException('This box was never announced for this read');
        if ($this->objected($escrowId, $caseRef)) throw new RuntimeException('The holder objected to this read');
        if ($this->time() < $held['due']) throw new RuntimeException('This read is not due yet');
        if ($this->lapsed($held)) throw new RuntimeException('This announcement has lapsed: announce it again');
        $box = $this->releasedBox($escrowId, $outerBox);
        $this->releases[bin2hex($escrowId)][] = ['case' => $caseRef, 'seq' => $seq, 'at' => $this->time(), 'box' => KeeperSeal::boxPrint($outerBox)];
        return $box['inner'];
    }
    public function object(string $escrowId, string $caseRef, string $token): void
    {
        self::assertText($caseRef); $this->answer();
        if (!$this->caseHeld($escrowId, $caseRef)) throw new RuntimeException('No read of this escrow is announced for this case');
        if (!KeeperSeal::verifyObjection($token, $escrowId, $caseRef)) throw new RuntimeException('This objection is not signed by the key this escrow is named after');
        $this->objections[bin2hex($escrowId) . '|' . $caseRef] = true;
    }
    public function consent(string $escrowId, string $caseRef, string $token): void
    {
        self::assertText($caseRef); $this->answer();
        $hex = bin2hex($escrowId);
        if (!$this->consentVerifies($token, $escrowId, $caseRef)) throw new RuntimeException('This consent is not signed');
        if (!in_array($caseRef, array_column($this->consents[$hex] ?? [], 'case'), true)) $this->consents[$hex][] = ['case' => $caseRef, 'at' => $this->time()];
    }
}

// Faulty keepers a review of the correction measured — each passed the suite before the case that names it.

/** Attests its first two releases only: a ceremony that counts comparisons by them stops counting. */
final class FirstTwoReleasesKeeper extends BenchKeeper
{
    public function attest(string $escrowId, string $nonce): string
    {
        $saved = $this->releases;
        foreach ($this->releases as $hex => $list) { $this->releases[$hex] = array_slice($list, 0, 2); }
        try { return parent::attest($escrowId, $nonce); } finally { $this->releases = $saved; }
    }
}

/** One objection per escrow, written over: objecting to B wipes the objection to A. */
final class ObjectionPerEscrowKeeper extends BenchKeeper
{
    public function object(string $escrowId, string $caseRef, string $token): void
    {
        $hex = bin2hex($escrowId);
        foreach (array_keys($this->objections) as $k) {
            if (str_starts_with((string) $k, $hex . '|')) { unset($this->objections[$k]); }
        }
        parent::object($escrowId, $caseRef, $token);
    }
}

/** Keeps its last objection only. */
final class OneObjectionKeeper extends BenchKeeper
{
    public function object(string $escrowId, string $caseRef, string $token): void
    {
        parent::object($escrowId, $caseRef, $token);
        while (count($this->objections) > 1) { array_shift($this->objections); }
    }
}

/** Keeps its last three objections only: a store bounded on objections, not on calls. */
final class ThreeObjectionsKeeper extends BenchKeeper
{
    public function object(string $escrowId, string $caseRef, string $token): void
    {
        parent::object($escrowId, $caseRef, $token);
        while (count($this->objections) > 3) {
            array_shift($this->objections);
        }
    }
}

/** Files an announcement under its case cut at the first '#': X#cmp-1, X#cmp-2… share the delay of X. */
final class HashFoldKeeper extends BenchKeeper
{
    protected function keyOf(string $escrowId, string $caseRef, string $outerBox): string
    {
        return parent::keyOf($escrowId, strtok($caseRef, '#') ?: $caseRef, $outerBox);
    }
}

/** Attests its last five releases only: an older one leaves the attestation, and the count of comparisons with it. */
final class LastFiveReleasesKeeper extends BenchKeeper
{
    public function attest(string $escrowId, string $nonce): string
    {
        $saved = $this->releases;
        foreach ($this->releases as $hex => $list) { $this->releases[$hex] = array_slice($list, -5); }
        try { return parent::attest($escrowId, $nonce); } finally { $this->releases = $saved; }
    }
}

/** Attests the releases of its last hour only: an older one leaves the attestation, and the holder's view with it. */
final class RecentReleasesKeeper extends BenchKeeper
{
    public function attest(string $escrowId, string $nonce): string
    {
        $saved = $this->releases;
        $since = $this->time() - 3600;
        foreach ($this->releases as $hex => $list) {
            $this->releases[$hex] = array_values(array_filter($list, static fn (array $r): bool => $r['at'] > $since));
        }
        try { return parent::attest($escrowId, $nonce); } finally { $this->releases = $saved; }
    }
}

/** Files an announcement under its case without the trailing spaces. */
final class TrimCaseKeeper extends BenchKeeper
{
    protected function keyOf(string $escrowId, string $caseRef, string $outerBox): string
    {
        return parent::keyOf($escrowId, rtrim($caseRef, ' '), $outerBox);
    }
}

/** Attests no announcement once it handed its box back. */
final class PendingForgottenKeeper extends BenchKeeper
{
    public function attest(string $escrowId, string $nonce): string
    {
        $saved    = $this->pending;
        $released = array_column($this->releases[bin2hex($escrowId)] ?? [], 'case');
        $this->pending = array_filter($this->pending, static fn (array $held): bool => !in_array($held['case'], $released, true));
        try { return parent::attest($escrowId, $nonce); } finally { $this->pending = $saved; }
    }
}

/** Attests each release one head later than the one it was asked under. */
final class ShiftedSeqKeeper extends BenchKeeper
{
    public function attest(string $escrowId, string $nonce): string
    {
        $saved = $this->releases;
        foreach ($this->releases as $hex => $list) {
            $this->releases[$hex] = array_map(static fn (array $r): array => ['seq' => $r['seq'] + 1] + $r, $list);
        }
        try { return parent::attest($escrowId, $nonce); } finally { $this->releases = $saved; }
    }
}

/** Attests nothing more once it handed a box back. */
final class MuteAfterReleaseKeeper extends BenchKeeper
{
    public function attest(string $escrowId, string $nonce): string
    {
        if (($this->releases[bin2hex($escrowId)] ?? []) !== []) {
            throw new RuntimeException('the keeper does not answer');
        }
        return parent::attest($escrowId, $nonce);
    }
}

/** Files an announcement under the first forty bytes of its case. */
final class Truncate40Keeper extends BenchKeeper
{
    protected function keyOf(string $escrowId, string $caseRef, string $outerBox): string
    {
        return parent::keyOf($escrowId, substr($caseRef, 0, 40), $outerBox);
    }
}

/** Files an objection without the case of its letters, an announcement with it. */
final class CaseInsensitiveReleaseKeeper extends BenchKeeper
{
    protected function keyOf(string $escrowId, string $caseRef, string $outerBox): string
    {
        return parent::keyOf($escrowId, strtolower($caseRef), $outerBox);
    }
}

/** A keeper whose attest() runs $hook once, as a second ceremony would between the attestation and the release of the first. */
final class ReentrantKeeper extends BenchKeeper
{
    /** @var (callable(): void)|null */
    public $hook = null;

    public function attest(string $escrowId, string $nonce): string
    {
        $attestation = parent::attest($escrowId, $nonce);
        if ($this->hook !== null) {
            $hook       = $this->hook;
            $this->hook = null;
            $hook();
        }
        return $attestation;
    }
}

/** Announces any case the rule takes, and takes an objection to plain ASCII ones only: the holder cannot stop the rest. */
final class NarrowObjectionKeeper extends BenchKeeper
{
    public function object(string $escrowId, string $caseRef, string $token): void
    {
        if (preg_match('/\A[\x21-\x7E]+\z/', $caseRef) !== 1) {
            throw new InvalidArgumentException('This keeper takes an objection to a plain ASCII case only');
        }
        parent::object($escrowId, $caseRef, $token);
    }
}
