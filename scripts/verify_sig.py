#!/usr/bin/env python3
"""verify_sig.py — sanity check a signed iOS Mach-O binary.

Checks:
  * Mach-O 64-bit arm64
  * LC_BUILD_VERSION minos (warns if newer than the deployment target)
  * code signature superblob: count == 4 and slot 7 (DER entitlements) present.
    iOS 15 AMFI validates DER entitlements; a signature without slot 7 makes the
    app crash immediately on launch with no useful log.
"""
import struct
import sys

EXPECTED_MINOS = (15, 0)


def fmt(v):
    return '%d.%d.%d' % (v >> 16, (v >> 8) & 0xFF, v & 0xFF)


def check(path):
    d = open(path, 'rb').read()
    problems = []
    infos = []
    if len(d) < 32 or struct.unpack_from('<I', d, 0)[0] != 0xFEEDFACF:
        return ['not a 64-bit Mach-O'], infos
    cputype = struct.unpack_from('<i', d, 4)[0]
    if cputype != 0x0100000C:
        problems.append('cputype is not arm64 (0x%x)' % cputype)
    ncmds = struct.unpack_from('<I', d, 16)[0]
    off = 32
    sig_off = 0
    minos = None
    for _ in range(ncmds):
        cmd, cmdsize = struct.unpack_from('<II', d, off)
        if cmd == 0x32:  # LC_BUILD_VERSION
            platform, minos, sdk, _ = struct.unpack_from('<IIII', d, off + 8)
            infos.append('LC_BUILD_VERSION platform=%d minos=%s sdk=%s' % (platform, fmt(minos), fmt(sdk)))
        elif cmd == 0x1D:  # LC_CODE_SIGNATURE
            sig_off = struct.unpack_from('<I', d, off + 8)[0]
        off += cmdsize
    if minos is None:
        problems.append('no LC_BUILD_VERSION')
    elif (minos >> 16, (minos >> 8) & 0xFF) > EXPECTED_MINOS:
        problems.append('minos %s is newer than iOS %d.%d' % (fmt(minos), *EXPECTED_MINOS))
    if not sig_off:
        problems.append('no LC_CODE_SIGNATURE')
        return problems, infos
    magic, length, cnt = struct.unpack_from('>III', d, sig_off)
    if magic != 0xFADE0CC0:
        problems.append('bad signature superblob magic 0x%08x' % magic)
        return problems, infos
    slots = [struct.unpack_from('>II', d, sig_off + 12 + i * 8)[0] for i in range(cnt)]
    infos.append('signature slots=%s' % slots)
    if 7 not in slots:
        problems.append('missing DER entitlements (slot 7) — app will crash on iOS 15')
    know_slots = (0, 2, 5, 7, 0x10000)  # 0x10000 = CMS blob written by codesign
    unexpected = [s for s in slots if s not in know_slots]
    if unexpected:
        problems.append('unexpected signature blobs %s (want [0,2,5,7] from ldid, '
                        'or [0,2,5,7,0x10000] from codesign)' % unexpected)
    return problems, infos


def main(argv):
    if len(argv) < 2:
        print(__doc__)
        return 2
    rc = 0
    for p in argv[1:]:
        problems, infos = check(p)
        for i in infos:
            print('  %s: %s' % (p, i))
        if problems:
            rc = 1
            for prob in problems:
                print('  %s: FAIL %s' % (p, prob))
        else:
            print('  %s: OK arm64 / iOS %d.%d / DER entitlements present' % (p, *EXPECTED_MINOS))
    return rc


if __name__ == '__main__':
    sys.exit(main(sys.argv))