#!/usr/bin/env python3
"""Reference vectors for the pepper, from a second implementation.

The PHP library applies the pepper with hash_hmac and libsodium. This script
writes the construction out by hand with hashlib, hmac and argon2-cffi: if both
agree, a change to the tag, the length prefixes, the usages, the binding or the
pepper file grammar shows up in `tests/sanity_pepper.php`, against values the
PHP code did not produce itself.

    pre(binding, secret)  SHA-256("myself-pepper/v1/input\\0" || len(binding) on 4 bytes || binding || secret)
    mac(usage, data)      HMAC-SHA256(pepper, "myself-pepper/v1\\0" || len(usage) on 1 byte || usage || data)
    probe(usage)          mac(usage, PROBE), for each usage the pepper serves — PROBE is 32 bytes that
                          carry a zero byte first and further on, and bytes that are not UTF-8
    check                 first 16 bytes of SHA-256("myself-pepper/v1/check\\0" || probe(u) for each u of USAGES, in order)
    lock input            hex(mac(usage, pre(user_salt, secret))), 64 lower-case hex, given to Argon2id
    layer key             mac(usage of the layer, pre(user_salt, ""))
    pepper file           "myself-pepper/v1:" || 64 lower-case hex || an optional "\\n",
                          at least 16 distinct bytes

Usage:
    python3 tests/vecteurs_poivre.py            check src/Pepper/vecteurs-poivre.json (exit 1 on mismatch)
    python3 tests/vecteurs_poivre.py --ecrire   rewrite it (only when the construction changes on purpose)
"""
import hashlib
import hmac
import json
import re
import struct
import sys
from pathlib import Path

from argon2.low_level import Type, hash_secret_raw

FICHIER = Path(__file__).resolve().parent.parent / "src" / "Pepper" / "vecteurs-poivre.json"
TAG = b"myself-pepper/v1"
PROBE = b"\x00myself-pepper/v1/probe\x00\x80\xff\x01\x7f\xc3\x28\xa0\xa1"
assert len(PROBE) == 32
USAGES = [b"check", b"selfdataguard/wrap-pwd", b"selfdataguard/wrap-recov", b"selfdataguard/wrap-pwd-layer",
          b"selfdataguard/wrap-recov-layer"]

# libsodium's crypto_pwhash: opslimit = passes, memlimit in bytes, one lane.
PROFIL = {"opslimit": 3, "memlimit": 64 * 1024 * 1024}

CAS = [
    {
        "nom": "the inputs of the design review",
        "poivre_hex": bytes(range(32)).hex(),
        "sel_compte_hex": "00112233445566778899aabbccddeeff",
        "mot_de_passe": "correct horse battery",
        "mot_memorise": "a1" * 32,
    },
    {
        "nom": "another pepper, another account",
        "poivre_hex": "f3" + bytes(range(100, 131)).hex(),
        "sel_compte_hex": "a0b1c2d3e4f5061728394a5b6c7d8e9f",
        "mot_de_passe": "mot de passe à accents",
        "mot_memorise": "0f" * 32,
    },
    {
        # Searched once, then frozen: the pre-image of the layer, of the password and of the memorized word each
        # begin with a zero byte, and the layer's carries another — a source that cuts its data at the first zero
        # byte gives another computation here.
        "nom": "pre-images that begin with a zero byte",
        "poivre_hex": bytes(range(200, 232)).hex(),
        "sel_compte_hex": "b6053ff6cb8209bcb63956b7c1d195b8",
        "mot_de_passe": "mot de passe nul 71",
        "mot_memorise": "9e2611bc3f84cc060c7acc109903d0d3617daf74ddc98af1c7848415b9c9ebce",
    },
    {
        # Searched once, then frozen: the pre-image of the layer ends with a space, the password's with a carriage
        # return, the memorized word's with a tab — a source that trims the end of its data gives another
        # computation here.
        "nom": "pre-images that end with a byte a trim removes",
        "poivre_hex": bytes(range(60, 92)).hex(),
        "sel_compte_hex": "54fa6a7d387851b2fd53270b97f0536c",
        "mot_de_passe": "mot de passe queue 26",
        "mot_memorise": "edaedcc6c53dfed5790fcdbbf029c16815ec4a75b9339f49845c6ba58aab379b",
    },
]

