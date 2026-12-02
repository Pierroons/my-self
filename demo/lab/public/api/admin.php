<?php
declare(strict_types=1);
require_once __DIR__ . '/../../lib/bootstrap.php';
require_once __DIR__ . '/../../lib/admin.php';
require_once __DIR__ . '/../../lib/moderate.php';

use Pierroons\MySelfLab\Db;
use Pierroons\MySelfLab\Admin;
use Pierroons\MySelfLab\Moderate;

require_method('POST');
require_csrf();
$pdo = Db::pdo();
$moi = require_admin($pdo);

$body = json_in();
$action = (string) ($body['action'] ?? '');

/**
 * Le jeton que la console a rendu (`Moderate::jeton()`), ou null sans jeton. Un jeton
 * incomplet, ou dont une valeur n'est pas un entier, se refuse ici, en 400 : le moteur
 * le lèverait, et une conversion en ferait un autre jeton.
 */
function jeton_lu(array $body): ?array
{
    if (!isset($body['jeton'])) {
        return null;
    }
    $cles = ['banned_until', 'strikes', 'vote_muted_until', 'gestes'];
    $j = $body['jeton'];
    if (!is_array($j) || array_diff($cles, array_keys($j)) !== []
        || array_filter($cles, static fn (string $c): bool => !is_int($j[$c])) !== []) {
        json_out(['ok' => false, 'message' => 'Jeton incomplet : recharge la page avant d\'agir.'], 400);
    }

    return array_combine($cles, array_map(static fn (string $c): int => $j[$c], $cles));
}

/** Un entier du corps, ou null : `(int)` ferait de « trois », d'un tableau ou de `true` un nombre. */
function entier_lu(mixed $valeur): ?int
{
    return is_int($valeur) ? $valeur : null;
}

switch ($action) {
    case 'profile':
        $p = Admin::profile($pdo, (int) ($body['account_id'] ?? 0));
        $p ? json_out(['ok' => true, 'profile' => $p]) : json_out(['ok' => false, 'message' => 'Compte introuvable.'], 404);

    case 'report':
        $r = Admin::readReport($pdo, (int) ($body["id"] ?? 0));
        $r ? json_out(['ok' => true, 'report' => $r]) : json_out(['ok' => false, 'message' => 'Rapport introuvable.'], 404);

    case 'report_status':
        $ok = Admin::setReportStatus($pdo, (int) ($body['id'] ?? 0), (string) ($body['status'] ?? ''));
        json_out(['ok' => $ok], $ok ? 200 : 400);

    case 'moderate': // geste d'arbitre, signé du compte de la session
        $id    = (int) ($body['account_id'] ?? 0);
        $op    = (string) ($body['op'] ?? '');
        $motif = (string) ($body['motif'] ?? '');
        if ($id <= 0) { json_out(['ok' => false, 'message' => 'Compte invalide.'], 400); }
        // Le signal que la console a affiché : le moteur refuse s'il a été redétecté depuis.
        $vu = is_array($body['vu'] ?? null)
            ? ['signal' => (int) ($body['vu']['signal'] ?? 0), 'detections' => (int) ($body['vu']['detections'] ?? 0)]
            : null;
        $jeton = jeton_lu($body);
        $r = match ($op) {
            'ban'       => Moderate::adminBan($pdo, $id, (int) $moi['id'], $motif),
            'lever'     => Moderate::adminLever($pdo, $id, (int) $moi['id'], $motif, $jeton),
            'pardon'    => Moderate::adminPardon($pdo, $id, (int) $moi['id'], $motif, $jeton),
            'prolonger' => Moderate::adminProlonger($pdo, $id, (int) $moi['id'], $motif, (int) ($body['secondes'] ?? 0), false, $jeton),
            'maintenir' => Moderate::adminMaintenir($pdo, $id, (int) $moi['id'], $motif, $vu),
            'classer'   => Moderate::adminClasser($pdo, $id, (int) $moi['id'], $motif, $vu),
            // Sans durée, celle d'un ban d'arbitre.
            'suspendre' => Moderate::adminSuspendreVote($pdo, $id, (int) $moi['id'], $motif, (int) ($body['secondes'] ?? 0) > 0 ? (int) $body['secondes'] : null),
            'rendre'    => Moderate::adminRendreVote($pdo, $id, (int) $moi['id'], $motif),
            default     => ['ok' => false, 'message' => 'Opération inconnue.'],
        };
        json_out($r, $r['ok'] ? 200 : 400);

    case 'recours': // réponse à un recours, signée du compte de la session
        $recours = entier_lu($body['recours'] ?? null);
        $issue   = entier_lu($body['issue'] ?? null);
        if ($recours === null || $issue === null || !is_string($body['motif'] ?? null)) {
            json_out(['ok' => false, 'message' => 'Réponse invalide : le recours et l\'issue sont des entiers, le motif un texte.'], 400);
        }
        $r = Moderate::repondreRecours($pdo, $recours, (int) $moi['id'], $issue, $body['motif'], jeton_lu($body));
        json_out($r, $r['ok'] ? 200 : 400);

    // Les litiges passent par leurs points d'entrée dédiés
    // (admin_disputes.php, admin_dispute_decide.php) : le niveau 3 a son propre
    // cycle — faisceau, fil de discussion, ré-enrôlement par le propriétaire —
    // que deux branches génériques ne couvraient pas.

    default:
        json_out(['ok' => false, 'message' => 'Action inconnue.'], 400);
}
