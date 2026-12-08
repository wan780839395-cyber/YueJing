"""Build in a fresh scratch directory from an x64 MSVC developer shell."""
import argparse
import os
from pathlib import Path
import subprocess
import sys

here = Path(__file__).resolve().parent
src = here.parents[1] / 'Sources' / 'CWOFF2'
b = src / 'brotli' / 'c'
w = src / 'woff'
p = argparse.ArgumentParser()
p.add_argument('output', type=Path)
p.add_argument('--asan', action='store_true')
a = p.parse_args()
out = a.output.resolve()
scratch = Path(os.environ['PI_SCRATCH_DIR']).resolve()
if not out.is_relative_to(scratch) or out == scratch:
    p.error('output must be a dedicated directory under PI_SCRATCH_DIR')
out.mkdir(parents=True, exist_ok=False)
os.chdir(out)
os.environ.update(TMP=str(out), TEMP=str(out))
flags = ['/nologo','/MD','/utf-8','/O1','/DNDEBUG','/DYJ_WOFF2_TEST',f'/I{b / "include"}',
         f'/I{src}',f'/I{w / "include"}']
if a.asan: flags += ['/fsanitize=address','/Zi']
files = (sorted((b/'common').glob('*.c')) + sorted((b/'dec').glob('*.c')) +
         [src/'yj_context.cpp',src/'yj_woff2.cpp',here/'harness.cpp'] + sorted((w/'src').glob('*.cc')))
failed = False
for f in files:
    cmd = ['cl','/c', *flags, *([] if f.suffix=='.c' else ['/std:c++17','/EHsc']), str(f)]
    failed |= subprocess.run(cmd).returncode != 0
if failed: sys.exit(1)
objects = [f'{f.stem}.obj' for f in files]
sys.exit(subprocess.run(['cl','/nologo', *(['/fsanitize=address'] if a.asan else []), *objects,
                          '/Fe:decode.exe','/link','/INCREMENTAL:NO', *(['/DEBUG'] if a.asan else [])]).returncode)
