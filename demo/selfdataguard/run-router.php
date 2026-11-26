<?php

declare(strict_types=1);

/**
 * Le routeur de `run.sh` : `php -S` sert tout le dossier, et rendrait la clé
 * d'index (`storage/blindkey.bin`), les bases des visiteurs et les bancs. Il ne
 * sert ici que ce que le vhost de l'instance sert — les pages, et les routes de
 * `api/` —, et refuse le reste.
 */

$chemin = (string) parse_url((string) ($_SERVER['REQUEST_URI'] ?? '/'), PHP_URL_PATH);
if (preg_match('#^/api/(change_password|coffre_open|delete|escrow_set|find_user|inspect_db|login|register)\.php$#', $chemin) === 1) {
    return false;
}
if (preg_match('#^/(storage|tests)/|\.php$|/\.|\.(md|sh|ya?ml|toml|lock|sql|ini|bak|example|sample)$#', $chemin) === 1) {
    http_response_code(404);
    return true;
}
return false;
