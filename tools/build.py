"""Builds the release files from this repository and a Windows build of mpv.

usage: python tools/build.py --mpv-dir PATH [--with-exe]

PATH is a folder holding mpv.exe (64-bit build from shinchiro, https://github.com/shinchiro/mpv-winbuild-cmake)
and d3dcompiler_43.dll. Results go to dist/:

  ZoomPlayer-Windows-64bit.zip   the whole program, for new installs
  ZoomPlayer-update.zip          what the built-in updater downloads: settings, scripts, filters and the
                                 guide. Add --with-exe when mpv itself was updated, so the program file
                                 is included too.

Both have one top folder, ZoomPlayer/, which the updater relies on.
The version comes from VERSION in ZoomPlayer/portable_config/scripts/zoomplayer.lua; publish the
release with the tag v<VERSION> and both zips attached.
"""
import argparse
import os
import re
import sys
import zipfile

ROOT = os.path.dirname(os.path.dirname(os.path.abspath(__file__)))
PKG = os.path.join(ROOT, 'ZoomPlayer')
SKIP = {'zoomplayer-state.json'}


def version():
    lua = open(os.path.join(PKG, 'portable_config', 'scripts', 'zoomplayer.lua'), encoding='utf-8').read()
    m = re.search(r"^local VERSION = '(\d+\.\d+\.\d+)'", lua, re.M)
    if not m:
        sys.exit('VERSION not found in zoomplayer.lua')
    return m.group(1)


def package_files():
    for base, dirs, files in os.walk(PKG):
        dirs.sort()
        for f in sorted(files):
            if f in SKIP or f.endswith('.exe') or f.endswith('.dll'):
                continue
            full = os.path.join(base, f)
            yield full, os.path.join('ZoomPlayer', os.path.relpath(full, PKG)).replace(os.sep, '/')


def write_zip(path, extra):
    with zipfile.ZipFile(path, 'w', zipfile.ZIP_DEFLATED, compresslevel=9) as z:
        for src, arc in extra:
            z.write(src, arc)
        for src, arc in package_files():
            z.write(src, arc)
    print('%-34s %8.1f MB' % (os.path.basename(path), os.path.getsize(path) / 1e6))


def main():
    ap = argparse.ArgumentParser(description=__doc__, formatter_class=argparse.RawDescriptionHelpFormatter)
    ap.add_argument('--mpv-dir', required=True, help='folder with mpv.exe and d3dcompiler_43.dll')
    ap.add_argument('--with-exe', action='store_true', help='also put the program file in the update zip')
    ap.add_argument('--out', default=os.path.join(ROOT, 'dist'))
    a = ap.parse_args()

    exe = os.path.join(a.mpv_dir, 'mpv.exe')
    if not os.path.exists(exe):
        exe = os.path.join(a.mpv_dir, 'ZoomPlayer.exe')
    dll = os.path.join(a.mpv_dir, 'd3dcompiler_43.dll')
    for f in (exe, dll):
        if not os.path.exists(f):
            sys.exit('missing ' + f)
    os.makedirs(a.out, exist_ok=True)
    print('ZoomPlayer', version())
    binaries = [(exe, 'ZoomPlayer/ZoomPlayer.exe'), (dll, 'ZoomPlayer/d3dcompiler_43.dll')]
    write_zip(os.path.join(a.out, 'ZoomPlayer-Windows-64bit.zip'), binaries)
    write_zip(os.path.join(a.out, 'ZoomPlayer-update.zip'), binaries[:1] if a.with_exe else [])


if __name__ == '__main__':
    main()
