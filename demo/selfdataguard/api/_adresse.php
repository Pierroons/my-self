<?php

declare(strict_types=1);

/**
 * L'adresse qui compte au quota des bases de la démo : une adresse IPv4 entière,
 * le /64 d'une adresse IPv6 — un hôte en tient un, et y prend autant d'adresses
 * qu'il veut. Sans état : le banc l'éprouve sans serveur.
 */
function demo_adresse(string $adresse): string
{
    $octets = @inet_pton($adresse);
    // Une adresse IPv4 qu'un frontal à double pile présente mappée (::ffff:a.b.c.d) compte pour elle-même.
    if ($octets !== false && strlen($octets) === 16 && str_starts_with($octets, str_repeat("\0", 10) . "\xff\xff")) {
        return (string) inet_ntop(substr($octets, 12));
    }
    return $octets !== false && strlen($octets) === 16 ? bin2hex(substr($octets, 0, 8)) . '::/64' : $adresse;
}
