#!/usr/bin/env python3
"""把编译好的 dylib 注入到 nPlayer IPA 中（添加 LC_LOAD_DYLIB 并重新签名）。"""
import os, sys, struct, shutil, subprocess, zipfile, tempfile

def add_load_dylib(binary_path, dylib_path_in_app):
    data = bytearray(open(binary_path, 'rb').read())
    magic, cputype, cpusub, filetype, ncmds, sizeofcmds, flags, _ = struct.unpack_from('<IiiIIIII', data, 0)
    assert magic == 0xfeedfacf, 'not a 64-bit Mach-O'
    # 找 __TEXT,__text 的 file offset，确认头部有足够空间
    text_off = None
    off = 32
    for _ in range(ncmds):
        cmd, cmdsize = struct.unpack_from('<II', data, off)
        if cmd == 0x19:  # LC_SEGMENT_64
            segname = bytes(data[off+8:off+24]).rstrip(b'\0')
            nsects = struct.unpack_from('<I', data, off+64)[0]
            soff = off + 72
            for _ in range(nsects):
                sectname = bytes(data[soff:soff+16]).rstrip(b'\0')
                addr, size, offset = struct.unpack_from('<QQI', data, soff+32)
                if segname == b'__TEXT' and sectname == b'__text':
                    text_off = offset
                soff += 80
        off += cmdsize
    old_end = 32 + sizeofcmds
    if text_off is None or text_off - old_end < 64:
        raise SystemExit('no header padding')
    name = dylib_path_in_app.encode('utf-8') + b'\0'
    cmdsize = (24 + len(name) + 7) & ~7
    cmd = struct.pack('<IIIIII', 0xC, cmdsize, 24, 0, 0x10000, 0x10000)
    cmd += name + b'\0' * (cmdsize - 24 - len(name))
    data[old_end:old_end+cmdsize] = cmd
    struct.pack_into('<II', data, 16, ncmds + 1, sizeofcmds + cmdsize)
    open(binary_path, 'wb').write(data)
    print(f'[+] added LC_LOAD_DYLIB {dylib_path_in_app} ({cmdsize} bytes)')

def main():
    ipa, dylib, output = sys.argv[1], sys.argv[2], sys.argv[3]
    work = tempfile.mkdtemp(prefix='npdanmaku_')
    try:
        with zipfile.ZipFile(ipa) as z:
            z.extractall(work)
        app = os.path.join(work, 'Payload', 'nPlayer.app')
        binp = os.path.join(app, 'nPlayer')
        target = os.path.join(app, 'NPlayerDanmaku.dylib')
        shutil.copyfile(dylib, target)
        # 提取原 entitlements
        ent = subprocess.check_output(['ldid', '-e', binp])
        entp = os.path.join(work, 'ent.plist')
        open(entp, 'wb').write(ent)
        add_load_dylib(binp, '@executable_path/NPlayerDanmaku.dylib')
        subprocess.check_call(['ldid', '-S' + entp, binp])
        subprocess.check_call(['ldid', '-S', target])
        if os.path.exists(output):
            os.remove(output)
        with zipfile.ZipFile(output, 'w', zipfile.ZIP_DEFLATED, compresslevel=6) as z:
            for root, dirs, files in os.walk(work):
                for f in files:
                    full = os.path.join(root, f)
                    if full == entp:
                        continue
                    rel = os.path.relpath(full, work)
                    z.write(full, rel)
        print('[+] wrote', output)
    finally:
        shutil.rmtree(work, ignore_errors=True)

if __name__ == '__main__':
    main()