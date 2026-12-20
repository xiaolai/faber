"""Compare all reopen and autosave outcomes against production Rust and source mutations."""
import hashlib
import json
from pathlib import Path
import subprocess
import tempfile

here = Path(__file__).resolve().parent
source = (here.parents[1] / 'core/icon/src/reopen.rs').read_text()
raw = (here / 'vectors.json').read_bytes()
if hashlib.sha256(raw).hexdigest() != (here / 'vectors.json.sha256').read_text().split()[0]:
    raise ValueError('Studio vector checksum mismatch')
expected = json.loads(raw)
if len(expected) != 8:
    raise ValueError('Incomplete truth table')
with tempfile.TemporaryDirectory() as directory:
    root = Path(directory)
    (root / 'main.rs').write_text('''
mod reopen;
fn main() {
    for i in 0..8 {
        let (a,b,c) = (i & 4 != 0, i & 2 != 0, i & 1 != 0);
        println!("{} {}", reopen::faber_icon_reopen_v1(a,b,c),
                 reopen::faber_icon_writable_v1(a,b,c) as u8);
    }
}
''')
    mutations = [('if started','if !started'), ('if !valid','if valid'),
                 ('if exists','if !exists'), ('enabled &&','!enabled &&'),
                 ('!preview &&','preview &&'), ('&& !blocked','&& blocked')]
    for site, replacement in [('', '')] + mutations:
        if site and source.count(site) != 1:
            raise ValueError('Invalid reopen mutation site ' + site)
        (root / 'reopen.rs').write_text(source.replace(site, replacement))
        subprocess.run(['rustc', '--edition=2021', 'main.rs'], cwd=root, check=True, timeout=60)
        lines = subprocess.check_output([root / 'main'], text=True, timeout=15).splitlines()
        actual = [list(map(int, line.split())) for line in lines]
        if len(actual) != 8 or (actual == expected) == bool(site):
            raise ValueError('Studio verification failed for ' + (site or 'production'))
print('Studio replay matched all eight rows. Killed six source mutants.')
