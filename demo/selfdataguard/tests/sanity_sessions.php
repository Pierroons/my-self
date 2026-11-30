<?php

declare(strict_types=1);

/**
 * Banc — la démo publique donne à chaque visiteur sa propre base.
 *
 * Joué contre `php -S`, d'abord comme en production (cookie `__Host-`, Secure),
 * puis avec DATAGUARD_DEMO_HTTP=1 comme `run.sh`. Deux visiteurs, deux bases : le
 * second ne voit, ne retrouve, n'ouvre ni ne supprime le coffre du premier. Seule
 * une inscription valide crée une base ; une base périmée disparaît, par la requête
 * suivante comme par la commande du minuteur ; plafond global et quota par adresse
 * n'arrêtent que les inscriptions.
 *
 * Run:  php demo/selfdataguard/tests/sanity_sessions.php
 * Exit: 0 si tout passe.
 */

$passes = 0;
$echecs = 0;
function ok(string $l): void { global $passes; $passes++; echo "  ✅ {$l}\n"; }
function ko(string $l, string $d = ''): void { global $echecs; $echecs++; echo "  ❌ {$l}" . ($d !== '' ? " — {$d}" : '') . "\n"; }

/** $chemin et ce qu'il contient, fichiers cachés et liens compris. */
function effacer(string $chemin): void
{
    if (is_dir($chemin) && !is_link($chemin)) {
        foreach (scandir($chemin) ?: [] as $entree) {
            if ($entree !== '.' && $entree !== '..') {
                effacer($chemin . '/' . $entree);
            }
        }
        @rmdir($chemin);
        return;
    }
    @unlink($chemin);
}

$demo  = dirname(__DIR__);
$etat  = sys_get_temp_dir() . '/sanity-sdg-sessions-' . getmypid();
$bases = $etat . '/sessions';
@mkdir($etat, 0700, true);

// Les serveurs lancés meurent avec le banc, à n'importe quelle sortie : un `php -S` survit à
// son parent, et un banc tombé en route (erreur fatale, `exit`, signal) les laissait tourner.
// Un signal ne déclenche pas les fonctions d'arrêt : sans pcntl, il reste hors de portée.
$serveurs = [];
register_shutdown_function(static function (): void {
    global $serveurs, $etat;
    foreach ($serveurs as $p) {
        if (is_resource($p)) {
            proc_terminate($p);
            proc_close($p);
        }
    }
    // Après les serveurs, qu'aucun ne réécrive derrière.
    effacer($etat);
});
if (function_exists('pcntl_async_signals')) {
    pcntl_async_signals(true);
    foreach ([SIGTERM, SIGINT, SIGHUP] as $signal) {
        pcntl_signal($signal, static fn () => exit(128 + $signal));
    }
}

/** Lance la démo sur un port libre ; rend [processus, port]. */
function demarrer(array $env): array
{
    global $demo, $etat, $serveurs;
    $port = 0;
    $s = stream_socket_server('tcp://127.0.0.1:0');
    $port = (int) substr(strrchr(stream_socket_get_name($s, false), ':'), 1);
    fclose($s);
    $proc = proc_open(
        sprintf('exec php -d display_errors=1 -S 127.0.0.1:%d -t %s', $port, escapeshellarg($demo)),
        [1 => ['file', '/dev/null', 'w'], 2 => ['file', '/dev/null', 'w']],
        $tuyaux,
        null,
        $env + ['DATAGUARD_DB_PATH' => $etat . '/demo.sqlite', 'DATAGUARD_BLINDKEY_PATH' => $etat . '/blindkey.bin',
                'DATAGUARD_PEPPER_PATH' => $etat . '/pepper',
                'PATH' => getenv('PATH') ?: '/usr/bin:/bin', 'TMPDIR' => sys_get_temp_dir()]
    );
    $serveurs[] = $proc;
    for ($i = 0; $i < 50; $i++) {
        $c = @fsockopen('127.0.0.1', $port, $e1, $e2, 0.2);
        if ($c) { fclose($c); return [$proc, $port]; }
        usleep(100000);
    }
    ko('le serveur de la démo n\'a pas démarré — ce banc n\'a rien établi');
    exit(1);
}

/** @return array{code: int, json: array<string, mixed>, valeur: ?string, ligne: ?string} */
function appel(int $port, string $nom, string $route, ?array $corps, ?string $cookie): array
{
    $entetes = ['Content-Type: application/json'];
    if ($cookie !== null) {
        $entetes[] = 'Cookie: ' . $nom . '=' . $cookie;
    }
    $contexte = stream_context_create(['http' => [
        'method' => $corps === null ? 'GET' : 'POST', 'header' => implode("\r\n", $entetes),
        'content' => $corps === null ? '' : json_encode($corps), 'ignore_errors' => true, 'timeout' => 30,
    ]]);
    $brut = (string) @file_get_contents("http://127.0.0.1:{$port}/api/{$route}", false, $contexte);
    $code = 0; $valeur = null; $ligne = null;
    foreach ($http_response_header ?? [] as $h) {
        if (preg_match('#^HTTP/\S+ (\d{3})#', $h, $m)) { $code = (int) $m[1]; }
        if (stripos($h, 'Set-Cookie: ' . $nom . '=') === 0) {
            $ligne = $h;
            $valeur = explode(';', substr($h, strlen('Set-Cookie: ' . $nom . '=')))[0];
        }
    }
    return ['code' => $code, 'json' => json_decode($brut, true) ?? ['brut' => $brut], 'valeur' => $valeur, 'ligne' => $ligne];
}

