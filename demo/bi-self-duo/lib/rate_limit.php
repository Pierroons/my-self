<?php
/**
 * Bi-Self Demo — Rate limiter & bans.
 *
 * Règles :
 *  - LAN (ta plage LAN privée) bypass systématique
 *  - Cookie sj_bypass avec token valide bypass systématique
 *  - Max 10 sessions concurrentes totales
 *  - Max 3 sessions par IP / heure = OK
 *  - 4ᵉ = warning jaune, 5ᵉ = rouge, 7ᵉ = blacklist 30 jours (une ligne au journal d'abus)
 *  - Max 50 actions par session
 *
 * ⚠️ Les paliers se comptent en sessions DÉJÀ ouvertes dans l'heure, pas en
 * demandes. Le ban tombe quand `$count` atteint 6, c'est-à-dire à la 7ᵉ
 * demande — la documentation disait « 6ᵉ », d'un cran trop tôt.
 *
 * Le débit d'API n'est PAS appliqué ici : c'est nginx qui le porte, par IP
 * et non par session (`deploy/bi-self/nginx-bi-self.conf`, `zone=biself
 * rate=10r/s burst=20`). Ne pas recopier un chiffre de débit dans ce fichier :
 * il y en avait un, il valait vingt fois moins que le vrai, et un banc de test
 * s'en servait pour justifier de ne rien éprouver.
 *
 * Stockage : sous le dossier des sessions (`DemoSession::baseDir()`), qui est la
 * seule source de ce chemin — `.counters/`, `.banned_ips`, et les sessions que
 * `countActiveSessions()` compte. Un chemin écrit ici en dur survivrait à un
 * `SELFRECOVER_SESSIONS_DIR` : les écritures préfixées de `@` y échoueraient sans
 * bruit, et le plafond de sessions compterait un dossier vide.
 *
 * Le jeton de contournement et le journal d'abus vivent hors de ce
 * dossier : `SELFRECOVER_BYPASS_TOKEN` et `SELFRECOVER_ABUSE_LOG` les nomment, et
 * leur défaut est le chemin de l'installation existante.
 */

declare(strict_types=1);

final class RateLimit {
    private const ABUSE_LOG_DEFAUT    = '/var/log/selfjustice-demo-abuse.log';
    private const BYPASS_TOKEN_DEFAUT = '/var/lib/selfjustice/admin/bypass_token.txt';
    private const MAX_CONCURRENT  = 10;
    private const MAX_PER_IP_HOUR = 3;   // au-delà : warning
    private const BAN_SEUIL_HEURE = 6;   // sessions déjà ouvertes → ban à la suivante
    private const BAN_DURATION_S  = 30 * 86400; // 30 jours

    private static function countersDir(): string {
        return DemoSession::baseDir() . '/.counters';
    }

    private static function banList(): string {
        return DemoSession::baseDir() . '/.banned_ips';
    }

    private static function fromEnv(string $name, string $default): string {
        $v = getenv($name);
        return is_string($v) && $v !== '' ? $v : $default;
    }

    public static function clientIp(): string {
        return $_SERVER['REMOTE_ADDR'] ?? '0.0.0.0';
    }

    public static function isLan(string $ip): bool {
        // IPv4 LAN
        if (preg_match('/^192\.168\.1\./', $ip)) return true;
        if (preg_match('/^10\./', $ip)) return true;
        if (preg_match('/^127\./', $ip)) return true;
        // IPv6 loopback / link-local
        if ($ip === '::1') return true;
        if (str_starts_with($ip, 'fe80:')) return true;
        return false;
    }

    /** Le fichier du jeton : la page qui pose le cookie et le frein qui le vérifie lisent celui-là. */
    public static function bypassTokenFile(): string {
        return self::fromEnv('SELFRECOVER_BYPASS_TOKEN', self::BYPASS_TOKEN_DEFAUT);
    }

    public static function hasBypassCookie(): bool {
        $provided = $_COOKIE['sj_bypass'] ?? '';
        if ($provided === '' || strlen($provided) < 16) return false;
        $stored = @file_get_contents(self::bypassTokenFile());
        if ($stored === false) return false;
        return hash_equals(trim($stored), $provided);
    }

    public static function isBanned(string $ip): bool {
        $banList = self::banList();
        if (!is_readable($banList)) return false;
        $lines = @file($banList, FILE_IGNORE_NEW_LINES | FILE_SKIP_EMPTY_LINES) ?: [];
        $now = time();
        foreach ($lines as $line) {
            $parts = explode(' ', $line, 2);
            if (count($parts) !== 2) continue;
            [$banned_ip, $until] = $parts;
            if ($banned_ip === $ip && (int) $until > $now) {
                return true;
            }
        }
        return false;
    }

