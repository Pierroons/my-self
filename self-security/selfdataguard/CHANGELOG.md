# Changelog

All notable changes to SelfDataGuard are documented in this file.
The format follows [Keep a Changelog](https://keepachangelog.com/en/1.1.0/) and this project adheres to [Semantic Versioning](https://semver.org/spec/v2.0.0.html).

## [v0.11.0] — 2026-12-09

A minor release. The audit log lists the entries after a head (`entriesSince()`), for a witness that pushes what its
peers do not hold yet. A rotating log puts its writers ahead of its readers. An entry is listed with the fields its
signature covers, and an anchor has one spelling. An integration whose witness passes its conformance suite changes no
code.

### Added

- **`AuditLog::entriesSince(string $anchor)`**: the entries after a head `seq:hmac`, oldest first, opening and
  quarantine entries included, as `readAll()` lists them; empty when the anchor is the head. The anchor is judged by the
  code that judges the anchor of `append()`: `AuditAnchorException` when the log no longer holds it (`found`:
  `truncated` — cut before it, or its archive removed — or `rewritten`); `AuditLogBrokenException` when the current file
  is broken mid-chain, an incident, told before any anchor; `RuntimeException` when a file cannot be read, and nothing is
  established. A bare `seq` is refused: it would not see a rewrite. A tail of lines without the shape of an entry is not
  listed; the next `append()` quarantines it, and the quarantine entry is listed then.
  - **What it reads**: the current file, then the archives back to the one that holds the anchor, no older one. Measured
    on 9 December 2026 by two independent reviews, on prototypes of this form (Intel i7-11700, PHP 8.4 on the command line, lines of 341 and 354
    bytes, the anchor 10 entries behind the head): with `rotateAfter` 1 000, 2.7 to 3.1 ms and 2 MB, at 10 000 entries as
    at 50 000; without rotation, as much as `readAll()` — 156 to 192 ms and 100 MB at 50 000 —, which every `append()`
    already pays. A reader behind pays for its lag: about 3 ms and 1.7 MB per thousand entries. Measured again on the code
    shipped, on a slower machine: 3.2 ms and 1.8 MB with rotation, 175 to 188 ms and 91 MB without.
- **A gate for the writers of a rotating log**: `<path>.gate`, next to `<path>.lock`, created once, under the log's
  `mode`. A writer takes it before the lock and keeps it until its line is written; a reader crosses it on its way to the
  shared lock. Measured without it, four readers taking turns on the lock held an `append()` back for the whole window
  of 9.5 s, and `max_execution_time` does not end that wait, as it counts processor time; with it, 30 writes out of 30
  went through behind 16 readers.

### Changed

- **An entry is listed with the five fields its signature covers** (`seq`, `ts`, `event`, `prev`, `hmac`), by `readAll()`
  as by `entriesSince()`: a key added to a line outside its signature no longer comes back with the entry.
- **An anchor has one spelling**: no leading zero, no end of line after it. `verify()`, `append()` and `entriesSince()`
  refuse `0007:<hmac>` and `7:<hmac>\n`, which 0.10.0 took. The log never writes a head so, and a witness that passes
  `bin/witness-conformance.php` gives it back as the log wrote it.

### Upgrading from 0.10.x

- No code changes for an integration whose witness passes `bin/witness-conformance.php`, which already requires the head
  exactly as the log gave it. A witness whose `lastHead()` returns the head with an end of line now has every ceremony
  refused as `witness-failed`.
- A rotating log gains `<path>.gate`, created by its first writer after the upgrade, under that writer's account and the
  log's `mode`: keep it where its `.lock` is, outside any directory a web server serves. An anchor
  stored with a leading zero or an end of line is refused: store it as the log prints it.
- A writer that cannot create or open the `.gate` appends nothing until it can: the act is written nowhere. A log
  directory the writer cannot write to is refused at once, where 0.10.0 still wrote until the next rotation.
- Upgrade every process that reads or writes a rotating log together: readers of 0.10.0 take no gate, and keep a writer
  of 0.11.0 waiting as before — and, behind it, the readers of 0.11.0.

### Limits, declared

- `entriesSince()` bounds what it reads only on a log that rotates. On one that does not, reading and writing cost the
  whole file, and running out of `memory_limit` is a fatal error that `catch (\Throwable)` does not catch.
- Every writer of one log is given the same `rotateAfter`. Measured, a writer with it and a writer without break the
  chain, and nothing is appended after: switching a log to rotation stops every writer first.
- A writer of 0.10.0 does not take the gate.
- A reader that cannot open the `.lock` reads without it, and a rotation under way can make it answer "unreadable"; one
  that cannot open the `.gate` crosses no gate, and readers that take turns on the lock that way keep a writer waiting
  again. A writer that cannot open the `.gate`, as one that cannot open the `.lock`, appends nothing. Give the log the
  `mode` its readers and writers need.
- Whoever can open the `.gate` can hold it, and holding it exclusively stops every write and every read of the log, for
  as long as it is held — the power that opening the `.lock` already gave in 0.10.0. A remote caller that only triggers
  reads cannot hold it.
- A reader that arrives while a writer waits for the reads under way waits for the longest of them, then for the write.
- A crash at the instant of a rotation can take the first entry of the new file with it (a limit of 0.10.0). A witness
  that holds a head in that entry reads `truncated`, then `rewritten` once the next `append()` writes that `seq` again.
- With several peers, keep every archive from the one that holds the lowest head: a head that was the last entry of a
  removed archive reads `truncated`.

### Tests

- `sanity_audit.php`, 70 → 87 cases:
  - `entriesSince()` against `verify()`, which shares no code with the verdict of `append()`, for every head of a
    rotating log with a quarantine, a rotation cut short and an archive removed, and for every head of a log that does
    not rotate;
  - the edges of an anchor, and its spellings;
  - a cut tail, and a current file broken mid-chain;
  - an archive falsified, two archives swapped, and an older archive left unread;
  - a key outside the signature, and an unreadable file;
  - the gate, played by processes under a time limit: a writer waits for the read under way, a reader that arrives
    waits for that writer, a reader crosses the gate rather than holding it, and a writer that cannot open it writes
    nothing.
- Fourteen canaries, each seen red on its own line (`structure-selfdataguard.yml`, « la lecture depuis une ancre et la
  porte de l'écrivain »). Three canaries of 0.10.0 follow the lines they plant into.

## [v0.10.0] — 2026-11-30

A minor release. The password and memorized-word locks go under a pepper kept outside the database, and the façade
requires a throttle. The holder objects to a read without a session, and pins the escrow of an archive. The ceremony
names the fields it reads, and compares without disclosing. The administrator's key is recorded by the operator,
labelled on each escrow, and changed through a pass. A keeper's announcement holds its box, and the keeper records the
holder's consent. The audit log rotates. The façade's constructor, `StorageInterface`, `EscrowArbiter`, `EscrowKeeper`
and `Verdict` change: an integration upgrades as *Upgrading from 0.9.x* says.

### Changed — what an integration must follow

- **The constructor requires a pepper, its forms and a throttle**, after `$blindKey`:
  `new SelfDataGuard($storage, $blindKey, $pepper, $forms, $throttle, …)`. A database that holds vaults and never
  recorded its pepper is refused, naming `bin/pepper.php adopt`; a pepper other than the one recorded is refused, naming
  both.
- **`StorageInterface`** gains `accountIds($after, $limit)`, paged in binary order; `replaceArchiveVault()`, the
  envelopes of an archive's vault; `updateFrozenLocks()`, the only write a frozen vault takes, checked in the same
  statement as its salt, its revision and its freeze; and the escrow row stores the label of its admin key.
  `EscrowRecord` takes its revision and that label as required arguments. The live vault's revision, and an archive
  package's, are read as the escrow row's: rewritten as text, a blob, a real or a boolean, they are refused.
- **The memorized secret is sealed only as the 64 lower-case hex digest** SelfRecover derives: `register()`,
  `setLock()`, `recover()` and `reEnroll()` refuse anything else. Opening refuses nothing.
- **No deposit records the admin key any more.** A database without one refuses every deposit until the operator
  records it (`SelfDataGuard::adoptEscrowAdmin()`, `bin/escrow-ceremony.php adopt-admin`), on proof of its
  passphrase. The refusal is `EscrowAdminException`, which is not an `InvalidArgumentException`.
- **The ceremony names its fields.** `readEscrow()` and `readArchiveEscrow()` require a non-empty list — an empty one
  no longer means every field —, `EscrowArbiter::verdict()` receives it, and `unlock` takes at least one field.
- **`EscrowKeeper` gains `consent()`, and `Verdict` gains `OpenWithConsent`**: a keeper of your own implements it, and
  an exhaustive `match` on `Verdict` handles the new case.
- **A keeper's announcement holds the case and the box** (`KeeperSeal::boxPrint()`): another box of the same escrow is
  another announcement, with its own delay. The conformance case `announcement-holds-the-case` is replaced by its
  opposite, `announcement-holds-the-box`, and `attestation-names-the-box` is added.
- **`HeadWitness` writes three duties** its signatures do not carry: take a head only from whoever holds the
  instance's key, never reset its store, and show a head that goes back.
- **`AuditLog` reports** give `total`, and `brokenAt` is a `seq` of the whole log.
- `UnlockedArchive`'s constructor is closed: only the façade builds one.
- **A case reference is text** (`CaseRef`): 1 to 128 bytes of UTF-8, no control character, at every door that opens
  a read — the façade, the ceremony, the signed consent, `bin/escrow-ceremony.php` (exit 3). `EscrowKeeper` requires
  it at `announce()`, `release()` and `consent()`: a keeper of your own refuses the rest, and the conformance plays it
  (`case-ref-is-text`). An objection takes any case reference an attestation can carry — UTF-8, the empty one included —, and a
  keeper's `object()` any case it holds announced (`objection-as-wide-as-announcement`).
- **Each comparison is announced on its own** under a keeper: case `X` as `X#cmp-n`, `n` one more than the highest
  comparison of `X` the keeper attests it handed back. The holder sees and objects to each; once `X` itself is
  announced, an objection to it stops each of its comparisons, which the ceremony stops announcing
  (`EscrowKeeperException` reason `objected`). A comparison answers only when the keeper attests its release as the one
  release of its announcement (`comparison-raced` otherwise): a second comparison under the same announcement answers
  nothing. The arbiter, the log and a consent name `X`, and a consent to `X` serves its comparisons. `#cmp-` is reserved: no case given to the ceremony carries it, and a case compared keeps sixteen
  bytes for its suffix.
- **The check of the pepper covers every usage it serves** (`Pepper::USAGES`), on the same 32 bytes (`Pepper::PROBE`),
  which carry zero bytes and bytes that are not UTF-8: a source that answers two usages alike is refused on any
  database; one right under one usage and wrong under another is refused at its first use on a database that recorded
  the right check, and on a database that has recorded no check yet — empty, or from 0.9.x at its first pass — its check is the one recorded — `bin/pepper-conformance.php` plays a
  source before it serves. A remote source pays five computations once per
  façade for it, then the same two at every door, for every account and every lock.
- `consentToEscrowRead()` refuses, under the reason the view gives the row (`absent`, `unreadable`,
  `not-keeper-sealed`, `not-pinned`, `escrow-replaced`), a consent that would serve no read.
- `bin/escrow-ceremony.php` requires `DATAGUARD_DB` to name a file that exists, exits 1 on a broken log, and exits 3
  on an unknown option of `verify-log`; every tool of `bin/` exits 3, with its message, on what nothing else catches.
  A fatal error of PHP, which no handler sees, exits 255.
- `setFields()` and `setEscrowFields()` refuse a field name or a value that is not a string — a numeric name included
  — with `InvalidArgumentException`, before anything is written.

### Added

- **The pepper** (`src/Pepper/`): `PepperSource`, `LocalPepperFile`, `RemotePepperSource` (it returns the
  computation for a use, never the pepper; `PepperUnavailableException`, no fallback), and its form, with vectors a
  second implementation recomputes. `PepperForms::AcceptBare` and `LayeredOnly`; three forms of a lock — bare, layer,
  native —; `lockState()`. `bin/pepper.php new|adopt|status|unlayer`, and `SelfDataGuard::adoptPepper()`,
  `pepperStatus()` and `unlayPepper()`, the operator's passes, with no secret of the users in hand.
- **The throttle** (`src/Throttle/`): `Throttle::admit()` before anything is read, `settle()` once per admitted
  attempt, at seven doors; `NoThrottle`, which says by its name that there is none; `ThrottledException`. An unknown
  account, or an unknown archive, pays the derivation a wrong secret pays, under a salt derived from its name with a
  key drawn from the blind-index key: the same at every try.
- `setLockWhileFrozen()`: under a freeze, one lock re-sealed from the current memorized word.
- `openForObjection()`: the objection key alone, from a secret of the vault or of an archive, with no session.
  `pinArchiveEscrow()`: under a keeper, the holder seals an archive's escrow to it under the archive's own objection
  key.
- `EscrowCeremony::compareEscrow()` and `compareArchiveEscrow()`, `compare` and `compare-archive`: field by field,
  « concorde », « ne concorde pas sous la normalisation *n* » or « indisponible », each comparison a read.
- `SelfDataGuard::changeEscrowAdmin()`, `EscrowCeremony::resealToAdmin()`, `change-admin` and `reseal-admin`, which
  exits 5 when it leaves an escrow under the old key, and logs its intention for each account before writing to it. The ceremony compares an escrow's label before the passphrase
  and before the keeper: a wrong key no longer spends a release.
- `consentToEscrowRead()`, `KeeperSeal::consentMessage()` and `verifyConsent()`; the attestation, still `v:1`, gains
  `consents` and names the box of each release and announcement.
- The rotation of `AuditLog` (`rotateAfter`, `mode`; `DATAGUARD_AUDIT_ROTATE_AFTER`, `DATAGUARD_AUDIT_MODE`) and
  `verifyAll()`.
- `WitnessConformance` and `bin/witness-conformance.php`.
- **A pepper lost is replaced**: `SelfDataGuard::replaceLostPepper()`, `bin/pepper.php replace <file> --perdu <check>`.
  The database records the new pepper and keeps, dated, the check of the lost one (`lostPeppers()`); no row is
  rewritten. On a database whose pass was cut short before it recorded its pepper, the check lost is the pass's, which
  the pass's refusals name (`replace <new file> --perdu <check>`). A layer of a pepper lost is told apart from a bare
  envelope by its length, without that pepper: `lockState()` and the passes name it `lost`; opening it answers as a
  wrong secret, once the derivation is paid, and the throttle counts a refusal. The passphrase opens, and `recover()` seals the password again under
  the new pepper.
- The end of the upgrade is recorded by the first façade under `LayeredOnly` whose pepper is checked, once the last
  pass left nothing behind it — no vault frozen, no row refused or unread — and no inverse pass ran since
  (`SETTING_LAYERED_ONLY`): the pass names a bare lock after it, a row put back from a copy, and lays nothing over it,
  `unlayer` is refused, and `status` says so. `bin/pepper.php adopt` run under `DATAGUARD_PEPPER_FORMS=layered-only`
  takes the upgrade as over even where that record was removed.
- `PepperConformance` and `bin/pepper-conformance.php`: the host's source, built on a vector's pepper, played usage by
  usage, and a source that cannot answer, which must throw. Its vectors carry pre-images that begin with a zero byte,
  and others that end with a byte a trim removes.
- `KeeperConformance` goes from 23 cases to 40. The consent: `consent-under-the-escrow-key`, `consent-names-the-keeper`,
  `consent-needs-no-announcement`, `consent-is-its-own-message`, `consent-lifts-no-objection`,
  `consent-is-for-its-case`. The box and its due date: `announcement-holds-the-box` (in place of
  `announcement-holds-the-case`), `attestation-names-the-box`, `new-box-after-due-waits`, `attested-due-is-announced`,
  `release-checks-its-case`. The case reference: `case-ref-is-text`, `case-differs-to-the-byte`. The objection:
  `objection-as-wide-as-announcement`, `objection-holds-for-good`, `objections-hold-each-case`, `holds-fifty-cases`.
  The attestation: `attestation-lists-every-release`. `WitnessConformance` plays seqs of more digits, and a store past
  forty heads and 1 000 replays.
- `AuditLogBrokenException`; `AuditLog::witnessedIn()` and `fileHolding()`; `EscrowSnapshot::only()`.

### Fixed

- `changeKeeper()` reads the forgotten keepers again once the new keeper is written, and undoes its writes;
  `forgetFormerKeeper()` reads the keeper again and refuses. The race in which a keeper ended both the database's
  keeper and forgotten now fails loudly; when only the forgetting sees the change, it still leaves that keeper on the
  record of forgotten keepers.
- The demo sent the memorized word as typed; it sends the digest SelfRecover's `sr-derive.js` computes, and an
  instance that names its database must name its blind-index key and its pepper.
- A case reference that is not UTF-8 made every attestation of the escrow fail, for good: the holder lost the view
  and the objection, and the next read went through once due.
- A secret captured by a closure rode the stack trace: the callables of `throttled()` and of the ceremony are
  `#[\SensitiveParameter]`, and a rule of structure requires it.
- The ceremony read under a record of former keepers the façade no longer reads.
- `bin/escrow-ceremony.php` created a missing database and exited 0, stopped at 255 on an unreadable archive, and exited 2
  on a broken log.
- `seedWitness()` logged nothing when the witness did not answer.
- `openArchive()` of an archive that does not exist cost no derivation.
- `seal-to-keeper` wrote to an account before logging it: it logs its intention for an account before any write to it,
  and a log that does not take it stops the act, with nothing written.
- A row date that does not parse threw an `Exception` that is not a `RuntimeException` and did not name its column:
  `SqliteAdapter` throws a `RuntimeException` that names its column, and the operator's passes name that row and go
  past it.
- The demo promised a private zone encrypted end to end, which Lite mode decrypts on the server during the session;
  its vhost ran any `.php` under its root, tests included; a request without the cookie received one; two
  registrations at once went past the per-address quota, and a refused one used it up. `run.sh` served the whole demo
  directory, the blind-index key and the visitors' databases included: its router serves the root, the pages, scripts
  and style sheet of the first level and the routes of `api/`, and answers 404 to the rest.
- `keeper-conformance.php` called conformant keepers that break the contract.

### Upgrading from 0.9.x

The README says it step by step (*Upgrading a 0.9.x database*): draw the pepper, run `bin/pepper.php adopt` before a
façade of 0.10.0 serves the database, serve under `AcceptBare`, read `status` until nothing is bare, then serve under
`LayeredOnly`; `unlayer` takes the database back to 0.9.x until the end of the upgrade is recorded, and 0.9.x opens no lock under the
pepper until it has run. Then record the admin key (`adopt-admin`) before the first deposit; give every façade a
`Throttle`; pass a field list to the ceremony and to your arbiter; implement `consent()` in a keeper of your own and the
three new methods in a storage of your own, and refuse in it a case reference that is not text; play your head
witness through `bin/witness-conformance.php`, and a pepper source of your own through `bin/pepper-conformance.php`.
Keep every archive of the audit log from the one that holds the witness's last head: `verify-log` names that archive,
and exits 0 on a retention below it when run without `--ancre`. Keep every archive from the older of the two, that one or the one of the anchor you noted:
`verify-log --ancre` exits 1 when that archive is gone.

### Limits, declared

- A lost pepper closes every lock it covered: its holder opens by the passphrase, and a vault without one stays
  closed. `bin/pepper.php replace` records a new pepper and rewrites no row; after a loss, the pass names a layer of the lost
  pepper — told from a bare envelope by its length — and lays nothing over it. `replace` answers a loss, not a leak:
  whoever holds a pepper that leaked peels its layers on any copy of the database that carries them, and tries the
  secrets beneath offline at the cost of one Argon2id per candidate. The passphrase lock is not under the pepper: drawn
  by SelfRecover, it holds about 77.5 bits. A pepper written by hand is forced from the database alone, at one HMAC
  per candidate.
- On a database that has recorded no check yet — empty, or from 0.9.x at its first pass —, the check recorded is that of the source it is given: a source wrong in a
  stable way under one usage is recorded, and only `bin/pepper-conformance.php` tells it apart. `replaceLostPepper()`
  records the check of the source it is given the same way.
- The end of the upgrade is a setting of the database: whoever writes the database can remove it.
  `bin/pepper.php adopt` holds it under `DATAGUARD_PEPPER_FORMS=layered-only`; `unlayer` does not read that value.
- In remote mode, the pepper's machine receives at each opening a 32-byte SHA-256 of the account's salt and the
  secret, never the secret: whoever holds that machine while a holder opens, with the database, tries candidates at
  the cost of a SHA-256. The library ships no remote source; `bin/pepper-conformance.php` plays one against the
  vectors.
- A copy of the database and a secret replaced since open the vault as the copy holds it: no write is needed.
- The throttle, the objection door and the check of a consent run on the server: they hold against whoever writes the
  database, not against whoever changes the code it serves. `UserVault::unlock()`, public and stateless, goes around
  the throttle as it goes around the seal; a throttle keyed on the account alone locks its holder out.
- Under a freeze, a holder who forgot the memorized word re-seals nothing until `unfreeze()`.
- The objection door opens outside the seal: a profile rewritten or a seal removed no longer stops the holder from
  objecting. An envelope rewritten closes its lock, and the vault's salt rewritten closes all three: whoever writes the
  database can still keep the holder from objecting to an announced read, which goes through once due.
- The library requires the memorized secret's form, not the length of the word behind it: the floor of the word is
  the host's.
- Whoever holds a secret of an archive, an old one included, objects with it to each of its reads; an objection reads
  nothing. A copy of the database taken before an archive's escrow is pinned keeps the box of the operator's pass, and
  a read announced on it is neither shown nor opposable. A holder who has nothing left pins nothing: the read of the
  archive's escrow is then held by the delay and the arbiter only.
- A comparison narrows what an honest operator sees; it does not stop whoever holds the admin key. A short finding can be guessed by a series of
  comparisons: under a keeper, each one waits a delay of its own and is announced to the holder, who can object; with
  no keeper, only the arbiter bounds them. `case-and-spaces` does not fold accents.
- A change of admin key serves a change of its holder, and repairs no leak; an escrow from before 0.10.0 carries no
  label, and the ceremony cannot check it before the keeper.
- Every writer of a rotating log takes the same `rotateAfter`; the directory is not synced after a rename; keep every
  archive from the one that holds the witness's last head — a ceremony walks back to it —, and the archive of the
  anchor noted, which `verify-log --ancre` reads; `chattr +a` stops the
  rotation, and so the writes. A break in an archive is found by `verify-log`; an append reads
  the current file only.
- The conformance suites play one caller at a time, and their case references follow one pattern: a keeper or a source that tells the
  suite apart from a real deployment passes it, and proves nothing. Some cases prove a bound, not the duty: a keeper
  that forgets an objection beyond twelve on one escrow, or past fifty other cases, or a release beyond sixty-four or older than thirty-one days, passes, and so does a witness's
  store that keeps its last lines only, more than 1 000 of them.
- Under `OpenWithConsent`, code changed on the machine that serves skips the check of the consent.

### Tests

1 642 checks across 18 suites (1 067 across 14 in 0.9.1), counted on PHP 8.4 on 29 November 2026; 1 630 under PHP
8.1, where `#[\SensitiveParameter]` does nothing and twelve trace checks become declared limits. `sanity_pepper`,
`sanity_upgrade`, `sanity_throttle` and `sanity_witness` are new, and `tests/vecteurs_poivre.py` recomputes the
pepper's vectors. The demo gains `demo/selfdataguard/tests/sanity_mot.js`, and `sanity_sessions.php` grows to 53
cases. Each new guard is seen red on its own line in CI.

## [v0.9.1] — 2026-11-20

A patch release: the holder's return after a level 3. Three defects, each critical, kept the holder's vault from
coming back or let it be erased. No signature of `StorageInterface` changes; four of its behaviours do, and a storage
of your own is conformant again once it follows them. The façade gains optional parameters, a key in what
`readArchive()` returns, and five methods; `RecoveryTickets` gains a constant; existing calls are unchanged.

### Fixed

- **An archive whose escrow row does not parse could not be opened, nor brought back.** `loadArchive()` parsed the
  escrow the archive keeps and raised `UnreadableEscrowException` for the whole archive: `openArchive()`,
  `reinstateArchive()` and `restoreArchive()` refused the holder's vault because of its escrow. The archive now reads,
  its escrow `null` and `ArchivedVault::$escrowUnreadable` true — a column that does not parse, a column missing or
  holding no value, a row that is not one, alike; escrow fields that are not a map of ciphertexts set
  `escrowUnreadable` too. `readArchive()` returns the private fields, an empty `escrow` and `escrowUnreadable` true —
  as it does for an escrow row that parses but does not open, written over before the level 3 or in the archive, and
  for an escrow field that does not decrypt. The holder's view treats that escrow as the live path treats a row that does not parse:
  `archiveEscrowReads()` says `escrow-replaced`, and `objectToArchiveEscrowRead()` objects at every keeper. The
  ceremony's `readArchiveEscrow()` and `sealToKeeper()` refuse it (`UnreadableEscrowException`), naming the archive.
  Brought back live, the row returns as one that does not parse: `escrowReads()` says `escrow-replaced`, a read of the
  escrow fields raises `EscrowEnvelopeMismatchException`, and so does a deposit — `setEscrowFields()`,
  `rotateEscrow()` — until the operator puts back, from a backup, the escrow row that wrote those fields.
- **A value another account indexed during the window kept the holder from coming back.** `swapWithArchive()` and
  `restoreArchive()` raised `DuplicateIndexException` and moved nothing: the requester's vault stayed live and
  unfrozen, and the return ticket, replayed, met the same refusal. An archive now holds the blind indexes it keeps
  against every other account while it can come back: for `RecoveryTickets::RETURN_WINDOW` after it was made — 30
  days, the longest window SelfRecover opens (`Escalade::FENETRE_MAXIMUM`; `sanity_couplage_dataguard.php` keeps the
  two equal) —, or while the live vault of its account is frozen. `saveFields()` refuses them there with
  `DuplicateIndexException`, as a value held live, and the account the archive belongs to indexes them again freely.
  The holder comes back with every index. Past the window, the value is free again — a telephone number given to
  someone else is not held for good by an archive —, and `reservedIndexes()` lists the reservations in force for the
  operator: account, archive, field, until when, no index. A value another account indexed when no reservation
  stood — before 0.9.1, or past the window, the archive brought back by the operator — comes back without its index,
  and the other account keeps it: the field carries a trace until it is indexed again, blind or shared —
  `lostIndexes($session)` for the holder, `allLostIndexes()` for the operator. `reinstateArchive()` and `restoreArchive()` take an optional `&$restoredWithoutIndex`, set once the
  archive is live to the fields it indexed that came back without an index, those of an archive written before 0.8.0
  included; `null` when the storage could not be asked after the swap, which then returns the id of the vault set
  aside all the same. `DuplicateIndexException` leaves their `@throws`.
- **`eraseAccount()` erased the holder's archive**, with no session and no ticket, and every ticket applied to the
  account. The vault a level 3 set aside for the holder's return could be erased by whoever reached the call; and a
  level-3 ticket replayed after the account was erased and registered again archived the newcomer's vault.
  `eraseAccount()` now keeps every archive of the account once a `replaceWithArchive()` applied a ticket to it —
  whichever gesture set each archive aside: after a return granted in error, or a second exchange, the holder's vault
  is an archive a swap set aside. While the live vault is frozen — a return the arbiter has not closed —, it erases
  nothing, vault, archives or tickets, and throws `VaultFrozenException`, as every write to a frozen vault does: the
  request waits for the closure. `eraseArchive()` refuses the same way: while the vault is frozen, nothing is erased;
  before the holder comes back, nothing is frozen, and the operator's `eraseArchive()` erases. The façade asks for
  the freeze itself before either erasure, so that a storage written for 0.9.0, which erases a frozen account, is
  refused too. It erases no ticket: a replay is refused even once the name is registered again
  (`TicketAlreadyAppliedException`). Once the account holds no live vault and no archive — after `eraseAccount()`,
  `eraseArchive()`, `delete()` or `deleteArchive()` —, its tickets name it no more, nor an archive: whoever registers
  the name next does not inherit them. The façade's `eraseAccount($userId, &$kept)` sets `$kept` to the archives left,
  by id and date; on a storage that implements `ErasesArchives`, it lists them without opening them, so that a kept
  archive whose package no longer reads no longer makes the call raise after erasing.

### Changed — the storage contract

- Four behaviours of `StorageInterface` change, and no signature:
  - `saveFields()`: a blind index that an archive of another userId keeps, under the same field, is refused as one
    held live while that archive can come back — made less than `RecoveryTickets::RETURN_WINDOW` ago, or of a userId
    whose live vault is frozen —, unless this userId already holds it live there.
  - `loadArchive()`: an escrow the archive keeps and that does not parse — a column, a column missing or holding no
    value, a row that is not one — comes as `escrow` null and `escrowUnreadable` true, and escrow fields that are not
    a map of ciphertexts set `escrowUnreadable`, instead of refusing the archive; `swapWithArchive()` and
    `restoreArchive()` bring back a row that does not parse, and the escrow fields that read. `ArchivedVault` takes
    three optional parameters at the end of its constructor: `escrowUnreadable`, `blindIndexes` and `sharedIndexes`
    (field name → index, base64).
  - `swapWithArchive()` and `restoreArchive()`: a field whose blind index another account holds comes back without
    it, instead of `DuplicateIndexException`.
  - `eraseAccount()`: throws `VaultFrozenException` and erases nothing while the live vault is frozen, compared in
    its own transaction; keeps every archive once a level-3 ticket was applied to the userId; deletes no ticket;
    unties the tickets from the userId once it holds nothing — as `deleteVault()` and `deleteArchive()` do.
- A storage of your own written for 0.9.0 keeps the 0.9.0 behaviour in full, and the conformance suite says so. New
  cases: `archive-reserves-its-indexes`, `archive-escrow-unreadable` (which needs the third file of
  `bin/storage-conformance.php`, as `escrow-unreadable-row-named` does), `erase-account-keeps-recovery-archives`,
  `erase-account-keeps-tickets`. Changed: `swap-with-archive` no longer expects `DuplicateIndexException`;
  `blind-index-unique` no longer expects an archived vault to free its values; `freeze-refuses-writes` expects
  `eraseAccount()` of a frozen account — and `eraseArchive()`, on a storage that implements `ErasesArchives` — to
  throw `VaultFrozenException` and leave the account whole — vault, fields, escrow, archives —, where it expected it
  erased; `tickets-applied-once` expects the level-3 ticket to stay after `eraseAccount()`. The suite plays a
  reservation on an archive made a moment ago; its end — the window passed, or the freeze lifted — and the value two
  accounts then hold take time the contract cannot make pass: `SqliteAdapter`'s bench plays them, by the archive's
  date, not the suite.
- **`Storage\ErasesArchives`**, optional: `eraseArchive($userId, $archiveId): bool` deletes one archive with no
  session and no live vault, and leaves the tickets — nothing while the live vault is frozen (`VaultFrozenException`,
  compared in the deletion's transaction); `keptArchives(?string $userId = null)` lists the archives whose
  userId holds no live vault, without opening them. **`Storage\TracesLostIndexes`**, optional:
  `lostIndexes(?string $userId = null)` lists the live fields that came back without their blind index, and
  `reservedIndexes()` the reservations in force — userId, archive, field, `until`, `frozen`.
  `SqliteAdapter` implements both, `StorageInterface` requires neither. The conformance suite plays `ErasesArchives`
  on a storage that implements it, and erases the archives its cases leave through it, or, on a storage without it,
  brings each back live and erases the account again. `SqliteAdapter` keeps the trace in `selfdataguard_fields`, as a
  `blind_index` that starts with `lost:`, which no lookup matches, and adds two indexes in place when a database
  opens, one on `selfdataguard_archives.archived_at` and one on the frozen vaults only: an indexed write reads the
  packages of the archives that can still come back, and no other, without scanning every vault.

### Added

- **`SelfDataGuard::eraseArchive($userId, $archiveId)`**: the operator's act on an archive `eraseAccount()` kept, once
  the case it was kept for is closed — no secret, never on a route a visitor reaches. While the live vault is frozen,
  it erases nothing and throws `VaultFrozenException`.
- **`SelfDataGuard::keptArchives()`**: every archive whose account holds no live vault, with its account — the
  erasures not finished.
- **`SelfDataGuard::lostIndexes($session)`** and **`allLostIndexes()`**: the fields that came back without their
  index, for the holder and for the operator; **`reservedIndexes()`**: the reservations in force, for the operator.
- On a storage that does not implement the interface they need, these five raise `LogicException` naming it.
- **`RecoveryTickets::RETURN_WINDOW`**: the longest window, in seconds, SelfRecover keeps open for the holder's
  return — how long an archive reserves its indexes.

### Erasing a kept archive — the operator's path

1. `eraseAccount($userId, $kept)`: the live vault goes; `$kept` lists the archives that stay, and `keptArchives()`
   lists them across the database. On a frozen account it throws `VaultFrozenException` and erases nothing: keep the
   request, and run it once `unfreeze()` has closed the window.
2. Once the holder's case is closed: `eraseArchive($userId, $id)` for each of them — refused, like `eraseAccount()`,
   while the live vault is frozen. Until then the erasure request is
   not finished — the archive, its escrow included, stays readable to the ceremony —, and `register()` refuses the
   userId, as it refuses any userId that keeps archives.
3. The tickets stay in the database: replayed under that userId, once it is registered again, they are refused.

### Holder's return after an erasure

- The account erased while its archive was kept has no live vault: `generationOf()` returns `null`, and
  `reinstateArchive($dg->generationOf($user), …)` cannot be called. `restoreArchive($userId, $archiveId,
  $restoredWithoutIndex)` brings the archive back, and `freeze()` takes the return ticket.

### Limits, declared

- Without a `RecoveryTickets` source, a level-3 ticket is recorded only when the caller hands one to `reEnroll()`;
  without one, `eraseAccount()` of an account that is not frozen erases its archives, as in 0.9.0.
- An archive reserves its values for `RETURN_WINDOW` after it was made, or while its account is frozen — not longer:
  an archive brought back by the operator past that may find a value taken, and comes back without that index.
- An archive kept stays, its escrow readable to the ceremony, until the operator runs `eraseArchive()`.
- `eraseArchive()`, like `eraseAccount()`, takes no secret: whoever can call it erases the vault kept for the holder's
  return. Expose it to the operator only.
- An erasure request on a frozen account — `eraseAccount()` or `eraseArchive()` — is refused, not deferred: the host
  keeps it, and runs it at the closure.
- A value indexed by two accounts when no reservation stood comes back without its index: the trace says so, and who
  owns the value is the operator's to settle.
- After a return whose escrow does not parse, the holder deposits nothing until the operator puts the escrow row
  back from a backup: no gesture of the façade resets the compartment.
- An archive whose escrow does not parse stops the ceremony's `sealToKeeper()` pass for its account: the archives
  listed after it are not sealed until the operator deals with that one, as in 0.9.0.
- The tickets the conformance suite applies stay in the database it is run against; they name no account once its
  cases have erased them.

### Tests

- `sanity_archive` 121 checks (was 65), `sanity_facade` 189 (was 139), `sanity_conformance` 114 (was 95), with
  fifteen storages that each keep one 0.9.0 behaviour or break one new clause; `sanity_couplage_dataguard.php` of
  SelfRecover holds 14 shared values (was 13), the return window among them. Played on 0.9.0 — its `src/` with these
  benches —, `sanity_archive` fails 44 checks, `sanity_facade` 42 and `sanity_conformance` 14, each naming a behaviour
  0.9.0 lacks, and none dies on loading; 0.9.0 runs 114 of the 121, 183 of the 189 and 110 of the 114 — a check that
  follows a refusal of 0.9.0 is not reached. The other checks it runs pass.

## [v0.9.0] — 2026-11-06

An escrow the administrator alone no longer opens. Under a keeper — a second holder the integrator runs off the
machine that serves — the escrow is sealed twice: the administrator opens the inner box only once the keeper has
handed it back, after recording the release, and the keeper signs, for the holder, what it released. Each deposit
draws a new escrow key: a key once obtained opens nothing deposited after it; but a read still announced hands back
the escrow as it stands then, recorded, in the holder's view.

Code that implements `StorageInterface` changes: three methods and a column are added, and `loadEscrow()` names a
row that does not parse. The ceremony takes a keeper, and its command a keeper file.

### Added

- **`EscrowKeeper`**, the keeper, written by the integrator: `publicKeys()`, `announce()`, `release()`, `attest()`,
  `object()`, `retire()`. Its store lives off the machine that serves, append only, never restored from a backup.
  **`NoKeeper`** says by name that there is none. **`KeeperSeal`** carries the formats, for the library and for a
  keeper: the outer box, the `k1:` marker that tells the form without any key, the signed attestation, the objection
  token, the retirement token — which names the keeper it is for —, `escrowIdFor()` and `boxFits()`.
- **The double seal**: under a keeper, `wrap_admin` is the account-bound box of before, sealed again to the keeper;
  `wrap_user` carries, under the master key, the escrowId, the keeper's public keys and the objection seed (144 bytes
  instead of 32). The seed is derived from the master key — the same at every deposit of a vault —, and the escrowId
  is the fingerprint of its public key: computed, never read from the database. The keeper refuses a box that
  carries another objection key than the escrowId names. `UnlockedVault::escrowId()`, `signEscrowObjection()` and
  `signEscrowRetirement()` — on `UnlockedArchive`, `escrowId()` and `signEscrowObjection()` — compute the escrowId
  and sign the tokens from the master key, without handing out any key.
- **`SelfDataGuard::escrowReads($session)`** and **`archiveEscrowReads($opened)`**: what the keepers released and hold
  announced for the escrowId the session computes, each attestation verified under its keeper's key, with a nonce.
  The keepers asked: the one the holder's own deposit named, then the façade's and every former keeper — recorded by
  the database or given to the façade —, so that the row cannot hide what they hold, whether it is absent, put back
  from a backup, rewritten, or does not even open (`escrow-replaced`). Each entry of `reads` and `pending` names, by
  fingerprint, the keeper that attests it. `established` false always carries its reason (`not-keeper-sealed`,
  `not-pinned`, `keeper-changed`, `keeper-mismatch`, `no-keeper`, `keeper-unreachable`, `unreadable`, `signature`,
  `escrow`, `nonce`, `retired`, `escrow-replaced`) — never an empty list for an attestation that did not arrive. A
  keeper that cannot be asked hides only itself: `unanswered` names every such keeper with its reason, the lists carry
  what the others attest, and `reason` is `retired` or `escrow-replaced` when one applies, then `not-keeper-sealed` or
  `not-pinned`, otherwise the reason of the first unanswered keeper. A release is the keeper handing the box back: the
  read that follows may still fail, and it is listed all the same.
- **A delay with objection**, set by the keeper, for every read: it becomes an announcement the holder sees. The
  announcement holds the case: announced again, with any box of the escrow, it keeps its time; from then on the
  keeper releases any box of the escrow, as often as asked — each release recorded — until it lapses,
  `EscrowKeeper::LAPSE` (a week) later. `objectToEscrowRead($session, $caseRef)` —
  `objectToArchiveEscrowRead($opened, $caseRef)` for an archive's — cancels it for good. The token is signed from the
  session under the escrow's objection key, whatever the row holds; the keeper checks it against the escrowId alone;
  it is sent to every keeper that holds the case announced, and a keeper that cannot be asked does not keep it from
  the others: once all were asked, `EscrowKeeperException` names it — reason `objection-partial` when others recorded
  the objection. The holder objects to any read of the escrow, before or after a deposit, before it falls due or after
  a release; nobody else can.
- **`rotateEscrow($session, $adminPublicKey)`** and **`sealEscrowToKeeper($session, $adminPublicKey)`**, from the
  holder's session.
- **`new SelfDataGuard(..., keeper: $keeper)`**: the database records the keeper's fingerprint; a façade given
  another, or none, is then refused. A keeper whose public keys do not come is checked at the first act that needs
  it: the vault opens, a deposit does not go through (`EscrowKeeperException`, `keeper-unreachable`).
- **`SelfDataGuard::changeKeeper($storage, $from, $to)`**: the operator's change of keeper; the database keeps the
  former one on record, and `changeKeeper()` refuses a keeper it replaced before — forgotten since or not —, or a
  keeper replaced with itself.
  The former keepers of a façade are those the database recorded and those it was given (`formerKeepers:`): emptying
  the record hides none from it. Each deposit writes the given ones into the record, then retires the escrow
  (`retire()`) from every one of them, before the escrow is written; `changeKeeper()` therefore refuses as the new
  keeper any keeper that took retirements — but a deposit that runs during the change can still write it there
  (Limits). Give `formerKeepers:` only keepers the deployment replaced: a single façade given a keeper as former
  writes it into the record for all façades, and the deposits of every façade not given it are refused until
  `forgetFormerKeeper()` — nothing was ever sealed to a keeper given by mistake, so forgetting it costs nothing, but,
  forgotten, it can never become the keeper — save by the race in Limits. The deposit is refused, nothing retired,
  when the vault is frozen, when one recorded was not given to the façade, or when one given was forgotten. When one
  does not take the retirement, the deposit is refused and the escrow left untouched, but the keepers it wrote into the
  record stay there. The attestation says when an escrow is retired, and `escrowReads()` says `retired`.
- **`SelfDataGuard::forgetFormerKeeper($storage, $print)`**: the operator's act for a former keeper gone for good —
  its fingerprint leaves the record of former keepers for that of forgotten ones; once the operator also stops giving
  it to the façades and to the ceremony — which refuses every read while it is given a keeper the database does not
  record —, the deposits stop asking it. What is still sealed to it no longer reads through the ceremony. When another
  writer changes the record of former keepers during the call, it stops with `InvalidArgumentException`, whose message
  says to call it again — every deposit is refused meanwhile —; the second call completes the act. It refuses the
  database's keeper at the moment it reads it: the operator changes first to a keeper the database never had. A change
  running at that moment can still promote the keeper it forgets (Limits).
- **`EscrowEnvelopeMismatchException`**: raised by a deposit, or by the holder reading the escrow fields, when the
  escrow row does not open them — deleted while the fields stayed, put back from a backup without them, rewritten, or
  a field rewritten —, by `rotateEscrow()` on such a row, and by `sealEscrowToKeeper()` and `rebindEscrowAdmin()` on a
  row that is there but does not parse or open (they return `false` when the row is gone). In all these cases
  `hasEscrow()` still returns `true`. `escrowReads()` says `escrow-replaced` for the row; when a field alone was
  rewritten it stays established — what the keepers released follows the row —, and reading the fields is what
  refuses. Nothing is written, and no former keeper is asked to retire the escrow; putting back the row that wrote the
  fields — or, for a field rewritten alone, that field — opens them again.
- **`UnreadableEscrowException`**: what `StorageInterface::loadEscrow()` raises for a row that is there but does not
  parse — a column rewritten, a revision that the next write cannot bump (the largest integer the column holds, `PHP_INT_MAX` on 64 bits) or that is not an integer. It
  is raised by **`EscrowRecord::parse()`**: the storage builds its record in the closure it hands to `parse()`, from the
  row it has already fetched. Any `Exception`, `TypeError` or `ValueError` the closure raises comes out as
  `UnreadableEscrowException`, whose message names the class of the cause; a key missing from a row spread into a
  constructor (`ArgumentCountError`) is one of them. The façade reads it as a row rewritten (`escrow-replaced`,
  `EscrowEnvelopeMismatchException`); for an archive, and in the ceremony, it comes out as it is. Any other exception of
  `loadEscrow()` is an outage of the storage, and comes out as it is — from the view, the deposits and the objection
  alike.
- **The storage conformance case `escrow-unreadable-row-named`** makes a row unreadable through a third file given to
  `bin/storage-conformance.php`, one column at a time — `wrap_admin`, `wrap_user`, `created_at`, `updated_at`,
  `revision` —, and requires `UnreadableEscrowException` for each column rewritten; the file may decline only the date
  columns, `created_at` and `updated_at`, when their type holds only dates PHP reads; where it admits a value PHP does
  not read (`'infinity'` in PostgreSQL), the file writes it. For the revision, it
  also requires `replaceEscrow()` and `rotateEscrow()` over the record read before the rewrite to raise
  `StaleEscrowException`: the storage must test that the row is there without parsing it.
- **The ceremony goes through the keeper**, after the intention, the witness's head and the passphrase checked — the
  admin key unsealed and erased, so that a typo reaches no keeper —, before the admin key is unsealed again to open
  the box; the intention names the keeper by its fingerprint. Given the former keepers the database recorded, it
  reads what is still sealed to one of them (`DATAGUARD_FORMER_KEEPER_FILES` for the command). Without a keeper, an
  escrow sealed to one does not open (`EscrowKeeperException`, `keeper-missing`), nor with another than the database
  recorded, nor under an unreadable record of former keepers (`keeper-mismatch`); when no keeper records the
  read, the error names each keeper tried and its failure. An announced read throws `EscrowAnnouncedException` and is
  logged `…-announced`.
- **`EscrowCeremony::sealToKeeper($userId)`** and **`bin/escrow-ceremony.php seal-to-keeper`**: the operator's pass,
  which seals to the keeper every escrow the administrator alone still opens — live, dormant, archived — without
  any secret in hand, logged account by account. It seals to the keeper the database recorded, and records it when
  none is; given another, it seals nothing. A frozen vault is reported, not sealed; an account that fails is logged
  and named, and the pass goes on to the next one.
- **`KeeperConformance`** and **`bin/keeper-conformance.php <keeper.php>`**: the keeper contract played against an
  implementation, twenty-three cases, each made to fail by a broken keeper of `tests/keeper_doubles.php` — twenty-five,
  three for `retire-is-final`. The file returns a factory, `fn (int $delay, callable $clock): EscrowKeeper`, each call
  a keeper on a store of its own: the suite plays the delay and the lapse without waiting for them.
- **`StorageInterface::rotateEscrow()`**: the envelope and every escrow field replaced in one transaction; a field
  the call does not name is deleted. **`replaceArchiveEscrow()`**: the escrow of an archive re-sealed.
  **`replaceSetting()`**: a setting replaced over the value expected.
- **`SqliteAdapter`** takes `timeout` (seconds a write waits for a lock; PDO waits 60) and `journalMode` (`delete`,
  `truncate`, `persist`, `wal`) at construction.

### Changed

- **BREAKING** — `EscrowRecord` carries a `revision`, compared and bumped by `replaceEscrow()`, `rotateEscrow()` and
  `replaceArchiveEscrow()`: `StaleEscrowException` when the envelope was replaced since it was read. A storage of
  your own adds the column and the three methods, builds its escrow record with `EscrowRecord::parse()` so that
  `loadEscrow()` raises `UnreadableEscrowException` for a row that does not parse, and returns `true` from
  `replaceSetting()` for a value replaced with itself — a storage that counts the rows an update changed, not those it
  matched, does not. `bin/storage-conformance.php` takes a third file, which makes a column of a row unreadable;
  without it, a storage is not declared conformant. Conformance cases `escrow-compare-and-swap`, `rotate-escrow`,
  `escrow-unreadable-row-named`, `replace-archive-escrow`, `setting-replaced-over-expected`,
  `concurrent-escrow-rotations`, `concurrent-setting-replacements`.
- **BREAKING** — `EscrowCeremony::__construct()` takes an `EscrowKeeper` after the witness; the command reads
  `DATAGUARD_KEEPER_FILE` (`return new NoKeeper();` without a keeper) and exits 4 on an announced read.
- **`setEscrowFields()` draws a new escrow key at each deposit** and re-encrypts the fields already there, in one
  write. It re-seals `wrap_admin` to the admin public key it is given, so the database records that key at the
  first deposit, and a deposit or a `rebindEscrowAdmin()` given another is refused. Before, a deposit left an
  existing `wrap_admin` as it was, whatever key it was given. A deposit, a holder's read and the ceremony take the
  envelope and the fields under one revision: a deposit landing between the two reads makes them read again.
- **`rebindEscrowAdmin()` under a keeper** seals the compartment to the keeper, under a new key — never to the
  administrator alone.

### Fixed

- `replaceEscrow()` wrote without a revision: two re-sealings from one read both succeeded, and the first was lost
  without an error (`rebindEscrowAdmin()` was the public path).
- An archive's escrow could not be re-sealed: an archive has no session.
- The archive package listed the escrow columns it kept: a column added since would have been lost to it in silence.
  It now keeps the row whole, and puts it back whole.
- A setting could not be replaced, so a keeper could not be changed.

### Migration

- A 0.8.0 database gains the `revision` column when it is opened; an escrow of an archive written by 0.8.0 is read at
  revision 0.
- To bring a keeper in: give it to every façade and to the ceremony, then run `seal-to-keeper` once. Each holder's
  next deposit, or `sealEscrowToKeeper()`, names the keeper in `wrap_user` and adds the objection key; until then,
  `escrowReads()` says `not-pinned`, and an objection does not reach the reads of the box the pass sealed.
- To change keeper: `SelfDataGuard::changeKeeper()`, then give the former keeper to every façade (`formerKeepers:`)
  and to the ceremony from then on — the database keeps it on record: each deposit retires the escrow from it again,
  and a deposit without it is refused. A former keeper gone for good: `SelfDataGuard::forgetFormerKeeper()`, and stop
  giving it to the façades and to the ceremony.
- ⚠️ **Rolling back to 0.8.0**, measured: the vault opens, but an escrow deposited under a keeper no longer opens for
  its holder (`escrowKey must be exactly 32 bytes`) — nor takes a deposit —, and none sealed to a keeper opens for the
  administrator (`wrong admin key`). An escrow created during the rollback comes back `not-keeper-sealed`: run the
  pass again.

### Limits, declared

- The administrator chooses the keeper: a keeper he runs himself protects nothing. Its fingerprint is in every
  `wrap_user` and shown by `escrowReads()`.
- He can still have a read made under a case he opens himself: the keeper records it, and the holder sees it.
- Until the operator's pass, an escrow sealed before stays readable by the administrator alone. A copy of the database
  taken before opens the escrow as it stood then, until its holder's next deposit — and the values the holder has not
  changed since are the current ones.
- Whoever reaches the keeper with what the database holds can announce a read and, once due, be handed the inner
  box, which the admin key opens outside the ceremony and its log. The delay and the objection hold — the holder
  objects to any announced read of the escrow —, and the holder sees each release.
- A release does not end its announcement: until it lapses, the escrow can be released again, as it stands then,
  each time recorded. A deposit made during an announcement is read at its time; the holder objects to stop it.
- Whoever writes the database can still delete an escrow row, put an older one back or rewrite it, and the holder sees
  the escrow vanish or change; what the keepers released and hold announced for the escrowId the session computes
  stays in the holder's view (`escrow-replaced`). A row that does not open its fields stops every deposit and every
  read of them (`EscrowEnvelopeMismatchException`) until the row that wrote them is put back: the library does not
  erase them. If a field alone was rewritten, putting back that field — not the row — reopens them. A revision
  rewritten one below the largest integer still reads; any write on the row then writes the largest, and the row reads
  as rewritten.
- A box the operator's pass sealed keeps the escrowId the pass drew, and carries no objection key: nobody can object
  to its reads, it stays releasable as long as the keeper lives, and its reads are out of the holder's view, before
  and after the escrow is pinned — the pinning computes another escrowId. An archive sealed by the pass stays without an objection
  key: nothing re-seals it from the holder's side.
- Until the keeper has received, for an escrowId, a box that carries an objection key, it accepts boxes without one:
  whoever reads the database can have a read announced, with such a box, under an escrowId found there. The holder
  sees the announcement and can object to it.
- An archive's escrow is never re-sealed, nor retired, from its holder's side: a copy of the database taken before the
  pass opens it while it stays an archive, and a former keeper keeps releasing an archive sealed to it. A keeper
  replaced without `changeKeeper()`, and not given to the façades, still releases what it holds, and the holder does
  not see it (`keeper-changed`).
- A former keeper stays on the database's record until the operator forgets it (`forgetFormerKeeper()`): each deposit
  retires the escrow from it again, and every deposit is refused while it is not given or does not answer. A deposit
  that fails after the retirements — a former keeper that refuses, a write that fails, concurrent deposits that exhaust
  the retries (`StaleEscrowException`) — leaves the escrow retired from the former keepers that took the retirement;
  the view says `retired` until a deposit goes through. A former keeper
  that does not answer leaves the view not established — naming it, with what the others attest — and the objection
  reaches the others. The view asks every keeper at each opening of a vault: N former keepers make N + 1
  attestations, and a slow one slows every opening.
- A forgotten keeper that still lives keeps releasing what is still sealed to it, out of the holder's view, like a
  keeper replaced without `changeKeeper()`: forget only a keeper gone for good.
- The vault row has its own revision, which the vault's writes compare, without the check the escrow row's revision
  has (`UnreadableEscrowException`): rewritten as text, a blob or a real, that revision makes `setLock()`,
  `removeLock()` and `recover()` refuse under `StaleVaultException`; at the largest integer, `setLock()`, `removeLock()`,
  `recover()` and `repairProfile()` write, then throw `TypeError`, and every write of the vault is refused from then on
  (`StaleVaultException`). Since 0.10.0 the vault row's revision is read as the escrow row's. Whoever writes the database can
  already make the vault refuse every session (below).
- A database put back from before a keeper change takes back a keeper the escrows were retired from: the view says
  `retired` and does not call for `sealEscrowToKeeper()` — no re-sealing changes it; the deposits go through and stay
  out of the ceremony's reach until the operator changes to a keeper the database never had.
- Whoever writes the database can also make the vault refuse every session (`VaultTamperedException`): during that
  time the holder cannot object to a read announced — objecting needs the master key, which only an open vault gives.
  The operator repairs the vault — `repairProfile()`, or the row put back from a backup when the seal itself was
  rewritten —; what the keeper released stays recorded in the keeper's store, and the holder sees it at the next
  opening.
- Against the contract, a façade can be given the coming keeper as former, and that opens a race: its deposit writes
  that keeper into the record of former keepers while `changeKeeper()` promotes it. A deposit that reads the record
  once the change began is refused, nothing written. One that read it before writes the new keeper among the former
  ones — then is refused when it sees the change before retiring, or leaves the escrow retired from the new keeper
  when it does not see it in time —, and every deposit is then refused (`EscrowKeeperException`, `keeper-mismatch`).
  The way out is a second change, to a keeper the database never had: the next deposit of each account, the one that
  raced included, retires the escrow from the former keepers and seals it to the new one. `forgetFormerKeeper()` is no
  way out: it refuses the database's keeper. If the operator forgets the coming keeper while the change runs, the
  forgetting can read the database's keeper before the change lands: the coming keeper then ends both the database's
  keeper and forgotten. Deposits go through under it; the escrow of the account that raced, once deposited again,
  stays sealed to a keeper that retired it, out of the ceremony's reach. After the next change every deposit is refused
  until a second `forgetFormerKeeper()`, which forgets the keeper the race promoted while it still serves: what that
  keeper holds leaves the holder's view, and the ceremony refuses that keeper.
- The storage conformance trusts the file that makes a row unreadable to rewrite the column it is given: it does not
  read the database itself, so a file that rewrites another column has the case judge a column it does not name — save the revision, whose
  rewrite the `replaceEscrow()` and `rotateEscrow()` clauses check.
- A row written by a newer version of the library reads as one rewritten (`escrow-replaced`,
  `EscrowEnvelopeMismatchException`); its cause, returned by `getPrevious()`, says to upgrade.
- `attest()` asks nothing of its caller: whoever holds an escrowId and reaches the keeper learns the cases of its
  reads. A case reference must therefore carry nothing secret. Announcements are not bounded in number; an objection
  is per case, and an objected announcement stays in the attestation. A keeper that does not answer an objection
  until the read falls due loses the holder that window.
- The objection seed is derived from the master key and does not rotate: whoever holds the master key can object to
  every read of the escrow, and retire it from any keeper — the façade's own included, which then releases it no more
  until the deployment changes keeper —, never read it through the keeper.
- Deposits on one account at the same time: each is tried up to three times, and raises `StaleEscrowException` once all
  three have failed; a read of the envelope and its fields too.
- The contract requires each call of the keeper to be atomic against the others; `KeeperConformance`, which plays one
  caller at a time, does not test it.
- A key obtained by a release keeps opening what it was released for: the rotation protects what is deposited after.

## [v0.8.0] — 2026-10-29

A vault set aside by a level 3 can come back. SelfRecover 0.13.0 keeps the secrets from before a level 3
valid for a window after it: a holder who returns with one of them takes the account back, and the
vault must follow. `reinstateArchive()` brings the archived vault back live — envelopes, fields with their
indexes, escrow — and sets the vault the requester was given aside as an archive, in one transaction.
`freeze()` then holds it read-only until the arbiter has closed the dispute: every write refuses, inside
the write's own transaction, as a stale generation does.

Code that implements `StorageInterface` changes: five methods are added, and every write refuses a
frozen vault.

### Added

- `SelfDataGuard::reinstateArchive(VaultGeneration $replacing, string $archiveId): string` — the archive
  comes back live in place of the vault `$replacing` names, which becomes an archive; returns its id. No
  secret is asked: for the level-3 flow or an operator. An archive whose seal does not hold is refused
  (`VaultTamperedException`); one taken before 0.7.0 comes back unsealed, and opens to no one until
  `sealProfile()`.
- `SelfDataGuard::restoreArchive(string $userId, string $archiveId)` — the same, for a userId left with
  archives only; `VaultExistsException` if it holds a live vault.
- `SelfDataGuard::freeze(VaultGeneration $generation, string $by): bool`, `unfreeze()` and
  `frozenState(string $userId)`. A frozen vault opens and reads; `setFields()`, `setLock()`,
  `removeLock()`, `recover()`, `reEnroll()`, `reinstateArchive()`, `delete()` and the escrow writes throw
  `VaultFrozenException`. `eraseAccount()` still erases. A second freeze keeps who froze it first.
- **BREAKING** — `StorageInterface::swapWithArchive()`, `restoreArchive()`, `freezeVault()`,
  `unfreezeVault()` and `frozenState()`. Every write that names a generation — and `updateVault()`, in
  the same statement as the revision — throws `VaultFrozenException` on a frozen vault.
- Conformance: `swap-with-archive`, `restore-archive`, `freeze-refuses-writes` and
  `concurrent-archive-swaps`, each made to fail by a storage that breaks its clause. A freeze is checked
  in sequence only: no case races it against a write.
- **Recovery tickets.** `new SelfDataGuard($storage, $blindKey, tickets: $source)`, where `$source`
  implements `RecoveryTickets` (SelfRecover ships none: the integrator writes it over SelfRecover's
  `StorageInterface::ticketEmis()`): `reEnroll()`, `reinstateArchive()`,
  `freeze()` and `unfreeze()` then refuse without a ticket of their kind, issued for that userId by the
  recovery that was accepted (`RecoveryTicketException`, before any Argon2id). Measured before: a
  `reEnroll()` on the generation `generationOf()` returns went through as often as it was called, with
  no recovery behind it. Without a source, the four take no ticket, as before.
- The ticket a write applies is recorded in that write's transaction, once per operation: a replay —
  a response lost, a retry — throws `TicketAlreadyAppliedException` and writes nothing.
  `archiveOfTicket()` names the archive a level-3 ticket set aside: a holder who comes back after two
  level-3 recoveries in the window gets the archive of the first, which is theirs, not the most recent.
  `eraseAccount()` erases the tickets of the account. **BREAKING** for a storage of your own:
  `replaceWithArchive()`, `swapWithArchive()`, `freezeVault()` and `unfreezeVault()` take `?string
  $ticket`, `archiveOfTicket()` is added, and the table `selfdataguard_tickets` with it; conformance case
  `tickets-applied-once`.
- Conformance: `joins-callers-transaction` — writes made inside a transaction the caller opened go with
  the caller's rollback, and the storage leaves that transaction to the caller. An integrator that writes
  its account and the vault in one commit depends on it. The case needs a connection the contract does
  not give: **BREAKING** for whoever runs the suite — `Conformance::run()` takes a third argument, and
  `bin/storage-conformance.php` a second file that returns it; without it the case is skipped, and a
  skipped case does not make a storage conformant.

### Changed

- An archive keeps the blind and shared indexes of its fields, in its package, where no lookup and no
  unique index reaches them: an archived value still answers nothing and is free for another account.
  Brought back live, the fields carry them again; a value another account took since makes the swap
  refuse with `DuplicateIndexException`, naming the fields, and nothing moves. An archive taken before
  0.8.0 kept no index: its fields come back without one, for the application to index again. The
  package stays format 1, which 0.7.0 reads by ignoring the new keys.
- `selfdataguard_vaults` gains `frozen_by` and `frozen_at`, added in place when a 0.7.0 database is
  opened.

### Known limits

- A frozen vault keeps its locks: an old secret that opens it still reads it. The freeze holds the data
  still; it does not decide who may read it.
- The holder cannot re-seal their vault under the secrets SelfRecover gave them back while it is frozen:
  `recover()` is a write. They open it with an old lock until the arbiter closes the dispute.

## [v0.7.0] — 2026-10-27

The AAD becomes a required argument, and a ciphertext bound to nothing says so. This is a hardening
by construction, not the fix of an exploitable flaw: the uses that shared a flat AAD were sealed under
different keys, and the only same-key case, a field named `escrow`, was already refused by name.

Every write to a live vault now names the vault it is meant for. The check was optional: a storage
implementation could leave it out, and a write from a replaced vault then landed in the new one, under
a key that cannot read it. It is now a required parameter of the contract, and the façade reads back
the salt, the revision and every wrap it wrote. An indexed value now names one account: a second
account can no longer take the address of the first, and a lookup no longer picks between them.
A vault's Argon2id profile and envelopes are sealed under a server key: changed in the database, they
are reported as tampering before any derivation, instead of failing every lock as a wrong secret —
which sent the holder down to level 3. A database records which blind-index key and which shared
fields it was first opened with, and refuses a façade that brings others. No object that holds a key has an accessor for it any more. Two first escrow
deposits made at once no longer lose one of them. A ceremony checks the audit log against the last head
its witness took before it writes anything. A deleted account's name no longer brings its archives to
whoever registers it next.

Code that calls `Primitives`, builds an `EncryptedBlob`, implements `StorageInterface` or `HeadWitness`,
or calls `reEnroll()`, `delete()`, `listArchives()`, `deleteArchive()`, `purgeArchives()`, `hasEscrow()`
or `readArchive()` changes; `findUserByField()`, `setFields()`, `register()` and `reEnroll()` throw where
they did not.

### Changed

- **BREAKING** — `Primitives::encrypt(string $plaintext, string $key, Aad $aad)` and
  `Primitives::decrypt(EncryptedBlob $blob, string $key, Aad $aad)`: the AAD was `?string $aad = null`,
  and `null` became an empty string. The safe call was the one you had to remember to write, and a
  ciphertext bound to nothing could not be told from one bound to an empty context.
  `legacyDecryptSodium()` and `legacyDecryptOpenssl()` take an `Aad` too.
- **BREAKING** — `EncryptedBlob::__construct()` requires `int $format` (`FORMAT_V1`, `FORMAT_V2`,
  `FORMAT_V3`). The nonce length no longer tells v2 from v3.
- `encrypt()` writes format v3 only (`SDG3.`). v1 and v2 blobs are still read, and are rewritten as v3
  only when the value is written again.
- Each use binds its own domain: `vault-wrap`, `escrow-wrap`, `field`, `escrow-field`, and the sealed
  admin key. Each segment is prefixed with its length, so `(alice, escrow|email)` and
  `(alice, escrow, email)` no longer give the same bytes.
- **BREAKING** — `StorageInterface`: every write to a live vault takes a `VaultGeneration` first
  (`saveFields`, `createEscrow`, `replaceEscrow`, `saveEscrowFields`, `deleteVault`, `deleteArchive`), compared inside the
  write's own transaction. It was `?string $vaultSalt = null`, and `null` skipped the check.
  `replaceWithArchive(VaultGeneration $replacing, VaultRecord $new): string` archives exactly that
  generation: two re-enrolments that read the same vault no longer both succeed, each archiving what
  the other made. `updateVault()` returns the revision it stored; `saveVault()` throws
  `VaultExistsException`, never an upsert.
- **BREAKING** — `StorageInterface::saveEscrow()`, an upsert, becomes `createEscrow()` — insert only,
  `EscrowExistsException` — and `replaceEscrow()`, which needs an escrow there (`EscrowNotFoundException`)
  and re-seals the same escrow key. Measured before: two first `setEscrowFields()` at once each drew an
  escrow key, the second replaced the first, and the fields of the first deposit no longer opened, for
  the holder or through the ceremony — both calls having returned. The deposit that loses the creation
  now reads the escrow that won, and writes under its key.
- **BREAKING** — `reEnroll(VaultGeneration $replacing, …)`: the generation comes from
  `generationOf($userId)`. A userId with no live vault goes through `register()`, and the archive id is
  never null. The vault it sets aside goes through the seal check of an opening: one without a seal, or
  whose seal does not hold, is refused (`VaultTamperedException`) until an operator runs `sealProfile()`
  or `repairProfile()`. Measured before: a level 3 archived a vault under a profile changed in the
  database, and nothing could repair the archive.
- **BREAKING** — `register()` refuses a userId that still holds archives (`VaultExistsException`). After
  `delete()`, whoever registered the name next listed its archives and read them through the service
  with an old secret of the first holder. `eraseAccount()` erases them first — an operator's decision.
- **BREAKING** — `delete(VaultGeneration $generation)`: the holder passes `$session->generation()`, an
  operator `generationOf($userId)`.
- **BREAKING** — `listArchives(UnlockedVault $current)` and `hasEscrow(UnlockedVault $session)` need a
  session on the current vault. Without one, they told anyone how many times an account had been
  re-enrolled, which locks open each archive, and whether it holds an escrow.
- **BREAKING** — `deleteArchive(UnlockedArchive $opened)`: the archive must be opened with one of its old
  locks. A session on the current vault was enough, and after a fraudulent level 3 that session is the
  fraudster's.
- **BREAKING** — a blind index names one account. `StorageInterface::saveFields()` refuses a value
  another account holds for the same field (`DuplicateIndexException`, naming every such field of the
  batch; nothing of it is written), and the shipped adapter enforces it with a unique index.
  A third party who knew the victim's address indexed it on their own account, and after the
  victim's level 3 the lookup named them. `findUserIdByBlindIndex(): ?string` becomes
  `findUserIdsByIndex(): list<string>`: the storage no longer picks a row.
- **BREAKING** — `findUserByField()` throws `AmbiguousLookupException` when several accounts hold the
  value — a database written before 0.7.0, or a storage without the constraint — and
  `InvalidArgumentException` on a field declared shared.
- **BREAKING** — `readArchive()` no longer returns `indexed`. It came from the archive package, which
  whoever writes the database can extend to a field never meant to be looked up: restore with the
  fields your application indexes.
- **BREAKING** — a vault carries a seal (`profile_seal`, an HMAC over the userId, the salt, the
  Argon2id profile and every envelope, present or absent, under a key derived from the blind-index key
  by HKDF). The façade checks it before any derivation and throws `VaultTamperedException` — not
  `WrongSecretException` — when it does not hold, or is missing; every write seals the envelopes it
  leaves. Measured before: a profile changed within the bounds made password, memorized word and
  passphrase each fail as a wrong secret, and the archive made at level 3 kept the false profile; an
  envelope removed from the row, or from an archive, answered as an absent lock while the others
  opened. An archive keeps the row as it was, and so a seal over all of it.
  **A vault written before 0.7.0 opens to no one until an operator runs `sealProfile()` on it.** A
  vault or an archive with an envelope in format v3 was written by a version that seals everything:
  without a seal, the seal was removed — tampering, which `sealProfile()` refuses to seal over.
- **BREAKING** — a database records a check of its blind-index key (an HKDF output, from which the key
  is not computed back) and its `sharedIndexes`, through `StorageInterface::claimSetting()`. A façade
  that brings another key, or another list, is refused when it is built (`InvalidArgumentException`,
  naming which). An empty database records those of the first façade opened on it. **A database that
  already holds vaults and recorded no key — written before 0.7.0 — is not opened until an operator
  adopts its key with `SelfDataGuard::adoptBlindKey()`**, which proves it first: by a lookup the
  database answers (this value, indexed under this key, names this account), by a seal that holds
  under it, or — for a database where no field carries an index — on the operator's word. A database
  that indexes a field refuses that word, and refuses a `sharedIndexes` that omits a field carrying
  shared indexes; a refused lookup names its four possible causes — the key, the field, the value or
  the account.
  Measured before: under another key, every vault and every archive reported tampering one after the
  other, and lookups answered "absent"; under another list, one field was written under two rules; and
  a first façade brought to a 0.6 database with the wrong key recorded it, its lookups answered
  "absent" without an error, and the right key was refused afterwards. A façade reads the settings of a
  database that holds them, and writes nothing there: a read-only copy opens.
- **BREAKING** — no derivation runs under a profile outside `Primitives::PROFILE_FLOOR_*` (the lowest
  profile ever written) and `PROFILE_CEILING_*` (four times the current one): `VaultTamperedException`,
  or `InvalidArgumentException` for a sealed admin key. A stored profile was unbounded, and its cost
  escapes PHP's limits: measured, 3 / 256 MiB took the process from 33 to 296 MiB of resident memory
  under `memory_limit=32M`, and `max_execution_time` only fired once the derivation was over. That
  profile is the ceiling itself: size the host for it, per concurrent derivation.
- **BREAKING** — `UnlockedVault` carries the profile it was opened under (`kdfOpslimit`, `kdfMemlimit`,
  required by its constructor), and a re-seal uses it instead of the profile read from the database
  at that moment. A record claiming another profile than its session stops the re-seal.
- **BREAKING** — `UnlockedVault::getMasterKey()`, `UnlockedEscrow::getEscrowKey()` and
  `UnlockedArchive::session()` are gone. The object that holds the key does the operation:
  `UnlockedVault::encryptField()` / `decryptField()` / `sealLock()` / `createEscrow()` /
  `openEscrow()`, `UnlockedEscrow::encryptField()` / `decryptField()` / `sealToAdmin()`,
  `UnlockedArchive::decryptFields()` / `openEscrow()`. None takes an AAD or a key from the caller.
  What goes is the accessor, not every way out: a key still leaves its object sealed under a secret.
  `sealLock()` under a secret of the caller's choosing, then `UserVault::keyFor()`, gives the master key
  back, as the stored wrap and the password do; `sealToAdmin()` to a key pair of the caller's gives the
  escrow key. Within the process, this is an interface, not a boundary. `FieldCrypter` and
  `EscrowFieldCrypter` keep their signatures and delegate.
- **BREAKING** — `EscrowCeremony` is the only path of the library to an escrow on the administrator's
  side. The admin key is unsealed there, in private methods, after the arbiter's verdict, after the
  intention is written to the audit log and forced to disk, and after the head witness took that
  head out of the machine. `SelfDataGuard::unsealAdminRecoveryKey()`, `getEscrowFieldsAsAdmin()`,
  `getArchiveEscrowFieldsAsAdmin()`, `EscrowVault::unlockAsAdmin()` and `AdminKey::unseal()` are
  gone. Its pieces: `EscrowArbiter` (a named `Verdict` — open, closed, expired, unknown,
  unavailable; only open unseals), of which SelfDataGuard ships none: an arbiter written for every
  deployment would say yes to all of them, and one that throws answers `Unavailable`, the exception's
  class in the intention; `HeadWitness`, required, which takes each head out of the machine and gives
  back the last one it took (`lastHead()`) — never `null` once it took one, and refusing a head that
  does not advance —, and `NoHeadWitness` naming its absence; `EscrowRefusedException`. The intention
  is appended only if the log still holds the witness's last head, checked under the write's lock: a
  log cut or rewritten since stops the ceremony, and the refusal is logged (`log-behind-witness`). A
  witness that holds no head where the log shows a witness took one — of any class but `NoHeadWitness`,
  an intention on the last line included — is refused (`witness-forgot`), and so is a head that is not
  one (`witness-failed`). `EscrowCeremony::seedWitness($anchor)` (`seed-witness --ancre` in the CLI)
  is the operator's act for a new witness, or one that lost its store: once the log is found to hold
  the anchor noted outside, the witness takes the log's head, logged as a ceremony is.
  Measured before: the next ceremony chained on what was left, and handed the witness a lower head
  that `verify-log` then found intact. The arbiter's class, its verdict and the witness's class are in
  the log. Against the administrator alone — the sealed file and its passphrase — it holds nothing:
  a second secret is a later lot.
- **BREAKING** — `bin/escrow-ceremony.php` takes the arbiter and the witness from files the operator
  names (`DATAGUARD_ARBITER_FILE`, `DATAGUARD_WITNESS_FILE`), and builds no façade: the blind-index
  key of zeros it fell back on is gone with it. It read a `litiges` table SelfRecover never had —
  every ceremony against a real SelfRecover database was refused. New commands: `archives <user>
  <case>` and `unlock-archive <user> <archive> <case>`, arbitrated and logged like a read.
- **BREAKING** — two gestures on a lock, in place of five methods that did not mirror one another:
  `setLock(UnlockedVault, Lock, string $secret)` seals a lock or replaces it, and
  `removeLock(UnlockedVault, Lock): bool` takes it off — never the password, and without a write when
  the vault does not have that lock. `changePassword()`, `changeMemorized()` (whose `null` removed),
  `changePassphrase()` and `removePassphrase()` are gone, from the façade and from `UserVault`.
- An absent lock answers as a wrong secret does: `MissingEnvelopeException` now extends
  `WrongSecretException`, carries the same message byte for byte, and is raised after the same
  derivation. Measured before: no derivation and a message naming the missing lock — whoever knew a
  name learned which locks the account carries, from the reply or from its time (42 ms against
  42 ms now). The class still tells them apart for the integrator's own log; a reply that differs on
  it gives the oracle back. Code that caught `MissingEnvelopeException` after `WrongSecretException`
  no longer reaches that branch.
- **BREAKING** — `AuditLog::verify(string $anchor)` takes its anchor; `verifyUnanchored()` names the
  check that cannot see a cut tail. Both report `quarantined`.
- `AuditLog::append()` puts in quarantine a tail of lines that do not have the shape of an entry — what
  a write cut short by a crash leaves —: a signed entry, chained on the last verified one, that records
  how many lines it sets aside and their SHA-256, then its act. It first writes the end of line the cut
  write lacks. Measured before: a line that was not JSON made every append throw, and a JSON line signed
  with the wrong key, at the end, had the next acts chain on it. An entry whose signature does not hold,
  or a signed entry where the chain does not lead, is a break: never quarantined, `append()` refuses,
  `verify()` says `chain`. Bytes changed after their quarantine break it too. The event key
  `AuditLog::RESERVED_KEY` is the log's own.
- `AuditLog::append(array $event, ?string $anchor = null)`: given a head, it appends only if the log
  still holds it, checked under the write's lock, and throws `AuditAnchorException` (`truncated` or
  `rewritten`) otherwise. `readAll()` returns the chain `verify()` walks —
  quarantined lines are not entries — and refuses a log broken in the middle.
- `StorageInterface::updateVault()` writes the record's profile and seal as well as its wraps.
- The façade's read-back compares the salt first, then the revision, then every wrap (`wrap_pwd`,
  `wrap_recov`, `wrap_phrase`) and the Argon2id profile, after every write — `changePassword()` and
  `changeMemorized()` were not read back. A vault returned for another userId than the one asked for
  is refused: a case-insensitive collation on `user_id` opens it under another spelling.

