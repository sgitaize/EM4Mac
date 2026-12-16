"""Rebase a 32-bit PE to a new ImageBase: apply its HIGHLOW relocations and
rewrite OptionalHeader.ImageBase, so the copy can be lifted and mapped at the
new base (vision71.dll and vBase71.dll both want 0x10000000).

    python tools/rebase_pe.py <in.dll> <out.dll> <new_base>
"""
import struct
import sys


def rebase(data: bytearray, new_base: int) -> int:
    pe = struct.unpack_from('<I', data, 0x3C)[0]
    opt = pe + 24
    if struct.unpack_from('<H', data, opt)[0] != 0x10B:
        raise SystemExit('not PE32')
    old_base = struct.unpack_from('<I', data, opt + 28)[0]
    delta = (new_base - old_base) & 0xFFFFFFFF
    nsec = struct.unpack_from('<H', data, pe + 6)[0]
    sec_tab = opt + struct.unpack_from('<H', data, pe + 20)[0]
    secs = [struct.unpack_from('<8sIIII', data, sec_tab + 40 * i) for i in range(nsec)]

    def off(rva):
        for _, vsize, va, rawsize, rawptr in secs:
            if va <= rva < va + max(vsize, rawsize):
                if rva - va >= rawsize:
                    return None  # in .bss, nothing on disk to patch
                return rawptr + rva - va
        raise ValueError(f'rva 0x{rva:X} outside sections')

    reloc_rva, reloc_size = struct.unpack_from('<II', data, opt + 96 + 5 * 8)
    if not reloc_rva:
        raise SystemExit('no relocation directory')
    p, end, n = off(reloc_rva), off(reloc_rva) + reloc_size, 0
    while p < end:
        page, size = struct.unpack_from('<II', data, p)
        if size < 8:
            break
        for i in range((size - 8) // 2):
            e = struct.unpack_from('<H', data, p + 8 + 2 * i)[0]
            kind, ofs = e >> 12, e & 0xFFF
            if kind == 0:
                continue
            if kind != 3:
                raise SystemExit(f'relocation type {kind} not handled')
            o = off(page + ofs)
            if o is None:
                continue
            v = struct.unpack_from('<I', data, o)[0]
            struct.pack_into('<I', data, o, (v + delta) & 0xFFFFFFFF)
            n += 1
        p += size
    struct.pack_into('<I', data, opt + 28, new_base)
    return n


def main():
    src, dst, base = sys.argv[1], sys.argv[2], int(sys.argv[3], 0)
    data = bytearray(open(src, 'rb').read())
    n = rebase(data, base)
    open(dst, 'wb').write(data)
    print(f'{src} -> {dst}: base 0x{base:08X}, {n} relocations applied')


if __name__ == '__main__':
    main()
