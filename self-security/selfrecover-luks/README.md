# SelfRecover-LUKS

> 🇫🇷 **[Lire en français →](./README.fr.md)**

[![License: AGPL v3](https://img.shields.io/badge/License-AGPL_v3-blue.svg)](../../LICENSE)
[![Status: v0.7.0](https://img.shields.io/badge/status-v0.7.0-green.svg)](./INSTALL.md)
[![Part of: Self-Security](https://img.shields.io/badge/part%20of-Self--Security-blue.svg)](../README.md)
[![Companion of: SelfRecover](https://img.shields.io/badge/companion-SelfRecover-green.svg)](../../bi-self/selfrecover/)
[![Read in French](https://img.shields.io/badge/lang-français-blue.svg)](./README.fr.md)

> Unlocking **LUKS2** encrypted disks — root volume **and** data volumes — with a **single
> recovery passphrase**, remotely from boot, with no cloud and no trusted third party. The
> self-hosted FDE layer of the **MySelf** ecosystem (Self-Security pillar).

**Status: validated on a LNMP Debian 13 Trixie server (2026-06-07), on an encrypted
laptop (2026-08-22), on an encrypted-LVM root — the layout the Debian installer
proposes in guided mode (2026-09-13) — and on arm64 (2026-09-13).
Moving a slot from raw to hexadecimal (`INSTALL.md` §15) has been proven by a reboot
since 2026-10-03 (v0.6.1).**
Since 0.7.0, `install.sh` can be run again: it does only what is left, and `--verifier` says
what that is without writing anything — proven on a rootless bench
(`tests/test_installe_idempotent.sh`), not yet on a machine in service.
Root (`/`) unlocked at boot (Argon2id keyscript + boot SSH) and automatic cascade of secondary
volumes (key-file), reproducible reboots. Documented, reproducible install →
**[INSTALL.md](./INSTALL.md)**.

## The principle

A recovery passphrase — diceware, drawn for each machine by `genere-passphrase.py` — goes through **Argon2id** under the label `disk`, which yields the key of a **LUKS2 slot**.

The label changes the effective salt → two keys drawn from the same secret under two labels are independent. The derivator accepts other labels (`--label`), but **only `disk` has a consumer** (`selfrecover-keyscript.sh`): SelfRecover web and SelfDataGuard do not go through it. Argon2id
(memory-hard) because a disk key is brute-forceable **offline** if the drive is stolen. Resistance comes **first from the passphrase entropy**; Argon2id slows each attempt but does not offset a weak secret.

## Architecture

A single recovery-passphrase entry opens the **whole** machine:

```
Recovery passphrase (entered once, remotely via boot SSH)
   │  Argon2id derivation (label "disk")
   ├──► ROOT VOLUME (/)   : keyscript in the initramfs → opens / at boot
   └──► SECONDARY VOLUMES : key-file stored on / (encrypted) → opened
                            automatically after pivot (cascade)
```

- **Remote unlock at boot**: a minimal SSH server (dropbear) embedded in the initramfs; the
  admin types their passphrase.
- **Cascade**: non-root volumes are opened by `systemd-cryptsetup` via a key-file kept inside
  the encrypted root vault (a stolen drive stays unreadable).
- **The root volume is a keyring**: what it holds opens the rest. The key files of the
  secondary volumes live there and, on a host that signs its own kernels, so does the Secure
  Boot signing key. The disk does not only protect files: it protects the keys that open
  others.
- **Anti-lockout net**: every volume keeps a **native** slot (classic passphrase), never
  removed, openable by hand if the keyscript fails.

> A **quorum** path (auto-unlock by witness consensus, no entry) is described in the whitepaper
> (future work); it is not enabled in this version.

## Components

| File | Role |
|------|------|
| `selfrecover_derive.c` | Argon2id derivation (self-contained C clone for the initramfs; stdin → hex key) |
| `selfrecover_derive.py` | reference implementation (Python, userspace) |
| `selfrecover-keyscript.sh` | root-volume keyscript (derives the recovery passphrase) |
| `initramfs-hook-selfrecover` | embeds binary + libargon2 + **libgcc** + salt + keyscript + rescue script in the initrd |
| `setup-add-selfrecover-slot.sh` | adds a recovery slot to a LUKS volume (authorized by an existing key) |
| `format-slot.sh` | records the enrolled key format per volume, refuses to install a keyscript of another format, and gives the `keyfile-size` bound a keyscript needs, which it checks or fixes in crypttab |
| `cle-amorcage.sh` | sets the `command=` in front of the boot dropbear's keys and re-reads each line the way the SSH server will: an unreadable line would leave the machine unreachable at boot |
| `selfrecover-unlock.sh` | standalone emergency unlock (userspace) |
| `selfrecover-secours.sh` | `command=` of the boot SSH key: offers the recovery passphrase **or** the native passphrase, **never a shell** |
| `verifie-initramfs.sh` | compares the images in `/boot` with the fingerprint recorded on the encrypted volume — makes an image modified off-machine visible |
| `verifie-sauvegardes.sh` | checks that the LUKS header and the salt have a copy **off the volume** and **current** with its slots |
| `verifie-slots.sh` | tells whether the recovery passphrase opens each enrolled volume in crypttab **today** (`--eprouve`), and which secret opens which slot (`--inventaire`) — without opening or writing anything |
| `genere-passphrase.py` | draws a diceware passphrase, printing both forms and their lengths |
| `initramfs-post-update-verifie-selfrecover` | guard: checks the pieces, **the salt**, **the `keyfile-size` bound** and **the image the bootloader actually loads** after every initramfs build |
| [`tests/test_installe_idempotent.sh`](./tests/test_installe_idempotent.sh) | bench: `install.sh` run again does only what is left, keeps what is local, and says TERMINÉ only when everything is in place — rootless, on a fake root |
| [`tests/banc_root_install.sh`](./tests/banc_root_install.sh) | root bench, on demand: `install.sh` on a real root — real `cryptsetup`, real `update-initramfs` —, two passes; it writes to `/etc` and `/boot`, so only on a disposable machine (`SELFRECOVER_BANC_JETABLE=oui`) |
| [`tests/test_verifie_slots.sh`](./tests/test_verifie_slots.sh) | bench: `verifie-slots.sh` tells the truth about what opens what, and tells a refusal from a test that could not run |
| [`tests/test_format_slot.sh`](./tests/test_format_slot.sh) | bench: a keyscript is installed only on a slot of its own format, with the bound its key needs |
| [`tests/test_preuve_binaire_boot.sh`](./tests/test_preuve_binaire_boot.sh) | bench: the slot is proven by the boot-time derivation binary, and INSTALL.md's reference vector holds the Argon2id profile of both the C and the Python |
| [`tests/test_label_derivation.sh`](./tests/test_label_derivation.sh) | bench: the derivation label is the same at enrolment, at boot, in the rescue script and in the quorum path |
| [`tests/test_quorum_rnd.sh`](./tests/test_quorum_rnd.sh) | bench: the quorum path finds the module's script, erases its master key on any exit, and reports a dry run as OK only if the key opens |
| [`tests/test_lecture_keyfile.sh`](./tests/test_lecture_keyfile.sh) | guard: the four read paths, and the trailing `\n` that breaks the key |
| [`tests/test_secours_sans_shell.sh`](./tests/test_secours_sans_shell.sh) | bench: the boot rescue offers both paths and refuses any shell |
| [`tests/test_sauvegardes.sh`](./tests/test_sauvegardes.sh) | bench: `verifie-sauvegardes.sh` refuses a copy on the encrypted volume or a stale one |
| [`tests/test_cle_amorcage.sh`](./tests/test_cle_amorcage.sh) | bench: the boot key line is set with a space, and an unreadable line is refused |
| [`tests/test_garde_fou_image_chargee.sh`](./tests/test_garde_fou_image_chargee.sh) | bench: the guard judges the image the bootloader **loads** (Raspberry Pi included) |
| [`docs/cryptsetup-lecture-cle.md`](./docs/cryptsetup-lecture-cle.md) | measurement note (French): how `cryptsetup` reads a key depending on the path taken |
| `fido2-banc-essai/` | research bench: FIDO2 in the initramfs — not a supported path |
| `install.sh` | installer: each step is judged before it is done; run again, it does only what is left, and `--verifier` says what that is without writing anything (see INSTALL.md) |
| `pieces-avant-manifeste.sha256` | the checksums of the pieces published before the manifest: on a machine set up before 0.7.0, `install.sh` uses them to tell an original piece from a local edit |
| [`quorum-rnd/`](./quorum-rnd/) | R&D: witness-quorum unlock — **not enabled** |

## Installation

Full step-by-step guide: **[INSTALL.md](./INSTALL.md)**. In short: compile the derivation,
deploy keyscript + hook, generate the salt, add recovery slots, configure the root volume
(keyscript + dropbear + rootdelay) and the secondary volumes (key-file), rebuild the initramfs,
**test by rebooting with a safety net**.

`install.sh` does all of this. Run again — after a repository update, or after a setup that
stopped half-way — it does only what is left and keeps what is local: the setup parameters,
the other boot keys, a static IP, a piece edited by hand (reported). Before running it again,
`bash install.sh --verifier` lists what is left without writing anything; it exits 0 when
nothing is left, 3 otherwise. Before rebooting, `bash verifie-slots.sh --eprouve`.

Architecture document (the *why*): **[SelfRecover-LUKS_Whitepaper](./docs/SelfRecover-LUKS_Whitepaper.md)** — also as [DOCX download](https://github.com/Pierroons/my-self/raw/main/self-security/selfrecover-luks/docs/SelfRecover-LUKS_Whitepaper.docx).

## What this module does NOT provide

It replaces one passphrase with another, derived one. The gain is **ergonomics and
unification** — one secret for the volumes of a single machine, whose cascade opens the
secondary ones — not resistance. Unification stops at the machine:
`genere-passphrase.py` draws one per machine, and two machines share nothing.

- **A volume is only as strong as its weakest slot.** The native slot stays, on purpose:
  it is the safety net. An attacker goes for the weaker of the two, never the stronger.
- **Argon2id does not make up for a short secret.** The KDF slows each attempt; it creates
  no entropy. Seven diceware words, not three.
- **Nothing is protected against someone who has the machine on and unlocked.**
  Encryption at rest says nothing about the running machine.
- **The salt is not a secret.** It lives in clear in the initramfs, on an unencrypted
  `/boot` partition. It separates the derived keys, it does not protect them.
- **The real cost is elsewhere**: every piece added to the boot path is a piece that can go
  missing after an update. That is why the module ships a safeguard rather than a promise.

## Safeguards

- **Strong** recovery passphrase (diceware) — the KDF slows attacks, it does not offset a weak secret.
- **Native slot kept** on every volume + initramfs backup before rebuild.
- **No shell before `/` is open.** The boot SSH key is bound to `selfrecover-secours.sh`: the
  recovery passphrase or the native passphrase, nothing else. A shell at that point bypasses the
  encryption — `/boot` is in clear, a modified initrd can be dropped there to capture the next
  entry. `install.sh` asks (`SHELL_AMORCAGE`) and records a refusal in `renoncements.log`.
- **LUKS header backed up before any slot change.** The initramfs and `crypttab` backups cover
  booting, not header corruption — with the header lost, no slot opens anything.
  `verifie-sauvegardes.sh` refuses a copy stored on the volume it opens or on the same disk,
  or one in which a slot has changed since — each slot is compared with the disk by its salt.
  A stale copy leaves `install.sh` INCOMPLET.
- **The slot proves itself before you depend on it**: `--test-passphrase` between adding the
  slot and wiring the keyscript. What has not been checked is discovered at the next reboot.
- **Safeguard after every initramfs rebuild**: the module's real cost is not cryptographic, it
  is the number of pieces in the boot path. Each can go missing after an initramfs rebuild,
  and the gap only shows at the next boot.
- **Disaster recovery**: keep off-site (password manager) the passphrase, the **deployment
  salt** and the backup secrets — without the salt, no re-derivation on new hardware.
- **The salt exists in three copies, on purpose**: in `/etc/selfkeyguard/`, in the initramfs,
  and off-site. The first two disappear with the disk; only the third survives a fire. A lost
  salt makes the passphrase useless — it no longer derives anything.
- **Running it again undoes nothing**: no slot added when the key already opens, no local file
  overwritten, a dated copy before each file it changes.
- No automatic destruction: slot addition is explicit, keys live in tmpfs. The only removal is
  of a slot that enrolment has just added and that the boot-time derivation does not open.

AGPL-3.0-or-later · part of the [MySelf](https://my-self.fr) ecosystem
