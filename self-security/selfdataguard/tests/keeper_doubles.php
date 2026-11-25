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
