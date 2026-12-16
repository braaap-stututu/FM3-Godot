"""pgr4_lzx.py: Xbox LZX (XMemCompress) decompression for PGR4's .stream2 blobs.

PGR4's stream2 blobs (version 0x00080006) are not zlib like PGR3's: their body is an XMem LZX stream (chunks: 0xFF, u16
BE uncompressed size, u16 BE compressed size, LZX frame; or u16 compressed size for a full 32 KB frame). The decoder is
the FM3 recomp's src/lzx.cpp (our own code, as FM3's zips use the same codec), built once into a small DLL in
frame-ir/work/pgr4/lzx/ with the FM3 repo's tools/vcenv.cmd (MSVC) and called through ctypes.
  python pgr4_lzx.py --build      builds the DLL (also done on first use)
"""
import ctypes
import os
import subprocess
import sys

HERE = os.path.dirname(os.path.abspath(__file__))
FRAME = os.path.dirname(HERE)
FM3 = os.path.normpath(os.path.join(FRAME, '..', '..', 'FM3-ReGPU recomp'))
OUT = os.path.join(FRAME, 'work', 'pgr4', 'lzx')
DLL = os.path.join(OUT, 'pgr4_lzx.dll')

WRAPPER = r'''
#include <cstdint>
#include <cstring>
#include <vector>
#include "lzx.h"
extern "C" __declspec(dllexport) int pgr4_lzx(const uint8_t* in, size_t n, uint8_t* out, size_t size)
{
    std::vector<uint8_t> v;
    if (!LzxDecompress(in, n, size, v) || v.size() != size)
        return 0;
    memcpy(out, v.data(), size);
    return 1;
}
'''


def build():
    os.makedirs(OUT, exist_ok=True)
    src = os.path.join(OUT, 'pgr4_lzx_dll.cpp')
    with open(src, 'w', newline='\n') as f:
        f.write(WRAPPER)
    fsrc = os.path.join(FM3, 'src')
    cmd = '"%s" cl /nologo /O2 /EHsc /LD /std:c++17 /I"%s" "%s" "%s" /Fe"%s" /Fo"%s\\\\"' % (
        os.path.join(FM3, 'tools', 'vcenv.cmd'), fsrc, src, os.path.join(fsrc, 'lzx.cpp'), DLL, OUT)
    r = subprocess.run(cmd, shell=True, cwd=OUT, capture_output=True, text=True,
                       creationflags=getattr(subprocess, 'CREATE_NO_WINDOW', 0))
    if not os.path.exists(DLL):
        raise RuntimeError('LZX DLL build failed:\n' + r.stdout + r.stderr)


_lib = None


def decompress(data, size):
    global _lib
    if _lib is None:
        if not os.path.exists(DLL):
            build()
        _lib = ctypes.CDLL(DLL)
        _lib.pgr4_lzx.argtypes = [ctypes.c_char_p, ctypes.c_size_t, ctypes.c_char_p, ctypes.c_size_t]
    out = ctypes.create_string_buffer(size)
    if not _lib.pgr4_lzx(bytes(data), len(data), out, size):
        raise ValueError('LZX stream does not decode to %d bytes' % size)
    return out.raw


if __name__ == '__main__':
    if '--build' in sys.argv:
        build()
        print('built', DLL)