    /**
     * Vérifie si l'IP peut créer une nouvelle session.
     * Retourne : ['ok' => bool, 'reason' => string, 'warning_level' => 0|1|2, 'bypass' => bool]
     */
    public static function canCreateSession(): array {
        $ip = self::clientIp();

        // Bypass LAN / cookie — toujours OK
        if (self::isLan($ip) || self::hasBypassCookie()) {
            return ['ok' => true, 'reason' => 'bypass', 'warning_level' => 0, 'bypass' => true];
        }

        if (self::isBanned($ip)) {
            return ['ok' => false, 'reason' => 'banned', 'warning_level' => 0, 'bypass' => false];
        }

        // Sessions concurrentes globales
        @mkdir(self::countersDir(), 0775, true);
        $concurrent = self::countActiveSessions();
        if ($concurrent >= self::MAX_CONCURRENT) {
            return ['ok' => false, 'reason' => 'capacity_full', 'warning_level' => 0, 'bypass' => false];
        }

        // Compteur par IP / heure glissante
        $count = self::countSessionsForIpLastHour($ip);
        // Les seuils viennent des constantes, jamais de littéraux : `MAX_PER_IP_HOUR`
        // était déclarée puis ignorée, et deux valeurs vivaient pour un seul fait.
        if ($count >= self::BAN_SEUIL_HEURE) {
            self::banIp($ip);
            return ['ok' => false, 'reason' => 'abuse_banned', 'warning_level' => 0, 'bypass' => false];
        }
        $warning = 0;
        if ($count >= self::MAX_PER_IP_HOUR)     $warning = 1; // jaune
        if ($count >= self::MAX_PER_IP_HOUR + 1) $warning = 2; // rouge
        return ['ok' => true, 'reason' => 'quota_ok', 'warning_level' => $warning, 'bypass' => false];
    }

    public static function countActiveSessions(): int {
        $dir = DemoSession::baseDir();
        if (!is_dir($dir)) return 0;
        $entries = @scandir($dir) ?: [];
        $now = time();
        $count = 0;
        foreach ($entries as $e) {
            if ($e === '.' || $e === '..' || str_starts_with($e, '.')) continue;
            $meta = @json_decode((string) @file_get_contents($dir . '/' . $e . '/meta.json'), true);
            if (!is_array($meta)) continue;
            if (($meta['expires_at'] ?? 0) > $now) {
                $count++;
            }
        }
        return $count;
    }

    public static function countSessionsForIpLastHour(string $ip): int {
        $file = self::countersDir() . '/ip-' . self::hashIp($ip) . '.log';
        if (!is_readable($file)) return 0;
        $lines = @file($file, FILE_IGNORE_NEW_LINES | FILE_SKIP_EMPTY_LINES) ?: [];
        $cutoff = time() - 3600;
        $count = 0;
        foreach ($lines as $ts) {
            if ((int) $ts >= $cutoff) $count++;
        }
        return $count;
    }

    public static function recordSessionStart(string $ip): void {
        @mkdir(self::countersDir(), 0775, true);
        $file = self::countersDir() . '/ip-' . self::hashIp($ip) . '.log';
        @file_put_contents($file, time() . "\n", FILE_APPEND | LOCK_EX);
    }

    private static function banIp(string $ip): void {
        $until = time() + self::BAN_DURATION_S;
        @file_put_contents(self::banList(), "$ip $until\n", FILE_APPEND | LOCK_EX);
        @file_put_contents(self::fromEnv('SELFRECOVER_ABUSE_LOG', self::ABUSE_LOG_DEFAUT),
            date('c') . " abuse_detected ip=$ip action=banned until=" . date('c', $until) . "\n",
            FILE_APPEND | LOCK_EX);
    }

    /**
     * Hash léger de l'IP pour nommer les fichiers de compteur sans exposer l'IP en clair
     * sur le disque (mais déterministe pour comptabilité).
     */
    private static function hashIp(string $ip): string {
        return substr(hash('sha256', 'biself-demo|' . $ip), 0, 16);
    }

    /**
     * Check du quota d'actions par session (50 max).
     * Incrémente et retourne false si dépassé.
     */
    public static function checkAndIncrementActions(string $sessionDir): bool {
        $file = rtrim($sessionDir, '/') . '/actions.counter';
        $current = (int) @file_get_contents($file);
        if ($current >= 50) return false;
        @file_put_contents($file, (string) ($current + 1), LOCK_EX);
        return true;
    }
}
