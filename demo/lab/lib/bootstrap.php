<?php
/**
 * MySelf-Lab — bootstrap commun (autoload, DB, helpers HTTP).
 * Inclus par tous les endpoints API et pages publiques.
 */

declare(strict_types=1);

require_once __DIR__ . '/../vendor/autoload.php';
// Les heures affichées — fin d'un ban, plancher d'une peine, dates d'échec —
// sont celles de Paris. Sans ce réglage, PHP retombe sur UTC quand l'hôte n'en
// déclare aucun, et un « banni jusqu'à 05:50 » ment de deux heures l'été.
date_default_timezone_set('Europe/Paris');
// Traduction : chargée ici et non dans layout.php, sinon elle ne serait
// disponible que pour les pages HTML. Les points d'entrée d'API n'incluent pas
// le gabarit, et leurs classes appellent tc() — sans cela, une fonction
// indéfinie et une erreur fatale à chaque appel.
require_once __DIR__ . '/i18n.php';
// Avant le gestionnaire, qui s'en sert : une exception levée pendant les inclusions qui
// suivent le trouverait sinon sans `est_route_api()`. Il se charge seul.
require_once __DIR__ . '/reponse.php';
// 🔑 Une exception non rattrapée ne rend ni un corps vide ni sa trace. Sans ce
// gestionnaire, PHP rendait un 500 sans contenu — et, sous `display_errors`, un 200
// portant la trace et ses chemins disque : le refus d'une garde (secret absent, base
// fermée) devenait une fuite là où il devait être une réponse. La cause part au
// journal du serveur, jamais au client. Les scripts en ligne de commande gardent le
// comportement de PHP, qui écrit sur la sortie d'erreur et rend un code non nul.
//
// Une page HTML se rend dans un tampon : une exception levée après son en-tête la
// remplace par cette réponse, en 500, au lieu d'arriver au milieu d'une page déjà
// partie en 200 — et coupée là. Page ou route se décide sur le script servi : un
// `PATH_INFO` met `/api/` dans l'URI d'une page.
if (PHP_SAPI !== 'cli') {
    if (!est_route_api($_SERVER['SCRIPT_NAME'] ?? '/')) {
        ob_start();
    }
    set_exception_handler(static function (\Throwable $e): void {
        error_log(sprintf('%s non rattrapée : %s (%s:%d)', $e::class, $e->getMessage(), $e->getFile(), $e->getLine()));
        try {
            $message = t('err.indisponible');
        } catch (\Throwable) {
            $message = 'Service momentanément indisponible.';
        }
        $api = est_route_api($_SERVER['SCRIPT_NAME'] ?? '/');
        while (ob_get_level() > 0) {
            ob_end_clean();
        }
        if (!headers_sent()) {
            http_response_code(500);
            header('Content-Type: ' . ($api ? 'application/json' : 'text/html') . '; charset=utf-8');
        }
        echo $api
            ? json_encode(['ok' => false, 'error' => 'indisponible', 'message' => $message], JSON_UNESCAPED_UNICODE)
            : '<!doctype html><meta charset="utf-8"><title>500</title><p>' . htmlspecialchars($message) . '</p>';
    });
}
require_once __DIR__ . '/db.php';
require_once __DIR__ . '/auth.php';
require_once __DIR__ . '/security.php';
// Chiffres publics du lab — agrégés, sans mesure d'audience ajoutée.
require_once __DIR__ . '/stats.php';
// Niveau 3 de SelfRecover : escalade humaine. Faisceau de faits soumis à un
// administrateur — aucun score, et sa décision n'ouvre pas le compte : le
// propriétaire se ré-enrôle lui-même ensuite.
require_once __DIR__ . '/recover_l3.php';
// Appareil de confiance : facteur de possession alternatif au code, en L2.
// ⚠️ Une classe non chargée ici ne lève pas d'erreur visible — elle produit
// une réponse HTTP vide, silencieuse et pénible à diagnostiquer.
require_once __DIR__ . '/device.php';
// Alerte sortante sur rapport red team. Inactive tant que l'environnement ne
// porte pas ses identifiants — jamais au dépôt, qui est public.
require_once __DIR__ . '/notify.php';
// Le ban automatique s'arme avec son journal : sans lui, SelfModerate signale et
// l'arbitre tranche. Armé ici, et non dans la façade que chargent aussi le
// simulateur d'attaques et les bancs, qui n'ont rien à écrire au journal du site.
require_once __DIR__ . '/journal_moderation.php';
\Pierroons\SelfModerate\Moderate::setJournal(new \Pierroons\MySelfLab\JournalModeration());

