<?php

declare(strict_types=1);

namespace Pierroons\SelfDataGuard\Escrow;

use InvalidArgumentException;

/**
 * The one rule a case reference follows, at every door that opens a read: the
 * façade, the ceremony, the signed consent, and the keeper's announcement,
 * release and consent. The objection takes any case the keeper may show the
 * holder (assertObjectable()): a keeper wider than this rule shows a read the
 * holder must still be able to stop.
 *
 * A case reference travels in an attestation, which is JSON. Bytes that are
 * not UTF-8 there make every attestation of the escrow fail, and with it the
 * holder's view and objection: the rule is checked before anything is sent,
 * signed or logged. It is shown to the holder, so it is text: no control
 * character, and short.
 */
final class CaseRef
{
    public const MAX_BYTES = 128;

    private function __construct()
    {
    }

    /**
     * @throws InvalidArgumentException when $caseRef is empty, longer than
     *         MAX_BYTES, not UTF-8, or holds a control character
     */
    public static function assert(string $caseRef): void
    {
        if ($caseRef === '' || strlen($caseRef) > self::MAX_BYTES) {
            throw new InvalidArgumentException('A case reference holds 1 to ' . self::MAX_BYTES . ' bytes');
        }
        if (!mb_check_encoding($caseRef, 'UTF-8') || preg_match('/\p{Cc}/u', $caseRef) === 1) {
            throw new InvalidArgumentException('A case reference is UTF-8 text without control characters');
        }
    }

    /**
     * What an objection takes: any case reference an attestation can carry —
     * UTF-8, not empty —, whatever its length or its characters, so that the
     * holder objects to every read a keeper shows pending.
     *
     * @throws InvalidArgumentException when $caseRef is empty or not UTF-8
     */
    public static function assertObjectable(string $caseRef): void
    {
        if ($caseRef === '' || !mb_check_encoding($caseRef, 'UTF-8')) {
            throw new InvalidArgumentException('An objection names a case reference an attestation carries: UTF-8, not empty');
        }
    }
}
