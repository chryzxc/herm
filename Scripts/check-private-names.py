"""Keep the maintainer's own Bot names out of the repository.

Names come from local Hermes profile folders ($HERMES_HOME/profiles, default
~/.hermes/profiles) plus an optional gitignored `.private-names` file (one per
line, for display names such as a renamed default Bot; `-name` drops a profile
whose name is an ordinary code word, like canvas). Nothing private is
committed, so CI has no names and passes; the check guards local commits.

Only Bot-like uses fail: a quoted name, an @mention, or a capitalized proper noun.
"""
from pathlib import Path
import os
import re
import subprocess
import sys

SKIP = re.compile(r'^Sources/Herm/Resources/|\.(png|jpg|jpeg|gif|icns|ico|pdf|ttf|otf|woff2?|car|dmg|zip)$', re.I)


def private_names(home=None, extra=Path('.private-names')):
    home = Path(home or os.environ.get('HERMES_HOME') or Path.home() / '.hermes')
    names = {p.name for p in (home / 'profiles').glob('*') if p.is_dir()}
    dropped = {'default'}
    if extra.exists():
        for line in (raw.strip().lower() for raw in extra.read_text().splitlines()):
            if line.startswith('-'):
                dropped.add(line[1:].strip())
            elif line and not line.startswith('#'):
                names.add(line)
    # ponytail: word-level match; ordinary-word names must be dropped via `-name` or they false-positive.
    return sorted({n.lower() for n in names} - dropped)


def violations(source, names, path='Fixture.swift'):
    if not names:
        return []
    alt = '|'.join(map(re.escape, names))
    quoted = re.compile(rf'["\'`@]({alt})\b', re.I)
    proper = re.compile(rf'\b({"|".join(re.escape(n.capitalize()) for n in names)})\b')
    findings = []
    for number, line in enumerate(source.splitlines(), 1):
        match = quoted.search(line) or proper.search(line)
        if match:
            findings.append(f'{path}:{number}: error: "{match.group(1)}" is a local Bot name; use a neutral fixture name.')
    return findings


def _self_check():
    names = ['samplebot', 'canvas']
    assert violations('let id = "samplebot"', names)
    assert violations('// ask @Samplebot to review', names)
    assert violations('/// "Switch to Samplebot"', names)
    assert violations('Samplebot here.', names)
    assert not violations('draw on the canvas', names)
    assert not violations('let canvasView = 1', names)
    assert violations('profile: "canvas"', names)
    assert not violations('anything', [])


if __name__ == '__main__':
    _self_check()
    names = private_names()
    if not names:
        print('Private-name check skipped: no local Hermes profiles or .private-names.')
        sys.exit(0)
    files = subprocess.run(['git', 'ls-files'], capture_output=True, text=True, check=True).stdout.split('\n')
    findings = []
    for path in filter(None, files):
        if SKIP.search(path) or not Path(path).is_file():
            continue
        try:
            text = Path(path).read_text()
        except UnicodeDecodeError:
            continue
        findings += violations(text, names, path)
    print('\n'.join(findings) if findings else f'Private-name check passed ({len(names)} local names).')
    sys.exit(bool(findings))