REFUS = {
    "upper-case hex": TAG + b":" + bytes(range(32)).hex().upper().encode() + b"\n",
    "63 hex": TAG + b":" + bytes(range(32)).hex()[1:].encode() + b"\n",
    "a carriage return": TAG + b":" + bytes(range(32)).hex().encode() + b"\r\n",
    "no tag": bytes(range(32)).hex().encode() + b"\n",
    "fewer than 16 distinct bytes": TAG + b":" + b"07" * 32 + b"\n",
}


def lire(contenu: bytes) -> bytes:
    m = re.fullmatch(rb"myself-pepper/v1:([0-9a-f]{64})\n?", contenu)
    if not m:
        raise ValueError("malformed")
    poivre = bytes.fromhex(m.group(1).decode())
    if len(set(poivre)) < 16:
        raise ValueError("uniform")
    return poivre


def pre(liaison: bytes, secret: bytes) -> bytes:
    return hashlib.sha256(TAG + b"/input\x00" + struct.pack(">I", len(liaison)) + liaison + secret).digest()


def mac(poivre: bytes, usage: bytes, donnee: bytes) -> bytes:
    assert 1 <= len(usage) <= 255
    return hmac.new(poivre, TAG + b"\x00" + bytes([len(usage)]) + usage + donnee, hashlib.sha256).digest()


def argon2id(secret: str, sel: bytes) -> str:
    return hash_secret_raw(
        secret.encode(), sel, time_cost=PROFIL["opslimit"], memory_cost=PROFIL["memlimit"] // 1024,
        parallelism=1, hash_len=32, type=Type.ID, version=19,
    ).hex()


def attendus(cas: dict) -> dict:
    fichier = TAG + b":" + cas["poivre_hex"].encode() + b"\n"
    poivre = lire(fichier)
    sel = bytes.fromhex(cas["sel_compte_hex"])
    entree_pwd = mac(poivre, b"selfdataguard/wrap-pwd", pre(sel, cas["mot_de_passe"].encode())).hex()
    entree_recov = mac(poivre, b"selfdataguard/wrap-recov", pre(sel, cas["mot_memorise"].encode())).hex()
    return {
        "fichier": fichier.decode(),
        "attendu_sonde": {u.decode(): mac(poivre, u, PROBE).hex() for u in USAGES},
        "attendu_check": hashlib.sha256(TAG + b"/check\x00" + b"".join(mac(poivre, u, PROBE) for u in USAGES)).digest()[:16].hex(),
        "attendu_pre_mot_de_passe": pre(sel, cas["mot_de_passe"].encode()).hex(),
        "attendu_pre_mot_memorise": pre(sel, cas["mot_memorise"].encode()).hex(),
        "attendu_pre_couche": pre(sel, b"").hex(),
        "attendu_entree_wrap_pwd": entree_pwd,
        "attendu_entree_wrap_recov": entree_recov,
        "attendu_cle_wrap_pwd": argon2id(entree_pwd, sel),
        "attendu_cle_wrap_recov": argon2id(entree_recov, hashlib.sha256(sel + b"/dataguard").digest()[:16]),
        "attendu_cle_couche_wrap_pwd": mac(poivre, b"selfdataguard/wrap-pwd-layer", pre(sel, b"")).hex(),
        "attendu_cle_couche_wrap_recov": mac(poivre, b"selfdataguard/wrap-recov-layer", pre(sel, b"")).hex(),
    }


def construire() -> dict:
    refus = {}
    for nom, contenu in REFUS.items():
        try:
            lire(contenu)
            raise SystemExit(f"the grammar takes a file it must refuse: {nom}")
        except ValueError as e:
            refus[nom] = {"contenu_hex": contenu.hex(), "raison": str(e)}
    return {
        "profil": PROFIL,
        "sonde_hex": PROBE.hex(),
        "cas": [{**c, **attendus(c)} for c in CAS],
        "refus": refus,
    }


def main() -> int:
    vecteurs = construire()
    if sys.argv[1:] == ["--ecrire"]:
        FICHIER.write_text(json.dumps(vecteurs, indent=2, ensure_ascii=False) + "\n", encoding="utf-8")
        print(f"written: {FICHIER.name}")
        return 0
    if json.loads(FICHIER.read_text(encoding="utf-8")) != vecteurs:
        print(f"MISMATCH: {FICHIER.name} differs from the second implementation", file=sys.stderr)
        return 1
    print(f"OK — {FICHIER.name} matches the second implementation ({len(vecteurs['cas'])} cases, {len(vecteurs['refus'])} refusals)")
    return 0


if __name__ == "__main__":
    sys.exit(main())
