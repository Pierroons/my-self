<?php

declare(strict_types=1);

require __DIR__ . '/_bootstrap.php';

use Pierroons\SelfDataGuard\Storage\DuplicateIndexException;
use Pierroons\SelfDataGuard\Vault\UserVault;

if ($_SERVER['REQUEST_METHOD'] !== 'POST') fail('POST only', 405);

$body      = json_input();
$userId    = (string) ($body['userId']    ?? '');
$password  = (string) ($body['password']  ?? '');
$memorized = isset($body['memorized']) ? (string) $body['memorized'] : null;
$fields    = is_array($body['fields'] ?? null) ? $body['fields'] : [];
$indexed   = is_array($body['indexed'] ?? null) ? $body['indexed'] : ['email'];

if ($userId === '' || $password === '') fail('userId and password are required');
if (strlen($password) < UserVault::PASSWORD_MIN_LEN) {
    fail('Password must be ≥' . UserVault::PASSWORD_MIN_LEN . ' characters (whitepaper §7)');
}

$baseNeuve = !$baseExiste;
if ($baseNeuve) {
    $dataGuard = demo_base_neuve();
} elseif (count($storage->accountIds('', DEMO_COMPTES_PAR_BASE)) >= DEMO_COMPTES_PAR_BASE) {
    fail('This demo database holds ' . DEMO_COMPTES_PAR_BASE . ' accounts already — delete one, or come back once it expires', 429);
}

try {
    $session = $dataGuard->register($userId, $password, $memorized === '' ? null : $memorized);
    if ($fields !== []) {
        // Coerce keys/values to strings
        $clean = [];
        foreach ($fields as $k => $v) {
            $clean[(string) $k] = (string) $v;
        }
        $dataGuard->setFields($session, $clean, $indexed);
    }
    $baseNeuve && demo_creation_faite();
    ok(['userId' => $userId]);
} catch (InvalidArgumentException | DuplicateIndexException $e) {
    // Une entrée refusée par la bibliothèque, ou un index tenu par un autre
    // compte : le compte est déjà inscrit, et sans ce retrait il resterait, sans
    // ses champs — un second essai le trouverait pris. Sans ce catch, une entrée
    // refusée sortait en 500 sans JSON.
    isset($session) && $dataGuard->delete($session->generation());
    $baseNeuve && demo_effacer_base_neuve();
    $e instanceof DuplicateIndexException
        ? fail('Already held by another account: ' . implode(', ', $e->fields), 409)
        : fail($e->getMessage(), 400);
} catch (RuntimeException $e) {
    $baseNeuve && demo_effacer_base_neuve();
    fail($e->getMessage(), 409);
}
