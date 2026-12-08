# SelfJustice — Admin Watch

Endpoint privé de surveillance des accès `justice.my-self.fr`. Lecture seule, rendu HTML sobre, 24 h rolling window.

## Installation

Le code (`admin/watch.php`) est posé avec l'arbre, comme le reste du module. Trois gestes restent propres à l'instance.

### 1. Le répertoire d'état

```bash
sudo install -d -o www-data -g www-data -m 775 /var/lib/selfjustice/admin
```

### 2. Le jeton

Écrit par `www-data` lui-même, en `0600` dès sa création :

```bash
sudo -u www-data sh -c 'umask 077; openssl rand -hex 16 > /var/lib/selfjustice/admin/token.txt'
echo "https://justice.my-self.fr/w-$(sudo cat /var/lib/selfjustice/admin/token.txt)/"
```

L'adresse se garde dans un gestionnaire de mots de passe.

### 3. Le bloc nginx

Il vit dans le gabarit du vhost, `deploy/selfjustice/nginx.conf` : la zone `selfjustice_admin` et le bloc « Panneau de veille ». Le routage passe par `fastcgi.conf` et un `SCRIPT_FILENAME` absolu, pas par `snippets/fastcgi-php.conf` : son `try_files` cherche un fichier `/w-<jeton>/`, qui n'existe pas, et rend 404 avant d'atteindre PHP.

### 4. Alimenter les logs (cron)

PHP-FPM a `open_basedir` qui ne couvre pas `/var/log/nginx/`. Le script `self-right/selfjustice/tools/admin_feed.sh` recopie le journal dans `/var/lib/selfjustice/admin/`, sans les lignes qui portent le jeton. Une ligne dans `/etc/cron.d/`, et laquelle dépend de qui peut lire le journal.

Les journaux de nginx sont en `0640`, groupe `adm`. Tant que le compte de PHP-FPM appartient à ce groupe, il lit le journal lui-même :

```
*/2 * * * * www-data /opt/selfjustice/bin/admin_feed.sh
```

Un compte propre à un site n'est en général pas dans `adm` : `id -nG <compte de PHP-FPM>` le dit. S'il n'y est pas, le script rendrait `1` toutes les deux minutes sans jamais toucher la copie, et c'est la seconde forme :

```
*/2 * * * * root SELFJUSTICE_ADMIN_USER=<compte de PHP-FPM> /opt/selfjustice/bin/admin_feed.sh
```

Ce qui est interdit n'est pas root, c'est une écriture **privilégiée** dans un répertoire que PHP peut modifier : root y suivrait un lien symbolique posé à la place d'une copie et écrirait le journal dans n'importe quel fichier de la machine. Sous la seconde forme, root ne fait que lire le journal ; tout ce qui touche au répertoire des copies passe par `runuser` sous le compte nommé, nettoyage du temporaire compris. Sans ce nom, le script refuse de démarrer.

⚠️ **Le compte de lancement décide aussi du propriétaire des copies.** Cette ligne et le propriétaire de `/var/lib/selfjustice/admin/` se posent donc dans le même geste, et le §1 pose ce répertoire à `www-data` :

```
sudo chown <compte de PHP-FPM>:<compte de PHP-FPM> /var/lib/selfjustice/admin
sudo chmod 750 /var/lib/selfjustice/admin
```

Les deux oublis ne donnent pas la même panne. Le `chown` sans la ligne de cron : les copies continuent de naître à l'ancien compte, et celui du panneau ne les lit plus. La ligne sans le `chown` : le script ne peut pas écrire dans le répertoire et rend `2` toutes les deux minutes, la copie en place ne bougeant plus.

Les codes rendus distinguent les pannes :

| code | ce qu'il dit |
|---|---|
| `0` | au moins une copie est posée et à jour — une source absente est nominale, le journal tourné n'existant pas avant la première rotation |
| `1` | une source est là mais inutilisable : illisible, lien symbolique, ou pas un fichier régulier |
| `2` | rien d'utilisable : aucune copie posée — sources toutes indisponibles, ou écriture refusée |
| `3` | configuration refusée, le travail n'a pas commencé : sous root sans compte nommé, compte inexistant, compte d'uid 0, `runuser` absent |

Le compte nommé doit être non privilégié : `runuser -u root` écrirait en root dans le répertoire que PHP modifie, soit ce que ce nom est là pour empêcher. Le script refuse donc un uid 0.

Le `1` et le `2` reprennent le sens que `self-right/selfjustice/tools/lib_journal.sh` donne aux siens — une source présente et illisible, puis rien de lisible du tout. Le `2` couvre ici une panne d'écriture en plus, que cette bibliothèque ne connaît pas puisqu'elle n'écrit rien.

Le dashboard est à jour dans un délai max de 2 minutes.

## Sécurité

- Token stocké en `0600` chez `www-data` — seul PHP-FPM peut le lire.
- `hash_equals()` pour la comparaison (timing-attack safe).
- Rate limit 10 req/min, burst 5 — une attaque brute force sur le token (2^128 valeurs) est irréaliste.
- Les requêtes vers `/w-…` n'entrent pas dans le journal d'accès (`access_log off`), et les copies que lit le panneau, en `0640`, n'en gardent aucune ligne. CrowdSec, qui lit ce journal, ne voit donc pas les essais de jeton : la limitation de débit est leur seule borne.
- Page servie avec `X-Robots-Tag: noindex, nofollow` et `Cache-Control: no-store` — rien n'est indexé ni cachée.
- Zéro log métier côté serveur : le dashboard est calculé à la volée à chaque requête, pas stocké.

## Utilisation

Ouvrir l'URL `https://justice.my-self.fr/w-<TOKEN>/` dans un navigateur.

Le dashboard affiche sur une fenêtre glissante de 24 h :
- KPI : total requêtes, IPs uniques, UA uniques, 4xx, 5xx, tentatives d'intrusion
- Top 15 IPs, User-Agents, endpoints consultés
- IA détectées (Claude-User, ChatGPT, Perplexity, crawlers, etc.)
- 20 tentatives d'intrusion récentes (scans de paths sensibles)
- 20 erreurs 5xx récentes

Rafraîchi à chaque chargement de la page.

## Révocation / rotation du token

Relancer les deux commandes du § 2. L'ancien jeton est invalidé immédiatement : 404 à la requête suivante.
