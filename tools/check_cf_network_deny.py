#!/usr/bin/env python3
"""Verify the host blocks network for a target package (Round 29 network deny).

Checks the package UID is known, that Settings.Global
droidless_network_denied_packages lists the target package, then installs and
runs the supplied probe APK with a bounded timeout and parses its logcat output.
Prints explicit PASS/FAIL and exits nonzero on any failure.

Usage: check_cf_network_deny.py [probe.apk] [--package PKG] [--token TOKEN]
"""
import argparse
import os
from pathlib import Path
import re
import secrets
import subprocess
import sys
import time

ROOT = Path(os.environ.get('DROIDLESS_ROOT', '/var/lib/vz/droidless'))
DEFAULT_APK = ROOT / 'logs' / 'round29' / 'network' / 'probe.apk'
SETTING = 'droidless_network_denied_packages'
TAG = 'DroidlessNetworkProbe'
ACTIVITY = '.Probe'
DEFAULT_PACKAGE = 'org.droidless.probe.networkdeny'
ADB = ['adb', '-s', os.environ.get('ANDROID_SERIAL', '0.0.0.0:6520')]
INSTALL_TIMEOUT = 120
RUN_TIMEOUT = 30
WAIT_SECONDS = 6.0


class Fail(Exception):
    pass


def adb(*args, timeout=60, check=True):
    return subprocess.run([*ADB, *args], text=True, capture_output=True,
                          check=check, timeout=timeout)


def adb_out(*args, timeout=60):
    r = adb(*args, timeout=timeout, check=False)
    if r.returncode != 0:
        raise Fail(f'adb {" ".join(args)} failed rc={r.returncode}: {r.stderr.strip()}')
    return r.stdout.strip()


def get_uid(package):
    out = adb_out('shell', 'pm', 'list', 'packages', '-U', package)
    m = re.search(r'package:%s\s+uid:(\d+)' % re.escape(package), out)
    if not m:
        # Fall back to cmd package list packages -U
        out = adb_out('shell', 'cmd', 'package', 'list', 'packages', '-U', package)
        m = re.search(r'package:%s\s+uid:(\d+)' % re.escape(package), out)
    if not m:
        raise Fail(f'package {package} not installed or UID unknown')
    return int(m.group(1))


def read_denied_packages():
    return adb_out('shell', 'settings', 'get', 'global', SETTING)


def denied_contains(list_str, package):
    entries = [e.strip() for e in re.split(r'[,;\s]+', list_str or '') if e.strip()]
    return package in entries


def parse_probe_output(token, lines):
    """Return (connected, accepted) parsed from matching probe logcat lines."""
    for line in lines:
        if line.startswith(token + ':'):
            conn = re.search(r':connected=(true|false)', line)
            acc = re.search(r':accepted=(true|false)', line)
            err = re.search(r':error=(\S+)', line)
            if err:
                raise Fail(f'probe error: {err.group(1)}')
            if conn and acc:
                return conn.group(1) == 'true', acc.group(1) == 'true'
    raise Fail('no probe output line for token; Probe may not have run')


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument('apk', nargs='?', type=Path, default=DEFAULT_APK)
    parser.add_argument('--package', default=DEFAULT_PACKAGE)
    args = parser.parse_args()
    apk = args.apk.resolve()
    package = args.package

    if not apk.is_file():
        print('FAIL package=' + package + ' reason=probe APK missing: ' + str(apk))
        return 2

    failures = []

    # 1) Device/adb sanity
    try:
        adb_out('shell', 'echo', 'ok', timeout=20)
    except Exception as e:
        print('FAIL package=' + package + ' reason=device unavailable: ' + str(e))
        print('NOTE: verifier is syntax-valid but could not execute on a device')
        return 2

    # 2) Ensure package present, then read package UID
    installed_by_us = False
    try:
        if ('package:' + package) not in adb_out('shell', 'pm', 'list', 'packages', package):
            adb_out('install', '--no-incremental', '--no-streaming', str(apk),
                    timeout=INSTALL_TIMEOUT)
            installed_by_us = True
        uid = get_uid(package)
        if uid <= 0:
            raise Fail(f'uid={uid} not positive')
    except Exception as e:
        failures.append(f'uid: {e}')
        uid = None

    # 3) Settings.Global deny list contains target package
    try:
        denied = read_denied_packages()
        if not denied_contains(denied, package):
            raise Fail(f'denied-packages list {denied!r} does not contain {package}')
    except Exception as e:
        failures.append(f'deny-list: {e}')
        denied = ''

    # 4) Probe execution
    if not failures:
        token = secrets.token_hex(8)
        try:
            adb('shell', 'am', 'start', '-W', '-n',
                package + '/' + ACTIVITY, '--es', 'token', token,
                timeout=RUN_TIMEOUT, check=False)
            time.sleep(WAIT_SECONDS)
            logcat = adb_out('logcat', '-d', '-v', 'raw', '-s', TAG + ':I',
                             timeout=30)
            lines = [l for l in logcat.splitlines() if l.startswith(token + ':')]
            connected, accepted = parse_probe_output(token, lines)
            if connected or accepted:
                failures.append(
                    f'probe reached network (connected={connected}, accepted={accepted}); deny FAILED')
        except Exception as e:
            failures.append(f'probe: {e}')
        finally:
            if installed_by_us:
                try:
                    adb('uninstall', package, timeout=30, check=False)
                except Exception:
                    pass

    if failures:
        for f in failures:
            print('FAIL package=' + package + ' ' + f)
        return 1
    print(f'PASS package={package} uid={uid} denied={denied} probe=blocked')
    return 0


if __name__ == '__main__':
    raise SystemExit(main())
