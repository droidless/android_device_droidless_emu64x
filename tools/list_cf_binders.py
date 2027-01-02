#!/usr/bin/env python3
"""Count registered Binder names without querying protected HAL descriptors."""
import argparse
import os
from pathlib import Path
import re
import secrets
import subprocess
import tempfile


JAVA = '''import java.util.Arrays;
public final class BinderNames {
    public static void main(String[] args) throws Exception {
        String[] names = (String[]) Class.forName("android.os.ServiceManager")
                .getMethod("listServices").invoke(null);
        Arrays.sort(names);
        System.out.println("Found " + names.length + " services:");
        for (String name : names) System.out.println(name);
    }
}
'''


def parse_names(raw):
    lines = raw.splitlines()
    header = re.fullmatch(r'Found (\d+) services:', lines[0]) if lines else None
    names = lines[1:]
    if (not header or len(names) != int(header.group(1)) or 'activity' not in names
            or '' in names or len(set(names)) != len(names)):
        raise ValueError('Invalid, incomplete or duplicate service inventory')
    return names


def census(sdk, serial):
    env = os.environ.copy()
    env['JAVA_HOME'] = str(sdk / 'jdk/current')
    env['PATH'] = env['JAVA_HOME'] + '/bin:' + env['PATH']
    adb = [env.get('DROIDLESS_ADB', 'adb'), '-s', serial]

    def run(*cmd):
        return subprocess.check_output(cmd, text=True, timeout=60, env=env)

    with tempfile.TemporaryDirectory(prefix='cf-binders-') as directory:
        root = Path(directory)
        source = root / 'BinderNames.java'
        jar = root / 'names.jar'
        source.write_text(JAVA)
        run('javac', '--release', '8', source)
        run(sdk / 'android/build-tools/35.0.0/d8', '--min-api', '26',
            '--output', jar, source.with_suffix('.class'))
        remote = '/data/local/tmp/cf-names-' + secrets.token_hex(12) + '.jar'
        try:
            run(*adb, 'push', jar, remote)
            run(*adb, 'shell', 'chmod', '444', remote)
            raw = run(*adb, 'shell', f'CLASSPATH={remote}', 'app_process',
                      '/system/bin', 'BinderNames')
            return parse_names(raw)
        finally:
            run(*adb, 'shell', 'rm', '-f', remote)


if __name__ == '__main__':
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument('--serial', default=os.getenv('ANDROID_SERIAL', '0.0.0.0:6520'))
    parser.add_argument('--root', type=Path, default=os.getenv('DROIDLESS_ROOT', '/var/lib/vz/droidless'))
    args = parser.parse_args()
    inventory = census(args.root / 'sdk', args.serial)
    print(f'Found {len(inventory)} services:')
    print(*inventory, sep='\n')