function nbBases(): int { global $bases; return count(glob($bases . '/*.sqlite') ?: []); }
function oublierQuotas(): void { global $bases; foreach (glob($bases . '/adresse-*') ?: [] as $q) { @unlink($q); } }

$INSCRIPTION = ['userId' => 'alice', 'password' => 'mot-de-passe-alice', 'memorized' => hash('sha256', 'sentier-alice'),
                'fields' => ['email' => 'alice@example.org'], 'indexed' => ['email']];

// ── Comme en production ─────────────────────────────────────────────────────
[$serveur, $port] = demarrer([]);
$NOM = '__Host-sdg_demo';

echo "\n→ Le cookie\n";
$a = appel($port, $NOM, 'inspect_db.php', null, null);
$a['code'] === 200 && $a['valeur'] === null
    ? ok('une lecture sans cookie n\'en reçoit pas : une navigation venue d\'un autre site ne remplace pas celui du visiteur')
    : ko('une lecture sans cookie en a reçu un', $a['code'] . ' ' . (string) $a['ligne']);
nbBases() === 0
    ? ok('une lecture ne crée aucune base')
    : ko('une lecture a créé une base', (string) nbBases());

echo "\n→ Une inscription refusée ne crée rien\n";
$get = appel($port, $NOM, 'register.php', null, null);
$court = appel($port, $NOM, 'register.php', ['userId' => 'alice', 'password' => 'court'], null);
$get['code'] === 405 && $court['code'] === 400 && nbBases() === 0 && $court['valeur'] === null
    ? ok('un GET et un mot de passe trop court sur register.php ne créent aucune base, et ne posent aucun cookie')
    : ko('une inscription refusée a créé une base', "{$get['code']} {$court['code']} bases=" . nbBases());
$numerique = appel($port, $NOM, 'register.php', ['userId' => 'zoe', 'password' => 'mot-de-passe-zoe-01', 'fields' => [5 => 'x']], null);
$numerique['code'] === 400 && nbBases() === 0 && $numerique['valeur'] === null
    ? ok('un champ au nom numérique est refusé en 400 : aucune base, aucun cookie, rien du quota')
    : ko('un champ au nom numérique a laissé une base', "{$numerique['code']} bases=" . nbBases());

echo "\n→ Deux visiteurs, deux bases\n";
$r = appel($port, $NOM, 'register.php', $INSCRIPTION, null);
$cookieA = $r['valeur'];
is_file($etat . '/.creations.lock') && !file_exists($bases . '/.creations.lock')
    ? ok('le verrou des créations vit dans le dossier de l\'instance, hors du dossier que la purge vide')
    : ko('le verrou des créations vit dans le dossier que la purge vide');
$r['code'] === 200 && nbBases() === 1 && $cookieA !== null && preg_match('/^[a-f0-9]{32}\z/', $cookieA) === 1
    ? ok('l\'inscription crée la base du premier visiteur, et lui pose un cookie __Host- de 128 bits')
    : ko('inscription du premier visiteur', $r['code'] . ' ' . json_encode($r['json']) . ' ' . (string) $r['ligne']);
$attributs = strtolower((string) $r['ligne']);
str_contains($attributs, '; secure') && str_contains($attributs, '; httponly')
    && str_contains($attributs, '; samesite=strict') && str_contains($attributs, '; path=/')
    && !str_contains($attributs, 'domain=')
    ? ok('il porte Secure, HttpOnly, SameSite=Strict et Path=/, sans Domain')
    : ko('attributs du cookie', (string) $r['ligne']);
$depot = appel($port, $NOM, 'escrow_set.php', ['userId' => 'alice', 'secret' => 'mot-de-passe-alice', 'mode' => 'password',
    'fields' => ['contact_secours' => 'alice-secours@example.org']], $cookieA);
$coffre = appel($port, $NOM, 'coffre_open.php', ['userId' => 'alice', 'secret' => 'mot-de-passe-alice', 'mode' => 'password'], $cookieA);
$lectures = $coffre['json']['escrowReads'] ?? null;
$depot['code'] === 200 && is_array($lectures) && $lectures['established'] === false && $lectures['reason'] === 'not-keeper-sealed'
    ? ok('le coffre ouvert dit ses lectures « non établies — pas de gardien », jamais « aucune »')
    : ko('l\'ouverture du coffre ne dit pas l\'état des lectures', $depot['code'] . ' ' . json_encode($lectures));