use Pierroons\MySelfLab\Db;
use Pierroons\MySelfLab\Auth;
use Pierroons\MySelfLab\Security;

// Headers de sécurité sur toute réponse (HTML par défaut ; les endpoints API
// repassent en non-HTML via json_out qui n'émet pas de CSP page).
Security::sendHeaders(true);

/** Réponse JSON + exit. */
function json_out(array $data, int $code = 200): never
{
    http_response_code($code);
    header('Content-Type: application/json; charset=utf-8');
    echo json_encode($data, JSON_UNESCAPED_UNICODE | JSON_INVALID_UTF8_SUBSTITUTE);
    exit;
}


/** Lit le body JSON d'une requête POST. */
function json_in(): array
{
    $raw = (string) file_get_contents('php://input');
    if ($raw === '') {
        return [];                       // corps vide = legitime (POST sans payload)
    }
    $data = json_decode($raw, true);
    if (!is_array($data)) {
        // R11-INFO-01 : rejeter un corps non-JSON au lieu du no-op silencieux.
        json_out(['ok' => false, 'error' => 'Corps JSON invalide.'], 400);
    }
    return $data;
}

/** Exige une méthode HTTP, sinon 405. */
function require_method(string $method): void
{
    if (($_SERVER['REQUEST_METHOD'] ?? 'GET') !== $method) {
        json_out(['ok' => false, 'error' => 'method_not_allowed'], 405);
    }
}

/** Retourne le compte connecté ou 401. */
function require_auth(\PDO $pdo): array
{
    $acc = Auth::currentAccount($pdo);
    if ($acc === null) {
        json_out(['ok' => false, 'error' => 'unauthorized', 'message' => 'Connecte-toi pour cette action.'], 401);
    }
    return $acc;
}

/** Retourne le compte admin connecté, sinon 403 (auth requise au préalable). */
function require_admin(\PDO $pdo): array
{
    $acc = require_auth($pdo);
    if (empty($acc['is_admin'])) {
        json_out(['ok' => false, 'error' => 'forbidden', 'message' => 'Réservé à l\'administration.'], 403);
    }
    return $acc;
}

/**
 * La modération suspendue d'un administrateur : banni par un autre arbitre, ou sous
 * un ban d'origine inconnue, il ne fait aucun geste de modération — la règle du
 * moteur, que la console annonce et que la route de balayage applique. Banni par la
 * machine, il garde ses gestes. Une reprise manquante sur son compte se lève
 * (`RepriseManquante`) : à l'appelant de la dire.
 */
function moderation_suspendue(\PDO $pdo, array $compte): bool
{
    // Le moteur, pas la façade du lab : lire un état n'a rien à traduire, et chaque
    // route qui charge ce fichier n'a pas à charger la modération.
    $etat = \Pierroons\SelfModerate\Moderate::getReputation($pdo, (int) $compte['id']);
    return $etat['banned'] && $etat['ban_origine'] !== 'auto';
}

/** Token de session courant (cookie), ou null. */
function session_token(): ?string
{
    $t = $_COOKIE[Auth::cookieName()] ?? '';
    return Auth::estJeton($t) ? $t : null;
}

/** Vérifie le token CSRF d'une action authentifiée, sinon 403. */
function require_csrf(): void
{
    if (!Security::verifyCsrf(session_token())) {
        json_out(['ok' => false, 'error' => 'csrf_failed',
                  'message' => 'Jeton de sécurité invalide ou expiré. Recharge la page.'], 403);
    }
}

