<?php

declare(strict_types=1);

namespace Pierroons\SelfDataGuard\Escrow;

use InvalidArgumentException;
use Pierroons\SelfDataGuard\Crypto\Primitives;
use RuntimeException;

/**
 * The formats an escrow keeper reads and writes, for the library and for the
 * keeper alike: a keeper an integrator writes calls open(), attestation() and
 * verifyObjection() instead of parsing bytes itself.
 *
 *     inner     ←  wrap_admin as before 0.9.0 (sealed to the admin, names the account)
 *     outer     ←  crypto_box_seal(tag ‖ escrowId ‖ objection key ‖ len(userId) ‖ userId ‖ inner, keeper box key)
 *     wrap_admin ← "k1:" ‖ hex(escrowId) ‖ ":" ‖ outer
 *
 * The administrator alone opens neither box in turn: the outer one is sealed
 * to the keeper, which opens it and hands back the inner one, after recording
 * the release. The keeper never opens the inner one. The escrowId stands in
 * clear before the box so that code can tell the form without any key; the
 * keeper attests on the copy inside, which nobody can change without the
 * keeper's secret.
 *
 * An attestation is base64(json) . "." . base64(Ed25519 signature over the tag
 * and the json): what the keeper released for one escrow, what it holds
 * announced, each naming its box by boxPrint(), the cases its holder consented
 * to, and whether the escrow was retired from it, for one nonce.
 *
 * The objection key belongs to the escrow, not to a box: its secret seed is
 * derived from the holder's master key, and the escrowId of an escrow a holder
 * sealed is the fingerprint of its public half (escrowIdFor()). A keeper refuses
 * a box that carries another key than its escrowId names. An objection, a
 * retirement and a consent are tokens — the public key, then an Ed25519
 * signature under it — that the keeper checks against the escrowId alone,
 * whatever box it holds; each message has a tag of its own, so that no token
 * stands for another kind.
 * An announcement, though, holds one box: another box of the escrow — sealed
 * by a deposit since, kept by an archive, or put back from a copy — is
 * announced on its own, and waits a delay of its own.
 */
final class KeeperSeal
{
    public const ESCROW_ID_LEN = 16;

    private const OUTER_TAG  = "selfdataguard/escrow-keeper/v1\0";
    private const ATTEST_TAG = "selfdataguard/keeper-attestation/v1\0";
    private const OBJECT_TAG = "selfdataguard/keeper-objection/v1\0";
    private const PRINT_TAG  = "selfdataguard/keeper/v1\0";
    private const ID_TAG     = "selfdataguard/escrow-id/v1\0";
    private const RETIRE_TAG = "selfdataguard/keeper-retirement/v1\0";
    private const BOX_TAG    = "selfdataguard/keeper-box/v1\0";
    private const CONSENT_TAG = "selfdataguard/keeper-consent/v1\0";
    private const TOKEN_LEN  = SODIUM_CRYPTO_SIGN_PUBLICKEYBYTES + SODIUM_CRYPTO_SIGN_BYTES;
    private const FORM       = '/\Ak1:([0-9a-f]{32}):/';
    private const PREFIX_LEN = 3 + 2 * self::ESCROW_ID_LEN + 1;

    /** An objection key of zeros: the box carries none (sealed by the operator, who never holds wrap_user). */
    private const NO_OBJECTION = "\0\0\0\0\0\0\0\0\0\0\0\0\0\0\0\0\0\0\0\0\0\0\0\0\0\0\0\0\0\0\0\0";

    /**
     * @param array{sign: string, box: string} $keys a keeper's public keys, raw
     * @return array{sign: string, box: string}
     */
    public static function checkKeys(array $keys): array
    {
        $sign = $keys['sign'] ?? null;
        $box  = $keys['box'] ?? null;
        if (!is_string($sign) || strlen($sign) !== SODIUM_CRYPTO_SIGN_PUBLICKEYBYTES
            || !is_string($box) || strlen($box) !== SODIUM_CRYPTO_BOX_PUBLICKEYBYTES) {
            throw new InvalidArgumentException('A keeper gives two raw public keys of 32 bytes: sign (Ed25519) and box (X25519)');
        }
        return ['sign' => $sign, 'box' => $box];
    }

    /**
     * The fingerprints a record of keepers lists, each one of fingerprint():
     * the former ones — SelfDataGuard::changeKeeper() and each deposit append
     * to it — or the forgotten ones (SelfDataGuard::forgetFormerKeeper()).
     *
     * @param string $record the record's name, for the message
     * @return list<string>
     * @throws InvalidArgumentException when the record is not a list of fingerprints
     */
    public static function formerPrints(?string $recorded, string $record = 'former keepers'): array
    {
        if ($recorded === null) {
            return [];
        }
        $prints = json_decode($recorded, true);
        if (!is_array($prints) || !array_is_list($prints)
            || array_filter($prints, static fn (mixed $p): bool => is_string($p) && preg_match('/\A[0-9a-f]{32}\z/', $p) === 1) !== $prints) {
            throw new InvalidArgumentException("The record of {$record} is unreadable: it was changed in the database");
        }
        return $prints;
    }