$b = appel($port, $NOM, 'inspect_db.php', null, null);
$cookieB = null;
!in_array('alice', array_column($b['json']['vaults'] ?? [], 'user_id'), true) && $b['code'] === 200
    ? ok('inspect_db du second visiteur ne montre pas le coffre du premier')
    : ko('le second visiteur voit le coffre du premier dans inspect_db', json_encode($b['json']));
$f = appel($port, $NOM, 'find_user.php', ['fieldName' => 'email', 'value' => 'alice@example.org'], $cookieB);
$f['code'] === 200 && array_key_exists('userId', $f['json']) && $f['json']['userId'] === null
    ? ok('find_user du second visiteur ne retrouve pas le premier')
    : ko('le second visiteur retrouve le premier par find_user', json_encode($f['json']));
$essais = [
    ['login.php', ['userId' => 'alice', 'secret' => 'mot-de-passe-alice', 'mode' => 'password'], 'ne se connecte pas au'],
    ['coffre_open.php', ['userId' => 'alice', 'secret' => 'mot-de-passe-alice', 'mode' => 'password'], 'n\'ouvre pas le'],
    ['delete.php', ['userId' => 'alice', 'password' => 'mot-de-passe-alice'], 'ne supprime pas le'],
];
$sansBase = appel($port, $NOM, 'login.php', $essais[0][1], $cookieB);
$sansBase['code'] === 404 && str_contains((string) ($sansBase['json']['error'] ?? ''), 'register first')
    ? ok('sans base, une connexion répond 404 « inscris-toi », pas « mauvais mot de passe »')
    : ko('connexion sans base', $sansBase['code'] . ' ' . json_encode($sansBase['json']));
$bob = appel($port, $NOM, 'register.php', ['userId' => 'bob', 'password' => 'mot-de-passe-bob-1'], $cookieB);
$cookieB = $bob['valeur'];
$bob['code'] === 200 && $cookieB !== null && $cookieB !== $cookieA
    ? ok('le second visiteur s\'inscrit dans sa propre base, sous un autre cookie')
    : ko('inscription du second visiteur', $bob['code'] . ' ' . (string) $bob['ligne']);
foreach ($essais as [$route, $corps, $verbe]) {
    $x = appel($port, $NOM, $route, $corps, $cookieB);
    $x['code'] === 401
        ? ok("le second visiteur {$verbe} coffre du premier, même avec son mot de passe (401)")
        : ko("{$route} du second visiteur sur le coffre du premier", $x['code'] . ' ' . json_encode($x['json']));
}
$retour = appel($port, $NOM, 'inspect_db.php', null, $cookieA);
in_array('alice', array_column($retour['json']['vaults'] ?? [], 'user_id'), true)
    ? ok('le premier visiteur retrouve son coffre, intact')
    : ko('le premier visiteur a perdu son coffre', json_encode($retour['json']));
nbBases() === 2
    ? ok('deux inscriptions, deux bases : les essais n\'en ont créé aucune de plus')
    : ko('des bases sont nées sans inscription', (string) nbBases());
$doublon = appel($port, $NOM, 'register.php', $INSCRIPTION, $cookieA);
$doublon['code'] === 409 && in_array('alice', array_column(appel($port, $NOM, 'inspect_db.php', null, $cookieA)['json']['vaults'] ?? [], 'user_id'), true)
    ? ok('une inscription refusée dans une base existante ne l\'efface pas')
    : ko('une inscription en doublon a touché la base existante', (string) $doublon['code']);

echo "\n→ Ce que la démo dit d'un refus du coffre\n";
$pdoA = new PDO('sqlite:' . $bases . '/' . $cookieA . '.sqlite');
$connexion = static fn (string $mdp): array
    => appel($port, $NOM, 'login.php', ['userId' => 'alice', 'secret' => $mdp, 'mode' => 'password'], $cookieA);
$faux = $connexion('pas-le-bon-mot-de-passe');
$faux['code'] === 401
    ? ok('un mot de passe faux : 401')
    : ko('un mot de passe faux', $faux['code'] . ' ' . json_encode($faux['json']));
$pdoA->exec("UPDATE selfdataguard_vaults SET kdf_opslimit = kdf_opslimit + 1 WHERE user_id = 'alice'");
$altere = $connexion('mot-de-passe-alice');
$pdoA->exec("UPDATE selfdataguard_vaults SET kdf_opslimit = kdf_opslimit - 1 WHERE user_id = 'alice'");
$altere['code'] === 409 && str_contains((string) ($altere['json']['error'] ?? ''), 'tampered')
    ? ok('un profil changé dans la base : 409 « tampered », et non le 401 d\'un mot de passe faux')
    : ko('un coffre falsifié est rendu comme autre chose', $altere['code'] . ' ' . json_encode($altere['json']));
$connexion('mot-de-passe-alice')['code'] === 200
    ? ok('remis en état, le coffre s\'ouvre')
    : ko('le coffre ne s\'ouvre plus après sa remise en état');