### Added

- `Aad::of(string ...$segments)` binds the ciphertext; it refuses no segment at all. `Aad::none()` says
  explicitly that nothing binds it, and differs from `Aad::of('')`. `Aad::legacy(string $raw)` rebuilds
  the flat AAD of a v1 or v2 blob in order to read it; `encrypt()` refuses it.
- The v3 AAD carries a domain: rewriting a stored blob's prefix to another format makes its tag fail.
- `decrypt()` refuses an `Aad` that does not match the blob's format, and names the mismatch.
- `Primitives::decryptAcrossFormats($blob, $key, $current, $legacyAad)` routes a v3 blob to `$current`
  and an older one to `Aad::legacy($legacyAad)`.
- `EncryptedBlob::bindsItsContext()`, true for a format v3 blob, whose AAD carries a domain.
- `FieldCrypter::aadFor()`, `EscrowFieldCrypter::aadFor()` and `EscrowVault::wrapAad()` are public, for
  tools that read or migrate stored blobs.
- `VaultGeneration` (userId + user_salt), from `UnlockedVault::generation()`, `VaultRecord::generation()`
  or `SelfDataGuard::generationOf()` — the last one for an operator or a level-3 flow, never for a
  route a visitor reaches.
- `eraseAccount(string $userId): int` erases the live vault and every archive in one transaction, and
  works on a userId left with archives only.
