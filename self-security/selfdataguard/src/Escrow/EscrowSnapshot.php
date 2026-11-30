<?php

declare(strict_types=1);

namespace Pierroons\SelfDataGuard\Escrow;

use InvalidArgumentException;
use Pierroons\SelfDataGuard\Storage\StorageInterface;

/**
 * An escrow's envelope and its fields, read under one revision. A deposit
 * that lands between the two reads re-encrypts the fields under a new key,
 * which the envelope read before does not open: decrypting them would fail as
 * if they were corrupted. The envelope is read again after the fields, and the
 * pair again when it moved.
 */
final class EscrowSnapshot
{
    private const ATTEMPTS = 3;

    /**
     * @param list<string>|null $fieldNames the fields to read; null for every one — an empty list is refused
     * @return array{0: EscrowRecord, 1: array<string, string>}|null the envelope and the
     *         ciphertexts it opens; null when the account holds no escrow
     * @throws StaleEscrowException when deposits kept landing between the reads
     * @throws InvalidArgumentException when $fieldNames is an empty list
     */
    public static function read(StorageInterface $storage, string $userId, ?array $fieldNames): ?array
    {
        if ($fieldNames === []) {
            throw new InvalidArgumentException('Name the escrow fields to read, or pass null for every one');
        }
        for ($attempt = 1; $attempt <= self::ATTEMPTS; $attempt++) {
            $record = $storage->loadEscrow($userId);
            if ($record === null) {
                return null;
            }
            $fields = $fieldNames === null
                ? $storage->loadEscrowFields($userId)
                : self::only($storage->loadEscrowFields($userId, $fieldNames), $fieldNames);
            $again  = $storage->loadEscrow($userId);
            if ($again !== null && $again->revision === $record->revision && hash_equals($again->wrapUser->toBase64(), $record->wrapUser->toBase64())) {
                return [$record, $fields];
            }
        }
        throw new StaleEscrowException(
            "The escrow of '{$userId}' was replaced between the reads of its envelope and of its fields, "
            . self::ATTEMPTS . ' times: deposits keep landing on it'
        );
    }

    /**
     * The fields of $fields whose name is one of $fieldNames, compared byte
     * for byte. A storage that matches names under a case-insensitive
     * collation returns `Contact` for `contact`: the field the arbiter was
     * asked about is the only one that leaves.
     *
     * @param array<string, string> $fields
     * @param list<string>          $fieldNames
     * @return array<string, string>
     */
    public static function only(array $fields, array $fieldNames): array
    {
        return array_intersect_key($fields, array_flip($fieldNames));
    }
}
