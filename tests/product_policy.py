import hashlib
import json
import os
import re
import subprocess
import sys
from collections import Counter
from pathlib import Path

INITIAL_EXCEPTIONS = {
    '00924b7e4b85ba8038dc5bbf677ab37e6366f5f1634216afc072a126919a1b80': 1,
    '2013a450ebf424189bbe4204b76b1c76c7fa2208e81238b0e174777225186ce9': 1,
    '37a7af92bc5aff8677227d0eff073da52e2dda4d4ec9122896f069bed1467060': 2,
    '3a384df0a0b3f396730a3a267460ba1f8416b39270773dc0a6962572fcd90a5c': 1,
    '4295239e66732916a60d625f31150241843be89fd363dfb11b49b92f3c8a5cb9': 3,
    '4905361508d2fc2030636233c06a2d933e1a56eac132a7a7ca758882d4466532': 13,
    '4fd3819f4e77e89c6a9feace0d8b5d3408ec5ebd4d8af1ab2fa68c4cfa299ccb': 1,
    '6341e6b48032d628aa3143b42ecbe1147be899188282bb3a5492e71fd25bce6b': 8,
    '6f27d050d037bf5fa21c87912729841c8a8fe5edd3f688b4f7c0a48a297b5984': 1,
    '6f786243725d342ba46853173ed687917862e0693d04b7cbfe07f7ed34f8dca1': 5,
    '7629ab943ea96300972d1a3766c95abd79df4ecbbe1b366a6d8ebf92a0467bfb': 1,
    'a0873a18c847bb3f0a3f78d385ff50c0354adb0d6bbc1d73fce7457e1cae794d': 16,
    'abbcb40c946f7273f72f331f2e461743477f8ac4f0d5cdce99c2c68100b25b3d': 3,
    'b7b26651f6e30971743f34a530ebd23833eda712e63b732c309d1f6fdced19cf': 1,
    'c474dd18e30940c9045832f2fa18716dcf3a3417728cb37087bce3ee15454782': 4,
    'ca2c8abdaf00d2ddf75dfacb1861dd2daffa4dfef229d949448f5a5a8e01606f': 1,
    'cd8c4d4e8e1db43a80d03825e684ac5f9782ba8fd4e8ad0af6af36b691fa92a2': 6,
    'ddca05f7db9974194177ffb1cd04aabce132bb60cabd725b5d45242f64ed8e8e': 1,
}
RULES = {
    'product': r'(?<![a-z0-9])(?:omp|opencode|hermes|restic|abkit|tern|sidetone|hark|carly|agent-config)(?![a-z0-9])',
    'job': r'(?<![a-z0-9])(?:fieldglass|parking|haircut|receipts|timesheet)(?![a-z0-9])',
    'version': r'(?<![\w.])v?\d+\.\d+\.\d+(?![\d.])',
    'host': r'(?:https?://|ssh://|git@)[a-z0-9][a-z0-9.-]*\.[a-z]{2,}|\b(?:\d{1,3}\.){3}\d{1,3}\b|\b[a-z0-9.-]+\.(?:local|ts\.net)\b',
    'account': r'/Users/(?!Shared\b|underground\b)[a-z0-9_-]+|[a-z0-9._%+-]+@[a-z0-9.-]+\.[a-z]{2,}',
}
PATTERN = re.compile('|'.join(f'(?P<{name}>{rule})' for name, rule in RULES.items()), re.I)


def findings(files):
    for path, content in files:
        lines = [(path, 0), *((line, number) for number, line in enumerate(content.splitlines(keepends=True), 1))]
        for line, number in lines:
            for match in PATTERN.finditer(line):
                key = hashlib.sha256((path + '\0' + match.group(0).lower()).encode()).hexdigest()
                yield key, path, number, match.lastgroup


def tree(rev):
    names = subprocess.check_output(['git', 'ls-tree', '-rz', '--name-only', rev])
    for name in names.decode().split('\0'):
        if not name or name.startswith(('.github/', 'tests/', 'docs/')) or name.endswith('.md'):
            continue
        yield name, subprocess.check_output(['git', 'show', f'{rev}:{name}']).decode()


def check(current, legacy):
    allowed = Counter(legacy)
    failed = False
    for key, path, number, kind in current:
        if allowed[key]:
            allowed[key] -= 1
            continue
        print(f'{path}:{number}: fixed {kind}; move the value to the configuration repository', file=sys.stderr)
        failed = True
    return 1 if failed else 0


def main():
    current = list(findings(tree('HEAD')))
    event_path = os.environ.get('GITHUB_EVENT_PATH')
    if event_path:
        event = json.loads(Path(event_path).read_text())
        base = event['pull_request']['base']['sha'] if 'pull_request' in event else event['before']
        if not re.fullmatch('[0-9a-f]{40}', base):
            sys.exit('invalid comparison revision')
        if subprocess.run(['git', 'cat-file', '-e', base], stderr=subprocess.DEVNULL).returncode:
            subprocess.run(['git', 'fetch', '--no-tags', '--depth=1', 'origin', base], check=True, timeout=120)
    else:
        base = 'HEAD^'
    legacy = Counter(row[0] for row in findings(tree(base)))
    if subprocess.run(['git', 'cat-file', '-e', f'{base}:tests/product_policy.py'], stderr=subprocess.DEVNULL).returncode:
        legacy.update(INITIAL_EXCEPTIONS)
    return check(current, legacy.elements())


if __name__ == '__main__':
    sys.exit(main())
