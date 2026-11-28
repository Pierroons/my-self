<?php

declare(strict_types=1);

/**
 * pepper — le poivre de SelfDataGuard : un secret hors de la base, que chaque serrure
 * poivrée prend en plus du secret de l'utilisateur.
 *
 * Usage :
 *   php bin/pepper.php new <fichier>
 *   php bin/pepper.php adopt <fichier>
 *   php bin/pepper.php status <fichier>
 *   php bin/pepper.php unlayer <fichier>
 *   php bin/pepper.php replace <fichier> --perdu <témoin>
 *
 * new  tire 32 octets (random_bytes) et les écrit en « myself-pepper/v1: » suivi de 64 hex,
 *      en mode 0600, dans un fichier qui n'existe pas : il n'en écrase jamais un. Le fichier
 *      vit hors de la racine que le serveur web sert, et s'en garde une copie hors du
 *      serveur : sa perte ferme tout coffre qui n'a pas de passphrase.
 *
 * adopt    la passe de l'exploitant, à la montée depuis 0.9.x : une couche sous le poivre sur
 *          chaque serrure du mot de passe et du mot mémorisé, coffres vivants et archives, sans
 *          aucun secret d'utilisateur, puis le témoin du poivre inscrit. À lancer avant qu'une
 *          façade 0.10.0 serve la base, et pendant que rien d'autre n'y écrit. Relancée, elle
 *          ne pose que ce qui reste nu. Un coffre gelé est sauté et nommé : la relancer après
 *          la clôture. Une ligne illisible est nommée, et la passe continue. Ce qu'elle laisse
 *          (gelé, refusé, illisible) retient la fin de montée : la première façade sous
 *          PepperForms::LayeredOnly l'inscrit une fois son poivre contrôlé et plus rien laissé.
 *          Dès lors, une serrure nue est une ligne remise d'une copie, nommée et jamais couchée.
 *          DATAGUARD_PEPPER_FORMS=layered-only, la valeur que l'exploitant donne à ses façades,
 *          le déclare aussi à la passe : la garde tient même si le réglage a été retiré de la base.
 * status   le compte des formes, sans rien écrire dans les coffres : la fin de montée
 *          (PepperForms::LayeredOnly) se déclare quand plus rien n'est nu. Une serrure perdue
 *          — une couche d'un poivre déclaré perdu — se compte à part : elle attend son titulaire.
 * unlayer  la passe inverse, pour un retour à 0.9.x avant la fin de montée — refusée après
 *          elle : chaque couche retirée, et la fin de montée retenue jusqu'à la passe suivante. Une serrure native n'en a pas sous elle : son coffre est nommé, et reste.
 *          Un coffre gelé est sauté et nommé : la relancer après la clôture ; jusque-là, la
 *          0.9.x ne l'ouvre pas. Tant qu'elle n'a pas tourné, la 0.9.x n'ouvre aucune serrure
 *          couverte : l'hôte ferme sa route de récupération tant qu'il sert la 0.9.x.
 * replace  le poivre perdu remplacé par <fichier>, tiré par new. La base inscrit le nouveau,
 *          et garde, daté, le témoin de l'ancien, nommé par --perdu : celui que la base a
 *          inscrit, qu'une façade donnée d'un autre poivre affiche, ou, sur une base dont la passe
 *          a été coupée avant d'inscrire son poivre, celui de la passe, que nomme son refus.
 *          Aucune ligne n'est réécrite : chaque serrure de l'ancien poivre reste fermée, et son
 *          titulaire rouvre par sa passphrase, qui re-scelle le mot de passe sous le nouveau. Un coffre sans
 *          passphrase reste fermé. Un poivre déclaré perdu ne s'inscrit plus jamais. Coupée,
 *          elle se relance avec les mêmes arguments. Elle répond à une perte, pas à une fuite :
 *          aucune ligne n'étant réécrite, qui tient l'ancien poivre pèle encore ses couches sur
 *          toute copie de la base qui les porte.
 *
 * adopt, status, unlayer et replace lisent DATAGUARD_DB (le fichier SQLite) et
 * DATAGUARD_BLINDKEY_PATH (la clé d'index que la base a inscrite) ; <fichier> est le poivre.
 * Elles valident aussi DATAGUARD_PEPPER_FORMS : layered-only, accept-bare, ou rien (sinon
 * sortie 3) ; adopt seule s'en sert.
 *
 * Sorties : 0 fait (status : plus rien de nu) · 2 refusé, ou ce qui reste à reprendre (status : des
 * serrures nues ; une ligne nommée) · 3 usage, configuration, base illisible, ou fichier impossible à écrire.
 */

require __DIR__ . '/../src/autoload.php';

// Ce que rien plus bas n'attrape sort en 3 avec son message ; une erreur fatale de PHP, qu'aucun
// gestionnaire ne voit, sort en 255.
set_exception_handler(static function (Throwable $e): never {
    fwrite(STDERR, '⛔ ' . get_class($e) . " : {$e->getMessage()}\n");
    exit(3);
});

use Pierroons\SelfDataGuard\Pepper\LocalPepperFile;
use Pierroons\SelfDataGuard\Pepper\Pepper;
use Pierroons\SelfDataGuard\Pepper\PepperFileException;
use Pierroons\SelfDataGuard\SelfDataGuard;
use Pierroons\SelfDataGuard\Storage\SqliteAdapter;