$ligne = $pdoA->query("SELECT wrap_user FROM selfdataguard_escrow WHERE user_id = 'alice'")->fetchColumn();
$pdoA->prepare("UPDATE selfdataguard_escrow SET wrap_user = ? WHERE user_id = 'alice'")->execute([base64_encode(random_bytes(150))]);
$reecrit = appel($port, $NOM, 'coffre_open.php', ['userId' => 'alice', 'secret' => 'mot-de-passe-alice', 'mode' => 'password'], $cookieA);
$pdoA->prepare("UPDATE selfdataguard_escrow SET wrap_user = ? WHERE user_id = 'alice'")->execute([$ligne]);
$reecrit['code'] === 200 && isset($reecrit['json']['escrowReads']) && is_string($reecrit['json']['escrowError'] ?? null)
    ? ok('une ligne de séquestre réécrite : le coffre s\'ouvre, la vue des lectures arrive, et les champs disent qu\'ils ne s\'ouvrent pas')
    : ko('une ligne de séquestre réécrite cache la vue des lectures', $reecrit['code'] . ' ' . json_encode($reecrit['json']));
$entiere = $pdoA->query("SELECT * FROM selfdataguard_escrow WHERE user_id = 'alice'")->fetch(PDO::FETCH_ASSOC);
$pdoA->exec("DELETE FROM selfdataguard_escrow WHERE user_id = 'alice'");
$supprime = appel($port, $NOM, 'coffre_open.php', ['userId' => 'alice', 'secret' => 'mot-de-passe-alice', 'mode' => 'password'], $cookieA);
$colonnes = array_keys($entiere);
$pdoA->prepare('INSERT INTO selfdataguard_escrow (' . implode(',', $colonnes) . ') VALUES (' . implode(',', array_fill(0, count($colonnes), '?')) . ')')
    ->execute(array_values($entiere));
$supprime['code'] === 200 && ($supprime['json']['escrowReads']['reason'] ?? null) === 'escrow-replaced'
    && is_string($supprime['json']['escrowError'] ?? null)
    ? ok('une ligne de séquestre supprimée, ses champs restés : la vue dit « remplacée », pas « aucun séquestre déposé »')
    : ko('une ligne de séquestre supprimée se lit comme un séquestre jamais déposé', $supprime['code'] . ' ' . json_encode($supprime['json']));

$reserve = appel($port, $NOM, 'register.php', ['userId' => 'bob', 'password' => 'mot-de-passe-bob-01', 'fields' => ['escrow' => 'x']], $cookieA);
$encore  = appel($port, $NOM, 'register.php', ['userId' => 'bob', 'password' => 'mot-de-passe-bob-01'], $cookieA);
$reserve['code'] === 400 && $encore['code'] === 200
    ? ok('une inscription refusée sur un nom de champ réservé ne garde pas le compte : le second essai passe')
    : ko('le compte d\'une inscription refusée est resté', "{$reserve['code']} puis {$encore['code']} " . json_encode($encore['json']));

$cle = $etat . '/blindkey.bin';
rename($cle, $cle . '.ailleurs');
$sansCle = appel($port, $NOM, 'inspect_db.php', null, $cookieA);
$neuve   = is_file($cle);
rename($cle . '.ailleurs', $cle);
$sansCle['code'] === 500 && !$neuve
    ? ok('la clé d\'index disparue quand des bases existent : 500, et aucune clé neuve n\'est écrite à sa place')
    : ko('une clé neuve a remplacé celle des coffres existants', $sansCle['code'] . ' neuve=' . var_export($neuve, true));
copy($cle, $cle . '.vraie');
file_put_contents($cle, random_bytes(32));
$autreCle = appel($port, $NOM, 'inspect_db.php', null, $cookieA);
rename($cle . '.vraie', $cle);
$autreCle['code'] === 500 && str_contains((string) ($autreCle['json']['error'] ?? ''), 'not the one')
    ? ok('une autre clé d\'index sous une base existante : un 500 qui le dit, et non chaque coffre « falsifié »')
    : ko('une autre clé d\'index n\'est pas nommée comme telle', $autreCle['code'] . ' ' . json_encode($autreCle['json']));
$poivre = $etat . '/pepper';
rename($poivre, $poivre . '.ailleurs');
$sansPoivre = appel($port, $NOM, 'inspect_db.php', null, $cookieA);
$neuf       = is_file($poivre);
$neuf && unlink($poivre);
rename($poivre . '.ailleurs', $poivre);
$sansPoivre['code'] === 500 && !$neuf
    ? ok('le poivre disparu quand des bases existent : 500, et aucun poivre neuf n\'est écrit à sa place')
    : ko('un poivre neuf a remplacé celui des coffres existants', $sansPoivre['code'] . ' neuf=' . var_export($neuf, true));
copy($poivre, $poivre . '.vrai');
file_put_contents($poivre, 'myself-pepper/v1:' . bin2hex(random_bytes(32)) . "\n");
$autrePoivre = appel($port, $NOM, 'inspect_db.php', null, $cookieA);
rename($poivre . '.vrai', $poivre);
chmod($poivre, 0600);
$autrePoivre['code'] === 500 && str_contains((string) ($autrePoivre['json']['error'] ?? ''), 'not the one')
    ? ok('un autre poivre sous une base existante : un 500 qui le dit, et non chaque serrure fermée')
    : ko('un autre poivre n\'est pas nommé comme tel', $autrePoivre['code'] . ' ' . json_encode($autrePoivre['json']));

