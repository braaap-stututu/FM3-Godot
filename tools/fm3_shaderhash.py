"""The pixel / vertex shader hashes ReGPU logs, from a track shader's .fxobj (FNV-1a 64 over the container's words but the last three,
little-endian; xor 1 for pixel shaders): python tools/fm3_shaderhash.py <name.fxobj> [...]"""
import os
import sys

import numpy as np

sys.path.insert(0, os.path.dirname(os.path.abspath(__file__)))
import fm3_trackshader as ts  # noqa: E402


def fnv(b):
    h = 0xCBF29CE484222325
    for x in b:
        h = ((h ^ x) * 0x100000001B3) & 0xFFFFFFFFFFFFFFFF
    return h


def main():
    for f in sys.argv[1:]:
        for i, c in enumerate(ts.containers(open(f, 'rb').read())):
            w = np.asarray(c['words'], np.uint32)
            for cut in (3, 0):
                h = fnv(w[:len(w) - cut].astype('<u4').tobytes()) ^ (c['kind'] == 'ps')
                print(os.path.basename(f), i, c['kind'], len(w), 'cut', cut, '%016x' % h)


if __name__ == '__main__':
    main()