- `sealProfile(string $userId): bool` — the operator's step after upgrading: it seals a vault written
  before 0.7.0, trusting the row as it stands. `repairProfile(string $userId): bool` puts back the
  profile a seal vouches for, trying `Primitives::PUBLISHED_PROFILES` — an HMAC each, no Argon2id, no
  secret of the holder. An archive keeps the seal of its vault; one taken before 0.7.0 has none, and
  is opened under its recorded profile as before. `openArchive()` derives under the profile the seal
  vouches for, trying the published profiles when the recorded one does not hold: an archive whose
  profile was changed in the database, while it was taken or since, opens under the true one, and
  nothing reports the change. `listArchives()` reads the locks of an
  archive from the archive itself, the bytes its opening uses; a package that no longer reads is
  refused as tampering, naming the archive, where a `JsonException` or a `TypeError` reached even
  `register()`. `adoptBlindKey()`, `StorageInterface::loadSetting()`, `hasVaults()` and
  `indexedFields()` are new.
- `Storage\Conformance` and `bin/storage-conformance.php <connection.php>`: the contract played against
  an implementation — 21 cases, six of them racing four processes and each played ten times, among them
  a first escrow created twice at once, writes that name the generation a level 3 replaces at the same
  instant, and one setting claimed by several at once. One race let a storage that checks, then writes
  without a pause, through about once in ten: a pass stays a presumption, which ten rounds make a strong
  one. A storage
  that compared the generation outside its write's transaction passed every case of the first version
  of the suite. An implementation that does not
  pass it is not conformant. It writes under random `conformance-<hex>-…` userIds and erases each of
  them, so it runs against a database that already holds accounts; the three settings it claims stay,
  under names of the same form, which nothing reads.