echo "\n→ Cookies inattendus\n";
$inconnu = appel($port, $NOM, 'inspect_db.php', null, str_repeat('ab', 16));
$inconnu['code'] === 200 && ($inconnu['json']['vaults'] ?? null) === [] && nbBases() === 2
    ? ok('un identifiant bien formé mais inconnu lit une base vide, sans en créer')
    : ko('identifiant inconnu', $inconnu['code'] . ' ' . json_encode($inconnu['json']));
$m = appel($port, $NOM, 'inspect_db.php', null, '..%2F..%2Fdemo');
$m['code'] === 200 && $m['valeur'] === null && ($m['json']['vaults'] ?? null) === []
    ? ok('un cookie mal formé n\'est pas pris : la lecture passe par une base vide, et aucun cookie ne le remplace hors d\'une inscription')
    : ko('un cookie mal formé a été gardé, ou remplacé hors d\'une inscription', $m['code'] . ' ' . (string) $m['valeur']);
!file_exists($bases . '/../../demo.sqlite') && !file_exists($bases . '/../../demo')
    ? ok('rien n\'est créé là où le cookie mal formé pointait')
    : ko('le cookie mal formé a créé un fichier hors du répertoire des bases');
$tab = appel($port, $NOM . '[x]', 'inspect_db.php', null, '1');
$tab['code'] === 200 && !str_contains(json_encode($tab['json']), 'Warning') && !str_contains(json_encode($tab['json']), 'Notice')
    ? ok('un cookie en tableau est ignoré, sans avertissement')
    : ko('cookie en tableau', $tab['code'] . ' ' . json_encode($tab['json']));

echo "\n→ Expiration\n";
$vieille = $bases . '/' . str_repeat('0', 32) . '.sqlite';
touch($vieille, time() - 31 * 60);
touch($vieille . '-journal', time() - 31 * 60);
touch($bases . '/adresse-vieille', time() - 31 * 60);
appel($port, $NOM, 'inspect_db.php', null, $cookieA);
!is_file($vieille) && !is_file($vieille . '-journal') && !is_file($bases . '/adresse-vieille')
    ? ok('une base sans action depuis 31 minutes est effacée par la requête suivante, journal et quota compris')
    : ko('un fichier périmé a survécu à une requête');

// La commande du minuteur, lue dans l'unité et jouée sur le répertoire du banc.
$unite = (string) file_get_contents(dirname(__DIR__, 3) . '/deploy/selfdataguard/demo-sessions-purge.service');
preg_match('/^ExecStart=(.+)$/m', $unite, $em);
$commande = str_replace('/var/lib/selfdataguard/sessions', escapeshellarg($bases), $em[1] ?? '', $remplaces);
if ($remplaces !== 1) {
    ko('la commande du minuteur ne vise plus /var/lib/selfdataguard/sessions — elle n\'est pas jouée ici', $em[1] ?? '');
    $commande = 'false';
}
preg_match('/-mmin \+(\d+)/', $em[1] ?? '', $mm);
preg_match('/DEMO_TTL_SECONDES\s*=\s*(\d+)\s*\*\s*(\d+)/', (string) file_get_contents($demo . '/api/_bootstrap.php'), $ttl);
isset($mm[1], $ttl[1]) && (int) $mm[1] * 60 === (int) $ttl[1] * (int) $ttl[2]
    ? ok('le minuteur et le code ont la même durée de vie')
    : ko('le minuteur et le code ne disent pas la même durée', ($mm[1] ?? '?') . ' min contre ' . ($ttl[1] ?? '?') . '×' . ($ttl[2] ?? '?') . ' s');
$perimee = $bases . '/' . str_repeat('1', 32) . '.sqlite';
touch($perimee, time() - 31 * 60);
$fraiche = $bases . '/' . str_repeat('2', 32) . '.sqlite';
touch($fraiche);
exec($commande, $sortie, $codeMinuteur);
$codeMinuteur === 0 && !is_file($perimee) && is_file($fraiche)
    ? ok('la commande du minuteur efface une base périmée et garde une base fraîche, sans visiteur')
    : ko('commande du minuteur', "code {$codeMinuteur} : {$commande}");
@unlink($fraiche);

echo "\n→ Plafond\n";
oublierQuotas();
$factices = [];
for ($i = nbBases(); $i < 1000; $i++) {
    $factice = sprintf('%s/%032x.sqlite', $bases, 0xabc000 + $i);
    touch($factice);
    $factices[] = $factice;
}
$plein = appel($port, $NOM, 'register.php', $INSCRIPTION, null);
$plein['code'] === 503
    ? ok('au plafond de 1 000 bases, une nouvelle inscription reçoit 503')
    : ko('le plafond n\'arrête pas une inscription', (string) $plein['code']);
