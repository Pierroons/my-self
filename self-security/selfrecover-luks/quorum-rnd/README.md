# quorum-rnd — déverrouillage par quorum (R&D, non activé)

Piste de recherche : déverrouillage **automatique** des volumes par **consensus de témoins**
réseau (parts distribuées / Shamir), **sans saisie** de passphrase.

⚠️ **Non activé** dans SelfRecover-LUKS, qui repose sur keyscript Argon2id +
keyfile (voir [`../INSTALL.md`](../INSTALL.md) et le [whitepaper](../docs/SelfRecover-LUKS_Whitepaper.md), § travaux futurs).
Ces fichiers sont conservés ici comme base de travaux futurs.

| Fichier | Rôle |
|---------|------|
| `keyguard-luks-unlock.py` | déverrouillage quorum réseau + fallback SelfRecover (boot-safe) |
| `add-slot-via-quorum.sh` | ajoute un slot autorisé par la clé maître reconstituée via quorum |
| `keyguard.conf.example` | exemple de configuration (témoins, chemins, device) |
| `test-luks-selfrecover.sh` | PoC dérivation + slot sur image jetable |
| `test-phase2-image.sh` | valide les deux voies (quorum + SelfRecover) sur image jetable |

Le banc [`../tests/test_quorum_rnd.sh`](../tests/test_quorum_rnd.sh) éprouve `add-slot-via-quorum.sh`
et l'import de `keyguard-luks-unlock.py` sans root ni volume réel.

## Limites

- **Pas de seuil k-sur-n.** `get_key_via_quorum()` interroge chaque témoin de `WITNESSES` et combine
  toutes les parts : un seul témoin injoignable fait tomber la voie quorum, et c'est le repli
  SelfRecover qui ouvre. Le partage de Shamir permettrait un seuil ; ce code ne l'emploie pas.
- **`keyguard.conf` est lu tel quel.** Il est cherché dans le dossier du script (et non dans
  `KEYGUARD_DIR`), ses valeurs sont prises brutes (ni guillemets ni commentaire de fin de ligne), son
  propriétaire et ses droits ne sont pas contrôlés, et une variable d'environnement du même nom
  l'emporte. Qui peut l'écrire choisit les témoins interrogés et le volume ouvert.
- **Le repli SelfRecover dérive en brut.** Quand le quorum tombe, `keyguard-luks-unlock.py` passe à
  `cryptsetup` les 32 octets bruts de la dérivation, alors que `setup-add-selfrecover-slot.sh` enrôle
  la clé hexadécimale : ce repli n'ouvre aucun slot posé par le module.

*MySelf / Self-Security — AGPL-3.0-or-later.*