- `new SelfDataGuard($storage, $blindKey, sharedIndexes: ['phone'])`: the indexed fields several
  accounts may hold the same value of. They are stored as `sharedIndex`, never name one account, and
  are looked up with `findUsersByField(): list<string>`.
- `SqliteAdapter` gains `selfdataguard_fields.shared_index` and the unique index
  `selfdataguard_fields_blind_unique`, in place on opening. A database where one value is held by
  several accounts is refused, with the fields named: see below.

### Removed

- **BREAKING** — `purgeArchives()`: `eraseAccount()` replaces it.

### Tests

- 605 checks across thirteen suites on PHP 8.4 (was 388 across eleven): primitives 46 → 56, escrow
  36 → 63, audit 23 → 35, ceremony 22 → 33, facade 67 → 116, storage 60 → 64, migration 15 → 37, archive 26 → 30, vault 58 → 64, `sanity_keys` (20) —
  a closed list of the public methods of each key-holding class, each of them called with a known
  key inside and the key looked for in what comes back, and no public method of the object layer
  taking a key but `adoptBlindKey()`, which takes the server key as the constructor does; seen failing
  on four planted defects —, and
  `sanity_conformance` (52), which plays the suite against the shipped adapter and against twenty-one
  storages that each break one clause: each fails on the case that names it. The racing cases catch the five that check, then
  write in a second statement — they pass every sequential case. Three storages written wrong on purpose — a case-insensitive
  `user_id`, an insert overwritten before its read-back, an update reported and never written — are
  each refused by the façade. Two properties had no test: a v2 blob written by 0.6.x still reads (a frozen string,
  also read by 0.6.2's code), and an archived ciphertext planted back into the live vault fails,
  because `reEnroll()` draws a new master key. The vaults "written before 0.7.0" of `sanity_migration`
  are written as 0.6.x wrote them, format v2 under the bare userId; they were format v3, which no
  released version wrote. Five canaries were seen failing, each on its own case, and forty more,
  one per fix made after review, each on its line.
- The libsodium/OpenSSL cross-check in `sanity_primitives` gives each read its own `try`: a regression
  in the legacy path no longer stops the suite before the checks that follow.

### Migration risk — rolling back to 0.6.2

Measured on four databases, read back by 0.6.2:

- Created by 0.6.2, then opened and read by 0.7.0: 0.6.2 still opens it. Reading writes nothing.
- One field written by 0.7.0: 0.6.2 still logs in and reads the other fields by name, but a read of
  every field fails.
- A vault created by 0.7.0, or re-sealed by it (a password change, or any other re-seal path): 0.6.2
  can no longer log in.

Each failure is loud (« Blob format SDG3 is unknown to this version of SelfDataGuard »); nothing is
misread. Do not roll back after a write.

### Before upgrading

- Code that calls `Primitives` directly passes an `Aad::of(...)` for every new write. Data written
  before 0.7.0 is read with `decryptAcrossFormats()` and the flat string used before.
- A `StorageInterface` implementation of your own takes the new signatures, and compares the
  generation inside each write's transaction — throwing `VaultNotFoundException` when the userId has
  no live vault, `StaleVaultException` when it has another. A generation received and not compared
  breaks nothing visible: run `bin/storage-conformance.php` against it before it serves anyone.
  `saveEscrow()` splits into `createEscrow()`, enforced as an insert by the storage itself (a unique
  key on `user_id`), and `replaceEscrow()`. `claimSetting()`, `loadSetting()`, `hasVaults()` and
  `indexedFields()` are new: the first value written under a name stays, enforced by a unique name,
  and a database that holds it is read without a write.
- A `HeadWitness` of your own implements `lastHead()`: the last head it took, as `seq:hmac`, or `null`
  before its first — never after. Its `witness()` refuses a head that does not advance. Its store lives
  off the machine, append-only, and is never restored from a backup: put back to an older head, it
  vouches for a log cut back to that head. A new witness, or one that lost its store, is seeded with
  `seed-witness --ancre <seq:hmac>`, the head noted at the last verification. A new log secret opens a
  new log: verify the old one a last time against its anchor and keep it, start the new one in a new
  file, and empty the witness's store — a log with no intention takes a witness that holds none.
- **A database written before 0.7.0 adopts its blind-index key first**, before any façade opens it:
  `SelfDataGuard::adoptBlindKey($storage, $blindKey, $sharedIndexes, $userId, $field, $value)`, with a
  value you know is indexed for that account, written exactly as it was indexed; `$sharedIndexes` names
  every field that carries shared indexes. Only a database where no field carries an index adopts
  `adoptBlindKey($storage, $blindKey, $sharedIndexes)` on your word. A wrong key is refused there,
  before it can be recorded.
  Keep the key with the database's backups: every seal and every index is computed under it, and a
  façade that brings another is refused. A read-only copy of a database that recorded its key opens.
- Every write of a vault row goes through the façade: one written beside it, through `UserVault` and
  the storage, is refused as tampering.
- Changing the shared fields later is a migration: move the values of the field between
  `blind_index` and `shared_index`, and write the new list, sorted, as JSON, under
  `selfdataguard.shared-indexes` in `selfdataguard_settings`, in one transaction.
- **After upgrading, before serving**: call `sealProfile($userId)` once for every account. Until then
  its vault opens to no one, as a tampered one would. The call trusts each row as it stands: run it on
  a database nobody else is writing to.
- **Before opening a database with 0.7.0**, find the values several accounts hold — the adapter
  refuses to open while any is left. On a table written before 0.7.0, add the column the second remedy
  below writes to first: `ALTER TABLE selfdataguard_fields ADD COLUMN shared_index TEXT;`

  ```sql
  SELECT field_name, blind_index, GROUP_CONCAT(user_id) FROM selfdataguard_fields
  WHERE blind_index IS NOT NULL GROUP BY field_name, blind_index HAVING COUNT(*) > 1;
  ```

  For each, either leave the value to its holder (`UPDATE selfdataguard_fields SET blind_index = NULL
  WHERE user_id = :other AND field_name = :field`), or declare the field shared — move every value of
  it (`UPDATE selfdataguard_fields SET shared_index = blind_index, blind_index = NULL WHERE field_name
  = :field`) and pass it in `sharedIndexes`. Which account owns a value is not something the library
  can decide.
- Index a value once the account has proven it holds it (a confirmation mail, a code): whoever
  indexes it first keeps it, and `DuplicateIndexException` tells the second one it is taken.
- `changePassword($s, $p)` → `setLock($s, Lock::Password, $p)`; `changeMemorized($s, $m)` →
  `setLock($s, Lock::Memorized, $m)`, and with `null` → `removeLock($s, Lock::Memorized)`;
  `changePassphrase()` and `removePassphrase()` alike.
- Code that read the master key or the escrow key calls the method that does the operation instead;
  a test that compared keys compares what they open.
- `AuditLog::verify()` without an anchor → `verifyUnanchored()`.
- An admin read goes through `new EscrowCeremony($storage, $log, $arbiter, $witness, $operator)` and
  its `readEscrow()` / `readArchiveEscrow()` / `listArchives()`; the CLI needs
  `DATAGUARD_ARBITER_FILE` and `DATAGUARD_WITNESS_FILE`, and no longer reads `DATAGUARD_BLINDKEY_FILE`.
- Façade calls: `reEnroll($dg->generationOf($id), …)`, `delete($session->generation())`,
  `listArchives($session)`, `hasEscrow($session)`, `deleteArchive($dg->openArchive(…))`,
  `eraseAccount($id)` for `purgeArchives($id)`.
- An application that gives a name back after `delete()` has an operator run `eraseAccount()` first:
  `register()` refuses a name that still holds archives.

## [v0.6.2] — 2026-10-15

A patch release. No signature changes.

### Fixed
- `AuditLog::append()` calls `fsync()` after `fflush()`. `fflush()` hands the line to the kernel, not to
  the disk: a power cut could lose the entry while the act it records stayed done. An append that
  cannot be forced to disk now raises, like a short write.

### Tests
- 388 checks across the eleven suites on PHP 8.2 and 8.4 (was 386), 384 on PHP 8.1. The new check was
  seen failing on 0.6.1 first. CI now requires each suite's exact total on PHP 8.4, not only its exit
  code: a suite that skips a check, a suite with no declared total and a total with no suite all fail
  the build. On PHP 8.1 and 8.2 it still relies on the exit code.

## [v0.6.1] — 2026-10-14

A patch release. No signature changes.

### Security
- `UnlockedVault` and `UnlockedEscrow` mask their key in `var_dump()` and `print_r()` (`__debugInfo()`)
  and refuse to be cloned: a copy would carry the key out of `lock()`'s reach. `var_export()` reads
  properties directly and is not covered; the rule is still never to log these objects.
- The facade and `AuditLog` mask `blindKey` and `auditSecret` the same way.
- `blindKey` (facade constructor, `BlindIndex::compute()`) and `auditSecret` (`AuditLog` constructor)
  carry `#[\SensitiveParameter]`: an exception raised there no longer copies them into its trace. The
  0.6.0 entry announced the attribute on every parameter that carries a secret; these three were
  missing.
- ⚠️ The attribute only takes effect from PHP 8.2. On PHP 8.1, which SelfDataGuard supports, it is
  ignored: a trace there still carries these secrets, and only `zend.exception_ignore_args` strips
  them. The trace checks say so on 8.1 instead of failing.

### Tests
- 386 checks across the eleven suites (was 373). Every new check was seen failing on 0.6.0 first. The
  trace checks force `zend.exception_ignore_args` off and first check that a public argument is in the
  trace; otherwise they would pass on an empty one.

## [v0.6.0] — 2026-10-03

A review of the project's architecture raised seven findings on SelfDataGuard. Six are
closed here; the seventh, the replay of an earlier vault revision, is documented as a
limit (whitepaper §8.1).

### Added — the Argon2id profile is stored

- `selfdataguard_vaults.kdf_opslimit` and `kdf_memlimit`, as the last columns. A 0.5.x
  database migrates in place on first opening, its rows taking the pre-0.6.0 profile
  (`Primitives::LEGACY_*`, frozen); a 0.4.0 one migrates in one go.
- `VaultRecord::$kdfOpslimit` and `$kdfMemlimit`. Unlocking uses the record's profile,
  every re-seal keeps it, and `register()` sets the current one: changing
  `Primitives::ARGON2_*` no longer locks existing vaults out.
- The sealed admin key records its profile: `v2:<ops>:<mem>:<salt>:<blob>`. The
  pre-0.6.0 `salt:blob` opens under `LEGACY_*`; an unknown format version, a
  non-numeric profile or a missing field is refused before any derivation.
- **BREAKING** — `VaultRecord` requires `kdfOpslimit` and `kdfMemlimit`, by name; there is
  no default. A default would be the current constants, and a `StorageInterface`
  implementation that does not read the columns back would open every vault under them
  instead of its own profile, unnoticed until the constants change. Such an implementation
  now fails at its first read. The façade also reads the profile back where it reads
  `wrap_phrase` back.

### Added — the escrow admin wrap names its account

- `wrap_admin` seals `tag ‖ len(userId) ‖ userId ‖ escrow_key`, and `unlockAsAdmin()`
  refuses one that names another account than its record. A sealed box has no AAD:
  before, one account's `wrap_admin` copied into another's row opened as that row's.
- A pre-0.6.0 `wrap_admin`, the bare 32-byte key, still opens. `EscrowVault::
  isAccountBound()` tells it apart by length, without the admin key.
  `SelfDataGuard::rebindEscrowAdmin($session, $adminPublicKey)` re-seals it, to the key it
  is given: nothing can check, without the admin secret key, which key the old wrap was
  sealed to, so pass the one the escrow was created with. `setEscrowFields()` leaves an
  existing `wrap_admin` as it is.
- What this does not do: authenticate the escrow content. Whoever writes to the database
  can, with the admin public key, seal a new compartment for an account and fill it.

### Added — the escrow audit log can be anchored

- `AuditLog::verify(?string $anchor)`: the anchor is `seq:hmac`, a head recorded earlier
  off the machine. A missing entry `seq`, or another HMAC there, fails with reason
  `truncated` or `rewritten`; so does a missing log. `verify()` returns the current
  `head`.
- `bin/escrow-ceremony.php verify-log [--ancre seq:hmac]` prints that head, to be written
  down elsewhere. `--ancre=seq:hmac` reads the same; any other option exits 2 rather than
  verifying without an anchor. Without an anchor, a log whose end was cut off still
  verifies.

### Added — frozen Argon2id vectors from a second implementation

- `tests/vecteurs-argon2.json`: the keys of the three locks for fixed inputs, computed by
  `tests/vecteurs_argon2.py` with argon2-cffi and the construction written out by hand.
  `sanity_vecteurs.php` replays them against the library, and CI recomputes them.

### Changed

- The field name `escrow` is reserved. It is the AAD context of the escrow user-wrap
  (`userId|escrow`), under the same master key. `setFields()` refuses it; `getFields()`
  refuses it by name and leaves it out, undecrypted, of a read of every field, as does
  `readArchive()`.
- `AdminKey::generate()` requires `UserVault::PASSWORD_MIN_LEN` (12 bytes). `unseal()`
  still opens a key sealed under a shorter passphrase.

### Fixed

- A sealed admin key whose Argon2id profile is out of range throws
  `InvalidArgumentException`, not `SodiumException`; the ceremony logs it as
  `sealed-key-unreadable`, no longer as `bad-passphrase`.
- `AdminKey::unseal()` wipes the derived key when decryption throws too.

### Documented

- `userId` is compared byte for byte; a service whose accounts ignore case maps the name
  to the account's own before every call (README, whitepaper §7, rule 9).
- `changePassword()` and `changeMemorized()` are re-seal paths too, after SelfRecover's
  write (rule 8).
- The replay of an earlier revision, and why the vault does not close it (§8.1).

### Migration risk — rolling back to 0.5.x

Measured with a database and an admin key written by 0.6.0, then read by 0.5.1: the
vault opens, the password changes, the holder reads the escrow. The administrator can no
longer open an escrow that 0.6.0 created or re-sealed (« escrowKey must be exactly 32
bytes »), and 0.5.1 cannot unseal an admin key generated by 0.6.0 (« invalid salt »).
Keep an admin key sealed before 0.6.0, and do not roll back after an escrow write.

### Before upgrading

- A private field named `escrow`, written by an earlier version, is no longer read:
  `SELECT COUNT(*) FROM selfdataguard_fields WHERE field_name = 'escrow'` must return 0.
  Rename such a field with 0.5.x first.
- A `StorageInterface` implementation of your own must pass `kdfOpslimit` and
  `kdfMemlimit` to `VaultRecord`, from the two new columns.

Tests: 373 checks across 11 suites, on PHP 8.1, 8.2 and 8.4; twelve new CI canaries, each
seen red with its fix removed.

## [v0.5.1] — 2026-10-02

### Fixed — PHP 8.1 and 8.2: the storage left its transaction open

0.5.0 opened its transactions with `exec('BEGIN IMMEDIATE')` and closed them with
`PDO::commit()`. Before PHP 8.4, PDO does not see a transaction opened by `exec()`:
`commit()` threw « There is no active transaction », and the transaction stayed open —
the write neither committed nor rolled back, and the next write on that connection met an
inconsistent state. Reported by an integrator on Debian 12 (PHP 8.2): the first escrow
deposit failed. The CI ran PHP 8.4 only and could not see it.

The storage now closes in SQL what it opens in SQL (`COMMIT`, `ROLLBACK`) and tracks its own
transaction itself instead of asking PDO. A caller's transaction opened in plain SQL, which
PDO before 8.4 does not report either, is recognised by SQLite's refusal of a second
`BEGIN`, and the write nests in it through a savepoint. `sanity_storage` gains both cases:
a plain-SQL caller transaction, and a second connection that must read the committed write
and take the write lock.

### Fixed — PHP 8.1 and 8.2: the audit log named the wrong cause

`AuditLog::readAll()` refused, as it must, to read an unreachable log as « no events », but
before PHP 8.4 it named the wrong cause: a log written by the same process stayed in PHP's
stat cache after its directory was closed, `is_file()` answered « present », and the error
said « present but unreadable » instead of « not traversable ». The guarantee held, the
diagnosis did not. The cache entry for the log is now cleared before the check. Found by the
PHP 8.1/8.2 CI job below on its first run.

### Added — the suites run on PHP 8.1 and 8.2 in CI

`composer.json` declares PHP 8.1 or later. A CI job now runs the ten SelfDataGuard suites,
the SelfRecover coupling check and the cross-module recovery walk on PHP 8.1 and 8.2, next to
the main job on 8.4. Every suite runs even after a failure, so that one red suite does not
leave the next ones unproven on that version.

## [v0.5.0] — 2026-10-01

A vault paired with SelfRecover can now survive every recovery path, provided the integrator
re-seals it (`recover()`) or re-enrols it (`reEnroll()`). Level 1 only gives the server the
passphrase, which opened no envelope; level 3 leaves no old secret at all, and the only way
out was to delete the vault.

### Added — a third lock: the SelfRecover passphrase

- `wrap_phrase` ← XChaCha20-Poly1305(master key, Argon2id(normalised passphrase,
  sha256(user_salt ‖ "/dataguard/passphrase")[:16])), AAD = userId like the other two.
  The context differs from the memorized word's: the same string set on both locks gives
  two unrelated keys.
- The passphrase is normalised exactly as SelfRecover's `Recovery::normaliserPassphrase()`
  does — edges trimmed, whitespace runs reduced to one space, no `/u` modifier (with it,
  U+00A0 and U+2003 would fold on one side only). `bi-self/selfrecover/tests/
  sanity_couplage_dataguard.php` holds the two together.
- `PASSWORD_MIN_LEN` applies when sealing a passphrase, never when unlocking.
- `UserVault`: `register(…, ?passphrase)`, `unlock(record, Lock, secret)`,
  `unlockWithPassphrase()`, `changePassphrase()`, `removePassphrase()` — removal is its own
  method, so that a recovery result without a new passphrase cannot drop the lock.
  `VaultRecord::$wrapPhrase` is the last constructor parameter, default `null`.
- Enum `Lock`: `password`, `memorized`, `passphrase`.

### Added — `recover()`: one call per SelfRecover recovery

`SelfDataGuard::recover(userId, Lock, secret, newPassword, ?newPassphrase)` opens the vault
with whatever secret the server holds, re-seals the password — and the passphrase if a new
one is given — in one conditional write. Level 1: the old passphrase. Level 2 by code: the
memorized-word digest. Level 2 by device, where the server holds nothing that opens the
vault: at the next secret the user gives, with the current password. On its own it is an
Argon2id oracle with no rate limit: call it right after SelfRecover accepted a recovery,
behind its counters, and rate-limit the device catch-up like the login.

### Added — a replaced vault is archived, not destroyed

- `reEnroll(userId, password, ?memorized, ?passphrase)` — level 3. Every Argon2id runs
  first, then one transaction sets the live vault aside and inserts the new one
  (`StorageInterface::replaceWithArchive()`). A failure anywhere changes nothing.
- An archive keeps the envelopes, private fields and escrow exactly as stored — nothing is
  decrypted — plus the Argon2id profile in force and a format version: it cannot be
  re-sealed after a profile change, nobody holds its key in between. That profile is the
  code's, since live vaults do not store theirs: change it only after re-sealing every live
  vault. Blind indexes are
  not archived; each field keeps `was_indexed` for a restore to index the same ones.
- `openArchive(current session, archiveId, Lock, oldSecret)` needs a session on the
  **current** vault and an old lock: old secrets are what may have leaked before a level-3
  recovery. `readArchive()` returns private fields, escrow fields, and the indexed names.
- `getArchiveEscrowFieldsAsAdmin()` mirrors `getEscrowFieldsAsAdmin()` for an archive.
- `listArchives()`, `deleteArchive(current session, id)`, `purgeArchives(userId)`. Any
  number of archives per account: a second level 3 does not destroy the first. Archive
  ids are random (128 bits).

### Changed — BREAKING (API and storage contract)

- `UnlockedVault` carries the `user_salt` of the vault it was opened on, a required
  constructor parameter. Every façade read and write, and every `UserVault::change*()`,
  refuses a session from another vault of the same userId (`StaleVaultException`) — for
  writes, inside the write's own transaction: `saveFields()`, `saveEscrow()`,
  `saveEscrowFields()` and `deleteArchive()` take the expected `user_salt`, and the façade
  passes it.
- `StorageInterface` gains `replaceWithArchive()`, `listArchives()`, `loadArchive()`,
  `deleteArchive()`, `purgeArchives()`. An implementation without them fails at load
  time. It must also persist `wrap_phrase`: the façade reads it back after every write
  and throws if it was dropped.
- `updateVault()` writes only where `user_salt` and `revision` still match the record's,
  never rewrites the salt, and bumps the revision: a record read before a re-enrolment
  cannot overwrite the new vault, and of two requests that read the same vault, the second
  to write gets `StaleVaultException` instead of silently undoing the first.
- `delete()` / `deleteVault()` leave archives. Erasing an account calls `purgeArchives()`
  too — a separate decision, so that a fraudulent level 3 followed by an account deletion
  cannot erase the legitimate holder's archives.
- Typed exceptions, all `RuntimeException` subclasses, so existing catches still work:
  `WrongSecretException`, `MissingEnvelopeException`, `VaultNotFoundException`,
  `StaleVaultException`.

### Changed — stored format (schema)

- `selfdataguard_vaults.wrap_phrase` and `revision`, as the **last** columns, in that
  order. A 0.4.0 database is migrated in place on first opening: `PRAGMA table_info`, then
  `ALTER TABLE … ADD COLUMN`, checked again under `BEGIN IMMEDIATE` so that two processes
  opening the same old database do not both add it. Inside a caller's transaction, a
  savepoint — and if the caller rolls back, the migration goes with it: build a new
  adapter.
- `archived_at` is stored in UTC, so that the order of archives survives a DST change.
- New table `selfdataguard_archives`, created like the 0.2.0 escrow tables were.

### Migration risk — rolling back to 0.4.0

- 0.4.0 does not see the archives, and its `deleteVault()` does not remove them.
- 0.4.0 rewrites vaults without naming `wrap_phrase`, which keeps its value: once
  SelfRecover replaces the passphrase, the consumed one keeps opening the vault.
  Roll back only a database with neither a passphrase lock nor an archive, or remove both
  first.

### Removed

- `Primitives::aesGcmEncrypt()` and `aesGcmDecrypt()`, deprecated in 0.4.0. Reading blobs
  written before 0.4.0 does not use them and is kept: it cannot be removed while an archive
  may hold such a blob.

### Security

- `#[\SensitiveParameter]` on the admin secret key (`getEscrowFieldsAsAdmin()`,
  `getArchiveEscrowFieldsAsAdmin()`, `EscrowVault::unlockAsAdmin()`): with
  `zend.exception_ignore_args=0`, PHP's built-in default, it appeared in plain in
  `getTrace()`.

### Fixed — concurrent audit appends broke the chain

`AuditLog::append()` read the chain outside the lock that guarded its write. Two
processes appending at the same moment took the same `seq` and `prev`, and `verify()`
failed from that entry on — measured: four writers of 150 appends each broke the chain
at its second entry, on every run. The read and the append now happen under one
exclusive lock. `tests/sanity_audit.php` gains the four-writer case. No format change:
existing logs verify as before.

### Fixed — the storage left a transaction open, could not write inside one, and failed under a concurrent writer

`saveFields()` raised a `RuntimeException` inside a transaction that only a `PDOException`
closed: the next `beginTransaction()` on the connection threw. And no write could happen
inside a caller's transaction. Writes now go through one helper that rolls back on any
`Throwable` and, inside a foreign transaction, uses a savepoint named after the instance.

That helper opens its own transactions with `BEGIN IMMEDIATE`. PDO's deferred `BEGIN` read
first and wrote second, and SQLite refuses that upgrade while another connection writes:
« database is locked » at once, the busy timeout ignored. Measured on a re-enrolment
during another write; it now waits for the lock.

### Fixed — two updates of the same vault lost one

`updateVault()` rewrote the whole row: a password change landing after a passphrase
removal put the revoked passphrase back. The `revision` column makes the second writer
fail instead (see « Changed — BREAKING »).

### Fixed — a whitespace-only passphrase

It reached the derivation and failed as « Memorized secret must not be empty ». It is now
refused as an empty passphrase, under its own name.

### Documentation

- **A password-only vault does not survive a SelfRecover recovery.** `register()` with the
  password alone seals the data key under that password; SelfRecover levels 1 and 2 replace
  it. The contract of `register()` and the README « Coupling with SelfRecover » say so, with
  `recover()` per path and `reEnroll()` at level 3. Reported by an integrator running both
  modules together; no vault was lost.
- **The Argon2id profile is not stored in live vaults.** Changing `ARGON2_OPSLIMIT` or
  `ARGON2_MEMLIMIT` makes every existing envelope fail as a wrong password would. Stated on
  the constants; archives store theirs.
- The README said the memorized word is « never transmitted in plain »: true of SelfRecover,
  not of SelfDataGuard, which receives its secrets server-side. It now says what the server
  receives on each path.

## [v0.4.0] — 2026-09-26

### Changed — BREAKING (stored format) — XChaCha20-Poly1305 for every write

Up to 0.3.0, every blob was AES-256-GCM through libsodium, which serves it only with
hardware support: AES-NI on x86-64, plus AVX since libsodium 1.0.19, and the ARMv8
crypto extensions since 1.0.19. On a CPU without them — a Celeron or Atom without
AVX under a recent libsodium, a Raspberry Pi 4 under any version — the library could
neither write nor read, and its error blamed AES-NI whatever the actual cause.

- `Primitives::encrypt()` writes XChaCha20-Poly1305 (IETF), computed in software, in
  constant time, on every CPU, with a random 192-bit nonce.
- **Blobs are versioned.** A new blob is stored as `SDG2.` followed by
  `base64(nonce ‖ ciphertext ‖ tag)`. `.` is not a base64 character, so no blob
  written before 0.4.0 can begin with the prefix. An unknown `SDG<n>.` prefix is
  refused as "written by a newer version".
- **Blobs written before 0.4.0 stay readable.** `Primitives::decrypt()` reads both
  formats: AES-256-GCM through libsodium where it serves AES, through OpenSSL
  elsewhere. When neither is available it throws `LegacyCipherUnavailableException`,
  which names the causes. `UserVault`, `EscrowVault` and the ceremony CLI let it
  through instead of reporting a wrong password or a bad passphrase.
- **No migration.** An existing blob stays AES-256-GCM until one of the existing
  write paths replaces it (password change, field update).
- ⚠️ **Once 0.4.0 has written a blob, 0.3.0 cannot read it.** It refuses it as
  invalid base64: the failure is loud, not a misread. Roll back only a database that
  0.4.0 has not written to.
- `Primitives::NONCE_LEN` is now 24.

### Deprecated

- `Primitives::aesGcmEncrypt()` and `aesGcmDecrypt()` delegate to `encrypt()` and
  `decrypt()`. Despite its name, `aesGcmEncrypt()` now writes XChaCha20-Poly1305.
  Both are removed in 0.5.0.

### Added

- `#[\SensitiveParameter]` on every key, plaintext, password, memorized secret and
  passphrase parameter. From PHP 8.2 they no longer appear in stack traces, whatever
  `zend.exception_ignore_args` says. Under PHP 8.1 the attribute is inert.
- `ext-openssl` in `suggest`: it reads AES-256-GCM blobs on a CPU where libsodium
  does not serve AES.
- `sanity_primitives.php`: the IETF XChaCha20-Poly1305 test vector
  (draft-irtf-cfrg-xchacha-03, A.3.1); a frozen AES-256-GCM blob that must decrypt
  forever; libsodium and OpenSSL reading each other's blobs. `sanity_vault.php`: a
  vault whose wrap was written as AES-256-GCM by OpenSSL still unlocks.

### Fixed

- `sanity_fields.php` flipped a byte after `base64_decode()` of the whole stored
  string. With a prefix, that decode also reads the letters of `SDG2`, and the
  "tampered blob" check passed because the blob was garbage, not because the tag
  failed. It now alters the ciphertext through `EncryptedBlob` and checks the reason.

## [v0.3.0] — 2026-09-07

### Changed — BREAKING (stored format) — the memorized secret is derived with Argon2id

`Primitives::deriveFromMemorized()` used a single HMAC-SHA256 pass, and its output
went straight in as the AES-256-GCM key that unwraps `data_master_key`. Measured
before and after on the same host: **0.0064 ms per attempt against 47.9 ms — a
factor of 7 492, about 13 bits of added work**. On a slower deployment host the
factor measured 78 100. Both keys open the same `data_master_key`, and `wrap_recov`
is attacked offline with no attempt counter, so the pair was only ever as strong as
its cheaper door. The password path is unchanged at 44.8 ms: the two doors now cost
the same, which was the point.

- `deriveFromMemorized()` now uses Argon2id with the same profile as
  `deriveFromPassword()`. The free-length context is condensed into the 16-byte salt
  Argon2id requires; a salt is not a secret and only has to be unique per target.
- **`wrap_recov` produced before this change cannot be opened by this version.**
  The public API is unchanged — callers still pass a plain string — but the stored
  format is not. No migration ships because none was needed: every deployment
  measured held zero recovery wraps. **This was not verified on every host**; see
  below.
- `deriveFromMemorizedLegacyV1()` is kept for DIAGNOSIS ONLY. It lets
  `unlockWithMemorized()` answer "this vault predates the Argon2id derivation,
  re-seal it" instead of "invalid memorized secret", which would send someone
  hunting for a typo in a secret that is correct. It never grants access, and a
  sanity control fails if it ever does.

### Added

- `UserVault::PASSWORD_MIN_LEN = 12`, enforced in `register()` and
  `changePassword()`. The whitepaper had promised this refusal since v0.1 and no
  line of code applied it. Length is not entropy — twelve identical letters clear
  the bar — and the error message says so rather than overselling the rule.

### Not done, on purpose

**No entropy floor is enforced on the memorized secret.** Argon2id buys a
multiplier, not entropy: a weak word is still ~13 bits of guessing plus ~13 bits of
cost. A floor high enough to matter (77 bits) would end the "one memorized word,
two uses" pairing with SelfRecover that the whitepaper sells elsewhere — a design
decision, not a setting. It is now stated as an open question in whitepaper §2.3
instead of being answered silently in either direction.

### Fixed — documentation that described something else than the code

`docs/whitepaper-fr.md` announced `Argon2id … p=4`, a parameter
`sodium_crypto_pwhash` does not expose; a refusal of passwords under 12 characters
and against breach lists that no code applied; and a 30-bit floor presented as a
recommendation with nothing behind it. The `p=4` claim is corrected with the reason,
the password rule now exists in code, no blocklist is claimed since none ships, and
the memorized-secret paragraph says plainly what is and is not enforced.

### Migration risk, and what was actually measured

Changing the derivation changes the stored format of `wrap_recov`. Whether that
costs anyone anything depends on one number — how many exist — so it was counted
rather than assumed, on 2026-09-06:

| host | vaults | `wrap_recov` | how |
|---|---|---|---|
| dev | 3 | **0** | `sqlite3 -readonly`, witness `SUM(wrap_pwd IS NOT NULL)` = 3 |
| public demo | 0 | **0** | `sqlite3 -readonly`, witness `pragma_table_info` = 1, no journal created |
| production NAS | — | **inferred 0** | no caller passes a memorized secret (grep with positive witness). `sqlite3` is absent from that host and its container, and opening a production database by other means can write a journal — so this one is a deduction, not a measurement, and is stated as such |

No migration therefore ships. Should a recovery wrap exist somewhere unmeasured,
its holder loses that door on upgrade and must re-seal via `changeMemorized()`
after unlocking by password — `unlockWithMemorized()` names that case explicitly
instead of reporting a wrong secret.

### Fixed before tagging — 2026-09-26

The version shipped on 2026-09-07 and was never tagged; the tag carries these too.

- **The public demo's API answered 500 on every call.** `demo/selfdataguard/api/_bootstrap.php`
  required an autoloader left behind when the library moved to `self-security/selfdataguard/`.
  It now loads the library where it lives; checked end to end on a copy (register, unlock by
  password and by memorized word, wrong word refused).
- The demo page announced v0.2.0 and described the memorized path as HMAC-SHA256.
- `composer.json` described "memorized HMAC".
- `docs/whitepaper-en.md` trailed the French edition: `p=4`, the SelfRecover formula in
  `/recover` instead of `|v2` + salt, independence argued from HMAC on both sides, and
  deployment rules (breach lists, a 30-bit floor) the library does not apply.

## [v0.2.0] — 2026-08-21

### Added — Escrow compartment (recovery-escrow sub-vault)

Consented, admin-recoverable subset of a user's vault (integration design cases "B'").
Lets a locked-out user's account be recovered by an admin — without ever
exposing the private zone.

- **Escrow layer** (`src/Escrow/`)
  - `EscrowVault::create/unlockAsUser/unlockAsAdmin` — a **dedicated escrow_key**
    (distinct from the vault master key), double-wrapped: `wrap_user` =
    AES-256-GCM(escrow_key, master_key) for daily user access; `wrap_admin` =
    libsodium anonymous sealed box to an admin recovery public key.
  - `AdminKey::generate/unseal` — admin recovery keypair whose **secret key is
    passphrase-sealed** (Argon2id), SU-secret model. Stored on the deployment
    server but useless cold without the admin passphrase.
  - `EscrowRecord` immutable envelope, `UnlockedEscrow` ephemeral session
    (auto-zeroize, anti-serialize), `EscrowFieldCrypter` (AAD `userId|escrow|field`).
- **Persistence** — `selfdataguard_escrow` + `selfdataguard_escrow_fields` tables,
  FK cascade on vault delete; `StorageInterface` extended with
  `saveEscrow/loadEscrow/saveEscrowFields/loadEscrowFields`.
- **Façade** — `generateAdminRecoveryKey`, `unsealAdminRecoveryKey`, `hasEscrow`,
  `setEscrowFields`, `getEscrowFieldsAsUser`, `getEscrowFieldsAsAdmin`.
- **Sanity tests** — `sanity_escrow.php` (16 tests): passphrase seal/unseal,
  user + 2FA read, admin recovery, **compartmentalisation** (escrow_key cannot
  read the private zone), **cold-seizure** resistance, at-rest opacity, delete cascade.

### Added — Recovery ceremony CLI + tamper-evident audit

- **`AuditLog`** (`src/Escrow/AuditLog.php`) — append-only, **hash-chained,
  HMAC-signed** journal of privileged escrow acts (SU-journal bar). Any delete,
  reorder or edit breaks `verify()`. Recommended ops hardening: `chattr +a`.
- **`bin/escrow-ceremony.php`** — recovery CLI (`su-cli` style). `unlock <user>
  <litige_id> [fields…]` enforces the cumulated policy: (1) an **open litige**
  for the user (anti-curieux), (2) the **admin passphrase** unseals the recovery
  key. Every act — success **or** refusal (`no-open-litige`, `bad-passphrase`) —
  is written to the audit log with operator + IP forensic. `verify-log`
  subcommand. Config via env; the litige gate reads a `litiges` table (the calling application
  wires its own). The library stays policy-free — gates live here.
- **Sanity tests** — `sanity_audit.php` (6) chain + tamper detection;
  `sanity_ceremony.php` (14, subprocess e2e) happy path, litige gate, passphrase
  gate, audit logging, `verify-log`, tamper caught.

### Added — Member-area profile module (escrow front)

- **`demo/coffre.html` + `demo/coffre.js`** — "Mon coffre" profile page showing
  the **two-zone** model: private E2E zone (read-only) + consented recovery-
  escrow zone with the explicit **consent text** (accessible to an admin only
  after a litige) and a deposit form for `contact_secours` / `indice_recup`.
  In-memory session only (secret never touches localStorage), 2FA aware.
- **Endpoints** `demo/api/coffre_open.php` (one auth → private + escrow) and
  `demo/api/escrow_set.php` (whitelisted escrow deposit). `_bootstrap.php` now
  provisions a demo admin recovery key (`storage/admin-recovery.pub` + `.sealed`).
- Verified end-to-end: web deposit → CLI admin recovery share the same admin key;
  DB dump stays plaintext-free.

### Design note — divergence from whitepaper §4.2 "Hybrid mode"

The reserved `VaultRecord::wrap_admin` slot (wrap of the **whole** data_master_key
for an admin) is intentionally **left unused**: it would let an admin read the
entire vault, breaking compartmentalisation. The escrow compartment supersedes it
with a **dedicated sub-key** — the admin recovers only the consented escrow
fields, never the private zone. Policy gates (open litige, SU audit logging) live
in the application/adapter, not in this library.

## [v0.1.0-beta] — 2026-05-08

First runnable release. Whitepaper-driven implementation of the SelfDataGuard envelope-encryption protocol, in PHP, with a clickable demo.

### Added

- **Cryptographic primitives** (`src/Crypto/`)
  - `Primitives::deriveFromPassword()` — Argon2id (m=64 MiB, t=3) per whitepaper §5
  - `Primitives::deriveFromMemorized()` — HMAC-SHA256 with mandatory contextual separator
  - `Primitives::aesGcmEncrypt/Decrypt()` — AES-256-GCM with 96-bit random nonce + AAD support
  - `Primitives::randomBytes()`, `secureCompare()`, `zeroize()`
  - Immutable `EncryptedBlob` value object with base64 round-trip

- **User vault layer** (`src/Vault/`)
  - `UserVault::register/unlockWithPassword/unlockWithMemorized/changePassword/changeMemorized`
  - `VaultRecord` immutable persistent state
  - `UnlockedVault` ephemeral session container with auto-zeroize, anti-serialize, lock lifecycle

- **Field encryption layer** (`src/Fields/`)
  - `FieldCrypter::encrypt/decrypt` and batch variants — per-field random nonce, AAD = `userId|fieldName`
  - `BlindIndex::compute/equals` — deterministic HMAC for SQL equality lookups, per-field key separation

- **Persistence** (`src/Storage/`)
  - `StorageInterface` contract (vault save/load/update/delete + fields batch + blind-index lookup)
  - `SqliteAdapter` reference implementation with auto-bootstrapped schema, FK cascade on delete, transactional batch upserts

- **Public façade** (`src/SelfDataGuard.php`)
  - One-line wiring: `new SelfDataGuard($storage, $blindKey)`
  - Methods: `register`, `loginWithPassword`, `loginWithMemorized`, `setFields`, `getFields`, `findUserByField`, `changePassword`, `changeMemorized`, `delete`, `userExists`

- **Standalone demo** (`demo/`)
  - HTML+CSS+vanilla JS UI with split-screen frontend / backend layout
  - Auto-refreshing raw-DB view after every action
  - 7 PHP API endpoints (register, login, find_user, change_password, inspect_db, delete, _bootstrap)
  - One-shot launcher `./run.sh` (PHP built-in server, no install)

- **Sanity tests** — 155 tests, runnable directly with `php` (no PHPUnit dependency)
  - `sanity_primitives.php` — 27 tests
  - `sanity_vault.php` — 33 tests
  - `sanity_fields.php` — 25 tests
  - `sanity_storage.php` — 36 tests, including the **"DB dump = soup"** end-to-end assertion
  - `sanity_facade.php` — 34 tests

- **Documentation**
  - `demo/README.md` — full walkthrough, troubleshooting, production gaps
  - Updated `README.{md,fr.md}` with quick-start snippets in PHP
  - Status badges bumped from `concept 0.0.1` to `beta 0.1.0`

### Notes

- `wrap_admin` field is reserved in the schema for **Hybrid mode** (whitepaper §4.2) but not yet wired through the façade. Planned for v0.2.0.
- This release is intended for **community cryptographic review** before any production use. A formal audit is targeted before v1.0.0.

## v0.0.1 — 2026-05-06 (untagged)

### Added

- Whitepaper EN + FR (specification, threat model, three operational modes)
- Initial README EN + FR
- Repository structure under `self-security/selfdataguard/`

[Unreleased]: https://github.com/Pierroons/my-self/compare/selfdataguard-v0.5.1...dev
[v0.5.1]: https://github.com/Pierroons/my-self/releases/tag/selfdataguard-v0.5.1
[v0.5.0]: https://github.com/Pierroons/my-self/releases/tag/selfdataguard-v0.5.0
[v0.4.0]: https://github.com/Pierroons/my-self/releases/tag/selfdataguard-v0.4.0
[v0.3.0]: https://github.com/Pierroons/my-self/releases/tag/selfdataguard-v0.3.0
[v0.2.0]: https://github.com/Pierroons/my-self/releases/tag/selfdataguard-v0.2.0
[v0.1.0-beta]: https://github.com/Pierroons/my-self/releases/tag/selfdataguard-v0.1.0-beta