    /**
     * What names a keeper: its two public keys, hashed. Shown to the holder at
     * each session, and recorded by the database as the keeper it was given.
     *
     * @param array{sign: string, box: string} $keys
     */
    public static function fingerprint(array $keys): string
    {
        $keys = self::checkKeys($keys);
        return substr(hash('sha256', self::PRINT_TAG . $keys['sign'] . $keys['box']), 0, 32);
    }

    /** An escrowId the operator's pass draws: its box carries no objection key, and the escrowId names none. */
    public static function newEscrowId(): string
    {
        return Primitives::randomBytes(self::ESCROW_ID_LEN);
    }

    /** The escrowId of an escrow whose objection key is $objectionPublic: its fingerprint. */
    public static function escrowIdFor(string $objectionPublic): string
    {
        if (strlen($objectionPublic) !== SODIUM_CRYPTO_SIGN_PUBLICKEYBYTES) {
            throw new InvalidArgumentException('An objection key is a raw Ed25519 public key of 32 bytes');
        }
        return substr(hash('sha256', self::ID_TAG . $objectionPublic, true), 0, self::ESCROW_ID_LEN);
    }

    /** The holder's side: the escrowId of the objection key $seed derives (escrowIdFor()). */
    public static function escrowIdOfSeed(#[\SensitiveParameter] string $seed): string
    {
        $pair = sodium_crypto_sign_seed_keypair($seed);
        try {
            return self::escrowIdFor(sodium_crypto_sign_publickey($pair));
        } finally {
            Primitives::zeroize($pair);
        }
    }

    /** The holder's side: $message signed by the objection key $seed derives (token()). */
    public static function tokenOfSeed(string $message, #[\SensitiveParameter] string $seed): string
    {
        $pair   = sodium_crypto_sign_seed_keypair($seed);
        $secret = sodium_crypto_sign_secretkey($pair);
        try {
            return self::token($message, $secret);
        } finally {
            Primitives::zeroize($secret);
            Primitives::zeroize($pair);
        }
    }

    /**
     * The keeper's side: whether a box opened by open() may stand for
     * $escrowId — it names it, and an objection key it carries is the one
     * $escrowId is the fingerprint of.
     *
     * @param array{escrowId: string, objection: ?string} $box
     */
    public static function boxFits(array $box, string $escrowId): bool
    {
        return hash_equals($box['escrowId'], $escrowId)
            && ($box['objection'] === null || hash_equals(self::escrowIdFor($box['objection']), $escrowId));
    }

    /** wrap_admin under the keeper: $inner sealed again, to the keeper's box key. */
    public static function wrap(string $escrowId, string $userId, ?string $objectionPublic, string $inner, string $keeperBoxPublic): string
    {
        if (strlen($escrowId) !== self::ESCROW_ID_LEN) {
            throw new InvalidArgumentException('An escrowId is ' . self::ESCROW_ID_LEN . ' bytes');
        }
        if ($objectionPublic !== null && strlen($objectionPublic) !== SODIUM_CRYPTO_SIGN_PUBLICKEYBYTES) {
            throw new InvalidArgumentException('An objection key is a raw Ed25519 public key of 32 bytes');
        }
        $plain = self::OUTER_TAG . $escrowId . ($objectionPublic ?? self::NO_OBJECTION)
            . pack('N', strlen($userId)) . $userId . $inner;
        return 'k1:' . bin2hex($escrowId) . ':' . sodium_crypto_box_seal($plain, $keeperBoxPublic);
    }

    public static function isSealed(string $wrapAdmin): bool
    {
        return preg_match(self::FORM, $wrapAdmin) === 1 && strlen($wrapAdmin) > self::PREFIX_LEN;
    }

    /** The escrowId a keeper-sealed wrap_admin names before its box, raw; null in another form. */
    public static function escrowIdOf(string $wrapAdmin): ?string
    {
        return preg_match(self::FORM, $wrapAdmin, $m) === 1 ? (string) hex2bin($m[1]) : null;
    }

    /**
     * What names one outer box, in hex: the keeper holds an announcement to
     * it and names it in the attestation, and the holder's view compares it
     * with the box the row holds. Each deposit seals a box of its own.
     */
    public static function boxPrint(string $outer): string
    {
        return substr(hash('sha256', self::BOX_TAG . $outer), 0, 32);
    }

    /** The outer box of a keeper-sealed wrap_admin. */
    public static function outerOf(string $wrapAdmin): string
    {
        if (!self::isSealed($wrapAdmin)) {
            throw new InvalidArgumentException('This wrap_admin is not sealed to a keeper');
        }
        return substr($wrapAdmin, self::PREFIX_LEN);
    }

    /**
     * The keeper's side: the outer box opened with its box keypair. Throws
     * when it does not open, or holds no box of this form.
     *
     * @return array{escrowId: string, userId: string, objection: ?string, inner: string}
     */
    public static function open(string $outer, #[\SensitiveParameter] string $boxSecret, string $boxPublic): array
    {
        $pair  = sodium_crypto_box_keypair_from_secretkey_and_publickey($boxSecret, $boxPublic);
        $plain = sodium_crypto_box_seal_open($outer, $pair);
        Primitives::zeroize($pair);
        $head = strlen(self::OUTER_TAG) + self::ESCROW_ID_LEN + SODIUM_CRYPTO_SIGN_PUBLICKEYBYTES + 4;
        if ($plain === false || strlen($plain) < $head || !str_starts_with($plain, self::OUTER_TAG)) {
            throw new RuntimeException('The box does not open under this keeper, or is not an escrow box');
        }
        $at        = strlen(self::OUTER_TAG);
        $escrowId  = substr($plain, $at, self::ESCROW_ID_LEN);
        $objection = substr($plain, $at += self::ESCROW_ID_LEN, SODIUM_CRYPTO_SIGN_PUBLICKEYBYTES);
        $length    = unpack('N', substr($plain, $at += SODIUM_CRYPTO_SIGN_PUBLICKEYBYTES, 4))[1];
        $userId    = substr($plain, $at += 4, $length);
        if (strlen($userId) !== $length || strlen($plain) <= $at + $length) {
            throw new RuntimeException('The escrow box is cut short');
        }
        return [
            'escrowId'  => $escrowId,
            'userId'    => $userId,
            'objection' => hash_equals(self::NO_OBJECTION, $objection) ? null : $objection,
            'inner'     => substr($plain, $at + $length),
        ];
    }

    /**
     * The keeper's side: what it did for $escrowId, signed.
     *
     * @param list<array{case: string, seq: int, at: int, box: string}>          $releases
     * @param list<array{case: string, due: int, objected: bool, box: string}>   $pending
     *        box: the boxPrint() of the box released, or announced
     * @param list<array{case: string, at: int}>                                 $consents
     *        the cases the holder consented to (verifyConsent()), and when the keeper took each
     */
    public static function attestation(
        string $escrowId,
        string $nonce,
        array $releases,
        array $pending,
        #[\SensitiveParameter] string $signSecret,
        bool $retired = false,
        array $consents = []
    ): string {
        $json = json_encode([
            'v'        => 1,
            'escrowId' => bin2hex($escrowId),
            'nonce'    => bin2hex($nonce),
            'releases' => array_values($releases),
            'pending'  => array_values($pending),
            'retired'  => $retired,
            'consents' => array_values($consents),
        ], JSON_THROW_ON_ERROR | JSON_UNESCAPED_SLASHES);
        return base64_encode($json) . '.' . base64_encode(sodium_crypto_sign_detached(self::ATTEST_TAG . $json, $signSecret));
    }

    /**
     * The holder's side: the attestation, verified under the keeper's sign key
     * and for this escrow and nonce. Throws KeeperAttestationException, naming
     * why, when it does not hold. An entry without `box` — a keeper that
     * names none, or a release it recorded before 0.10.0 — reads ''; an
     * attestation without `consents`, none.
     *
     * @return array{releases: list<array{case: string, seq: int, at: int, box: string}>, pending: list<array{case: string, due: int, objected: bool, box: string}>, retired: bool, consents: list<array{case: string, at: int}>}
     */
    public static function verifyAttestation(string $attestation, string $signPublic, string $escrowId, string $nonce): array
    {
        $parts = explode('.', $attestation);
        $json  = count($parts) === 2 ? base64_decode($parts[0], true) : false;
        $sig   = count($parts) === 2 ? base64_decode($parts[1], true) : false;
        if ($json === false || $sig === false || strlen($sig) !== SODIUM_CRYPTO_SIGN_BYTES) {
            throw new KeeperAttestationException('unreadable', 'the attestation is not in the keeper format');
        }
        if (!sodium_crypto_sign_verify_detached($sig, self::ATTEST_TAG . $json, $signPublic)) {
            throw new KeeperAttestationException('signature', 'the attestation is not signed by the keeper this escrow names');
        }
        $body = json_decode($json, true);
        if (!is_array($body) || ($body['v'] ?? null) !== 1
            || !is_array($body['releases'] ?? null) || !is_array($body['pending'] ?? null) || !is_array($body['consents'] ?? [])) {
            throw new KeeperAttestationException('unreadable', 'the signed attestation is not in the keeper format');
        }
        if (!hash_equals(bin2hex($escrowId), (string) ($body['escrowId'] ?? ''))) {
            throw new KeeperAttestationException('escrow', 'the attestation is about another escrow');
        }
        if (!hash_equals(bin2hex($nonce), (string) ($body['nonce'] ?? ''))) {
            throw new KeeperAttestationException('nonce', 'the attestation answers another request: it may be an old one, replayed');
        }
        $releases = [];
        foreach ($body['releases'] as $r) {
            $releases[] = ['case' => (string) ($r['case'] ?? ''), 'seq' => (int) ($r['seq'] ?? 0), 'at' => (int) ($r['at'] ?? 0), 'box' => (string) ($r['box'] ?? '')];
        }
        $pending = [];
        foreach ($body['pending'] as $p) {
            $pending[] = ['case' => (string) ($p['case'] ?? ''), 'due' => (int) ($p['due'] ?? 0), 'objected' => (bool) ($p['objected'] ?? false), 'box' => (string) ($p['box'] ?? '')];
        }
        $consents = [];
        foreach ($body['consents'] ?? [] as $c) {
            $consents[] = ['case' => (string) ($c['case'] ?? ''), 'at' => (int) ($c['at'] ?? 0)];
        }
        return ['releases' => $releases, 'pending' => $pending, 'retired' => ($body['retired'] ?? false) === true, 'consents' => $consents];
    }

    /** What an objection signs: any case reference, its length before it — the keeper may show the holder any. */
    public static function objectionMessage(string $escrowId, string $caseRef): string
    {
        return self::OBJECT_TAG . $escrowId . pack('N', strlen($caseRef)) . $caseRef;
    }

    /** What a retirement signs: the escrow leaves the keeper whose fingerprint is $keeperPrint, and no other. */
    public static function retirementMessage(string $escrowId, string $keeperPrint): string
    {
        return self::RETIRE_TAG . $escrowId . $keeperPrint;
    }

    /**
     * What a consent signs: the holder agrees that the escrow be read for
     * case $caseRef, at the keeper whose fingerprint is $keeperPrint and no
     * other — a token made for one keeper does not pass at the next.
     */
    public static function consentMessage(string $escrowId, string $caseRef, string $keeperPrint): string
    {
        CaseRef::assert($caseRef);
        if (preg_match('/\A[0-9a-f]{32}\z/', $keeperPrint) !== 1) {
            throw new InvalidArgumentException('A keeper fingerprint is 32 hex characters (fingerprint())');
        }
        return self::CONSENT_TAG . $escrowId . $keeperPrint . pack('N', strlen($caseRef)) . $caseRef;
    }

    /** A token: the public key, then the signature of $message under its secret. */
    public static function token(string $message, #[\SensitiveParameter] string $signSecret): string
    {
        return sodium_crypto_sign_publickey_from_secretkey($signSecret) . sodium_crypto_sign_detached($message, $signSecret);
    }

    /** The keeper's side: whether $token objects to case $caseRef of $escrowId, under the key $escrowId is the fingerprint of. */
    public static function verifyObjection(string $token, string $escrowId, string $caseRef): bool
    {
        return self::verifyToken($token, $escrowId, self::objectionMessage($escrowId, $caseRef));
    }

    /**
     * The keeper's side: whether $token retires $escrowId from the keeper whose
     * fingerprint is $keeperPrint — its own —, under the key $escrowId is the
     * fingerprint of.
     */
    public static function verifyRetirement(string $token, string $escrowId, string $keeperPrint): bool
    {
        return self::verifyToken($token, $escrowId, self::retirementMessage($escrowId, $keeperPrint));
    }

    /**
     * The keeper's side: whether $token consents to the read of $escrowId for
     * case $caseRef at the keeper whose fingerprint is $keeperPrint — its own
     * —, under the key $escrowId is the fingerprint of.
     */
    public static function verifyConsent(string $token, string $escrowId, string $caseRef, string $keeperPrint): bool
    {
        return self::verifyToken($token, $escrowId, self::consentMessage($escrowId, $caseRef, $keeperPrint));
    }

    private static function verifyToken(string $token, string $escrowId, string $message): bool
    {
        if (strlen($token) !== self::TOKEN_LEN) {
            return false;
        }
        $public = substr($token, 0, SODIUM_CRYPTO_SIGN_PUBLICKEYBYTES);
        return hash_equals(self::escrowIdFor($public), $escrowId)
            && sodium_crypto_sign_verify_detached(substr($token, SODIUM_CRYPTO_SIGN_PUBLICKEYBYTES), $message, $public);
    }
}
