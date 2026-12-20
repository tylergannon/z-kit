"""Summarize the complete series, excluding pilots. Times in milliseconds."""
import csv
from math import ceil
from pathlib import Path
from statistics import median
import sys

path = Path(sys.argv[1]) if len(sys.argv) > 1 else Path('evidence/full.csv')
with path.open() as f:
    rows = list(csv.DictReader(f))
names = ['initial', 'heading', 'handler', 'reverse', 'add', 'reorder', 'type', 'collision', 'version']
assert [(int(r['run']), r['change']) for r in rows] == [(i, n) for i in range(1, 11) for n in names]
assert all(r['outcome'] == ('wrong-board' if r['change'] == 'collision' else 'pass') for r in rows)
print('group         n   median build    median paint   p95 paint   max paint')
for group in names + ['compatible']:
    keep = [r for r in rows if r['change'] in (names[1:6] if group == 'compatible' else [group])]
    values = sorted(float(r['paint_ms']) for r in keep)
    build = median(float(r['build_ms']) for r in keep)
    print(f'{group:12} {len(keep):2} {build:12.1f} {median(values):15.1f} '
          f'{values[ceil(.95*len(values))-1]:11.1f} {max(values):11.1f}')