appel($port, $NOM, 'inspect_db.php', null, null)['code'] === 200
    ? ok('au plafond, une simple visite passe encore')
    : ko('le plafond refuse une simple visite');
appel($port, $NOM, 'inspect_db.php', null, $cookieA)['code'] === 200
    ? ok('au plafond, un visiteur déjà là continue')
    : ko('le plafond a coupé un visiteur déjà là');
foreach ($factices as $factice) { @unlink($factice); }

echo "\n→ Quota par adresse\n";
oublierQuotas();
$avant = nbBases();
$codes = [];
for ($i = 0; $i < 6; $i++) {
    $codes[] = appel($port, $NOM, 'register.php', ['userId' => "v{$i}", 'password' => 'mot-de-passe-quota'], null)['code'];
}
array_slice($codes, 0, 5) === [200, 200, 200, 200, 200] && $codes[5] === 429 && nbBases() === $avant + 5
    ? ok('une adresse crée 5 bases par demi-heure, la sixième inscription reçoit 429')
    : ko('quota par adresse', implode(',', $codes) . ' ; bases +' . (nbBases() - $avant));

proc_terminate($serveur);
proc_close($serveur);

// ── Une instance qui nomme sa base nomme aussi sa clé d'index et son poivre ──
echo "\n→ Une instance nomme sa clé d'index et son poivre\n";
$repliPoivre = sys_get_temp_dir() . '/selfdataguard-demo-pepper-' . substr(hash('sha256', $etat), 0, 12);
$repliCle    = $demo . '/storage/blindkey.bin';
$cleAvant    = is_file($repliCle);
foreach ([['DATAGUARD_PEPPER_PATH', $repliPoivre, 'son poivre'], ['DATAGUARD_BLINDKEY_PATH', $repliCle, 'sa clé d\'index']] as [$nom, $repli, $quoi]) {
    $existait = is_file($repli);
    [$serveur, $port] = demarrer([$nom => '']);
    $x = appel($port, $NOM, 'inspect_db.php', null, null);
    proc_terminate($serveur);
    proc_close($serveur);
    $ecrit = !$existait && is_file($repli);
    $ecrit && unlink($repli);
    $x['code'] === 500 && str_contains((string) ($x['json']['error'] ?? ''), $nom) && !$ecrit
        ? ok("DATAGUARD_DB_PATH sans {$nom} : 500 qui nomme la variable, et rien n'est écrit au repli des essais locaux")
        : ko("une instance sans {$nom} a pris le repli des essais locaux pour {$quoi}", $x['code'] . ' écrit=' . var_export($ecrit, true) . ' ' . json_encode($x['json']));
}

// ── Ce que l'instance sert, et ce que la démo compte ───────────────────────
echo "\n→ Les routes servies, le quota et la taille d'une base\n";
$vhost = (string) file_get_contents($demo . '/../../deploy/selfdataguard/nginx-dataguard.conf');
preg_match('#location ~ "\^/api/\(([a-z_|]+)\)\\\\\.php\$"#', $vhost, $liste);
$routes = isset($liste[1]) ? explode('|', $liste[1]) : [];
sort($routes);
$fichiers = array_map(static fn (string $f): string => basename($f, '.php'), glob($demo . '/api/*.php') ?: []);
$fichiers = array_values(array_filter($fichiers, static fn (string $f): bool => !str_starts_with($f, '_')));
sort($fichiers);
$routes !== [] && $routes === $fichiers && str_contains($vhost, 'location ^~ /tests/ { deny all; }')
    && preg_match('#location ~ \\\\\.php\$ \{ return 404; \}#', $vhost) === 1
    ? ok('le vhost n\'exécute que les routes de api/, chacune nommée, refuse tests/ et rend 404 à tout autre .php')
    : ko('le vhost exécute autre chose que les routes de api/', json_encode(['liste' => $routes, 'fichiers' => $fichiers]));
/**
 * Le bloc location du gabarit qui prend $uri, choisi comme nginx le choisit : « = » d'abord, puis le plus long
 * préfixe, qui s'arrête là sous « ^~ », sinon la première expression régulière dans l'ordre du fichier, sinon ce
 * préfixe. Un bloc posé avant celui de api/ change ce choix sans changer le texte que lit le contrôle d'au-dessus.
 */
