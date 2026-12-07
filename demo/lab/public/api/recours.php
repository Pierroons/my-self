<?php
declare(strict_types=1);
require_once __DIR__ . '/../../lib/bootstrap.php';
require_once __DIR__ . '/../../lib/moderate.php';

use Pierroons\MySelfLab\Db;
use Pierroons\MySelfLab\Moderate;

require_method('POST');
require_csrf();
$pdo = Db::pdo();
$acc = require_auth($pdo);
$body = json_in();

// Le recours se dépose pour le compte de la session, jamais pour un autre : le compte
// vient de la session, et la peine nommée doit être la sienne, ce que le moteur vérifie.
$peine = $body['peine'] ?? null;
if (!is_string($body['texte'] ?? null) || ($peine !== null && !is_int($peine))) {
    json_out(['ok' => false, 'message' => 'Recours invalide : le texte est un texte, la peine un entier.'], 400);
}
$r = Moderate::deposerRecours($pdo, (int) $acc['id'], $body['texte'], $peine);
json_out(['ok' => (bool) $r['ok'], 'message' => (string) $r['message']], $r['ok'] ? 200 : 400);
