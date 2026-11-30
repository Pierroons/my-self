<?php

declare(strict_types=1);

namespace Pierroons\SelfDataGuard\Pepper;

use InvalidArgumentException;

/**
 * The form of the pepper — one construction, written out once, held equal by
 * the vectors a second implementation writes (`src/Pepper/vecteurs-poivre.json`):
 *
 *   pre(binding, secret)  SHA-256(TAG || "/input\0" || len(binding) on 4 bytes || binding || secret)
 *   mac(usage, data)      HMAC-SHA256(pepper, TAG || "\0" || len(usage) on 1 byte || usage || data)
 *   lock input            hex(mac(usage, pre(user_salt, secret))), what Argon2id takes
 *   layer key             mac(usage of the layer, pre(user_salt, "")), with no secret of the user
 *   probe(usage)          mac(usage, PROBE), for each usage of USAGES
 *   check                 the first 16 bytes of SHA-256(TAG || "/check\0" || probe(u)
 *                         for each u of USAGES, in order), as 32 hex
 *
 * The binding is the account's salt: a lock input computed for one account
 * opens nothing of another.
 */
final class Pepper
{
    public const TAG = 'myself-pepper/v1';

    public const USAGE_CHECK            = 'check';
    public const USAGE_WRAP_PWD         = 'selfdataguard/wrap-pwd';
    public const USAGE_WRAP_RECOV       = 'selfdataguard/wrap-recov';
    public const USAGE_WRAP_PWD_LAYER   = 'selfdataguard/wrap-pwd-layer';
    public const USAGE_WRAP_RECOV_LAYER = 'selfdataguard/wrap-recov-layer';

    /**
     * The data each usage is probed on for the check: 32 bytes, the length of
     * a pre-image, that carry a zero byte first and further on, and bytes that
     * are not UTF-8 — a source that cuts its data, or reads it as text,
     * answers them as no right source does.
     */
    public const PROBE = "\x00myself-pepper/v1/probe\x00\x80\xff\x01\x7f\xc3\x28\xa0\xa1";

    /** Every usage the pepper serves: the check covers each of them. */
    public const USAGES = [
        self::USAGE_CHECK, self::USAGE_WRAP_PWD, self::USAGE_WRAP_RECOV, self::USAGE_WRAP_PWD_LAYER, self::USAGE_WRAP_RECOV_LAYER,
    ];

    private function __construct()
    {
    }

    /** The 32-byte pre-image of a secret, bound to the account it is for. */
    public static function pre(string $binding, #[\SensitiveParameter] string $secret): string
    {
        return hash('sha256', self::TAG . "/input\0" . pack('N', strlen($binding)) . $binding . $secret, true);
    }

    /** What the pepper signs for $usage: its length on one byte, then the usage, then $data. */
    public static function message(string $usage, string $data): string
    {
        if ($usage === '' || strlen($usage) > 255) {
            throw new InvalidArgumentException('A pepper usage takes 1 to 255 bytes, got ' . strlen($usage));
        }
        return self::TAG . "\0" . chr(strlen($usage)) . $usage . $data;
    }

    /**
     * The witness of a pepper, as 32 hex: what the database records to know it
     * again. It covers every usage, on the same bytes (PROBE): a source that
     * answers two usages alike — a cache keyed on the data without the usage —
     * is refused here, on any database; one wrong under one usage only, or on
     * data like PROBE, gives another witness, refused at its first use on a
     * database that recorded the right one. On a database that recorded
     * nothing yet, its witness is the one recorded: bin/pepper-conformance.php
     * plays a source before it serves. One computation per usage, once per
     * façade.
     *
     * @throws InvalidArgumentException when the source answers two usages alike
     */
    public static function check(PepperSource $source): string
    {
        $probes = [];
        foreach (self::USAGES as $usage) {
            $probes[] = self::macOf($source, $usage, self::PROBE);
        }
        if (count(array_unique($probes)) !== count($probes)) {
            throw new InvalidArgumentException(
                'The pepper source answers two usages alike: it does not keep them apart — a cache keyed on the data alone?'
            );
        }
        return bin2hex(substr(hash('sha256', self::TAG . "/check\0" . implode('', $probes), true), 0, 16));
    }

    /** What Argon2id takes for a lock under the pepper: 64 lower-case hex. */
    public static function lockInput(
        PepperSource $source,
        string $usage,
        string $binding,
        #[\SensitiveParameter] string $secret
    ): string {
        return bin2hex(self::macOf($source, $usage, self::pre($binding, $secret)));
    }

    /** The key of the layer the operator's pass lays over an envelope: the pepper and the account, no secret of the user. */
    public static function layerKey(PepperSource $source, string $usage, string $binding): string
    {
        return self::macOf($source, $usage, self::pre($binding, ''));
    }

    private static function macOf(PepperSource $source, string $usage, string $data): string
    {
        $mac = $source->mac($usage, $data);
        if (strlen($mac) !== 32) {
            throw new PepperUnavailableException('The pepper source returned ' . strlen($mac) . ' bytes, where a computation is 32');
        }
        return $mac;
    }
}