$blocDe = static function (string $vhost, string $uri): ?string {
    preg_match_all('/^\s*location\s+(=|\^~|~\*?|)\s*("[^"]+"|\S+)\s*\{/m', $vhost, $trouves, PREG_OFFSET_CAPTURE | PREG_SET_ORDER);
    $blocs = [];
    foreach ($trouves as $t) {
        $profondeur = 0;
        $fin        = strlen($vhost) - 1;
        for ($k = strpos($vhost, '{', $t[0][1]); $k < strlen($vhost); $k++) {
            $profondeur += $vhost[$k] === '{' ? 1 : ($vhost[$k] === '}' ? -1 : 0);
            if ($profondeur === 0) {
                $fin = $k;
                break;
            }
        }
        $blocs[] = ['mod' => $t[1][0], 'motif' => trim($t[2][0], '"'), 'corps' => substr($vhost, $t[0][1], $fin - $t[0][1] + 1)];
    }
    foreach ($blocs as $b) {
        if ($b['mod'] === '=' && $b['motif'] === $uri) {
            return $b['corps'];
        }
    }
    $prefixe = null;
    foreach ($blocs as $b) {
        if (($b['mod'] === '' || $b['mod'] === '^~') && str_starts_with($uri, $b['motif'])
            && ($prefixe === null || strlen($b['motif']) > strlen($prefixe['motif']))) {
            $prefixe = $b;
        }
    }
    if ($prefixe !== null && $prefixe['mod'] === '^~') {
        return $prefixe['corps'];
    }
    foreach ($blocs as $b) {
        if (str_starts_with($b['mod'], '~') && preg_match('#' . str_replace('#', '\#', $b['motif']) . '#' . ($b['mod'] === '~*' ? 'i' : ''), $uri) === 1) {
            return $b['corps'];
        }
    }
    return $prefixe['corps'] ?? null;
};
$executes = static fn (string $uri): bool => str_contains((string) $blocDe($vhost, $uri), 'fastcgi_pass');
$hors     = array_values(array_filter(['/api/_bootstrap.php', '/run-router.php', '/tests/sanity_sessions.php', '/x.php', '/storage/blindkey.bin'], $executes));
$executes('/api/login.php') && $hors === []
    ? ok('dans l\'ordre où nginx choisit ses blocs, seule une route de api/ atteint PHP : ni un inclus, ni un banc, ni un autre .php')
    : ko('dans l\'ordre des blocs du vhost, un chemin hors des routes atteint PHP', json_encode($hors));
$promesses = [];
foreach (['coffre.html', 'README.md', 'index.html'] as $page) {
    foreach (['/bout en bout/u', '/\bE2E\b/', '/pas même un administrateur/u', '/end-to-end/i'] as $promesse) {
        if (preg_match($promesse, (string) file_get_contents("{$demo}/{$page}")) === 1) {
            $promesses[] = "{$page} : {$promesse}";
        }
    }
}
$promesses === []
    ? ok('les pages de la démo ne promettent plus un chiffrement de bout en bout : le serveur déchiffre la zone privée pendant la session')
    : ko('une page de la démo promet ce que le mode Lite ne fait pas', implode(', ', $promesses));
require_once $demo . '/api/_adresse.php';
demo_adresse('2001:db8::1') === demo_adresse('2001:db8::2') && demo_adresse('2001:db8::1') !== demo_adresse('2001:db8:0:1::1')
    && demo_adresse('203.0.113.5') === '203.0.113.5'
    ? ok('le quota compte une adresse IPv6 par son /64, une adresse IPv4 entière')
    : ko('le quota compte chaque adresse IPv6 à part', demo_adresse('2001:db8::1') . ' ' . demo_adresse('2001:db8::2'));
demo_adresse('::ffff:203.0.113.5') === '203.0.113.5' && demo_adresse('::ffff:203.0.113.5') !== demo_adresse('::ffff:203.0.113.6')
    ? ok('une adresse IPv4 sous sa forme IPv6 mappée compte pour elle-même, et non pour un /64 que toutes partageraient')
    : ko('les adresses IPv4 mappées partagent un même quota', demo_adresse('::ffff:203.0.113.5'));
preg_match('/only (after|during) a (recovery )?litige/i', (string) file_get_contents($demo . '/README.md')) !== 1
    ? ok('le README de la démo ne dit plus l\'administrateur limité à un litige : sans gardien, il lit seul')
    : ko('le README de la démo promet un administrateur limité à un litige');
[$serveurQuota, $portQuota] = demarrer([]);
oublierQuotas();
$refusees = 0;
for ($i = 0; $i < 6; $i++) {
    $x = appel($portQuota, $NOM, 'register.php', ['userId' => "quota-{$i}", 'password' => 'mot-de-passe-quota', 'memorized' => 'pas une empreinte'], null);
    $refusees += $x['code'] === 400 ? 1 : 0;
}
$valide = appel($portQuota, $NOM, 'register.php', ['userId' => 'quota-ok', 'password' => 'mot-de-passe-quota'], null);
$refusees === 6 && $valide['code'] === 200
    ? ok('six inscriptions refusées après la création de leur base ne consomment rien du quota : la suivante passe')
    : ko('une inscription refusée a consommé le quota', "refusées={$refusees} valide={$valide['code']} " . json_encode($valide['json']));
$pleine = $valide['valeur'];
$codes = [];
for ($i = 1; $i <= 20; $i++) {
    $codes[] = appel($portQuota, $NOM, 'register.php', ['userId' => "compte-{$i}", 'password' => 'mot-de-passe-compte'], $pleine)['code'];
}
array_slice($codes, 0, 19) === array_fill(0, 19, 200) && end($codes) === 429
    ? ok('une base tient vingt comptes : la vingt et unième inscription y est refusée (429)')
    : ko('une base existante grandit sans plafond', json_encode(array_count_values($codes)));
