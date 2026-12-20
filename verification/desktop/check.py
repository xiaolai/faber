"""Replay all desktop events against production Rust and single-site mutants."""
import hashlib
import json
from pathlib import Path
import subprocess
import tempfile

HERE = Path(__file__).resolve().parent
SOURCE = HERE.parents[1] / 'core/workbench/src/desktop.rs'


def check():
    raw = (HERE / 'vectors.json').read_bytes()
    pin = (HERE / 'vectors.json.sha256').read_text().split()[0]
    if hashlib.sha256(raw).hexdigest() != pin:
        raise ValueError('Desktop vector checksum mismatch')
    expected = json.loads(raw)
    if len(expected) != 2064:
        raise ValueError('Incomplete desktop vector coverage')
    raw_source = SOURCE.read_bytes()
    original = raw_source.decode('utf-8')
    variants = {'production': original}
    for event in range(4):
        key = f'({event}, true, true, true)'
        if original.count(key) != 1:
            raise ValueError(f'Expected one mutation site for desktop event {event}')
        for field in (1, 2, 3):
            bits = [str(event), 'true', 'true', 'true']
            bits[field] = '_'
            variants[f'{event}-{field}'] = original.replace(key, '(' + ', '.join(bits) + ')')
    if original.count('_ => 0,') != 1:
        raise ValueError('Expected one reserved-event arm')
    variants['reserved'] = original.replace('_ => 0,', '(4..=255, _, _, _) => 1, _ => 0,')
    expr = '!(qemu_rfb && bound_pid && (windows || linux_console_only))'
    if original.count(expr) != 1:
        raise ValueError('Expected one automatic inspection predicate')
    for field in ('qemu_rfb', 'bound_pid', 'windows', 'linux_console_only'):
        variants[field] = original.replace(expr, expr.replace(field, '!' + field))
    killed = {}
    with tempfile.TemporaryDirectory() as tmp:
        root = Path(tmp)
        (root / 'replay.rs').write_bytes((HERE / 'replay.rs').read_bytes())
        for name, source in variants.items():
            (root / 'desktop.rs').write_text(source)
            subprocess.run(['rustc', '--edition=2021', 'replay.rs'], cwd=root, check=True, timeout=60)
            results = subprocess.check_output([root / 'replay'], timeout=15).splitlines()
            if len(results) != len(expected):
                raise ValueError('Truncated Rust desktop replay')
            delta = [i for i, (a, b) in enumerate(zip(expected, results)) if a != int(b)]
            if name == 'production':
                if delta:
                    raise ValueError(f'Desktop mismatch at {delta[0]}')
            elif not delta:
                raise ValueError(f'Surviving desktop mutant {name}')
            else:
                killed[name] = delta[0]
    print(json.dumps(dict(sourceSha256=hashlib.sha256(raw_source).hexdigest(),
                          vectorsSha256=pin, cases=len(expected), divergences=0, rejected=killed)))


if __name__ == '__main__':
    check()
