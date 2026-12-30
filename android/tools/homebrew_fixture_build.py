#!/usr/bin/env python3
"""Compile android/tools/homebrew_fixture.c (the non-SDK program fixture, #3631) to raw aarch64 code.

Usage: homebrew_fixture_build.py [--cc clang] [--emit]
  default  print the code as hex (selftest_nso.py embeds this, so packing needs no compiler)
  --emit   same, wrapped as the Python literal selftest_nso.py carries

The object must hold exactly one allocatable section, .text, and no relocations: strings are built from
immediates on the stack and the entry function is the only symbol. Anything else is an error here,
not a silent difference in the packed module.
"""
import argparse
import pathlib
import struct
import subprocess
import sys
import tempfile

HERE = pathlib.Path(__file__).resolve().parent
SOURCE = HERE / 'homebrew_fixture.c'
FLAGS = ['-target', 'aarch64-none-elf', '-O2', '-ffreestanding', '-fno-builtin', '-fno-stack-protector',
         '-fno-asynchronous-unwind-tables', '-mcmodel=tiny', '-mgeneral-regs-only', '-fno-vectorize',
         '-fno-slp-vectorize', '-Wall', '-Wextra', '-Werror', '-c']


def text_of(obj: bytes) -> bytes:
    if obj[:4] != b'\x7fELF' or obj[4] != 2 or obj[5] != 1:
        raise SystemExit('not a 64-bit little-endian ELF object')
    shoff, = struct.unpack_from('<Q', obj, 0x28)
    shentsize, shnum, shstrndx = struct.unpack_from('<HHH', obj, 0x3a)
    sections = [struct.unpack_from('<IIQQQQIIQQ', obj, shoff + i * shentsize) for i in range(shnum)]
    names_off = sections[shstrndx][4]

    def name(sec):
        start = names_off + sec[0]
        return obj[start:obj.index(b'\0', start)].decode()

    text = None
    for sec in sections:
        n, kind, flags, size = name(sec), sec[1], sec[2], sec[5]
        if kind in (4, 9):   # SHT_RELA / SHT_REL
            raise SystemExit(f'fixture object has relocations ({n}): it must be position-independent with no data sections')
        if flags & 2 and size:   # SHF_ALLOC
            if n != '.text':
                raise SystemExit(f'fixture object has an extra allocatable section {n}')
            text = obj[sec[4]:sec[4] + size]
    if not text:
        raise SystemExit('fixture object has no .text')
    return text


def build(cc: str) -> bytes:
    with tempfile.TemporaryDirectory() as tmp:
        out = pathlib.Path(tmp) / 'fixture.o'
        subprocess.run([cc, *FLAGS, str(SOURCE), '-o', str(out)], check=True)
        return text_of(out.read_bytes())


def main():
    parser = argparse.ArgumentParser(description=__doc__.splitlines()[0])
    parser.add_argument('--cc', default='clang')
    parser.add_argument('--emit', action='store_true')
    args = parser.parse_args()
    code = build(args.cc)
    hexs = code.hex()
    if args.emit:
        version = subprocess.run([args.cc, '--version'], capture_output=True, text=True, check=True).stdout.splitlines()[0]
        print(f"HOMEBREW_CC = '{version}'")
        print('HOMEBREW_CODE = bytes.fromhex(')
        for i in range(0, len(hexs), 96):
            print(f"    '{hexs[i:i + 96]}'")
        print(')')
    else:
        print(hexs)


if __name__ == '__main__':
    sys.exit(main())
