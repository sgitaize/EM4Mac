"""Hand a lifted function over to a replacement in src/.

Every `void sub_XXXXXXXX(void)` that src/em4_fixes.c (or another file named on
the command line) defines is an override: its lifted definition in
build/<img>_gen/recomp_NNNN.c is renamed sub_XXXXXXXX_lifted, so every direct
call, the dispatch table and the override itself (which may call the lifted
one) reach the replacement. Idempotent; only touches the files that change, so
make recompiles just those. Names no longer overridden are renamed back.

    python tools/apply_overrides.py [src/em4_fixes.c ...]
"""
import glob
import os
import re
import sys

DEF = re.compile(r'^void (sub_[0-9A-F]{8})\(void\) \{', re.M)
LIFTED = re.compile(r'^void (sub_[0-9A-F]{8})_lifted\(void\) \{', re.M)


def main():
    srcs = sys.argv[1:] or ['src/em4_fixes.c']
    want = set()
    for s in srcs:
        want |= set(DEF.findall(open(s).read()))
    for f in sorted(glob.glob(f"build/*_gen{os.environ.get('OVR_GEN', '')}/recomp_[0-9]*.c")):
        text = open(f).read()
        new = DEF.sub(lambda m: f'void {m[1]}_lifted(void) {{' if m[1] in want else m[0], text)
        new = LIFTED.sub(lambda m: m[0] if m[1] in want else f'void {m[1]}(void) {{', new)
        if new != text:
            # the lifted copy is called by the override: declare it
            decls = ''.join(f'void {n}_lifted(void);\n' for n in sorted(want) if f'{n}_lifted' in new)
            new = re.sub(r'^/\* overrides \*/\n(void sub_\w+_lifted\(void\);\n)*', '', new, flags=re.M)
            if decls:
                new = new.replace('#include <string.h>\n', '#include <string.h>\n/* overrides */\n' + decls, 1)
            open(f, 'w').write(new)
            print(f'{f}: overrides updated')
    print(f'{len(want)} override(s): {", ".join(sorted(want))}')


if __name__ == '__main__':
    main()
