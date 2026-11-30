<?php

declare(strict_types=1);

namespace Pierroons\SelfDataGuard\Escrow;

use RuntimeException;

/**
 * The audit log is broken mid-chain: an entry no longer follows the one
 * before it, or no longer carries its signature. Nothing is appended over it,
 * and nothing that must be logged goes through: it is an incident to examine.
 */
final class AuditLogBrokenException extends RuntimeException
{
}
