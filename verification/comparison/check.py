"""Replay the proved authorization and movement bounds against production Rust."""
import hashlib
import json
from pathlib import Path
import subprocess
import tempfile

here = Path(__file__).resolve().parent
raw = (here / 'vectors.json').read_bytes()
if hashlib.sha256(raw).hexdigest() != (here / 'vectors.json.sha256').read_text().split()[0]:
    raise ValueError('Comparison vectors changed')
expected = json.loads(raw)
if len(expected) != 1193:
    raise ValueError('Incomplete comparison vectors')
source = (here.parents[1] / 'core/icon/src/comparison.rs').read_text()
mutations = [
    ('0 => found,', '0 => true,'),
    ('1 => found && !guard', '1 => found'),
    ('1 => found && !guard', '1 => !guard'),
    ('2 => !found', '2 => found'),
    ('3 => found || guard', '3 => guard'),
    ('3 => found || guard', '3 => found'),
    ('_ => false,', '_ => true,'),
    ('distance.min(room)', 'distance.max(room)'),
]
with tempfile.TemporaryDirectory() as d:
    root = Path(d)
    (root / 'main.rs').write_text('''
mod comparison;
fn main() {
    for op in 0..=255 {
        for (a,b) in [(false,false), (false,true), (true,false), (true,true)] {
            println!("{}", comparison::permit(op,a,b) as u8);
        }
    }
    let domain = [0,1,2,3,4,5,6,7,8,9,i64::MAX as u64,1 << 63,u64::MAX];
    for distance in domain {
        for room in domain {
            println!("{}", comparison::step(distance,room));
        }
    }
}
''')
    for old, new in [('', '')] + mutations:
        if old and source.count(old) != 1:
            raise ValueError('Unexpected mutation site ' + old)
        (root / 'comparison.rs').write_text(source.replace(old, new))
        subprocess.run(['rustc', '--edition=2021', 'main.rs'], cwd=root, check=True, timeout=60)
        actual = list(map(int, subprocess.check_output([root / 'main'], timeout=15).splitlines()))
        if len(actual) != len(expected) or (actual == expected) == bool(old):
            raise ValueError('Comparison replay failed ' + (new or 'production'))
print('All 1193 decisions matched. Killed eight live source mutants.')
