#!/bin/bash
set -euo pipefail
cd "$(dirname "$0")/.."
seeds=(12345 171 2003 30011 400031 5000081 60000011 700000001 8000000009 90000000001 101010101011 424242424242)
SOAK_SEED="${seeds[0]}" bash scripts/test.sh
for seed in "${seeds[@]:1}"; do
    SOAK_SEED="$seed" .build/tests --soak-only
done
python3 - "${seeds[@]}" <<'PY'
from pathlib import Path
from collections import Counter
import re, sys

totals = Counter()
folder = Path('dist/proof')
for seed in sys.argv[1:]:
    report = (folder / f'soak-{seed}.txt').read_text()
    assert report.startswith(f'Seed {seed},')
    entries = re.findall(r'^(.+): (\d+) checked, (\d+) failed$', report, re.M)
    assert entries and all(int(failed)==0 for _, _, failed in entries)
    totals.update({suite:int(count) for suite,count,_ in entries})
lines = [f'{sum(totals.values()):,} assertions across {len(sys.argv)-1} seeded runs. No failures.',
         'Offscreen panels and injected data. Counts include repeated checks, not unique user journeys.', '']
lines.extend(f'{total:>9,}  {suite}' for suite,total in sorted(totals.items()))
summary = '\n'.join(lines)
print(summary)
(folder/'stress-report.txt').write_text(summary+'\n')
PY
