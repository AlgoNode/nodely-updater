#!/bin/bash
# Fails on any unverified download-and-run install command in the user docs (B101).
# The only allowed form is the protected testnet one-liner rendered by nup-run-site's bootstrap/render.py, kept
# byte for byte in tests/fixtures/one-liner-testnet.{sh,ps1}.txt: the text of nup.run's copy buttons, one command laid
# out over several lines with ' \' (Unix) or ' `' (Windows) continuations. Usage: tests/docs-one-liners.sh [FILE...]
set -euo pipefail
cd "$(dirname "$0")/.."
if (($# == 0)); then
    shopt -s nullglob globstar
    set -- README.md docs/**/*.md contract/installer/README.md autoattest/README.md
fi
exec python3 -B - "$@" <<'EOF'
import re, sys
from pathlib import Path

ALLOWED = [Path('tests/fixtures/one-liner-testnet.' + ext + '.txt').read_text().rstrip('\n') for ext in ('sh', 'ps1')]
# The fixtures themselves must keep the registry read and the hash check, and the multi-line layout of the page.
for text, needles in zip(ALLOWED, [
    ['--app-id 781436871 -n str:install.sh', 'Genesis hash: SGO1GKSzyE7IEPItTxCByw9x8FmnrCDexi9/cOUJOiI=',
     "'\\''https://nup.run/install.sh'\\'' -o \"$d/script\"", 'fail "unapproved installer"', 'sudo bash "$d/script" "$@"'],
    ['--app-id 781436871 -n str:install.ps1', 'Genesis hash: SGO1GKSzyE7IEPItTxCByw9x8FmnrCDexi9/cOUJOiI=',
     "'https://nup.run/install.ps1' -OutFile $file", "-ne $pin) { throw 'Unapproved installer' }"],
]):
    for needle in needles:
        if needle not in text:
            sys.exit('FAIL docs one-liners: fixture lost ' + needle)
for text, cont, last in zip(ALLOWED, (' \\', ' `'), ("' nodeup", '}')):
    lines = text.split('\n')
    if len(lines) < 10 or not all(line.endswith(cont) for line in lines[:-1]) or lines[-1] != last:
        sys.exit('FAIL docs one-liners: fixture is not the multi-line copy command: ' + lines[0])
    if [line for line in lines if line != line.rstrip() or '\t' in line or '\r' in line]:
        sys.exit('FAIL docs one-liners: fixture has trailing whitespace, a tab or a CR')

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
    ('dispatcher outside the protected one-liner', r'nup\.run/install\.(?:sh|ps1)'),
]


def scan(text):
    """Return (label, line) for every unverified command left after removing the exact protected one-liners."""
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
    ALLOWED[0].replace('  [ "${hash%% *}" = "$pin" ] || fail "unapproved installer"; \\\n', ''),
    ALLOWED[1].replace("    if ((Get-FileHash -LiteralPath $file -Algorithm SHA256).Hash -ne $pin) { throw 'Unapproved installer' }; `\n", ''),
]
GOOD = [
    *ALLOWED,
    ALLOWED[0] + ' --delegate B_ADDRESS',
    ALLOWED[1] + ' -Delegate B_ADDRESS',
    "printf 'X-Algo-API-Token: %s\\n' \"$ALGOD_TOKEN\" | curl -fsS --header @- \"$ALGOD_URL/v2/status\" | jq .",
    'Invoke-WebRequest -UseBasicParsing "$base/SHA256SUMS" -OutFile SHA256SUMS',
    'curl -fsSLO "$base/install-linux.sh"',
    'bash ./check.sh --plan',
    '.\\check.ps1 -Delegate B_ADDRESS',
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
    sys.exit('FAIL docs one-liners: use the protected one-liner from tests/fixtures/one-liner-testnet.*.txt or check.sh')
if len(sys.argv) > 1 and 'README.md' in sys.argv[1:] and not all(seen):
    sys.exit('FAIL docs one-liners: README.md and the docs must show both protected one-liners')
print(f'PASS docs one-liners: {len(sys.argv) - 1} files, protected one-liners shown {seen[0]} (sh) and {seen[1]} (ps1) times')
EOF
