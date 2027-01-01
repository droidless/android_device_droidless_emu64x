#!/usr/bin/env python3
"""Check a Zygote logcat sample against the actual guest preload inputs."""
import argparse
from pathlib import Path
import re
import subprocess
import sys
import uuid


def lines(text):
    return [s.strip() for s in text.splitlines() if s.strip() and not s.strip().startswith('#')]


def count_matches(policy, classes):
    hits = dict.fromkeys(lines(policy), 0)
    skipped = 0
    for name in lines(classes):
        matched = False
        for prefix in hits:
            if name.startswith(prefix):
                hits[prefix] += 1
                matched = True
        skipped += matched
    if not hits or not all(hits.values()):
        raise ValueError('empty policy or unmatched prefix')
    return skipped


EVENT = re.compile(r'^\S+\s+\S+\s+(\d+)\s+\d+\s+I\s+droidless_zygote_preload_skipped\s*:\s*'
                   r'Droidless preload: skipped=(\d+)\s*$', re.MULTILINE)


def verify_counts(log, pids, expected):
    if len(set(pids)) != 2 or expected <= 0:
        raise ValueError('invalid Zygote sample')
    results = {p: set() for p in pids}
    for pid, count in EVENT.findall(log):
        if int(pid) in results:
            results[int(pid)].add(int(count))
    if any(counts != {expected} for counts in results.values()):
        raise ValueError(f'expected {expected} skips per PID; observed {results}')


def main():
    parser = argparse.ArgumentParser()
    parser.add_argument('--adb', default='adb')
    parser.add_argument('--serial', default='0.0.0.0:6520')
    parser.add_argument('--root', type=Path, default=Path('/var/lib/vz/droidless'))
    parser.add_argument('--capture', action='store_true')
    args = parser.parse_args()

    def shell(*cmd):
        return subprocess.check_output([args.adb, '-s', args.serial, 'shell', *cmd],
                                       text=True, timeout=15)

    def boot_id():
        return str(uuid.UUID(shell('cat', '/proc/sys/kernel/random/boot_id').strip()))

    boot = boot_id()
    archive = args.root / 'logs' / f'zygote-{boot}.log'
    # The init action emits through liblog's main buffer, not the events buffer.
    log = shell('logcat', '-b', 'all', '-d', '-v', 'threadtime')
    if args.capture:
        if not EVENT.search(log) or boot != boot_id():
            raise ValueError('no current preload events')
        archive.parent.mkdir(exist_ok=True, parents=True)
        with archive.open('a', encoding='utf-8') as out:
            out.writelines(s+'\n' for s in log.splitlines() if EVENT.fullmatch(s))
        print(archive)
        return
    policy = shell('cat', '/product/etc/droidless-preload-denylist.txt')
    src = args.root / 'src/aosp/device/droidless/etc/droidless-preload-denylist.txt'
    if src.read_text(encoding='utf-8') != policy:
        raise ValueError('product policy differs from source')
    count = count_matches(policy, shell('cat', '/system/etc/preloaded-classes'))
    pids = [int(shell('pidof', name).strip()) for name in ('zygote64', 'zygote')]
    if archive.is_file():
        log += '\n' + archive.read_text(encoding='utf-8')
    verify_counts(log, pids, count)
    if boot != boot_id():
        raise ValueError('boot changed during verification')
    print(f'zygote64={pids[0]} zygote={pids[1]} skipped={count} each')


if __name__ == '__main__':
    try:
        main()
    except (ValueError, OSError, subprocess.SubprocessError) as exc:
        sys.exit(str(exc))
