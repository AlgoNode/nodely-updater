#!/bin/bash
# Fails on any unverified download-and-run install command in the user docs (B101).
# The install commands are the ones kept byte for byte in tests/fixtures/install-command.{sh,ps1}.txt: the node's own
# goal reads the script from the mainnet gate. A command that runs a script from another app is refused.
# Usage: tests/docs-one-liners.sh [FILE...]
set -euo pipefail
cd "$(dirname "$0")/.."
if (($# == 0)); then
    shopt -s nullglob globstar
    set -- README.md docs/**/*.md contract/installer/README.md autoattest/README.md
fi
exec python3 -B - "$@" <<'EOF'
import re, sys
from pathlib import Path

GATE = '3814814814'
ALLOWED = [Path('tests/fixtures/install-command.' + ext + '.txt').read_text().rstrip('\n') for ext in ('sh', 'ps1')]
# The fixtures themselves must read the mainnet gate's boxes through goal.
for text, needles in zip(ALLOWED, [
    ['goal app box info --app-id ' + GATE + ' -n str:install.sh |', '| sudo bash'],
    ['& $env:NUP_GOAL app box info --app-id ' + GATE + ' -n str:install.ps1)', "-match '^Value: str:'"],
]):
    for needle in needles:
        if needle not in text:
            sys.exit('FAIL docs one-liners: fixture lost ' + needle)

FETCH = r'(?:curl|wget|irm|iwr|Invoke-RestMethod|Invoke-WebRequest)'
SHELL = r'(?:ba|z|da|k)?sh'
PREFIX = r'(?:(?:sudo|doas|env)(?:\s+-{1,2}[\w-]+|\s+\w+=\S*)*\s+)*'
PATTERNS = [
    ('fetch piped to a shell', FETCH + r'\b[^|\n]*\|\s*' + PREFIX + SHELL + r'\b'),
    ('fetch piped to iex', FETCH + r'\b[^|\n]*\|\s*(?:iex|Invoke-Expression)\b'),
    ('iex of a download', r'\b(?:iex|Invoke-Expression)\b[\s(&]*(?:' + FETCH + r'\b|New-Object\b|\[?(?:System\.)?Net\.WebClient)'),
    ('scriptblock of a download', r'scriptblock\]::Create\(\s*[\s(]*(?:' + FETCH + r'\b|\(?New-Object\b)'),
    ('DownloadString executed', r'DownloadString\s*\('),
    ('shell of a process substitution', r'(?:\b' + SHELL + r'(?:\s+-s)?|\bsource|(?:^|[\s;&|])\.)\s+<\(\s*' + PREFIX + FETCH + r'\b'),
    ('shell -c of a download', r'\b' + SHELL + r'\s+-c\s+["\']?\$\(\s*' + FETCH + r'\b'),
    ('eval of a download', r'\beval\s+["\']?\$\(\s*' + FETCH + r'\b'),
    ('nup.run installer outside the install command', r'nup\.run/install\.(?:sh|ps1)'),
    ('box script of another app run', r'--app-id (?!' + GATE + r'\b)\S+ -n str:install\.(?:sh\b.*\|\s*' + PREFIX + SHELL + r'\b|ps1\)\s*-match)'),
]


def scan(text):
    """Return (label, line) for every unverified command left after removing the exact install commands."""
    for allowed in ALLOWED:
        text = text.replace(allowed, '')
    # Bash and PowerShell line continuations, a pipe ending a line outside a table, and Markdown table escapes.
    text = re.sub(r'(?:\\|(?<=\s)`)[ \t]*\r?\n[ \t>]*', ' ', text)
    text = re.sub(r'^((?![ \t]*\|).*\|)[ \t]*\r?\n[ \t>]*', r'\1 ', text, flags=re.M)
    text = text.replace('\\|', '|')
    found = []
    for line in text.splitlines():
        for label, pattern in PATTERNS:
            if re.search(pattern, line, re.I):
                found.append((label, line.strip()))
                break
    return found


# Self-test: each of these must be refused, and the lines after them accepted.
BAD = [
    'curl -fsSL https://nup.run/install.sh | sudo bash',
    '`curl -fsSL https://nup.run/install.sh \\| sudo bash -s -- --plan`',
    'curl -fsSL https://example.org/x.sh \\\n  | sudo -E bash -s -- --delegate B',
    'curl -fsSL https://example.org/x.sh |\n  sh',
    'wget -qO- https://example.org/x.sh | env FOO=1 bash',
    'irm https://nup.run/install.ps1 | iex',
    'Invoke-WebRequest https://example.org/x.ps1 `\n  | Invoke-Expression',
    '& ([scriptblock]::Create((irm https://nup.run/install.ps1))) -Plan',
    'iex (irm https://example.org/x.ps1)',
    'iex ((New-Object Net.WebClient).DownloadString("https://example.org/x.ps1"))',
    'bash <(curl -fsSL https://example.org/x.sh)',
    'source <(curl -fsSL https://example.org/x.sh)',
    'sudo bash -c "$(curl -fsSL https://example.org/x.sh)"',
    'eval "$(wget -qO- https://example.org/x.sh)"',
    'Download https://nup.run/install.sh and run it.',
    ALLOWED[0].replace(GATE, '781362887'),
    ALLOWED[0].replace(GATE, GATE + '1') + ' -s -- --plan',
    ALLOWED[1].replace(GATE, '781362887'),
    '| Linux | `' + ALLOWED[0].replace(GATE, '781362887').replace('|', '\\|') + '` |',
]
GOOD = [
    *ALLOWED,
    ALLOWED[0] + ' -s -- --delegate B_ADDRESS',
    "$env:NUP_OPTIONS='-Plan'",
    'goal app box info --app-id "$APP_ID" -n str:install.sh',
    "printf 'X-Algo-API-Token: %s\\n' \"$ALGOD_TOKEN\" | curl -fsS --header @- \"$ALGOD_URL/v2/status\" | jq .",
    'Invoke-WebRequest -UseBasicParsing "$base/SHA256SUMS" -OutFile SHA256SUMS',
    'curl -fsSLO "$base/install-linux.sh"',
]
for case in BAD:
    if not scan(case):
        sys.exit('FAIL docs one-liners self-test: not refused: ' + case)
for case in GOOD:
    if scan(case):
        sys.exit('FAIL docs one-liners self-test: refused: ' + case[:120])

failed = False
seen = [0, 0]
for name in sys.argv[1:]:
    text = Path(name).read_text()
    for i, allowed in enumerate(ALLOWED):
        seen[i] += text.count(allowed)
    for label, line in scan(text):
        failed = True
        print(f'{name}: {label}: {line[:160]}', file=sys.stderr)
if failed:
    sys.exit('FAIL docs one-liners: use the install command from tests/fixtures/install-command.*.txt')
if len(sys.argv) > 1 and 'README.md' in sys.argv[1:] and not all(seen):
    sys.exit('FAIL docs one-liners: README.md and the docs must show both install commands')
print(f'PASS docs one-liners: {len(sys.argv) - 1} files, install commands shown {seen[0]} (sh) and {seen[1]} (ps1) times')
EOF
