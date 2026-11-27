<?php

declare(strict_types=1);

/**
 * pepper-conformance — les devoirs de PepperSource, joués contre la source de poivre d'un hôte.
 *
 * Usage : php bin/pepper-conformance.php <source.php>
 *
 * <source.php> charge son autoloader et RENVOIE une fabrique :
 *
 *   return fn (string $poivre, bool $panne): PepperSource => …;
 *
 * Chaque appel rend la source de l'hôte qui tient $poivre — les 32 octets d'un vecteur de
 * src/Pepper/vecteurs-poivre.json, jamais un poivre qui sert —, ou, quand $panne, une source qui ne
 * le joint pas : elle lève PepperUnavailableException à mac(), ou refuse de se construire. Les
 * vecteurs se rejouent usage par usage : une source juste sous un usage et fausse sous un autre
 * — un cache rangé sans l'usage — est nommée par l'usage qu'elle manque. Une source distante se
 * joue contre une machine de test qui tient le poivre du vecteur, jamais contre celle qui sert.
 *
 * Sorties : 0 conforme · 1 au moins un cas en échec · 3 fichier qui ne rend pas une fabrique, ou
 * fabrique qui ne rend pas une PepperSource.
 */

require __DIR__ . '/../src/autoload.php';

// Un fichier qui lève en se chargeant, ou ce que rien plus bas n'attrape, sort en 3 avec son
// message — jamais en 255, qu'aucune ligne du tableau des sorties ne nomme.
set_exception_handler(static function (Throwable $e): never {
    fwrite(STDERR, '⛔ ' . get_class($e) . " : {$e->getMessage()}\n");
    exit(3);
});

use Pierroons\SelfDataGuard\Pepper\PepperConformance;

$file = $argv[1] ?? '';
$make = $file !== '' && is_file($file) ? require $file : null;
if (!is_callable($make)) {
    fwrite(STDERR, "Usage : php bin/pepper-conformance.php <source.php> — le fichier doit renvoyer une fabrique fn (string \$poivre, bool \$panne): PepperSource\n");
    exit(3);
}
try {
    $results = PepperConformance::run($make);
} catch (InvalidArgumentException $e) {
    fwrite(STDERR, "La fabrique ne rend pas une PepperSource : {$e->getMessage()}\n");
    exit(3);
} catch (Throwable $e) {
    fwrite(STDERR, '⛔ ' . get_class($e) . " : {$e->getMessage()}\n");
    exit(3);
}
$failed = 0;
foreach ($results as $result) {
    echo $result['outcome'] === 'pass' ? '✅' : '❌', " {$result['case']}", $result['detail'] === '' ? '' : " — {$result['detail']}", "\n";
    $failed += $result['outcome'] === 'pass' ? 0 : 1;
}
echo $failed === 0 ? "\nConforme.\n" : "\nNon conforme : {$failed} cas ne passent pas.\n";
exit($failed === 0 ? 0 : 1);
