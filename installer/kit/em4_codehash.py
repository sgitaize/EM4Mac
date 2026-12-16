#!/usr/bin/env python3
"""em4_codehash.py <Em4.exe> - Code-Hash der Em4.exe (nur Standardbibliothek, läuft mit dem python3 der Command Line Tools).

sha256 über Lage und Inhalt der Abschnitte .text, .rdata und .data (je Name, VirtualAddress, VirtualSize, SizeOfRawData, dann
die Rohbytes), dazu ImageBase und AddressOfEntryPoint. Dateikopf-Felder wie das 4-GB-Flag (LAA), die PE-Prüfsumme und die
Ressourcen (.rsrc: Symbol, Versionsinfo) gehen nicht ein: Zwei Em4.exe mit gleichem Code-Hash ergeben denselben Lift.

So akzeptiert EM4Mac die Em4.exe 1.3f (Build 11.10.2007) auch mit gesetztem LAA-Flag oder anderem Symbol. Die Steam-Exe
(Build 2010, Code mit SteamStub verschlüsselt) hat einen anderen Code-Hash und bleibt abgelehnt.
Gegenstück in Swift: installer/setup/Support.swift codeHash(of:). Ausgabe: <hex>  oder Exit 1 bei kaputter Datei.
"""
import hashlib
import struct
import sys

SECTIONS = (b".text", b".rdata", b".data")


def code_hash(path):
    with open(path, "rb") as f:
        d = f.read()
    if d[:2] != b"MZ":
        raise ValueError("keine EXE")
    pe = struct.unpack_from("<I", d, 0x3C)[0]
    if d[pe:pe + 4] != b"PE\0\0":
        raise ValueError("kein PE")
    nsec, = struct.unpack_from("<H", d, pe + 6)
    opt_size, = struct.unpack_from("<H", d, pe + 20)
    opt = pe + 24
    if struct.unpack_from("<H", d, opt)[0] != 0x10B:
        raise ValueError("kein PE32")
    entry, = struct.unpack_from("<I", d, opt + 16)
    base, = struct.unpack_from("<I", d, opt + 28)
    h = hashlib.sha256(struct.pack("<II", base, entry))
    secs = {}
    for i in range(nsec):
        o = opt + opt_size + 40 * i
        name = d[o:o + 8].rstrip(b"\0")
        vsize, va, rsize, raw = struct.unpack_from("<IIII", d, o + 8)
        secs[name] = (va, vsize, rsize, raw)
    for n in SECTIONS:
        if n not in secs:
            raise ValueError("Abschnitt %s fehlt" % n.decode())
        va, vsize, rsize, raw = secs[n]
        if raw + rsize > len(d):
            raise ValueError("Abschnitt %s abgeschnitten" % n.decode())
        h.update(n + b"\0" + struct.pack("<III", va, vsize, rsize))
        h.update(d[raw:raw + rsize])
    return h.hexdigest()


if __name__ == "__main__":
    if len(sys.argv) != 2:
        sys.exit(__doc__.strip().splitlines()[0])
    try:
        print(code_hash(sys.argv[1]))
    except (OSError, ValueError, struct.error) as e:
        print("em4_codehash: %s" % e, file=sys.stderr)
        sys.exit(1)
