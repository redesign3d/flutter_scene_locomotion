"""Report medians across runs. Reject abbreviated trials and content drift."""
import json
from pathlib import Path
import statistics
import sys

root = Path(sys.argv[1])
targets = ['desktop', 'web']
if (root / 'baseline.json').exists():
    targets.insert(0, 'baseline')
data = {}
reference = {}
work = {}
for target in targets:
    report = json.loads((root / (target + '.json')).read_text())
    trials = report['trials']
    if (len(trials) < 3 or report['measuredFrames'] < 3600 or
            min(t['warmupUs'] for t in trials) < 5000000 or
            min(t['elapsedUs'] for t in trials) < 60000000):
        raise ValueError(f'{target} has incomplete trials')
    rows = {}
    for trial in trials:
        if len(trial['cases']) != 24:
            raise ValueError('expected full matrix')
        for key, case in trial['cases'].items():
            metric = (case['joints'], case['active'])
            observed = tuple(case[name] for name in (
                'poseHash', 'eventHash', 'events', 'jointWritesPerCommit',
                'commits', 'buffers'
            ))
            if reference.setdefault(metric, observed) != observed:
                raise ValueError(f'{target} work or pose drift at {key}')
            # ffb4e16 predates the track and joint counters. Never interpret
            # those uninstrumented fields as zero actual work.
            if target != 'baseline':
                counts = (case['tracks'], case['sampledJoints'])
                if min(counts) <= 0 or work.setdefault(metric, counts) != counts:
                    raise ValueError(f'{target} changed sample counts at {key}')
            rows.setdefault(key, []).append(case)
    data[target] = {}
    for key, cases in rows.items():
        fields = {k: statistics.median(c[k] for c in cases) for k in ('p50','p95','p99')}
        fields['max'] = max(c['max'] for c in cases)
        fields['p95Trials'] = [c['p95'] for c in cases]
        fields['frameSharePct'] = fields['p95'] * .006
        data[target][key] = fields
    for size in (65,120):
        delta = data[target][f'{size}/500/3']['p95'] / data[target][f'{size}/5/3']['p95'] - 1
        print(f'{target} {size} joints, 5 to 500, growth {delta:.1%}')
(root / 'summary.json').write_text(json.dumps(data, indent=2)+'\n')