proc_terminate($serveurQuota);
proc_close($serveurQuota);
[$serveur, $port] = demarrer(['DATAGUARD_DB_PATH' => '']);
$sansBase = appel($port, $NOM, 'inspect_db.php', null, null);
proc_terminate($serveur);
proc_close($serveur);
$sansBase['code'] === 500 && str_contains((string) ($sansBase['json']['error'] ?? ''), 'DATAGUARD_DB_PATH')
    ? ok('une instance qui nomme sa clé et son poivre sans sa base : 500 qui nomme DATAGUARD_DB_PATH')
    : ko('une instance sans DATAGUARD_DB_PATH a pris le repli des essais locaux', $sansBase['code'] . ' ' . json_encode($sansBase['json']));
$portRouteur = (static function (): int { $s = stream_socket_server('tcp://127.0.0.1:0'); $p = (int) substr(strrchr(stream_socket_get_name($s, false), ':'), 1); fclose($s); return $p; })();
$routeur = proc_open(
    sprintf('exec php -S 127.0.0.1:%d -t %s %s', $portRouteur, escapeshellarg($demo), escapeshellarg($demo . '/run-router.php')),
    [1 => ['file', '/dev/null', 'w'], 2 => ['file', '/dev/null', 'w']], $tuyaux, null,
    ['DATAGUARD_DB_PATH' => $etat . '/demo.sqlite', 'DATAGUARD_BLINDKEY_PATH' => $etat . '/blindkey.bin', 'DATAGUARD_PEPPER_PATH' => $etat . '/pepper',
     'DATAGUARD_DEMO_HTTP' => '1', 'PATH' => getenv('PATH') ?: '/usr/bin:/bin', 'TMPDIR' => sys_get_temp_dir()]
);
$serveurs[] = $routeur;
for ($i = 0; $i < 50 && !($c = @fsockopen('127.0.0.1', $portRouteur, $e1, $e2, 0.2)); $i++) {
    usleep(100000);
}
// La ligne de requête part telle quelle — un client HTTP normaliserait « // » et « %xx ».
$code = static function (string $chemin) use ($portRouteur): int {
    $s = @fsockopen('127.0.0.1', $portRouteur, $e1, $e2, 5);
    if ($s === false) {
        return 0;
    }
    stream_set_timeout($s, 30);
    fwrite($s, "GET {$chemin} HTTP/1.0\r\nHost: 127.0.0.1\r\n\r\n");
    $ligne = (string) fgets($s);
    fclose($s);
    return preg_match('#^HTTP/\S+ (\d{3})#', $ligne, $m) === 1 ? (int) $m[1] : 0;
};
// Des cibles qui ne font rien si le routeur les laisse passer : un banc servi
// s'exécuterait, et relancerait ses serveurs à chaque requête.
$attendus = [
    '/' => 200, '/index.html' => 200, '/api/inspect_db.php' => 200,
    '/storage/.gitkeep' => 404, '/tests/sanity_mot.js' => 404, '/api/_adresse.php' => 404, '/README.md' => 404,
    '/%73torage/%2Egitkeep' => 404, '//storage/%2Egitkeep' => 404, '/%74ests/sanity_mot.js' => 404, '//tests/sanity_mot.js' => 404,
    '/api/_adresse.ph%70' => 404, '/api/_adresse.php/x' => 404, '/README.m%64' => 404,
];
$vus = [];
foreach (array_keys($attendus) as $chemin) {
    $vus[$chemin] = $code($chemin);
}
proc_terminate($routeur);
proc_close($routeur);
$vus === $attendus
    ? ok('le routeur de run.sh sert les pages et les routes de api/, et refuse storage/, tests/, les inclus de api/ et le reste, encodés ou non')
    : ko('run.sh sert ce que le vhost refuse', json_encode($vus));

// ── Comme avec run.sh, en clair ─────────────────────────────────────────────
echo "\n→ Essais locaux en clair (DATAGUARD_DEMO_HTTP=1)\n";
[$serveur, $port] = demarrer(['DATAGUARD_DEMO_HTTP' => '1']);
$c = appel($port, 'sdg_demo', 'register.php', ['userId' => 'carla', 'password' => 'mot-de-passe-carla'], null);
$c['valeur'] !== null && !str_contains(strtolower((string) $c['ligne']), '; secure')
    ? ok('le cookie s\'appelle sdg_demo et perd Secure')
    : ko('cookie en clair', (string) $c['ligne']);
proc_terminate($serveur);
proc_close($serveur);

effacer($etat);
!file_exists($etat)
    ? ok('le banc ne laisse rien de son dossier temporaire, fichiers cachés compris')
    : ko('le banc laisse son dossier temporaire', implode(', ', array_map('basename', glob($etat . '/{,.}*', GLOB_BRACE) ?: [])));

echo "\n  Sessions de la démo SelfDataGuard — {$passes} passés, {$echecs} échoués\n\n";
exit($echecs === 0 ? 0 : 1);
