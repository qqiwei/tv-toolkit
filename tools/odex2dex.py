#!/usr/bin/env python3
"""从 ART odex 中提取内嵌 dex。

背景：Android 5.x 的 Amlogic/厂商 ROM 常把系统应用的 dex 编译进
/system/app/<pkg>/arm/<pkg>.odex（ELF 包装的 OAT，dex 完整内嵌其中）。

用法:
    odex2dex.py <input.odex> <output.dex> [--raw]

    --raw  不修复 checksum/签名（给 baksmali 用，它不校验）
"""
import re
import struct
import sys
import zlib
import hashlib


def extract(path):
    data = open(path, 'rb').read()
    for m in re.finditer(rb'dex\n0[0-9]{2}', data):
        s = m.start()
        if s + 40 > len(data):
            continue
        fs, hs = struct.unpack('<II', data[s + 32:s + 40])
        if hs != 112 or fs <= 0 or fs > len(data) - s:
            continue
        return s, fs, data
    return None, None, data


def main():
    if len(sys.argv) < 3:
        print(__doc__)
        sys.exit(1)
    src, dst = sys.argv[1], sys.argv[2]
    raw = '--raw' in sys.argv[3:]

    off, size, data = extract(src)
    if off is None:
        print('未找到内嵌 dex（magic/size/header_size 校验都没通过）')
        sys.exit(2)

    d = bytearray(data[off:off + size])
    if not raw:
        # OAT 里 ART 会改写 dex 的 checksum/签名，按规范重算
        d[8:12] = struct.pack('<I', zlib.adler32(bytes(d[12:])) & 0xFFFFFFFF)
        d[12:32] = hashlib.sha1(bytes(d[32:])).digest()

    open(dst, 'wb').write(bytes(d))
    print(f'dex @{off} size={size} -> {dst}' + (' (raw)' if raw else ''))


if __name__ == '__main__':
    main()
