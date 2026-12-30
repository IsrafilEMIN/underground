import hashlib
import json
import os
import re
import subprocess
import sys
from collections import Counter
from pathlib import Path

INITIAL_INVENTORY = 'e341cf840745b329843357378dc34d4e4429844f61b471b994b568e70f116e93'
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
    if subprocess.run(['git', 'cat-file', '-e', f'{base}:tests/product_policy.py'], stderr=subprocess.DEVNULL).returncode:
        inventory = ''.join(sorted(row[0] for row in current)).encode()
        if hashlib.sha256(inventory).hexdigest() == INITIAL_INVENTORY:
            return 0
    return check(current, (row[0] for row in findings(tree(base))))


if __name__ == '__main__':
    sys.exit(main())
