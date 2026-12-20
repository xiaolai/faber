"""Compare all startup and cache outcomes against production Rust and source mutations."""
import hashlib
import json
from pathlib import Path
import subprocess
import tempfile

here = Path(__file__).resolve().parent
source = (here.parents[1] / 'core/resources/src/startup.rs').read_text()
raw = (here / 'vectors.json').read_bytes()
if hashlib.sha256(raw).hexdigest() != (here / 'vectors.json.sha256').read_text().split()[0]:
    raise ValueError('Startup vector checksum mismatch')
expected = json.loads(raw)
if len(expected) != 8:
    raise ValueError('Incomplete truth table')
with tempfile.TemporaryDirectory() as directory:
    root = Path(directory)
    (root / 'main.rs').write_text('''
mod startup;
fn main() {
    for i in 0..8 {
        let (a,b,c) = (i & 4 != 0, i & 2 != 0, i & 1 != 0);
        println!("{} {} {}", startup::faber_startup_recover_v1(a,b,c),
                 startup::faber_startup_prune_v1(a,b,c) as u8,
                 startup::faber_startup_projection_v1(a,b,c));
    }
}
''')
    mutations = [('if !pending', 'if pending'), ('if !unchanged', 'if unchanged'),
                 ('if exited', 'if !exited'), ('cached &&', '!cached &&'),
                 ('!same &&', 'same &&'), ('&& closed', '&& !closed'),
                 ('if active', 'if !active'), ('if replacement', 'if !replacement'),
                 ('if warm', 'if !warm')]
    for site, replacement in [('', '')] + mutations:
        if site and source.count(site) != 1:
            raise ValueError('Invalid startup mutation site ' + site)
        (root / 'startup.rs').write_text(source.replace(site, replacement))
        subprocess.run(['rustc', '--edition=2021', 'main.rs'], cwd=root, check=True, timeout=60)
        lines = subprocess.check_output([root / 'main'], text=True, timeout=15).splitlines()
        actual = [list(map(int, line.split())) for line in lines]
        if len(actual) != 8 or (actual == expected) == bool(site):
            raise ValueError('Startup verification failed for ' + (site or 'production'))
print('Startup replay matched all eight rows. Killed nine source mutants.')
