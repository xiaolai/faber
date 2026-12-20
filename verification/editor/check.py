"""Replay all editor events against production Rust and single-site mutants."""
import hashlib
import json
from pathlib import Path
import subprocess
import tempfile

HERE = Path(__file__).resolve().parent
SOURCE = HERE.parents[1] / 'core/workbench/src/editor.rs'


def check():
    raw = (HERE / 'vectors.json').read_bytes()
    pin = (HERE / 'vectors.json.sha256').read_text().split()[0]
    if hashlib.sha256(raw).hexdigest() != pin:
        raise ValueError('Editor vector checksum mismatch')
    expected = json.loads(raw)
    if len(expected) != 2048:
        raise ValueError('Incomplete editor vector coverage')
    original = SOURCE.read_text()
    variants = {'production': original}
    for event in range(3):
        key = f'({event}, true, true, true)'
        if original.count(key) != 1:
            raise ValueError(f'Expected one mutation site for editor event {event}')
        for field in (1, 2, 3):
            bits = [str(event), 'true', 'true', 'true']
            bits[field] = '_'
            variants[f'{event}-{field}'] = original.replace(key, '(' + ', '.join(bits) + ')')
    if original.count('_ => 0,') != 1:
        raise ValueError('Expected one reserved-event arm')
    variants['reserved'] = original.replace('_ => 0,', '_ => 1,')
    killed = {}
    with tempfile.TemporaryDirectory() as tmp:
        root = Path(tmp)
        (root / 'replay.rs').write_bytes((HERE / 'replay.rs').read_bytes())
        for name, source in variants.items():
            (root / 'editor.rs').write_text(source)
            subprocess.run(['rustc', '--edition=2021', 'replay.rs'], cwd=root, check=True, timeout=60)
            results = subprocess.check_output([root / 'replay'], timeout=15).splitlines()
            if len(results) != len(expected):
                raise ValueError('Truncated Rust editor replay')
            delta = [i for i, (a, b) in enumerate(zip(expected, results)) if a != int(b)]
            if name == 'production':
                if delta:
                    raise ValueError(f'Editor mismatch at {delta[0]}')
            elif not delta:
                raise ValueError(f'Surviving editor mutant {name}')
            else:
                killed[name] = delta[0]
    print(json.dumps(dict(sourceSha256=hashlib.sha256(SOURCE.read_bytes()).hexdigest(),
                          vectorsSha256=pin, cases=len(expected), divergences=0, rejected=killed)))


if __name__ == '__main__':
    check()