/**
 * L'origine de l'appelant pour les freins : son PRÉFIXE, pas son adresse.
 *
 * 🔑 Un /64 en IPv6 et un /24 en IPv4 sont la plus petite unité qu'un opérateur
 * attribue à un même client. Compter l'adresse entière ne borne donc rien : ce
 * serveur publie un AAAA, et qui dispose d'un /64 routé change d'adresse à chaque
 * requête — 2^64 clés gratuites. Les trois plafonds du lab (comptes créés par
 * origine, échecs cumulés, échecs de récupération) étaient inertes en IPv6 pour
 * cette seule raison, alors même que le vhost agrégeait déjà ses files.
 *
 * Le masque est posé sur la forme BINAIRE (`inet_pton`), jamais sur le texte : une
 * adresse à zéros compressés comme `2001:db8::1` n'a que trois champs avant `::`,
 * et un motif qui en attend quatre la laisse passer entière. Le `map $cle_frein` du
 * vhost, qui n'a que le texte, porte donc une règle par position du `::` ;
 * `tests/sanity_cle_frein.php` mesure que les deux comptent le même /64.
 *
 * Effet de bord voulu : la base ne conserve plus l'adresse entière d'un visiteur,
 * seulement son préfixe.
 *
 * ⚠️ Une valeur que le système ne reconnaît pas comme une adresse est rendue telle
 * quelle, et compte donc pour elle seule. La réduire à une constante de repli
 * rejoindrait le défaut décrit juste en dessous.
 *
 * ⚠️ **Rend `null` quand le serveur ne la rapporte pas, et ce `null` n'est pas
 * rattrapé.** Ce lab déclare le profil `clearweb` à la bibliothèque, qui refuse
 * alors une origine absente : un serveur qui n'en fournit aucune fait échouer la
 * requête, bruyamment. C'est le comportement voulu — inventer une valeur de repli
 * ferait compter tous les visiteurs sous une même origine, et les premiers échecs
 * de n'importe qui freineraient tout le monde. Un frein qui refuse tout le monde
 * ensemble est pire que pas de frein, parce qu'il a l'air d'en être un.
 */
function client_ip(): ?string
{
    $brute = $_SERVER['REMOTE_ADDR'] ?? null;
    if ($brute === null || $brute === '') {
        return null;
    }
    if (filter_var($brute, FILTER_VALIDATE_IP) === false) {
        return $brute;
    }
    $paquet = inet_pton($brute);
    if ($paquet === false) {
        return $brute;
    }

    // 🔴 Une IPv4 présentée en IPv6 revient à son IPv4 AVANT le masque.
    //
    // `inet_pton('::ffff:203.0.113.45')` rend seize octets dont les douze
    // premiers sont le préfixe. Garder les huit premiers, comme pour une IPv6
    // ordinaire, ne garde donc que des zéros : la fonction rendait `::` pour
    // TOUTE adresse IPv4 ainsi présentée, et tous ces clients partageaient une
    // seule clé de frein — un visiteur bruyant épuisait la file de tous les
    // autres. Relevé par la conv Recover le 19/11/2026 (REC-1911-0703), sur un
    // défaut que j'avais introduit ici le 11/11 en passant au comptage par
    // préfixe. Les vecteurs sont au banc `tests/sanity_cle_frein.php`, qui
    // rendait 5 échecs sur 21 avant ces lignes.
    //
    // Deux préfixes, et pas un seul : `::ffff:0:0/96` est la forme qu'un noyau
    // en double pile présente, `64:ff9b::/96` celle d'une passerelle NAT64 —
    // elle paraît exotique, mais un visiteur sur un réseau mobile IPv6 seul
    // arrive par là.
    if (strlen($paquet) === 16) {
        $prefixe = substr($paquet, 0, 12);
        $v4mappee = str_repeat("\x00", 10) . "\xff\xff";
        $nat64    = "\x00\x64\xff\x9b" . str_repeat("\x00", 8);
        if ($prefixe === $v4mappee || $prefixe === $nat64) {
            $paquet = substr($paquet, 12);
        }
    }

    $garde = strlen($paquet) === 4 ? 3 : 8;
    $rendu = inet_ntop(substr($paquet, 0, $garde) . str_repeat("\0", strlen($paquet) - $garde));

    return $rendu === false ? $brute : $rendu;
}

/** Échappe le HTML pour affichage sûr. */
function h(?string $s): string
{
    return htmlspecialchars((string) $s, ENT_QUOTES | ENT_SUBSTITUTE, 'UTF-8');
}

/** Nonce CSP de la requête courante, pour <script nonce="<?= nonce() ?>">. */
function nonce(): string
{
    return \Pierroons\MySelfLab\Security::nonce();
}
