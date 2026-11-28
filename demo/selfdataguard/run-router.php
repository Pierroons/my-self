<?php

declare(strict_types=1);

/**
 * Le routeur de `run.sh` : `php -S` sert tout le dossier, et rendrait la clé
 * d'index (`storage/blindkey.bin`), les bases des visiteurs et les bancs. Il ne
 * sert ici que ce que le vhost de l'instance sert — la racine, les pages, les
 * scripts et la feuille de style du premier niveau, et les routes de `api/` —,
 * et refuse le reste. Il juge le chemin décodé, comme `php -S` le sert : un
 * chemin de la liste n'a ni « // », ni « .. », ni octet nul, ni suite après le
 * fichier, que la normalisation du serveur pourrait déplacer.
 */

$chemin = rawurldecode((string) strtok((string) ($_SERVER['REQUEST_URI'] ?? '/'), '?'));
$pages  = array_map(static fn (string $f): string => '/' . basename($f), glob(__DIR__ . '/*.{html,js,css}', GLOB_BRACE) ?: []);
if ($chemin === '/' || in_array($chemin, $pages, true)
    || preg_match('#\A/api/(change_password|coffre_open|delete|escrow_set|find_user|inspect_db|login|register)\.php\z#', $chemin) === 1) {
    return false;
}
http_response_code(404);
return true;
