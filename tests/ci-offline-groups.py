#!/usr/bin/env python3
"""Every step of the offline job in check.yml runs in exactly one matrix group (B129).

The shared setup below runs in every group; every other step needs one `if: matrix.group == '<group>'` naming a
group of the matrix, and every group must run at least one step. Prints the step -> group table."""
import re
import sys
from pathlib import Path

import yaml

SHARED = {
    'actions/checkout',
    'oven-sh/setup-bun',
    'Reproduce immutable application programs and ARC-56 specification',
    'Install pinned Algorand tools',
}

job = yaml.safe_load((Path(__file__).resolve().parent.parent / '.github/workflows/check.yml').read_text())['jobs']['offline']
groups = job['strategy']['matrix']['group']
used, errors = set(), []
for step in job['steps']:
    label = step.get('name') or step.get('run') or step['uses'].split('@')[0]
    cond = step.get('if')
    if label in SHARED and cond is None:
        print(f'{"(all)":16} {label}')
        continue
    m = re.fullmatch(r"matrix\.group == '([a-z0-9-]+)'", cond or '')
    if not m or m[1] not in groups:
        errors.append(f'not in exactly one matrix group: {label} (if: {cond})')
        continue
    used.add(m[1])
    print(f'{m[1]:16} {label}')
errors += [f'group runs no step: {g}' for g in groups if g not in used]
if errors:
    sys.exit('FAIL offline groups:\n' + '\n'.join(errors))
print(f'OK offline groups: {len(job["steps"])} steps in {len(groups)} groups')