$cmd  = $argv[1] ?? '';
$file = $argv[2] ?? '';
$lost = $cmd === 'replace' && ($argv[3] ?? '') === '--perdu' ? (string) ($argv[4] ?? '') : '';
if (!in_array($cmd, ['new', 'adopt', 'status', 'unlayer', 'replace'], true) || $file === '' || ($cmd === 'replace' && $lost === '')) {
    fwrite(STDERR, "Usage : php bin/pepper.php new|adopt|status|unlayer <fichier>\n"
        . "        php bin/pepper.php replace <fichier> --perdu <témoin>\n");
    exit(3);
}
if ($cmd !== 'new') {
    $db  = (string) getenv('DATAGUARD_DB');
    $key = (string) getenv('DATAGUARD_BLINDKEY_PATH');
    if ($db === '' || !is_file($db) || $key === '' || !is_file($key)) {
        fwrite(STDERR, "⛔ DATAGUARD_DB et DATAGUARD_BLINDKEY_PATH désignent la base et la clé d'index qu'elle a inscrite\n");
        exit(3);
    }
    $formes = (string) getenv('DATAGUARD_PEPPER_FORMS');
    if (!in_array($formes, ['', 'accept-bare', 'layered-only'], true)) {
        fwrite(STDERR, "⛔ DATAGUARD_PEPPER_FORMS vaut layered-only, accept-bare, ou rien : « {$formes} »\n");
        exit(3);
    }
    try {
        $pepper = new LocalPepperFile($file, '');
        $store  = new SqliteAdapter('sqlite:' . $db);
        $blind  = (string) file_get_contents($key);
        if ($cmd === 'replace') {
            $r = SelfDataGuard::replaceLostPepper($store, $blind, $pepper, $lost);
            echo "🧂 poivre remplacé : témoin {$r['check']}. Le poivre {$r['lost']} est inscrit comme perdu.\n";
            echo "   Chaque serrure du mot de passe et du mot mémorisé qu'il couvrait reste fermée : son titulaire\n";
            echo "   rouvre par sa passphrase, qui re-scelle le mot de passe sous le nouveau poivre. Copiez le\n";
            echo "   nouveau fichier hors du serveur.\n";
            exit(0);
        }
        $r      = match ($cmd) {
            'adopt'   => SelfDataGuard::adoptPepper($store, $blind, $pepper, declaredOver: $formes === 'layered-only'),
            'status'  => SelfDataGuard::pepperStatus($store, $blind, $pepper),
            'unlayer' => SelfDataGuard::unlayPepper($store, $blind, $pepper),
        };
        $perdus = SelfDataGuard::lostPeppers($store);
    } catch (PepperFileException $e) {
        fwrite(STDERR, "⛔ poivre refusé ({$e->reason}) : {$e->getMessage()}\n");
        exit(3);
    } catch (InvalidArgumentException $e) {
        fwrite(STDERR, "⛔ {$e->getMessage()}\n");
        exit(2);
    }
    if ($cmd === 'status') {
        echo "native {$r['native']} · couche {$r['layer']} · nue {$r['bare']} · perdue {$r['lost']} · illisible {$r['unreadable']}\n";
        foreach ($r['unsealed'] as $u) {
            echo "⚠️ sceau absent ou faux, non compté : {$u}\n";
        }
        foreach ($r['unread'] as $u) {
            echo "⚠️ ligne illisible, non comptée : {$u}\n";
        }
        if ($r['over'] !== null) {
            echo $r['bare'] > 0
                ? "⚠️ fin de montée inscrite le {$r['over']} : une serrure nue est une ligne remise d'une copie, qu'adopt ne couche plus\n"
                : "ℹ️ fin de montée inscrite le {$r['over']}\n";
        }
        foreach ($perdus as $p) {
            echo "ℹ️ poivre déclaré perdu le {$p['at']} : témoin {$p['check']}\n";
        }
        exit($r['bare'] === 0 && $r['unreadable'] === 0 && $r['unsealed'] === [] && $r['unread'] === [] ? 0 : 2);
    }
    echo ($cmd === 'adopt' ? '🧂 couches posées' : '↩️ couches retirées') . " : {$r['vaults']} coffre(s) vivant(s), {$r['archives']} archive(s)\n";
    foreach ($r['frozen'] as $u) {
        echo "⏳ gelé, non touché — à relancer après la clôture : {$u}\n";
    }
    foreach ($r['refused'] as $u) {
        echo "⚠️ non touché : {$u}\n";
    }
    foreach ($r['unread'] as $u) {
        echo "⚠️ ligne illisible, non touchée : {$u}\n";
    }
    foreach ($r['lost'] as $u) {
        echo "ℹ️ serrure d'un poivre perdu, laissée — son titulaire rouvre par sa passphrase : {$u}\n";
    }
    exit($r['frozen'] === [] && $r['refused'] === [] && $r['unread'] === [] ? 0 : 2);
}
if (file_exists($file) || is_link($file)) {
    fwrite(STDERR, "⛔ {$file} existe : un poivre ne s'écrase jamais. Le remplacer fermerait chaque serrure qu'il couvre.\n");
    exit(2);
}
$old = umask(0o077);
$handle = @fopen($file, 'x');
umask($old);
if ($handle === false) {
    fwrite(STDERR, "⛔ impossible de créer {$file} : le dossier existe-t-il, et ce processus peut-il y écrire ?\n");
    exit(3);
}
$pepper = random_bytes(32);
$contents = Pepper::TAG . ':' . bin2hex($pepper) . "\n";
sodium_memzero($pepper);
$written = fwrite($handle, $contents) === strlen($contents) && fflush($handle) && @fsync($handle);
fclose($handle);
if (!$written || !chmod($file, 0o600)) {
    @unlink($file);
    fwrite(STDERR, "⛔ l'écriture de {$file} a échoué : rien n'est laissé\n");
    exit(3);
}
$check = Pepper::check(new LocalPepperFile($file, ''));
echo "✅ poivre écrit : {$file} (0600), témoin {$check}\n";
echo "   Copiez-le hors du serveur : sa perte ferme tout coffre qui n'a pas de passphrase.\n";
exit(0);
