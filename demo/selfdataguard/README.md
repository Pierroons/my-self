# SelfDataGuard — Demo

A standalone clickable demo of SelfDataGuard's per-user envelope encryption, with a **split-screen view** that shows the raw encrypted database in real time as you interact with the app.

## Prerequisites

- **PHP 8.1+** with the `sodium`, `pdo`, `pdo_sqlite`, `json`, `mbstring` extensions
- A modern browser (Firefox, Chromium, Safari…), on HTTPS or on `127.0.0.1` as `run.sh` serves it: the page hashes the memorized word with WebCrypto, which browsers give only to a secure context
- Any CPU: encryption is XChaCha20-Poly1305, computed in software by libsodium
- The `openssl` extension, only to read blobs written before 0.4.0 (AES-256-GCM) on a CPU where libsodium does not serve AES

Check with:

```bash
php --version
php -r "var_dump(extension_loaded('sodium'), function_exists('sodium_crypto_aead_xchacha20poly1305_ietf_encrypt'));"
```

Both must report `true`.

## Launch

```bash
cd demo/selfdataguard   # from the repository root
./run.sh
```

Then open **<http://127.0.0.1:8081>** in your browser.

To use a different port: `PORT=9000 ./run.sh`.

`run.sh` serves the demo through a router (`run-router.php`): the root, the pages, scripts and style sheet of the first level, and the routes of `api/`. Anything else — `storage/` (the blind key and the visitors' databases), `api/_bootstrap.php`, `tests/` — gets 404.

### Member area — "Mon coffre" (escrow module)

**<http://127.0.0.1:8081/coffre.html>** is the profile module demonstrating the
**two-zone vault**: a private zone encrypted at rest under the user's secret — a
stolen database yields nothing of it, and the server decrypts it during the session
(Lite mode, below), so a modified server could read it then — and a consented
**recovery-escrow** zone: an administrator reads it through a ceremony its arbiter allows and its log records; under
a keeper, not alone, and the holder sees each read. This demo has no keeper: its administrator can read it alone.

- Open a coffre (a user you registered on the main demo), read the private zone.
- Deposit escrow fields (`contact_secours`, `indice_recup`) — note the explicit
  consent text: an administrator reads them through a ceremony, and in this demo, without a keeper, alone.
- The escrow is sealed to a demo admin recovery key generated on first run
  (`storage/admin-recovery.pub` + `.sealed`, demo passphrase
  `demo-admin-recovery-passphrase-2026`). Recover it from the CLI, on your own
  database — each visitor has one, `storage/sessions/<id>.sqlite`, where `<id>` is the
  value of your demo cookie (`__Host-sdg_demo` in HTTPS, `sdg_demo` with `run.sh`):

  ```bash
  DATAGUARD_DB=storage/sessions/<id>.sqlite \
  DATAGUARD_ADMIN_PUBKEY_FILE=storage/admin-recovery.pub \
  DATAGUARD_ADMIN_SEALED_FILE=storage/admin-recovery.sealed \
  DATAGUARD_AUDIT_LOG=storage/escrow-audit.log \
  DATAGUARD_AUDIT_SECRET="$(openssl rand -hex 32)" \
  DATAGUARD_ARBITER_FILE=arbitre-essai.php \
  DATAGUARD_WITNESS_FILE=temoin-essai.php \
  DATAGUARD_KEEPER_FILE=gardien-essai.php \
  php ../../self-security/selfdataguard/bin/escrow-ceremony.php unlock <user> essai-local contact_secours indice_recup
  ```

  `DATAGUARD_AUDIT_SECRET` signs the escrow audit chain: the floor is **32 characters**
  (`AuditLog::PLANCHER_SECRET`), the same one every other secret in this project is held
  to. This line used to suggest `≥16`, which the code no longer accepts — a floor that
  differs from its neighbours is never caught by a test, because a floor that is too low
  does not fail: it accepts.

  The arbiter, the witness and the keeper belong to whoever runs the ceremony: SelfDataGuard
  ships none of them. Each is a PHP file that returns the object. For a try on your own demo
  base, outside `storage/`, an arbiter that opens the one case you name, and no witness and
  no keeper, each chosen by name — never what a deployment runs:

  ```php
  <?php // arbitre-essai.php
  require __DIR__ . '/../../self-security/selfdataguard/src/autoload.php';
  use Pierroons\SelfDataGuard\Escrow\{EscrowArbiter, Verdict};
  return new class implements EscrowArbiter {
      public function verdict(string $userId, string $caseRef, ?string $archiveId, array $fieldNames): Verdict
      {
          return $caseRef === 'essai-local' ? Verdict::Open : Verdict::Unknown;
      }
  };
  ```

  ```php
  <?php // temoin-essai.php
  require __DIR__ . '/../../self-security/selfdataguard/src/autoload.php';
  return new Pierroons\SelfDataGuard\Escrow\NoHeadWitness();
  ```

  ```php
  <?php // gardien-essai.php
  require __DIR__ . '/../../self-security/selfdataguard/src/autoload.php';
  return new Pierroons\SelfDataGuard\Escrow\NoKeeper();
  ```

  A witness of your own takes each head out of the machine and gives back the last one
  it took: the ceremony refuses a log cut or rewritten since. The ceremony CLI header
  says the rest.

The demo uses PHP's built-in web server, no Apache/nginx required, no `composer install` needed.

## What you can try (left column)

1. **Register** a user with a password (≥12 chars) and an optional memorized recovery word. The word does not leave the page: it sends the word's digest, computed by SelfRecover's `sr-derive.js` (linked, not copied) — HMAC-SHA256 keyed by the word, over the host name, the format version and the account's salt. The library seals the memorized lock on that digest, and refuses the word itself. Add some personal fields (email, phone, address, IBAN). The `email` and `phone` fields are automatically indexed for lookups.

2. **Login & decrypt** — pick "with password" or "with memorized secret". The form's secret label adapts to your choice. On success you'll see the four personal fields decrypted in clear text in the response box.

3. **Find user by indexed field** — proves you can locate a user by their email or phone via blind index without decrypting a single row.

4. **Rotate password** — set a new password while keeping the same encrypted data. Watch the right panel: only `wrap_pwd` changes, the `ciphertext` of each field is untouched.

5. **Delete a user** — removes the vault and cascades to all encrypted fields. Observe the right panel emptying.

## What the right column shows

The **Backend — raw DB view** auto-refreshes after every action and shows exactly what is stored on disk:

- Vaults table: `user_id`, base64 of `user_salt`, base64 of `wrap_pwd`, base64 of `wrap_recov`, timestamps
- Fields table: `user_id`, `field_name`, base64 `ciphertext`, base64 `blind_index`, timestamp

The proof: type your email in the register form, watch it disappear into a base64 blob on the right. **No combination of plaintext field values you entered will ever appear in this panel.**

## Reset the demo

Each visitor gets their own database, named after their demo cookie: nobody sees, searches
or opens another visitor's vaults. A database is created by a valid registration only, and erased
about 30 minutes after its visitor's last action — by the first request from any visitor, and on the
public instance by a five-minute timer (`deploy/selfdataguard/demo-sessions-purge.timer`). At most
1 000 live databases, and 5 per address every 30 minutes; past that, a registration gets 503 or 429.
Without a database, an action on a vault gets 404 and a message to register first.

```bash
rm -rf storage/sessions storage/blindkey.bin   # from demo/selfdataguard/
```

Reload the page: your next registration starts a clean database, under a fresh server-side blind key. The blind key is auto-generated on first run and stored in `demo/selfdataguard/storage/blindkey.bin` (mode 0600), gitignored. **In production**, this key would live in a secret manager / Vault / HSM, not on disk next to the DB.

The pepper of a local run lives in the system temporary directory (`selfdataguard-demo-pepper-…`): the library refuses a pepper file under the root the server serves. It outlives a reset, which does no harm — no database outlives it. The public instance names its three paths in its vhost (`deploy/selfdataguard/README.md`).

## What this demo doesn't do (production gaps)

- **No session management**: each request reaches the server with the full credentials (the demo cookie only picks the visitor's database). A real app would use a short-lived session token + memory-only master key. The demo is intentionally simple to make the cryptography obvious.
- **The memorized word's salt is derived from the identifier** (`mot.js`). SelfRecover draws it at registration and keeps it with the account; the demo has no SelfRecover account to keep it. The salt still differs from one account to the next, but it is known before the account exists.
- **No password policy enforcement** beyond ≥12 chars. Production deployments must add HaveIBeenPwned checks, common-password blocklists, and zxcvbn entropy on the memorized secret (whitepaper §7).
- **No throttle in the code**: the demo gives the library `NoThrottle`, which says there is none. The public instance throttles its PHP in nginx (20 requests a minute per address); `run.sh` does not. A deployment gives the façade a `Throttle` of its own, keyed on the account and on the address.
- **No TLS**: the demo runs on plain HTTP localhost. Production REQUIRES HTTPS with HSTS strict.
- **No admin operational key**: only Lite mode is wired (master key in memory during session only). Hybrid mode (admin can read operational fields offline) is whitepaper §4.2 and is still not wired: `wrapAdmin` stays null, and a sanity check fails if it ever stops being null. The escrow compartment shipped in v0.2.0 solves the recovery case with a dedicated key instead.
- **No 2FA**: the demo only authenticates via password OR memorized secret. Production would layer SelfRecover on top for multi-factor account recovery.

## Browser screenshot reference

```
┌──────────────────────────────────────────────────────────────────────────────┐
│  SelfDataGuard — Dump my database — and you get encrypted noise              │
│  GitHub · Whitepaper EN · Whitepaper FR · AGPL-3.0                           │
├──────────────────────────────────────────────────────────────────────────────┤
│ How this demo works (full-width explainer)                                   │
├─────────────────────────────────────┬────────────────────────────────────────┤
│ FRONTEND — what the user does       │ 🔍 BACKEND — raw DB view (auto)        │
│                                     │                                        │
│ 1. Register                         │   vaults: [                            │
│   userId: alice                     │     {user_id: "alice",                 │
│   password: ••••••••••••            │      user_salt: "yp5xT...",            │
│   memorized: ••••••••••             │      wrap_pwd:  "ws4ZQrXze...",        │
│   email/phone/address/iban: ...     │      wrap_recov:"a7dHKp9...",          │
│                                     │      created_at: ...}                  │
│ 2. Login & decrypt                  │   ]                                    │
│   userId: alice                     │   fields: [                            │
│   method: password / memorized      │     {field_name: "email",              │
│   secret: ••••••••••••              │      ciphertext: "Xz9K3qT/Ws…",        │
│                                     │      blind_index: "ijbKGD4Q…"}         │
│ 3. Find by indexed field            │     {field_name: "phone", …},          │
│ 4. Rotate password                  │     {field_name: "iban",  …},          │
│ 5. Delete user                      │     …                                  │
│                                     │   ]                                    │
└─────────────────────────────────────┴────────────────────────────────────────┘
```

## Troubleshooting

- **"Authentication failed"** on login: check that you typed exactly the same password as registration (case + spaces matter), and that the "Login method" matches what you set (don't try memorized recovery if you didn't configure a memorized secret).
- **Permission denied on `demo/selfdataguard/storage/`**: the directory must be writable by the user running PHP. `chmod +rw demo/selfdataguard/storage` should fix it.
- **Port already in use**: another process is on 8081. `PORT=9000 ./run.sh` to switch ports.
- **The right panel says `"vaults": [], "dbSize": 24576`**: that's normal, the empty SQLite still allocates 24 KB for its internal page structure. Register a user and it will fill up.

## Want to adapt this to your own app?

Look at `api/_bootstrap.php` for the minimal wiring, then `api/register.php` and `api/login.php` for the typical request handling. Swap `SqliteAdapter` for your own `StorageInterface` implementation if you target MariaDB or Postgres.
